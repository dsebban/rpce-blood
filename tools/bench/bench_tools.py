#!/usr/bin/env python3
"""Benchmark every MCP tool operation of rpce-blood, side by side with rpce-cli where it has the tool.

Each server runs in its own disposable clone and state directory. Models are replaced by an offline
`codex` shim, so LLM-backed tools measure the tool's own overhead and no provider is called.
A response is counted only if it succeeded; refusals are reported instead of timed.

  python3 tools/bench/bench_tools.py --blood-bin ./rpce-blood --repo ../repoprompt-ce --out out.json
"""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import statistics
import subprocess
import sys
import tempfile
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from verify_parity import McpClient, parse_json_safe, seed_isolated_repo_and_shim  # noqa: E402

MODEL = "codexExec:gpt-5.3-codex"


class Server:
    """One MCP server bound to a private clone of the benchmark repository."""

    def __init__(self, label: str, binary: str, source: str, root: Path, extra_env: dict[str, str] | None = None):
        self.label = label
        base = root / label
        _, state, bin_dir = seed_isolated_repo_and_shim(base, "bench")
        for grant in Path(state).glob("DomainRuntime/v1/*/settings/protected-mutations.json"):
            data = json.loads(grant.read_text())
            data["headlessGrants"][0]["allowedOperations"] += ["prompt.*", "workspace_context.*"]
            grant.write_text(json.dumps(data))
        repo = base / "repo"
        shutil.rmtree(repo)
        subprocess.run(["git", "clone", "-q", "--no-hardlinks", source, str(repo)], check=True)
        for k, v in (("user.name", "Bench"), ("user.email", "bench@example.com"), ("commit.gpgsign", "false")):
            subprocess.run(["git", "-C", str(repo), "config", k, v], check=True)
        self.repo, self.state, self.base = os.path.realpath(repo), state, os.path.realpath(base)
        self.head = subprocess.run(["git", "-C", self.repo, "rev-parse", "HEAD"], capture_output=True, text=True).stdout.strip()
        self.branch = subprocess.run(["git", "-C", self.repo, "branch", "--show-current"], capture_output=True, text=True).stdout.strip()
        self.seed_state = f"{self.base}/state.seed"
        shutil.copytree(self.state, self.seed_state)
        env = {k: v for k, v in os.environ.items() if not re.search(r"API_KEY|_TOKEN$|^REPOPROMPT_", k)}
        for k in ("REPOPROMPT_MCP_HEADLESS_PROFILE_DIR", "REPOPROMPT_STATE_DIR", "XDG_CONFIG_HOME", "XDG_DATA_HOME"):
            env[k] = state
        env.update(
            REPOPROMPT_MCP_HEADLESS_PROFILE="bench",
            REPOPROMPT_MCP_WORKING_DIRS=self.repo,
            REPOPROMPT_CODEX_COMMAND=f"{bin_dir}/codex",
            REPOPROMPT_CODEX_EXECUTABLE=f"{bin_dir}/codex",
            PATH=f"{bin_dir}:{env.get('PATH', '')}",
            GIT_CONFIG_GLOBAL=os.devnull,
            **(extra_env or {}),
        )
        self.binary, self.env = binary, env
        self.client = None

    def reset(self, session_id: str | None = None) -> None:
        """Restart the server on a clean state directory and an untouched checkout."""
        self.close()

        def git(*args: str) -> str:
            return subprocess.run(["git", "-C", self.repo, *args], capture_output=True, text=True).stdout

        for attempt in range(50):  # a detached agent worker may still be writing its last files
            try:
                shutil.rmtree(self.state, ignore_errors=True)
                shutil.copytree(self.seed_state, self.state)
                break
            except OSError:
                if attempt == 49:
                    raise
                time.sleep(0.1)
        shutil.rmtree(f"{self.base}/wt", ignore_errors=True)
        git("merge", "--abort")
        git("reset", "-q", "--hard", self.head)
        git("clean", "-qffdx")
        git("worktree", "prune")
        for branch in git("for-each-ref", "--format=%(refname:short)", "refs/heads").split():
            if branch != self.branch:
                git("branch", "-qD", branch)
        self._start_client(session_id)
        self.vars: dict[str, str] = {}
        self.n = 0

    def _start_client(self, session_id: str | None = None) -> None:
        self.close()
        run_env = dict(self.env)
        if session_id:
            run_env["REPOPROMPT_SESSION_ID"] = session_id
        else:
            run_env.pop("REPOPROMPT_SESSION_ID", None)
        self.client = McpClient(self.label, [self.binary, "--backend", "headless"], self.repo, run_env)
        self.client.__enter__()
        self.client.request("initialize", {"protocolVersion": "2025-11-25", "capabilities": {}, "clientInfo": {"name": "bench", "version": "1"}})
        self.client.notify("notifications/initialized")
        self.tools = {t["name"] for t in self.client.request("tools/list", {})["result"]["tools"]}

    def cli(self, tool: str, args: dict) -> dict:
        out = subprocess.run(
            [self.binary, "--state-dir", self.state, "--cwd", self.repo, "-c", tool, "-j", json.dumps(args), "--raw-json"],
            env=self.env,
            capture_output=True,
            text=True,
            check=True,
        ).stdout
        return parse_json_safe(out)

    def call(self, tool: str, args: dict) -> tuple[bool, str]:
        return self.client.call_tool(tool, args)

    def close(self) -> None:
        if self.client is not None:
            self.client.__exit__(None, None, None)
            self.client = None


def fill(value, s: Server):
    """Expand {repo}, {base}, {n} and saved ids in case arguments."""
    if isinstance(value, str):
        return re.sub(r"\{(\w+)\}", lambda m: {"repo": s.repo, "base": s.base, "n": str(s.n), **s.vars}.get(m[1], m[0]), value)
    if isinstance(value, list):
        return [fill(v, s) for v in value]
    if isinstance(value, dict):
        return {k: fill(v, s) for k, v in value.items()}
    return value


def failed(is_error: bool, text: str) -> str | None:
    obj = parse_json_safe(text)
    if is_error or obj.get("ok") is False or ("error" in obj and obj["error"]):
        err = obj.get("error", text)
        msg = err.get("message", "") if isinstance(err, dict) else str(err)
        return " ".join(msg.split())[:160] or "error"
    return None


def pick(text: str, *keys: str) -> str:
    """First value of any of `keys` anywhere in a JSON response."""
    stack = [parse_json_safe(text)]
    while stack:
        node = stack.pop(0)
        if isinstance(node, dict):
            for k in keys:
                if isinstance(node.get(k), str) and node[k]:
                    return node[k]
            stack.extend(node.values())
        elif isinstance(node, list):
            stack.extend(node)
    return ""


def run_case(s: Server, case: dict, runs: int, warmup: int) -> dict:
    tool = case["tool"]
    if tool not in s.tools:
        return {"status": "absent"}
    samples: list[float] = []
    first = ""
    total = warmup + runs
    i = 0
    while i < total:
        s.n += 1
        s.vars = {}
        broken = None
        for step in case.get("setup", []):
            if callable(step):
                step(s)
                continue
            st_tool, st_args, save = step
            err, text = s.call(st_tool, fill(st_args, s))
            broken = broken or (failed(err, text) and f"setup {st_tool}: {failed(err, text)}")
            if save:
                s.vars[save[0]] = pick(text, *save[1:])
        args = fill(case["args"], s)
        t0 = time.perf_counter()
        err, text = s.call(tool, args)
        ms = (time.perf_counter() - t0) * 1000
        why = failed(err, text)
        if why:
            why = f"{why} [{broken}]" if broken else why
            return {"status": "refused", "why": why}
        first = first or text
        if i >= warmup:
            samples.append(ms)
        i += 1
        # Slow operations get fewer samples so the whole matrix stays practical.
        if ms > 800:
            total = min(total, warmup + 5)
    samples.sort()
    return {
        "status": "ok",
        "median_ms": statistics.median(samples),
        "p95_ms": samples[min(len(samples) - 1, round(0.95 * (len(samples) - 1)))],
        "runs": len(samples),
        "bytes": len(first),
        "sample": first[:1500],
    }


# Operations where both programs were seen to do the same job, so their times can be compared.
# Elsewhere the outputs differ in substance: rpce-cli headless ignores tree modes, caps match counts,
# builds no code maps for selections, writes near-empty exports, leaves the selection out of Oracle
# prompts, does no Context Builder discovery, and has no bound Git repository for most worktree ops.
SAME_WORK = {
    "bind_context": ["status", "list", "bind"],
    "manage_workspaces": ["list", "list_tabs", "create_tab", "select_tab", "close_tab", "create", "switch",
                          "hide", "unhide", "add_folder", "remove_folder", "delete"],
    "prompt": ["set", "get", "append", "clear"],
    "get_file_tree": ["roots"],
    "get_code_structure": ["one file"],
    "read_file": ["whole 152 KB file", "100 lines", "tail 50"],
    "file_search": ["literal content", "regex, *.swift", "path"],
    "git": ["status", "diff patches", "log 20", "show HEAD"],
    "file_actions": ["create", "move"],
    "apply_edits": ["search and replace", "multiple edits", "rewrite"],
    "manage_worktree": ["create (4,122 files)"],
    "app_settings": ["get", "set", "list"],
    "agent_run": ["start and finish", "start detached", "poll", "wait (finished)", "cancel"],
    "history": ["list_sessions", "time"],
}

# ------------------------------------------------------------------ cases

SRC = "Sources/RepoPromptMCPCore"
BIG = f"{SRC}/MCPCLIProcess.swift"
ONE = f"{SRC}/DirectHeadlessRuntimeConfiguration.swift"


def sh(*cmd: str):
    """Setup step: run a command in the server's repository."""

    def step(s: Server) -> None:
        subprocess.run([fill(c, s) for c in cmd], cwd=s.repo, capture_output=True)

    return step


def write(path: str, text: str):
    def step(s: Server) -> None:
        Path(s.repo, fill(path, s)).write_text(fill(text, s))

    return step


def c(tool: str, label: str, args: dict, *setup) -> dict:
    return {"tool": tool, "label": label, "args": args, "setup": list(setup)}


def session(var: str = "sid"):
    return ("agent_manage", {"op": "create_session", "session_name": "Lane {n}", "model_id": "engineer"}, (var, "session_id"))


def turn(var: str = "sid"):
    return ("agent_run", {"op": "start", "message": "Audit", "model_id": "engineer", "timeout": 30}, (var, "session_id"))


SEL = ("manage_selection", {"op": "set", "paths": [ONE, BIG]}, None)
CHAT = ("ask_oracle", {"message": "Review", "mode": "chat", "new_chat": True}, ("chat", "chat_id"))


def setup_overseer_scope(s: Server) -> None:
    """Authenticate the benchmark MCP server as {boss} and approve an operator scope over {repo}."""
    boss = s.vars["boss"]
    sid = s.vars["sid"]
    s.cli("become_overseer", {"caller_session_id": boss, "session_id": sid})
    req = s.cli(
        "session_admin",
        {
            "op": "request_scope",
            "caller_session_id": boss,
            "kind": "workspace",
            "workspace": s.repo,
            "capabilities": ["observe", "organize", "control", "restructure", "spawn"],
        },
    )
    req_id = req.get("request_id") or ""
    if req_id:
        s.cli("session_admin", {"op": "approve_scope", "request_id": req_id})
    s.vars["boss_scope"] = str(req.get("scope_id") or "")
    s._start_client(boss)


LINKED = (session("boss"), session(), setup_overseer_scope)


def cases() -> list[dict]:
    L: list[dict] = []
    # binding and workspaces
    L += [c("bind_context", "status", {"op": "status"}), c("bind_context", "list", {"op": "list"}),
          c("bind_context", "bind", {"op": "bind", "working_dirs": ["{repo}"]})]
    ws = lambda name: ("manage_workspaces", {"action": "create", "name": name, "folder_path": "{repo}/docs"}, None)
    tab = ("manage_workspaces", {"action": "create_tab", "name": "Tab{n}"}, ("tab", "context_id", "tab_id", "id"))
    mw = lambda label, args, *setup: c("manage_workspaces", label, {"action": label, **args}, *setup)
    L += [mw("list", {}), mw("list_tabs", {}), mw("create_tab", {"name": "Made{n}"}), mw("select_tab", {"tab": "{tab}"}, tab),
          mw("close_tab", {"tab": "{tab}", "allow_active": True}, tab), mw("create", {"name": "Ws{n}", "folder_path": "{repo}/docs"}),
          mw("switch", {"workspace": "Sw{n}"}, ws("Sw{n}")), mw("hide", {"workspace": "Hi{n}"}, ws("Hi{n}")),
          mw("unhide", {"workspace": "Un{n}"}, ws("Un{n}"), ("manage_workspaces", {"action": "hide", "workspace": "Un{n}"}, None)),
          mw("add_folder", {"workspace": "Ad{n}", "folder_path": "{repo}/Scripts"}, ws("Ad{n}")),
          mw("remove_folder", {"workspace": "Rm{n}", "folder_path": "{repo}/Scripts"}, ws("Rm{n}"),
             ("manage_workspaces", {"action": "add_folder", "workspace": "Rm{n}", "folder_path": "{repo}/Scripts"}, None)),
          mw("delete", {"workspace": "De{n}"}, ws("De{n}"))]
    # selection, context, prompt
    ms = lambda op, args, *setup: c("manage_selection", op, {"op": op, **args}, *setup)
    L += [ms("get", {}, SEL), ms("set", {"paths": [ONE, BIG]}), ms("add", {"paths": [ONE]}, ("manage_selection", {"op": "clear"}, None)),
          ms("remove", {"paths": [ONE]}, SEL), ms("clear", {}, SEL), ms("preview", {"paths": [ONE, BIG]}),
          ms("demote", {"paths": [ONE]}, SEL),
          ms("promote", {"paths": [ONE]}, SEL, ("manage_selection", {"op": "demote", "paths": [ONE]}, None))]
    wc = lambda op, args, *setup: c("workspace_context", op, {"op": op, **args}, SEL, *setup)
    L += [wc("snapshot", {}), wc("export", {"path": "{repo}/ctx-{n}.md"}), wc("list_presets", {}), wc("select_preset", {"preset": "Plan"})]
    pr = lambda op, args, *setup: c("prompt", op, {"op": op, **args}, *setup)
    L += [pr("set", {"text": "Inspect the MCP layer {n}"}), pr("get", {}), pr("append", {"text": " closely"}), pr("clear", {}, ("prompt", {"op": "set", "text": "Clear me {n}"}, None)),
          pr("export", {"path": "{repo}/prompt-{n}.md"}, SEL), pr("list_presets", {}), pr("select_preset", {"preset": "Plan"})]
    # explore
    tree = lambda label, args, *setup: c("get_file_tree", label, args, *setup)
    L += [tree("full", {"mode": "full"}), tree("auto", {}), tree("folders", {"mode": "folders"}), tree("selected", {"mode": "selected"}, SEL),
          tree("roots", {"type": "roots"})]
    L += [c("get_code_structure", "one file", {"paths": [ONE]}), c("get_code_structure", "directory", {"paths": [SRC]}),
          c("get_code_structure", "expand uses", {"paths": [ONE], "expand": "uses"}),
          c("get_code_structure", "expand used_by", {"paths": [ONE], "expand": "used_by"})]
    L += [c("read_file", "whole 152 KB file", {"path": BIG}), c("read_file", "100 lines", {"path": BIG, "start_line": 500, "limit": 100}),
          c("read_file", "tail 50", {"path": BIG, "start_line": -50})]
    fs = lambda label, args: c("file_search", label, args)
    L += [fs("literal content", {"pattern": "DirectHeadlessRuntime", "mode": "content", "regex": False, "case_insensitive": True}),
          fs("regex, *.swift", {"pattern": "func\\s+resolve\\(", "mode": "content", "regex": True, "filter": {"extensions": [".swift"]}, "case_insensitive": True}),
          fs("path", {"pattern": "Headless", "mode": "path", "case_insensitive": True}), fs("count only", {"pattern": "import", "mode": "content", "count_only": True}),
          fs("content and path", {"pattern": "Workspace", "mode": "both"})]
    g = lambda label, args, *setup: c("git", label, args, write("README.md", "# bench edit {n}\n"), *setup)
    L += [g("status", {"op": "status"}), g("diff summary", {"op": "diff", "detail": "summary"}), g("diff patches", {"op": "diff", "detail": "patches"}),
          g("log 20", {"op": "log", "count": 20}), g("show HEAD", {"op": "show", "ref": "HEAD"}), g("blame", {"op": "blame", "path": BIG, "lines": "1-200"})]
    # edit
    mk = write("bench-{n}.txt", "alpha\nbeta\ngamma\n")
    L += [c("file_actions", "create", {"action": "create", "path": "{repo}/new-{n}.txt", "content": "x\n"}),
          c("file_actions", "move", {"action": "move", "path": "{repo}/bench-{n}.txt", "new_path": "{repo}/moved-{n}.txt"}, mk),
          c("file_actions", "delete", {"action": "delete", "path": "{repo}/bench-{n}.txt"}, mk),
          c("apply_edits", "search and replace", {"path": "bench-{n}.txt", "search": "beta", "replace": "BETA"}, mk),
          c("apply_edits", "multiple edits", {"path": "bench-{n}.txt", "edits": [{"search": "alpha", "replace": "A"}, {"search": "gamma", "replace": "G"}]}, mk),
          c("apply_edits", "rewrite", {"path": "bench-{n}.txt", "rewrite": "new\n"}, mk)]
    # worktrees
    wt = ("manage_worktree", {"op": "create", "path": "{base}/wt/w{n}", "branch": "bench/{n}", "base_ref": "HEAD", "allow_external_path": True}, None)
    mt = lambda label, op, args, *setup: c("manage_worktree", label, {"op": op, **args}, *setup)
    bound = (turn(), wt, ("manage_worktree", {"op": "bind", "session_id": "{sid}", "worktree": "bench/{n}", "select": True}, None))
    commit = sh("sh", "-c", "cd {base}/wt/w{n} && echo {n} > merge-{n}.txt && git add . && git commit -qm m{n}")
    clash = sh("sh", "-c", "git merge --abort; git reset -q --hard; cd {base}/wt/w{n} && echo theirs{n} > clash.txt && git add . && git commit -qm t && cd {repo} && echo ours{n} > clash.txt && git add clash.txt && git commit -qm o")
    preview = ("manage_worktree", {"op": "preview", "session_id": "{sid}"}, ("op", "operation_id"))
    conflicted = (*bound, clash, preview, ("manage_worktree", {"op": "apply", "session_id": "{sid}", "operation_id": "{op}", "confirm_preview": True}, None))
    resolve = sh("sh", "-c", "echo resolved{n} > clash.txt && git add clash.txt")
    L += [mt("list", "list", {}), mt("show", "show", {"worktree": "main"}),
          mt("create (4,122 files)", "create", {"path": "{repo}/.bench-wt/c{n}", "branch": "create/{n}", "base_ref": "HEAD", "allow_external_path": True}),
          mt("bind", "bind", {"session_id": "{sid}", "worktree": "bench/{n}"}, turn(), wt),
          mt("select", "select", {"session_id": "{sid}", "worktree": "bench/{n}"}, turn(), wt),
          mt("unbind", "unbind", {"session_id": "{sid}", "all": True}, *bound),
          mt("merge preview", "preview", {"session_id": "{sid}"}, *bound, commit),
          mt("merge status", "status", {"session_id": "{sid}"}, *bound),
          mt("merge apply", "apply", {"session_id": "{sid}", "operation_id": "{op}", "confirm_preview": True}, *bound, commit,
             ("manage_worktree", {"op": "preview", "session_id": "{sid}"}, ("op", "operation_id"))),
          mt("merge continue", "continue", {"session_id": "{sid}", "confirm": True, "operation_id": "{op}"}, *conflicted, resolve),
          mt("merge abort", "abort", {"session_id": "{sid}", "confirm": True, "operation_id": "{op}"}, *conflicted)]
    # settings
    L += [c("app_settings", "list", {"op": "list"}), c("app_settings", "get", {"op": "get", "key": "code_maps.globally_disabled"}),
          c("app_settings", "set", {"op": "set", "key": "code_maps.globally_disabled", "value": False}),
          c("app_settings", "options", {"op": "options", "key": "roles.pair"})]
    # oracle and builder
    L += [c("oracle_utils", "models", {"op": "models"}), c("oracle_utils", "sessions", {"op": "sessions"}, CHAT),
          c("ask_oracle", "new chat", {"message": "Review", "mode": "chat", "new_chat": True}, SEL),
          c("ask_oracle", "cancel", {"op": "cancel", "chat_id": "{chat}"}, CHAT),
          c("oracle_send", "continue chat", {"chat_id": "{chat}", "message": "More"}, SEL, CHAT),
          c("oracle_chat_log", "read", {"chat_id": "{chat}", "include_user": True}, CHAT),
          c("oracle_chat_log", "collect", {"op": "collect", "chat_id": "{chat}"}, CHAT)]
    for kind in ("clarify", "question", "plan", "review"):
        L.append(c("context_builder", kind, {"instructions": "Explain how DirectHeadlessRuntime resolves a workspace", "response_type": kind},
                   write("README.md", "# bench edit {n}\n")))
    # agents
    for tool in ("agent_run", "agent_explore"):
        model = {} if tool == "agent_explore" else {"model_id": "engineer"}
        started = (tool, {"op": "start", "message": "Audit", "timeout": 30, **model}, ("sid", "session_id"))
        detached = (tool, {"op": "start", "message": "Audit", "detach": True, **model}, ("sid", "session_id"))
        L += [c(tool, "start and finish", {"op": "start", "message": "Audit", "timeout": 30, **model}),
              c(tool, "start detached", {"op": "start", "message": "Audit", "detach": True, **model}),
              c(tool, "poll", {"op": "poll", "session_id": "{sid}"}, started),
              c(tool, "wait (finished)", {"op": "wait", "session_id": "{sid}", "timeout": 30}, started),
              c(tool, "cancel", {"op": "cancel", "session_id": "{sid}"}, detached)]
    ask = ("ask_user", {"session_id": "{sid}", "questions": [{"id": "q", "question": "Go?", "options": ["yes", "no"]}], "timeout_seconds": 0}, ("iid", "interaction_id"))
    L += [c("agent_run", "steer", {"op": "steer", "session_id": "{sid}", "message": "Also check docs", "timeout": 30}, turn()),
          c("agent_run", "respond", {"op": "respond", "session_id": "{sid}", "interaction_id": "{iid}", "response": "yes"}, turn(), ask),
          c("ask_user", "raise question", {"session_id": "{sid}", "questions": [{"id": "q", "question": "Go?", "options": ["yes", "no"]}], "timeout_seconds": 0}, session())]
    am = lambda op, args, *setup: c("agent_manage", op, {"op": op, **args}, *setup)
    L += [am("list_agents", {}), am("list_sessions", {}), am("list_workflows", {}), am("get_log", {"session_id": "{sid}"}, turn()),
          am("extract_handoff", {"session_id": "{sid}"}, turn()), am("handoff", {"session_id": "{sid}"}, turn()),
          am("create_session", {"session_name": "S{n}", "model_id": "engineer"}), am("resume_session", {"session_id": "{sid}"}, turn()),
          am("stop_session", {"session_id": "{sid}"}, turn()), am("cleanup_sessions", {"session_ids": ["{sid}"]}, turn()),
          am("cleanup_subagents", {"action": "archive"})]
    # oversight
    def auth_boss(s: Server) -> None:
        s._start_client(s.vars["boss"])

    def auth_worker(s: Server) -> None:
        s._start_client(s.vars["sid"])

    L.append(c("become_overseer", "promote", {"session_id": "{sid}"}, session("boss"), session(), auth_boss))
    al = lambda op, args, *setup: c("agent_session_link", op, {"op": op, **args}, *LINKED, *setup)
    me = {"caller_session_id": "{boss}", "session_id": "{sid}"}
    L += [al("list", {"caller_session_id": "{boss}"}), al("poll", me), al("wait", {**me, "timeout_seconds": 0}), al("read", me),
          al("send", {**me, "message": "status?", "idempotency_key": "s{n}"}), al("steer", {**me, "message": "continue", "idempotency_key": "t{n}"}),
          al("stop", {**me, "idempotency_key": "p{n}"}), al("compact", {**me, "idempotency_key": "c{n}"}),
          al("set_waiting_on", {"caller_session_id": "{sid}", "summary": "CI"}, auth_worker),
          al("snooze_auto_wake", {**me, "duration_seconds": 60}),
          al("request_attention", {"caller_session_id": "{sid}"}, auth_worker),
          al("message_overseer", {"caller_session_id": "{sid}", "message": "done"}, auth_worker),
          al("respond", {**me, "interaction_id": "{iid}", "response": "yes"}, auth_worker, ask, auth_boss),
          al("set_model", {**me, "model_id": "engineer"}),
          al("create_lane", {"caller_session_id": "{boss}", "message": "job", "idempotency_key": "l{n}"}),
          al("retire_lane", {"caller_session_id": "{boss}", "session_id": "{lane}"},
             ("agent_session_link", {"op": "create_lane", "caller_session_id": "{boss}", "message": "job", "idempotency_key": "r{n}"}, ("lane", "session_id", "target_session_id")))]
    sa = lambda op, args, *setup: c("session_admin", op, {"op": op, **args}, *(LINKED + setup))
    one = {"session_id": "{sid}", "scope_id": "{boss_scope}"}
    scope = ("session_admin", {"op": "request_scope", "kind": "session", "session_id": "{sid}",
                               "capabilities": ["observe", "organize"], "idempotency_key": "q{n}"}, ("scope", "scope_id", "request_id"))
    L += [sa("inventory", {"scope_id": "{boss_scope}", "limit": 20}), sa("get", one), sa("tree", one), sa("links", one),
          sa("rename", {**one, "name": "R{n}"}), sa("set_pin", {**one, "pinned": True}),
          sa("reorder_pins", {"order": ["{sid}"], "expected_order": ["{sid}"]}),
          sa("set_group", {**one, "group": "g"}), sa("reorder_groups", {"order": ["g"], "expected_order": ["g"]}),
          sa("archive", one), sa("unarchive", one, ("session_admin", {"op": "archive", "session_id": "{sid}", "scope_id": "{boss_scope}"}, None)),
          sa("link", one), sa("unlink", one), sa("reparent", {**one, "parent_session_id": "{boss}"}), sa("adopt", one),
          sa("release", one), sa("retire", one), sa("fork", {**one, "idempotency_key": "f{n}"}),
          sa("set_model", {**one, "model_id": "engineer"}), sa("set_effort", {**one, "effort": "low"}),
          sa("request_scope", {"kind": "tree", "capabilities": ["observe"], "idempotency_key": "k{n}"}),
          sa("scope_status", {}), sa("release_scope", {"scope_id": "{scope}"}, scope),
          sa("attenuate", {**one, "capabilities": ["observe"]}), sa("confirmation_status", {"confirmation_id": "{sid}"}),
          sa("open_workspace", {"folder_path": "{repo}/docs"}), sa("worktree_create", {**one, "branch": "admin/{n}", "base_ref": "HEAD"}),
          sa("worktree_inventory", one), sa("worktree_bind", {**one, "worktree": "@main"}), sa("worktree_unbind", one),
          sa("worktree_release", one), sa("merge_preview", one), sa("merge_apply", one),
          sa("undo", {"undo_token": "{undo}"}, ("session_admin", {"op": "rename", "session_id": "{sid}", "scope_id": "{boss_scope}", "name": "U{n}"}, ("undo", "undo_token")))]
    # self tools
    L += [c("self_compact", "context", {"op": "context", "session_id": "{sid}"}, turn()),
          c("self_compact", "compact", {"op": "compact", "session_id": "{sid}", "note": "done", "idempotency_key": "c{n}"}, turn()),
          c("self_configure_wake", "configure", {"session_id": "{sid}", "auto_wake_on_updates": True}, session()),
          c("share_thoughts", "record", {"session_id": "{sid}", "thoughts": "ok"}, session()),
          c("set_status", "rename self", {"session_id": "{sid}", "session_name": "N{n}"}, session()),
          c("wait_for_next_user_instruction", "poll", {"session_id": "{sid}", "timeout_seconds": 0}, session()),
          c("history", "list_sessions", {"op": "list_sessions", "limit": 20}), c("history", "search", {"op": "search", "query": "Audit"}),
          c("history", "time", {"op": "time", "group_by": "day"}), c("history", "get_session", {"op": "get_session", "session_id": "{sid}", "turn_start": 1, "turn_end": 1}, turn())]
    return L


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--blood-bin", default="./rpce-blood")
    ap.add_argument("--ref-bin", default="/usr/local/bin/rpce-cli", help="'none' to skip the comparison")
    ap.add_argument("--repo", required=True, help="Git repository to clone for the workload")
    ap.add_argument("--runs", type=int, default=15)
    ap.add_argument("--warmup", type=int, default=2)
    ap.add_argument("--only", default="", help="regex on 'tool label'")
    ap.add_argument("--out", required=True)
    a = ap.parse_args()

    with tempfile.TemporaryDirectory(prefix="rpce-bench-") as tmp:
        root = Path(os.path.realpath(tmp))
        source = os.path.realpath(a.repo)
        bins = [("rpce-blood", os.path.realpath(a.blood_bin))]
        if a.ref_bin != "none":
            bins.append(("rpce-cli", os.path.realpath(shutil.which(a.ref_bin) or a.ref_bin)))
        servers = [Server(label, binary, source, root) for label, binary in bins]
        results = []
        for case in cases():
            name = f"{case['tool']} {case['label']}"
            if a.only and not re.search(a.only, name):
                continue
            row = {"tool": case["tool"], "label": case["label"],
                   "same_work": case["label"] in SAME_WORK.get(case["tool"], [])}
            for s in servers:  # alternate the two programs operation by operation
                try:
                    s.reset()
                    for key in ("models.planning_model", "models.preferred_compose_model", "context_builder.model",
                                "roles.explore", "roles.engineer", "roles.pair"):
                        s.call("app_settings", {"op": "set", "key": key, "value": MODEL})
                    # Operations that read session history start from the same 20 finished sessions.
                    for _ in range(20 if case["tool"] in ("history", "agent_manage", "session_admin") else 0):
                        s.call("agent_run", {"op": "start", "message": "Audit the workspace", "model_id": "engineer", "timeout": 30})
                    row[s.label] = run_case(s, case, a.runs, a.warmup)
                except Exception as exc:  # a crashed server ends the run loudly
                    raise SystemExit(f"{name}: {s.label}: {exc}")
            results.append(row)
            print(name, " | ".join(f"{s.label}: {row[s.label].get('median_ms', row[s.label]['status'])}" for s in servers), flush=True)
        meta = {"files": len(subprocess.run(["git", "-C", source, "ls-files"], capture_output=True, text=True).stdout.splitlines()),
                "commit": subprocess.run(["git", "-C", source, "rev-parse", "--short", "HEAD"], capture_output=True, text=True).stdout.strip(),
                "runs": a.runs, "warmup": a.warmup}
        for s in servers:
            s.close()
    Path(a.out).write_text(json.dumps({"meta": meta, "results": results}, indent=1))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

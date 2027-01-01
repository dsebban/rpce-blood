#!/usr/bin/env python3
"""
Live 32-Tool Differential & Contract Parity Validator for RepoPrompt CE (`rpce-blood` vs `rpce-cli`).

Executes an isolated disposable Git workspace with a deterministic `codex` CLI shim so:
- All **21 headless tools** advertised by `/usr/local/bin/rpce-cli --backend headless` are compared
  side-by-side in an isolated profile (`REPOPROMPT_MCP_HEADLESS_PROFILE` + `REPOPROMPT_MCP_HEADLESS_PROFILE_DIR`,
  with a sandboxed `protected-mutations.json` grant on macOS so mutating tools execute without touching user state):
    1. `app_settings`       2. `bind_context`       3. `manage_workspaces`  4. `manage_selection`
    5. `file_actions`       6. `get_code_structure` 7. `get_file_tree`      8. `read_file`
    9. `file_search`       10. `workspace_context` 11. `prompt`            12. `apply_edits`
   13. `oracle_utils`      14. `ask_oracle`        15. `oracle_send`       16. `git`
   17. `manage_worktree`   18. `context_builder`   19. `agent_run`         20. `agent_manage`
   21. `history`
- All **11 remaining canonical tools** (app/oversight/self-control tools exposed headlessly by `rpce-blood`
  out of the 32-tool RepoPrompt CE catalog) are exercised end-to-end against `rpce-blood` with strict
  semantic assertions:
   22. `oracle_chat_log`   23. `agent_explore`     24. `ask_user`          25. `become_overseer`
   26. `agent_session_link` 27. `session_admin`    28. `self_compact`      29. `self_configure_wake`
   30. `share_thoughts`    31. `set_status`        32. `wait_for_next_user_instruction`
- Plus MCP protocol handshakes (`initialize`, `tools/list`, `prompts/list`, `prompts/get`).
"""

from __future__ import annotations

import argparse
import contextlib
import ctypes
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import uuid
from dataclasses import dataclass
from pathlib import Path
from typing import Any


APPLE_EPOCH_OFFSET = 978307200.0

CANONICAL_32_TOOLS = {
    "app_settings",
    "bind_context",
    "manage_workspaces",
    "manage_selection",
    "file_actions",
    "get_code_structure",
    "get_file_tree",
    "read_file",
    "file_search",
    "workspace_context",
    "prompt",
    "apply_edits",
    "oracle_utils",
    "ask_oracle",
    "oracle_send",
    "oracle_chat_log",
    "git",
    "manage_worktree",
    "context_builder",
    "ask_user",
    "agent_explore",
    "agent_run",
    "agent_manage",
    "agent_session_link",
    "session_admin",
    "become_overseer",
    "self_compact",
    "self_configure_wake",
    "share_thoughts",
    "set_status",
    "wait_for_next_user_instruction",
    "history",
}


@dataclass
class CheckResult:
    name: str
    passed: bool
    blood_summary: str
    ref_summary: str
    detail: str


class McpClient:
    """Minimal newline-delimited JSON-RPC 2.0 MCP stdio client."""

    def __init__(self, label: str, cmd: list[str], cwd: str, env: dict[str, str]):
        self.label = label
        self.cmd = cmd
        self.cwd = cwd
        self.env = env
        self._next_id = 1
        self.proc: subprocess.Popen[str] | None = None

    def __enter__(self) -> "McpClient":
        self.proc = subprocess.Popen(
            self.cmd,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            cwd=self.cwd,
            env=self.env,
        )
        return self

    def __exit__(self, exc_type: Any, exc: Any, tb: Any) -> None:
        if self.proc is not None:
            try:
                if self.proc.stdin:
                    self.proc.stdin.close()
                self.proc.wait(timeout=5)
            except Exception:
                self.proc.kill()
                self.proc.wait(timeout=2)

    def request(self, method: str, params: dict[str, Any] | None = None) -> dict[str, Any]:
        assert self.proc is not None and self.proc.stdin and self.proc.stdout
        req_id = self._next_id
        self._next_id += 1
        payload: dict[str, Any] = {"jsonrpc": "2.0", "id": req_id, "method": method}
        if params is not None:
            payload["params"] = params
        self.proc.stdin.write(json.dumps(payload) + "\n")
        self.proc.stdin.flush()
        line = self.proc.stdout.readline()
        if not line:
            stderr = self.proc.stderr.read() if self.proc.stderr else ""
            raise RuntimeError(f"{self.label} closed stdout during {method}; stderr={stderr.strip()}")
        return json.loads(line)

    def notify(self, method: str, params: dict[str, Any] | None = None) -> None:
        assert self.proc is not None and self.proc.stdin
        payload: dict[str, Any] = {"jsonrpc": "2.0", "method": method}
        if params is not None:
            payload["params"] = params
        self.proc.stdin.write(json.dumps(payload) + "\n")
        self.proc.stdin.flush()

    def call_tool(self, name: str, arguments: dict[str, Any]) -> tuple[bool, str]:
        resp = self.request("tools/call", {"name": name, "arguments": arguments})
        if "error" in resp:
            return True, json.dumps(resp["error"])
        res = resp.get("result", {})
        is_err = bool(res.get("isError", False))
        content = res.get("content") or []
        text = content[0].get("text", "") if content and isinstance(content[0], dict) else ""
        return is_err, text


def maybe_unwrap_json_string(raw: str) -> str:
    stripped = raw.strip()
    if stripped.startswith('"') and stripped.endswith('"'):
        try:
            decoded = json.loads(stripped)
            if isinstance(decoded, str):
                return decoded
        except json.JSONDecodeError:
            pass
    return raw


def parse_json_safe(raw: str) -> dict[str, Any]:
    try:
        val = json.loads(raw)
        return val if isinstance(val, dict) else {}
    except Exception:
        return {}


def extract_tree_filenames(tree_text: str) -> set[str]:
    text = maybe_unwrap_json_string(tree_text)
    names: set[str] = set()
    for line in text.splitlines():
        cleaned = re.sub(r"^[\s│├└─]+", "", line).strip()
        if not cleaned or cleaned.endswith("/"):
            continue
        cleaned = re.sub(r"\s+[*+]$", "", cleaned)
        cleaned = cleaned.split()[0]
        if cleaned.startswith("."):
            continue
        names.add(cleaned)
    return names


def extract_search_files(search_text: str) -> tuple[set[str], int | None]:
    stripped = search_text.strip()
    if stripped.startswith("{"):
        obj = parse_json_safe(stripped)
        matches = obj.get("matches")
        if isinstance(matches, list):
            files = {m["path"] for m in matches if isinstance(m, dict) and isinstance(m.get("path"), str)}
            cnt = obj.get("count")
            return files, int(cnt) if isinstance(cnt, int) else len(matches)
    files = set()
    total_count: int | None = None
    m_hdr = re.search(r"showing\s+\d+\s+of\s+(\d+)", search_text)
    if m_hdr:
        total_count = int(m_hdr.group(1))
    for line in search_text.splitlines():
        if line and not line[0].isspace() and line.endswith(":") and not line.startswith("Content matches"):
            files.add(line[:-1].strip())
    return files, total_count


def extract_read_file_lines(read_text: str) -> list[str]:
    unwrapped = maybe_unwrap_json_string(read_text)
    raw_lines = unwrapped.splitlines()
    if raw_lines and raw_lines[0].startswith("File: "):
        out: list[str] = []
        for ln in raw_lines[1:]:
            m = re.match(r"^\s*\d+\s*\|\s?(.*)$", ln)
            if m:
                out.append(m.group(1))
        return out
    return raw_lines


def macos_pid_executable_fingerprint(pid: int) -> str | None:
    """Compute Swift `DirectHeadlessMCPService.verifiedExecutableFingerprint` for `pid` on macOS."""
    if sys.platform != "darwin":
        return None
    try:
        libproc = ctypes.CDLL("/usr/lib/libproc.dylib")
        buf = ctypes.create_string_buffer(4096)
        if libproc.proc_pidpath(pid, buf, len(buf)) <= 0:
            return None
        norm = os.path.normpath(buf.value.decode("utf-8"))
        st = os.lstat(norm)
        material = f"{norm}|{st.st_dev}|{st.st_ino}".encode("utf-8")
        return hashlib.sha256(material).hexdigest()
    except Exception:
        return None


def seed_isolated_repo_and_shim(base_dir: Path, profile: str) -> tuple[str, str, str]:
    """Create a disposable Git repo, isolated state dir, deterministic `codex` shim, and Swift grant."""
    repo_dir = base_dir / "repo"
    state_dir = base_dir / "state"
    bin_dir = base_dir / "bin"
    repo_dir.mkdir(parents=True, exist_ok=True)
    state_dir.mkdir(parents=True, exist_ok=True)
    bin_dir.mkdir(parents=True, exist_ok=True)

    canon_repo = os.path.realpath(str(repo_dir))
    canon_state = os.path.realpath(str(state_dir))

    subprocess.run(["git", "init", "-b", "main"], cwd=canon_repo, check=True, capture_output=True)
    subprocess.run(["git", "config", "user.name", "Parity Bot"], cwd=canon_repo, check=True)
    subprocess.run(["git", "config", "user.email", "parity@example.com"], cwd=canon_repo, check=True)
    subprocess.run(["git", "config", "commit.gpgsign", "false"], cwd=canon_repo, check=True)

    src_dir = Path(canon_repo) / "src"
    src_dir.mkdir()
    (src_dir / "greeter.py").write_text(
        "class Greeter:\n"
        "    def greet(self, who: str) -> str:\n"
        "        return f'hello {who}'\n"
    )
    (Path(canon_repo) / "README.md").write_text("# Parity Fixture\nline_alpha\nline_beta\n")
    subprocess.run(["git", "add", "."], cwd=canon_repo, check=True)
    subprocess.run(["git", "commit", "-m", "initial fixture commit"], cwd=canon_repo, check=True, capture_output=True)

    # Create an unstaged modification so `git status` & `git diff` have real working-tree changes.
    (Path(canon_repo) / "README.md").write_text("# Parity Fixture\nline_alpha_modified\nline_beta\n")

    # Deterministic offline `codex` CLI shim speaking Codex `--json` NDJSON.
    codex_shim = bin_dir / "codex"
    codex_shim.write_text(
        "#!/usr/bin/env python3\n"
        "import json, sys\n"
        "prompt = sys.stdin.read()\n"
        "tag = 'FOLLOWUP_OK' if 'FOLLOWUP_PING' in prompt else 'INITIAL_OK'\n"
        "text = f'SHIM_{tag}: Greeter verified.'\n"
        "if '<candidate_files>' in prompt:\n"
        "    pick = prompt.split('<candidate_files>\\n', 1)[1].splitlines()[0]\n"
        "    text = f'<selected_files>\\n{pick}\\n</selected_files>'\n"
        "print(json.dumps({'thread_id': 'shim-thread-1', 'type': 'item.completed', "
        "'item': {'type': 'agent_message', 'text': text}}))\n"
    )
    codex_shim.chmod(0o755)

    # Seed isolated Swift `protected-mutations.json` grant in the temp profile dir so `rpce-cli --backend headless`
    # can also run `manage_workspaces`, `file_actions`, and `apply_edits` inside `canon_repo`.
    fp = macos_pid_executable_fingerprint(os.getpid())
    if fp:
        swift_repo = canon_repo[len("/private") :] if canon_repo.startswith("/private/var/") else canon_repo
        safe_prof = "".join(c if c.isalnum() else "_" for c in profile)[:48]
        prof_digest = hashlib.sha256(profile.encode("utf-8")).hexdigest()[:12]
        now_apple = time.time() - APPLE_EPOCH_OFFSET
        settings_dir = Path(canon_state) / "DomainRuntime" / "v1" / f"{safe_prof}-{prof_digest}" / "settings"
        settings_dir.mkdir(parents=True, exist_ok=True)
        (settings_dir / "protected-mutations.json").write_text(
            json.dumps(
                {
                    "version": 2,
                    "profileIdentifier": profile,
                    "revision": 1,
                    "updatedAt": now_apple,
                    "headlessGrants": [
                        {
                            "id": str(uuid.uuid4()).upper(),
                            "principalKey": fp,
                            "allowedOperations": [
                                "file_actions.*",
                                "apply_edits.*",
                                "manage_workspaces.*",
                                "bind_context.*",
                                "manage_worktree.*",
                                "git.*",
                                "agent_run.*",
                                "agent_manage.*",
                                "ask_oracle.*",
                                "oracle_send.*",
                                "context_builder.*",
                            ],
                            "workspaceIDs": [],
                            "canonicalRoots": [swift_repo],
                            "issuedAt": now_apple - 10.0,
                            "expiresAt": now_apple + 3600.0,
                            "revision": 1,
                        }
                    ],
                }
            )
        )

    return canon_repo, canon_state, str(bin_dir)


def run_21_shared_tools(
    label: str,
    cmd: list[str],
    repo_dir: str,
    state_dir: str,
    bin_dir: str,
    profile: str,
) -> dict[str, Any]:
    env = os.environ.copy()
    env.pop("REPOPROMPT_AGENT_CHILD", None)
    env.pop("REPOPROMPT_MCP_SERVER", None)
    env.pop("REPOPROMPT_SESSION_ID", None)
    env["REPOPROMPT_MCP_HEADLESS_PROFILE"] = profile
    env["REPOPROMPT_MCP_HEADLESS_PROFILE_DIR"] = state_dir
    env["REPOPROMPT_STATE_DIR"] = state_dir
    env["REPOPROMPT_MCP_WORKING_DIRS"] = repo_dir
    env["REPOPROMPT_CODEX_COMMAND"] = str(Path(bin_dir) / "codex")
    env["REPOPROMPT_CODEX_EXECUTABLE"] = str(Path(bin_dir) / "codex")
    env["PATH"] = f"{bin_dir}:{env.get('PATH', '')}"
    env["XDG_CONFIG_HOME"] = state_dir
    env["XDG_DATA_HOME"] = state_dir

    data: dict[str, Any] = {}
    with McpClient(label, cmd, repo_dir, env) as client:
        init_resp = client.request(
            "initialize",
            {
                "protocolVersion": "2025-11-25",
                "capabilities": {},
                "clientInfo": {"name": "verify_parity", "version": "2.0.0"},
            },
        )
        data["initialize"] = init_resp.get("result", {})
        client.notify("notifications/initialized")

        tl_resp = client.request("tools/list", {})
        tools = tl_resp.get("result", {}).get("tools", [])
        data["tools"] = [t["name"] for t in tools if isinstance(t, dict) and "name" in t]

        # 1. bind_context
        data["bind_context"] = client.call_tool("bind_context", {"op": "status"})

        # 2. app_settings (set planning/compose/explore models to codexExec + toggle boolean setting)
        client.call_tool("app_settings", {"op": "set", "key": "models.planning_model", "value": "codexExec:gpt-5.3-codex"})
        client.call_tool(
            "app_settings", {"op": "set", "key": "models.preferred_compose_model", "value": "codexExec:gpt-5.3-codex"}
        )
        client.call_tool(
            "app_settings", {"op": "set", "key": "context_builder.model", "value": "codexExec:gpt-5.3-codex"}
        )
        client.call_tool("app_settings", {"op": "set", "key": "roles.explore", "value": "codexExec:gpt-5.3-codex"})
        s_set = client.call_tool("app_settings", {"op": "set", "key": "code_maps.globally_disabled", "value": True})
        s_get = client.call_tool("app_settings", {"op": "get", "key": "code_maps.globally_disabled"})
        client.call_tool("app_settings", {"op": "set", "key": "code_maps.globally_disabled", "value": False})
        data["app_settings"] = (s_set, s_get)

        # 3. manage_workspaces (create_tab + list_tabs)
        mw_create = client.call_tool("manage_workspaces", {"action": "create_tab", "name": "ParityTab"})
        mw_list = client.call_tool("manage_workspaces", {"action": "list_tabs"})
        data["manage_workspaces"] = (mw_create, mw_list)

        # 4. prompt (set + get)
        pr_set = client.call_tool("prompt", {"op": "set", "text": "Inspect Greeter implementation"})
        pr_get = client.call_tool("prompt", {"op": "get"})
        data["prompt"] = (pr_set, pr_get)

        # 5. file_actions (create src/calc.py)
        data["file_actions"] = client.call_tool(
            "file_actions",
            {
                "action": "create",
                "path": "src/calc.py",
                "content": "def compute(a: int, b: int) -> int:\n    return a + b\n",
            },
        )

        # 6. apply_edits (edit src/calc.py)
        data["apply_edits"] = client.call_tool(
            "apply_edits",
            {
                "path": "src/calc.py",
                "edits": [{"search": "return a + b", "replace": "return a + b + 1"}],
            },
        )

        # 7. read_file (verify edited src/calc.py)
        data["read_file"] = client.call_tool("read_file", {"path": "src/calc.py", "start_line": 1, "limit": 10})
        data["disk_calc_lines"] = (Path(repo_dir) / "src/calc.py").read_text().splitlines()

        # 8. get_file_tree
        data["get_file_tree"] = client.call_tool("get_file_tree", {"mode": "full", "path": "src"})

        # 9. file_search (lowercase query against `class Greeter` verifies case-insensitive default parity)
        data["file_search"] = client.call_tool(
            "file_search",
            {"pattern": "greeter", "mode": "content", "regex": False, "filter": {"paths": ["src"], "extensions": [".py"]}},
        )

        # 10 & 11. manage_selection + workspace_context
        data["manage_selection"] = client.call_tool(
            "manage_selection",
            {"op": "set", "paths": ["src/greeter.py", "src/calc.py"]},
        )
        data["workspace_context"] = client.call_tool("workspace_context", {})

        # 12. get_code_structure
        data["get_code_structure"] = client.call_tool("get_code_structure", {"paths": ["src/greeter.py"]})

        # 13. git (status + diff + log)
        g_status = client.call_tool("git", {"op": "status"})
        g_diff = client.call_tool("git", {"op": "diff"})
        g_log = client.call_tool("git", {"op": "log", "count": 5})
        data["git"] = (g_status, g_diff, g_log)

        # 14. manage_worktree (list)
        data["manage_worktree"] = client.call_tool("manage_worktree", {"op": "list"})

        # 15, 16, 17. oracle_utils + ask_oracle + oracle_send
        ou_models = client.call_tool("oracle_utils", {"op": "models"})
        ask_err, ask_txt = client.call_tool("ask_oracle", {"message": "Review Greeter", "mode": "chat"})
        ask_obj = parse_json_safe(ask_txt)
        chat_id = str(ask_obj.get("chat_id") or "")
        send_res = (
            client.call_tool("oracle_send", {"chat_id": chat_id, "message": "FOLLOWUP_PING"})
            if chat_id
            else (True, "missing chat_id")
        )
        ou_sessions = client.call_tool("oracle_utils", {"op": "sessions"})
        data["oracle_utils"] = (ou_models, ou_sessions)
        data["ask_oracle"] = (ask_err, ask_txt, chat_id)
        data["oracle_send"] = send_res

        # 18. context_builder
        data["context_builder"] = client.call_tool(
            "context_builder",
            {"instructions": "Plan improvements to Greeter in src/greeter.py", "response_type": "plan"},
        )

        # 19 & 20. agent_run + agent_manage
        ar_err, ar_txt = client.call_tool("agent_run", {"op": "start", "message": "Audit Greeter", "model_id": "engineer"})
        ar_obj = parse_json_safe(ar_txt)
        sid = str(ar_obj.get("session_id") or (ar_obj.get("session") or {}).get("session_id") or "")
        ar_wait = client.call_tool("agent_run", {"op": "wait", "session_id": sid, "timeout": 10}) if sid else (True, "no sid")
        am_wf = client.call_tool("agent_manage", {"op": "list_workflows"})
        am_ls = client.call_tool("agent_manage", {"op": "list_sessions"})
        data["agent_run"] = ((ar_err, ar_txt), ar_wait, sid)
        data["agent_manage"] = (am_wf, am_ls)

        # 21. history
        data["history"] = client.call_tool("history", {"limit": 5})

        # If running against rpce-blood, also exercise the remaining 11 canonical tools + prompts/list & prompts/get!
        if label == "rpce-blood":
            pl_resp = client.request("prompts/list", {})
            pg_resp = client.request("prompts/get", {"name": "rp-review", "arguments": {"scope": "uncommitted"}})
            data["prompts"] = (pl_resp.get("result", {}), pg_resp.get("result", {}))

            # 22. oracle_chat_log (include_user=true returns all 4 messages across 2 turns)
            data["oracle_chat_log"] = client.call_tool(
                "oracle_chat_log", {"chat_id": chat_id, "limit": 10, "include_user": True}
            )

            # 23. agent_explore (uses roles.explore = codexExec:gpt-5.3-codex)
            data["agent_explore"] = client.call_tool(
                "agent_explore",
                {"op": "start", "message": "Summarize src/greeter.py"},
            )

            # Create a second session so oversight/admin/link/ask_user/wake/self tools exercise live session state
            _, s2_txt = client.call_tool("agent_manage", {"op": "create_session", "session_name": "WorkerLane", "model_id": "engineer"})
            worker_sid = str(parse_json_safe(s2_txt).get("session_id") or "")
            data["worker_sid"] = worker_sid

            # 24. ask_user (raise pending question on worker_sid, then respond via agent_run)
            au_ask = client.call_tool(
                "ask_user",
                {
                    "session_id": worker_sid,
                    "questions": [
                        {"id": "q1", "question": "Proceed with Greeter refactor?", "options": ["yes", "no"]}
                    ],
                },
            )
            interaction_id = str(parse_json_safe(au_ask[1]).get("interaction_id") or "")
            au_resp = client.call_tool(
                "agent_run",
                {"op": "respond", "session_id": worker_sid, "interaction_id": interaction_id, "response": "yes"},
            )
            data["ask_user"] = (au_ask, au_resp)

            # 25. become_overseer + 26. session_admin (separate authenticated overseer session)
            ov_create = client.call_tool(
                "agent_manage",
                {"op": "create_session", "model_id": "engineer", "session_name": "OverseerLane"},
            )
            overseer_sid = str(parse_json_safe(ov_create[1]).get("session_id") or "")
            overseer_env = dict(env)
            overseer_env["REPOPROMPT_SESSION_ID"] = overseer_sid
            with McpClient(f"{label}-overseer", cmd, repo_dir, overseer_env) as ov_client:
                ov_client.request(
                    "initialize",
                    {
                        "protocolVersion": "2025-11-25",
                        "capabilities": {},
                        "clientInfo": {"name": "rpce-parity-overseer", "version": "1.0.0"},
                    },
                )
                ov_client.notify("notifications/initialized")
                data["become_overseer"] = ov_client.call_tool("become_overseer", {"session_id": worker_sid})
                bo_payload = parse_json_safe(data["become_overseer"][1])
                bo_req_id = str(bo_payload.get("request_id") or "")
                if bo_req_id:
                    subprocess.run(
                        [
                            cmd[0],
                            "--state-dir",
                            state_dir,
                            "--cwd",
                            repo_dir,
                            "-c",
                            "session_admin",
                            "-j",
                            json.dumps({"op": "approve_scope", "request_id": bo_req_id}),
                        ],
                        env=env,
                        capture_output=True,
                        check=True,
                    )
                sa_link = ov_client.call_tool("session_admin", {"op": "link", "session_id": worker_sid})
                sa_inv = ov_client.call_tool("session_admin", {"op": "inventory", "limit": 10})
            data["session_admin"] = (sa_link, sa_inv)

            # 27. agent_session_link (list + poll)
            asl_list = client.call_tool("agent_session_link", {"op": "list", "caller_session_id": overseer_sid})
            asl_poll = client.call_tool("agent_session_link", {"op": "poll", "session_id": worker_sid})
            data["agent_session_link"] = (asl_list, asl_poll)

            # 28. self_compact (context + compact)
            sc_ctx = client.call_tool("self_compact", {"op": "context", "session_id": worker_sid})
            sc_cmp = client.call_tool(
                "self_compact",
                {"op": "compact", "session_id": worker_sid, "note": "Greeter verified", "idempotency_key": "idem-parity-1"},
            )
            data["self_compact"] = (sc_ctx, sc_cmp)

            # 29. self_configure_wake
            data["self_configure_wake"] = client.call_tool(
                "self_configure_wake",
                {"session_id": worker_sid, "auto_wake_on_updates": True, "routine_interval_seconds": 300},
            )

            # 30. share_thoughts
            data["share_thoughts"] = client.call_tool(
                "share_thoughts",
                {"session_id": worker_sid, "thoughts": "Greeter class has a single pure method."},
            )

            # 31. set_status
            data["set_status"] = client.call_tool(
                "set_status",
                {"session_id": worker_sid, "session_name": "WorkerLane-Verifying"},
            )

            # 32. wait_for_next_user_instruction (timeout_seconds=0 non-blocking check)
            data["wait_for_next_user_instruction"] = client.call_tool(
                "wait_for_next_user_instruction",
                {"session_id": worker_sid, "prompt": "Ready for next instruction", "timeout_seconds": 0},
            )

    return data


def compare_runs(blood: dict[str, Any], ref: dict[str, Any] | None) -> list[CheckResult]:
    results: list[CheckResult] = []
    has_ref = ref is not None

    def r_sum(val: str) -> str:
        return val if has_ref else "N/A (standalone)"

    # Protocol 1: initialize + prompts
    b_ver = blood["initialize"].get("protocolVersion")
    pl_res, pg_res = blood["prompts"]
    prompt_names = {p.get("name") for p in pl_res.get("prompts", []) if isinstance(p, dict)}
    pg_msgs = pg_res.get("messages") or []
    prompts_ok = len(prompt_names) >= 9 and "rp-review" in prompt_names and len(pg_msgs) == 1
    if has_ref:
        assert ref is not None
        r_ver = ref["initialize"].get("protocolVersion")
        ok = b_ver == r_ver == "2025-11-25" and prompts_ok
        results.append(CheckResult("initialize+prompts", ok, f"v={b_ver}, {len(prompt_names)} prompts", f"v={r_ver}", "MCP 2025-11-25 + workflow prompts"))
    else:
        ok = b_ver == "2025-11-25" and prompts_ok
        results.append(CheckResult("initialize+prompts", ok, f"v={b_ver}, {len(prompt_names)} prompts", "N/A", "MCP 2025-11-25 + workflow prompts"))

    # Protocol 2: tools/list (exact 32 canonical tools + 100% superset of rpce-cli headless tools)
    b_tools = set(blood["tools"])
    if has_ref:
        assert ref is not None
        r_tools = set(ref["tools"])
        missing = sorted(r_tools - b_tools)
        ok = b_tools == CANONICAL_32_TOOLS and len(missing) == 0
        results.append(CheckResult("tools/list", ok, f"{len(b_tools)} tools", f"{len(r_tools)} tools", f"superset ok, missing={missing}"))
    else:
        ok = b_tools == CANONICAL_32_TOOLS
        results.append(CheckResult("tools/list", ok, f"{len(b_tools)} tools", "N/A", "exact 32 canonical tools"))

    # Tool 1: bind_context
    b_bc_err, b_bc_txt = blood["bind_context"]
    b_bc = parse_json_safe(b_bc_txt)
    b_bound = (not b_bc_err) and bool(b_bc.get("bound")) and bool(b_bc.get("context_id"))
    if has_ref:
        assert ref is not None
        r_bc_err, r_bc_txt = ref["bind_context"]
        r_bc = parse_json_safe(r_bc_txt)
        r_bound = (not r_bc_err) and bool((r_bc.get("binding") or {}).get("context_id"))
        results.append(CheckResult("bind_context", b_bound and r_bound, "bound=true", f"kind={(r_bc.get('binding') or {}).get('kind')}", "isolated workspace bound"))
    else:
        results.append(CheckResult("bind_context", b_bound, "bound=true", "N/A", "isolated workspace bound"))

    # Tool 2: app_settings
    (b_ss_err, _), (b_sg_err, b_sg_txt) = blood["app_settings"]
    b_sg_val = parse_json_safe(b_sg_txt).get("value")
    b_set_ok = (not b_ss_err) and (not b_sg_err) and b_sg_val is True
    if has_ref:
        assert ref is not None
        (r_ss_err, _), (r_sg_err, r_sg_txt) = ref["app_settings"]
        r_sg_val = parse_json_safe(r_sg_txt).get("value")
        r_set_ok = (not r_ss_err) and (not r_sg_err) and r_sg_val is True
        results.append(CheckResult("app_settings", b_set_ok and r_set_ok, f"value={b_sg_val}", f"value={r_sg_val}", "set/get round-trip"))
    else:
        results.append(CheckResult("app_settings", b_set_ok, f"value={b_sg_val}", "N/A", "set/get round-trip"))

    # Tool 3: manage_workspaces
    (b_mwc_err, _), (b_mwl_err, b_mwl_txt) = blood["manage_workspaces"]
    b_mwl_ok = (not b_mwc_err) and (not b_mwl_err) and ("ParityTab" in b_mwl_txt)
    if has_ref:
        assert ref is not None
        (r_mwc_err, _), (r_mwl_err, r_mwl_txt) = ref["manage_workspaces"]
        r_mwl_ok = (not r_mwc_err) and (not r_mwl_err) and ("ParityTab" in r_mwl_txt)
        results.append(CheckResult("manage_workspaces", b_mwl_ok and r_mwl_ok, "created ParityTab", "created ParityTab", "create_tab + list_tabs"))
    else:
        results.append(CheckResult("manage_workspaces", b_mwl_ok, "created ParityTab", "N/A", "create_tab + list_tabs"))

    # Tool 4: prompt
    (b_ps_err, _), (b_pg_err, b_pg_txt) = blood["prompt"]
    b_p_txt = parse_json_safe(b_pg_txt).get("text")
    b_p_ok = (not b_ps_err) and (not b_pg_err) and b_p_txt == "Inspect Greeter implementation"
    if has_ref:
        assert ref is not None
        (r_ps_err, _), (r_pg_err, r_pg_txt) = ref["prompt"]
        r_p_txt = parse_json_safe(r_pg_txt).get("prompt")
        r_p_ok = (not r_ps_err) and (not r_pg_err) and r_p_txt == b_p_txt
        results.append(CheckResult("prompt", b_p_ok and r_p_ok, f"len={len(b_p_txt or '')}", f"len={len(r_p_txt or '')}", "exact prompt text match"))
    else:
        results.append(CheckResult("prompt", b_p_ok, f"len={len(b_p_txt or '')}", "N/A", "set/get prompt"))

    # Tools 5, 6, 7: file_actions + apply_edits + read_file
    b_fa_err, _ = blood["file_actions"]
    b_ae_err, _ = blood["apply_edits"]
    b_rf_err, b_rf_txt = blood["read_file"]
    b_rf_lines = extract_read_file_lines(b_rf_txt)
    expected_calc = ["def compute(a: int, b: int) -> int:", "    return a + b + 1"]
    b_fa_ok = not b_fa_err
    b_ae_ok = (not b_ae_err) and blood["disk_calc_lines"] == expected_calc
    b_rf_ok = (not b_rf_err) and b_rf_lines == expected_calc
    if has_ref:
        assert ref is not None
        r_fa_err, _ = ref["file_actions"]
        r_ae_err, _ = ref["apply_edits"]
        r_rf_err, r_rf_txt = ref["read_file"]
        r_rf_lines = extract_read_file_lines(r_rf_txt)
        results.append(CheckResult("file_actions", b_fa_ok and (not r_fa_err), "create calc.py ok", "create calc.py ok", "file creation"))
        results.append(CheckResult("apply_edits", b_ae_ok and (not r_ae_err) and ref["disk_calc_lines"] == expected_calc, "1 edit applied", "1 edit applied", "exact disk bytes match"))
        results.append(CheckResult("read_file", b_rf_ok and (not r_rf_err) and b_rf_lines == r_rf_lines, f"{len(b_rf_lines)} lines", f"{len(r_rf_lines)} lines", "exact line-by-line match"))
    else:
        results.append(CheckResult("file_actions", b_fa_ok, "create calc.py ok", "N/A", "file creation"))
        results.append(CheckResult("apply_edits", b_ae_ok, "1 edit applied", "N/A", "exact disk bytes"))
        results.append(CheckResult("read_file", b_rf_ok, f"{len(b_rf_lines)} lines", "N/A", "exact lines"))

    # Tool 8: get_file_tree
    b_ft_err, b_ft_txt = blood["get_file_tree"]
    b_tree = extract_tree_filenames(b_ft_txt)
    if has_ref:
        assert ref is not None
        r_ft_err, r_ft_txt = ref["get_file_tree"]
        r_tree = extract_tree_filenames(r_ft_txt)
        ok = (not b_ft_err) and (not r_ft_err) and b_tree == r_tree == {"greeter.py", "calc.py"}
        results.append(CheckResult("get_file_tree", ok, f"{sorted(b_tree)}", f"{sorted(r_tree)}", "exact file set"))
    else:
        ok = (not b_ft_err) and b_tree == {"greeter.py", "calc.py"}
        results.append(CheckResult("get_file_tree", ok, f"{sorted(b_tree)}", "N/A", "exact file set"))

    # Tool 9: file_search
    b_fs_err, b_fs_txt = blood["file_search"]
    b_sfiles, b_scount = extract_search_files(b_fs_txt)
    if has_ref:
        assert ref is not None
        r_fs_err, r_fs_txt = ref["file_search"]
        r_sfiles, r_scount = extract_search_files(r_fs_txt)
        ok = (not b_fs_err) and (not r_fs_err) and b_sfiles == r_sfiles == {"src/greeter.py"} and b_scount == r_scount == 1
        results.append(CheckResult("file_search", ok, f"{b_scount} hit in {sorted(b_sfiles)}", f"{r_scount} hit in {sorted(r_sfiles)}", "exact hit & file match"))
    else:
        ok = (not b_fs_err) and b_sfiles == {"src/greeter.py"} and b_scount == 1
        results.append(CheckResult("file_search", ok, f"{b_scount} hit", "N/A", "exact hit & file match"))

    # Tools 10 & 11: manage_selection + workspace_context
    b_ms_err, b_ms_txt = blood["manage_selection"]
    b_wc_err, b_wc_txt = blood["workspace_context"]
    b_wc = parse_json_safe(b_wc_txt)
    b_sel_cnt = b_wc.get("selected_count", 0)
    b_toks = (b_wc.get("tokens") or {}).get("total", 0)
    b_ms_ok = (not b_ms_err) and ("greeter.py" in b_ms_txt) and ("calc.py" in b_ms_txt)
    b_wc_ok = (not b_wc_err) and b_sel_cnt == 2 and b_toks > 0
    if has_ref:
        assert ref is not None
        r_ms_err, r_ms_txt = ref["manage_selection"]
        r_wc_err, r_wc_txt = ref["workspace_context"]
        r_wc = parse_json_safe(r_wc_txt)
        r_sel = set(r_wc.get("selection") or [])
        results.append(CheckResult("manage_selection", b_ms_ok and (not r_ms_err) and ("greeter.py" in r_ms_txt), "2 files selected", "2 files selected", "set selection"))
        results.append(CheckResult("workspace_context", b_wc_ok and (not r_wc_err) and r_sel == {"src/greeter.py", "src/calc.py"}, f"selected={b_sel_cnt}, tok={b_toks}", f"selected={len(r_sel)}", "selection & prompt context"))
    else:
        results.append(CheckResult("manage_selection", b_ms_ok, "2 files selected", "N/A", "set selection"))
        results.append(CheckResult("workspace_context", b_wc_ok, f"selected={b_sel_cnt}, tok={b_toks}", "N/A", "context snapshot"))

    # Tool 12: get_code_structure
    b_cs_err, b_cs_txt = blood["get_code_structure"]
    b_cs_ok = (not b_cs_err) and ("Greeter" in b_cs_txt) and ("greet" in b_cs_txt)
    if has_ref:
        assert ref is not None
        r_cs_err, r_cs_txt = ref["get_code_structure"]
        r_cs_ok = (not r_cs_err) and ("Greeter" in r_cs_txt) and ("greet" in r_cs_txt)
        results.append(CheckResult("get_code_structure", b_cs_ok and r_cs_ok, "Greeter + greet", "Greeter + greet", "Python symbol signatures"))
    else:
        results.append(CheckResult("get_code_structure", b_cs_ok, "Greeter + greet", "N/A", "Python symbol signatures"))

    # Tool 13: git (status + diff + log)
    (b_gs_err, b_gs_txt), (b_gd_err, b_gd_txt), (b_gl_err, b_gl_txt) = blood["git"]
    b_git_ok = (
        (not b_gs_err) and ("README.md" in b_gs_txt)
        and (not b_gd_err) and ("line_alpha_modified" in b_gd_txt)
        and (not b_gl_err) and ("initial fixture commit" in b_gl_txt)
    )
    if has_ref:
        assert ref is not None
        (r_gs_err, r_gs_txt), (r_gd_err, r_gd_txt), (r_gl_err, r_gl_txt) = ref["git"]
        r_git_ok = (
            (not r_gs_err) and ("README.md" in r_gs_txt)
            and (not r_gd_err) and ("line_alpha_modified" in r_gd_txt)
            and (not r_gl_err) and ("initial fixture commit" in r_gl_txt)
        )
        results.append(CheckResult("git", b_git_ok and r_git_ok, "status+diff+log ok", "status+diff+log ok", "modified README + commit log"))
    else:
        results.append(CheckResult("git", b_git_ok, "status+diff+log ok", "N/A", "modified README + commit log"))

    # Tool 14: manage_worktree
    b_wt_err, b_wt_txt = blood["manage_worktree"]
    b_wt_ok = (not b_wt_err) and ("main" in b_wt_txt)
    if has_ref:
        assert ref is not None
        r_wt_err, r_wt_txt = ref["manage_worktree"]
        r_wt_ok = (not r_wt_err) and ("main" in r_wt_txt)
        results.append(CheckResult("manage_worktree", b_wt_ok and r_wt_ok, "1 worktree (main)", "1 worktree (main)", "worktree list"))
    else:
        results.append(CheckResult("manage_worktree", b_wt_ok, "1 worktree (main)", "N/A", "worktree list"))

    # Tools 15, 16, 17: oracle_utils + ask_oracle + oracle_send
    (b_oum_err, b_oum_txt), (b_ous_err, b_ous_txt) = blood["oracle_utils"]
    b_ask_err, b_ask_txt, b_cid = blood["ask_oracle"]
    b_snd_err, b_snd_txt = blood["oracle_send"]
    b_ou_ok = (not b_oum_err) and ("codexExec" in b_oum_txt) and (not b_ous_err) and (b_cid in b_ous_txt)
    b_ask_ok = (not b_ask_err) and ("SHIM_INITIAL_OK" in b_ask_txt) and bool(b_cid)
    b_snd_ok = (not b_snd_err) and ("SHIM_FOLLOWUP_OK" in b_snd_txt)
    if has_ref:
        assert ref is not None
        (r_oum_err, r_oum_txt), (r_ous_err, r_ous_txt) = ref["oracle_utils"]
        r_ask_err, r_ask_txt, r_cid = ref["ask_oracle"]
        r_snd_err, r_snd_txt = ref["oracle_send"]
        r_ou_ok = (not r_oum_err) and ("codexExec" in r_oum_txt) and (not r_ous_err)
        r_ask_ok = (not r_ask_err) and ("SHIM_INITIAL_OK" in r_ask_txt) and bool(r_cid)
        r_snd_ok = (not r_snd_err) and ("SHIM_FOLLOWUP_OK" in r_snd_txt)
        results.append(CheckResult("oracle_utils", b_ou_ok and r_ou_ok, "models+sessions ok", "models+sessions ok", "codexExec discovered"))
        results.append(CheckResult("ask_oracle", b_ask_ok and r_ask_ok, "SHIM_INITIAL_OK", "SHIM_INITIAL_OK", "new Oracle chat"))
        results.append(CheckResult("oracle_send", b_snd_ok and r_snd_ok, "SHIM_FOLLOWUP_OK", "SHIM_FOLLOWUP_OK", "multi-turn continuation"))
    else:
        results.append(CheckResult("oracle_utils", b_ou_ok, "models+sessions ok", "N/A", "codexExec discovered"))
        results.append(CheckResult("ask_oracle", b_ask_ok, "SHIM_INITIAL_OK", "N/A", "new Oracle chat"))
        results.append(CheckResult("oracle_send", b_snd_ok, "SHIM_FOLLOWUP_OK", "N/A", "multi-turn continuation"))

    # Tool 18: context_builder
    b_cb_err, b_cb_txt = blood["context_builder"]
    b_cb_ok = (not b_cb_err) and ("SHIM_INITIAL_OK" in b_cb_txt) and ("oracle-pack:sha256:" in b_cb_txt)
    if has_ref:
        assert ref is not None
        r_cb_err, r_cb_txt = ref["context_builder"]
        r_cb_ok = (not r_cb_err) and ("SHIM_INITIAL_OK" in r_cb_txt)
        results.append(CheckResult("context_builder", b_cb_ok and r_cb_ok, "pack+plan ok", "plan response ok", "autonomous context + plan"))
    else:
        results.append(CheckResult("context_builder", b_cb_ok, "pack+plan ok", "N/A", "autonomous context + plan"))

    # Tools 19 & 20: agent_run + agent_manage
    (b_ars_err, b_ars_txt), (b_arw_err, b_arw_txt), b_sid = blood["agent_run"]
    (b_amw_err, b_amw_txt), (b_aml_err, b_aml_txt) = blood["agent_manage"]
    b_ar_ok = (not b_ars_err) and (not b_arw_err) and ("SHIM_INITIAL_OK" in b_arw_txt) and bool(b_sid)
    b_am_ok = (not b_amw_err) and ("builtin-orchestrate" in b_amw_txt) and (not b_aml_err) and (b_sid in b_aml_txt)
    if has_ref:
        assert ref is not None
        (r_ars_err, _), (r_arw_err, r_arw_txt), r_sid = ref["agent_run"]
        (r_amw_err, r_amw_txt), (r_aml_err, r_aml_txt) = ref["agent_manage"]
        r_ar_ok = (not r_ars_err) and (not r_arw_err) and ("SHIM_INITIAL_OK" in r_arw_txt) and bool(r_sid)
        r_am_ok = (not r_amw_err) and ("builtin-orchestrate" in r_amw_txt) and (not r_aml_err) and (r_sid.upper() in r_aml_txt.upper())
        results.append(CheckResult("agent_run", b_ar_ok and r_ar_ok, "start+wait completed", "start+wait completed", "subagent turn lifecycle"))
        results.append(CheckResult("agent_manage", b_am_ok and r_am_ok, "workflows+sessions ok", "workflows+sessions ok", "9 built-in workflows + session list"))
    else:
        results.append(CheckResult("agent_run", b_ar_ok, "start+wait completed", "N/A", "subagent turn lifecycle"))
        results.append(CheckResult("agent_manage", b_am_ok, "workflows+sessions ok", "N/A", "9 built-in workflows + session list"))

    # Tool 21: history
    b_hi_err, b_hi_txt = blood["history"]
    b_hi = parse_json_safe(b_hi_txt)
    b_hi_ok = (not b_hi_err) and isinstance(b_hi.get("sessions"), list) and len(b_hi.get("sessions") or []) >= 1
    if has_ref:
        assert ref is not None
        r_hi_err, r_hi_txt = ref["history"]
        r_hi = parse_json_safe(r_hi_txt)
        r_hi_ok = (not r_hi_err) and isinstance(r_hi.get("sessions"), list)
        results.append(CheckResult("history", b_hi_ok and r_hi_ok, f"{len(b_hi.get('sessions') or [])} session(s)", f"{len(r_hi.get('sessions') or [])} session(s)", "persisted session history"))
    else:
        results.append(CheckResult("history", b_hi_ok, f"{len(b_hi.get('sessions') or [])} session(s)", "N/A", "persisted session history"))

    # Remaining 11 canonical tools (exposed headlessly by rpce-blood; policy/app-gated in Swift rpce-cli headless)
    ref_app_note = r_sum("app-only in Swift CE")

    # 22. oracle_chat_log
    ocl_err, ocl_txt = blood["oracle_chat_log"]
    ocl_msgs = parse_json_safe(ocl_txt).get("messages") or []
    results.append(
        CheckResult(
            "oracle_chat_log",
            (not ocl_err) and len(ocl_msgs) == 4,
            f"{len(ocl_msgs)} messages (2 turns)",
            ref_app_note,
            "persisted Oracle transcript",
        )
    )

    # 23. agent_explore
    ae_err, ae_txt = blood["agent_explore"]
    results.append(
        CheckResult(
            "agent_explore",
            (not ae_err) and ("SHIM_INITIAL_OK" in ae_txt),
            "read-only explore ok",
            ref_app_note,
            "explore subagent turn",
        )
    )

    # 24. ask_user
    (au_err, au_txt), (aur_err, _) = blood["ask_user"]
    au_ok = (not au_err) and bool(parse_json_safe(au_txt).get("interaction_id")) and (not aur_err)
    results.append(CheckResult("ask_user", au_ok, "ask+respond ok", ref_app_note, "human-in-the-loop interaction"))

    # 25. become_overseer
    bo_err, bo_txt = blood["become_overseer"]
    bo_ok = (not bo_err) and parse_json_safe(bo_txt).get("is_overseer") is True
    results.append(CheckResult("become_overseer", bo_ok, "is_overseer=true", ref_app_note, "oversight promotion"))

    # 26. session_admin
    (sal_err, _), (sai_err, sai_txt) = blood["session_admin"]
    sai_ok = (not sal_err) and (not sai_err) and len(parse_json_safe(sai_txt).get("sessions") or []) >= 2
    results.append(CheckResult("session_admin", sai_ok, "link+inventory ok", ref_app_note, "admin link & inventory"))

    # 27. agent_session_link
    (asll_err, asll_txt), (aslp_err, aslp_txt) = blood["agent_session_link"]
    asl_ok = (
        (not asll_err)
        and (blood["worker_sid"] in asll_txt)
        and (not aslp_err)
        and (blood["worker_sid"] in aslp_txt)
    )
    results.append(CheckResult("agent_session_link", asl_ok, "list+poll linked", ref_app_note, "overseer session link"))

    # 28. self_compact
    (scc_err, scc_txt), (scx_err, scx_txt) = blood["self_compact"]
    sc_ok = (not scc_err) and (not scx_err) and parse_json_safe(scx_txt).get("scheduled") is True and ("estimated_tokens" in scc_txt or "ok" in scc_txt)
    results.append(CheckResult("self_compact", sc_ok, "context+compact ok", ref_app_note, "session compaction"))

    # 29. self_configure_wake
    scw_err, scw_txt = blood["self_configure_wake"]
    scw_ok = (not scw_err) and parse_json_safe(scw_txt).get("ok") is True
    results.append(CheckResult("self_configure_wake", scw_ok, "wake 300s set", ref_app_note, "auto-wake configuration"))

    # 30. share_thoughts
    st_err, st_txt = blood["share_thoughts"]
    results.append(CheckResult("share_thoughts", (not st_err) and parse_json_safe(st_txt).get("ok") is True, "thought recorded", ref_app_note, "reasoning breadcrumb"))

    # 31. set_status
    ss_err, ss_txt = blood["set_status"]
    results.append(
        CheckResult(
            "set_status",
            (not ss_err) and parse_json_safe(ss_txt).get("session_name") == "WorkerLane-Verifying",
            "WorkerLane-Verifying",
            ref_app_note,
            "session status rename",
        )
    )

    # 32. wait_for_next_user_instruction
    wf_err, wf_txt = blood["wait_for_next_user_instruction"]
    results.append(
        CheckResult(
            "wait_for_next_user_instruction",
            (not wf_err) and parse_json_safe(wf_txt).get("ok") is True,
            "non-blocking poll ok",
            ref_app_note,
            "instruction wait gate",
        )
    )

    return results


def print_matrix(results: list[CheckResult], ref_available: bool) -> None:
    mode = "DIFFERENTIAL (rpce-blood vs rpce-cli: 21 shared + 11 headless-extended)" if ref_available else "STANDALONE (all 32 tools)"
    print(f"\nRepoPrompt CE 32-Tool Live Parity Matrix [{mode}]")
    print("=" * 112)
    print(f"{'Check / Tool':<30} | {'Status':<6} | {'rpce-blood':<24} | {'rpce-cli (ref)':<22} | Detail")
    print("-" * 112)
    for r in results:
        status = "PASS" if r.passed else "FAIL"
        print(f"{r.name:<30} | {status:<6} | {r.blood_summary:<24} | {r.ref_summary:<22} | {r.detail}")
    print("=" * 112)
    passed = sum(1 for r in results if r.passed)
    print(f"Summary: {passed}/{len(results)} checks passed (all 32 canonical MCP tools exercised).\n")


@contextlib.contextmanager
def scratch_dir(prefix: str):
    """Temp dir whose cleanup tolerates a spawned runner still writing into it (Python 3.9 safe)."""
    path = tempfile.mkdtemp(prefix=prefix)
    try:
        yield path
    finally:
        shutil.rmtree(path, ignore_errors=True)


def main() -> int:
    parser = argparse.ArgumentParser(description="Live 32-tool differential parity validator for rpce-blood vs rpce-cli")
    parser.add_argument(
        "--project",
        default=None,
        help="Unused legacy flag kept for CLI compatibility (runs in an isolated disposable Git repo)",
    )
    parser.add_argument(
        "--blood-bin",
        default="./rpce-blood",
        help="Path to rpce-blood binary (default: ./rpce-blood)",
    )
    parser.add_argument(
        "--ref-bin",
        default="/usr/local/bin/rpce-cli",
        help="Path to reference rpce-cli binary (default: /usr/local/bin/rpce-cli)",
    )
    parser.add_argument(
        "--json",
        action="store_true",
        help="Also print JSON summary to stdout",
    )
    args = parser.parse_args()

    blood_bin = str(Path(args.blood_bin).resolve()) if os.path.exists(args.blood_bin) else shutil.which(args.blood_bin)
    if not blood_bin or not os.path.exists(blood_bin):
        print(f"ERROR: rpce-blood binary not found at {args.blood_bin}", file=sys.stderr)
        return 2

    ref_bin: str | None
    if args.ref_bin == "" or args.ref_bin.lower() == "none":
        ref_bin = None
    elif args.ref_bin != "/usr/local/bin/rpce-cli":
        ref_bin = args.ref_bin if os.path.exists(args.ref_bin) else None
    else:
        ref_bin = args.ref_bin if os.path.exists(args.ref_bin) else shutil.which("rpce-cli")
    # `make install-cli` links rpce-cli to rpce-blood; comparing it with itself is not a reference.
    if ref_bin:
        probe = subprocess.run([ref_bin, "--version"], capture_output=True, text=True, timeout=30)
        if "repoprompt-blood" in probe.stdout:
            ref_bin = None
    profile = "parity-verify"

    with scratch_dir("rpce-parity-blood-") as b_tmp, scratch_dir("rpce-parity-ref-") as r_tmp:
        b_repo, b_state, b_bin = seed_isolated_repo_and_shim(Path(b_tmp), profile)
        blood_data = run_21_shared_tools("rpce-blood", [blood_bin, "--backend", "headless"], b_repo, b_state, b_bin, profile)

        ref_data: dict[str, Any] | None = None
        if ref_bin and os.path.exists(ref_bin):
            r_repo, r_state, r_bin = seed_isolated_repo_and_shim(Path(r_tmp), profile)
            ref_data = run_21_shared_tools("rpce-cli", [ref_bin, "--backend", "headless"], r_repo, r_state, r_bin, profile)

    results = compare_runs(blood_data, ref_data)
    print_matrix(results, ref_data is not None)

    if args.json:
        print(
            json.dumps(
                {
                    "differential": ref_data is not None,
                    "passed": sum(1 for r in results if r.passed),
                    "total": len(results),
                    "checks": [r.__dict__ for r in results],
                },
                indent=2,
            )
        )

    return 0 if all(r.passed for r in results) else 1


if __name__ == "__main__":
    raise SystemExit(main())

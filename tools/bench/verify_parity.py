#!/usr/bin/env python3
"""
Live Differential Parity Validator for RepoPrompt CE (`rpce-blood` vs `rpce-cli`).

Spawns both `./rpce-blood --backend headless` and (when available) `/usr/local/bin/rpce-cli --backend headless`
against a target project directory (default: current repository root), sends identical MCP
JSON-RPC 2.0 sequences (`initialize`, `notifications/initialized`, `tools/list`, `get_file_tree`,
`file_search`, `read_file`, `manage_selection`, `workspace_context`, `get_code_structure`), and validates
structural parity across every check.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from dataclasses import dataclass
from pathlib import Path
from typing import Any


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
    """Unwrap double-encoded JSON string payloads emitted by reference rpce-cli."""
    stripped = raw.strip()
    if stripped.startswith('"') and stripped.endswith('"'):
        try:
            decoded = json.loads(stripped)
            if isinstance(decoded, str):
                return decoded
        except json.JSONDecodeError:
            pass
    return raw


def extract_tree_filenames(tree_text: str) -> set[str]:
    """Extract normalized non-dotfile entry names from either box-drawing or indented tree output."""
    text = maybe_unwrap_json_string(tree_text)
    names: set[str] = set()
    for line in text.splitlines():
        cleaned = re.sub(r"^[\s│├└─]+", "", line).strip()
        if not cleaned or cleaned.endswith("/"):
            continue
        # Strip selection/codemap markers (` *`, ` +`) and optional size/token annotations
        cleaned = re.sub(r"\s+[*+]$", "", cleaned)
        cleaned = cleaned.split()[0]
        if cleaned.startswith("."):
            continue
        names.add(cleaned)
    return names


def extract_search_files(search_text: str) -> tuple[set[str], int | None]:
    """Extract matched file paths and total match count from either JSON or human-formatted search output."""
    stripped = search_text.strip()
    if stripped.startswith("{"):
        try:
            obj = json.loads(stripped)
            files = {m["path"] for m in obj.get("matches", []) if isinstance(m, dict) and "path" in m}
            count = obj.get("count")
            return files, int(count) if isinstance(count, int) else len(obj.get("matches", []))
        except json.JSONDecodeError:
            pass

    files: set[str] = set()
    total_count: int | None = None
    m_hdr = re.search(r"showing\s+\d+\s+of\s+(\d+)", search_text)
    if m_hdr:
        total_count = int(m_hdr.group(1))
    for line in search_text.splitlines():
        # rpce-blood emits `pkg/core/lib.blood:` headers before indented `  467: ...` lines
        if line and not line[0].isspace() and line.endswith(":") and not line.startswith("Content matches"):
            files.add(line[:-1].strip())
    return files, total_count


def extract_read_file_lines(read_text: str) -> list[str]:
    """Extract raw line content from either numbered (`   1 | ...`) or JSON-string `read_file` output."""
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


def extract_workspace_context_selection(ctx_text: str, project_root: str) -> tuple[set[str], int]:
    """Extract selected file paths (relative to project_root) and positive token/count signal."""
    obj = json.loads(ctx_text)
    selected: set[str] = set()
    # Reference rpce-cli returns `{"selection": ["pkg/core/package.blood"], ...}`
    if isinstance(obj.get("selection"), list):
        for p in obj["selection"]:
            if isinstance(p, str):
                selected.add(p)
    # rpce-blood returns `{"selected_count": N, "tokens": {"total": T}, ...}`
    sel_count = obj.get("selected_count")
    if isinstance(sel_count, int):
        count = sel_count
    else:
        count = len(selected)
    return selected, count


def run_sequence(
    label: str,
    cmd: list[str],
    project_root: str,
    state_dir: str,
    struct_target: str,
) -> dict[str, Any]:
    env = os.environ.copy()
    env["REPOPROMPT_STATE_DIR"] = state_dir
    env["REPOPROMPT_MCP_WORKING_DIRS"] = project_root
    env["XDG_CONFIG_HOME"] = state_dir
    env["XDG_DATA_HOME"] = state_dir

    data: dict[str, Any] = {}
    with McpClient(label, cmd, project_root, env) as client:
        init_resp = client.request(
            "initialize",
            {
                "protocolVersion": "2025-11-25",
                "capabilities": {},
                "clientInfo": {"name": "verify_parity", "version": "1.0.0"},
            },
        )
        data["initialize"] = init_resp.get("result", {})
        client.notify("notifications/initialized")

        tl_resp = client.request("tools/list", {})
        tools = tl_resp.get("result", {}).get("tools", [])
        data["tools"] = [t["name"] for t in tools if isinstance(t, dict) and "name" in t]

        # Bind/ensure workspace points at `project_root` (best-effort; rpce-cli auto-binds via WORKING_DIRS).
        data["bind_status"] = client.call_tool("bind_context", {"op": "status"})

        data["get_file_tree"] = client.call_tool("get_file_tree", {"mode": "full", "path": "pkg/core"})
        data["file_search"] = client.call_tool(
            "file_search",
            {
                "pattern": "wildmatch",
                "mode": "content",
                "filter": {"paths": ["pkg/core"], "extensions": [".blood"]},
            },
        )
        data["read_file"] = client.call_tool(
            "read_file",
            {"path": "pkg/core/package.blood", "start_line": 1, "limit": 10},
        )
        data["manage_selection"] = client.call_tool(
            "manage_selection",
            {"op": "set", "paths": ["pkg/core/package.blood"]},
        )
        data["workspace_context"] = client.call_tool("workspace_context", {})
        data["get_code_structure"] = client.call_tool(
            "get_code_structure",
            {"paths": [struct_target]},
        )
    return data


def compare_runs(
    blood: dict[str, Any],
    ref: dict[str, Any] | None,
    project_root: str,
    struct_target: str,
) -> list[CheckResult]:
    results: list[CheckResult] = []

    # 1. initialize handshake
    b_ver = blood["initialize"].get("protocolVersion")
    if ref is not None:
        r_ver = ref["initialize"].get("protocolVersion")
        ok = b_ver == "2025-11-25" and r_ver == "2025-11-25"
        results.append(CheckResult("initialize", ok, f"v={b_ver}", f"v={r_ver}", "negotiated protocolVersion"))
    else:
        ok = b_ver == "2025-11-25"
        results.append(CheckResult("initialize", ok, f"v={b_ver}", "N/A (standalone)", "negotiated protocolVersion"))

    # 2. tools/list catalog overlap (every headless tool exposed by reference rpce-cli must exist in rpce-blood)
    b_tools = set(blood["tools"])
    if ref is not None:
        r_tools = set(ref["tools"])
        missing = sorted(r_tools - b_tools)
        overlap = len(b_tools & r_tools)
        ok = len(b_tools) == 32 and len(missing) == 0
        detail = f"overlap={overlap}/{len(r_tools)}, missing={missing}"
        results.append(CheckResult("tools/list", ok, f"{len(b_tools)} tools", f"{len(r_tools)} tools", detail))
    else:
        ok = len(b_tools) == 32
        results.append(CheckResult("tools/list", ok, f"{len(b_tools)} tools", "N/A", "exact 32 canonical tools"))

    # 3. get_file_tree path set equality on pkg/core (non-dotfile entries)
    b_err, b_tree_txt = blood["get_file_tree"]
    b_files = extract_tree_filenames(b_tree_txt)
    if ref is not None:
        r_err, r_tree_txt = ref["get_file_tree"]
        r_files = extract_tree_filenames(r_tree_txt)
        ok = (not b_err) and (not r_err) and b_files == r_files and len(b_files) > 0
        detail = f"files={sorted(b_files)}" if ok else f"blood={sorted(b_files)} vs ref={sorted(r_files)}"
        results.append(CheckResult("get_file_tree", ok, f"{len(b_files)} files", f"{len(r_files)} files", detail))
    else:
        expected = {"AGENTS.md", "lib.blood", "lib_tests.blood", "package.blood"}
        ok = (not b_err) and expected.issubset(b_files)
        results.append(CheckResult("get_file_tree", ok, f"{len(b_files)} files", "N/A", f"files={sorted(b_files)}"))

    # 4. file_search matched file-set & match count equality
    b_err, b_search_txt = blood["file_search"]
    b_sfiles, b_scount = extract_search_files(b_search_txt)
    if ref is not None:
        r_err, r_search_txt = ref["file_search"]
        r_sfiles, r_scount = extract_search_files(r_search_txt)
        ok = (not b_err) and (not r_err) and b_sfiles == r_sfiles and b_scount == r_scount and len(b_sfiles) > 0
        detail = f"files={sorted(b_sfiles)}, matches={b_scount}"
        results.append(
            CheckResult(
                "file_search",
                ok,
                f"{len(b_sfiles)} files / {b_scount} hits",
                f"{len(r_sfiles)} files / {r_scount} hits",
                detail,
            )
        )
    else:
        ok = (not b_err) and {"pkg/core/lib.blood", "pkg/core/lib_tests.blood"}.issubset(b_sfiles)
        results.append(
            CheckResult("file_search", ok, f"{len(b_sfiles)} files / {b_scount} hits", "N/A", f"files={sorted(b_sfiles)}")
        )

    # 5. read_file exact line-slice content equality
    b_err, b_read_txt = blood["read_file"]
    b_lines = extract_read_file_lines(b_read_txt)
    disk_lines = (Path(project_root) / "pkg/core/package.blood").read_text().splitlines()[:10]
    if ref is not None:
        r_err, r_read_txt = ref["read_file"]
        r_lines = extract_read_file_lines(r_read_txt)
        ok = (not b_err) and (not r_err) and b_lines == r_lines == disk_lines
        detail = f"{len(b_lines)} exact lines match" if ok else f"blood={b_lines!r} vs ref={r_lines!r}"
        results.append(CheckResult("read_file", ok, f"{len(b_lines)} lines", f"{len(r_lines)} lines", detail))
    else:
        ok = (not b_err) and b_lines == disk_lines
        results.append(CheckResult("read_file", ok, f"{len(b_lines)} lines", "N/A", "exact match with disk"))

    # 6. manage_selection set + workspace_context inclusion & token parity
    b_sel_err, b_sel_txt = blood["manage_selection"]
    b_ctx_err, b_ctx_txt = blood["workspace_context"]
    _, b_sel_count = extract_workspace_context_selection(b_ctx_txt, project_root)
    b_ctx_obj = json.loads(b_ctx_txt)
    b_tokens = (b_ctx_obj.get("tokens") or {}).get("total", 0)
    b_sel_ok = (not b_sel_err) and ("package.blood" in b_sel_txt)
    if ref is not None:
        r_sel_err, r_sel_txt = ref["manage_selection"]
        r_ctx_err, r_ctx_txt = ref["workspace_context"]
        r_sel_set, r_sel_count = extract_workspace_context_selection(r_ctx_txt, project_root)
        r_sel_ok = (not r_sel_err) and ("package.blood" in r_sel_txt)
        ok_sel = b_sel_ok and r_sel_ok
        results.append(
            CheckResult(
                "manage_selection",
                ok_sel,
                "set package.blood ok" if b_sel_ok else "err",
                "set package.blood ok" if r_sel_ok else "err",
                "selection mutation parity",
            )
        )
        ok_ctx = (
            (not b_ctx_err)
            and (not r_ctx_err)
            and b_sel_count == r_sel_count == 1
            and b_tokens > 0
            and ("pkg/core/package.blood" in r_sel_set)
        )
        results.append(
            CheckResult(
                "workspace_context",
                ok_ctx,
                f"selected={b_sel_count}, tokens={b_tokens}",
                f"selected={r_sel_count}, paths={sorted(r_sel_set)}",
                "selection count & token reporting",
            )
        )
    else:
        results.append(
            CheckResult("manage_selection", b_sel_ok, "set package.blood ok" if b_sel_ok else "err", "N/A", "standalone")
        )
        ok_ctx = (not b_ctx_err) and b_sel_count == 1 and b_tokens > 0
        results.append(
            CheckResult("workspace_context", ok_ctx, f"selected={b_sel_count}, tokens={b_tokens}", "N/A", "standalone")
        )

    # 7. get_code_structure
    b_st_err, b_st_txt = blood["get_code_structure"]
    b_has_sig = (not b_st_err) and (len(b_st_txt.strip()) > 0)
    if ref is not None:
        r_st_err, r_st_txt = ref["get_code_structure"]
        r_ok = (not r_st_err) and (len(r_st_txt.strip()) > 0)
        ok_st = b_has_sig and r_ok
        results.append(
            CheckResult(
                "get_code_structure",
                ok_st,
                f"{len(b_st_txt)} chars ({Path(struct_target).name})",
                f"{len(r_st_txt)} chars ({Path(struct_target).name})",
                "both returned non-error structure response",
            )
        )
    else:
        results.append(
            CheckResult("get_code_structure", b_has_sig, f"{len(b_st_txt)} chars", "N/A", f"target={struct_target}")
        )

    return results


def print_matrix(results: list[CheckResult], ref_available: bool) -> None:
    mode = "DIFFERENTIAL (rpce-blood vs rpce-cli)" if ref_available else "STANDALONE (rpce-blood only)"
    print(f"\nRepoPrompt CE Live Parity Matrix [{mode}]")
    print("=" * 98)
    print(f"{'Check':<20} | {'Status':<6} | {'rpce-blood':<26} | {'rpce-cli (ref)':<26} | Detail")
    print("-" * 98)
    for r in results:
        status = "PASS" if r.passed else "FAIL"
        print(f"{r.name:<20} | {status:<6} | {r.blood_summary:<26} | {r.ref_summary:<26} | {r.detail}")
    print("=" * 98)
    passed = sum(1 for r in results if r.passed)
    print(f"Summary: {passed}/{len(results)} checks passed.\n")


def main() -> int:
    parser = argparse.ArgumentParser(description="Live differential parity validator for rpce-blood vs rpce-cli")
    parser.add_argument(
        "--project",
        default=str(Path(__file__).resolve().parents[2]),
        help="Target project directory (default: repo root)",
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

    project_root = str(Path(args.project).resolve())
    blood_bin = str(Path(args.blood_bin).resolve()) if os.path.exists(args.blood_bin) else shutil.which(args.blood_bin)
    if not blood_bin or not os.path.exists(blood_bin):
        print(f"ERROR: rpce-blood binary not found at {args.blood_bin}", file=sys.stderr)
        return 2

    ref_bin = args.ref_bin if os.path.exists(args.ref_bin) else shutil.which("rpce-cli")
    struct_target = "tools/bench/verify_parity.py" if (Path(project_root) / "tools/bench/verify_parity.py").exists() else "pkg/core/lib.blood"

    with tempfile.TemporaryDirectory(prefix="rpce-parity-blood-") as blood_state, tempfile.TemporaryDirectory(
        prefix="rpce-parity-ref-"
    ) as ref_state:
        blood_data = run_sequence("rpce-blood", [blood_bin, "--backend", "headless"], project_root, blood_state, struct_target)
        ref_data: dict[str, Any] | None = None
        if ref_bin and os.path.exists(ref_bin):
            ref_data = run_sequence("rpce-cli", [ref_bin, "--backend", "headless"], project_root, ref_state, struct_target)

    results = compare_runs(blood_data, ref_data, project_root, struct_target)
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

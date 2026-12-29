#!/usr/bin/env python3
"""Write the generated benchmark tables into README.md, between the BENCH-TABLES markers.

  python3 tools/bench/render_readme.py --mac mac.json --linux linux.json \\
      --mac-worktrees wt-mac.json --linux-worktrees wt-linux.json

`--mac` and `--linux` come from bench_tools.py, the worktree files from bench_worktree.py.
"""

import argparse
import json
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from bench_tools import SAME_WORK  # noqa: E402

START, END = "<!-- BENCH-TABLES -->", "<!-- /BENCH-TABLES -->"
HIGHLIGHTS = [
    ("file_search", "literal content"), ("file_search", "regex, *.swift"), ("file_search", "path"),
    ("read_file", "whole 152 KB file"), ("apply_edits", "search and replace"), ("git", "log 20"),
    ("manage_worktree", "create (4,122 files)"), ("agent_run", "start and finish"),
    ("git", "show HEAD"), ("git", "diff patches"), ("agent_run", "cancel"),
]


def ms(v: float) -> str:
    return f"{v:.2f}" if v < 10 else f"{v:.1f}" if v < 100 else f"{v:,.0f}"


def main() -> None:
    ap = argparse.ArgumentParser()
    for flag in ("--mac", "--linux", "--mac-worktrees", "--linux-worktrees"):
        ap.add_argument(flag, required=True, type=lambda p: json.loads(Path(p).read_text()))
    ap.add_argument("--readme", default="README.md", type=Path)
    a = ap.parse_args()
    mac = {(r["tool"], r["label"]): r for r in a.mac["results"]}
    linux = {(r["tool"], r["label"]): r for r in a.linux["results"]}

    def same(key):
        return key[1] in SAME_WORK.get(key[0], []) and mac[key]["rpce-cli"]["status"] == "ok"

    def cell(result):
        if result["status"] == "ok":
            return f'{ms(result["median_ms"])} ({ms(result["p95_ms"])})'
        return "refused"

    out = ["### Selected operations, same work on both", "",
           "| Operation | `rpce-blood` | `rpce-cli` | Result |", "| :--- | ---: | ---: | :--- |"]
    for key in HIGHLIGHTS:
        if not same(key):
            raise SystemExit(f"{key} is not comparable")
        b, c = mac[key]["rpce-blood"]["median_ms"], mac[key]["rpce-cli"]["median_ms"]
        verdict = "about the same" if max(b, c) / min(b, c) < 1.15 else f"{c / b:.1f}x faster" if b < c else f"**{b / c:.1f}x slower**"
        out.append(f"| `{key[0]}` {key[1]} | {ms(b)} ms | {ms(c)} ms | {verdict} |")

    out += ["", "### Worktree creation", "",
            "`manage_worktree op=create`, from process start to a clean checkout, median in milliseconds.", "",
            "| Filesystem | Files | `v0.11.0` | `v0.12.1` | `v0.12.1`, Git forced (`SAP_NO_CLONE=1`) |",
            "| :--- | ---: | ---: | ---: | ---: |"]
    rows = {(r["fs"], r["files"], r["build"]): r for r in a.mac_worktrees + a.linux_worktrees}
    for fs, files in dict.fromkeys((r["fs"], r["files"]) for r in a.mac_worktrees + a.linux_worktrees):
        def wt(build, fs=fs, files=files):
            r = rows.get((fs, files, build))
            return "—" if r is None else f'{ms(r["median_ms"])} ({"Sap" if r["backend"] == "sap" else "Git"})'
        if fs == "host":  # the macOS run has no v0.11.0 column
            out.append(f"| macOS APFS | {files:,} | — | {wt('sap')} | {wt('sap+git')} |")
        else:
            out.append(f"| Linux {fs} | {files:,} | {wt('v0.11.0')} | {wt('v0.12.1')} | {wt('v0.12.1+git')} |")

    ok_mac = sum(r["rpce-blood"]["status"] == "ok" for r in mac.values())
    tools = len({k[0] for k in mac})
    out += ["", f"### All {len(mac)} operations across {tools} tools", "",
            f"{ok_mac} succeeded and were timed; {len(mac) - ok_mac} were refused. Times are median (p95) milliseconds "
            "for one request on a running MCP server. `≠` means `rpce-cli` has the tool but was not compared, because it "
            "refused the call here or did different work. `–` means `rpce-cli` has no such tool.", "",
            "<details>", "<summary>Show every operation</summary>", "",
            "| Tool | Operation | `rpce-blood` macOS | `rpce-cli` macOS | `rpce-blood` Linux |",
            "| :--- | :--- | ---: | ---: | ---: |"]
    for key, row in mac.items():
        ref = row["rpce-cli"]
        ref_cell = cell(ref) if same(key) else "–" if ref["status"] == "absent" else "≠"
        label = re.sub(r"\*", r"\\*", key[1])
        out.append(f'| `{key[0]}` | {label} | {cell(row["rpce-blood"])} | {ref_cell} | {cell(linux[key]["rpce-blood"])} |')
    out += ["", "</details>"]

    text = a.readme.read_text()
    head, rest = text.split(START, 1)
    a.readme.write_text(f"{head}{START}\n" + "\n".join(out) + f"\n{END}{rest.split(END, 1)[1]}")


if __name__ == "__main__":
    main()

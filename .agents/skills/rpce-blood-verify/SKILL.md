---
name: rpce-blood-verify
description: Run Blood 0.0.22 typechecking, ownership, lint, unit/formal-verification tests, bandage architectural gates, release builds, and MCP smoke checks for rpce-blood changes. Use before committing, opening a PR, or finishing edits across pkg/* or cli/*.
---

# `rpce-blood` Verification Workflow

Validate changes to `rpce-blood` from the narrowest package boundary up to the full workspace pipeline, enforcing Blood `0.0.22` language rules and the 12-package DAG in `bandage.toml`.

## Environment Prerequisite

Ensure the pinned Blood `0.0.22` compiler is on `PATH`:

```bash
export PATH="$HOME/.blood/bin:$PATH"
blood --version
```

If another agent or edit is in progress in a sibling package, pass an isolated compiler database (`--db /tmp/blood-<task>.db`) so concurrent sessions never contend on `.blood/`.

## Step 1: Blood `0.0.22` Language & Boundary Checklist

Before running heavy builds, confirm all edited `.blood` files obey workspace invariants:

- **No `let mut`**: every `let` binding is reassignable by default (`let x = 0`, never `let mut x = 0`). Use `mut` only on function parameters and call-site arguments (`fn push(mut out: Bytes)` / `push(mut out)`).
- **No block comments (`/* ... */`)**: use `//` and `///` line comments exclusively.
- **No `self` parameter name**: name receiver parameters descriptively (`doc: SettingsDocument`, `options: SkillManageOptions`, `mut out: std.bytes.Bytes`).
- **Dot-prefixed enum variants**: write `.Some(v)` / `.None` and `.Ok(v)` / `.Err(e)`, matching via `is .Some(v)` or `match`.
- **Minimal capabilities & 12-package DAG**: declare exact `needs { ... }` and `fails { ... }`, keep `package.blood` grants minimal, and respect layer boundaries (`rp_core` -> `rp_fs` / `rp_settings` / `rp_vcs` / `rp_workflows` -> `rp_codemap` / `rp_providers` -> `rp_context` / `rp_agents` -> `rp_oracle` -> `rp_mcp` -> `rp_cli`).

## Step 2: Focused Inner-Loop Checks (Fastest Signal)

Run typecheck, ownership verification, unit/property/model tests, and lint on the touched package(s) first:

```bash
blood check pkg/<name>
blood test pkg/<name>/<name>_tests.blood
blood lint pkg/<name>
```

Prefer deterministic `provide { std.sys.MemFs, std.sys.Env.Test }` harnesses for filesystem and environment tests so tests never touch real user state (`$HOME`, `~/.agents/skills`, `~/.codex`, or `$REPOPROMPT_STATE_DIR`).

## Step 3: Workspace-Wide Gates & Bandage Audit

Once the focused package passes, run the workspace gates:

```bash
# Typecheck + all tests + zero non-advice lint warnings
blood check && blood test && make lint

# Dead-code, unused-symbol, duplication (<= 3.0%), complexity (<= 25), and DAG boundary checks
make bandage

# Branch delta audit against origin/main (fails on any newly introduced warning/error)
make bandage-audit
```

If `bandage` is not yet installed locally, run `make install-bandage` first.

## Step 4: Full Release Build & Dual-Era MCP Smoke Suite

When touching `pkg/mcp`, `cli`, protocol framing, tool schemas, or cross-package wiring, run the full verification pipeline:

```bash
make verify
```

`make verify` compiles `./rpce-blood` (`--lto thin --opt 3`) and executes `./tools/ci/smoke.sh`, verifying:
- `--version` and `--help`
- `prompt op=export` workspace root confinement (`/tmp` escape rejection)
- `bind_context op=status` stable `context_id` persistence in an isolated `REPOPROMPT_STATE_DIR`
- `file_search` pre-cap extension/exclude filters and native `.blood` `get_code_structure` CodeMaps
- Modern MCP `2026-07-28` (`server/discover`, `_meta`, `resultType: "complete"`, `-32022` unsupported version) and legacy `2025-11-25` `initialize`, plus `-32600` rejection of `null` IDs and JSON-RPC batch arrays.

## Handoff Summary

Report:
1. Changed files and package layers touched.
2. Exact `blood check`, `blood test`, `blood lint`, `bandage`, and `make verify` commands run and pass counts.
3. Confirmation that `git diff --cached` has no unintended staged files and no secrets or local state paths leaked.

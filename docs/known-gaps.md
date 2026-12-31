# Known gaps

Remove an entry when you fix it.

## External release state (requires maintainer confirmation before mutating GitHub Release `v0.1.0`)

- **Published `v0.1.0` GitHub Release assets:** `v0.1.0` was published before `release.yml` checked out the exact tag ref and cross-checked existing tag assets, so:
  1. `rpce-blood-v0.1.0-macos-arm64.tar.gz` (SHA-256 `5e374dd398874c52af54e3e210bfd5ce506b675561c0365384675f5e463dad6c`, uploaded out-of-band) is attached to `v0.1.0` without an entry in `v0.1.0`'s `SHA256SUMS.txt`. (`AGENTS.md` now fails closed if a requested archive is absent from `SHA256SUMS.txt`, and `release.yml` prevents this on all future releases.)
  2. `v0.1.0` Linux tarballs were built from `faf06ea` rather than `16d3ca0` (workflow/Docker-only diff). Cutting `v0.2.0` from `main` supersedes `v0.1.0` as `/releases/latest`.

## Not proven in hosted CI

- **Live side-by-side comparison with Swift `rpce-cli` requires macOS.** CI runs `python3 ./tools/bench/verify_parity.py --ref-bin none` (standalone verification of all 32 tools) and `@anomaly/tear` on Linux `x86_64` and `arm64`, while full side-by-side differential comparison against `/usr/local/bin/rpce-cli` runs on developer macOS machines (`make parity`).
- **macOS has no hosted GitHub Actions runner job** (kept Linux-only intentionally to avoid macOS runner queues). The [focused sanitizer checks](testing.md#other-blood-test-modes) passed locally on macOS `arm64` with Blood `0.0.24`.

## Context Builder

- **Heuristic discovery cannot read a review's scope from the instructions:** a `context_builder` review takes committed changes from the scope the discovery agent names, as `rpce-cli`'s agent selects diff artifacts. With no `context_builder.model` (or `context_builder.agent: builtin`, or a failed agent) it diffs uncommitted changes only, unless the call passes `compare`.

## Agent administration

- **13 of the 34 advertised `session_admin` operations are refused as unknown:** `reorder_pins`, `reorder_groups`, `adopt`, `set_effort`, `worktree_create`, `worktree_bind`, `worktree_unbind`, `worktree_release`, `worktree_inventory`, `merge_preview`, `merge_apply`, `undo` and `open_workspace`.
- **`session_admin` scope approval uses direct CLI commands in headless mode:** over MCP or inside an Agent session, `request_scope` and single-target `become_overseer` (without `message`) persist `pending_user_approval` requests and grant no authority until an operator approves them locally via `rpce-blood -c session_admin -j '{"op":"approve_scope","request_id":"..."}'` (or refuses them via `deny_scope`). Approval does not automatically link or dispatch a pending `become_overseer` target; call `become_overseer` again once approved to reuse the live grant, link the target, and optionally dispatch `message`. Over MCP, caller identity must come from `REPOPROMPT_SESSION_ID`; unauthenticated MCP calls fail closed and cannot enumerate or use another session's grants. Spawned provider children receive `REPOPROMPT_AGENT_CHILD=1`, which disables direct CLI operator authority as advisory defence-in-depth (not an OS sandbox if the agent has unrestricted shell access to the same state directory).
- **Non-`session_admin` agent tools only partially check delegation scopes:** `agent_run` (`steer`, `respond`), `agent_session_link` (`send`, `steer`), and `become_overseer` (with `message`) refuse driving a target that holds live delegation capabilities the caller does not dominate, and `apply_edits`/`file_actions` refuse modifying `<state_dir>/agents`. However, `agent_session_link` (`stop`, `set_model`, `retire_lane`) and `agent_manage` (`stop_session`, `cleanup_sessions`, `cleanup_subagents`) still act on session IDs without consulting `scopes.json`. Don't rely on `session_admin` scopes alone to confine an untrusted agent that also has access to those tools.

## Surf (Gemini Web)

- **The browser route depends on Gemini's page.** `pkg/surf/browser.blood` knows the two page versions Google served on 2026-12-31. A redesign shows up as `page_changed`.
- **One request at a time per profile.** Requests that share a sign-in wait for each other.
- **The thinking level is not set.** The account tested had no such control, so `-high`, `-medium` and `-low` behave the same.
- **Hemoglobin is young, unaudited and GPL-3.0.** surf runs it as a separate program; do not link it in.
- **Without `hemo`, surf uses direct requests with saved cookies.** On the account tested, Carbon and Neon stalled or failed that way.

## Performance

- **`git diff` is about 4x slower than `rpce-cli` on macOS** (237 ms against 58 ms), and `git show` about 1.7x. A diff runs six `git` processes. Part of the cost is the `/usr/bin/git` shim, which took 21 ms for `rev-parse` against 8 ms for the real binary; the rest is unprofiled.
- **Cancelling an agent takes about 175 ms**, against 2 ms in `rpce-cli`, most of it a fixed 150 ms wait between `SIGTERM` and `SIGKILL`.
- **Sap is slower than Git for small repositories on macOS too:** 230 ms against 179 ms for 246 files. At 4,122 files Sap wins, 496 ms against 863 ms.

- **Linux Sap is slower than Git for small btrfs repositories.** This repository (246 files) took about 62 ms with Sap and 42 ms with Git in an arm64 container; repositories with 800 or more files were faster with Sap. Most of the extra time is `git checkout-index` writing the tracked `.gitattributes` files, which Sap never clones. `SAP_NO_CLONE=1` forces Git.

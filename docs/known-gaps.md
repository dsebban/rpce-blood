# Known gaps

Remove an entry when you fix it.

## External release state (requires maintainer confirmation before mutating GitHub Release `v0.1.0`)

- **Published `v0.1.0` GitHub Release assets:** `v0.1.0` was published before `release.yml` checked out the exact tag ref and cross-checked existing tag assets, so:
  1. `rpce-blood-v0.1.0-macos-arm64.tar.gz` (SHA-256 `5e374dd398874c52af54e3e210bfd5ce506b675561c0365384675f5e463dad6c`, uploaded out-of-band) is attached to `v0.1.0` without an entry in `v0.1.0`'s `SHA256SUMS.txt`. (`AGENTS.md` now fails closed if a requested archive is absent from `SHA256SUMS.txt`, and `release.yml` prevents this on all future releases.)
  2. `v0.1.0` Linux tarballs were built from `faf06ea` rather than `16d3ca0` (workflow/Docker-only diff). Cutting `v0.2.0` from `main` supersedes `v0.1.0` as `/releases/latest`.

## Not proven in hosted CI

- **Live side-by-side comparison with Swift `rpce-cli` requires macOS.** CI runs `python3 ./tools/bench/verify_parity.py --ref-bin none` (standalone verification of all 32 tools) and `@anomaly/tear` on Linux `x86_64` and `arm64`, while full side-by-side differential comparison against `/usr/local/bin/rpce-cli` runs on developer macOS machines (`make parity`).
- **macOS has no hosted GitHub Actions runner job** (kept Linux-only intentionally to avoid macOS runner queues). The [focused sanitizer checks](testing.md#other-blood-test-modes) passed locally on macOS `arm64` with Blood `0.0.24`.

## Differences from `rpce-cli`

Found while benchmarking `0.12.1` against `rpce-cli` `1.10.0`.

- **`file_search` is case-sensitive by default.** `rpce-cli` ignores case. On RepoPrompt CE, searching paths for `headless` gives 13 matches instead of 62, and `directheadlessruntime` finds nothing instead of 18 lines. Pass `case_insensitive: true`.

## Agent administration

- **`session_admin` scopes are not enforced.** `request_scope` answers `granted` with every capability and no user approval, and no other operation checks a scope. Don't rely on scopes to restrict an agent.
- **14 of the 34 advertised `session_admin` operations are refused as unknown:** `attenuate`, `reorder_pins`, `reorder_groups`, `adopt`, `set_effort`, `worktree_create`, `worktree_bind`, `worktree_unbind`, `worktree_release`, `worktree_inventory`, `merge_preview`, `merge_apply`, `undo` and `open_workspace`.

## Performance

- **`git diff` is about 4x slower than `rpce-cli` on macOS** (237 ms against 58 ms), and `git show` about 1.7x. A diff runs six `git` processes. Part of the cost is the `/usr/bin/git` shim, which took 21 ms for `rev-parse` against 8 ms for the real binary; the rest is unprofiled.
- **Cancelling an agent takes about 175 ms**, against 2 ms in `rpce-cli`, most of it a fixed 150 ms wait between `SIGTERM` and `SIGKILL`.
- **Sap is slower than Git for small repositories on macOS too:** 230 ms against 179 ms for 246 files. At 4,122 files Sap wins, 496 ms against 863 ms.

- **Linux Sap is slower than Git for small btrfs repositories.** This repository (246 files) took about 62 ms with Sap and 42 ms with Git in an arm64 container; repositories with 800 or more files were faster with Sap. Most of the extra time is `git checkout-index` writing the tracked `.gitattributes` files, which Sap never clones. `SAP_NO_CLONE=1` forces Git.

# Known gaps

Remove an entry when you fix it.

## External release state (requires maintainer confirmation before mutating GitHub Release `v0.1.0`)

- **Published `v0.1.0` GitHub Release assets:** `v0.1.0` was published before `release.yml` checked out the exact tag ref and cross-checked existing tag assets, so:
  1. `rpce-blood-v0.1.0-macos-arm64.tar.gz` (SHA-256 `5e374dd398874c52af54e3e210bfd5ce506b675561c0365384675f5e463dad6c`, uploaded out-of-band) is attached to `v0.1.0` without an entry in `v0.1.0`'s `SHA256SUMS.txt`. (`AGENTS.md` now fails closed if a requested archive is absent from `SHA256SUMS.txt`, and `release.yml` prevents this on all future releases.)
  2. `v0.1.0` Linux tarballs were built from `faf06ea` rather than `16d3ca0` (workflow/Docker-only diff). Cutting `v0.2.0` from `main` supersedes `v0.1.0` as `/releases/latest`.

## Not proven in hosted CI

- **Live side-by-side comparison with Swift `rpce-cli` requires macOS.** CI runs `python3 ./tools/bench/verify_parity.py --ref-bin none` (standalone verification of all 32 tools) and `@anomaly/tear` on Linux `x86_64` and `arm64`, while full side-by-side differential comparison against `/usr/local/bin/rpce-cli` runs on developer macOS machines (`make parity`).
- **macOS has no hosted GitHub Actions runner job** (kept Linux-only intentionally to avoid macOS runner queues). The [focused sanitizer checks](testing.md#other-blood-test-modes) passed locally on macOS `arm64` with Blood `0.0.24`.

## Performance

- **Linux Sap is slower than Git for small btrfs repositories.** This repository (245 files) took about 70 ms with Sap and 48 ms with Git in an arm64 container; repositories with 800 or more files were faster with Sap. Most of the extra time is `git checkout-index` writing the tracked `.gitattributes` files, which Sap never clones. `SAP_NO_CLONE=1` forces Git.

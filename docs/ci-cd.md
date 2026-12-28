# CI, releases and Docker

## What runs

| Workflow | Trigger | Does |
| :--- | :--- | :--- |
| `.github/workflows/ci.yml` | Push to `main`, pull requests | Check, lint, test, bandage (+ PR `bandage audit --fail-on warn`), release build, smoke test, 32-tool standalone `verify_parity.py`, Tear suites (`bun run test:all` + `--plant-bug`), and container smoke test on Linux x86_64 and arm64 |
| `ci.yml` job `review` (`rpce-blood live E2E & review`) | After `ci` passes | Starts `rpce-blood auth-proxy --provider anthropic` with an ephemeral loopback token, then runs `tools/ci/dogfood-e2e.sh` and `tools/ci/review.sh` on the diff (PR base, the pushed range, or `origin/main`). Does not run on fork PRs |
| `.github/workflows/release.yml` | A `v*` tag, or by hand | Checks out exact tag ref, runs test, `--lto full` build, smoke test, archives, verified `SHA256SUMS.txt` (cross-checked against existing tag assets), GitHub release, multi-architecture image |

CI passed on both architectures for `50cdf7d` in under 3 minutes.

## Live E2E and review

The `review` job installs Blood, Claude Code and the toolchain's `blood` skill, starts `rpce-blood auth-proxy --provider anthropic` with a per-run loopback proxy token (keeping the real `ANTHROPIC_API_KEY` out of child processes), then runs the release binary under the name `rpce-blood-debug`, which turns on debug logging.

- `tools/ci/dogfood-e2e.sh <bin>` runs workflows in parallel on a 3-file Blood repo. The overseer/worker and edit/patch workflows need no model. With `ANTHROPIC_API_KEY` (proxied through `auth-proxy` in CI), a third runs `context_builder` clarify, a plan from the frozen `context_pack_ref`, and an `oracle_send` continuation. `RPCE_DOGFOOD_FAST_MODEL` overrides its model.
- `tools/ci/review.sh <bin> <compare-ref> <out.md> [<debug.log>]` asks for concrete P0/P1 defects only. The primary Oracle is `claudeCode:claude-sonnet-5-6:high` (`RPCE_REVIEW_ORACLE_MODEL`, or `RPCE_REVIEW_MODEL`). An optional second Oracle can be opted into via `RPCE_REVIEW_SECOND_ORACLE` (empty by default). `RPCE_REVIEW_DISCOVERY_MODEL` sets `context_builder.model` (`claudeCode:claude-sonnet-5-6:low` by default, running a confined read-only CLI discovery agent with deterministic heuristic fallback).
- The review fails on a bad compare ref, or when files changed but the diff did not reach the Oracle. A failed second lane or a truncated review diff (`diff_truncated: true` with `omitted_diff_count`) emits a `::warning::`.
- The job summary gets the full review and the structural debug telemetry lines. The PR comment gets a copy cut to 60,000 characters, because GitHub rejects comments over 65,536.
- The job needs the `ANTHROPIC_API_KEY` repo secret for the live E2E model lane and review, and skips the review when the secret is missing.

## What made it fast

A run went from about 14 minutes to about 2.

- **Native arm64 runners instead of emulation.** Each architecture builds its own image and pushes it by digest. A last job joins them into one tag.
- **Build once.** `Dockerfile.release` copies the binary that CI already built and tested. The full `Dockerfile` compiles from source and is for local use.
- **Cache three things:** `~/.blood` (compiler and packages), `~/.cache/blood` (workspace build database) and the bandage binary.
- **No macOS job.** This removed the longest wait, but it means macOS is only tested on developer machines.

## Pins

- Blood is pinned by version and SHA-256. `tools/ci/install-blood.sh` checks the archive before running the installer.
- Bandage is pinned by release version (`0.1.2`) and SHA-256 in `tools/ci/install-bandage.sh`.
- `package.lock` is committed.

To upgrade Blood, change `toolchain: "0.0.24"` in `workspace.blood` and the version/checksums in `ci.yml`, `release.yml`, `Dockerfile` and `install-blood.sh`.

## Failures we hit

| Symptom | Cause | Fix |
| :--- | :--- | :--- |
| `tmpdir: unbound variable` when an install script exits | The exit trap ran after the function's `local` variable was gone, under `set -u` | Do not make it `local`, and use `${tmpdir:-}` in the trap |
| The matrix was rejected | An expression inside `exclude` | A plain `include` list, or `fromJSON` for the whole list |
| Very slow release, then cancelled | Emulated arm64 build and the macOS queue | Native runners, no macOS job |

## Smoke tests

`tools/ci/smoke.sh` runs the release binary with a temporary state directory. It checks one example of each promise: version, path confinement, stable ids, search filters, both MCP eras, protocol errors, the tool count and the skill installer. It also runs `dogfood-e2e.sh` and `review.sh` offline against a mock `claude`. Run it on the exact file that you ship, on each architecture.

Keep it short (about 20 seconds). When a check fails, print the output that caused it.

## Before you trust a workflow

- **Trigger every path once**, including pull requests and tags. Never pass `--depth=0` to `git fetch` (Git rejects depth `<= 0` with exit code 128).
- **Check that a verification can fail.** On macOS, `sha256sum -c` given empty input succeeds, so always assert `grep` matched a non-empty checksum line before piping into `sha256sum -c` / `shasum -a 256 -c`.
- **A manual release must check out the tag explicitly** (`ref: ${{ inputs.tag || github.ref_name }}`), not the default branch.
- **Rebuilding a release can leave old files behind.** `release.yml` cross-checks `SHA256SUMS.txt` against any pre-existing release tarballs on the tag so no unhashed archive can remain attached.
- **Give GitHub Actions the least permission it needs.** CI here has read-only access.

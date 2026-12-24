# CI, releases and Docker

## What runs

| Workflow | Trigger | Does |
| :--- | :--- | :--- |
| `.github/workflows/ci.yml` | Push to `main`, pull requests | Check, lint, test, bandage (+ PR `bandage audit --fail-on warn`), release build, smoke test, 32-tool standalone `verify_parity.py`, Tear suites (`bun run test:all` + `--plant-bug`), and container smoke test on Linux x86_64 and arm64 |
| `ci.yml` job `review` | After `ci` passes | `tools/ci/review.sh` runs `context_builder` in review mode with `claudeCode:claude-opus-5-5` on the diff (PR base, the pushed range, or `origin/main`), using the `rpce-blood` built from that commit. Claude Code gets the toolchain's `blood` skill, a `~/.claude/CLAUDE.md` note to use it, and may run `blood guide`/`show`/`map`; the comment footer counts those lookups. It writes the review to the job summary and keeps one PR comment updated. It needs the `ANTHROPIC_API_KEY` repo secret, skips when the secret is missing, and does not run on fork PRs |
| `.github/workflows/release.yml` | A `v*` tag, or by hand | Checks out exact tag ref, runs test, build, smoke test, archives, verified `SHA256SUMS.txt` (cross-checked against existing tag assets), GitHub release, multi-architecture image |

CI passed on both architectures for `50cdf7d` in under 3 minutes.

## What made it fast

A run went from about 14 minutes to about 2.

- **Native arm64 runners instead of emulation.** Each architecture builds its own image and pushes it by digest. A last job joins them into one tag.
- **Build once.** `Dockerfile.release` copies the binary that CI already built and tested. The full `Dockerfile` compiles from source and is for local use.
- **Cache three things:** `~/.blood` (compiler and packages), `.blood` (build database) and the bandage binary.
- **No macOS job.** This removed the longest wait, but it means macOS is only tested on developer machines.

## Pins

- Blood is pinned by version and SHA-256. `tools/ci/install-blood.sh` checks the archive before running the installer.
- Bandage is pinned by commit and built from source, because it is not distributed as a binary here.
- `package.lock` is committed.

To upgrade Blood, change `toolchain: "0.0.22"` in `workspace.blood` and the version/checksums in `ci.yml`, `release.yml`, `Dockerfile` and `install-blood.sh`.

## Failures we hit

| Symptom | Cause | Fix |
| :--- | :--- | :--- |
| `tmpdir: unbound variable` when an install script exits | The exit trap ran after the function's `local` variable was gone, under `set -u` | Do not make it `local`, and use `${tmpdir:-}` in the trap |
| The matrix was rejected | An expression inside `exclude` | A plain `include` list, or `fromJSON` for the whole list |
| Very slow release, then cancelled | Emulated arm64 build and the macOS queue | Native runners, no macOS job |

## Smoke tests

`tools/ci/smoke.sh` runs the release binary with a temporary state directory. It checks one example of each promise: version, path confinement, stable ids, search filters, both MCP eras, protocol errors, the tool count and the skill installer. Run it on the exact file that you ship, on each architecture.

Keep it to a few seconds. When a check fails, print the output that caused it.

## Before you trust a workflow

- **Trigger every path once**, including pull requests and tags. Never pass `--depth=0` to `git fetch` (Git rejects depth `<= 0` with exit code 128).
- **Check that a verification can fail.** On macOS, `sha256sum -c` given empty input succeeds, so always assert `grep` matched a non-empty checksum line before piping into `sha256sum -c` / `shasum -a 256 -c`.
- **A manual release must check out the tag explicitly** (`ref: ${{ inputs.tag || github.ref_name }}`), not the default branch.
- **Rebuilding a release can leave old files behind.** `release.yml` cross-checks `SHA256SUMS.txt` against any pre-existing release tarballs on the tag so no unhashed archive can remain attached.
- **Give GitHub Actions the least permission it needs.** CI here has read-only access.

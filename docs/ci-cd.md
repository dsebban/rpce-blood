# CI, releases and Docker

## What runs

| Workflow | Trigger | Does |
| :--- | :--- | :--- |
| `.github/workflows/ci.yml` | Push to `main`, pull requests | Check, lint, test, bandage (+ PR `bandage audit --fail-on warn`), release build, smoke test, 32-tool standalone `verify_parity.py`, Tear suites (`bun run test:all` + `--plant-bug`), and container smoke test on Linux x86_64 and arm64 |
| `ci.yml` job `review` (`rpce-blood live E2E & review`) | After `ci` passes | Runs `tools/ci/dogfood-e2e.sh` with FX Blood Vercel DeepSeek when configured, then runs `tools/ci/review.sh` on the diff through an Anthropic auth-proxy with an ephemeral loopback token. Does not run on fork PRs |
| `.github/workflows/release.yml` | A `v*` tag, or by hand | Checks out exact tag ref, runs test, `--lto full` build, smoke test, archives, verified `SHA256SUMS.txt` (cross-checked against existing tag assets), GitHub release, multi-architecture image |

CI passed on both architectures for `50cdf7d` in under 3 minutes.

## Linux tarball compatibility

CI and release builds target the Ubuntu 22.04 loader (glibc 2.35) on x86_64 and arm64. The runners still use Ubuntu 24.04. `BLOOD_NO_RELR=1` tells Blood to link with `-z nopack-relative-relocs`. Before upload, `tools/ci/check-linux-abi.sh` uses GNU `readelf` to reject `DT_RELR`, `GLIBC_ABI_DT_RELR` and libc symbol requirements above `GLIBC_2.35`. Run the same check after changing the compiler or build environment:

```sh
BLOOD_NO_RELR=1 blood build rp_cli.main --lto full --opt 3 -o ./rpce-blood
./tools/ci/check-linux-abi.sh ./rpce-blood
```

This does not change published archives. If a v0.9.0 tarball reports `GLIBC_ABI_DT_RELR` not found, use the container below (it supplies its own libc) or rebuild with the command above.

## Live E2E and review

The `review` job installs Blood, Claude Code and the toolchain's `blood` skill, starts `rpce-blood auth-proxy --provider anthropic` with a per-run loopback proxy token (keeping the real `ANTHROPIC_API_KEY` out of child processes), then runs the release binary under the name `rpce-blood-debug`, which turns on debug logging.

- `tools/ci/dogfood-e2e.sh <bin>` runs workflows in parallel on a 3-file Blood repo. Three workflows run offline. With `AI_GATEWAY_API_KEY` or `VERCEL_OIDC_TOKEN`, a fourth runs `context_builder` clarify, a plan from the frozen `context_pack_ref`, and an `oracle_send` continuation via `fxBlood:vercel/deepseek/deepseek-v4.1-flash`. `RPCE_DOGFOOD_FAST_MODEL` overrides the model.
- `tools/ci/review.sh <bin> <compare-ref> <out.md> [<debug.log>]` asks for concrete P0/P1 defects only. The primary Oracle is `claudeCode:claude-sonnet-5-6:high` (`RPCE_REVIEW_ORACLE_MODEL`, or `RPCE_REVIEW_MODEL`). An optional second Oracle can be opted into via `RPCE_REVIEW_SECOND_ORACLE` (empty by default). `RPCE_REVIEW_DISCOVERY_MODEL` sets `context_builder.model` (`claudeCode:claude-sonnet-5-6:low` by default, running a confined read-only CLI discovery agent with deterministic heuristic fallback).
- The review fails on a bad compare ref, or when files changed but the diff did not reach the Oracle. A failed second lane or a truncated review diff (`diff_truncated: true` with `omitted_diff_count`) emits a `::warning::`.
- The job summary gets the full review and the structural debug telemetry lines. The PR comment gets a copy cut to 60,000 characters, because GitHub rejects comments over 65,536.
- CI supplies `AI_GATEWAY_API_KEY` only to dogfood and `ANTHROPIC_API_KEY` only to the separate diff review. If either secret is missing, that step skips its live model calls.

## Read-only PR review in another repository

Save this as `.github/workflows/review.yml` on a Linux runner with Docker and `jq`. Use it for trusted, same-repository PRs only. Set the `ANTHROPIC_API_KEY` repository secret if you can send the selected code and diff to Anthropic. The stock image uses direct HTTP for both discovery and review; no Node.js or Claude Code install is needed. The result goes to the job summary, not a PR comment.

```yaml
name: PR review
on: pull_request
permissions:
  contents: read
jobs:
  review:
    if: github.event.pull_request.head.repo.full_name == github.repository
    runs-on: ubuntu-24.04
    steps:
      - uses: actions/checkout@11d5960a326750d5838078e36cf38b85af677262 # v4.4.0
        with:
          fetch-depth: 0
          persist-credentials: false
      - name: Review the PR diff
        shell: bash
        env:
          IMAGE: ghcr.io/dsebban/rpce-blood@sha256:c9dbff2ad22f42e8b0612f351f25e111218cf108e90005aa3d946b3b088c4116 # v0.9.0
          BASE_SHA: ${{ github.event.pull_request.base.sha }}
          ANTHROPIC_API_KEY: ${{ secrets.ANTHROPIC_API_KEY }}
        run: |
          set -euo pipefail
          if [[ -z "$ANTHROPIC_API_KEY" ]]; then
            echo '::notice::No Anthropic key; skipping review'
            exit 0
          fi
          git cat-file -e "${BASE_SHA}^{commit}"
          state=$(mktemp -d "$RUNNER_TEMP/rpce.XXXXXXXX")
          trap 'rm -rf -- "$state"' EXIT
          run=(docker run --rm --read-only --user "$(id -u):$(id -g)"
               -v "$GITHUB_WORKSPACE:/workspace:ro" -v "$state:/state:rw"
               -e HOME=/state -e REPOPROMPT_STATE_DIR=/state)
          setup() {
            "${run[@]}" --network none "$IMAGE" --raw-json -c "$1" -j "$2" | jq -e '.ok' >/dev/null
          }
          setup bind_context '{"op":"bind","working_dirs":["/workspace"]}'
          setup app_settings '{"op":"set","key":"models.planning_model","value":"anthropic/claude-sonnet-5-6"}'
          setup app_settings '{"op":"set","key":"context_builder.model","value":"anthropic/claude-haiku-4-5"}'
          args=$(jq -nc --arg base "$BASE_SHA" '{response_type:"review", compare:$base,
            instructions:"Review this PR for correctness and security defects. Cite file and line."}')
          "${run[@]}" -e ANTHROPIC_API_KEY "$IMAGE" --raw-json -c context_builder -j "$args" |
            jq -er 'if .ok and .included_git_diff and (.diff_truncated | not)
              and (.omitted_diff_count // 0) == 0 and (.policy_excluded_diff_count // 0) == 0
              and (.response | length > 0) then .response
              else error("Missing review or incomplete PR diff") end' >> "$GITHUB_STEP_SUMMARY"
```

- Full checkout includes the PR base commit. Compare the checked-out merge against that SHA, not a moving branch. No second `git fetch` needs credentials.
- Each `docker run --rm` starts fresh. Bind the **same** private host directory to `/state` on every call, and set `REPOPROMPT_STATE_DIR` to the **container** path. A host `/tmp` path alone loses settings between calls. Never mount all of `RUNNER_TEMP`. Matching the runner UID/GID keeps both the checkout and the private state directory accessible without running as root.
- If you pass a Docker wrapper as the binary to `tools/ci/review.sh`, that script binds the host `$PWD` and creates its own state directory. Use `-v "$PWD:$PWD:ro" -w "$PWD" -v "$REPOPROMPT_STATE_DIR:/state:rw" -e REPOPROMPT_STATE_DIR=/state` in the wrapper. Set `RPCE_REVIEW_ORACLE_MODEL` and `RPCE_REVIEW_DISCOVERY_MODEL` to the HTTP IDs above instead of the CLI defaults.
- To upgrade the pin, inspect `docker buildx imagetools inspect ghcr.io/dsebban/rpce-blood:v0.9.0` with the desired tag. Copy the top-level multi-architecture digest, not a platform-specific digest.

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

To upgrade Blood, change the toolchain pin in `workspace.blood`, regenerate the lockfiles, and update the version and checksums in `ci.yml`, `release.yml`, `Dockerfile` and `install-blood.sh`.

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
- **Give GitHub Actions the least permission it needs.** Only the live review job needs `pull-requests: write` to post a comment. The summary-only example needs just `contents: read`.

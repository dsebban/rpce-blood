# rpce-blood

[![CI](https://github.com/dsebban/rpce-blood/actions/workflows/ci.yml/badge.svg)](https://github.com/dsebban/rpce-blood/actions/workflows/ci.yml)
[![Release](https://github.com/dsebban/rpce-blood/actions/workflows/release.yml/badge.svg)](https://github.com/dsebban/rpce-blood/actions/workflows/release.yml)
[![GitHub Release](https://img.shields.io/github/v/release/dsebban/rpce-blood)](https://github.com/dsebban/rpce-blood/releases)
[![License: Apache 2.0](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](LICENSE)

A 100% pure [Blood](https://github.com/anomalyco/blood) rewrite of the **RepoPrompt CE** backend, MCP server, and CLI — cross-platform (Linux `x86_64`/`arm64` and macOS `arm64`) with zero Apple-only dependencies.

> **AI Agents & Fast Setup**: See [`AGENTS.md`](AGENTS.md) for copy-paste install commands, MCP registration snippets (Claude Code, Codex, Cursor, Pi, OpenCode), model/provider configuration, and contributor rules.

## Highlights

- **Drop-in for `rpce-cli`**: the `rpce-cli` `1.10.0` command grammar (`-e`, `-c`, `-j @file`, `-d`, `-l`, `--tools-schema`, `-s`, `-i`) and all 32 canonical MCP tools, with the tools checked against the original by [`verify_parity.py`](tools/bench/verify_parity.py). Some operations and defaults still differ; see [known gaps](docs/known-gaps.md).
- **Small and fast**: a 10 MiB binary that starts in about 4 ms and used 15x less peak memory than the original in a seven-tool session. See [benchmarks](#benchmarks).
- **Linux and macOS**: `x86_64` and `arm64` Linux, and `arm64` macOS, with no Apple frameworks.
- **14-language CodeMaps**: signatures and dependency graphs (`uses`, `used_by`, `both`) for Swift, TypeScript, TSX, JavaScript, Python, Rust, Go, Java, C, C++, C#, PHP, Ruby and Blood.
- **Dual-era MCP**: protocol `2026-07-28` alongside the legacy `initialize` handshake.

## Features

### Worktrees

`manage_worktree` creates, binds and merges Git worktrees. New checkouts use [embedded Sap](vendor/sap), which clones unchanged files copy-on-write and verifies them against the requested commit, on macOS APFS and on Linux btrfs and bcachefs. Other Linux filesystems use parallel Git checkout. `SAP_NO_CLONE=1` forces ordinary Git, and the reply reports which one ran in `checkout_backend`.

### Agents

- `agent_run` starts, polls, steers and cancels agents, and `agent_explore` runs short exploration probes. Detached turns keep running after the caller returns, for up to 30 minutes by default, and report partial diagnostics if they fail.
- Agents run through `claudeCode`, `codexExec`, `openCode`, `cursor`, `grokBuild`, `antigravity`, `devin` or the built-in [FX Blood worker](vendor/fx-blood/core), which needs no separate CLI.
- Give each writing agent its own checkout with `worktree_create: true`.
- [Permissions](AGENTS.md#step-4-choose-models-modelsjson-or-app_settings): when an ACP agent such as Devin asks permission, only reads and edits inside the workspace are approved unless `permissions.acp` is `full-access`. Claude Code agents use `acceptEdits` unless `permissions.claude` is `full-access`. Actions the agent's own configuration already allows are never asked. FX Blood defaults to `--yolo`.
- `history` searches past sessions and reports time spent.

### Models and providers

- Roles (`pair`, `engineer`, `explore`, `design`), the Oracle, extra Oracle lanes and the Context Builder are set in [`~/.rpce-blood/models.json`](AGENTS.md#step-4-choose-models-modelsjson-or-app_settings) or through `app_settings`. There are no built-in model fallbacks.
- HTTP providers and CLI agents can both serve as Oracle. Custom OpenAI-compatible gateways are supported.
- Prompts put repository context first, so providers can reuse their cache across `chat`, `plan` and `review`.
- `rpce-blood auth-proxy` keeps provider keys on the host: a container calls the proxy with a per-run token instead of holding the key.

### Workflow skills

`rpce-blood skills <install|update|uninstall|status|list|render>` manages ten RepoPrompt workflows (`rp-orchestrate`, `rp-deep-swarm`, `rp-deep-plan`, `rp-optimize`, `rp-build`, `rp-review`, `rp-refactor`, `rp-investigate`, `rp-oracle-export`, `rp-reminder`), each as an MCP and a CLI variant.

### RepoPrompt CE app

`rpce-blood --app-engine` serves a search index to the RepoPrompt CE app over a private protocol.

## Quickstart

### One-Command Install onto `$PATH` (Linux `x86_64`/`arm64` & macOS `arm64`)

Install `rpce-blood`, the drop-in `rpce-cli -> rpce-blood` symlink, and global RepoPrompt workflow skills (`~/.agents/skills`) directly onto `$PATH` (`~/.local/bin`):

```sh
curl -fsSL https://raw.githubusercontent.com/dsebban/rpce-blood/main/install.sh | bash -s -- --with-skills
export PATH="$HOME/.local/bin:$PATH"
rpce-blood --version
```

Configure your primary Oracle model and register as an MCP server (full agent bootstrap guide in [`AGENTS.md`](AGENTS.md)):

```sh
rpce-blood -c app_settings -j '{"op":"set","key":"models.planning_model","value":"anthropic/claude-opus-4-6"}'
rpce-blood -c oracle_utils -j '{"op":"models"}' --raw-json
```

Or run via Docker (multi-arch `linux/amd64` + `linux/arm64`):

```sh
docker run -i --rm \
  -v "$PWD:/workspace" \
  -v rpce-state:/state \
  ghcr.io/dsebban/rpce-blood:latest --backend headless
```

See [`AGENTS.md`](AGENTS.md) for manual tarball SHA-256 verification, MCP client JSON snippets (`claude`, `codex`, `cursor`, `pi`, `opencode`), API key / local gateway setup (`~/.rpce-blood/models.json`, `credentials.json`), and Oracle model configuration.

### Deep Swarm

Use `/rp-deep-swarm` (MCP) or `/rp-deep-swarm-cli` (CLI) for [independent research and competing prototypes](docs/swarm/swarm.md). The brain runs Gemini 4 Neon XHigh through the installed, signed-in `agy acp`. Scouts and writers use the [FX Blood engine](vendor/fx-blood/core) built into `rpce-blood` with DeepSeek V4.1 Flash on OpenCode Go. They require no separate FX or OpenCode executable. When `roles.explore` differs or is unset, the workflow starts each scout with an explicit model ID without changing your profile.

Give each writer a separate checkout with `agent_run` and `worktree_create: true`. On macOS, `rpce-blood` uses [embedded Sap](vendor/sap) by default to clone eligible files on APFS and verify them against the requested commit. On Linux, Sap clones files on btrfs and bcachefs; other filesystems use parallel Git checkout. Incompatible repositories and `SAP_NO_CLONE=1` use ordinary Git checkout. Git is required; no `git-sap` installation or warm-up is needed. `manage_worktree` reports `checkout_backend` (`sap` or `git`) on creation.

**FX Blood defaults to `--yolo`, including scouts.** Use trusted workspaces: workers can run commands and write files without approval. To opt out, set `{"permissions":{"fxBlood":"auto"}}` or `"ask"` in the active [models.json](AGENTS.md#step-4-choose-models-modelsjson-or-app_settings). A permission request can fail a noninteractive turn. This setting also applies when a worker resumes.

To run DeepSeek V4.1 Flash through FX Blood's Vercel AI Gateway connector, set `context_builder` or a role in `models.json` to `fxBlood:vercel/deepseek/deepseek-v4.1-flash`. Supply a Gateway API key through `AI_GATEWAY_API_KEY` or a Vercel OIDC token through `VERCEL_OIDC_TOKEN` (takes precedence). Keep the credential out of `models.json`.

To use FX Blood's native Codex connector, run `rpce-blood fx-codex-login` in the same profile you will use for agent runs, and complete the ChatGPT sign-in in a browser on that machine. Set `context_builder` or a role in `models.json` to `fxBlood:codex/gpt-6-luna`. Model access depends on your ChatGPT account.

Fresh Context Builder requests require a working discovery model (`context_builder` in `models.json`, or `context_builder.model` in `app_settings`). If discovery fails or selects no usable files, the builder stops before changing the tab, saving a pack, or calling the Oracle. Passing `model` chooses the follow-up Oracle only. To use local ranking deliberately, set `context_builder.agent` to `builtin` in `app_settings`. Replaying a saved `context_pack_ref` skips discovery.

For normal use, supply an `opencode-go` credential or export `OPENCODE_API_KEY` or `OPENCODE_GO_API_KEY`. The optional benchmark uses isolated profiles, so export one of those variables and put `agy` on `PATH` before running it from a built checkout:

```sh
./rpce-blood skills render rp-deep-swarm --cli --cli-command rpce-blood
python3 tools/deep-swarm-bench/compare_handoffs.py --bin ./rpce-blood --out .amp/in/artifacts
```

Use numbered excerpts when the relevant lines are known and worker input is the constraint. Let scouts read files when they need to discover context. Fewer input tokens do not guarantee a faster answer or a lower bill: cache hits and Neon synthesis time vary.

The benchmark uses live provider quota. It compares two parallel scouts reading a file against receiving the same numbered excerpts, followed by Neon synthesis. It checks the tool traces, both reports, line citations and seven combined answers before comparing time and worker tokens. Each run writes private results in a fresh directory.

### Build from Source

#### Prerequisites

- **Blood `0.0.30`** (Linux `x86_64`, Linux `arm64`, or macOS `arm64`)
- On Linux: `clang`, `lld`, and `jq` (Clang 18+ on arm64)
- On macOS: Xcode Command Line Tools with Apple Clang 17+ and `jq`

Install the pinned Blood toolchain with SHA-256 verification:

```sh
./tools/ci/install-blood.sh
export PATH="$HOME/.blood/bin:$PATH"
```

### Build & Run

```sh
# Fetch locked Blood packages and build an optimized native binary
blood pkg fetch
make build

# Inspect version and tools
./rpce-blood --version
./rpce-blood --list-tools

# Run CLI commands or direct MCP tool calls
./rpce-blood -e 'tree'
./rpce-blood -c get_code_structure -j '{"paths":["pkg/core/lib.blood"]}'

# Install drop-in `rpce-blood` + `rpce-cli` symlink and managed workflow skills
make install-cli
make install-skills

# Start the headless MCP stdio server
./rpce-blood --backend headless
```

State is stored under `$REPOPROMPT_STATE_DIR` (falling back to `$XDG_DATA_HOME/repoprompt-ce` or `$HOME/.local/share/repoprompt-ce`).

## Development & Verification

This repository uses `blood` (`check`, `lint`, `test`, `bench`, `build`) together with [`bandage`](https://github.com/anveld-dev/bandage) for dead-code, architectural boundary, duplication (`<= 3.0%`), and complexity enforcement (`bandage.toml`).

```sh
# Install pinned bandage into ~/.local/bin/bandage
make install-bandage

# Run the full local verification pipeline:
# check -> lint -> test -> bandage -> build -> smoke
make verify
```

Individual targets:

| Target | Command |
| :--- | :--- |
| `make check` | Typecheck and ownership-check the workspace |
| `make lint` | Run `blood lint cli pkg` and fail on non-advice warnings/errors |
| `make test` | Run the full Blood test suite |
| `make bandage` | Run dead-code, architecture boundary, duplication, and complexity checks |
| `make bandage-audit` | Audit only PR/branch changes against `origin/main` (`--fail-on warn`) |
| `make build` | Compile release binary (`--lto full --opt 3`) to `./rpce-blood` |
| `make install-debug-cli` | Build `./rpce-blood-debug` and install isolated two-hop `~/.local/bin/rpce-blood-debug` (`make debug-cli-status` / `make uninstall-debug-cli`) |
| `make smoke` | Run end-to-end CLI and dual-era MCP stdio smoke tests in an isolated temp state dir |
| `make bench` | Run hot-path Blood benchmarks (`cli/bench.blood`) |
| `make docker-build` | Build local Docker image (`rpce-blood:local`) from `Dockerfile` |
| `make docker-smoke` | Smoke-test the Docker image (`--version`, MCP `2026-07-28` & `2025-11-25`, 32 tools) |

## Benchmarks

`rpce-blood` `0.12.1` (Blood `0.0.26`, `--lto full --opt 3`) against RepoPrompt CE `rpce-cli` `1.10.0`, on an Apple M2 Pro with 32 GiB, macOS 26.7.3. The workload is [RepoPrompt CE](https://github.com/repoprompt/repoprompt-ce) at `b5fc8e2d5` (4,122 tracked files). Linux figures come from the released `arm64` binary in a Docker VM (kernel 6.10, 8 vCPUs) on the same machine. `rpce-cli` has no Linux build.

Read them with these limits:

- This was a developer machine with other work running, not an isolated host. Treat differences under about 20% as noise.
- Models were replaced by an offline shim. `ask_oracle`, `context_builder` and agent timings show the tool's own overhead plus the shim's start-up, not model latency.
- The two programs often answer the same call differently. In headless mode `rpce-cli` ignores tree modes, caps match counts, leaves the selection out of Oracle prompts and runs no Context Builder discovery. Times are compared only where both did the same job.
- Linux btrfs ran on a loop mount and varied widely: two runs of the large-repository Git checkout gave 501 and 766 ms.
- Most small `rpce-cli` calls take about 3 ms. For sub-millisecond operations, read the ratio as "both are instant".

### Startup, size and memory (macOS)

| Metric | `rpce-blood` | `rpce-cli` | Difference |
| :--- | ---: | ---: | :--- |
| Binary size | 9.95 MiB | 150.35 MiB (74.08 MiB `arm64` slice) | 15x smaller |
| Dynamic libraries | 1 | 34 | |
| `--help` | 4.2 ms | 18.2 ms | 4.3x faster |
| Cold MCP handshake (`initialize` + `tools/list`) | 5.0 ms (32 tools) | 168 ms (21 tools) | 34x faster |
| Cold start + read 120 lines | 6.4 ms | 168 ms | 26x faster |
| Peak memory, seven-tool session | 25.6 MiB | 379 MiB | 15x less |

The memory session is `get_file_tree`, `file_search`, `read_file`, `get_code_structure`, `manage_selection` and `workspace_context`. Both received the same requests, but `rpce-cli` computes less for the last three.

<!-- BENCH-TABLES -->
### Selected operations, same work on both

| Operation | `rpce-blood` | `rpce-cli` | Result |
| :--- | ---: | ---: | :--- |
| `file_search` literal content | 180 ms | 5,990 ms | 33.2x faster |
| `file_search` regex, *.swift | 141 ms | 928 ms | 6.6x faster |
| `file_search` path | 19.0 ms | 75.0 ms | 4.0x faster |
| `read_file` whole 152 KB file | 1.19 ms | 10.4 ms | 8.8x faster |
| `apply_edits` search and replace | 0.33 ms | 5.44 ms | 16.7x faster |
| `git` log 20 | 31.4 ms | 56.1 ms | 1.8x faster |
| `manage_worktree` create (4,122 files) | 511 ms | 909 ms | 1.8x faster |
| `agent_run` start and finish | 30.9 ms | 31.8 ms | about the same |
| `git` show HEAD | 98.6 ms | 56.7 ms | **1.7x slower** |
| `git` diff patches | 237 ms | 57.5 ms | **4.1x slower** |
| `agent_run` cancel | 174 ms | 2.23 ms | **77.7x slower** |

### Worktree creation

`manage_worktree op=create`, from process start to a clean checkout, median in milliseconds.

| Filesystem | Files | `v0.11.0` | `v0.12.1` | `v0.12.1`, Git forced (`SAP_NO_CLONE=1`) |
| :--- | ---: | ---: | ---: | ---: |
| macOS APFS | 246 | — | 230 (Sap) | 179 (Git) |
| macOS APFS | 4,122 | — | 496 (Sap) | 863 (Git) |
| Linux ext4 | 246 | 42.4 (Git) | 20.2 (Git) | 19.9 (Git) |
| Linux ext4 | 4,122 | 442 (Git) | 154 (Git) | 153 (Git) |
| Linux xfs | 246 | 34.5 (Git) | 16.3 (Git) | 16.3 (Git) |
| Linux xfs | 4,122 | 418 (Git) | 146 (Git) | 146 (Git) |
| Linux btrfs | 246 | 38.5 (Git) | 62.0 (Sap) | 41.9 (Git) |
| Linux btrfs | 4,122 | 492 (Git) | 417 (Sap) | 501 (Git) |

### All 174 operations across 32 tools

159 succeeded and were timed; 15 were refused. Times are median (p95) milliseconds for one request on a running MCP server. `≠` means `rpce-cli` has the tool but was not compared, because it refused the call here or did different work. `–` means `rpce-cli` has no such tool.

<details>
<summary>Show every operation</summary>

| Tool | Operation | `rpce-blood` macOS | `rpce-cli` macOS | `rpce-blood` Linux |
| :--- | :--- | ---: | ---: | ---: |
| `bind_context` | status | 0.06 (0.12) | 3.05 (3.20) | 0.02 (0.02) |
| `bind_context` | list | 0.05 (0.08) | 3.05 (3.11) | 0.01 (0.02) |
| `bind_context` | bind | 0.35 (0.40) | 2.98 (3.10) | 0.11 (0.20) |
| `manage_workspaces` | list | 0.06 (0.07) | 3.05 (3.08) | 0.03 (0.04) |
| `manage_workspaces` | list_tabs | 0.06 (0.09) | 3.00 (3.13) | 0.08 (0.10) |
| `manage_workspaces` | create_tab | 0.40 (0.46) | 3.67 (4.27) | 0.11 (0.14) |
| `manage_workspaces` | select_tab | 0.36 (0.51) | 0.71 (0.83) | 0.15 (0.17) |
| `manage_workspaces` | close_tab | 0.30 (0.41) | 3.54 (3.70) | 0.10 (0.12) |
| `manage_workspaces` | create | 0.41 (0.45) | 4.22 (4.69) | 0.12 (0.15) |
| `manage_workspaces` | switch | 0.40 (0.46) | 0.72 (0.78) | 0.13 (0.28) |
| `manage_workspaces` | hide | 0.37 (0.47) | 2.37 (2.52) | 0.14 (0.16) |
| `manage_workspaces` | unhide | 0.36 (0.43) | 2.86 (3.03) | 0.11 (0.14) |
| `manage_workspaces` | add_folder | 0.36 (0.43) | 2.67 (3.15) | 0.15 (0.25) |
| `manage_workspaces` | remove_folder | 0.42 (0.66) | 3.16 (6.30) | 0.12 (0.23) |
| `manage_workspaces` | delete | 0.31 (0.35) | 2.70 (2.94) | 0.12 (0.16) |
| `manage_selection` | get | 49.8 (52.6) | ≠ | 24.2 (30.2) |
| `manage_selection` | set | 69.8 (73.8) | ≠ | 22.5 (25.1) |
| `manage_selection` | add | 52.4 (60.0) | ≠ | 14.3 (15.4) |
| `manage_selection` | remove | 48.7 (50.0) | ≠ | 21.5 (23.6) |
| `manage_selection` | clear | 0.39 (0.42) | ≠ | 0.12 (0.15) |
| `manage_selection` | preview | 0.86 (1.05) | ≠ | 0.79 (0.84) |
| `manage_selection` | demote | 50.0 (51.6) | ≠ | 21.9 (23.7) |
| `manage_selection` | promote | 49.0 (51.4) | ≠ | 22.0 (26.5) |
| `workspace_context` | snapshot | 50.6 (51.8) | ≠ | 23.0 (25.3) |
| `workspace_context` | export | 52.4 (54.6) | ≠ | 26.0 (29.0) |
| `workspace_context` | list_presets | 0.12 (0.14) | ≠ | 0.08 (0.09) |
| `workspace_context` | select_preset | 0.36 (0.46) | ≠ | 0.18 (0.29) |
| `prompt` | set | 0.32 (0.36) | 5.26 (5.96) | 0.07 (0.09) |
| `prompt` | get | 0.05 (0.07) | 3.05 (3.15) | 0.06 (0.07) |
| `prompt` | append | 0.35 (0.42) | 4.77 (4.98) | 0.08 (0.09) |
| `prompt` | clear | 0.33 (0.38) | 5.14 (6.61) | 0.10 (0.13) |
| `prompt` | export | 52.8 (55.0) | ≠ | 25.1 (27.2) |
| `prompt` | list_presets | 0.07 (0.12) | ≠ | 0.08 (0.09) |
| `prompt` | select_preset | 0.31 (0.39) | ≠ | 0.09 (0.11) |
| `get_file_tree` | full | 24.7 (25.4) | ≠ | 7.54 (8.56) |
| `get_file_tree` | auto | 24.2 (24.8) | ≠ | 6.84 (8.13) |
| `get_file_tree` | folders | 25.3 (31.0) | ≠ | 8.79 (9.47) |
| `get_file_tree` | selected | 41.7 (43.4) | ≠ | 17.8 (18.6) |
| `get_file_tree` | roots | 0.08 (0.10) | 3.04 (3.12) | 0.06 (0.07) |
| `get_code_structure` | one file | 0.21 (0.27) | 2.28 (3.27) | 0.08 (0.10) |
| `get_code_structure` | directory | 11.1 (12.5) | ≠ | 9.28 (10.1) |
| `get_code_structure` | expand uses | 37.7 (38.9) | ≠ | 13.7 (15.7) |
| `get_code_structure` | expand used_by | 77.0 (79.6) | ≠ | 23.3 (25.5) |
| `read_file` | whole 152 KB file | 1.19 (1.25) | 10.4 (10.6) | 0.96 (1.04) |
| `read_file` | 100 lines | 0.35 (0.41) | 3.00 (3.08) | 0.27 (0.34) |
| `read_file` | tail 50 | 0.32 (0.39) | 6.13 (6.20) | 0.21 (0.26) |
| `file_search` | literal content | 180 (183) | 5,990 (6,019) | 14.6 (14.8) |
| `file_search` | regex, \*.swift | 141 (143) | 928 (955) | 19.3 (20.1) |
| `file_search` | path | 19.0 (20.6) | 75.0 (81.3) | 5.49 (6.29) |
| `file_search` | count only | 182 (184) | ≠ | 14.8 (15.0) |
| `file_search` | content and path | 182 (185) | ≠ | 15.2 (15.4) |
| `git` | status | 59.9 (69.4) | 81.4 (87.4) | 65.2 (69.0) |
| `git` | diff summary | 192 (200) | ≠ | 15.6 (18.4) |
| `git` | diff patches | 237 (251) | 57.5 (66.5) | 19.4 (22.4) |
| `git` | log 20 | 31.4 (39.6) | 56.1 (62.5) | 1.31 (1.38) |
| `git` | show HEAD | 98.6 (107) | 56.7 (71.7) | 4.69 (4.84) |
| `git` | blame | 50.9 (62.7) | ≠ | 21.8 (22.7) |
| `file_actions` | create | 0.23 (0.29) | 5.10 (5.61) | 0.12 (0.13) |
| `file_actions` | move | 0.17 (0.24) | 5.37 (6.36) | 0.06 (0.06) |
| `file_actions` | delete | 0.42 (0.46) | ≠ | 0.12 (0.16) |
| `apply_edits` | search and replace | 0.33 (0.40) | 5.44 (5.98) | 0.08 (0.10) |
| `apply_edits` | multiple edits | 0.32 (0.37) | 5.45 (6.08) | 0.10 (0.12) |
| `apply_edits` | rewrite | 0.34 (0.39) | 5.43 (6.18) | 0.09 (0.10) |
| `manage_worktree` | list | 29.0 (31.3) | ≠ | 0.66 (0.81) |
| `manage_worktree` | show | 91.5 (93.6) | ≠ | 8.90 (10.2) |
| `manage_worktree` | create (4,122 files) | 511 (540) | 909 (938) | 308 (592) |
| `manage_worktree` | bind | 2.14 (2.87) | ≠ | 0.47 (0.94) |
| `manage_worktree` | select | 2.25 (2.88) | ≠ | 0.68 (1.94) |
| `manage_worktree` | unbind | 0.70 (0.83) | ≠ | 0.17 (0.96) |
| `manage_worktree` | merge preview | 395 (412) | ≠ | 269 (310) |
| `manage_worktree` | merge status | 116 (138) | ≠ | 498 (527) |
| `manage_worktree` | merge apply | 368 (401) | ≠ | 46.6 (303) |
| `manage_worktree` | merge continue | 185 (202) | ≠ | 23.0 (24.2) |
| `manage_worktree` | merge abort | 102 (107) | ≠ | 14.5 (15.4) |
| `app_settings` | list | 0.12 (0.14) | 2.99 (3.07) | 0.08 (0.11) |
| `app_settings` | get | 0.06 (0.08) | 3.06 (3.11) | 0.09 (0.11) |
| `app_settings` | set | 0.49 (0.57) | 3.01 (3.28) | 0.13 (0.17) |
| `app_settings` | options | 24.2 (26.8) | ≠ | 2.86 (3.01) |
| `oracle_utils` | models | 22.2 (24.6) | ≠ | 2.86 (3.15) |
| `oracle_utils` | sessions | 0.16 (0.18) | ≠ | 0.17 (0.23) |
| `ask_oracle` | new chat | 90.8 (93.3) | ≠ | 38.9 (50.3) |
| `ask_oracle` | cancel | refused | ≠ | refused |
| `oracle_send` | continue chat | 90.9 (96.5) | ≠ | 38.9 (45.5) |
| `oracle_chat_log` | read | 0.08 (0.10) | – | 0.11 (0.14) |
| `oracle_chat_log` | collect | 0.08 (0.12) | – | 0.06 (0.08) |
| `context_builder` | clarify | 268 (273) | ≠ | 75.3 (85.2) |
| `context_builder` | question | 300 (306) | ≠ | 87.3 (90.7) |
| `context_builder` | plan | 304 (308) | ≠ | 87.3 (94.1) |
| `context_builder` | review | 717 (749) | ≠ | 127 (131) |
| `agent_run` | start and finish | 30.9 (34.5) | 31.8 (37.1) | 9.81 (10.3) |
| `agent_run` | start detached | 2.00 (2.24) | 3.10 (4.62) | 5.26 (18.4) |
| `agent_run` | poll | 0.13 (0.16) | 0.66 (0.73) | 0.09 (0.10) |
| `agent_run` | wait (finished) | 0.16 (0.20) | 0.71 (0.80) | 0.07 (0.08) |
| `agent_run` | cancel | 174 (177) | 2.23 (2.31) | 156 (163) |
| `agent_explore` | start and finish | 31.9 (35.6) | – | 10.5 (12.4) |
| `agent_explore` | start detached | 2.01 (2.93) | – | 6.07 (27.9) |
| `agent_explore` | poll | 0.14 (0.16) | – | 0.06 (0.08) |
| `agent_explore` | wait (finished) | 0.15 (0.18) | – | 0.10 (0.20) |
| `agent_explore` | cancel | 202 (236) | – | 156 (162) |
| `agent_run` | steer | 33.1 (36.0) | ≠ | 9.57 (11.2) |
| `agent_run` | respond | 1.86 (2.01) | ≠ | 4.13 (8.65) |
| `ask_user` | raise question | 0.64 (0.67) | – | 0.14 (0.16) |
| `agent_manage` | list_agents | 60.3 (63.8) | ≠ | 7.68 (8.01) |
| `agent_manage` | list_sessions | 0.57 (0.67) | ≠ | 0.21 (0.25) |
| `agent_manage` | list_workflows | 0.08 (0.12) | ≠ | 0.04 (0.04) |
| `agent_manage` | get_log | 0.11 (0.16) | ≠ | 0.06 (0.10) |
| `agent_manage` | extract_handoff | 0.12 (0.13) | ≠ | 0.12 (0.15) |
| `agent_manage` | handoff | 0.13 (0.17) | ≠ | 0.06 (0.07) |
| `agent_manage` | create_session | 0.58 (0.73) | ≠ | 0.20 (0.24) |
| `agent_manage` | resume_session | 0.62 (0.70) | ≠ | 0.21 (0.27) |
| `agent_manage` | stop_session | 0.67 (0.79) | ≠ | 0.24 (0.31) |
| `agent_manage` | cleanup_sessions | 0.44 (0.49) | ≠ | 0.14 (0.17) |
| `agent_manage` | cleanup_subagents | 0.46 (0.50) | ≠ | 0.15 (0.17) |
| `become_overseer` | promote | 0.86 (1.19) | – | 0.20 (0.24) |
| `agent_session_link` | list | 0.10 (0.12) | – | 0.08 (0.11) |
| `agent_session_link` | poll | 0.10 (0.12) | – | 0.03 (0.05) |
| `agent_session_link` | wait | 0.12 (0.15) | – | 0.07 (0.08) |
| `agent_session_link` | read | 0.10 (0.11) | – | 0.03 (0.04) |
| `agent_session_link` | send | 2.39 (8.97) | – | 4.87 (16.6) |
| `agent_session_link` | steer | 2.23 (8.69) | – | 4.07 (9.49) |
| `agent_session_link` | stop | 0.59 (0.70) | – | 0.15 (0.17) |
| `agent_session_link` | compact | 0.65 (0.77) | – | 0.15 (0.19) |
| `agent_session_link` | set_waiting_on | 0.72 (0.84) | – | 0.19 (0.26) |
| `agent_session_link` | snooze_auto_wake | 0.72 (0.83) | – | 0.17 (0.34) |
| `agent_session_link` | request_attention | 0.07 (0.08) | – | 0.07 (0.09) |
| `agent_session_link` | message_overseer | 0.07 (0.08) | – | 0.02 (0.03) |
| `agent_session_link` | respond | 2.20 (2.92) | – | 6.15 (11.1) |
| `agent_session_link` | set_model | 0.71 (0.76) | – | 0.16 (0.20) |
| `agent_session_link` | create_lane | 2.91 (8.97) | – | 8.74 (20.2) |
| `agent_session_link` | retire_lane | 1.47 (1.68) | – | 0.72 (0.82) |
| `session_admin` | inventory | 1.18 (1.43) | – | 0.33 (0.37) |
| `session_admin` | get | 0.11 (0.13) | – | 0.07 (0.08) |
| `session_admin` | tree | 1.06 (1.35) | – | 0.22 (0.24) |
| `session_admin` | links | 1.05 (1.43) | – | 0.19 (0.24) |
| `session_admin` | rename | 0.66 (0.73) | – | 0.17 (0.19) |
| `session_admin` | set_pin | 0.65 (0.84) | – | 0.21 (0.22) |
| `session_admin` | reorder_pins | refused | – | refused |
| `session_admin` | set_group | 0.73 (0.82) | – | 0.18 (0.22) |
| `session_admin` | reorder_groups | refused | – | refused |
| `session_admin` | archive | 0.65 (0.79) | – | 0.19 (0.49) |
| `session_admin` | unarchive | 0.72 (0.83) | – | 0.22 (0.26) |
| `session_admin` | link | 0.68 (0.74) | – | 0.17 (0.21) |
| `session_admin` | unlink | 0.70 (0.84) | – | 0.21 (0.23) |
| `session_admin` | reparent | 0.73 (0.89) | – | 0.19 (0.29) |
| `session_admin` | adopt | refused | – | refused |
| `session_admin` | release | 0.71 (0.79) | – | 0.24 (0.28) |
| `session_admin` | retire | 0.68 (0.77) | – | 0.21 (0.25) |
| `session_admin` | fork | 0.57 (0.71) | – | 0.24 (0.27) |
| `session_admin` | set_model | 0.76 (0.92) | – | 0.20 (0.24) |
| `session_admin` | set_effort | refused | – | refused |
| `session_admin` | request_scope | 0.10 (0.20) | – | 0.02 (0.03) |
| `session_admin` | scope_status | 0.07 (0.09) | – | 0.06 (0.09) |
| `session_admin` | release_scope | 0.06 (0.09) | – | 0.02 (0.03) |
| `session_admin` | attenuate | refused | – | refused |
| `session_admin` | confirmation_status | 0.06 (0.08) | – | 0.02 (0.03) |
| `session_admin` | open_workspace | refused | – | refused |
| `session_admin` | worktree_create | refused | – | refused |
| `session_admin` | worktree_inventory | refused | – | refused |
| `session_admin` | worktree_bind | refused | – | refused |
| `session_admin` | worktree_unbind | refused | – | refused |
| `session_admin` | worktree_release | refused | – | refused |
| `session_admin` | merge_preview | refused | – | refused |
| `session_admin` | merge_apply | refused | – | refused |
| `session_admin` | undo | refused | – | refused |
| `self_compact` | context | 0.08 (0.14) | – | 0.04 (0.06) |
| `self_compact` | compact | 0.55 (0.69) | – | 0.18 (0.31) |
| `self_configure_wake` | configure | 0.66 (0.74) | – | 0.15 (0.18) |
| `share_thoughts` | record | 0.64 (0.69) | – | 0.16 (0.22) |
| `set_status` | rename self | 0.54 (0.59) | – | 0.14 (0.16) |
| `wait_for_next_user_instruction` | poll | 0.69 (0.77) | – | 0.17 (0.22) |
| `history` | list_sessions | 0.48 (0.58) | 3.04 (3.11) | 0.16 (0.17) |
| `history` | search | 0.50 (0.55) | ≠ | 0.20 (0.21) |
| `history` | time | 0.43 (0.50) | 3.06 (3.08) | 0.10 (0.11) |
| `history` | get_session | 0.09 (0.11) | ≠ | 0.09 (0.18) |

</details>
<!-- /BENCH-TABLES -->

Where `rpce-blood` is slower, and why, is tracked in [known gaps](docs/known-gaps.md#performance).

### Reproduce

```sh
make build
# every MCP tool operation; --ref-bin none skips rpce-cli
python3 tools/bench/bench_tools.py --blood-bin ./rpce-blood --repo ../repoprompt-ce --out mac.json
# worktree creation; --fs ext4,xfs,btrfs needs root on Linux
python3 tools/bench/bench_worktree.py --bin sap=./rpce-blood --bin sap+git=./rpce-blood --repo large=../repoprompt-ce --out wt-mac.json
# startup, size and memory
./tools/bench/compare_rpce.sh --iterations 9 --warmup 2
make bench   # hot-path microbenchmarks
```

[`render_readme.py`](tools/bench/render_readme.py) writes the tables above from those result files. Older measurements, including live prompt-cache results, are in [docs/performance.md](docs/performance.md).

## Formal Verification (`pkg/verify`) & Differential Parity

`rpce-blood` uses Blood's native [`verify`](https://github.com/anomalyco/blood) formal verification library to exhaustively model-check safety invariants, enforce mutation break-gates, and prove conformance of the live implementations:

- **Workspace, Tab & Root-Confinement Model (`pkg/context/verify_models_tests.blood`):** exhaustively `Proved` across **872 states** (>4,000 edges, deadlock-free); catches 3/3 injected mutation bugs (`SkipPruneOnRemoveFolder`, `AllowExportOutsideRoot`, `AllowZeroTabs`) via `verify.assert_all_break`; proves exact `spec.conform` & `spec.refine` against the real locked `manage_selection_at` / `manage_workspaces_at` / `workspace_context_at` engine over `MemFs`.
- **Dual-Era MCP Protocol Model (`pkg/mcp/verify_protocol_tests.blood`):** exhaustively `Proved` across **50 states / 550 edges** covering `2026-07-28` (`server/discover` + `_meta`), legacy `2025-11-25` `initialize`, `-32022`, and `-32600` rejections; catches 3/3 mutation bugs; proves `spec.conform` against real `rp_mcp.handle_jsonrpc_line` plus 32-tool catalog schema parity.
- **Settings CAS, Skills Lifecycle, Agents Tree & Oracle Integrity Models (`pkg/{settings,workflows,agents,oracle}/verify_*_tests.blood`):** exhaustive `verify.Model` + `spec.refine` proofs of SHA-256 compare-and-swap conflict rejection and unknown-field preservation (`rp_settings`), unmanaged skill clobber protection across `install`/`update`/`uninstall` (`rp_workflows`), session parent-tree acyclicity and active/UI cleanup safety (`rp_agents`), and content-addressed context-pack SHA-256 tamper rejection + short-ID disambiguation (`rp_oracle`).
- **Filesystem Confinement, Glob & Edit Properties (`pkg/fs/verify_fs_tests.blood`):** 2,000+ `verify.property` & `verify.compare` differential trials proving root confinement under adversarial `..`/prefix-collision paths, `rp_core.wildmatch` equivalence against an independent reference oracle, CRLF-preserving edit round-trips (exact, `\n` escape, and trimmed-indentation fallback), ambiguity rejection, echo-guard enforcement, and atomic batch rollback.
- **Adversarial Concurrency MBT (`tools/tear/`):** [`@anomaly/tear`](https://www.npmjs.com/package/@anomaly/tear) concurrent model-based suites (`concurrent-workspace.tear.ts` at `concurrency: 3` and `mcp-protocol.tear.ts`, including `--plant-bug` verification) run in CI on every push/PR and prove deterministic replay and zero lost-update races under OS-level `flock` advisory locking.
- **Live 32-Tool Differential Parity (`tools/bench/verify_parity.py`):** exercises **all 32 canonical MCP tools** (**34/34 checks passing**), comparing all **21 headless tools** side-by-side against original `rpce-cli --backend headless` in an isolated disposable Git repo + `codex` CLI shim and verifying the remaining **11 headless-extended oversight/self-control tools** end-to-end.

## Workspace Architecture

The first-party code is a strict 12-package acyclic DAG enforced by `bandage.toml`. The workspace also builds the vendored `vendor/fx-blood/core` and `vendor/sap` packages.

| Package | Path | Layer | Role |
| :--- | :--- | :--- | :--- |
| `rp_core` | `pkg/core` | 0 (leaf) | Error types, JSON helpers, glob/wildmatch, SIMD utilities, state paths |
| `rp_fs` | `pkg/fs` | 1 (foundation) | Path confinement, `.gitignore` filtering, parallel file search, safe edits & trash |
| `rp_settings` | `pkg/settings` | 1 (foundation) | Allowlisted app-wide preference catalog and atomic store |
| `rp_vcs` | `pkg/vcs` | 1 (foundation) | Read-only git inspection, diff artifacts, and worktree management (Sap or Git checkout) |
| `rp_workflows` | `pkg/workflows` | 1 (foundation) | Built-in/custom workflow prompts, skills, and housekeeping templates |
| `rp_codemap` | `pkg/codemap` | 2 (service) | 14-language signature extraction (including `.blood`) and dependency graph |
| `rp_providers` | `pkg/providers` | 2 (service) | Model catalog, credential store, HTTP API clients, and CLI provider runners |
| `rp_context` | `pkg/context` | 3 (domain) | Workspaces, compose tabs, file/slice selection, tree rendering, prompt packaging |
| `rp_agents` | `pkg/agents` | 3 (domain) | Agent Mode sessions, history transcripts, overseer scopes, and session links |
| `rp_oracle` | `pkg/oracle` | 4 (oracle) | Context builder, multi-oracle lanes, conversation logs, and response export |
| `rp_mcp` | `pkg/mcp` | 5 (protocol) | Dual-era JSON-RPC 2.0 / MCP stdio server and 32-tool dispatcher |
| `rp_cli` | `cli` | 6 (entry) | CLI flag/script parser, interactive REPL, direct `-c` tool invocation, benchmarks |

## CI/CD & Releases

- **CI (`.github/workflows/ci.yml`)**: fast Linux-native matrix (`ubuntu-24.04` `linux-x86_64` + `ubuntu-24.04-arm` `linux-arm64`). Verifies pinned Blood `0.0.30` SHA-256 digests, runs `blood check`, `blood lint`, `blood test` (including formal proofs and `mipmux` reference/property suites), `bandage` + PR delta `bandage audit --fail-on warn`, optimized release builds, `tools/ci/smoke.sh`, 32-tool standalone `verify_parity.py`, `@anomaly/tear` black-box suites (`bun run test:all` + `--plant-bug`), and native container smoke tests.
- **Releases (`.github/workflows/release.yml`)**: triggered by `v*` tags or `workflow_dispatch`. Builds, tests, and smoke-tests Linux `x86_64` + `arm64` release tarballs with `SHA256SUMS.txt` and publishes multi-arch `ghcr.io/dsebban/rpce-blood` images with zero QEMU emulation.

## License

`rpce-blood` is licensed under [Apache-2.0](LICENSE) (matching upstream [RepoPrompt CE](https://github.com/repoprompt/repoprompt-ce); see [`NOTICE`](NOTICE)).

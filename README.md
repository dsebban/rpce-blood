# rpce-blood

[![CI](https://github.com/dsebban/rpce-blood/actions/workflows/ci.yml/badge.svg)](https://github.com/dsebban/rpce-blood/actions/workflows/ci.yml)
[![Release](https://github.com/dsebban/rpce-blood/actions/workflows/release.yml/badge.svg)](https://github.com/dsebban/rpce-blood/actions/workflows/release.yml)
[![GitHub Release](https://img.shields.io/github/v/release/dsebban/rpce-blood)](https://github.com/dsebban/rpce-blood/releases)
[![License: Apache 2.0](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](LICENSE)

A 100% pure [Blood](https://github.com/anomalyco/blood) rewrite of the **RepoPrompt CE** backend, MCP server, and CLI — cross-platform (Linux `x86_64`/`arm64` and macOS `arm64`) with zero Apple-only dependencies.

> **AI Agents & Fast Setup**: See [`AGENTS.md`](AGENTS.md) for copy-paste install commands, MCP registration snippets (Claude Code, Codex, Cursor, Pi, OpenCode), model/provider configuration, and contributor rules.

## Highlights

- **100% Drop-In `rpce-cli` & MCP Server Replacement**: supports all **32 canonical MCP tools**, full `rpce-cli` `1.10.0` CLI grammar (`-e`, `-c`, `-j @file`, `-d`, `-l`/`--list-tools=groups`, `--tools-schema`, `-s`/`--snapshot-tools`, `-i` REPL, `--state-dir`, `--profile`, `--single-oracle`), and `make install-cli` (`rpce-cli -> rpce-blood`).
- **Managed Workflow Skills (`skillsVersion = 69`)**: built-in `rpce-blood skills <install|update|uninstall|status|list|render>` installs all 10 RepoPrompt workflow skills (`rp-orchestrate`, `rp-deep-swarm`, `rp-deep-plan`, `rp-optimize`, `rp-build`, `rp-review`, `rp-refactor`, `rp-investigate`, `rp-oracle-export`, `rp-reminder`) in both **MCP** (`/rp-deep-swarm`, `/rp-build`) and **CLI** (`/rp-deep-swarm-cli`, `/rp-build-cli`) variants across `.agents/skills/`, `.claude/skills/`, and `$CODEX_HOME/prompts/` with exact `agents/openai.yaml` implicit-invocation policies.
- **>13x Lower Peak Memory & SIMD/Parallel Engine**: powered by Blood's first-party `walk` (`bgrep`/`bfd` native walker), `regex` (Teddy SIMD + flat DFA), `cache.Lru`, 8-stripe reusable scratch buffers, and 8 KiB binary header probing — scanning 4,122-file `repoprompt-ce` in **2.35s at 26.8 MiB peak RSS** vs Swift `rpce-cli`'s **7.22s at 365.1 MiB peak RSS** (**13.6x less memory, 3.1x faster**).
- **99%+ Cross-Mode KV Prompt Cache Hits & SSE Streaming**: mode-invariant system prompt + prefix-first deterministic `<workspace_context>` + 3-block `cache_control` splitting (`<workspace_context>` -> `<git_diff>` -> `<user_instructions>`) achieves **99%+ KV cache reuse across `chat`, `plan`, AND `review`**, plus native SSE streaming, pre-flight `"running"` session persistence, and cross-process atomic lockfiles (`store.json.lock`, `.index.lock`).
- **Dual-era MCP conformance**: newline-delimited JSON-RPC 2.0 stdio server supporting modern `2026-07-28` (`server/discover`, `_meta` headers, `resultType: "complete"`, `-32022`) alongside legacy `2025-11-25` / `2025-06-18` / `2024-11-05` `initialize` (with `instructions` & typed `prompts/list` / `prompts/get`).
- **14-language CodeMaps**: structural signature extraction and dependency graphs (`uses`, `used_by`, `both`, `?` ambiguity tracking) for Swift, TypeScript, TSX, JavaScript, Python, Rust, Go, Java, C, C++, C#, PHP, Ruby, and native **Blood** (`.blood`).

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

For normal use, supply an `opencode-go` credential or export `OPENCODE_API_KEY` or `OPENCODE_GO_API_KEY`. The optional benchmark uses isolated profiles, so export one of those variables and put `agy` on `PATH` before running it from a built checkout:

```sh
./rpce-blood skills render rp-deep-swarm --cli --cli-command rpce-blood
python3 tools/deep-swarm-bench/compare_handoffs.py --bin ./rpce-blood --out .amp/in/artifacts
```

Use numbered excerpts when the relevant lines are known and worker input is the constraint. Let scouts read files when they need to discover context. Fewer input tokens do not guarantee a faster answer or a lower bill: cache hits and Neon synthesis time vary.

The benchmark uses live provider quota. It compares two parallel scouts reading a file against receiving the same numbered excerpts, followed by Neon synthesis. It checks the tool traces, both reports, line citations and seven combined answers before comparing time and worker tokens. Each run writes private results in a fresh directory.

### Build from Source

#### Prerequisites

- **Blood `0.0.26`** (Linux `x86_64`, Linux `arm64`, or macOS `arm64`)
- On Linux: `clang`, `lld`, and `jq`
- On macOS: Xcode Command Line Tools and `jq`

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
| `make check` | Typecheck and ownership-check all 12 packages |
| `make lint` | Run `blood lint cli pkg` and fail on non-advice warnings/errors |
| `make test` | Run the full Blood test suite |
| `make bandage` | Run dead-code, architecture boundary, duplication, and complexity checks |
| `make bandage-audit` | Audit only PR/branch changes against `origin/main` (`--fail-on warn`) |
| `make build` | Compile release binary (`--lto thin --opt 3`) to `./rpce-blood` |
| `make install-debug-cli` | Build `./rpce-blood-debug` and install isolated two-hop `~/.local/bin/rpce-blood-debug` (`make debug-cli-status` / `make uninstall-debug-cli`) |
| `make smoke` | Run end-to-end CLI and dual-era MCP stdio smoke tests in an isolated temp state dir |
| `make bench` | Run hot-path Blood benchmarks (`cli/bench.blood`) |
| `make docker-build` | Build local Docker image (`rpce-blood:local`) from `Dockerfile` |
| `make docker-smoke` | Smoke-test the Docker image (`--version`, MCP `2026-07-28` & `2025-11-25`, 32 tools) |

## Benchmarks (`rpce-blood` vs Original Swift `rpce-cli`)

<!-- BENCHMARKS -->
Measured on Apple M2 Pro (12 cores, 32 GiB RAM, macOS `arm64`) comparing `rpce-blood` (`--lto thin --opt 3`, Blood `0.0.22`) head-to-head against installed RepoPrompt CE `rpce-cli` (`1.10.0`).

### 1. Binary Footprint & Cold Startup

| Metric | `rpce-blood` (Pure Blood `0.0.22`) | `rpce-cli` (Swift `1.10.0`) | Delta |
| :--- | ---: | ---: | :--- |
| Binary size on disk | **5.51 MiB** | 150.35 MiB (`74.08 MiB` arm64 slice) | **27.3x smaller** (13.5x vs arm64 slice) |
| Dynamic libraries (`otool -L`) | **1** (`libSystem.B.dylib`) | 34 (Swift + Apple frameworks) | Zero Apple-only deps |
| CLI `--help` latency (Peak RSS) | **3.77 ms** (`1.98 MiB`) | 14.77 ms (`9.03 MiB`) | **3.92x faster**, **4.55x less RSS** |
| Cold MCP handshake (`initialize` + `tools/list`) | **4.39 ms** (`32` tools) | 158.48 ms (`21` tools) | **36.1x faster** |

### 2. Large Repository Benchmark — `repoprompt-ce` (4,122 Tracked Files)

| Operation (Interactive MCP Stdio Session) | `rpce-blood` (Latency / Peak RSS) | `rpce-cli` (Latency / Peak RSS) | Delta |
| :--- | ---: | ---: | :--- |
| `get_file_tree` (full, 4,122 files) | **42.0 ms** (`16.5 MiB`) | 83.0 ms (`~60 MiB`) | **1.98x faster** |
| `file_search` literal (`DirectHeadlessRuntime`) | **610.6 ms** (`13.8 MiB`) | 6,785.0 ms (`363 MiB`) | **11.1x faster**, **26x less RSS** |
| `file_search` regex (`func\s+resolve\(`, `.swift`) | **615.5 ms** (`12.3 MiB`) | 931.8 ms | **1.51x faster** |
| `get_code_structure` (1 Swift file / 37-file dir) | **2.3 ms** (`4.2 MiB`) / **69.6 ms** (`6.7 MiB`) | 89.9 ms (`JSON stub`) | Full AST signature & graph extraction |
| `manage_selection` (`set` + 36 1-hop auto-codemaps) | **563.3 ms** (`13.9 MiB`) | 2.7 ms *(no headless auto-codemaps)* | Full 1-hop whole-repo type resolution |
| **Full 7-Tool End-to-End Session** | **2,346.0 ms** | 7,218.1 ms | **3.08x faster** |
| **Full 7-Tool Peak Memory (`ru_maxrss` / `phys_footprint`)** | **26.8 MiB / 23.2 MiB** | 365.1 MiB / 344.8 MiB | **13.6x lower RSS / 14.9x lower footprint** |

### 3. Live Same-Model LLM & KV-Cache Benchmark (`litellm-claude-sonnet-5-6`)

Verified via proxy replay forensics across sequential (`chat -> plan -> review`), 4x concurrent `context_builder` (`new_tab: true`), and end-to-end 4-step subagent coding workflows:

| Workload (`litellm-claude-sonnet-5-6`) | `rpce-blood` | `rpce-cli` (`--backend app`) | Key Takeaway |
| :--- | :--- | :--- | :--- |
| **`chat -> plan -> review` KV Cache Reuse** | `0%` -> **`99.8%` (`60,413` read)** -> **`77.8%` (`60,413` read)** | `0%` -> `0%` -> `0%` (`189,774` cache-write tokens) | 3-block `cache_control` reuses `<workspace_context>` even in `review` mode! |
| **4x Concurrent `context_builder` Tasks (same repo)** | **20.1s wall** (`13.0 MiB` RSS/worker, 5/5 tabs preserved) | **24.3s wall** (`363 MiB` App + CLI) | Lockfile-serialized store + parallel autonomous discovery |
| **3x Concurrent Tasks on Shared `context_pack_ref`** | **`99%` KV cache hit (`249,788 / 249,903` tokens)** across `plan` + `question` + `review` (`9.2 MiB` RSS) | Unsupported (`context_pack_ref` unavailable in app mode) | Zero redundant prompt tokenization across parallel subagents |
| **4-Step Subagent Pipeline (`search` + `structure` + `builder` + `plan`)** | **40.4s** (`10.4 MiB` peak RSS, `.blood` CodeMaps + `99%` cache hit on Step 4) | **69.8s** (`304.0 MiB` combined RSS, `.blood` unsupported) | **1.73x faster**, **29.2x less memory** |

Re-run locally anytime with:

```sh
./tools/bench/compare_rpce.sh --iterations 7 --warmup 1
make bench
cd tools/tear && bunx tear test concurrent-workspace.tear.ts --runs 30 && bunx tear test mcp-protocol.tear.ts --runs 30
```
<!-- /BENCHMARKS -->

## Formal Verification (`pkg/verify`) & Differential Parity

`rpce-blood` uses Blood's native [`verify`](https://github.com/anomalyco/blood) formal verification library to exhaustively model-check safety invariants, enforce mutation break-gates, and prove conformance of the live implementations:

- **Workspace, Tab & Root-Confinement Model (`pkg/context/verify_models_tests.blood`):** exhaustively `Proved` across **872 states** (>4,000 edges, deadlock-free); catches 3/3 injected mutation bugs (`SkipPruneOnRemoveFolder`, `AllowExportOutsideRoot`, `AllowZeroTabs`) via `verify.assert_all_break`; proves exact `spec.conform` & `spec.refine` against the real locked `manage_selection_at` / `manage_workspaces_at` / `workspace_context_at` engine over `MemFs`.
- **Dual-Era MCP Protocol Model (`pkg/mcp/verify_protocol_tests.blood`):** exhaustively `Proved` across **50 states / 550 edges** covering `2026-07-28` (`server/discover` + `_meta`), legacy `2025-11-25` `initialize`, `-32022`, and `-32600` rejections; catches 3/3 mutation bugs; proves `spec.conform` against real `rp_mcp.handle_jsonrpc_line` plus 32-tool catalog schema parity.
- **Settings CAS, Skills Lifecycle, Agents Tree & Oracle Integrity Models (`pkg/{settings,workflows,agents,oracle}/verify_*_tests.blood`):** exhaustive `verify.Model` + `spec.refine` proofs of SHA-256 compare-and-swap conflict rejection and unknown-field preservation (`rp_settings`), unmanaged skill clobber protection across `install`/`update`/`uninstall` (`rp_workflows`), session parent-tree acyclicity and active/UI cleanup safety (`rp_agents`), and content-addressed context-pack SHA-256 tamper rejection + short-ID disambiguation (`rp_oracle`).
- **Filesystem Confinement, Glob & Edit Properties (`pkg/fs/verify_fs_tests.blood`):** 2,000+ `verify.property` & `verify.compare` differential trials proving root confinement under adversarial `..`/prefix-collision paths, `rp_core.wildmatch` equivalence against an independent reference oracle, CRLF-preserving edit round-trips (exact, `\n` escape, and trimmed-indentation fallback), ambiguity rejection, echo-guard enforcement, and atomic batch rollback.
- **Adversarial Concurrency MBT (`tools/tear/`):** [`@anomaly/tear`](https://www.npmjs.com/package/@anomaly/tear) concurrent model-based suites (`concurrent-workspace.tear.ts` at `concurrency: 3` and `mcp-protocol.tear.ts`, including `--plant-bug` verification) run in CI on every push/PR and prove deterministic replay and zero lost-update races under OS-level `flock` advisory locking.
- **Live 32-Tool Differential Parity (`tools/bench/verify_parity.py`):** exercises **all 32 canonical MCP tools** (**34/34 checks passing**), comparing all **21 headless tools** side-by-side against original `rpce-cli --backend headless` in an isolated disposable Git repo + `codex` CLI shim and verifying the remaining **11 headless-extended oversight/self-control tools** end-to-end.

## Workspace Architecture

The workspace is structured as a strict 12-package acyclic DAG enforced by `bandage.toml`:

| Package | Path | Layer | Role |
| :--- | :--- | :--- | :--- |
| `rp_core` | `pkg/core` | 0 (leaf) | Error types, JSON helpers, glob/wildmatch, SIMD utilities, state paths |
| `rp_fs` | `pkg/fs` | 1 (foundation) | Path confinement, `.gitignore` filtering, parallel file search, safe edits & trash |
| `rp_settings` | `pkg/settings` | 1 (foundation) | Allowlisted app-wide preference catalog and atomic store |
| `rp_vcs` | `pkg/vcs` | 1 (foundation) | Read-only git inspection, diff artifacts, and worktree management |
| `rp_workflows` | `pkg/workflows` | 1 (foundation) | Built-in/custom workflow prompts, skills, and housekeeping templates |
| `rp_codemap` | `pkg/codemap` | 2 (service) | 14-language signature extraction (including `.blood`) and dependency graph |
| `rp_providers` | `pkg/providers` | 2 (service) | Model catalog, credential store, HTTP API clients, and CLI provider runners |
| `rp_context` | `pkg/context` | 3 (domain) | Workspaces, compose tabs, file/slice selection, tree rendering, prompt packaging |
| `rp_agents` | `pkg/agents` | 3 (domain) | Agent Mode sessions, history transcripts, overseer scopes, and session links |
| `rp_oracle` | `pkg/oracle` | 4 (oracle) | Context builder, multi-oracle lanes, conversation logs, and response export |
| `rp_mcp` | `pkg/mcp` | 5 (protocol) | Dual-era JSON-RPC 2.0 / MCP stdio server and 32-tool dispatcher |
| `rp_cli` | `cli` | 6 (entry) | CLI flag/script parser, interactive REPL, direct `-c` tool invocation, benchmarks |

## CI/CD & Releases

- **CI (`.github/workflows/ci.yml`)**: fast Linux-native matrix (`ubuntu-24.04` `linux-x86_64` + `ubuntu-24.04-arm` `linux-arm64`). Verifies pinned Blood `0.0.26` SHA-256 digests, runs `blood check`, `blood lint`, `blood test` (429 tests including all `pkg/verify` formal proofs and `mipmux` reference/property suites), `bandage` + PR delta `bandage audit --fail-on warn`, optimized release builds, `tools/ci/smoke.sh`, 32-tool standalone `verify_parity.py`, `@anomaly/tear` black-box suites (`bun run test:all` + `--plant-bug`), and native container smoke tests.
- **Releases (`.github/workflows/release.yml`)**: triggered by `v*` tags or `workflow_dispatch`. Builds, tests, and smoke-tests Linux `x86_64` + `arm64` release tarballs with `SHA256SUMS.txt` and publishes multi-arch `ghcr.io/dsebban/rpce-blood` images with zero QEMU emulation.

## License

`rpce-blood` is licensed under [Apache-2.0](LICENSE) (matching upstream [RepoPrompt CE](https://github.com/repoprompt/repoprompt-ce); see [`NOTICE`](NOTICE)).

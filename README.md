# rpce-blood

[![CI](https://github.com/dsebban/rpce-blood/actions/workflows/ci.yml/badge.svg)](https://github.com/dsebban/rpce-blood/actions/workflows/ci.yml)
[![Release](https://github.com/dsebban/rpce-blood/actions/workflows/release.yml/badge.svg)](https://github.com/dsebban/rpce-blood/actions/workflows/release.yml)
[![GitHub Release](https://img.shields.io/github/v/release/dsebban/rpce-blood)](https://github.com/dsebban/rpce-blood/releases)

A 100% pure [Blood](https://github.com/anomalyco/blood) rewrite of the **RepoPrompt CE** backend, MCP server, and CLI — cross-platform (Linux `x86_64`/`arm64` and macOS `arm64`) with zero Apple-only dependencies.

> **AI Agents & Fast Setup**: See [`AGENTS.md`](AGENTS.md) for copy-paste install commands, MCP registration snippets (Claude Code, Codex, Cursor, Pi, OpenCode), model/provider configuration, and contributor rules.

## Highlights

- **32 canonical MCP tools**: full workspace/context binding, selection management, safe path-confined editing, CodeMaps, git & worktree tooling, oracle execution, agent sessions, workflows, and allowlisted settings.
- **Dual-era MCP conformance**: newline-delimited JSON-RPC 2.0 stdio server supporting modern `2026-07-28` (`server/discover`, `_meta` headers, `resultType: "complete"`, `-32022` unsupported protocol version) alongside legacy `2025-11-25` / `2025-06-18` / `2024-11-05` `initialize`, plus strict JSON-RPC validation (rejecting `null` IDs and batch arrays with `-32600`).
- **14-language CodeMaps**: structural signature extraction and dependency graphs for Swift, TypeScript, TSX, JavaScript, Python, Rust, Go, Java, C, C++, C#, PHP, Ruby, and native **Blood** (`.blood`).
- **Multi-oracle & multi-provider engine**: supports HTTP API providers and CLI agent runners with credential storage, prompt packaging, context builder, and session histories.
- **Capability-enforced Blood workspace**: explicit per-package capability declarations (`.Clock`, `.Env`, `.Fs`, `.Net`, `.Process`, `.Random`, `.Scheduler`, `.Stdio`) across a strict 12-package DAG.

## Quickstart

### Prebuilt Binary or Docker

Download a verified release tarball (`linux-x86_64`, `linux-arm64`, or `macos-arm64`) from [GitHub Releases](https://github.com/dsebban/rpce-blood/releases), or run via Docker:

```sh
docker run -i --rm \
  -v "$PWD:/workspace" \
  -v rpce-state:/state \
  ghcr.io/dsebban/rpce-blood:latest --backend headless
```

See [`AGENTS.md`](AGENTS.md) for full tarball verification, MCP client registration, API key / local gateway setup (`credentials.json`, `providers.json`), and Oracle model configuration via `app_settings`.

### Build from Source

#### Prerequisites

- **Blood `0.0.22`** (Linux `x86_64`, Linux `arm64`, or macOS `arm64`)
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
| `make smoke` | Run end-to-end CLI and dual-era MCP stdio smoke tests in an isolated temp state dir |
| `make bench` | Run hot-path Blood benchmarks (`cli/bench.blood`) |
| `make docker-build` | Build local Docker image (`rpce-blood:local`) from `Dockerfile` |
| `make docker-smoke` | Smoke-test the Docker image (`--version`, MCP `2026-07-28` & `2025-11-25`, 32 tools) |

## Benchmarks (`rpce-blood` vs Original Swift `rpce-cli`)

<!-- BENCHMARKS -->
Measured on Apple M2 Pro (12 cores, 32 GiB RAM, macOS `arm64`) using [`tools/bench/compare_rpce.sh`](tools/bench/compare_rpce.sh) (1 warmup + 7 measured iterations, median & p95, identical `--backend headless` JSON-RPC 2.0 stdio with isolated state dirs, all responses verified `isError: false`).

### Footprint & Startup

| Metric | `rpce-blood` (Pure Blood `0.0.22`) | `rpce-cli` (Swift App `1.10.0`) | Delta |
| :--- | ---: | ---: | :--- |
| Binary size on disk | **5.51 MiB** | 150.35 MiB (`74.08 MiB` arm64 slice) | **27.3x smaller** (13.5x vs arm64 slice) |
| Dynamic libraries (`otool -L`) | **1** (`libSystem.B.dylib`) | 34 (Swift + Apple frameworks) | Zero Apple-only deps |
| CLI `--help` latency (Peak RSS) | **3.77 ms** (`1.98 MiB`) | 14.77 ms (`9.03 MiB`) | **3.92x faster**, **4.55x less RSS** |
| Cold MCP handshake (`initialize` + `tools/list`) | **4.39 ms** (`32` tools) | 158.48 ms (`21` tools) | **36.1x faster** |
| Cold spawn + `read_file` (120 lines) | **5.42 ms** | 149.72 ms | **27.6x faster** |

### Warm Persistent-Session MCP Workloads

**Small repo — `repoprompt-blood` (118 tracked files):**

| Operation | `rpce-blood` median | `rpce-cli` median | Relative Speed |
| :--- | ---: | ---: | :--- |
| `get_file_tree` (full) | **1.31 ms** | 3.01 ms | **2.30x faster** |
| `file_search` literal (`RpError`) | **3.20 ms** | 11.88 ms | **3.72x faster** |
| `read_file` (120-line slice) | **0.10 ms** | 3.04 ms | **30.0x faster** |
| `get_code_structure` (`pkg/core/lib.blood`) | **6.37 ms** (`3,559 B`) | 3.04 ms (`57 B`, empty) | Native `.blood` grammar |
| `workspace_context` (full breakdown vs metadata stub) | 27.97 ms (`718 B`) | **3.08 ms** (`202 B`) | Swift returns stub without token count |

**Large repo — `repoprompt-ce` (4,122 tracked files):**

| Operation | `rpce-blood` median | `rpce-cli` median | Relative Speed |
| :--- | ---: | ---: | :--- |
| `file_search` literal (`DirectHeadlessRuntime`) | **833.5 ms** | 6,206.0 ms | **7.45x faster** |
| `file_search` regex (`func\s+resolve\(`, `.swift`) | **640.1 ms** | 931.8 ms | **1.46x faster** |
| `read_file` (200-line slice / full 3,724-line file) | **0.88 ms / 1.75 ms** | 2.72 ms / 10.78 ms | **3.10x / 6.18x faster** |
| `get_file_tree` (full) | 83.80 ms | **57.33 ms** | 1.46x faster (Swift) |
| `get_code_structure` (1 Swift file) | 2,764.6 ms | **2.29 ms** | Swift caches per-file; Blood indexes whole repo |
| Peak memory footprint (`phys_footprint` / `ru_maxrss`) | **218.9 MiB / 264.3 MiB** | 344.4 MiB / 364.2 MiB | **1.57x / 1.38x lower** |

Re-run locally anytime with:

```sh
./tools/bench/compare_rpce.sh --iterations 7 --warmup 1
make bench   # Blood -O3 microbenchmarks (wildmatch 868 ns, JSON repair 510 ns, Swift CodeMap 16.8 µs)
```
<!-- /BENCHMARKS -->

## Formal Verification (`pkg/verify`) & Differential Parity

`rpce-blood` uses Blood's native [`verify`](https://github.com/anomalyco/blood) formal verification library to exhaustively model-check safety invariants, enforce mutation break-gates, and prove conformance of the live implementations:

- **Workspace, Tab & Root-Confinement Model (`pkg/context/verify_models_tests.blood`):** exhaustively `Proved` across **872 states** (>4,000 edges, deadlock-free); catches 3/3 injected mutation bugs (`SkipPruneOnRemoveFolder`, `AllowExportOutsideRoot`, `AllowZeroTabs`) via `verify.assert_all_break`; proves exact `spec.conform` & `spec.refine` against the real `rp_context` engine over `MemFs`.
- **Dual-Era MCP Protocol Model (`pkg/mcp/verify_protocol_tests.blood`):** exhaustively `Proved` across **50 states / 550 edges** covering `2026-07-28` (`server/discover` + `_meta`), legacy `2025-11-25` `initialize`, `-32022`, and `-32600` rejections; catches 3/3 mutation bugs; proves `spec.conform` against real `rp_mcp.handle_jsonrpc_line` plus 32-tool catalog schema parity.
- **Filesystem Confinement, Glob & Edit Properties (`pkg/fs/verify_fs_tests.blood`):** 1,600+ `verify.property` & `verify.compare` differential trials proving root confinement under adversarial `..`/prefix-collision paths, `rp_core.wildmatch` equivalence against an independent reference oracle, and CRLF-preserving edit round-trips.
- **Live Differential Parity (`tools/bench/verify_parity.py`):** compares `./rpce-blood --backend headless` side-by-side against original `rpce-cli --backend headless` on this repository (**8/8 checks passing**: `initialize`, `tools/list` 21/21 overlap + 32 total tools, `get_file_tree`, `file_search`, `read_file`, `manage_selection`, `workspace_context`, and `get_code_structure`).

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

- **CI (`.github/workflows/ci.yml`)**: runs on `push` to `main` and every `pull_request` across `ubuntu-24.04` (`linux-x86_64`), `ubuntu-24.04-arm` (`linux-arm64`), and `macos-15` (`macos-arm64`). Verifies pinned Blood `0.0.22` SHA-256 digests, runs `blood check`, `blood lint`, `blood test`, `bandage --format github`, PR delta `bandage audit --fail-on warn`, optimized release builds, and `tools/ci/smoke.sh`.
- **Releases (`.github/workflows/release.yml`)**: triggered by `v*` tags or `workflow_dispatch`. Builds, tests, and smoke-tests release binaries on all 3 targets, packages `rpce-blood-<tag>-<target>.tar.gz` plus `SHA256SUMS.txt`, and publishes them to [GitHub Releases](https://github.com/dsebban/rpce-blood/releases).

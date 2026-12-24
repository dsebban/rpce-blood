# rpce-blood

[![CI](https://github.com/dsebban/rpce-blood/actions/workflows/ci.yml/badge.svg)](https://github.com/dsebban/rpce-blood/actions/workflows/ci.yml)
[![Release](https://github.com/dsebban/rpce-blood/actions/workflows/release.yml/badge.svg)](https://github.com/dsebban/rpce-blood/actions/workflows/release.yml)
[![GitHub Release](https://img.shields.io/github/v/release/dsebban/rpce-blood)](https://github.com/dsebban/rpce-blood/releases)

A 100% pure [Blood](https://github.com/anomalyco/blood) rewrite of the **RepoPrompt CE** backend, MCP server, and CLI — cross-platform (Linux `x86_64`/`arm64` and macOS `arm64`) with zero Apple-only dependencies.

## Highlights

- **32 canonical MCP tools**: full workspace/context binding, selection management, safe path-confined editing, CodeMaps, git & worktree tooling, oracle execution, agent sessions, workflows, and allowlisted settings.
- **Dual-era MCP conformance**: newline-delimited JSON-RPC 2.0 stdio server supporting modern `2026-07-28` (`server/discover`, `_meta` headers, `resultType: "complete"`, `-32022` unsupported protocol version) alongside legacy `2025-11-25` / `2025-06-18` / `2024-11-05` `initialize`, plus strict JSON-RPC validation (rejecting `null` IDs and batch arrays with `-32600`).
- **14-language CodeMaps**: structural signature extraction and dependency graphs for Swift, TypeScript, TSX, JavaScript, Python, Rust, Go, Java, C, C++, C#, PHP, Ruby, and native **Blood** (`.blood`).
- **Multi-oracle & multi-provider engine**: supports HTTP API providers and CLI agent runners with credential storage, prompt packaging, context builder, and session histories.
- **Capability-enforced Blood workspace**: explicit per-package capability declarations (`.Clock`, `.Env`, `.Fs`, `.Net`, `.Process`, `.Random`, `.Scheduler`, `.Stdio`) across a strict 12-package DAG.

## Quickstart

### Prerequisites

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

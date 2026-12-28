---
name: rpce-blood-parity
description: Audit and verify behavioral, schema, prompt, and protocol parity between rpce-blood (Blood 0.0.22) and upstream Swift RepoPrompt CE (repoprompt-ce / rpce-cli). Use when porting RepoPrompt CE features, updating the 32 canonical MCP tools, syncing workflow prompts/skills, or running differential MCP parity checks.
---

# `rpce-blood` Differential Parity & Porting Workflow

Keep `rpce-blood` behaviorally and structurally aligned with upstream RepoPrompt CE while preserving pure Blood cross-platform portability (Linux `x86_64`/`arm64`, macOS `arm64`, zero Apple-only dependencies).

## Step 1: Map the Upstream Swift Authority to the Blood Package Layer

Before porting or changing behavior, inspect the authoritative Swift source (e.g. under `../repoprompt-ce/Sources/`) alongside its `rpce-blood` counterpart:

| Domain | Upstream RepoPrompt CE (`Sources/`) | `rpce-blood` Package |
| :--- | :--- | :--- |
| State dirs, token math, wildmatch, JSON repair | `RepoPromptShared`, `RepoPromptMCPCore` | `pkg/core` (`rp_core`) |
| Path confinement, `.gitignore`, search, edits | `RepoPromptShared`, `RepoPromptDomainRuntime` | `pkg/fs` (`rp_fs`) |
| `app_settings` catalog & CAS persistence | `DomainDirectSettings.swift`, `AppSettingsMCPService.swift` | `pkg/settings` (`rp_settings`) |
| Read-only `git` & `manage_worktree` | `RepoPromptVCS`, `RepoPromptDomainRuntime` | `pkg/vcs` (`rp_vcs`) |
| Workflows, prompt catalog, skills installer | `RepoPromptShared/Workflows/*`, `MCPPromptRegistry.swift`, `MCPIntegrationHelper.swift` | `pkg/workflows` (`rp_workflows`) |
| 14-language CodeMaps + `.blood` grammar | `RepoPromptCodeMapCore` | `pkg/codemap` (`rp_codemap`) |
| Provider catalog, credentials, HTTP/CLI runners | `RepoPromptAgentProviders`, `SystemPromptService` | `pkg/providers` (`rp_providers`) |
| Workspaces, tabs, selection, prompt packaging | `RepoPromptDomainRuntime`, `DirectHeadless*` | `pkg/context` (`rp_context`) |
| `agent_run`, `agent_manage`, `history`, overseer | `RepoPromptAgentRuntime`, `Agent*MCPToolService` | `pkg/agents` (`rp_agents`) |
| `context_builder`, `ask_oracle`, `oracle_send` | `RepoPromptOracle`, `ContextBuilder*` | `pkg/oracle` (`rp_oracle`) |
| JSON-RPC 2.0, MCP eras, 32-tool schemas | `MCPDomainToolCatalog.swift`, `MCPPromptRegistry.swift` | `pkg/mcp` (`rp_mcp`) |
| CLI flags, `-e` chaining, REPL, skills commands | `MCPCLIProcess.swift`, `MCPCommandRunner.swift` | `cli` (`rp_cli`) |

## Step 2: Check Protocol, Schema & Prompt Invariants

When porting or auditing a surface, verify exact parity on:

1. **Tool & Prompt Catalogs**:
   - All 32 canonical MCP tool names, parameter names, defaults, required arrays, and error codes (`invalid_params`, `not_found`, `conflict`, `denied`, `unsupported`).
   - All 9 workflow IDs (`build`, `investigate`, `deepPlan`, `reminder`, `oracleExport`, `review`, `refactor`, `orchestrate`, `optimize`), `SKILLS_VERSION` (`65`), `WorkflowPromptCatalog` primary/fallback argument extraction, CLI skill `-cli` naming, and `agents/openai.yaml` implicit-invocation policy (`true` only for MCP `rp-reminder`).
2. **Cross-Platform Intentional Adaptations**:
   - Replace macOS Keychain / `UserDefaults` with `~/.rpce-blood/models.json`, `~/.rpce-blood/credentials.json` and XDG-aware `<state_dir>/settings/direct-settings.json` (upstream model settings map to `models.json`).
   - Support both `<state_dir>/workflows/*.md` and `<state_dir>/Workflows/*.md` on case-sensitive Linux filesystems without double-loading on case-insensitive macOS APFS.
   - Preserve atomic file publication (`std.sys.Fs.write_atomic`) and strict workspace path confinement.

## Step 3: Run Formal Conformance & Live Differential Parity

1. **Property & State-Machine Conformance Tests (`pkg/verify`)**:
   ```bash
   export PATH="$HOME/.blood/bin:$PATH"
   blood test pkg/context/verify_models_tests.blood
   blood test pkg/mcp/verify_protocol_tests.blood
   blood test pkg/fs/verify_fs_tests.blood
   ```
2. **Live Side-by-Side Parity Harness (`rpce-blood` vs `rpce-cli`)**:
   Build `./rpce-blood` and run the differential validator in isolated temporary state directories:
   ```bash
   make build
   python3 ./tools/bench/verify_parity.py --blood-bin ./rpce-blood
   ```
   When `/usr/local/bin/rpce-cli` (or `--ref-bin <path>`) is available, `verify_parity.py` compares `initialize`, `tools/list`, `get_file_tree`, `file_search`, `read_file`, `manage_selection`, `workspace_context`, and `get_code_structure` side-by-side.
3. **Performance & Footprint Regression Check (Optional)**:
   ```bash
   ./tools/bench/compare_rpce.sh --iterations 5 --warmup 1
   ```

## Handoff Summary

Document:
- Upstream RepoPrompt CE files/commits inspected and `SKILLS_VERSION` / schema alignment.
- Exact parity matches vs intentional cross-platform Blood adaptations (zero Apple APIs, Linux case-sensitivity, XDG state).
- Differential test and `verify_parity.py` outputs.

# AGENTS.md — Operating & Developing `rpce-blood`

`rpce-blood` is a 100% pure [Blood](https://github.com/anomalyco/blood) cross-platform (Linux `x86_64`/`arm64`, macOS `arm64`) RepoPrompt CE engine, dual-era MCP stdio server, and CLI with **32 canonical MCP tools** and zero Apple-only dependencies.

Use this guide to install, configure models/providers, register as an MCP server, run day-to-day agent workflows, or contribute to `rpce-blood` itself.

**Changing the code, or porting something else to Blood?** Start with [`docs/README.md`](docs/README.md). It covers the porting process, Blood pitfalls, testing with `verify` and Tear, CI/CD, performance and known gaps.

---

## 1. Quick Install Directly onto `$PATH` & Agent Bootstrap

### Option A — One-Command Verified Installer (Linux & macOS, Recommended)

`install.sh` automatically selects a writable directory already on `$PATH` (or `~/.local/bin`, appending `export PATH="$HOME/.local/bin:$PATH"` to your shell profile if missing), verifies SHA-256 digests strictly on Linux release tarballs (or builds from the signed tag on macOS `arm64`), installs `rpce-blood` + drop-in `rpce-cli -> rpce-blood` symlink, and optionally installs all 10 managed RepoPrompt workflow skills:

```sh
# Install rpce-blood + drop-in rpce-cli symlink + global skills directly onto PATH
curl -fsSL https://raw.githubusercontent.com/dsebban/rpce-blood/main/install.sh | bash -s -- --with-skills
export PATH="$HOME/.local/bin:$PATH"
rpce-blood --version
```

Flags: `--version v0.15.0`, `--bin-dir /custom/bin`, `--no-cli-symlink` (keep an existing `rpce-cli` untouched), `--with-skills`.

### Copy-Paste Zero-Touch Agent Self-Bootstrap Playbook

An AI coding agent can install, configure models/providers, install workflow skills, and self-verify end-to-end:

```sh
# 1. Install rpce-blood (+ drop-in rpce-cli & global ~/.agents/skills) onto PATH
curl -fsSL https://raw.githubusercontent.com/dsebban/rpce-blood/main/install.sh | bash -s -- --with-skills
export PATH="$HOME/.local/bin:$PATH"

# 2. Configure your primary Oracle / planning model (uses ANTHROPIC_API_KEY / OPENAI_API_KEY / GEMINI_API_KEY,
#    or a local proxy via ~/.rpce-blood/models.json — see Section 3 below)
rpce-blood -c app_settings -j '{"op":"set","key":"models.planning_model","value":"anthropic/claude-opus-4-6"}'
rpce-blood -c app_settings -j '{"op":"set","key":"models.preferred_compose_model","value":"claudeCode:claude-sonnet-4-6"}'
rpce-blood -c app_settings -j '{"op":"set","key":"roles.explore","value":"claudeCode:claude-haiku-4-5"}'
rpce-blood -c app_settings -j '{"op":"set","key":"roles.design","value":"claudeCode:claude-opus-4-6"}'

# 3. Verify binary version, available models, and installed skills
rpce-blood --version
rpce-blood -c oracle_utils -j '{"op":"models"}' --raw-json
rpce-blood skills status --global --target agents

# 4. Bind and inspect your current repository
rpce-blood -c bind_context -j "{\"op\":\"bind\",\"working_dirs\":[\"$PWD\"]}" --raw-json
rpce-blood -e 'tree --max-depth 2'
```

### Option B — Manual Verified Linux Release Tarball (`v0.15.0`)

Targets: `linux-x86_64`, `linux-arm64`.

```sh
# Ensure ~/.local/bin exists and is on PATH
mkdir -p "${HOME}/.local/bin"
export PATH="${HOME}/.local/bin:${PATH}"

TARGET="linux-x86_64" # or linux-arm64
TAG="v0.15.0"
ARCHIVE="rpce-blood-${TAG}-${TARGET}.tar.gz"
curl -fsSLO "https://github.com/dsebban/rpce-blood/releases/download/${TAG}/${ARCHIVE}"
curl -fsSLO "https://github.com/dsebban/rpce-blood/releases/download/${TAG}/SHA256SUMS.txt"

# Verify SHA-256 (fails closed if ${ARCHIVE} is missing from SHA256SUMS.txt!)
line="$(grep -F "  ${ARCHIVE}" SHA256SUMS.txt)" && [ -n "$line" ]
printf '%s\n' "$line" | (sha256sum -c - 2>/dev/null || shasum -a 256 -c -)

tar -xzf "${ARCHIVE}" rpce-blood
install -m 0755 rpce-blood "${HOME}/.local/bin/rpce-blood"
ln -sfn rpce-blood "${HOME}/.local/bin/rpce-cli"
rpce-blood --version
```

Or using the GitHub CLI (`gh`), which automatically resolves the latest tag:

```sh
TARGET="linux-x86_64" # or linux-arm64
gh release download -R dsebban/rpce-blood -p "rpce-blood-*-${TARGET}.tar.gz" -p "SHA256SUMS.txt"
ARCHIVE="$(ls rpce-blood-*-"${TARGET}".tar.gz)"
line="$(grep -F "  ${ARCHIVE}" SHA256SUMS.txt)" && [ -n "$line" ]
printf '%s\n' "$line" | (sha256sum -c - 2>/dev/null || shasum -a 256 -c -)
tar -xzf "${ARCHIVE}" rpce-blood
install -m 0755 rpce-blood "${HOME}/.local/bin/rpce-blood"
```

### Option C — Docker One-Liner

The runtime image runs non-root (`rpce`), sets `REPOPROMPT_STATE_DIR=/state`, `WORKDIR /workspace`, and defaults to `["--backend", "headless"]`:

```sh
docker run -i --rm \
  -v "$PWD:/workspace" \
  -v rpce-state:/state \
  ghcr.io/dsebban/rpce-blood:latest --backend headless
```

Pass provider keys via `-e OPENAI_API_KEY` / `-e ANTHROPIC_API_KEY` (or mount/store `credentials.json` inside the `rpce-state` volume). For local Docker builds and smoke tests, see `make docker-build` and `make docker-smoke`.

### Option D — Build from Source & Install onto `$PATH` (Linux & macOS)

Prerequisites: `clang`, `lld`, `jq` on Linux; Xcode Command Line Tools + `jq` on macOS. The installer uses the Blood version pinned in [`workspace.blood`](workspace.blood).

```sh
./tools/ci/install-blood.sh
export PATH="$HOME/.blood/bin:$HOME/.local/bin:$PATH"
blood pkg fetch
make install-cli install-skills   # installs ~/.local/bin/rpce-blood, ~/.local/bin/rpce-cli, and ~/.agents/skills
make install-debug-cli            # installs isolated ~/.local/bin/rpce-blood-debug -> ~/.local/share/repoprompt-ce-debug/bin/rpce-blood-debug -> ./rpce-blood-debug
rpce-blood --version
rpce-blood-debug --version --raw-json
make debug-cli-status
```

When invoked via `rpce-blood-debug` (or `REPOPROMPT_BLOOD_FLAVOR=debug`), `rpce-blood` automatically isolates its default state directory under `~/.local/share/repoprompt-ce-debug` (or `$XDG_DATA_HOME/repoprompt-ce-debug`) so local dogfooding and testing never touch production `~/.local/share/repoprompt-ce` workspaces, settings, or sessions.

---

## 2. Registering as an MCP Server

`rpce-blood` exposes a newline-delimited JSON-RPC 2.0 MCP stdio server when invoked with `--backend headless` (or whenever stdin is a pipe).

### Generic MCP Client Config (Claude Code, Cursor, Codex, Pi, OpenCode, etc.)

```json
{
  "mcpServers": {
    "repoprompt": {
      "command": "rpce-blood",
      "args": ["--backend", "headless"],
      "env": {
        "REPOPROMPT_MCP_WORKING_DIRS": "/abs/path/to/repo",
        "REPOPROMPT_STATE_DIR": "/abs/path/to/state"
      }
    }
  }
}
```

- `REPOPROMPT_MCP_WORKING_DIRS` *(optional)*: colon- (`:`), semicolon-, or newline-separated workspace root paths auto-bootstrapped into the headless store on startup.
- `REPOPROMPT_STATE_DIR` *(optional)*: isolate or relocate state (workspace store, settings, oracle history, credentials).
- **Docker MCP entry**: set `"command": "docker"` and `"args": ["run", "-i", "--rm", "-v", "/abs/path/to/repo:/workspace", "-v", "rpce-state:/state", "ghcr.io/dsebban/rpce-blood:latest", "--backend", "headless"]`.

### Dual-Era MCP Conformance

`rpce-blood` speaks both MCP protocol eras on the same stdio transport:
- **Modern `2026-07-28`**: `server/discover`, per-request `_meta` (`io.modelcontextprotocol/protocolVersion`, `io.modelcontextprotocol/clientCapabilities`), `resultType: "complete"`, `_meta["io.modelcontextprotocol/serverInfo"]`, and JSON-RPC error `-32022` on unsupported protocol versions.
- **Legacy `2025-11-25` / `2025-06-18`**: classic `initialize` handshake (older requests such as `2024-11-05` negotiate up to `2025-11-25` per MCP spec).
- **Strict JSON-RPC 2.0**: rejects `null` request IDs and batch arrays with `-32600`.

---

## 3. Configuring Models & Providers (Step-by-Step)

### Step 1: Know Your State Directory

`rp_core.state_root_dir()` resolves the state root in strict priority order:

1. `REPOPROMPT_MCP_HEADLESS_PROFILE_DIR`
2. `REPOPROMPT_STATE_DIR`
3. `$XDG_DATA_HOME/repoprompt-ce`
4. `$HOME/.local/share/repoprompt-ce`
5. `${TMPDIR:-/tmp}/repoprompt-ce-state-<user>` (fallback when `XDG_DATA_HOME` and `HOME` are unset)

`<config_dir>` holds the files you edit. It is `~/.rpce-blood` for the default state directory (`~/.rpce-blood-debug` for the debug flavor, `profiles/<slug>` below it for a named profile). When you choose a different state directory with (1), (2) or `--state-dir`, `<config_dir>` is that directory. Naming the default path explicitly still uses `~/.rpce-blood`, so one state directory never has two configs.

- `<config_dir>/models.json` — Oracle, context builder and role models, provider endpoints and headers, CLI paths
- `<config_dir>/credentials.json` — optional stored API keys, `chmod 600` (`<state_dir>/credentials.json` is still read)
- `<state_dir>/settings/direct-settings.json` — every other `app_settings` value

Older versions kept models in `direct-settings.json` and `providers.json`. The first run copies them to `models.json` and leaves the old files alone; after that they are ignored, even if you delete `models.json`. The debug flavor starts without models: it never copies them from the release setup.

### Step 2: Configure API Keys (Env Vars or `credentials.json`)

Environment variables are checked **first** (in the exact order listed), falling back to `<config_dir>/credentials.json`.

| Canonical Provider | Aliases Accepted | API Key Env Vars (Priority Order) | Base URL Override Env Var | Default Base URL |
| :--- | :--- | :--- | :--- | :--- |
| `openai` | `openai-responses`, `openai_responses` | `OPENAI_API_KEY` | `OPENAI_BASE_URL` | `https://api.openai.com/v1` |
| `anthropic` | — | `ANTHROPIC_API_KEY` | `ANTHROPIC_BASE_URL` | `https://api.anthropic.com/v1` |
| `gemini` | `google`, `google-gemini` | `GEMINI_API_KEY`, `GOOGLE_API_KEY` | `GEMINI_BASE_URL` | `https://generativelanguage.googleapis.com/v1beta/openai` |
| `openrouter` | — | `OPENROUTER_API_KEY` | `OPENROUTER_BASE_URL` | `https://openrouter.ai/api/v1` |
| `deepseek` | — | `DEEPSEEK_API_KEY` | `DEEPSEEK_BASE_URL` | `https://api.deepseek.com/v1` |
| `opencode-go` | — | `OPENCODE_API_KEY`, `OPENCODE_GO_API_KEY` | `OPENCODE_GO_BASE_URL` | `https://opencode.ai/inference/go/openai/v1` |
| `grok` | `xai`, `x.ai` | `GROK_API_KEY`, `XAI_API_KEY` | `GROK_BASE_URL` | `https://api.x.ai/v1` |
| `groq` | — | `GROQ_API_KEY` | `GROQ_BASE_URL` | `https://api.groq.com/openai/v1` |
| `fireworks` | — | `FIREWORKS_API_KEY` | `FIREWORKS_BASE_URL` | `https://api.fireworks.ai/inference/v1` |
| `zai` | `z.ai`, `z-ai`, `glm` | `ZAI_API_KEY` | `ZAI_BASE_URL` | `https://api.z.ai/api/paas/v4` |
| `kimi` | `moonshot`, `kimicode` | `KIMI_API_KEY` | `KIMI_BASE_URL` | `https://api.moonshot.ai/v1` |
| `azure` | `azure-openai`, `azure_openai` | `AZURE_OPENAI_API_KEY` | `AZURE_OPENAI_ENDPOINT` | *(required)* |
| `ollama` | — | `OLLAMA_HOST`, `OLLAMA_API_KEY` | `OLLAMA_HOST` | `http://127.0.0.1:11434/v1` |
| `surf` | `surf-blood`, `gemini-web` | *(browser cookies; `rpce-blood surf wizard`)* | `SURF_BLOOD_BASE_URL` | *(in-process Gemini Web)* |
| `custom` | — | `REPOPROMPT_CUSTOM_API_KEY` | `REPOPROMPT_CUSTOM_BASE_URL` | *(required)* |

If storing keys on disk instead of env vars, create `<config_dir>/credentials.json` (`chmod 600`):

```json
{
  "version": 1,
  "api_keys": {
    "openai": "sk-...",
    "anthropic": "sk-ant-...",
    "gemini": "AIza...",
    "openrouter": "sk-or-...",
    "custom": "my-gateway-token"
  }
}
```

### Step 3: Custom / Local OpenAI-Compatible Gateways (LiteLLM, Ollama, vLLM, Proxies)

Base URL resolution precedence: explicit override > `models.json` `providers.<id>.base_url` > provider env var > built-in default.

Add the gateway to `<config_dir>/models.json` (full example in Step 4):

```json
{
  "providers": {
    "custom": { "base_url": "http://localhost:8787/v1", "headers": { "X-Workspace": "agent-ci" } },
    "ollama": { "base_url": "http://localhost:11434/v1" }
  }
}
```

Or configure the `custom` gateway purely via environment variables:

```sh
export REPOPROMPT_CUSTOM_BASE_URL="http://localhost:8787/v1"
export REPOPROMPT_CUSTOM_API_KEY="sk-local-proxy"
```

Note: for `ollama`, if `OLLAMA_HOST` omits `/v1` (e.g. `127.0.0.1:11434`), `rpce-blood` automatically appends `/v1`.

### Step 4: Choose Models (`models.json` or `app_settings`)

```json
{
  "oracle": { "primary": "devin:gemini-4-neon-high", "additional": ["custom/my-model"] },
  "context_builder": "claudeCode:claude-sonnet-5-6:low",
  "roles": {
    "pair": "fxBlood:claude-opus-5-6:low",
    "engineer": "claudeCode:claude-sonnet-5-6",
    "explore": "claudeCode:claude-haiku-4-5",
    "design": "devin:gemini-4-neon-high"
  },
  "providers": { "custom": { "base_url": "http://localhost:8787/v1" } },
  "permissions": { "fxBlood": "yolo", "acp": "workspace", "claude": "workspace" },
  "cli": { "claude": "/usr/local/bin/claude" }
}
```

Every key is optional, and nothing has a built-in model: using an unset role or Oracle is an error that names the key. `pair` is the default for `agent_run`. A mistake in the file is reported with its path and field. Do not put API keys here; `api_key` fields are refused.

`permissions.fxBlood` applies to every FX start and resume, including scouts. Omit it for `yolo` (`full-access`), which permits ordinary file writes and shell commands without approval. FX still protects its control files. `auto` and `ask` may fail a noninteractive turn when approval is required. Choose the mode in the active profile's `models.json`. The exception is `context_builder` discovery with `context_builder.model = fxBlood:<model>`: it always runs in `ask` mode with every tool that is not read-only denied.

`permissions.acp` decides what happens when an ACP agent (`devin`, `cursor`, `openCode`, `grokBuild`, `antigravity`) asks for permission during a writable turn. The default, `workspace`, approves only reads and edits inside the workspace and refuses everything else, including builds, tests and other commands. `full-access` approves every request once, including commands and paths outside the workspace, so use it only in trusted repositories. Read-only turns are always refused. Actions the agent's own configuration already allows never reach this check.

`permissions.claude` sets what Claude Code agents (`claudeCode`, `claudeCodeGLM`, `kimiCode`, `customClaudeCompatible`) may do during a writable turn. The default, `workspace`, runs them with `--permission-mode acceptEdits`: they read and edit inside the workspace, but other actions such as shell commands are refused unless your Claude settings already allow them. `full-access` runs them with `bypassPermissions`, so every tool, including shell commands and paths outside the workspace, runs without asking; use it only in trusted repositories. Read-only turns, such as `explore`, are unchanged.

`app_settings` edits the same file and keeps fields it does not know.

Model identifiers use `<provider>/<model>` for HTTP providers (e.g. `anthropic/claude-opus-4-6`, `openai/o3`, `gemini/gemini-2.5-pro`, `google/gemini-2.5-pro`, `ollama/qwen2.5-coder:32b`, `custom/my-model`) and `<agent>:<model>` for CLI agent runners (e.g. `claudeCode:claude-opus-4-6`, `codexExec:gpt-5.3-codex`).

```sh
# Primary Oracle / planning model (used by ask_oracle, oracle_send, context_builder)
rpce-blood -c app_settings -j '{"op":"set","key":"models.planning_model","value":"anthropic/claude-opus-4-6"}'
# Examples: "openai/o3", "openai/gpt-5.2", "custom/my-model", "ollama/qwen2.5-coder:32b"

# Parallel Multi-Oracle lanes (up to 4 unique additional models)
rpce-blood -c app_settings -j '{"op":"set","key":"models.additional_oracle_models","value":["google/gemini-2.5-pro"]}'

# Enable and set explicit sampling temperature (0.0..2.0)
rpce-blood -c app_settings -j '{"op":"set","key":"models.temperature_enabled","value":true}'
rpce-blood -c app_settings -j '{"op":"set","key":"models.temperature","value":0.3}'

# Inspect all model settings
rpce-blood -c app_settings -j '{"op":"get","group":"models"}'
```

Useful related keys in `app_settings`:
- `roles.pair`, `roles.engineer`, `roles.explore`, `roles.design` — one role each (accepted by `get` and `set`, not shown by `list`)
- `models.preferred_compose_model` — sets `roles.pair` and `roles.engineer` together; reads `null` when they differ
- `models.custom_planning_prompt` — extra system prompt appended in `plan` mode
- `context_builder.agent` (`auto` | `codex` | `claude` | `gemini` | `builtin`) and `context_builder.model`

### Step 5: CLI Provider Binary Overrides

Override CLI agent binary paths via environment variables (or `cli` in `models.json`):

| Agent Kind | Default Binary | Env Var Override |
| :--- | :--- | :--- |
| `claudeCode` / `claudeCodeGLM` / `kimiCode` / `customClaudeCompatible` | `claude` | `REPOPROMPT_CLAUDE_COMMAND` |
| `codexExec` | `codex` | `REPOPROMPT_CODEX_COMMAND` |
| `openCode` | `opencode` | `REPOPROMPT_OPENCODE_COMMAND` |
| `cursor` | `cursor-agent` | `REPOPROMPT_CURSOR_COMMAND` |
| `grokBuild` | `grok` | `REPOPROMPT_GROK_COMMAND` |
| `antigravity` | `agy` | `REPOPROMPT_AGY_COMMAND` |
| `devin` | `devin` | `REPOPROMPT_DEVIN_COMMAND` |
| `fxBlood` | Embedded in `rpce-blood` | `REPOPROMPT_FX_BLOOD_COMMAND` (optional external FX CLI) |

Deep Swarm uses `antigravity:gemini-4-neon-xhigh` via the signed-in `agy acp` CLI and `fxBlood:opencode-go/deepseek-v4.1-flash` for workers. No additional worker CLI is needed. Only set `cli.fx-blood` in `models.json` or the environment override to deliberately use an external FX build. Batch through `agent_explore` if `roles.explore` matches. Otherwise use `agent_run` with the explicit worker model. Keep shared settings unchanged.

### Surf: Gemini Web as an Oracle

`rpce-blood surf wizard|status|refresh|import|export|models` manages the Google session cookies for `surf/gemini-4-{carbon,neon,hydrogen}-{high,medium,low}`. Cookies are stored mode `0600` under `<config_dir>/surf/cookies/`, rotated automatically, and first imported from `~/.surf-blood` if present. Set `providers.surf.base_url` or `SURF_BLOOD_BASE_URL` to use a running surf-blood server instead.

When [Hemoglobin](https://github.com/G-man3207/Hemoglobin/releases) (`hemo`) is on `PATH` or in `REPOPROMPT_HEMO_COMMAND`, surf answers through that embedded headless browser on Linux and macOS and needs no cookies. Sign in once with `hemo --profile gemini https://gemini.google.com/app`, close the window, then run `rpce-blood surf wizard`. The browser runs only during a request (about 0.7 GB at its peak). `SURF_BROWSER_PROFILE` names another profile and `SURF_GEMINI_TRANSPORT=http` goes back to cookies. In containers keep the profile on a private volume: it holds a live login. See [known gaps](docs/known-gaps.md#surf-gemini-web).

The container image includes `hemo`. Sign in once over a password-protected remote screen that only your machine can reach, then run as usual with the same volume:

```sh
docker build -f Dockerfile.login -t rpce-blood-login .
docker run --rm -it -p 127.0.0.1:5900:5900 -v rpce-state:/state rpce-blood-login   # open the printed vnc:// address
docker run --rm -v rpce-state:/state ghcr.io/dsebban/rpce-blood:latest surf wizard --model gemini-4-neon-high --set-oracle
```

On a remote host, reach port 5900 through `ssh -L 5900:127.0.0.1:5900 HOST`. Never publish it on a public address. Everyone who can read the volume can use that Google account.

**Changed in v0.15.0:** wherever `hemo` is installed, the container image included, surf no longer uses saved cookies. Sign in once as above, or set `SURF_GEMINI_TRANSPORT=http` to keep them.

### Step 6: Verify Model Configuration

```sh
rpce-blood -e 'oracle_utils op=models'
```

Inspect `planning_model`, `additional_oracle_models`, `available_count`, and each entry's `"available": true|false` status.

---

## 4. Essential CLI & MCP Workflows for Agents

Every workflow works identically via MCP tool calls (`tools/call`), direct CLI JSON (`rpce-blood -c <tool> -j '<json>'`), or chained exec shorthand (`rpce-blood -e '<cmd1> && <cmd2>'`). Add `--raw-json` for machine-readable output and `--working-dir /path/to/repo` (or `--context-id <uuid>`) to target a workspace explicitly.

### Workspace Binding (`bind_context`, `manage_workspaces`)

```sh
rpce-blood -c bind_context -j '{"op":"status"}'
rpce-blood -c bind_context -j '{"op":"list"}'
rpce-blood -c bind_context -j '{"op":"bind","working_dirs":["/abs/path/to/repo"]}'
rpce-blood -c manage_workspaces -j '{"action":"create","name":"my-repo","folder_path":"/abs/path/to/repo","switch_to_created":true}'
```

### Explore: Tree, CodeMaps & Search (`get_file_tree`, `get_code_structure`, `file_search`, `read_file`)

```sh
rpce-blood -e 'tree --max-depth 2'
rpce-blood -e 'structure pkg/core/lib.blood --expand used_by'
rpce-blood -e 'structure pkg/core/lib.blood --expand both --depth 2'
rpce-blood -e 'search "state_root_dir" --extensions .blood'
rpce-blood -e 'read pkg/core/lib.blood 1 80'
```

Direct MCP equivalents: `get_file_tree`, `get_code_structure` (`paths`, `expand: "uses"|"used_by"|"both"`, `depth: 1..4`), `file_search` (`pattern`, `mode`, `filter: {"extensions":[...],"exclude":[...]}`), `read_file`.

### Selection & Prompt Packaging (`manage_selection`, `workspace_context`, `prompt`)

```sh
# Replace selection, inspect token budget, and render packaged XML/markdown context
rpce-blood -e 'select set pkg/core/lib.blood pkg/settings/catalog.blood && context'

# Slice specific line ranges and export prompt/context (path-confined inside workspace)
rpce-blood -e 'select add pkg/core/lib.blood:180-235 && context --all'
rpce-blood -c prompt -j '{"op":"set","text":"Focus on state_root_dir precedence."}'
```

### Context Builder & Multi-Oracle (`context_builder`, `ask_oracle`, `oracle_send`)

```sh
# Autonomous file discovery + optional answer/plan/review response
rpce-blood -e 'builder "Explain how settings CAS saving works" --response-type question'
rpce-blood -c context_builder -j '{"instructions":"<task>Design a new provider adapter</task>","response_type":"plan","export_response":true}'
rpce-blood -c context_builder -j '{"instructions":"<task>Review uncommitted changes</task>","response_type":"review"}'

# Direct Oracle send/continue (modes: chat | plan | review; edit is rejected)
rpce-blood -c ask_oracle -j '{"message":"Audit path confinement in pkg/fs","mode":"plan","new_chat":true}'
rpce-blood -c oracle_send -j '{"message":"Now list concrete edge cases","chat_id":"<returned_uuid>","mode":"chat"}'
```

Note: for `review` mode with git diff context, publish diff artifacts first via `git`:

```sh
rpce-blood -c git -j '{"op":"diff","compare":"main","artifacts":true,"scope":"selected"}'
```

### Safe File Edits (`apply_edits`, `file_actions`)

Provide **exactly one** mode (`rewrite`, `search`+`replace`, or `edits`):

```sh
rpce-blood -c apply_edits -j '{"path":"pkg/core/lib.blood","search":"old_fn","replace":"new_fn"}'
rpce-blood -c apply_edits -j '{"path":"notes.md","rewrite":"# Notes\n","on_missing":"create"}'
rpce-blood -c apply_edits -j '{"path":"src/app.ts","edits":[{"search":"a","replace":"b"},{"search":"c","replace":"d"}]}'
```

### Read-Only Git & Worktrees (`git`, `manage_worktree`)

```sh
rpce-blood -e 'git status'
rpce-blood -e 'git diff --compare main --detail files'
rpce-blood -c git -j '{"op":"log","count":10}'
rpce-blood -c manage_worktree -j '{"op":"list"}'
rpce-blood -c manage_worktree -j '{"op":"create","branch":"feat/my-change","path":"/abs/path/to/wt"}'
```

Discover all 32 tools, tool groups, and full schemas at any time:

```sh
rpce-blood --list-tools
rpce-blood --list-tools=groups
rpce-blood --describe <tool_name>
rpce-blood --tools-schema=explore
rpce-blood -s tools-snapshot.json
```

Use `agent_run` with `worktree_create: true`, a unique `worktree_branch` and a pinned `worktree_base_ref` for each writer. `manage_worktree` and agent launches use embedded Sap by default on macOS/APFS and Linux btrfs/bcachefs, and Git elsewhere. Set `SAP_NO_CLONE=1` to force a Git checkout. Inspect the registered worktrees before retrying a failed creation.

### Installing & Managing RepoPrompt Workflow Skills (`skillsVersion = 69`)

`rpce-blood` bundles all 10 RepoPrompt workflow skills (`rp-orchestrate`, `rp-deep-swarm`, `rp-deep-plan`, `rp-optimize`, `rp-build`, `rp-review`, `rp-refactor`, `rp-investigate`, `rp-oracle-export`, `rp-reminder`) in both **MCP** (`/rp-deep-swarm`, `/rp-build`) and **CLI** (`/rp-deep-swarm-cli`, `/rp-build-cli`) variants:

```sh
# Install MCP skills globally into ~/.agents/skills (works across Codex, Pi, OpenCode, Cursor, Claude)
rpce-blood skills install --global --mcp --target agents

# Install CLI skills (using `rpce-cli` or `rpce-blood`) into a project's .agents/skills and .claude/skills
rpce-blood skills install --workspace . --cli --target agents,claude --cli-command rpce-cli

# Inspect, update, render, or uninstall managed skills
rpce-blood skills status --global --workspace . --target all
rpce-blood skills update --global --target all
rpce-blood skills render rp-orchestrate --cli --cli-command rpce-cli
rpce-blood skills uninstall --global --target all
```

To install `rpce-blood` AND a drop-in `rpce-cli` symlink into `~/.local/bin`:

```sh
make install-cli
```

---

## 5. Developer & Contributor Guidelines (Modifying `rpce-blood`)

If you are editing `.blood` source files in this repository, use the Blood version pinned in [`workspace.blood`](workspace.blood) and follow these language rules and workspace gates. Run `blood guide` (syntax/laws) and `blood guide std` (typed stdlib signatures) before guessing APIs.

Read these first:

- [`docs/blood-pitfalls.md`](docs/blood-pitfalls.md) before writing Blood.
- [`docs/testing.md`](docs/testing.md) before adding tests, and [`docs/tear.md`](docs/tear.md) when you change shared state, locking or the MCP protocol.
- [`docs/ci-cd.md`](docs/ci-cd.md) before editing workflows, install scripts or Dockerfiles.
- [`docs/known-gaps.md`](docs/known-gaps.md) for open problems. Remove an entry when you fix it.

### Blood Language Rules

- **No `let mut`**: all `let` bindings are reassignable by default; write `let x = 0`, never `let mut x = 0`. Use `mut` only on function parameters and call-site arguments (`fn push(mut out: Bytes)` / `push(mut out)`).
- **No block comments (`/* ... */`)**: use `//` and `///` line comments only.
- **No parameter named `self`**: `self` is reserved/disallowed as a method parameter name; name receiver parameters descriptively (e.g. `doc: SettingsDocument`, `ctx: RuntimeContext`, `mut out: Bytes`).
- **Dot-prefixed enum variants**: always write `.Some(x)` / `.None` (or `Option.Some(x)`), `.Ok`/`.Err`, and check with `is .Some(x)` or `match`.
- **Capabilities & effects**: declare `needs { ... }` and `fails { ... }` accurately and keep `package.blood` capability grants minimal.
- **12-package DAG**: respect architectural boundaries in `bandage.toml` (`rp_core` -> foundations -> services -> domain -> `rp_oracle` -> `rp_mcp` -> `rp_cli`). No upward or cyclic dependencies.

### Required Verification Commands

Before considering any code change done:

```sh
# Fast inner loop
blood check && blood test && blood lint cli pkg && bandage --format human

# Full local verification pipeline (check + lint + test + bandage + build + smoke)
make verify

# Audit only your branch delta against origin/main (fails on any new warnings/errors)
make bandage-audit
```

If `bandage` is not yet installed, run `make install-bandage` first.

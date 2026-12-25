#!/usr/bin/env bash
set -euo pipefail

# End-to-end smoke test suite for `rpce-blood`.
# Runs in an isolated temporary REPOPROMPT_STATE_DIR so it never mutates user state.

BIN="${1:-./rpce-blood}"

if [ ! -x "$BIN" ]; then
    printf 'smoke: binary not found or not executable: %s\n' "$BIN" >&2
    exit 1
fi

REPO_ROOT="$(pwd)"
case "$BIN" in
    /*) ABS_BIN="$BIN" ;;
    *)  ABS_BIN="$REPO_ROOT/$BIN" ;;
esac
REVIEW_SH="$REPO_ROOT/tools/ci/review.sh"

command -v jq >/dev/null 2>&1 || {
    printf 'smoke: jq is required on PATH\n' >&2
    exit 1
}

TMPSTATE="$(mktemp -d)"
trap 'rm -rf "$TMPSTATE"' EXIT
export REPOPROMPT_STATE_DIR="$TMPSTATE"

pass() { printf '  [PASS] %s\n' "$1"; }
fail() { printf '  [FAIL] %s\n' "$1" >&2; exit 1; }

printf 'smoke: testing %s (state=%s)\n' "$BIN" "$TMPSTATE"

# 1. --version and --help
ver_out="$("$BIN" --version)"
printf '%s' "$ver_out" | grep -q 'repoprompt-blood 0.3.0-blood' || fail "--version missing repoprompt-blood 0.3.0-blood: $ver_out"
help_out="$("$BIN" --help)"
printf '%s' "$help_out" | grep -q -- '--backend headless' || fail "--help missing --backend headless"
pass "--version and --help"

# 2. prompt op=export path confinement rejection (/tmp/...)
set +e
export_out="$("$BIN" -c prompt -j '{"op":"export","path":"/tmp/rpce-blood-escape-smoke.txt"}' --raw-json 2>&1)"
export_rc=$?
set -e
[ "$export_rc" -ne 0 ] || fail "prompt export to /tmp unexpectedly succeeded: $export_out"
printf '%s' "$export_out" | jq -e '.ok == false and .error.code == "denied"' >/dev/null \
    || fail "prompt export confinement error malformed: $export_out"
[ ! -e "/tmp/rpce-blood-escape-smoke.txt" ] || fail "prompt export created file outside workspace!"
pass "prompt op=export path confinement rejects /tmp escape"

# 3. bind_context op=status stable context_id persistence across invocations
status1="$("$BIN" -c bind_context -j '{"op":"status"}' --raw-json)"
ctx1="$(printf '%s' "$status1" | jq -r '.context_id')"
[ -n "$ctx1" ] && [ "$ctx1" != "null" ] || fail "bind_context status #1 missing context_id: $status1"
status2="$("$BIN" -c bind_context -j '{"op":"status"}' --raw-json)"
ctx2="$(printf '%s' "$status2" | jq -r '.context_id')"
[ "$ctx1" = "$ctx2" ] || fail "bind_context context_id drifted: $ctx1 != $ctx2"
pass "bind_context op=status persists stable context_id ($ctx1)"

# 4. file_search with pre-cap filter.extensions & filter.exclude
search_out="$("$BIN" -c file_search -j '{"pattern":"state_root_dir","mode":"content","filter":{"extensions":[".blood"],"exclude":["pkg/mcp"]}}' --raw-json)"
printf '%s' "$search_out" | grep -q 'pkg/core/lib.blood' \
    || fail "file_search did not find pkg/core/lib.blood: $search_out"
if printf '%s' "$search_out" | grep -q 'pkg/mcp/'; then
    fail "file_search did not exclude pkg/mcp: $search_out"
fi
if printf '%s' "$search_out" | grep -q 'tools/ci/smoke.sh'; then
    fail "file_search did not apply .blood extension filter: $search_out"
fi
pass "file_search with filter.extensions and filter.exclude"

# 5. get_code_structure on pkg/core/lib.blood (.blood CodeMap graph)
codemap_out="$("$BIN" -c get_code_structure -j '{"paths":["pkg/core/lib.blood"]}' --raw-json)"
printf '%s' "$codemap_out" | grep -q 'pkg/core/lib.blood \[seed, blood\]' \
    || fail "get_code_structure missing .blood graph node: $codemap_out"
printf '%s' "$codemap_out" | grep -q 'pub struct RpError' \
    || fail "get_code_structure missing RpError signature: $codemap_out"
pass "get_code_structure parses native .blood CodeMap graph"

# 6. Dual-era MCP stdio conformance
# 6a. Modern 2026-07-28 server/discover + tools/list (32 tools)
mcp_modern_out="$(
    printf '%s\n%s\n' \
        '{"jsonrpc":"2.0","id":1,"method":"server/discover","params":{"protocolVersion":"2026-07-28","clientInfo":{"name":"smoke","version":"1.0"}}}' \
        '{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}' \
        | "$BIN" --backend headless
)"
line1="$(printf '%s\n' "$mcp_modern_out" | sed -n '1p')"
line2="$(printf '%s\n' "$mcp_modern_out" | sed -n '2p')"

printf '%s' "$line1" | jq -e '
    .id == 1
    and .result.resultType == "complete"
    and (.result._meta["io.modelcontextprotocol/serverInfo"].name == "repoprompt-blood")
    and (.result.supportedProtocolVersions | index("2026-07-28") != null)
' >/dev/null || fail "MCP 2026-07-28 server/discover mismatch: $line1"

tool_count="$(printf '%s' "$line2" | jq -r '.result.tools | length')"
[ "$tool_count" -eq 32 ] || fail "MCP tools/list expected 32 tools, got ${tool_count}"
pass "MCP 2026-07-28 server/discover (_meta, resultType=complete) + tools/list (32 tools)"

# 6b. Unsupported modern protocolVersion -> -32022
unsup_out="$(
    printf '%s\n' \
        '{"jsonrpc":"2.0","id":11,"method":"ping","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2099-01-01","io.modelcontextprotocol/clientCapabilities":{}}}}' \
        | "$BIN" --backend headless
)"
printf '%s' "$unsup_out" | jq -e '.id == 11 and .error.code == -32022' >/dev/null \
    || fail "MCP unsupported protocolVersion expected -32022, got: $unsup_out"
pass "MCP unsupported protocolVersion returns -32022"

# 6c. Legacy 2025-11-25 initialize
legacy_out="$(
    printf '%s\n' \
        '{"jsonrpc":"2.0","id":3,"method":"initialize","params":{"protocolVersion":"2025-11-25","clientInfo":{"name":"smoke","version":"1.0"}}}' \
        | "$BIN" --backend headless
)"
printf '%s' "$legacy_out" | jq -e '
    .id == 3
    and .result.protocolVersion == "2025-11-25"
    and .result.serverInfo.name == "repoprompt-blood"
' >/dev/null || fail "MCP legacy 2025-11-25 initialize mismatch: $legacy_out"
pass "MCP legacy 2025-11-25 initialize conformance"

# 6d. Strict JSON-RPC: null id -> -32600
null_id_out="$(
    printf '%s\n' \
        '{"jsonrpc":"2.0","id":null,"method":"tools/list"}' \
        | "$BIN" --backend headless
)"
printf '%s' "$null_id_out" | jq -e '.error.code == -32600' >/dev/null \
    || fail "MCP null id expected -32600, got: $null_id_out"
pass "MCP null id rejected with -32600"

# 6e. Strict JSON-RPC: batch array -> -32600
batch_out="$(
    printf '%s\n' \
        '[{"jsonrpc":"2.0","id":1,"method":"tools/list"}]' \
        | "$BIN" --backend headless
)"
printf '%s' "$batch_out" | jq -e '.error.code == -32600' >/dev/null \
    || fail "MCP batch array expected -32600, got: $batch_out"
pass "MCP JSON-RPC batch array rejected with -32600"

# 7. Managed skills installer (`skills install --global --both --target agents`) & drop-in CLI flags
FAKE_HOME="$TMPSTATE/fake-home"
mkdir -p "$FAKE_HOME"
HOME="$FAKE_HOME" "$BIN" skills install --global --both --target agents --cli-command rpce-cli --raw-json >/dev/null
[ -f "$FAKE_HOME/.agents/skills/rp-build/SKILL.md" ] || fail "missing rp-build/SKILL.md"
[ -f "$FAKE_HOME/.agents/skills/rp-build-cli/SKILL.md" ] || fail "missing rp-build-cli/SKILL.md"
grep -q 'name: "rp-build-cli"' "$FAKE_HOME/.agents/skills/rp-build-cli/SKILL.md" || fail "rp-build-cli frontmatter name mismatch"
grep -q 'allow_implicit_invocation: true' "$FAKE_HOME/.agents/skills/rp-reminder/agents/openai.yaml" || fail "rp-reminder implicit policy mismatch"
grep -q 'allow_implicit_invocation: false' "$FAKE_HOME/.agents/skills/rp-reminder-cli/agents/openai.yaml" || fail "rp-reminder-cli implicit policy mismatch"
"$BIN" --list-tools=groups | grep -q 'explore' || fail "--list-tools=groups missing explore"
"$BIN" -s "$TMPSTATE/snap.json" >/dev/null
jq -e '.tools | length == 32' "$TMPSTATE/snap.json" >/dev/null || fail "-s snapshot tool count != 32"
pass "Managed skills installer (v65 MCP+CLI) & drop-in CLI flags (--list-tools=groups, -s)"

# 8. `review.sh` state isolation, `[rpce-debug ...]`-only file sink, and single-lane OpenAI token accounting
CALLER_PROF="$(mktemp -d)"
MOCK_CLAUDE="$TMPSTATE/mock-claude.sh"
cat > "$MOCK_CLAUDE" <<'EOF'
#!/bin/sh
echo 'RAW_STDERR_SHOULD_NEVER_ENTER_DEBUG_LOG' >&2
echo '{"type":"result","subtype":"success","session_id":"smoke-rev","result":"Verdict: No findings — clean smoke test"}'
EOF
chmod +x "$MOCK_CLAUDE"
MOCK_CODEX="$TMPSTATE/mock-codex.sh"
cat > "$MOCK_CODEX" <<'EOF'
#!/bin/sh
echo '{"type":"thread.started","thread_id":"thr_smoke"}'
echo '{"type":"item.completed","item":{"type":"agent_message","text":"Verdict: No findings — codex single lane"}}'
echo '{"type":"turn.completed","usage":{"input_tokens":1000,"cached_input_tokens":800,"output_tokens":50}}'
EOF
chmod +x "$MOCK_CODEX"
REVIEW_REPO="$TMPSTATE/review-repo"
REVIEW_ERR="$TMPSTATE/review-step.err"
run_review_checked() {
    local step_label="$1"
    shift
    if ! "$@" >"$REVIEW_ERR" 2>&1; then
        printf '  [FAIL] %s (diagnostics: %s)\n' "$step_label" "$(cat "$REVIEW_ERR")" >&2
        exit 1
    fi
}
mkdir -p "$REVIEW_REPO"
(
    cd "$REVIEW_REPO"
    git init -q -b main
    git config user.email "smoke@repoprompt.dev"
    git config user.name "Smoke"
    git config commit.gpgsign false
    printf 'v1\n' > a.txt
    git add a.txt
    git commit -q --no-gpg-sign -m "init"
    printf 'v2\n' > a.txt
    git commit -q -a --no-gpg-sign -m "second"
    run_review_checked "review.sh state isolation" env \
        REPOPROMPT_MCP_HEADLESS_PROFILE_DIR="$CALLER_PROF" \
        REPOPROMPT_MCP_HEADLESS_PROFILE="caller-prof" \
        REPOPROMPT_CLAUDE_COMMAND="$MOCK_CLAUDE" \
        ANTHROPIC_API_KEY="sk-ant-smoke-dummy" \
        OPENAI_API_KEY="" \
        "$REVIEW_SH" "$ABS_BIN" "HEAD~1" "$TMPSTATE/review-out.md" "$TMPSTATE/review-debug.log"

    # Single-lane OpenAI/codexExec (`provider: "codexExec"`, `input_tokens: 1000`, `cache_read_tokens: 800`):
    # `input_tokens` already includes cached tokens, so footer MUST format `1000 in (800 cached)` (NOT `1800`)!
    run_review_checked "review.sh single-lane codex token accounting" env \
        RPCE_REVIEW_DISCOVERY_MODEL="builtin" \
        RPCE_REVIEW_ORACLE_MODEL="codexExec:gpt-5.3-codex" \
        RPCE_REVIEW_SECOND_ORACLE="none" \
        REPOPROMPT_CODEX_COMMAND="$MOCK_CODEX" \
        OPENAI_API_KEY="sk-openai-smoke-dummy" \
        "$REVIEW_SH" "$ABS_BIN" "HEAD~1" "$TMPSTATE/review-codex.md" "$TMPSTATE/review-codex-debug.log"

    # 3-arg invocation (omitting 4th `<debug.log>`) under Bash 3.2 `set -u` + legacy `RPCE_REVIEW_MODEL` fallback!
    run_review_checked "review.sh 3-arg RPCE_REVIEW_MODEL fallback" env \
        RPCE_REVIEW_DISCOVERY_MODEL="builtin" \
        RPCE_REVIEW_MODEL="codexExec:gpt-5.3-codex" \
        RPCE_REVIEW_SECOND_ORACLE="none" \
        REPOPROMPT_CODEX_COMMAND="$MOCK_CODEX" \
        OPENAI_API_KEY="sk-openai-smoke-dummy" \
        "$REVIEW_SH" "$ABS_BIN" "HEAD~1" "$TMPSTATE/review-legacy-3arg.md"

    # `RPCE_REVIEW_ORACLE_MODEL` takes precedence over `RPCE_REVIEW_MODEL` when both are set!
    run_review_checked "review.sh RPCE_REVIEW_ORACLE_MODEL precedence" env \
        RPCE_REVIEW_DISCOVERY_MODEL="builtin" \
        RPCE_REVIEW_ORACLE_MODEL="claudeCode:claude-sonnet-5-6:high" \
        RPCE_REVIEW_MODEL="codexExec:gpt-5.3-codex" \
        RPCE_REVIEW_SECOND_ORACLE="none" \
        REPOPROMPT_CLAUDE_COMMAND="$MOCK_CLAUDE" \
        ANTHROPIC_API_KEY="sk-ant-smoke-dummy" \
        "$REVIEW_SH" "$ABS_BIN" "HEAD~1" "$TMPSTATE/review-precedence.md"

    # Invalid compare ref MUST fail closed with non-zero exit code!
    set +e
    RPCE_REVIEW_DISCOVERY_MODEL="builtin" \
    RPCE_REVIEW_ORACLE_MODEL="claudeCode:claude-sonnet-5-6:high" \
    RPCE_REVIEW_SECOND_ORACLE="none" \
    REPOPROMPT_CLAUDE_COMMAND="$MOCK_CLAUDE" \
    ANTHROPIC_API_KEY="sk-ant-smoke-dummy" \
    "$REVIEW_SH" "$ABS_BIN" "nonexistent-ref-deadbeef" "$TMPSTATE/review-badref.md" >"$REVIEW_ERR" 2>&1
    bad_ref_rc=$?
    set -e
    [ "$bad_ref_rc" -ne 0 ] || { printf '  [FAIL] expected nonexistent compare ref to fail!\n' >&2; exit 42; }

    # Existing tracked filename (`a.txt`) passed as `compare` MUST NOT be interpreted as a pathspec!
    printf 'v3-dirty\n' > a.txt
    set +e
    RPCE_REVIEW_DISCOVERY_MODEL="builtin" \
    RPCE_REVIEW_ORACLE_MODEL="claudeCode:claude-sonnet-5-6:high" \
    RPCE_REVIEW_SECOND_ORACLE="none" \
    REPOPROMPT_CLAUDE_COMMAND="$MOCK_CLAUDE" \
    ANTHROPIC_API_KEY="sk-ant-smoke-dummy" \
    "$REVIEW_SH" "$ABS_BIN" "a.txt" "$TMPSTATE/review-filename-cmp.md" >"$REVIEW_ERR" 2>&1
    fname_cmp_rc=$?
    set -e
    [ "$fname_cmp_rc" -ne 0 ] || { printf '  [FAIL] expected filename compare ref a.txt to fail closed!\n' >&2; exit 43; }
    git checkout -q -- a.txt

    # Secondary reviewer lane failure emits `::warning::review lane ... failed` to stderr while primary review succeeds!
    MOCK_BAD_CODEX="$TMPSTATE/mock-bad-codex.sh"
    cat > "$MOCK_BAD_CODEX" <<'EOF2'
#!/bin/sh
echo 'secondary-lane-quota-exceeded' >&2
exit 2
EOF2
    chmod +x "$MOCK_BAD_CODEX"
    run_review_checked "review.sh partial lane failure warning" env \
        RPCE_REVIEW_DISCOVERY_MODEL="builtin" \
        RPCE_REVIEW_ORACLE_MODEL="claudeCode:claude-sonnet-5-6:high" \
        RPCE_REVIEW_SECOND_ORACLE="codexExec:gpt-5.3-codex" \
        REPOPROMPT_CLAUDE_COMMAND="$MOCK_CLAUDE" \
        REPOPROMPT_CODEX_COMMAND="$MOCK_BAD_CODEX" \
        ANTHROPIC_API_KEY="sk-ant-smoke-dummy" \
        OPENAI_API_KEY="sk-openai-smoke-dummy" \
        "$REVIEW_SH" "$ABS_BIN" "HEAD~1" "$TMPSTATE/review-partial.md"
    grep -q '^::warning::review lane codexExec:gpt-5.3-codex failed (failed): .*secondary-lane-quota-exceeded' "$REVIEW_ERR" \
        || { printf '  [FAIL] missing ::warning:: line on stderr for failed secondary lane: %s\n' "$(cat "$REVIEW_ERR")" >&2; exit 44; }
    grep -q 'Lane failed (failed)' "$TMPSTATE/review-partial.md" \
        || { printf '  [FAIL] review-partial.md missing failed lane note!\n' >&2; exit 45; }

    # `included_git_diff == false` with failing `git diff` verification MUST fail closed (NOT silently pass)!
    FAKE_BIN="$TMPSTATE/fake-rpce-bin.sh"
    cat > "$FAKE_BIN" <<EOF3
#!/bin/sh
for arg in "\$@"; do
    if [ "\$arg" = "git" ]; then
        echo '{"ok":false,"error":{"code":"internal_error","message":"simulated git diff failure"}}'
        exit 1
    fi
    if [ "\$arg" = "context_builder" ]; then
        echo '{"ok":true,"response_type":"review","discovery_mode":"heuristic","included_git_diff":false,"response":"Verdict: No findings"}'
        exit 0
    fi
done
exec "$ABS_BIN" "\$@"
EOF3
    chmod +x "$FAKE_BIN"
    set +e
    RPCE_REVIEW_DISCOVERY_MODEL="builtin" \
    RPCE_REVIEW_ORACLE_MODEL="claudeCode:claude-sonnet-5-6:high" \
    RPCE_REVIEW_SECOND_ORACLE="none" \
    ANTHROPIC_API_KEY="sk-ant-smoke-dummy" \
    "$REVIEW_SH" "$FAKE_BIN" "HEAD~1" "$TMPSTATE/review-fakediff-fail.md" >"$REVIEW_ERR" 2>&1
    fake_diff_rc=$?
    set -e
    [ "$fake_diff_rc" -ne 0 ] || { printf '  [FAIL] expected failing git diff verification to fail closed!\n' >&2; exit 46; }
    grep -q 'failed to verify git diff summary' "$REVIEW_ERR" \
        || { printf '  [FAIL] missing git diff summary error message: %s\n' "$(cat "$REVIEW_ERR")" >&2; exit 47; }

    # `diff_truncated == true` emits `::warning::review git diff was truncated` on stderr AND a visible Note callout in `review.md`!
    FAKE_TRUNC_BIN="$TMPSTATE/fake-rpce-trunc-bin.sh"
    cat > "$FAKE_TRUNC_BIN" <<EOF4
#!/bin/sh
for arg in "\$@"; do
    if [ "\$arg" = "context_builder" ]; then
        echo '{"ok":true,"response_type":"review","discovery_mode":"heuristic","included_git_diff":true,"diff_truncated":true,"omitted_diff_paths":["pkg/foo/foo_tests.blood","pkg/bar/bar_tests.blood"],"input_tokens":120,"output_tokens":30,"response":"Verdict: Truncation surfaced"}'
        exit 0
    fi
done
exec "$ABS_BIN" "\$@"
EOF4
    chmod +x "$FAKE_TRUNC_BIN"
    run_review_checked "review.sh diff_truncated warning + markdown callout" env \
        RPCE_REVIEW_DISCOVERY_MODEL="builtin" \
        RPCE_REVIEW_ORACLE_MODEL="claudeCode:claude-sonnet-5-6:high" \
        RPCE_REVIEW_SECOND_ORACLE="none" \
        ANTHROPIC_API_KEY="sk-ant-smoke-dummy" \
        "$REVIEW_SH" "$FAKE_TRUNC_BIN" "HEAD~1" "$TMPSTATE/review-trunc.md"
    grep -q '^::warning::review git diff was truncated at 512 KiB; omitted 2 file(s): pkg/foo/foo_tests.blood, pkg/bar/bar_tests.blood' "$REVIEW_ERR" \
        || { printf '  [FAIL] missing ::warning:: line for truncated diff: %s\n' "$(cat "$REVIEW_ERR")" >&2; exit 48; }
    grep -q '> \*\*Note:\*\* Git diff exceeded 512 KiB and was truncated (production files prioritized; omitted 2 file(s): `pkg/foo/foo_tests.blood`, `pkg/bar/bar_tests.blood`).' "$TMPSTATE/review-trunc.md" \
        || { printf '  [FAIL] review-trunc.md missing truncation Note callout: %s\n' "$(cat "$TMPSTATE/review-trunc.md")" >&2; exit 49; }
)
[ -z "$(ls -A "$CALLER_PROF")" ] || { rm -rf "$CALLER_PROF"; fail "review.sh mutated caller REPOPROMPT_MCP_HEADLESS_PROFILE_DIR!"; }
rm -rf "$CALLER_PROF"
grep -q 'Verdict: No findings' "$TMPSTATE/review-out.md" || fail "review.sh did not emit expected markdown review"
if grep -q 'RAW_STDERR_SHOULD_NEVER_ENTER_DEBUG_LOG' "$TMPSTATE/review-debug.log"; then
    fail "review.sh leaked raw non-[rpce-debug] stderr into debug.log!"
fi
if grep -v '^\[rpce-debug ' "$TMPSTATE/review-debug.log" | grep -q .; then
    fail "review.sh wrote non-[rpce-debug] lines into debug.log!"
fi
grep -q '1000 in (800 cached) / 50 out tokens' "$TMPSTATE/review-codex.md" \
    || fail "review.sh double-counted single-lane OpenAI/Codex cached tokens: $(cat "$TMPSTATE/review-codex.md")"
grep -q 'codex single lane' "$TMPSTATE/review-legacy-3arg.md" \
    || fail "review.sh 3-arg or RPCE_REVIEW_MODEL fallback failed: $(cat "$TMPSTATE/review-legacy-3arg.md")"
grep -q 'clean smoke test' "$TMPSTATE/review-precedence.md" \
    || fail "review.sh RPCE_REVIEW_ORACLE_MODEL precedence failed: $(cat "$TMPSTATE/review-precedence.md")"
pass "review.sh state isolation, 3-arg Bash 3.2 safety, RPCE_REVIEW_MODEL fallback, invalid ref fail-closed, and token accounting"

printf 'smoke: all checks passed!\n'

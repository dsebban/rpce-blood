#!/usr/bin/env bash
set -euo pipefail

# End-to-end smoke test suite for `rpce-blood`.
# Runs in an isolated temporary REPOPROMPT_STATE_DIR so it never mutates user state.

BIN="${1:-./rpce-blood}"

if [ ! -x "$BIN" ]; then
    printf 'smoke: binary not found or not executable: %s\n' "$BIN" >&2
    exit 1
fi

command -v jq >/dev/null 2>&1 || {
    printf 'smoke: jq is required on PATH\n' >&2
    exit 1
}

TMPSTATE="$(mktemp -d)"
trap 'rm -rf "$TMPSTATE"' EXIT
export REPOPROMPT_STATE_DIR="$TMPSTATE"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
    GIT_COMMON_DIR GIT_GRAFT_FILE GIT_SHALLOW_FILE GIT_IMPLICIT_WORK_TREE GIT_PREFIX \
    GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT GIT_NO_REPLACE_OBJECTS GIT_REPLACE_REF_BASE

pass() { printf '  [PASS] %s\n' "$1"; }
fail() { printf '  [FAIL] %s\n' "$1" >&2; exit 1; }

printf 'smoke: testing %s (state=%s)\n' "$BIN" "$TMPSTATE"

# 1. --version and --help
ver_out="$("$BIN" --version)"
grep -q 'repoprompt-blood 0.15.0-blood' <<<"$ver_out" || fail "--version missing repoprompt-blood 0.15.0-blood: $ver_out"
help_out="$("$BIN" --help)"
grep -q -- '--backend headless' <<<"$help_out" || fail "--help missing --backend headless"
pass "--version and --help"

python3 "$(dirname "$0")/smoke-fx.py" "$BIN"
pass "Embedded FX worker starts and resumes against a local OpenCode Go fixture"
python3 "$(dirname "$0")/smoke-cancel.py" "$BIN"
python3 "$(dirname "$0")/smoke-surf.py" "$BIN"
pass "surf models, cookie import/status (0600, no values printed) and ask_oracle against a mock surf server"

# Worktree creation must start at the commit, even with a dirty donor and index.
(
    unset REPOPROMPT_MCP_HEADLESS_PROFILE_DIR REPOPROMPT_SESSION_WORKTREE SAP_NO_CLONE
    export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
    tmp="$(cd "$TMPSTATE" && pwd -P)"
    export REPOPROMPT_STATE_DIR="$tmp/worktree-state"
    repo="$tmp/donor"
    git init -q -b main "$repo"
    for name in shared staged dirty; do echo base >"$repo/$name"; done
    git -C "$repo" add .
    git -C "$repo" -c user.name=Smoke -c user.email=test@localhost commit -qm base
    echo modified >"$repo/dirty"
    echo staged >"$repo/staged"
    git -C "$repo" add staged
    echo local >"$repo/untracked"

    check_create() {
        local path="$tmp/$1" branch="sap/$1" payload out head
        payload="$(jq -cn --arg path "$path" --arg branch "$branch" '{op:"create",path:$path,branch:$branch}')"
        out="$("$BIN" --working-dir "$repo" --raw-json -c manage_worktree -j "$payload")"
        head="$(git -C "$repo" rev-parse HEAD)"
        jq -e --arg p "$path" --arg b "$branch" --arg be "$2" --arg h "$head" \
            '.path == $p and .branch == $b and .checkout_backend == $be and
             .worktree.path == $p and .worktree.branch == $b and .worktree.head == $h and
             .worktree.detached == false' <<<"$out" >/dev/null || fail "worktree create: $out"
        [ "$(git -C "$path" rev-parse HEAD)" = "$head" ]
        [ "$(git -C "$path" branch --show-current)" = "$branch" ]
        [ -z "$(git -C "$path" status --porcelain)" ]
        [ "$(cat "$path/dirty" "$path/staged")" = "$(printf 'base\nbase')" ]
        [ ! -e "$path/untracked" ]
    }
    backend=git
    if [ "$(uname -s)" = Darwin ] &&
        diskutil info -plist "$(df -P "$tmp" | awk 'END {print $1}')" | plutil -extract FilesystemType raw - | grep -qx apfs; then
        backend=sap
    fi
    check_create writer "$backend"
    echo independent >"$tmp/writer/shared"
    [ "$(cat "$repo/shared")" = base ] && [ "$(cat "$repo/dirty")" = modified ] || fail "donor changed"

    if [ "$backend" = sap ]; then
        # An explicit Git wrapper must still control Sap's private index.
        mkdir "$tmp/bin"
        export REAL_GIT="$(command -v git)" WRAPPER_LOG="$tmp/wrapper.log"
        cat >"$tmp/bin/git" <<'SH'
#!/bin/sh
if [ -n "$GIT_INDEX_FILE" ]; then echo staged >> "$WRAPPER_LOG"; fi
exec "$REAL_GIT" "$@"
SH
        chmod +x "$tmp/bin/git"
        PATH="$tmp/bin:$PATH" check_create wrapped sap
        [ -s "$WRAPPER_LOG" ] || fail "Sap bypassed Git from PATH"
    fi

    printf '#!/bin/sh\necho hit >> "$HOOK_LOG"\n' >"$repo/.git/hooks/post-checkout"
    chmod +x "$repo/.git/hooks/post-checkout"
    export HOOK_LOG="$tmp/hook.log"
    check_create hooked git
    [ "$(cat "$HOOK_LOG")" = hit ] || fail "post-checkout must run exactly once"
)
pass "Isolated worktree checkout and Git hook fallback"

# A detached worker must use the profile chosen with --state-dir, not the one in the environment.
(
    acp="$TMPSTATE/acp"
    mkdir -p "$acp/env" "$acp/flag" "$acp/repo"
    export ACP_REPLY="$acp/reply" REPOPROMPT_OPENCODE_COMMAND="$acp/agent" REPOPROMPT_STATE_DIR="$acp/env"
    cat >"$acp/agent" <<'SH'
#!/bin/sh
read -r _; echo '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1}}'
read -r _; echo '{"jsonrpc":"2.0","id":2,"result":{"sessionId":"s"}}'
read -r _; echo '{"jsonrpc":"2.0","id":"p","method":"session/request_permission","params":{"toolCall":{"toolCallId":"c"},"options":[{"optionId":"allow_once","kind":"allow_once"},{"optionId":"reject_once","kind":"reject_once"}]}}'
read -r reply; echo "$reply" >"$ACP_REPLY.tmp"; mv "$ACP_REPLY.tmp" "$ACP_REPLY"
echo '{"jsonrpc":"2.0","id":3,"result":{"text":"done"}}'
SH
    chmod +x "$acp/agent"
    check_reply() {
        printf '{"permissions":{"acp":"%s"}}' "$1" >"$acp/env/models.json"
        printf '{"permissions":{"acp":"%s"}}' "$2" >"$acp/flag/models.json"
        rm -f "$ACP_REPLY"
        "$BIN" --state-dir "$acp/flag" --working-dir "$acp/repo" --raw-json -c agent_run \
            -j '{"op":"start","model_id":"openCode:default","message":"x","detach":true,"timeout":20}' >/dev/null
        for _ in $(seq 100); do [ ! -e "$ACP_REPLY" ] || break; sleep 0.1; done
        grep -q "\"optionId\":\"$3\"" "$ACP_REPLY" || fail "detached turn used another profile: expected $3"
    }
    check_reply full-access workspace reject_once
    check_reply workspace full-access allow_once
)
pass "Detached turns use the --state-dir profile's permissions"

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

# A disabled builder must skip discovery, not just discard its results after indexing.
map_repo="$TMPSTATE/map-repo"
mkdir -p "$map_repo"
printf 'struct Consumer { let peer: PeerType }\n' > "$map_repo/Consumer.swift"
printf 'struct PeerType {}\n' > "$map_repo/Peer.swift"
builder=("$BIN" --working-dir "$map_repo" --raw-json)
clarify=(-c context_builder -j '{"instructions":"Inspect Consumer","response_type":"clarify"}')
for state in maps-on maps-off; do
    REPOPROMPT_STATE_DIR="$TMPSTATE/$state" "${builder[@]}" -c app_settings -j '{"op":"set","key":"context_builder.agent","value":"builtin"}' |
        jq -e '.ok' >/dev/null || fail "could not select builtin discovery"
done
REPOPROMPT_STATE_DIR="$TMPSTATE/maps-on" "${builder[@]}" "${clarify[@]}" |
    jq -e '.ok and (.auto_codemap_paths | length == 1) and (.auto_codemap_paths[0] | endswith("/Peer.swift"))' >/dev/null \
    || fail "builder control did not discover Peer.swift"
REPOPROMPT_STATE_DIR="$TMPSTATE/maps-off" "${builder[@]}" -c app_settings -j '{"op":"set","key":"code_maps.globally_disabled","value":true}' |
    jq -e '.ok' >/dev/null || fail "could not disable CodeMaps"
REPOPROMPT_STATE_DIR="$TMPSTATE/maps-off" "${builder[@]}" "${clarify[@]}" |
    jq -e '.ok and .scanned_files == 2 and .auto_codemap_paths == []' >/dev/null || fail "builder ignored disabled CodeMaps"
[ ! -e "$TMPSTATE/maps-off/_codemap_cache" ] || fail "builder indexed files with CodeMaps disabled"
pass "context_builder skips disabled CodeMaps"

# 6. Dual-era MCP stdio conformance
# 6a. Modern 2026-07-28 server/discover + tools/list (32 tools)
mcp_modern_out="$(
    printf '%s\n%s\n' \
        '{"jsonrpc":"2.0","id":1,"method":"server/discover","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}}}' \
        '{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}}}' \
        | "$BIN" --backend headless
)"
line1="$(printf '%s\n' "$mcp_modern_out" | sed -n '1p')"
line2="$(printf '%s\n' "$mcp_modern_out" | sed -n '2p')"

printf '%s' "$line1" | jq -e '
    .id == 1
    and .result.resultType == "complete"
    and .result.ttlMs == 0
    and .result.cacheScope == "private"
    and (.result._meta["io.modelcontextprotocol/serverInfo"].name == "repoprompt-blood")
    and (.result.supportedVersions | index("2026-07-28") != null)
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
        '{"jsonrpc":"2.0","id":3,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"smoke","version":"1.0"}}}' \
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
[ -f "$FAKE_HOME/.agents/skills/rp-deep-swarm/SKILL.md" ] || fail "missing rp-deep-swarm/SKILL.md"
[ -f "$FAKE_HOME/.agents/skills/rp-deep-swarm-cli/SKILL.md" ] || fail "missing rp-deep-swarm-cli/SKILL.md"
grep -q 'name: "rp-deep-swarm-cli"' "$FAKE_HOME/.agents/skills/rp-deep-swarm-cli/SKILL.md" || fail "rp-deep-swarm-cli frontmatter name mismatch"
[ ! -e "$FAKE_HOME/.agents/skills/rp-swarm" ] || fail "legacy rp-swarm should not be installed"
grep -q 'name: "rp-build-cli"' "$FAKE_HOME/.agents/skills/rp-build-cli/SKILL.md" || fail "rp-build-cli frontmatter name mismatch"
grep -q 'allow_implicit_invocation: true' "$FAKE_HOME/.agents/skills/rp-reminder/agents/openai.yaml" || fail "rp-reminder implicit policy mismatch"
grep -q 'allow_implicit_invocation: false' "$FAKE_HOME/.agents/skills/rp-reminder-cli/agents/openai.yaml" || fail "rp-reminder-cli implicit policy mismatch"
"$BIN" --list-tools=groups | grep -q 'explore' || fail "--list-tools=groups missing explore"
"$BIN" -s "$TMPSTATE/snap.json" >/dev/null
jq -e '.tools | length == 32' "$TMPSTATE/snap.json" >/dev/null || fail "-s snapshot tool count != 32"
pass "Managed skills installer (MCP+CLI, 10 skills incl. rp-deep-swarm) & drop-in CLI flags (--list-tools=groups, -s)"

# 8. dogfood-e2e.sh and review.sh, offline with a mock `claude`
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ABS_BIN="$(cd "$(dirname "$BIN")" && pwd)/$(basename "$BIN")"
MOCK="$TMPSTATE/mock"
mkdir -p "$MOCK"
# The model name picks the behaviour: mock-fail exits 1, mock-big answers with over 65536 characters.
cat >"$MOCK/claude" <<'EOF'
#!/usr/bin/env bash
prompt=$(cat)
case " $* " in
    *" --model mock-fail "*) echo "mock failure" >&2; exit 1 ;;
    *" --model mock-big "*) text="$(jq -nr '"```text\n" + ("é finding line\n" * 6000)')" ;;
    *) text="MOCK_REVIEW_OK" ;;
esac
if [[ "$prompt" == *'<candidate_files>'* ]]; then text=$'<selected_files>\na.txt\n</selected_files>'; fi
printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t1","name":"Skill","input":{"skill":"blood"}}]}}'
printf '%s\n' '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":"ok"}]}}'
jq -nc --arg t "$text" '{type:"result", subtype:"success", result:$t, usage:{input_tokens:7, output_tokens:3, cache_read_input_tokens:5}}'
EOF
# Wraps the binary and merges MOCK_PATCH into context_builder's JSON.
cat >"$MOCK/rpce-blood" <<EOF
#!/usr/bin/env bash
if [ "\$2" = context_builder ]; then
    "$ABS_BIN" "\$@" | jq -c ". + \$MOCK_PATCH"
else
    exec "$ABS_BIN" "\$@"
fi
EOF
chmod +x "$MOCK/claude" "$MOCK/rpce-blood"

offline() {
    env -u OPENAI_API_KEY -u ANTHROPIC_API_KEY -u AI_GATEWAY_API_KEY -u VERCEL_OIDC_TOKEN \
        -u RPCE_DOGFOOD_FAST_MODEL -u RPCE_REVIEW_MODEL \
        -u RPCE_REVIEW_ORACLE_MODEL -u RPCE_REVIEW_DISCOVERY_MODEL -u RPCE_REVIEW_SECOND_ORACLE \
        -u RPCE_REVIEW_PR_COMMENT_OUT REPOPROMPT_CLAUDE_COMMAND="$MOCK/claude" "$@"
}

dog_out="$(offline "$ROOT_DIR/tools/ci/dogfood-e2e.sh" "$ABS_BIN" 2>&1)" || fail "dogfood-e2e.sh without keys: $dog_out"
printf '%s' "$dog_out" | grep -q '3 workflows passed' || fail "dogfood-e2e.sh without keys ran the wrong workflows: $dog_out"
dog_out="$(offline RPCE_DOGFOOD_FAST_MODEL=claudeCode:mock "$ROOT_DIR/tools/ci/dogfood-e2e.sh" "$ABS_BIN" 2>&1)" || fail "dogfood-e2e.sh mock model: $dog_out"
printf '%s' "$dog_out" | grep -q '4 workflows passed' || fail "dogfood-e2e.sh mock model skipped a workflow: $dog_out"
pass "dogfood-e2e.sh local and mock-model workflows"

REVIEW_REPO="$TMPSTATE/review-repo"
mkdir -p "$REVIEW_REPO"
(
    cd "$REVIEW_REPO"
    export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
    git init -q .
    git config user.name smoke
    git config user.email smoke@example.invalid
    echo one >a.txt
    git add a.txt
    git commit -qm one
    echo two >a.txt
    git commit -qam two
)

# usage: review [VAR=value ...] -- <review.sh arguments>; output lands in $review_log.
review() {
    local vars=()
    while [ "$1" != -- ]; do vars+=("$1"); shift; done
    shift
    review_log="$(cd "$REVIEW_REPO" && offline ${vars[@]+"${vars[@]}"} "$ROOT_DIR/tools/ci/review.sh" "$@" 2>&1)"
}

review -- "$ABS_BIN" HEAD~1 "$MOCK/out.md" || fail "review.sh 3-arg form: $review_log"
grep -q 'MOCK_REVIEW_OK' "$MOCK/out.md" || fail "review.sh output lacks the review"
grep -q '<sub>`claudeCode:claude-sonnet-5-6:high` · diff from `HEAD~1`' "$MOCK/out.md" \
    || fail "review.sh footer without OPENAI_API_KEY should name one Oracle: $(cat "$MOCK/out.md")"

review RPCE_REVIEW_SECOND_ORACLE=claudeCode:mock-fail -- "$ABS_BIN" HEAD~1 "$MOCK/out.md" "$MOCK/debug.log" \
    || fail "review.sh 4-arg form with a failing second lane: $review_log"
printf '%s' "$review_log" | grep -q '::warning::Oracle lane 1 (claudeCode:mock-fail) failed' \
    || fail "review.sh did not warn about the failed lane: $review_log"
grep -q '### Lane 0 (primary)' "$MOCK/out.md" && grep -q '### Lane 1 (secondary)' "$MOCK/out.md" \
    || fail "review.sh did not render both lanes: $(cat "$MOCK/out.md")"
grep -Eq 'Skill\(blood\) ×[1-9]' "$MOCK/out.md" || fail "review.sh footer lacks Skill(blood) telemetry: $(cat "$MOCK/out.md")"
[ -s "$MOCK/debug.log" ] || fail "review.sh wrote no debug log"
pass "review.sh 3-arg and 4-arg forms, two Oracle lanes"

review RPCE_REVIEW_ORACLE_MODEL=claudeCode:mock-big RPCE_REVIEW_PR_COMMENT_OUT="$MOCK/comment.md" \
    -- "$ABS_BIN" HEAD~1 "$MOCK/out.md" || fail "review.sh long review: $review_log"
jq -Rse 'length > 65536' "$MOCK/out.md" >/dev/null || fail "mock review is not over 65536 characters"
jq -Rse 'length <= 60000 and contains("job summary") and ([split("\n")[] | select(startswith("```"))] | length) == 2' \
    "$MOCK/comment.md" >/dev/null || fail "PR comment copy is too long or leaves a code fence open"
pass "review.sh RPCE_REVIEW_PR_COMMENT_OUT truncates to a closed, short comment"

review MOCK_PATCH='{diff_truncated:true, omitted_diff_count:4}' -- "$MOCK/rpce-blood" HEAD~1 "$MOCK/out.md" \
    || fail "review.sh truncated diff: $review_log"
printf '%s' "$review_log" | grep -q '::warning::Review diff was truncated; 4 files omitted' \
    || fail "review.sh did not warn about omitted_diff_count: $review_log"
if review MOCK_PATCH='{policy_excluded_diff_count:1}' \
    -- "$MOCK/rpce-blood" HEAD~1 "$MOCK/missing.md"; then
    fail "review.sh accepted a PR review with policy-excluded tracked files"
fi
review MOCK_PATCH='{diff_truncated:false, omitted_diff_count:1, omitted_diff_paths:["new_pkg.blood"]}' \
    -- "$MOCK/rpce-blood" HEAD~1 "$MOCK/out-unsel.md" \
    || fail "review.sh rejected unselected untracked warning: $review_log"
printf '%s' "$review_log" | grep -q '::warning::Review diff omitted 1 unselected untracked file(s)' \
    || fail "review.sh did not warn about unselected untracked omission: $review_log"
if review MOCK_PATCH='{included_git_diff:false}' -- "$MOCK/rpce-blood" HEAD~1 "$MOCK/missing.md"; then
    fail "review.sh accepted a review without the git diff"
fi
if review -- "$ABS_BIN" no-such-ref "$MOCK/missing.md"; then
    fail "review.sh accepted an invalid compare ref"
fi
[ ! -e "$MOCK/missing.md" ] || fail "review.sh wrote a review after failing"
echo "KEEP_TARGET" >"$MOCK/symlink-target.txt"
ln -s "$MOCK/symlink-target.txt" "$MOCK/symlink-debug.log"
if review -- "$ABS_BIN" HEAD~1 "$MOCK/missing.md" "$MOCK/symlink-debug.log"; then
    fail "review.sh accepted a symlink debug_log path"
fi
grep -q '^KEEP_TARGET$' "$MOCK/symlink-target.txt" || fail "review.sh truncated symlink target!"

# Inherited GIT_DIR / GIT_WORK_TREE / GIT_INDEX_FILE MUST NOT redirect git diff to an unrelated repo!
DECOY_REPO="$MOCK/decoy-repo"
mkdir -p "$DECOY_REPO"
(
    cd "$DECOY_REPO"
    git init -q -b main
    git config user.email smoke@example.invalid
    git config user.name Smoke
    echo decoy_v1 >decoy.txt
    git add decoy.txt
    git commit -qm init
    echo DECOY_ENV_LEAK >decoy.txt
)
git_env_out="$(
    cd "$REVIEW_REPO" && \
    GIT_DIR="$DECOY_REPO/.git" \
    GIT_WORK_TREE="$DECOY_REPO" \
    GIT_INDEX_FILE="$DECOY_REPO/.git/index" \
    GIT_LITERAL_PATHSPECS=1 \
    GIT_NOGLOB_PATHSPECS=1 \
    GIT_ICASE_PATHSPECS=1 \
    REPOPROMPT_STATE_DIR="$MOCK/git-env-state" \
    "$ABS_BIN" -c git -j '{"op":"diff","compare":"HEAD~1","detail":"patches"}' --raw-json
)"
printf '%s' "$git_env_out" | grep -q '+two' || fail "git diff missed REVIEW_REPO change under inherited GIT_DIR: $git_env_out"
if printf '%s' "$git_env_out" | grep -q 'DECOY_ENV_LEAK'; then
    fail "git diff leaked DECOY_REPO under inherited GIT_DIR: $git_env_out"
fi
pass "review.sh omitted_diff_count warning, missing diff, symlink debug_log, GIT_DIR scrub, and invalid compare ref fail closed"

printf 'smoke: all checks passed!\n'

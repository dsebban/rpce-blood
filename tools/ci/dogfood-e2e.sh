#!/usr/bin/env bash
# Parallel multi-workflow end-to-end test of rpce-blood on a throwaway 3-file Blood repo.
# usage: tools/ci/dogfood-e2e.sh [<rpce-blood-bin>]
#
# Workflows A (overseer + worker) and B (edit + git patch) are local and always run.
# Workflow C (context_builder + oracle_send) calls a model when OPENAI_API_KEY or
# ANTHROPIC_API_KEY is set. RPCE_DOGFOOD_FAST_MODEL overrides that model.
set -euo pipefail

bin="${1:-./rpce-blood-debug}"
[ -x "$bin" ] || { echo "dogfood: binary not found or not executable: $bin" >&2; exit 1; }
bin="$(cd "$(dirname "$bin")" && pwd)/$(basename "$bin")"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
unset REPOPROMPT_MCP_HEADLESS_PROFILE_DIR REPOPROMPT_MCP_WORKING_DIRS REPOPROMPT_SESSION_ID \
    REPOPROMPT_AGENT_CHILD REPOPROMPT_MCP_SERVER
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
    GIT_COMMON_DIR GIT_GRAFT_FILE GIT_SHALLOW_FILE GIT_IMPLICIT_WORK_TREE GIT_PREFIX \
    GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT GIT_NO_REPLACE_OBJECTS GIT_REPLACE_REF_BASE

fail() { printf '  [FAIL] %s\n' "$1" >&2; exit 1; }
redact() { sed -E 's/(sk-|rk-|xai-|AIza)[A-Za-z0-9_*-]+/[REDACTED]/g'; }

# Run one tool into $result.
tool() {
    if ! result="$("$bin" -c "$1" -j "$2" --raw-json)"; then
        printf '%s\n' "$result" | redact >&2
        fail "$1 exited non-zero"
    fi
}

# Assert a jq expression on $result; extra arguments go to jq.
expect() {
    local what="$1" filter="$2"
    shift 2
    if ! printf '%s\n' "$result" | jq -e "$@" "$filter" >/dev/null; then
        printf '%s\n' "$result" | redact >&2
        fail "$what"
    fi
}

field() { printf '%s\n' "$result" | jq -r "$1"; }

# Create an isolated repo (1 commit on main + 1 edit on a branch) and state dir, then bind them.
setup_workspace() {
    local repo="$tmp/$1/repo"
    mkdir -p "$repo/src"
    export REPOPROMPT_STATE_DIR="$tmp/$1/state"
    cd "$repo"
    printf 'namespace demo\n\npub fn add(a: u64, b: u64) -> u64 {\n    a + b\n}\n' >src/math.blood
    printf 'namespace demo\n\npub fn total(a: u64) -> u64 {\n    add(a, 1)\n}\n' >src/caller.blood
    printf '# demo\n\nA tiny Blood package: `total` calls `add`.\n' >README.md
    export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
    git init -q .
    git symbolic-ref HEAD refs/heads/main
    git add -A
    git -c user.name=dogfood -c user.email=dogfood@example.invalid commit -qm init
    git checkout -qb dogfood
    printf 'namespace demo\n\npub fn add(a: u64, b: u64) -> u64 {\n    a.wrapping_add(b)\n}\n' >src/math.blood
    git -c user.name=dogfood -c user.email=dogfood@example.invalid commit -qam 'use wrapping_add'
    tool bind_context "$(jq -nc --arg d "$repo" '{op:"bind", working_dirs:[$d]}')"
    # Roles have no built-in model; `pair` is the default for sessions started below.
    tool app_settings '{"op":"set","key":"models.preferred_compose_model","value":"claudeCode:claude-sonnet-4-6"}'
}

workflow_overseer_mesh() {
    setup_workspace a
    local overseer worker
    tool become_overseer '{}'
    expect "become_overseer" '.ok and .is_overseer'
    overseer="$(field .overseer_session_id)"
    tool agent_manage '{"op":"create_session","session_name":"worker"}'
    expect "agent_manage create_session" '.ok'
    worker="$(field .session_id)"
    tool become_overseer "$(jq -nc --arg c "$overseer" --arg w "$worker" '{caller_session_id:$c, session_id:$w}')"
    expect "become_overseer links the worker" '.linked_session_id == $w' --arg w "$worker"
    tool session_admin '{"op":"inventory"}'
    expect "session_admin inventory lists overseer and worker" \
        '[.sessions[].session_id] | contains([$c, $w])' --arg c "$overseer" --arg w "$worker"
    tool agent_session_link "$(jq -nc --arg c "$overseer" '{op:"list", caller_session_id:$c}')"
    expect "agent_session_link list shows the worker" \
        '.links | any(.session_id == $w and .managed)' --arg w "$worker"
    tool share_thoughts "$(jq -nc --arg c "$overseer" '{caller_session_id:$c, title:"Dogfood", thoughts:"mesh linked"}')"
    expect "share_thoughts" '.ok and .session_id == $c' --arg c "$overseer"
    tool set_status "$(jq -nc --arg c "$overseer" '{caller_session_id:$c, session_name:"dogfood-overseer"}')"
    expect "set_status" '.session_name == "dogfood-overseer"'
    tool self_compact "$(jq -nc --arg c "$overseer" '{caller_session_id:$c, op:"compact", note:"mesh verified", idempotency_key:"dogfood-1"}')"
    expect "self_compact" '.ok and .scheduled'
    echo "  [PASS] A: overseer + worker mesh"
}

workflow_edit_patch() {
    setup_workspace b
    tool manage_selection '{"op":"set","paths":["src/math.blood","src/caller.blood"]}'
    tool workspace_context '{"include":["files","tokens"]}'
    expect "workspace_context counts the selection" '.selected_count == 2 and .tokens.file_contents > 0'
    tool apply_edits '{"path":"src/caller.blood","search":"add(a, 1)","replace":"add(a, 2)"}'
    expect "apply_edits" '.ok and .applied_edits == 1'
    tool git '{"op":"diff","compare":"uncommitted","artifacts":true}'
    expect "git diff sees the applied edit" '.files_changed == 1'
    grep -q '^+    add(a, 2)' "$(field .artifacts.dir)/diff.patch" || fail "diff.patch artifact lacks the edit"
    echo "  [PASS] B: selection + apply_edits + git patch artifact"
}

workflow_plan_export_and_worktree() {
    setup_workspace d
    tool app_settings '{"op":"set","key":"context_builder.agent","value":"builtin"}'
    local wt_dir="$tmp/d/wt_isolated"
    local pack
    tool context_builder '{"instructions":"<task>Investigate total and add overflow behavior</task><constraints>Preserve u64 signature</constraints>","response_type":"clarify"}'
    expect "clarify preserves constraints and builds pack" \
        '(.prompt | contains("Preserve u64 signature")) and (.context_pack_ref | startswith("oracle-pack:sha256:")) and (.total_tokens <= .budget_tokens)'
    pack="$(field .context_pack_ref)"
    tool workspace_context '{"op":"export","copy_preset":"plan","output_path":"prompt-exports/plan-pack.xml"}'
    expect "plan copy_preset export includes [Architect] meta prompt" \
        '(.preset_id == "plan") and (.content | contains("You are producing an implementation-ready technical plan."))'
    # Subsequent context_builder discovery must exclude prompt-exports/ artifacts
    tool context_builder '{"instructions":"total add overflow","response_type":"clarify"}'
    expect "prompt-exports excluded from discovery" \
        '[.selected_paths[]] | all(contains("prompt-exports") | not)'
    # Worktree creation via agent_run + worktree-bound file isolation
    tool agent_run "$(jq -nc --arg wp "$wt_dir" '{op:"start", message:"Build isolated feature", detach:true, worktree_create:true, worktree_branch:"feat/dogfood-wt", worktree_path:$wp}')"
    expect "agent_run worktree_create" '.ok and (.session.worktree_path | length > 0)'
    printf 'namespace demo\n\npub fn add(a: u64, b: u64) -> u64 {\n    a.saturating_add(b)\n}\n' >"$wt_dir/src/math.blood"
    tool manage_worktree '{"op":"select","worktree":"feat/dogfood-wt"}'
    tool read_file '{"path":"src/math.blood"}'
    expect "read_file reads selected worktree copy" '([.lines[]] | join("\n")) | contains("saturating_add")'
    grep -q 'wrapping_add' "$tmp/d/repo/src/math.blood" || fail "main checkout should remain wrapping_add"
    echo "  [PASS] D: plan preset export + prompt-exports exclusion + worktree isolation"
}

workflow_context_pack() {
    setup_workspace c
    tool app_settings '{"op":"set","key":"context_builder.agent","value":"builtin"}'
    local pack chat_id
    local task="<task>Plan overflow handling for total and add. Answer in under 60 words.</task>"
    tool context_builder "$(jq -nc --arg i "$task" '{instructions:$i, response_type:"clarify"}')"
    expect "clarify returns selection, codemaps and pack ref" \
        '(.selected_paths | length > 0) and (.auto_codemap_paths | type == "array") and (.context_pack_ref | startswith("oracle-pack:sha256:"))'
    pack="$(field .context_pack_ref)"
    # Omit `instructions` when reusing `context_pack_ref` so provenance-bound instruction recovery is exercised!
    tool context_builder "$(jq -nc --arg p "$pack" --arg m "$fast_model" \
        '{response_type:"plan", context_pack_ref:$p, model:$m, export_response:true, chat_name:"Dogfood Plan", timeout_sec:60}')"
    expect "plan from the frozen pack" \
        '.ok == true and .discovery_mode == "frozen_pack" and (.chat_id // "" | length > 0) and (.response // "" | length > 0) and (.oracle_export_path // "" | length > 0)'
    chat_id="$(field .chat_id)"
    tool oracle_send "$(jq -nc --arg c "$chat_id" '{chat_id:$c, message:"Reply with the single token DOGFOOD_CONT_OK.", timeout_sec:60}')"
    expect "oracle_send continues the chat" '.continued == true'
    tool oracle_chat_log "$(jq -nc --arg c "$chat_id" '{op:"collect", chat_id:$c}')"
    expect "4 messages persisted" '.message_count == 4'
    echo "  [PASS] C: clarify -> frozen context_pack_ref -> plan -> oracle_send ($fast_model)"
}

fast_model="${RPCE_DOGFOOD_FAST_MODEL:-}"
if [ -z "$fast_model" ]; then
    if [ -n "${ANTHROPIC_API_KEY:-}" ]; then
        if [ -n "${REPOPROMPT_CLAUDE_COMMAND:-}" ]; then
            fast_model="claudeCode:claude-haiku-4-5"
        else
            fast_model="anthropic/claude-haiku-4-5"
        fi
    elif [ -n "${OPENAI_API_KEY:-}" ]; then
        fast_model="openai/gpt-5.4-mini"
    fi
fi

workflows=(workflow_overseer_mesh workflow_edit_patch workflow_plan_export_and_worktree)
if [ -n "$fast_model" ]; then
    workflows+=(workflow_context_pack)
else
    echo "dogfood: OPENAI_API_KEY and ANTHROPIC_API_KEY are unset; skipping the live model workflow"
fi

pids=()
for workflow in "${workflows[@]}"; do
    # Not `if`/`||` here: that would disable `set -e` inside the workflow.
    (set -e; "$workflow") >"$tmp/$workflow.log" 2>&1 &
    pids+=("$!")
done

status=0
for i in "${!workflows[@]}"; do
    wait "${pids[$i]}" || status=1
    cat "$tmp/${workflows[$i]}.log"
done
[ "$status" -eq 0 ] || fail "dogfood workflow failed"
printf 'dogfood: %s workflows passed in %ss\n' "${#workflows[@]}" "$SECONDS"

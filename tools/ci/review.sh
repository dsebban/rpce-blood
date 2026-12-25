#!/usr/bin/env bash
# Dual-Oracle review of the diff from <compare-ref> with rpce-blood's context_builder, as Markdown.
# usage: tools/ci/review.sh <rpce-blood-bin> <compare-ref> <out.md> [<debug.log>]
#
#   RPCE_REVIEW_DISCOVERY_MODEL  context_builder.model (CLI discovery agent with heuristic fallback)
#   RPCE_REVIEW_ORACLE_MODEL     primary Oracle (fallback: RPCE_REVIEW_MODEL)
#   RPCE_REVIEW_SECOND_ORACLE    second Oracle; empty disables it; skipped without its provider key
#   RPCE_REVIEW_PR_COMMENT_OUT   also write a copy of at most 60000 characters for a PR comment
set -euo pipefail

if [ "$#" -lt 3 ] || [ "$#" -gt 4 ]; then
    echo "usage: $0 <rpce-blood-bin> <compare-ref> <out.md> [<debug.log>]" >&2
    exit 2
fi
bin="$1"
compare="$2"
out="$3"
debug_log="${4:-/dev/null}"

discovery_model="${RPCE_REVIEW_DISCOVERY_MODEL:-claudeCode:claude-sonnet-5-6:low}"
oracle_model="${RPCE_REVIEW_ORACLE_MODEL:-${RPCE_REVIEW_MODEL:-claudeCode:claude-sonnet-5-6:high}}"
second_oracle="${RPCE_REVIEW_SECOND_ORACLE-openai/gpt-6.3-astra:medium}"

# Drop an HTTP second Oracle whose provider has no key in the environment.
if [[ "$second_oracle" == */* ]]; then
    case "${second_oracle%%/*}" in
        openai|openai-responses|openai_responses) second_key="${OPENAI_API_KEY:-}" ;;
        anthropic) second_key="${ANTHROPIC_API_KEY:-}" ;;
        gemini|google|google-gemini) second_key="${GEMINI_API_KEY:-${GOOGLE_API_KEY:-}}" ;;
        openrouter) second_key="${OPENROUTER_API_KEY:-}" ;;
        deepseek) second_key="${DEEPSEEK_API_KEY:-}" ;;
        grok|xai|x.ai) second_key="${GROK_API_KEY:-${XAI_API_KEY:-}}" ;;
        groq) second_key="${GROQ_API_KEY:-}" ;;
        fireworks) second_key="${FIREWORKS_API_KEY:-}" ;;
        zai|z.ai|z-ai|glm) second_key="${ZAI_API_KEY:-}" ;;
        kimi|moonshot|kimicode) second_key="${KIMI_API_KEY:-}" ;;
        azure|azure-openai|azure_openai) second_key="${AZURE_OPENAI_API_KEY:-}" ;;
        ollama) second_key="${OLLAMA_HOST:-${OLLAMA_API_KEY:-}}" ;;
        custom) second_key="${REPOPROMPT_CUSTOM_API_KEY:-${REPOPROMPT_CUSTOM_BASE_URL:-}}" ;;
        *) second_key="unknown-provider" ;;
    esac
    if [ -z "$second_key" ]; then
        echo "review: no provider key for ${second_oracle}; running the primary Oracle only" >&2
        second_oracle=""
    fi
fi

state_dir="$(mktemp -d)"
trap 'rm -rf "$state_dir"' EXIT
export REPOPROMPT_STATE_DIR="$state_dir"
unset REPOPROMPT_MCP_HEADLESS_PROFILE_DIR REPOPROMPT_MCP_WORKING_DIRS REPOPROMPT_SESSION_ID REPOPROMPT_DEBUG_LOG
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
    GIT_COMMON_DIR GIT_GRAFT_FILE GIT_SHALLOW_FILE GIT_IMPLICIT_WORK_TREE GIT_PREFIX \
    GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT GIT_NO_REPLACE_OBJECTS GIT_REPLACE_REF_BASE

if [ "$debug_log" != /dev/null ]; then
    [[ "$debug_log" == /* ]] || debug_log="$PWD/$debug_log"
    if [ -L "$debug_log" ]; then
        echo "::error::refusing symlink debug_log path: $debug_log" >&2
        exit 2
    fi
    if [ -e "$debug_log" ] && [ ! -f "$debug_log" ]; then
        echo "::error::debug_log path is not a regular file: $debug_log" >&2
        exit 2
    fi
    debug_dir="$(dirname "$debug_log")"
    mkdir -p "$debug_dir"
    tmp_debug="$(mktemp "$debug_dir/.rpce-debug.XXXXXX")"
    chmod 0600 "$tmp_debug"
    mv -f "$tmp_debug" "$debug_log"
    export REPOPROMPT_DEBUG_LOG="$debug_log"
fi

# Run one tool; on failure show its output, which the binary has already redacted.
run_tool() {
    local result
    if ! result="$("$bin" -c "$1" -j "$2" --raw-json)"; then
        printf '%s\n' "$result" >&2
        echo "::error::rpce-blood $1 failed" >&2
        return 1
    fi
    printf '%s\n' "$result"
}

set_setting() {
    run_tool app_settings "$(jq -nc --arg k "$1" --argjson v "$2" '{op:"set", key:$k, value:$v}')" >/dev/null
}

run_tool bind_context "$(jq -nc --arg d "$PWD" '{op:"bind", working_dirs:[$d]}')" >/dev/null
set_setting models.planning_model "$(jq -nc --arg m "$oracle_model" '$m')"
set_setting models.additional_oracle_models "$(jq -nc --arg m "$second_oracle" 'if $m == "" then [] else [$m] end')"
set_setting context_builder.model "$(jq -nc --arg m "$discovery_model" '$m')"
# In CI PR review, evaluate EVERY tracked change against the base ref so a PR can never
# self-exempt its own modified tracked files via `.repoignore`, `.cursorignore`, `.gitignore`, or built-in globs.
set_setting file_system.respect_gitignore false
set_setting file_system.respect_repo_ignore false
set_setting file_system.respect_cursorignore false
set_setting file_system.global_ignore_defaults false

# Fail closed on a bad compare ref before any model is called.
summary="$(run_tool git "$(jq -nc --arg c "$compare" '{op:"diff", compare:$c, detail:"summary"}')")"
if ! changed="$(printf '%s\n' "$summary" | jq -e '.files_changed + .untracked_count')"; then
    printf '%s\n' "$summary" >&2
    echo "::error::git diff --compare ${compare} returned no file counts" >&2
    exit 1
fi

args="$(jq -nc --arg c "$compare" '{
  instructions: "<task>Review the changes from \($c) to HEAD. Report ONLY concrete P0/P1 defects (crashes, data loss, security/confinement bypasses, deadlocks, or broken contracts) with exact file:line evidence. Do not invent theoretical edge cases or style nitpicks; if no P0/P1 defects exist, approve concisely.</task>",
  response_type: "review",
  compare: $c
}')"
json="$(run_tool context_builder "$args")"
if ! printf '%s\n' "$json" | jq -e '.ok and (.response // "" | length > 0)' >/dev/null; then
    printf '%s\n' "$json" >&2
    echo "::error::context_builder returned no review" >&2
    exit 1
fi
if [ "$changed" -ne 0 ] && ! printf '%s\n' "$json" | jq -e '.included_git_diff == true' >/dev/null; then
    echo "::error::the review did not include the git diff although ${changed} files changed" >&2
    exit 1
fi
if ! printf '%s\n' "$json" | jq -e '(.diff_truncated == true) or ((.omitted_diff_count // 0) == 0)' >/dev/null; then
    omitted_list="$(printf '%s\n' "$json" | jq -r '(.omitted_diff_paths // []) | join(", ")')"
    echo "::error::PR review diff excluded changed file(s) via ignore rules: ${omitted_list}" >&2
    exit 1
fi

printf '%s\n' "$json" | jq -r '
  def one_line: gsub("[\r\n]+"; " ");
  ((.lane_results // [])[] | select(.status != "completed")
    | "::warning::Oracle lane \(.lane_index) (\(.model_id)) failed: \(.error | one_line)"),
  (select(.diff_truncated == true)
    | "::warning::Review diff was truncated; \(.omitted_diff_count // (.omitted_diff_paths // [] | length)) files omitted")'

skill_count=0
blood_doc_count=0
if [ "$debug_log" != /dev/null ]; then
    skill_count="$(grep -c 'claude\.tool name=Skill .*skill=blood$' "$debug_log" || true)"
    blood_doc_count="$(grep -c 'claude\.tool name=Bash .*blood_doc=true' "$debug_log" || true)"
fi

{
    echo "## rpce-blood review"
    echo
    printf '%s\n' "$json" | jq -r '
      if (.lane_results // []) | length > 0 then
        .lane_results[]
        | "### Lane \(.lane_index) (\(.role)): `\(.model_id)` — \(.status)\n\n\(if .status == "completed" then .response else "> Error: \(.error)" end)\n"
      else .response end'
    printf '%s\n' "$json" | jq -r 'select((.diff_truncated == true) or ((.omitted_diff_count // 0) > 0))
      | if .diff_truncated == true then
          "\n> **Diff truncated:** \(.omitted_diff_count // (.omitted_diff_paths // [] | length)) files were not reviewed."
        else
          "\n> **Diff paths omitted by ignore rules:** \(.omitted_diff_count // (.omitted_diff_paths // [] | length)) file(s) (\((.omitted_diff_paths // []) | join(", ")))."
        end'
    echo
    printf '%s\n' "$json" | jq -r \
        --arg c "$compare" --arg m "$oracle_model" --arg s "$second_oracle" \
        --arg skill "$skill_count" --arg doc "$blood_doc_count" '
      def total(f): if (.lane_results // []) | length > 0 then [.lane_results[] | f // 0] | add else f // 0 end;
      "<sub>`\($m)`\(if $s == "" then "" else " + `\($s)`" end) · diff from `\($c)` · \(.selected_paths // [] | length) files in context · \(total(.input_tokens)) in / \(total(.output_tokens)) out / \(total(.cache_read_tokens)) cached tokens · Skill(blood) ×\($skill) · blood_doc=true ×\($doc)</sub>"'
} >"$out"

# GitHub rejects comments over 65536 characters. jq slices by code point, so UTF-8 stays valid.
if [ -n "${RPCE_REVIEW_PR_COMMENT_OUT:-}" ]; then
    jq -Rsj '
      def open_fence:
        reduce split("\n")[] as $line (null;
          (first($line | capture("^ {0,3}(?<mark>`{3,}|~{3,})(?<rest>.*)$")) // null) as $f
          | if $f == null then .
            elif . == null then $f.mark
            elif $f.mark[0:1] == .[0:1] and ($f.mark | length) >= length and ($f.rest | test("^\\s*$")) then null
            else . end);
      if length <= 60000 then .
      else
        (.[0:59000] | sub("\n[^\n]*$"; "")) as $head
        | ($head | open_fence) as $fence
        | $head
          + (if $fence == null then "" else "\n" + $fence end)
          + "\n\n_Review truncated for this comment. The full text is in the workflow job summary._\n"
      end' "$out" >"$RPCE_REVIEW_PR_COMMENT_OUT"
fi

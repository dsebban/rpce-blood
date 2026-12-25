#!/usr/bin/env bash
# Review the diff from <compare> to HEAD with rpce-blood's context_builder and write Markdown.
# usage: tools/ci/review.sh <rpce-blood binary> <compare ref> <output.md> [<debug.log>]
#
# Run it as `rpce-blood-debug` to get `[rpce-debug ...]` timing lines on stderr (also saved to <debug.log>).
# Needs ANTHROPIC_API_KEY and the `claude` CLI. When a second oracle's provider key is set, it runs in parallel.
# Override models with RPCE_REVIEW_DISCOVERY_MODEL, RPCE_REVIEW_ORACLE_MODEL (or legacy RPCE_REVIEW_MODEL fallback), and RPCE_REVIEW_SECOND_ORACLE.
set -euo pipefail

bin="$1"
compare="$2"
out="$3"
debug_log="${4:-/dev/null}"
discovery_model="${RPCE_REVIEW_DISCOVERY_MODEL:-claudeCode:claude-sonnet-5-6:low}"
oracle_model="${RPCE_REVIEW_ORACLE_MODEL:-${RPCE_REVIEW_MODEL:-claudeCode:claude-sonnet-5-6:high}}"
second_oracle="${RPCE_REVIEW_SECOND_ORACLE:-openai/gpt-6.3-astra:medium}"

# Clear `second_oracle` only when its specific required provider API key is missing.
case "$second_oracle" in
  openai/*|openai-responses/*|openai_responses/*|codexExec:*)
    [ -n "${OPENAI_API_KEY:-}" ] || second_oracle=""
    ;;
  anthropic/*|claudeCode:*)
    [ -n "${ANTHROPIC_API_KEY:-}" ] || second_oracle=""
    ;;
  gemini/*|google/*|google-gemini/*)
    [ -n "${GEMINI_API_KEY:-}${GOOGLE_API_KEY:-}" ] || second_oracle=""
    ;;
  openrouter/*)
    [ -n "${OPENROUTER_API_KEY:-}" ] || second_oracle=""
    ;;
  deepseek/*)
    [ -n "${DEEPSEEK_API_KEY:-}" ] || second_oracle=""
    ;;
  grok/*|xai/*|x.ai/*)
    [ -n "${GROK_API_KEY:-}${XAI_API_KEY:-}" ] || second_oracle=""
    ;;
  groq/*)
    [ -n "${GROQ_API_KEY:-}" ] || second_oracle=""
    ;;
  fireworks/*)
    [ -n "${FIREWORKS_API_KEY:-}" ] || second_oracle=""
    ;;
  zai/*|z.ai/*|z-ai/*|glm/*|claudeCodeGLM:*)
    [ -n "${ZAI_API_KEY:-}" ] || second_oracle=""
    ;;
  kimi/*|moonshot/*|kimicode/*|kimiCode:*)
    [ -n "${KIMI_API_KEY:-}" ] || second_oracle=""
    ;;
  azure/*|azure-openai/*|azure_openai/*)
    [ -n "${AZURE_OPENAI_API_KEY:-}" ] || second_oracle=""
    ;;
  none|off|false)
    second_oracle=""
    ;;
esac

REPOPROMPT_STATE_DIR="$(mktemp -d)"
trap 'rm -rf "$REPOPROMPT_STATE_DIR"' EXIT
REPOPROMPT_MCP_HEADLESS_PROFILE_DIR="$REPOPROMPT_STATE_DIR"
export REPOPROMPT_STATE_DIR REPOPROMPT_MCP_HEADLESS_PROFILE_DIR
unset REPOPROMPT_MCP_HEADLESS_PROFILE

set_setting() {
  "$bin" --state-dir "$REPOPROMPT_STATE_DIR" -c app_settings -j "$(jq -nc --arg k "$1" --argjson v "$2" '{op:"set", key:$k, value:$v}')" --raw-json >/dev/null
}
"$bin" --state-dir "$REPOPROMPT_STATE_DIR" -c bind_context -j "$(jq -nc --arg d "$PWD" '{op:"bind", working_dirs:[$d]}')" --raw-json >/dev/null
set_setting context_builder.model "$(jq -n --arg m "$discovery_model" 'if ($m == "" or $m == "none" or $m == "builtin") then null else $m end')"
set_setting models.planning_model "$(jq -n --arg m "$oracle_model" '$m')"
set_setting models.additional_oracle_models "$(jq -n --arg m "$second_oracle" 'if $m == "" then [] else [$m] end')"

# No `model` argument: an explicit model would turn off the additional oracle.
args="$(jq -nc --arg c "$compare" '{
  instructions: "<task>Review the changes on this branch, from \($c) to HEAD.</task>",
  response_type: "review",
  compare: $c
}')"

debug_sink_env=()
if [ "$debug_log" != "/dev/null" ] && [ -n "$debug_log" ]; then
  rm -f "$debug_log"
  debug_sink_env=(REPOPROMPT_DEBUG_LOG="$debug_log")
fi

if ! json="$(env ${debug_sink_env[@]+"${debug_sink_env[@]}"} "$bin" --state-dir "$REPOPROMPT_STATE_DIR" -c context_builder -j "$args" --raw-json)"; then
  printf '%s\n' "$json" >&2
  exit 1
fi
if ! printf '%s\n' "$json" | jq -e '.ok and (.response // "" | length > 0)' >/dev/null; then
  printf '%s\n' "$json" >&2
  echo "::error::context_builder returned no review" >&2
  exit 1
fi
printf '%s\n' "$json" | jq -r '
  (.lane_results // [])[]
  | select(.status != "completed")
  | "::warning::review lane \(.model_id) failed (\(.status)): \((.error // "unknown error") | gsub("[\\r\\n]+"; " "))"
' >&2
if [ "$(printf '%s\n' "$json" | jq -r '.diff_truncated // false')" = "true" ]; then
  printf '%s\n' "$json" | jq -r '
    (.omitted_diff_paths // []) as $om |
    "::warning::review git diff was truncated at 512 KiB; omitted \($om | length) file(s)" + (if ($om | length) > 0 then ": " + (($om | map(gsub("[\\r\\n]+"; " ")) | .[0:10] | join(", ")) + (if ($om | length) > 10 then ", ..." else "" end)) else "" end)
  ' >&2
fi
if [ "$(printf '%s\n' "$json" | jq -r '.included_git_diff // false')" != "true" ]; then
  if ! diff_summary="$("$bin" --state-dir "$REPOPROMPT_STATE_DIR" -c git -j "$(jq -nc --arg c "$compare" '{op:"diff", compare:$c, detail:"summary"}')" --raw-json)"; then
    printf '%s\n' "$diff_summary" >&2
    echo "::error::failed to verify git diff summary for compare '$compare'" >&2
    exit 1
  fi
  if ! printf '%s\n' "$diff_summary" | jq -e '(.files_changed | type == "number") and (.untracked_count | type == "number") and ((.files_changed + .untracked_count) == 0)' >/dev/null; then
    printf '%s\n' "$json" >&2
    echo "::error::context_builder review omitted non-empty git diff for compare '$compare'" >&2
    exit 1
  fi
fi

# Claude Code's allowlisted tool telemetry comes from this run's structured `[rpce-debug ...]` file sink.
if [ -f "$debug_log" ]; then
  skill_uses="$(grep -c '^\[rpce-debug .*claude\.tool name=Skill .*ok=true .*skill=blood' "$debug_log" || true)"
  blood_cmds="$(grep -c '^\[rpce-debug .*claude\.tool name=Bash .*ok=true .*blood_doc=true' "$debug_log" || true)"
else
  skill_uses=0
  blood_cmds=0
fi

{
  echo "## rpce-blood review"
  echo
  if [ "$(printf '%s\n' "$json" | jq -r '.diff_truncated // false')" = "true" ]; then
    printf '%s\n' "$json" | jq -r '
      (.omitted_diff_paths // []) as $om |
      "> **Note:** Git diff exceeded 512 KiB and was truncated (production files prioritized; omitted \($om | length) file(s)" + (if ($om | length) > 0 then ": " + (($om | .[0:10] | map("`" + gsub("[\\r\\n`]+"; " ") + "`") | join(", ")) + (if ($om | length) > 10 then ", ..." else "" end)) else "" end) + ")."
    '
    echo
  fi
  printf '%s\n' "$json" | jq -r '
    if (.lane_results // [] | length) > 1 then
      .lane_results[] | "### `\(.model_id)`\n\n" + (if .status == "completed" then .response else "> Lane failed (\(.status)) — see CI logs for details" end) + "\n"
    else .response end'
  echo
  printf '%s\n' "$json" | jq -r --arg c "$compare" --arg d "$discovery_model" --arg s "$skill_uses" --arg b "$blood_cmds" '
    def obj_total_in($p):
      if ($p == "anthropic" or $p == "claudeCode" or $p == "claudeCodeGLM" or $p == "kimiCode" or $p == "customClaudeCompatible" or ((.cache_read_tokens // 0) > (.input_tokens // 0))) then
        ((.input_tokens // 0) + (.cache_read_tokens // 0) + (.cache_creation_tokens // 0))
      else
        (.input_tokens // 0)
      end;
    (if ((.lane_results // []) | length) > 0 then ([.lane_results[] | obj_total_in(.provider_id // "")] | add) else obj_total_in(.provider // "") end) as $tot_in |
    (if ((.lane_results // []) | length) > 0 then ([.lane_results[] | (.output_tokens // 0)] | add) else (.output_tokens // 0) end) as $tot_out |
    (if ((.lane_results // []) | length) > 0 then ([.lane_results[] | (.cache_read_tokens // 0)] | add) else (.cache_read_tokens // 0) end) as $tot_cached |
    (if $tot_cached > 0 then " (\($tot_cached) cached)" else "" end) as $cache_note |
    "<sub>files picked by `\($d)` (\(.discovery_mode)) · diff from `\($c)` · \((.selected_paths // []) | length) files in context · \($tot_in) in\($cache_note) / \($tot_out) out tokens · blood skill loaded \($s)×, blood guide/show/map run \($b)×</sub>"'
} >"$out"

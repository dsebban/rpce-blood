#!/usr/bin/env bash
# Review the diff from <compare> to HEAD with rpce-blood's context_builder and write Markdown.
# usage: tools/ci/review.sh <rpce-blood binary> <compare ref> <output.md> [<debug.log>]
#
# Run it as `rpce-blood-debug` to get `[rpce-debug ...]` timing lines on stderr (also saved to <debug.log>).
# Needs ANTHROPIC_API_KEY and the `claude` CLI. With OPENAI_API_KEY set, a second oracle runs in parallel.
# Override models with RPCE_REVIEW_DISCOVERY_MODEL, RPCE_REVIEW_ORACLE_MODEL and RPCE_REVIEW_SECOND_ORACLE.
set -euo pipefail

bin="$1"
compare="$2"
out="$3"
debug_log="${4:-/dev/null}"
discovery_model="${RPCE_REVIEW_DISCOVERY_MODEL:-claudeCode:claude-sonnet-5-6:low}"
oracle_model="${RPCE_REVIEW_ORACLE_MODEL:-claudeCode:claude-sonnet-5-6:high}"
second_oracle="${RPCE_REVIEW_SECOND_ORACLE:-openai/gpt-6.3-astra:medium}"
if [ -z "${OPENAI_API_KEY:-}" ]; then
  second_oracle=""
fi

REPOPROMPT_STATE_DIR="$(mktemp -d)"
export REPOPROMPT_STATE_DIR

set_setting() {
  "$bin" -c app_settings -j "$(jq -nc --arg k "$1" --argjson v "$2" '{op:"set", key:$k, value:$v}')" --raw-json >/dev/null
}
"$bin" -c bind_context -j "$(jq -nc --arg d "$PWD" '{op:"bind", working_dirs:[$d]}')" --raw-json >/dev/null
set_setting context_builder.model "$(jq -n --arg m "$discovery_model" '$m')"
set_setting models.planning_model "$(jq -n --arg m "$oracle_model" '$m')"
set_setting models.additional_oracle_models "$(jq -n --arg m "$second_oracle" 'if $m == "" then [] else [$m] end')"

# No `model` argument: an explicit model would turn off the additional oracle.
args="$(jq -nc --arg c "$compare" '{
  instructions: "<task>Review the changes on this branch, from \($c) to HEAD.</task>",
  response_type: "review",
  compare: $c
}')"

if ! json="$("$bin" -c context_builder -j "$args" --raw-json 2> >(tee "$debug_log" >&2))"; then
  printf '%s\n' "$json" >&2
  exit 1
fi
if ! printf '%s\n' "$json" | jq -e '.ok and (.response // "" | length > 0)' >/dev/null; then
  printf '%s\n' "$json" >&2
  echo "::error::context_builder returned no review" >&2
  exit 1
fi

# Claude Code's tool calls come from this run's debug log.
skill_uses="$(grep -c 'claude.tool name=Skill .*blood' "$debug_log" || true)"
blood_cmds="$(grep -cE 'claude.tool name=Bash .*"command":"blood (guide|show|map)' "$debug_log" || true)"

{
  echo "## rpce-blood review"
  echo
  printf '%s\n' "$json" | jq -r '
    if (.lane_results // [] | length) > 1 then
      .lane_results[] | "### `\(.model_id)`\n\n" + (if .status == "completed" then .response else "> \(.status): \(.error)" end) + "\n"
    else .response end'
  echo
  printf '%s\n' "$json" | jq -r --arg c "$compare" --arg d "$discovery_model" --arg s "$skill_uses" --arg b "$blood_cmds" \
    '"<sub>files picked by `\($d)` (\(.discovery_mode)) · diff from `\($c)` · \(.selected_paths | length) files in context · \(.input_tokens // 0) in / \(.output_tokens // 0) out tokens · blood skill loaded \($s)×, blood guide/show/map run \($b)×</sub>"'
} >"$out"

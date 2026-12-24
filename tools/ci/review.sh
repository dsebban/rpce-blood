#!/usr/bin/env bash
# Review the diff from <compare> to HEAD with rpce-blood's context_builder and write Markdown.
# usage: tools/ci/review.sh <rpce-blood binary> <compare ref> <output.md>
# Needs ANTHROPIC_API_KEY and the `claude` CLI. RPCE_REVIEW_MODEL overrides the model.
set -euo pipefail

bin="$1"
compare="$2"
out="$3"
model="${RPCE_REVIEW_MODEL:-claudeCode:claude-opus-5-5}"

REPOPROMPT_STATE_DIR="$(mktemp -d)"
export REPOPROMPT_STATE_DIR

"$bin" -c bind_context -j "$(jq -nc --arg d "$PWD" '{op:"bind", working_dirs:[$d]}')" --raw-json >/dev/null

args="$(jq -nc --arg c "$compare" --arg m "$model" '{
  instructions: "<task>Review the changes from \($c) to HEAD.</task>",
  response_type: "review",
  compare: $c,
  model: $m
}')"

if ! json="$("$bin" -c context_builder -j "$args" --raw-json)"; then
  printf '%s\n' "$json" >&2
  exit 1
fi
if ! printf '%s\n' "$json" | jq -e '.ok and (.response // "" | length > 0)' >/dev/null; then
  printf '%s\n' "$json" >&2
  echo "::error::context_builder returned no review" >&2
  exit 1
fi

{
  echo "## rpce-blood review"
  echo
  printf '%s\n' "$json" | jq -r '.response'
  echo
  printf '%s\n' "$json" | jq -r --arg c "$compare" --arg m "$model" \
    '"<sub>`\($m)` · diff from `\($c)` · \(.selected_paths | length) files in context · \(.input_tokens // 0) in / \(.output_tokens // 0) out tokens</sub>"'
} >"$out"

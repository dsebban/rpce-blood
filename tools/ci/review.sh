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
  instructions: "<task>Review the changes on this branch, from \($c) to HEAD.</task>\n<context>The code is Blood 0.0.22. Before you flag a Blood syntax, ownership, effect or std issue, load the `blood` skill and check it with `blood guide <topic>` or `blood show --docs <symbol>`.</context>",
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

# Claude Code keeps its session logs; count the Blood doc lookups it made.
logs="$(find "$HOME/.claude/projects" -name '*.jsonl' 2>/dev/null || true)"
skill_uses=0
blood_cmds=0
if [ -n "$logs" ]; then
  # shellcheck disable=SC2086
  skill_uses="$(jq -r 'select(.type == "assistant") | .message.content[]? | select(.type == "tool_use" and .name == "Skill") | .input.skill // .input.command // ""' $logs | grep -c 'blood' || true)"
  # shellcheck disable=SC2086
  blood_cmds="$(jq -r 'select(.type == "assistant") | .message.content[]? | select(.type == "tool_use" and .name == "Bash") | .input.command // ""' $logs | grep -cE '^blood (guide|show|map)' || true)"
fi

{
  echo "## rpce-blood review"
  echo
  printf '%s\n' "$json" | jq -r '.response'
  echo
  printf '%s\n' "$json" | jq -r --arg c "$compare" --arg m "$model" --arg s "$skill_uses" --arg b "$blood_cmds" \
    '"<sub>`\($m)` · diff from `\($c)` · \(.selected_paths | length) files in context · \(.input_tokens // 0) in / \(.output_tokens // 0) out tokens · blood skill loaded \($s)×, blood guide/show/map run \($b)×</sub>"'
} >"$out"

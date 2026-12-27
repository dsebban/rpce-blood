#!/usr/bin/env bash
set -euo pipefail

# Head-to-head benchmark harness:
#   Arm A (Baseline): Single-agent `devin --model gemini-4-neon-high`
#   Arm B (Swarm):    Brain `devin --model gemini-4-neon-high` orchestrating detached
#                     `devin:claude-sonnet-5-6-medium` workers via `rpce-blood` + `git sap`
#
# Both arms start from identical clean Git snapshots of `repoprompt-blood @ ef5f082`
# (Blood 0.0.24) and are scored against the exact same held-out test suite from `00e4f04`
# (`cli/parser_tests.blood`, `pkg/workflows/workflows_tests.blood`,
#  `pkg/context/context_tests.blood`, `pkg/context/mipmux_packet_tests.blood`,
#  `pkg/oracle/verify_oracle_tests.blood`, `pkg/oracle/oracle_tests.blood`).

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
EVAL_ROOT="${SWARM_EVAL_ROOT:-/tmp/rpce-swarm-eval-$(date +%Y%m%d-%H%M%S)}"
BASE_COMMIT="${SWARM_EVAL_BASE_COMMIT:-ef5f082}"
ORACLE_COMMIT="${SWARM_EVAL_ORACLE_COMMIT:-00e4f04}"
BRAIN_MODEL="${SWARM_EVAL_BRAIN_MODEL:-gemini-4-neon-high}"
WORKER_MODEL="${SWARM_EVAL_WORKER_MODEL:-devin:claude-sonnet-5-6-medium}"
RPCE_BIN="${SWARM_EVAL_RPCE_BIN:-${HOME}/.local/bin/rpce-blood-debug}"
EVAL_BIN="${SCRIPT_DIR}/swarm-eval"

export PATH="${HOME}/.blood/bin:${HOME}/.local/bin:${PATH}"

if [ ! -x "${EVAL_BIN}" ]; then
  echo "Building Blood cost collector ${EVAL_BIN}..."
  (cd "${SCRIPT_DIR}" && blood build --release -o "${EVAL_BIN}")
fi

mkdir -p "${EVAL_ROOT}"
PROMPT_FILE="${EVAL_ROOT}/task-prompt.md"

cat > "${PROMPT_FILE}" <<'PROMPT_EOF'
Implement the following 4 workflow parity improvements in this `rpce-blood` repository (Blood 0.0.24). Make sure all existing tests keep passing and add focused tests for each change. Do NOT leave untracked temporary files behind.

### 1. CLI exec shorthand parity (`cli/parser.blood`)
- In the `builder` exec shorthand (`context_builder`):
  - Support `--context-pack-ref <ref>` (emits `"context_pack_ref": "<ref>"`), `--model <id>` (emits `"model": "<id>"`), `--compare <spec>` (emits `"compare": "<spec>"`), and `--new-tab` (emits `"new_tab": true`).
  - When `--context-pack-ref` is provided, positional `instructions` is optional and MUST NOT be emitted in JSON if absent.
  - Reject passing BOTH positional `instructions` AND `--context-pack-ref` with a clear parse error.
- In the `chat`, `plan`, and `review` exec shorthands (`oracle_send`):
  - Support `--export` / `--export-response` (sets `"export_response": true`) and `--export=false` / `--export-response=false` (sets `"export_response": false`).

### 2. Rendered CLI workflow prompt fixes (`pkg/workflows/prompts.blood`)
- Fix bash single-quote escaping in rendered CLI workflows (especially `rp-deep-plan` CLI blocks): single quotes inside single-quoted bash strings MUST be escaped as `'\''` (never doubled `''` like `Don''t` or `codebase''s`).
- Replace invalid `file create ...` examples across rendered CLI workflows (`rp-deep-plan`, `rp-build`, `rp-reminder`, etc.) with `call file_actions ...` so every rendered CLI workflow emits valid commands.

### 3. Built-in `plan` copy preset & canonical `[Architect]` / `[Review]` meta prompts (`pkg/context/workspaces.blood`, `pkg/context/packaging.blood`)
- Add a 5th built-in copy preset `"plan"` to `builtin_copy_presets()` right after `"standard"` so built-in preset ordering is: `["standard", "plan", "compact", "full_with_tree", "review"]` (5 built-in presets total).
- `find_copy_preset` should match `"plan"` case-insensitively (e.g., `"Plan"`) and match `"codeReview"` as an alias for `"review"`.
- Ensure the `"plan"` preset exports a meta prompt (`<meta prompt 1 = "Meta Prompt 1">`) containing `[Architect]` and the `"review"` preset includes `[Review]`, while keeping the `<workspace_context>` KV-cache prefix task-invariant.

### 4. Oracle & Context Builder workflow parity (`pkg/oracle/builder.blood`, `pkg/oracle/runner.blood`, `pkg/oracle/session.blood`)
- **Residual notes in `build_clarified_prompt`**: when `raw` instructions contain text or XML tags outside `<task>...</task>` and `<context>...</context>` (for example preamble text or `<constraints>...</constraints>`), preserve that residual content under a `## Additional Notes` section in the clarified prompt without leaking stripped `<task>`/`</task>` tags.
- **Exclude `prompt-exports/` from autonomous discovery**: files inside `prompt-exports/` must never be selected or surfaced by `context_builder` discovery so exported Oracle plans cannot self-pollute subsequent runs.
- **Frozen pack instruction provenance**: persist the clarified/effective instructions inside the frozen context pack provenance so a follow-up `handle_context_builder_at` call with `response_type: "plan"` and ONLY `context_pack_ref` (no `instructions` field) recovers the saved instructions and honors `chat_name` overrides on the saved `OracleSession`.
- **Turn-1 mode directive on replay**: add `first_mode_directive: str = ""` to `ContinuationPromptInput` and preserve it on replayed Turn 1 inside `build_continuation_messages_and_ref` (so continuing a `plan` session in `chat` mode retains Turn 1's `[Architect]` directive from `build_oracle_mode_directive(.Plan, sdoc)`).
- **Workspace-scoped `oracle_chat_log`**: when `handle_oracle_chat_log` is called with `op: "read"` and `workspace_id` (and `chat_id` omitted), filter returned sessions to that `workspace_id` so sessions from unrelated workspaces are never leaked.

### Verification before finishing
Run:
```sh
blood check
blood test cli/parser_tests.blood pkg/workflows/workflows_tests.blood pkg/context/context_tests.blood pkg/context/mipmux_packet_tests.blood pkg/oracle/verify_oracle_tests.blood pkg/oracle/oracle_tests.blood
blood lint cli pkg
```
Commit your clean changes on a feature branch (or directly on `main` if single-agent) and leave `git status` clean.
PROMPT_EOF

setup_repo() {
  local dest="$1"
  mkdir -p "${dest}"
  git -C "${REPO_ROOT}" archive "${BASE_COMMIT}" | tar -x -C "${dest}"
  (
    cd "${dest}"
    git init -q -b main
    git config user.name "Swarm Eval"
    git config user.email "eval@repoprompt.local"
    git config commit.gpgsign false
    git add .
    git commit -qm "baseline snapshot (${BASE_COMMIT})"
  )
}

score_repo() {
  local repo_dir="$1"
  local score_dir="$2"
  mkdir -p "${score_dir}"
  local test_work="${score_dir}/scored-checkout"
  rm -rf "${test_work}"
  cp -R "${repo_dir}" "${test_work}"

  # Overlay the exact held-out test files from ORACLE_COMMIT (00e4f04) + standalone Task 4 behavioral test!
  local held_out_files=(
    "cli/parser_tests.blood"
    "pkg/workflows/workflows_tests.blood"
    "pkg/context/context_tests.blood"
    "pkg/context/mipmux_packet_tests.blood"
    "pkg/oracle/verify_oracle_tests.blood"
  )
  for f in "${held_out_files[@]}"; do
    git -C "${REPO_ROOT}" show "${ORACLE_COMMIT}:${f}" > "${test_work}/${f}"
  done
  cp "${SCRIPT_DIR}/fixtures/heldout_oracle_eval_tests.blood.tmpl" "${test_work}/pkg/oracle/heldout_oracle_eval_tests.blood"
  held_out_files+=("pkg/oracle/heldout_oracle_eval_tests.blood" "pkg/oracle/oracle_tests.blood")

  echo "=== Scoring ${repo_dir} against held-out tests from ${ORACLE_COMMIT} ==="
  local check_ok=0
  local test_ok=0
  local lint_ok=0
  (
    cd "${test_work}"
    if blood check > "${score_dir}/blood-check.log" 2>&1; then
      echo "blood check: PASS"
    else
      echo "blood check: FAIL"
      exit 1
    fi
  ) && check_ok=1 || check_ok=0

  (
    cd "${test_work}"
    if blood test "${held_out_files[@]}" > "${score_dir}/held-out-tests.log" 2>&1; then
      echo "held-out tests: PASS"
    else
      echo "held-out tests: FAIL"
      exit 1
    fi
  ) && test_ok=1 || test_ok=0

  (
    cd "${repo_dir}"
    if blood lint cli pkg > "${score_dir}/blood-lint.log" 2>&1; then
      echo "blood lint: PASS"
    else
      echo "blood lint: FAIL"
      exit 1
    fi
  ) && lint_ok=1 || lint_ok=0

  local summary_line
  summary_line="$(tail -n 3 "${score_dir}/held-out-tests.log" | tr '\n' ' ' | sed 's/"/\\"/g')"
  cat > "${score_dir}/score.json" <<EOF
{
  "blood_check_pass": ${check_ok},
  "held_out_tests_pass": ${test_ok},
  "blood_lint_pass": ${lint_ok},
  "held_out_summary": "${summary_line}"
}
EOF
  cat "${score_dir}/score.json"
}

run_baseline() {
  local arm_dir="${EVAL_ROOT}/arm-baseline"
  local repo_dir="${arm_dir}/repo"
  setup_repo "${repo_dir}"

  local start_epoch
  start_epoch="$(date +%s)"
  echo "[baseline] Starting single-model ${BRAIN_MODEL} in ${repo_dir} at epoch ${start_epoch}..."

  local baseline_prompt="${arm_dir}/prompt.md"
  cat > "${baseline_prompt}" <<EOF
You are working directly in \`${repo_dir}\` on a Blood 0.0.24 codebase.
Remember Blood 0.0.24 rules: no \`let mut\`, no \`/* */\` block comments, no parameter named \`self\`, dot-prefixed enum variants (\`.Some(x)\`, \`.None\`).

$(cat "${PROMPT_FILE}")
EOF

  local exit_code=0
  (
    cd "${repo_dir}"
    devin --model "${BRAIN_MODEL}" --permission-mode dangerous --respect-workspace-trust false \
      -p --prompt-file "${baseline_prompt}" > "${arm_dir}/devin-stdout.log" 2> "${arm_dir}/devin-stderr.log"
  ) || exit_code=$?

  local end_epoch
  end_epoch="$(date +%s)"
  local elapsed=$((end_epoch - start_epoch))
  echo "[baseline] Finished (exit=${exit_code}, wall=${elapsed}s). Collecting cost & scoring..."

  "${EVAL_BIN}" --dir "${repo_dir}" --since-epoch "${start_epoch}" --json > "${arm_dir}/cost.json"
  score_repo "${repo_dir}" "${arm_dir}/score"
  printf '{"arm":"baseline","exit_code":%d,"wall_seconds":%d,"start_epoch":%d,"end_epoch":%d}\n' \
    "${exit_code}" "${elapsed}" "${start_epoch}" "${end_epoch}" > "${arm_dir}/meta.json"
  echo "[baseline] Cost summary:"
  "${EVAL_BIN}" --dir "${repo_dir}" --since-epoch "${start_epoch}"
}

run_swarm() {
  local arm_dir="${EVAL_ROOT}/arm-swarm"
  local repo_dir="${arm_dir}/repo"
  local state_dir="${arm_dir}/rpce-state"
  local wt_root="${arm_dir}/worktrees"
  mkdir -p "${state_dir}" "${wt_root}"
  setup_repo "${repo_dir}"

  local start_epoch
  start_epoch="$(date +%s)"
  echo "[swarm] Starting Swarm (brain=${BRAIN_MODEL}, workers=${WORKER_MODEL}) in ${repo_dir} at epoch ${start_epoch}..."

  local swarm_prompt="${arm_dir}/prompt.md"
  cat > "${swarm_prompt}" <<EOF
You are the **Swarm Brain** operating in \`${repo_dir}\`.
Follow the RepoPrompt Swarm workflow (\`${REPO_ROOT}/docs/swarm/swarm.md\`) strictly:

- Use \`${RPCE_BIN}\` with \`REPOPROMPT_STATE_DIR=${state_dir}\` for all RepoPrompt operations.
- Create your worktree stack under \`S="${wt_root}/eval-stack"\` using \`git sap\` (with \`\$S/main\` as the integration branch worktree and \`\$S/1\`, \`\$S/2\`, ... for worker tasks — NEVER touch \`${repo_dir}\`'s \`main\` branch directly until you merge the completed integration branch back cleanly, or leave the finished verified changes on \`${repo_dir}\`'s \`main\` branch via fast-forward merge after verifying \`\$S/main\`, then tear down worktrees cleanly).
  - IMPORTANT: For final scoring, the finished, verified commits MUST be fast-forward merged onto \`main\` inside \`${repo_dir}\` (clean working tree) after your integration review passes in \`\$S/main\`!
- **Decompose the 4 workstreams into parallel/stacked worker tasks** and delegate all code edits to detached \`${WORKER_MODEL}\` workers via \`agent_run\` with \`"detach": true, "timeout": 3600\`.
  - Since Task 1 (\`cli/parser.blood\`), Task 2 (\`pkg/workflows/prompts.blood\`), Task 3 (\`pkg/context/\`), and Task 4 (\`pkg/oracle/\`) touch disjoint packages, you can run them in parallel or stacked worktrees (up to 3-4 concurrent detached workers) via \`agent_run op=start detach=true\`, wait with multi-session \`agent_run op=wait\`, review every diff in \`\$S/<n>\`, rebase/merge cleanly onto \`\$S/main\`, run the full verification suite in \`\$S/main\`, fast-forward \`${repo_dir}\` \`main\` to the verified integration commit, and remove temporary \`git sap\` worktrees from inside \`\$S/main\`.
- Workers MUST follow Blood 0.0.24 rules: no \`let mut\`, no \`/* */\` block comments, no parameter named \`self\`, dot-prefixed enum variants (\`.Some(x)\`, \`.None\`).

Here is the specification to deliver:

$(cat "${PROMPT_FILE}")
EOF

  local exit_code=0
  (
    cd "${repo_dir}"
    REPOPROMPT_STATE_DIR="${state_dir}" \
      devin --model "${BRAIN_MODEL}" --permission-mode dangerous --respect-workspace-trust false \
      -p --prompt-file "${swarm_prompt}" > "${arm_dir}/devin-stdout.log" 2> "${arm_dir}/devin-stderr.log"
  ) || exit_code=$?

  local end_epoch
  end_epoch="$(date +%s)"
  local elapsed=$((end_epoch - start_epoch))
  echo "[swarm] Finished (exit=${exit_code}, wall=${elapsed}s). Collecting cost & scoring..."

  "${EVAL_BIN}" --dir "${repo_dir}" --dir "${wt_root}" --since-epoch "${start_epoch}" --json > "${arm_dir}/cost.json"
  score_repo "${repo_dir}" "${arm_dir}/score"
  printf '{"arm":"swarm","exit_code":%d,"wall_seconds":%d,"start_epoch":%d,"end_epoch":%d}\n' \
    "${exit_code}" "${elapsed}" "${start_epoch}" "${end_epoch}" > "${arm_dir}/meta.json"
  echo "[swarm] Cost summary:"
  "${EVAL_BIN}" --dir "${repo_dir}" --dir "${wt_root}" --since-epoch "${start_epoch}"
}

MODE="${1:-both}"
echo "Eval root: ${EVAL_ROOT}"
case "${MODE}" in
  baseline)
    run_baseline
    ;;
  swarm)
    run_swarm
    ;;
  both)
    run_baseline &
    PID_A=$!
    run_swarm &
    PID_B=$!
    wait "${PID_A}" || true
    wait "${PID_B}" || true
    ;;
  score)
    score_repo "$2" "$3"
    ;;
  *)
    echo "Usage: $0 [baseline|swarm|both|score <repo_dir> <score_dir>]" >&2
    exit 2
    ;;
esac

if [ -f "${EVAL_ROOT}/arm-baseline/cost.json" ] && [ -f "${EVAL_ROOT}/arm-swarm/cost.json" ]; then
  echo ""
  echo "================ HEAD-TO-HEAD SUMMARY (${EVAL_ROOT}) ================"
  jq -n \
    --slurpfile b_meta "${EVAL_ROOT}/arm-baseline/meta.json" \
    --slurpfile b_cost "${EVAL_ROOT}/arm-baseline/cost.json" \
    --slurpfile b_score "${EVAL_ROOT}/arm-baseline/score/score.json" \
    --slurpfile s_meta "${EVAL_ROOT}/arm-swarm/meta.json" \
    --slurpfile s_cost "${EVAL_ROOT}/arm-swarm/cost.json" \
    --slurpfile s_score "${EVAL_ROOT}/arm-swarm/score/score.json" \
    '{
      baseline: {
        wall_seconds: $b_meta[0].wall_seconds,
        total_acu: $b_cost[0].total_acu,
        total_usd: $b_cost[0].total_usd,
        sessions: $b_cost[0].session_count,
        turns: $b_cost[0].total_turns,
        score: $b_score[0],
        by_model: $b_cost[0].by_model
      },
      swarm: {
        wall_seconds: $s_meta[0].wall_seconds,
        total_acu: $s_cost[0].total_acu,
        total_usd: $s_cost[0].total_usd,
        sessions: $s_cost[0].session_count,
        turns: $s_cost[0].total_turns,
        score: $s_score[0],
        by_model: $s_cost[0].by_model
      }
    }' | tee "${EVAL_ROOT}/comparison.json"
fi

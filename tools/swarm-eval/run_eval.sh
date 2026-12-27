#!/usr/bin/env bash
set -euo pipefail

# Head-to-head & rp-optimize benchmark harness for Swarm (`docs/swarm/swarm.md`).
#   Arm A (Baseline): Single-agent `devin --model gemini-4-neon-high`
#   Arm B (Swarm):    Brain `devin --model gemini-4-neon-high` orchestrating detached
#                     workers via `rpce-blood` + `git sap`
#
# Both arms start from identical clean Git snapshots of `repoprompt-blood @ ef5f082`
# (Blood 0.0.24) and are scored against the exact same held-out test suite from `00e4f04`.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
EVAL_ROOT="${SWARM_EVAL_ROOT:-/tmp/rpce-swarm-eval-$(date +%Y%m%d-%H%M%S)}"
BASE_COMMIT="${SWARM_EVAL_BASE_COMMIT:-ef5f082}"
ORACLE_COMMIT="${SWARM_EVAL_ORACLE_COMMIT:-00e4f04}"
BRAIN_MODEL="${SWARM_EVAL_BRAIN_MODEL:-gemini-4-neon-high}"
WORKER_MODEL="${SWARM_EVAL_WORKER_MODEL:-devin:claude-sonnet-5-6-medium}"
REVIEWER_MODEL="${SWARM_EVAL_REVIEWER_MODEL:-devin:claude-sonnet-5-6-medium}"
WORKFLOW_FILE="${SWARM_EVAL_WORKFLOW_FILE:-${REPO_ROOT}/docs/swarm/swarm.md}"
RUN_LABEL="${SWARM_EVAL_RUN_LABEL:-ad-hoc}"
SCOREBOARD_PATH="${SWARM_EVAL_SCOREBOARD:-${REPO_ROOT}/prompt-exports/optimize-swarm-runs.md}"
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
  local ws_test_ok=0
  local lint_ok=0

  (
    cd "${test_work}"
    blood check > "${score_dir}/blood-check.log" 2>&1
  ) && check_ok=1 || check_ok=0
  echo "blood check: $([ "${check_ok}" -eq 1 ] && echo PASS || echo FAIL)"

  (
    cd "${test_work}"
    BLOOD_TEST_TIMEOUT_MS=120000 blood test "${held_out_files[@]}" > "${score_dir}/held-out-tests.log" 2>&1
  ) && test_ok=1 || test_ok=0
  echo "held-out tests: $([ "${test_ok}" -eq 1 ] && echo PASS || echo FAIL)"

  (
    cd "${repo_dir}"
    BLOOD_TEST_TIMEOUT_MS=120000 blood test > "${score_dir}/workspace-tests.log" 2>&1
  ) && ws_test_ok=1 || ws_test_ok=0
  echo "workspace tests: $([ "${ws_test_ok}" -eq 1 ] && echo PASS || echo FAIL)"

  (
    cd "${repo_dir}"
    blood lint cli pkg > "${score_dir}/blood-lint.log" 2>&1
  ) && lint_ok=1 || lint_ok=0
  echo "blood lint: $([ "${lint_ok}" -eq 1 ] && echo PASS || echo FAIL)"

  local bandage_err=0
  local bandage_warn=0
  if command -v bandage >/dev/null 2>&1; then
    (cd "${repo_dir}" && bandage --format human > "${score_dir}/bandage.log" 2>&1) || true
    local bline
    bline="$(grep -E '[0-9]+ errors?, [0-9]+ warnings?' "${score_dir}/bandage.log" | tail -n 1 || true)"
    if [ -n "${bline}" ]; then
      bandage_err="$(printf '%s' "${bline}" | sed -E 's/^([0-9]+) errors?, ([0-9]+) warnings?.*/\1/')"
      bandage_warn="$(printf '%s' "${bline}" | sed -E 's/^([0-9]+) errors?, ([0-9]+) warnings?.*/\2/')"
    fi
  fi

  local held_passed held_total ws_passed ws_total
  held_passed="$(grep -oE 'passed=[0-9]+' "${score_dir}/held-out-tests.log" | tail -n 1 | cut -d= -f2 || echo 0)"
  held_total="$(grep -oE 'picked=[0-9]+' "${score_dir}/held-out-tests.log" | tail -n 1 | cut -d= -f2 || echo 0)"
  ws_passed="$(grep -oE 'passed=[0-9]+' "${score_dir}/workspace-tests.log" | tail -n 1 | cut -d= -f2 || echo 0)"
  ws_total="$(grep -oE 'picked=[0-9]+' "${score_dir}/workspace-tests.log" | tail -n 1 | cut -d= -f2 || echo 0)"
  held_passed="${held_passed:-0}"
  held_total="${held_total:-0}"
  ws_passed="${ws_passed:-0}"
  ws_total="${ws_total:-0}"

  local commits_since_base=0 leftover_worktrees=0 dirty_files=0
  if [ -d "${repo_dir}/.git" ]; then
    commits_since_base="$(git -C "${repo_dir}" rev-list --count HEAD 2>/dev/null || echo 1)"
    commits_since_base=$((commits_since_base - 1))
    local wt_count
    wt_count="$(git -C "${repo_dir}" worktree list --porcelain 2>/dev/null | grep -c '^worktree ' || echo 1)"
    leftover_worktrees=$((wt_count > 0 ? wt_count - 1 : 0))
    dirty_files="$(git -C "${repo_dir}" status --porcelain 2>/dev/null | wc -l | tr -d ' ')"
  fi

  # Diagnostic-only edge check: did Turn-1 replay preserve first_mode_directive on `.Empty` context?
  local diag_empty_replay=0
  if grep -A 12 '\.Empty =>' "${repo_dir}/pkg/oracle/runner.blood" 2>/dev/null | grep -q 'first_mode_directive'; then
    diag_empty_replay=1
  fi

  local summary_line
  summary_line="$(tail -n 3 "${score_dir}/held-out-tests.log" | tr '\n' ' ' | sed 's/"/\\"/g')"
  cat > "${score_dir}/score.json" <<EOF
{
  "blood_check_pass": ${check_ok},
  "held_out_tests_pass": ${test_ok},
  "held_out_passed": ${held_passed},
  "held_out_total": ${held_total},
  "workspace_tests_pass": ${ws_test_ok},
  "workspace_tests_passed": ${ws_passed},
  "workspace_tests_total": ${ws_total},
  "blood_lint_pass": ${lint_ok},
  "bandage_errors": ${bandage_err},
  "bandage_warnings": ${bandage_warn},
  "commits_since_base": ${commits_since_base},
  "leftover_worktrees": ${leftover_worktrees},
  "dirty_files": ${dirty_files},
  "diag_empty_replay_fixed": ${diag_empty_replay},
  "held_out_summary": "${summary_line}"
}
EOF
  cat "${score_dir}/score.json"
}

record_scoreboard() {
  local arm_dir="$1"
  [ -n "${SCOREBOARD_PATH}" ] || return 0
  [ -f "${SCOREBOARD_PATH}" ] || return 0

  local row
  row="$(jq -r \
    --slurpfile m "${arm_dir}/meta.json" \
    --slurpfile c "${arm_dir}/cost.json" \
    --slurpfile s "${arm_dir}/score/score.json" \
    '
    def r1: (. * 10 | round) / 10;
    def r2: (. * 100 | round) / 100;
    def r3: (. * 1000 | round) / 1000;
    "| `\($m[0].run_label)` | `\($m[0].workflow_sha256[0:8])` | `\($m[0].worker_model | sub("^devin:"; ""))` / `\($m[0].reviewer_model | sub("^devin:"; ""))` | \($m[0].wall_seconds) | \($c[0].phase_timing.time_to_first_worker_s) / \($c[0].phase_timing.workers_window_s) / \($c[0].phase_timing.post_workers_s) | \($c[0].total_acu | r3) ($\($c[0].total_usd | r2)) | \($c[0].brain_acu | r3) (\($c[0].brain_turns)t, \((($c[0].brain_peak_context_tokens / 1000) | round))K, \($c[0].brain_cache_hit_pct | r1)% / \($c[0].brain_cache_misses)m / \($c[0].brain_max_idle_s)s) | \($c[0].workers_acu | r3) (\($c[0].workers_count)) | \($c[0].review_fix_acu | r3) (\($c[0].review_fix_count)) | \($s[0].held_out_passed)/\($s[0].held_out_total) | \($s[0].workspace_tests_passed)/\($s[0].workspace_tests_total) | \(if $s[0].blood_lint_pass == 1 then "0w" else "FAIL" end) / \($s[0].bandage_errors)e,\($s[0].bandage_warnings)w | \($s[0].commits_since_base) / \($s[0].leftover_worktrees) | \(if $s[0].diag_empty_replay_fixed == 1 then "Yes" else "No" end) | PENDING |"
    ' <<< '{}')"
  printf '%s\n' "${row}" >> "${SCOREBOARD_PATH}"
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

  "${EVAL_BIN}" --dir "${repo_dir}" --since-epoch "${start_epoch}" \
    --run-start-epoch "${start_epoch}" --run-end-epoch "${end_epoch}" --json > "${arm_dir}/cost.json"
  score_repo "${repo_dir}" "${arm_dir}/score"
  printf '{"arm":"baseline","run_label":"%s","brain_model":"%s","exit_code":%d,"wall_seconds":%d,"start_epoch":%d,"end_epoch":%d}\n' \
    "${RUN_LABEL}" "${BRAIN_MODEL}" "${exit_code}" "${elapsed}" "${start_epoch}" "${end_epoch}" > "${arm_dir}/meta.json"
  echo "[baseline] Cost summary:"
  "${EVAL_BIN}" --dir "${repo_dir}" --since-epoch "${start_epoch}" \
    --run-start-epoch "${start_epoch}" --run-end-epoch "${end_epoch}"
}

run_swarm() {
  local arm_dir="${EVAL_ROOT}/arm-swarm"
  local repo_dir="${arm_dir}/repo"
  local state_dir="${arm_dir}/rpce-state"
  local wt_root="${arm_dir}/worktrees"
  mkdir -p "${state_dir}" "${wt_root}"
  setup_repo "${repo_dir}"

  local wf_sha
  wf_sha="$(shasum -a 256 "${WORKFLOW_FILE}" | awk '{print $1}')"
  local start_epoch
  start_epoch="$(date +%s)"
  echo "[swarm:${RUN_LABEL}] Starting Swarm (brain=${BRAIN_MODEL}, worker=${WORKER_MODEL}, reviewer=${REVIEWER_MODEL}) in ${repo_dir} at epoch ${start_epoch}..."

  local swarm_prompt="${arm_dir}/prompt.md"
  cat > "${swarm_prompt}" <<EOF
You are the **Swarm Brain** operating in \`${repo_dir}\`.
Follow the RepoPrompt Swarm workflow (\`${WORKFLOW_FILE}\`) strictly.

### Harness Configuration
- RepoPrompt CLI: \`${RPCE_BIN}\` with \`REPOPROMPT_STATE_DIR=${state_dir}\`
- Worktree stack root: \`S="${wt_root}/eval-stack"\` (integration worktree \`\$S/main\`, worker worktrees \`\$S/1\`, \`\$S/2\`, ...)
- Implementation worker model: \`${WORKER_MODEL}\` (pass exact \`model_id\` with \`"detach": true, "timeout": 3600\`)
- Final review: owned directly by you (the brain) using the shared \`\$S/worklog.md\` + combined diff in \`\$S/main\` — do NOT spawn an extra reviewer worker thread.
- Final delivery: once verified in \`\$S/main\`, fast-forward merge \`swarm/<slug>\` onto \`main\` in \`${repo_dir}\` and close all temporary \`git sap\` worktrees cleanly (zero leftover worktrees, clean working tree).
- Workers MUST follow Blood 0.0.24 rules: no \`let mut\`, no \`/* */\` block comments, no parameter named \`self\`, dot-prefixed enum variants (\`.Some(x)\`, \`.None\`).

### Specification to Deliver

$(cat "${PROMPT_FILE}")
EOF

  local exit_code=0
  (
    cd "${repo_dir}"
    REPOPROMPT_STATE_DIR="${state_dir}" \
      devin --model "${BRAIN_MODEL}" --permission-mode dangerous --respect-workspace-trust false \
      -p --prompt-file "${swarm_prompt}" > "${arm_dir}/devin-stdout.log" 2> "${arm_dir}/devin-stderr.log"
  ) || exit_code=$?

  # Auto-resume once if Devin hit a transient upstream connection error mid-run!
  if [ "${exit_code}" -ne 0 ] && grep -qi 'Connection error' "${arm_dir}/devin-stderr.log" 2>/dev/null; then
    echo "[swarm:${RUN_LABEL}] Transient Devin connection error detected; resuming session once with --continue..."
    exit_code=0
    (
      cd "${repo_dir}"
      REPOPROMPT_STATE_DIR="${state_dir}" \
        devin --model "${BRAIN_MODEL}" --permission-mode dangerous --respect-workspace-trust false \
        -c -p "Continue from where you left off. Check active worker sessions via agent_run op=poll / op=wait and complete the Swarm workflow." \
        >> "${arm_dir}/devin-stdout.log" 2>> "${arm_dir}/devin-stderr.log"
    ) || exit_code=$?
  fi

  local end_epoch
  end_epoch="$(date +%s)"
  local elapsed=$((end_epoch - start_epoch))
  echo "[swarm:${RUN_LABEL}] Finished (exit=${exit_code}, wall=${elapsed}s). Collecting cost & scoring..."

  local eval_rc=0
  "${EVAL_BIN}" \
    --dir "${repo_dir}" \
    --dir "${wt_root}" \
    --since-epoch "${start_epoch}" \
    --run-start-epoch "${start_epoch}" \
    --run-end-epoch "${end_epoch}" \
    --rpce-sessions "${state_dir}/agents/sessions" \
    --devin-sessions-root "${state_dir}/devin-sessions" \
    --strict-match \
    --json > "${arm_dir}/cost.json" || eval_rc=$?
  if [ "${eval_rc}" -ne 0 ]; then
    echo "[swarm:${RUN_LABEL}] WARNING: swarm-eval returned exit ${eval_rc} (session match check)" >&2
  fi

  score_repo "${repo_dir}" "${arm_dir}/score"
  printf '{"arm":"swarm","run_label":"%s","workflow_file":"%s","workflow_sha256":"%s","brain_model":"%s","worker_model":"%s","reviewer_model":"%s","exit_code":%d,"wall_seconds":%d,"start_epoch":%d,"end_epoch":%d}\n' \
    "${RUN_LABEL}" "${WORKFLOW_FILE}" "${wf_sha}" "${BRAIN_MODEL}" "${WORKER_MODEL}" "${REVIEWER_MODEL}" "${exit_code}" "${elapsed}" "${start_epoch}" "${end_epoch}" > "${arm_dir}/meta.json"
  echo "[swarm:${RUN_LABEL}] Cost & phase summary:"
  "${EVAL_BIN}" \
    --dir "${repo_dir}" \
    --dir "${wt_root}" \
    --since-epoch "${start_epoch}" \
    --run-start-epoch "${start_epoch}" \
    --run-end-epoch "${end_epoch}" \
    --rpce-sessions "${state_dir}/agents/sessions" \
    --devin-sessions-root "${state_dir}/devin-sessions"
  record_scoreboard "${arm_dir}"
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
        phase_timing: $s_cost[0].phase_timing,
        score: $s_score[0],
        by_model: $s_cost[0].by_model
      }
    }' | tee "${EVAL_ROOT}/comparison.json"
fi

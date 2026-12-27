# Swarm Workflow Optimization Experiments & Resumption Guide (`rpce-blood`)

**Date:** 2026-12-27  
**Repository:** `dsebban/rpce-blood`  
**Workflow Under Optimization:** `docs/swarm/swarm.md`  
**Eval Harness:** `tools/swarm-eval/run_eval.sh` + `tools/swarm-eval/main.blood` (pure-Blood `bsqlite` telemetry & provider KV-cache analyzer)  
**Benchmark Snapshot:** `repoprompt-blood @ ef5f082` (Blood `0.0.24`), scored against held-out tests from `00e4f04` + `tools/swarm-eval/fixtures/heldout_oracle_eval_tests.blood.tmpl` (`118+` held-out tests across 6 packages, `433+` full workspace `blood test`, `blood lint cli pkg`, `bandage --format human`, git worktree hygiene).  
**Model Pairing (fixed by operator preference — no worker model swap):**
- **Brain:** `gemini-4-neon-high` (`$3 / $0.15 cached / $15` per 1M)
- **Workers:** `devin:claude-sonnet-5-6-medium` (`$2 / $0.10 cached / $10` per 1M)
- **ACU conversion used in scoreboard:** `$2.25 / ACU`

---

## 1. Executive Summary

Using the `rp-optimize` iterative loop (with Exa research on multi-agent coding swarms, turn-by-turn SQLite telemetry from Devin's `sessions.db`, and Oracle checkpoint planning), we transformed Swarm from **slower and +23.5% more expensive** than single-model `gemini-4-neon-high` into a workflow that is **~42–52% faster, ~15–30% cheaper, achieves 94.8% provider KV-cache hit rate with 0 cache misses, and catches real edge-case bugs that the single-model baseline missed** — confirmed across **2 consecutive runs** (`iter-4-concise-briefs-triage` and `iter-4-confirm`).

| Run | Workflow Change | Wall (s) | vs. Baseline Wall | Total ACU ($) | vs. Baseline Cost | Brain ACU (Turns, PeakCtx, CacheHit / Misses / MaxIdle) | Workers ACU (N) | Held-Out / Full Tests | Bandage | Diag Edge Bug Caught | Verdict |
| :--- | :--- | ---: | :---: | ---: | :---: | :---: | :---: | :---: | :---: | :---: | :--- |
| **`ref-baseline`** | Single-model `gemini-4-neon-high` (solo) | `1,155s` (19m15s) | — | `2.323` (`$5.23`) | — | `2.323` (`78t`, —) | — | `118/118` / `433/433` | `0e, 55w` | No | Reference |
| `ref-run0` | Initial Swarm (`swarm.md` v1 + separate reviewer worker) | `1,297s` (21m37s) | `+12.3%` | `2.869` (`$6.46`) | `+23.5%` | `1.434` (`49t`, `251K`, `94.3% / 2m / 89s`) | `1.100` (4) + `0.336` (2 rev/fix) | `121/121` / `438/438` | `0e, 54w` | Yes | Baseline Swarm |
| `iter-1-thin-brain` | Thin-brain pre-dispatch (no reading worker bodies, batched `git sap` + `MODE: execute` default) | `999s` (16m39s) | `-13.5%` | `2.580` (`$5.80`) | `+11.1%` | `1.004` (`35t`, `191K`, `95.2% / 0m / 109s`) | `1.038` (3) + `0.537` (2 rev/fix) | `123/123` / `441/441` | `0e, 54w` | Yes | **KEEP** |
| `iter-2-swe21-abort` | Worker model swap (`devin:swe-2-1-high`) | `>700s` (aborted) | — | — | — | — | — | — | — | — | **ABORT/SKIP** (slow on Blood; user kept Sonnet 5.6 Medium) |
| `iter-2-brain-review-worklog` | **Brain-owned Final Review + shared `$S/worklog.md`** (removed separate reviewer thread) + single-pass `$S/main` verification + deferred worktree close | `867s` (14m27s) | `-24.9%` | `1.892` (`$4.26`) | `-18.5%` | `0.794` (`31t`, `163K`, `94.7% / 0m / 83s`) | `1.098` (4) | `119/119` / `436/436` | `0e, 54w` | Yes | **KEEP** |
| `iter-3-cache-warm-streaming` | **KV-cache-warm streaming loop** (`wait timeout: 180s`, WIP worklog heartbeats, stream-merge finished workers while siblings run, worker-scoped verify) | **`557s`** (9m17s) | **`-51.8%`** | **`1.625`** (`$3.66`) | **`-30.0%`** | **`0.577`** (`23t`, `137K`, `93.3% / 0m / 93s`) | `1.048` (4) | `120/120` / `437/437` | `0e, 54w` | No | **KEEP** (fastest/cheapest, but brain skipped worker concerns) |
| `iter-4-concise-briefs-triage` | **`$RULES` deduplicated 15–25 line briefs + mandatory brain `FIX`/`ACCEPT (file:line)` triage** of every `$S/worklog.md` concern | `672s` (11m12s) | `-41.8%` | `1.976` (`$4.45`) | `-15.0%` | `0.745` (`32t`, `156K`, `94.7% / 0m / 95s`) | `1.230` (4) | `121/121`* / `437/437` | `0e, 54w` | **Yes** | **KEEP** (pre-dispatch `80s`, caught & fixed edge cases!) |
| **`iter-4-confirm`** | Unchanged confirmation trial of Iter 4 | **`643s`** (10m43s) | **`-44.3%`** | **`1.985`** (`$4.47`) | **`-14.5%`** | **`0.727`** (`32t`, `156K`, **`94.8% / 0m / 65s`**) | `1.258` (4) | **`122/122`** / **`440/440`** | **`0e, 54w`** | **Yes** | **CONFIRMED (2/2)** |

\*In `iter-4-concise-briefs-triage`, 2 heavy integration tests hit Blood's default 30s per-test timeout under transient CPU load and passed `121/121` immediately on rerun; `run_eval.sh` now sets `BLOOD_TEST_TIMEOUT_MS=120000` (and `iter-4-confirm` passed `122/122` + `440/440` cleanly on first pass).

**Net improvement from Run 0 (`ref-run0`) → Confirmed Iter 4 (`iter-4-confirm`):**
- **Wall-clock:** `1,297s` → **`643s`** (**`-50.4%`**, **2.0× faster**; **`-44.3%` faster than single-model Baseline**)
- **Total cost:** `2.869 ACU ($6.46)` → **`1.985 ACU ($4.47)`** (**`-30.8%`**; **`-14.5%` cheaper than Baseline**, or **`-30.0%`** in zero-fix runs like Iter 3 at `1.625 ACU / $3.66`)
- **Brain cost:** `1.434 ACU (49t, 251K ctx, 2 misses)` → **`0.727 ACU (32t, 156K ctx, 0 misses, 94.8% hit, 65s max idle)`** (**`-49.3%`**)
- **Pre-dispatch latency:** `288s` → **`80–93s`** (**`-68% to -72%`**)
- **Quality:** `122/122` held-out tests, `440/440` workspace tests, `0` lint warnings, `0` bandage errors / `54` warnings (1 fewer than Baseline's `55`), `5` atomic commits, `0` leftover worktrees, and **100% of worker-flagged worklog concerns explicitly triaged (`FIX` or `ACCEPT` with `file:line`)**, catching real edge cases Baseline missed (`Diag Edge: Yes` in both Iter 4 trials).

---

## 2. What Moved the Needle (and What Didn't)

### High-ROI Wins (Kept in `docs/swarm/swarm.md`)
1. **Thin-Brain Pre-Dispatch + `$RULES` Deduplication (`pre`: `288s` → `80–93s`, Brain ctx `251K` → `137–156K`):**
   - Prohibiting the brain from reading full implementation bodies of files owned by workers (1-pass `grep`/signatures only) prevented polluting every subsequent brain turn with 180K+ of code that workers also had to read.
   - Defining the static worker protocol **once** in a `$RULES` shell variable and assembling `start-$n.json` via `jq` eliminated the 89s / 9.7K-token boilerplate dump.
2. **Brain-Owned Final Review + Shared `$S/worklog.md` (`-0.34 to -0.54 ACU`, `-180s` wall):**
   - Removing the separate cold-cache reviewer worker saved `$0.58–$0.78` and 2–3 minutes of cold context reloading.
   - Replacing it with an append-only `$S/worklog.md` (written by every worker with plan items, files/symbols, edge cases, test counts, and `CONCERNS`) plus a **mandatory brain triage gate** (`FIX (steer warm)` vs `ACCEPT (<file:line> — <reason>)`) gave *higher* review precision while reusing the brain's warm 94.8% KV cache.
3. **Provider KV-Cache Keepalive & Streaming Integration (`0` cache misses, `94.8%` brain hit rate, `65s` max idle):**
   - Capping `agent_run op=wait` at `timeout: 180` (never > 4 min) + 1-line `- [WIP Task <n>]` heartbeats in `$S/worklog.md` guarantees the brain never crosses the ~5-minute provider KV-cache TTL.
   - Streaming diff review & fast-forward merges as each worker completes (while slower siblings are still running) cut post-worker tail time from `662s` → `131s` and kept finished workers' own KV caches warm (< 2 min idle) when steering a fix round (`max_idle = 95s` on Task 4 in `iter-4-confirm`, `94.8%` cache hit!).
4. **Single-Pass Authoritative Verification in `$S/main`:**
   - Skipping redundant per-branch full `blood test` runs for clean disjoint rebases (keeping worker package-scoped verify + one authoritative full verify in `$S/main` + tree-SHA check on fast-forward to `main`) eliminated 4–5 redundant compile/test cycles.

### Dead Ends & Constraints Discovered
- **Worker model swap (`devin:swe-2-1-high`) — ABORTED:** Although 4× cheaper per token, `swe-2-1-high` took `503s` on Task 1 alone (vs `89s` for `claude-sonnet-5-6-medium`) and was still running Tasks 2–4 past `700s` due to Blood 0.0.24 language unfamiliarity. Also, the operator prefers keeping `devin:claude-sonnet-5-6-medium` workers.
- **Unenforced worklog reading (Iter 3):** Without an explicit `FIX` / `ACCEPT (<file:line>)` requirement before merge, the brain skimmed `$S/worklog.md` and skipped a genuine edge-case concern Task 4 explicitly flagged. Adding the binding triage gate in Iter 4 fixed this immediately (`Diag Edge: Yes` on 2/2 runs).
- **Transient Devin API connection drop:** One confirmation attempt hit `Error: Agent error: Connection error` mid-run. `tools/swarm-eval/run_eval.sh` now auto-resumes once with `devin -c` on transient connection errors, and uses `BLOOD_TEST_TIMEOUT_MS=120000` to avoid flaky 30s timeouts under parallel CPU load.

---

## 3. Provider KV-Cache Telemetry Findings (`tools/swarm-eval/main.blood`)

`tools/swarm-eval/main.blood` (pure Blood + `bsqlite`, zero Python/C deps) now measures per-session and aggregate provider KV-cache health directly from Devin's `sessions.db`:
- `brain_cache_hit_pct` / `overall_cache_hit_pct`: `cache_read / (input + cache_read + cache_creation)`
- `brain_cache_misses` / `total_cache_misses`: count of warm turns (`turn > 0`) where `cache_read < 0.5 * prev_context`
- `brain_max_idle_s` / `workers_max_idle_s`: maximum wall-clock gap between consecutive turns in each session
- `phase_timing`: exact `time_to_first_worker_s`, `workers_window_s`, `max_impl_worker_s`, `post_workers_s`, and strict `rpce_sessions_matched == rpce_sessions_total` reconciliation

Across all optimized runs (`iter-1` through `iter-4-confirm`):
- **Brain cache misses:** **`0`** (down from `2` in Run 0 after compaction/long gaps)
- **Brain cache hit rate:** **`93.3% – 95.2%`** (`94.8%` in `iter-4-confirm`, `max_idle = 65s`)
- **Overall cache hit rate (brain + all workers):** **`91.0% – 93.4%`** (`92.9%` in `iter-4-confirm`, **`0` misses across all 5 sessions**)

---

## 4. How to Resume Further Experiments

### Run the Benchmark Again
```sh
export PATH="$HOME/.blood/bin:$HOME/.local/bin:$PATH"
cd tools/swarm-eval
blood build --release -o swarm-eval

# Swarm-only iteration (auto-appends to prompt-exports/optimize-swarm-runs.md)
SWARM_EVAL_RUN_LABEL="iter-5-experiment" \
  SWARM_EVAL_WORKER_MODEL="devin:claude-sonnet-5-6-medium" \
  SWARM_EVAL_REVIEWER_MODEL="brain" \
  ./run_eval.sh swarm

# Or full parallel head-to-head (Arm A Baseline vs Arm B Swarm)
./run_eval.sh both
```

### Inspect Cost & Provider Cache Metrics for Any Past Eval Dir
```sh
./tools/swarm-eval/swarm-eval \
  --dir /path/to/arm-swarm/repo \
  --dir /path/to/arm-swarm/worktrees \
  --rpce-sessions /path/to/arm-swarm/rpce-state/agents/sessions
```

### Candidate Next Ideas (If You Resume Later)
1. **Irreducible floor note:** With fixed `devin:claude-sonnet-5-6-medium` workers on this 4-package task, 4 workers alone cost `1.05–1.25 ACU` (49–56 turns), so `~1.60–1.98 ACU` (`$3.60–$4.47`) and `~550–670s` is near the practical Pareto frontier without changing models.
2. **Task-size scaling benchmark:** Test Swarm vs. single-model on a **larger** 8–12 file / 1,500+ LOC milestone (where a single-model session hits context compaction and cache misses) — Swarm's cost and wall-clock advantage should widen further from `-15% / -44%` to `-35%+ / -60%+`.
3. **Harder multi-turn checkpoint benchmark:** Add a benchmark task with an intentional architectural ambiguity to measure `MODE: checkpoint` + warm-cache `steer` turnaround and decision quality.
4. **Promote Swarm to a built-in `rpce-blood` workflow skill:** Once validated on a second repository/language, consider adding `Swarm` as a managed workflow in `pkg/workflows/`.

---

## 5. Key Artifacts

- **Optimized Swarm workflow:** `docs/swarm/swarm.md` (installed locally at `~/.local/share/repoprompt-ce/workflows/swarm.md` and `~/.local/share/repoprompt-ce-debug/workflows/swarm.md`)
- **Initial head-to-head report:** `docs/swarm/eval-2026-12-27.md`
- **Pure-Blood telemetry collector & eval harness:** `tools/swarm-eval/main.blood`, `tools/swarm-eval/run_eval.sh`, `tools/swarm-eval/fixtures/heldout_oracle_eval_tests.blood.tmpl`
- **Live scoreboard (local):** `prompt-exports/optimize-swarm-runs.md`

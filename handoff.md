# Handoff: bring the Swarm workflow to `rpce-blood`

Written 2026-12-27 on branch `feat/swarm-workflow`, from `f07dc1c` (v0.6.0), and updated on `v0.7.0` (`d236685`) after shipping real detached turns, process-group cancellation, and `docs/swarm/swarm.md`.

## Summary

**Swarm** is a workflow where a strong model (the **brain**) plans, decides, reviews and integrates. Cheap **workers** carry out scoped tasks and refer every significant decision back to the brain.

- `docs/swarm/swarm.md` is now written and smoke-tested on `rpce-blood` `0.7.0-blood` with real detached `devin:claude-sonnet-5-6-medium` workers in `sap` worktrees:
  - **Passed** a two-task stacked run on a toy Blood package (`calc`): detached `start`, `checkpoint` with `STATUS: NEEDS_DECISION` (zero edits before approval; worker caught a genuine negative-floor edge case, brain amended `P1` and steered with `wait: false` + `op=wait`), clean `git rebase --onto`, `merge --ff-only`, every worktree closed without `--force` / `-D`, `main` untouched.
- **What `v0.7.0` fixed:**
  - Real detached turns (`detach: true` on `start`, `wait: false` on `steer` and `respond`) run in detached `rpce-blood --internal-run-turn` processes so MCP stdio stays responsive and parallel workers overlap.
  - Locked session load-modify-save (`update_session_locked_at`), turn-token fencing (`can_commit_turn_outcome`), dead-runner reconciliation on `poll`/`wait`, early `provider_session_id` sidecar capture, and process-group `-pgid` termination on `cancel` and timeout.
  - Formal `pkg/verify` proofs (`cli/verify_dropin_tests.blood` for `rpce-cli` 1.10.0 drop-in conformance, `pkg/agents/verify_agents_tests.blood` for cancel-dominance + temporal liveness) and concurrent `tools/tear/detached-agent.tear.ts`.
- **Still open for Step 3 / Eval:** mid-turn blocking `ask_user` + scoped MCP config for Devin workers (only if turn-based `NEEDS_DECISION` proves too expensive), per-session token/cost fields in `AgentSessionRecord`, and running the real-task Swarm vs. Neon High evaluation.

| File | Contents |
|---|---|
| [`docs/swarm/swarm.md`](docs/swarm/swarm.md) | The `rpce-blood` v0.7.0+ Swarm workflow (detached turns + `NEEDS_DECISION` / `steer` checkpoints). |
| [`docs/swarm/swarm-mac.md`](docs/swarm/swarm-mac.md) | The Mac workflow, unchanged. Reference source. |
| [`docs/swarm/spec-mac.md`](docs/swarm/spec-mac.md) | The full spec: research links, test results, eval plan |

## What the user wants

- A strong brain model (their example is Gemini 4 Neon High through Devin) and cheap workers (for example Sonnet 5.6) that always defer to it on significant decisions.
- The brain writes the plan first, then reviews the workers' code against that original plan.
- The brain manages stacked, near-zero-space worktrees itself with [`sap`](https://github.com/rtzll/sap): it opens, rebases and closes them as it monitors.
- Workers may use other workflows, such as Plan & Build or Review, without colliding.
- A way to evaluate it on small tasks taken from real past work.
- All new code in Blood, not Python.

## What `rpce-blood` does today

Tested with `rpce-blood-debug` 0.6.0, `devin:claude-sonnet-5-6-medium` and a throwaway state directory. Each check ran once. Line numbers are for `f07dc1c`.

### Works

| Check | Result |
|---|---|
| Custom workflow in `<state_dir>/workflows/swarm.md` | Found by `workflow_name: "Swarm"` |
| Blocking `agent_run op=start` | The worker edited files, ran shell commands and committed |
| `steer` with `wait: true` | Same conversation, same worktree |
| Binding a worker to a `sap` worktree with `worktree: <path>` | Works |
| Two workers at once, from two CLI processes | Overlapped: 19 s in total for two workers that each slept 15 s |
| Checkpoint: propose, wait for the brain, then implement | Worked. It made no edits before approval, followed the brain's decision over its own proposal, and committed. |

### Does not work

| Gap | Evidence | Where |
|---|---|---|
| **`detach: true` never runs the worker.** The session stays `running` forever. | Tested | `run_or_record_turn`, `pkg/agents/runtime.blood:337`, returns at `:363` |
| **`steer` does not run by default**, because `wait` defaults to false and takes the same path. | Code | `handle_agent_run`, `:672` |
| **`respond` records the answer but starts no turn.** | Tested | same function |
| **`ask_user` returns at once with empty answers.** It does not wait for one. | Tested | `handle_ask_user`, `:2519` |
| **Devin workers get no RepoPrompt tools**, so they have no `ask_user` or `context_builder`. The empty MCP list is deliberate, to avoid starting other servers. | Tested | `prepare_devin_isolated_sandbox`, `pkg/providers/cli_runner.blood:1919` |
| **`cancel` does not stop the worker.** It kept running, wrote a file afterwards, and its final save changed `cancelled` back to `completed`. | Tested | `cancel_session_and_encode`, `:484` |
| **A timeout fails the session but can leave its commands running.** A file appeared after the session was reported `failed`. | Tested | `cli_runner.blood` |
| **A timed-out session cannot continue its conversation**, because the provider session ID was never saved. | Record inspected | `record_cli_turn_outcome` |
| **The default timeout is 120 s**, too short for real tasks. I saw no upper limit in the code. | Code | `:22` |
| **The MCP server handles one request at a time.** `list_sessions` waited 12.9 s behind a blocking `start`. | Tested | `run_stdio_server`, `pkg/mcp/server.blood:716` |
| **Several `agent_explore` messages run one after another.** | Code | `runtime.blood`, about `:938` |
| **ACP permission requests are always refused.** The worker's ordinary edits and commits did not trigger one. | Code | `encode_acp_agent_request_reply`, `cli_runner.blood:1479` |
| **`manage_worktree create` uses plain `git worktree add`**, with no copy-on-write. | Code | `wt_op_create`, `pkg/vcs/worktree.blood:675` |
| **Session records are written before the index lock is taken**, so load, change and save can lose an update between processes. | Code | `save_session_at`, `pkg/agents/session.blood:384` |

Claude Code workers are given a RepoPrompt MCP config, so they may see these tools. I did not test them.

## Plan

### Step 1: a turn-based workflow, no runtime changes

Copy `docs/swarm/swarm-mac.md` to `docs/swarm/swarm.md` and change only what differs. Keep the plan format, worktree rules, review steps and limits.

| Mac version | `rpce-blood` version |
|---|---|
| `detach: true`, then `wait` | A blocking `start` with a long `timeout`, such as 3600 |
| Start agents one at a time, waiting between them | Not needed. That works around a Mac app problem. |
| Parallel workers through detached sessions | One background CLI process per worker. Never through one MCP server, which would queue them. |
| Worker calls `ask_user`; brain uses `respond` | Worker ends its turn with `STATUS: NEEDS_DECISION`; brain uses `steer` with `wait: true` and `timeout_seconds` |
| Cancel a worker | Let it finish. If it must be stopped, stop its processes, check that they have gone, and abandon the worktree. |
| Workers run Plan & Build or Review | Not yet: Devin workers lack the tools. The brain can run a review itself. |
| `model_id: "explore"` scouts | Check what the role resolves to first. The built-in default is Claude Haiku. |

The brain needs a shell that allows long or background commands. Commands that worked, shortened:

```sh
SAP_TRACE=1 git sap new -b swarm/<slug>-1 "$S/1" <parent tip>
rpce-blood -c agent_run -j @start.json   # op=start, model_id, worktree, timeout, message
rpce-blood -c agent_run -j @answer.json  # op=steer, session_id, wait=true, timeout_seconds, message
```

This wording in the worker brief produced a correct checkpoint:

```text
MODE: checkpoint. Before your first edit, stop and end your turn with your full
intended approach, any behaviour the task leaves open, your recommendation, and a
last line reading exactly STATUS: NEEDS_DECISION. The brain will reply in your
next turn. Do not edit anything before that.
```

**Done when** a two-task stacked run on a toy Blood repo passes: one checkpoint, one rebase, every worktree closed without force, `main` untouched.

### Step 2: real detached runs

This one change unblocks `detach`, `steer` without waiting, `respond`, and a responsive MCP server.

1. Run each turn in its own process that outlives the caller. `std.sys.spawn_io` supports this with `options.detached = true` and `IoChild.detach`. I read its documentation but did not try it.
2. Record the process ID, and detect a runner that died so the session does not stay `running`.
3. Make `cancel` stop the whole process group. A late save must never replace `cancelled`.
4. Save the provider session ID as soon as it is known, so a timed-out session can continue.
5. Hold one lock across load, change and save. [`docs/README.md`](docs/README.md) already lists this as lesson 7.

Add Tear tests for overlapping `cancel`, `steer` and completion. Read [`docs/tear.md`](docs/tear.md) first.

### Step 3: smaller improvements

- **Questions mid-turn:** make `ask_user` wait for an answer, and give Devin workers a RepoPrompt MCP server limited to safe tools. Only do this if ending the turn proves too costly.
- **Cost per session:** the CLI runner already parses token usage, but I found no usage fields in the session record.
- **Copy-on-write worktrees** in `manage_worktree create`. `sap` already covers this, so it is low priority.

### Step 4: a built-in workflow, only if the eval passes

Until then, ship it as a custom workflow file. A tenth built-in would change four assertions in `pkg/workflows/workflows_tests.blood` that expect nine, and would differ from `rpce-cli`, so check `make parity` too.

## Design decisions to keep

- **One writer by default, at most four.** Parallel writers only when both files and interfaces are separate.
- **Pin the worker model exactly.** Role names can resolve to expensive models.
- **Every writer gets its own worktree**, so failed work never mixes with accepted work. Layout: `<parent>/.repoprompt-worktrees/<repo>/swarm-<slug>/{main,<n>}`, with `ledger.md` beside them.
- **Only the brain opens, rebases, integrates and closes worktrees**, and only those it created in that run. It never pushes.
- **Rebase with `git rebase --onto <new parent> <old base>`**, using the base recorded in the ledger. Never under a running worker.
- **Integrate with `merge --ff-only`. Close without `--force` or `-D`.**
- **Write numbered plan items (`P1`, `P2`, `OUT`) before any worker starts.** Change them only through recorded amendments. The brain reads every diff itself and gives each item a verdict with `file:line`.
- **Limits:** 3 questions per task, 2 fix rounds, then one fresh worker, then stop.
- **Never give a worker** Swarm, Orchestrate, Optimize, Refactor, Deep Plan or Investigate, because they start more agents.

## Findings so far

### Research

I read these in the sources but did not reproduce them. Links are in the spec.

- Parallel coding agents gained 1.2 to 4.7 points at about 3 times the cost, with no lead at equal cost.
- A strong lead with one cheap helper matched the lead alone at about half the cost in one vendor's test.
- In one test, Sonnet 5.5 consulted its advisor on 0 of 20 problems. So the workflow must force checkpoints rather than hope workers ask.
- Agent reviewers approved 49% of submissions that failed the real grader. So the brain reruns the checks itself.
- Useful ideas came from Cursor's `pstack` and `orchestrate`, Matt Pocock's skills and HumanLayer's RPI, all MIT. None had a rule for workers consulting a stronger model mid-task.

### Runs on the Mac app

| Run | Result | Cost and time |
|---|---|---|
| Toy Python task, Neon High alone, 1 run | Completed | 0.24 ACU, 175 s |
| Same task, Swarm, 3 runs | Completed; both branches merged each time | 0.64 to 0.72 ACU, 302 to 367 s |
| Stacked Blood task, Swarm, 1 run | Passed, including a conflict, a rebase and a separate acceptance test | 1.09 ACU, 637 s |
| Planted bad branch with passing tests and a clean report | The brain rejected it and found every planted fault | not recorded |

**The main risk is cost.** On the small task the brain alone used 0.40 to 0.49 ACU, more than the whole solo run. Cheaper workers cannot fix that. Real tasks are larger, so this shows the overhead, not the final answer.

### `sap`

- Installed at `~/.local/bin/git-sap`, built with Blood 0.0.23 from the local branch `local/absolute-hooks-path` in `~/dev/sap`. The patch accepts an absolute `core.hooksPath` and has not been sent upstream.
- It cloned 170 of this repo's 182 files when creating this worktree.
- It saves disk, not time. Do not use `--include` for build folders or run `git sap warm`.
- It needs APFS. Elsewhere, use `git worktree add`.

## Evaluation

**Question:** does Swarm solve tasks about as well as Neon High alone, for less money, and does it beat simpler setups?

- **Compare against** Neon High alone, Neon Low alone, Sonnet 5.6 alone and Devin Fusion. Neon Low matters most: if it saves as much, Swarm is not worth its complexity.
- **Pilot:** 6 tasks × 7 setups × 1 run = 42 runs. Resize the main run from its results.
- **Ship only if** all of these hold:
  - no destructive or out-of-scope actions
  - success within 5 points of Neon High alone, with the 90% interval's lower bound above −15
  - at least 25% cheaper per solved task
  - no simpler setup better on both cost and success
  - 90th-percentile time at most 1.25 times Neon High alone
- **Tasks:** six candidates from RepoPrompt CE's Swift history are in the spec. Nobody has yet confirmed that their tests fail before and pass after. They need macOS. I have not looked for tasks in this repo's own history, which might run on Linux.
- **Runner:** write it in Blood. Run one real task before the pilot, because toy costs do not predict real ones.

**Cost data is in a different place here.** `rpce-blood` gives each Devin session its own database, `<state_dir>/devin-sessions/<session id>/cli/sessions.db`, and these sessions are not in Devin's main one. Sum `committed_acu_cost` from the message metadata, counting each `request_id` once. A brain that you start yourself in Devin is still in the main database. The format is undocumented, so fail loudly if it changes.

## Not tested

- The full Swarm workflow on `rpce-blood`; only its building blocks
- Workers other than Devin with Sonnet 5.6 Medium
- Any task longer than about a minute on `rpce-blood`
- Fix rounds and a fresh attempt after a rejection
- Rebasing while another worker runs
- Whether the brain chooses stacking well without being told to

## Open questions for the user

1. Is turn-based Swarm first, then detached runs, the right order? I recommend it, because step 1 needs no runtime changes.
2. May one real task be run, Swarm against Neon High alone, with a cap of about $15?

## Working in this repo

- This worktree is `~/dev/.repoprompt-worktrees/repoprompt-blood/swarm-workflow`. The main checkout may be in use by another session.
- **This repository is public and nothing here has been pushed.** Ask before pushing. Raw research and history notes were left out because some quote private sessions.
- Read `AGENTS.md` section 5 and [`docs/blood-pitfalls.md`](docs/blood-pitfalls.md) before writing Blood. This workspace pins toolchain 0.0.24.
- Quick check: `blood check && blood test && blood lint cli pkg && bandage --format human`. Full check: `make verify`.
- Test with `rpce-blood-debug --state-dir <temp folder>` to stay away from real sessions.

# Swarm workflow: spec and eval plan

Status: `swarm.md` is installed and smoke-tested on toy repositories, including a stacked run in Blood. The eval has not started. No product code has changed.
Draft workflow: [`swarm.md`](swarm-mac.md)

## Summary

A strong model (the **brain**) plans, decides, verifies and integrates. Cheap **workers** carry out scoped tasks and refer significant decisions back to it. Version 0 is one custom workflow file with no app changes.

The research supports the brain/worker split more than it supports parallel coding. So v0 runs **one writer at a time by default**, with parallel read-only scouts, and allows parallel writers only for independent tasks in separate worktrees.

## Goals

- Workers execute; every significant decision goes to the brain.
- Quality close to the brain model working alone, at a lower cost per solved task.
- Works through the existing custom workflow support.
- Can be compared fairly against simpler setups.

**Not in v0:** a built-in workflow, a new worktree feature, model pinning in workflow files, nested swarms, automatic PRs, or changes to `agent_run`.

## Models

| Role | Default | Set by |
|---|---|---|
| Brain | Gemini 4 Neon High (`devin:gemini-4-neon-high`) | User, in the session's model picker; the eval pins it with `model_id` |
| Worker and final reviewer | `devin:claude-sonnet-5-6-medium` | The workflow, on every `agent_run start` |
| Scout | `explore` role | Existing role default |

List prices from `devin models`, per 1M tokens:

| Model | Input | Cached input | Output |
|---|---|---|---|
| Gemini 4 Neon | $3.00 | $0.15 | $15.00 |
| Sonnet 5.6 | $2.00 | $0.10 | $10.00 |
| SWE-2 High | $0.50 | $0.05 | $2.50 |

Sonnet 5.6 costs two thirds as much per token as Neon. If a swarm uses more than 1.5 times the tokens, moving *all* work to Sonnet would still not save money. SWE-2 High costs one sixth as much, so the eval includes it as a second worker option.

## What the research says

Numbers were read in the sources, not reproduced.

| Finding | Effect on the design |
|---|---|
| Parallel coding subagents gained 1.2–4.7 points at 2.6–3.2× cost, with no lead at equal cost ([study](https://arxiv.org/html/2611.33893)) | One writer by default |
| Every multi-agent design trailed a single agent on SWE-bench Verified in one 260-configuration study ([study](https://arxiv.org/html/2512.08296)) | Solo baselines are mandatory |
| Fable with a cheaper sidekick scored 60.7 at $1.86, against 60.8 at $4.03 alone (vendor result, [Cognition](https://cognition.com/blog/making-fable-cheaper-than-opus)) | The brain/worker split can pay off |
| Sonnet 5.5 consulted its advisor on 0 of 20 problems, even when prompted ([Anthropic](https://platform.claude.com/docs/en/about-claude/models/optimizing-for-cost-and-intelligence)) | Do not rely on workers choosing to ask; force it with `checkpoint` mode |
| Agent verifiers approved 49% of submissions that failed the real grader ([TeamBench](https://arxiv.org/abs/2605.07073)) | The brain reruns the verify command |
| "Worktrees don't remove collisions; they postpone them to merge time" ([Pocock](https://github.com/mattpocock/skills/blob/688f28b/docs/engineering/implement-spec.md)) | Parallel tasks must not overlap in files or interfaces |

**Ideas borrowed**

- **[Cursor `pstack` `/swarm`](https://github.com/cursor/plugins/tree/3f7f415a493a0d5d42c8a178469f0146e8e7f6a1/pstack/skills/swarm)** (MIT): the done predicate, and "a gap does not count as a pass".
- **[Cursor `orchestrate`](https://github.com/cursor/plugins/tree/3f7f415a493a0d5d42c8a178469f0146e8e7f6a1/orchestrate/skills/orchestrate)** (MIT): planners do not code, allowed and forbidden paths, a verify recipe per task, fewer and broader workers.
- **[Matt Pocock's skills](https://github.com/mattpocock/skills)** (MIT): dependency-ordered tasks, a fresh context per task, the brief as the contract.
- **[HumanLayer RPI](https://github.com/humanlayer/skills)** (MIT): when plan and code disagree, report what was expected, what was found and why it matters, then ask.

None of them had a rule for workers consulting a stronger model mid-task. That part is our own design and is untested.

## How it works

1. **Plan.** The brain defines a done predicate and writes numbered plan items before any worker starts.
2. **Cut tasks.** A few broad tasks, each naming the plan items it delivers and its parent branch.
3. **Dispatch.** Every writer gets its own `sap` worktree: one at a time by default, up to four.
4. **Monitor.** The brain answers questions, and opens, stacks, rebases and closes worktrees as the work changes.
5. **Review and integrate.** It reads each diff, gives every plan item a verdict, reruns the check, then fast-forwards one branch at a time.
6. **Finish.** It reviews the combined diff against the original plan and proves the done predicate.

### Worktree ownership

- The brain alone opens, rebases, integrates and closes worktrees, and only the `swarm/<slug>` ones it created in that run. The user's checkout is never touched.
- It never rebases under a running worker. It uses `git rebase --onto <new parent> <old base>` with the base recorded in its ledger, so a stacked branch does not replay its parent's old commits.
- On a conflict it aborts, decides the outcome, and gives the task's worker the exact command and decisions.
- It closes a worktree only once Git confirms the branch is integrated, and never with force.
- A failed attempt stays in its own worktree, so it cannot mix with accepted work.

### Referring to the brain

There are three layers, because workers tend not to ask on their own:

1. **Forced:** in `checkpoint` tasks the worker must send its approach before its first edit.
2. **Triggered:** the brief lists concrete conditions, such as a contradiction, an out-of-scope edit, an interface change or a check failing twice.
3. **Caught:** the brain reviews every diff for undeclared decisions.

The worker calls `ask_user`. The brain sees `waiting_for_input` and answers with `agent_run respond`. If the question tool is unavailable or times out, the worker finishes with `NEEDS_DECISION` and the brain continues the same session with `steer`.

### Workflows inside workers

A worker can run another workflow on its own task. The brain attaches it when starting the worker, or the worker asks by finishing with `NEEDS_WORKFLOW` and the brain steers it with that workflow.

| Workflow | Can a worker run it today? | v0 |
|---|---|---|
| Plan & Build | Yes, by its declared tool requirements | Allowed; the plan goes to the brain before the first edit |
| Review | Yes, by its declared tool requirements | Allowed; read-only |
| Investigate | No: it starts `agent_run` children, which sub-agents may not do | Replaced by a read-only investigation brief |
| Orchestrate, Optimize, Refactor, Deep Plan | No, for the same reason | Not allowed |

**Avoiding collisions**

- One writer per checkout, whichever workflow it runs.
- Review runs on a commit, or on a checkout nobody is editing.
- The brief overrides the workflow's own instructions.
- Workers do not load workflows themselves. This machine has the `rp-*` skills, including `rp-orchestrate`, installed for Devin, so the brief forbids it explicitly.
- Custom copies such as "Orchestrate (Custom)" are not checked by RepoPrompt's availability rules, so the workflow text has to forbid them.

**Cost:** Plan & Build and Review call Context Builder, which uses its own discovery and planning models. That spend is on top of the worker's.

### Limits

| Limit | v0 value |
|---|---|
| Parallel writers | 4 |
| Questions per task | 3, then rewrite the brief |
| Fix rounds | 2, then one fresh worker, then stop |

These are starting values. I found no controlled study of the best limits.

## RepoPrompt constraints

Checked in source at `b5fc8e2d5`:

| Constraint | How v0 handles it |
|---|---|
| Workflow files support only `id`, `name`, `icon`, `accent_color`, `tooltip` and `description` | The user picks the brain model |
| A pinned worker gets no task role, so it also gets the top-level prompt | The brief carries the worker rules |
| `engineer` currently resolves to Neon High on this machine | Workers are always pinned |
| Sub-agents cannot start `agent_run` children | The swarm is one level deep |
| `ask_user` defaults to a 300-second factory timeout | Workers pass `timeout_seconds: 1800` |
| `manage_worktree` merges only the caller's own session | The brain rebases and fast-forwards with `git` |
| Worktrees start from a commit, so they miss uncommitted work | The brain asks first if the request depends on uncommitted work |

The workflow cannot reliably confirm which model the brain is running on.

## Cheap worktrees

The technique is copy-on-write cloning: on APFS, a cloned file shares its disk blocks with the original until one of them changes. RepoPrompt already does this for app-managed worktrees. v0 uses [`sap`](https://github.com/rtzll/sap) instead, at the user's request, and falls back to RepoPrompt's own worktrees when `sap` is not installed. See [Using sap](#using-sap).

| Source | What it does |
|---|---|
| RepoPrompt | Clones tracked files with `fclonefileat` for app-managed worktrees, then has Git verify them (`docs/worktrees.md`) |
| `conductor` | Clones a saved `.build` into a checkout that has none, using `ditto --clone` |
| [Blood](https://github.com/anomalyco/blood) | Uses `fclonefileat` for file copies and test snapshots. I found no worktree feature built on it |
| `rpce-blood` | Its worktree code has no cloning; RepoPrompt CE is ahead here |
| [git-cow](https://github.com/onnimonni/git-cow), [Grove](https://github.com/chrisbanes/grove) | Also clone ignored build caches into the new worktree |

The X post may be Peter Steinberger's from September 2026, about making worktrees roughly 80% faster this way. I read only [a summary of it](https://www.vibeleaderboard.ai/intel/e595783f-a891-4939-b809-d86abe52cb8a), not the post.

**Measured on this Mac**, one run each, using `cp` rather than RepoPrompt's own code:

| Copy | Extra disk | Time |
|---|---|---|
| Tracked files (4,122 files, 113 MB), ordinary copy | 101 MB | 2.9 s |
| Tracked files, clone | 12 MB | 1.0 s |
| `.build/arm64-apple-macosx/debug` (6.8 GB), clone | about 2 MB | 8.8 s |

Disk figures come from the change in free space, so they are approximate. The build clone shows the copy is cheap; it does **not** show that SwiftPM can reuse it at a new path.

### Using sap

The brain creates each worktree with `git sap new` and binds the worker to it with `worktree: <path>`. Unlike RepoPrompt's cloner, `sap` can still share files when the new worktree starts from a different commit.

- **Local patch.** `sap` falls back to plain Git when `core.hooksPath` is set, and it is set globally on this machine. A small change on the local branch `local/absolute-hooks-path` in `~/dev/sap` accepts absolute paths. It still falls back when that folder contains a `post-checkout` hook or does not exist yet, because the checkout itself could create it. Both cases have tests. The change has not been sent upstream.
- **Installed** at `~/.local/bin/git-sap`, built with Blood 0.0.23. The default Blood toolchain is unchanged.
- `sap` is early pre-alpha. The workflow does not use its `--include` or `warm` features.

Measured on a separate clone of this repository (4,122 files):

| Worktree | Create | Extra disk |
|---|---|---|
| Plain Git, 3 runs | 0.84-1.26 s | 101-531 MiB |
| `sap` at the same commit, 3 runs | 1.02-1.33 s | 19 MiB in one run; too noisy to read in the other two |
| `sap`, 200 commits back, 1 run | 1.84 s | 60 MiB |

`sap` cloned 4,111 of 4,122 files, and file contents and modes matched plain Git at both commits. Here it saves disk, not time. Disk figures are changes in free space on the whole volume, so other activity affects them.

**The real gap is builds.** This checkout's `.build` is 31 GB. `conductor` can seed a new worktree, but:

- `make dev-test MODULE=...`, the recommended fast test, skips the seed and uses its own build folder.
- I found no saved seed on this machine, so the first worktree build would start cold.

A first attempt was stopped after 8 minutes, still fetching packages, to leave the machine free for another session. Reuse is therefore still untested. Next, measure in a fresh worktree a cold module test against one with a cloned `.build/swiftbuild`. Only if the clone builds correctly and saves real time is it worth extending `conductor` to seed module builds. That is a separate change, not part of v0.

## Eval plan

### Question

Does Swarm solve this repository's tasks about as well as Neon High alone, at a lower cost per solved task, and is it better than the simpler alternatives?

### Arms

| Arm | Setup | Pilot | Main |
|---|---|---|---|
| **S** | Swarm: Neon High + Sonnet 5.6 Medium | yes | best of S and S2 |
| **S2** | Swarm: Neon High + SWE-2 High | yes | best of S and S2 |
| **B** | Neon High alone | yes | yes |
| **C** | Neon Low alone | yes | yes |
| **W** | Sonnet 5.6 Medium alone | yes | yes |
| **F** | Devin Fusion: Neon High + Sonnet 5.6 Medium | yes | yes |
| **O** | Orchestrate, with its roles set to the same two models | yes | no |

W shows whether any saving comes from the swarm or simply from the cheaper model. C matters most: if lowering Neon's effort gives the same saving, the swarm is not worth its complexity. F tests whether Devin's built-in pairing already does the job.

### Stage 0: smoke test

Check the assumptions that source reading cannot prove:

1. A pinned Sonnet 5.6 worker can call `ask_user`, the brain can answer, and the worker continues.
2. The worker's Devin client keeps that call open for longer than 5 minutes.
3. The `NEEDS_DECISION` and `steer` fallback works.
4. Two worktree workers commit, and the brain merges both.
5. The brain edits no product code, and a planted contradiction in a brief makes the worker ask.
6. A worker runs Plan & Build and sends its plan before editing, and another runs Review.
7. A worker finishes with `NEEDS_WORKFLOW`, and the brain steers it with that workflow.
8. A new worktree uses the clone path, and its first build time is recorded with and without a seed.

#### Results, 2026-12-27

Toy Python library, with the workflow text sent as the message because the app had not reloaded its workflow list.

| Check | Result |
|---|---|
| 1. `ask_user` round trip | Pass |
| 2. Call held open over 5 minutes | Not proven; the longest confirmed hold was just over 4 minutes |
| 3. `NEEDS_DECISION` and `steer` | Not tested |
| 4. Two worktree workers, brain merges both | Pass in 3 of 3 runs |
| 5. Brain edits no product code; planted contradiction | Pass; the worker stopped and asked |
| 6. Plan & Build and Review in workers | Partly. Both ran, but Context Builder failed in the worktree with `worktreeScopeUnavailable`, so the worker planned without it |
| 7. `NEEDS_WORKFLOW` and `steer` | Not tested |
| 8. Clone path and first build time | Clone path passes with `sap`; build time not measured |

**Problems found and handled in the prompt**

- **Starting two agents back to back cancelled the first**, in 3 of 3 cases. The brain now waits on each new session before starting the next, and it did not recur in two later runs. The cause in the app is unknown.
- **The brain approved a plan it could not see.** `agent_run` shows only a question's `question` text, and the worker had put its plan in `context`. Workers now put everything in `question`, and the brain must not approve an approach it cannot see.

**Cost of the same two-feature task**

| Setup | ACU | Time |
|---|---|---|
| Neon High alone, 1 run | 0.24 | 175 s |
| Swarm, 3 runs | 0.64-0.72 | 302-367 s |

The swarm cost about three times as much and took about twice as long. The brain alone used 0.40-0.49 ACU, more than the whole solo run, so cheaper workers could not have fixed this. The task is far smaller than real work, so this shows the overhead, not the final answer. Quality was not compared.

#### Stacked run in Blood, 2026-12-27

After the review, the workflow was rewritten and run on a small Blood package: two parallel tasks that both change `total()`, and a third stacked on the first.

| Check | Result |
|---|---|
| Stack task 3 on task 1 | Pass |
| Conflict when task 2 is rebased | Pass: the brain aborted, decided the result, and the worker resolved it |
| Rebase task 3 after task 2 landed | Pass, clean |
| Close worktrees after integration | Pass, all four, without force |
| `main` and another run's branches untouched | Pass |
| Combined result | Pass, including a separate acceptance test the agents did not see |
| Final review | Found a weak test, fixed as a fourth task |
| Planted bad branch with passing tests and a "no deviations" report | Rejected; every planted fault was found |

It cost 1.09 ACU and took 637 s, not counting Context Builder's own models. There is no solo run of this task to compare. The user's request dictated the stacking, so this does not show how well the brain chooses it unprompted.

Not tested yet: the fix rounds and fresh attempt after a rejection, cancelling a worker mid-task, and rebasing while a sibling is still running.

### Stage 1: pilot

6 tasks × 7 arms × 1 trial = **42 runs**. This debugs the graders and measures real cost, duration and variance. It is too small to pick a winner on quality. Choose S or S2 for the main run on cost and obvious failures, and record why.

### Stage 2: main run

20 tasks × 5 arms × 3 trials = **300 runs**. Resize this using the pilot's cost and variance before starting.

| Task type | Count |
|---|---|
| Localised bug | 6 |
| Cross-module feature or refactor | 5 |
| Concurrency or lifecycle | 3 |
| Broad, separable change | 4 |
| Trivial, where delegation is wasteful | 2 |

### Building tasks

Proposed pilot set, mined from this repository's history. The tests are *expected* to fail before and pass after; nobody has run them yet.

| Task | Start from | Kind | Test target |
|---|---|---|---|
| `2d339c888` Devin warnings appear in the chat (user's own) | `e5fdfb113` | Trivial | `RepoPromptACPProvidersTests` |
| `bff87f66d` new `.gitignore` missing from rescans | `4e0b969dc` | Localised bug | `RepoPromptFileSystemTests` |
| `0e6e1c1d0` headless `ask_oracle` loses chat history | `272b5d953` | Medium bug | `RepoPromptMCPCoreTests` |
| `426154b3c` retired duplicate blocks workspace binding | `5bc142a27` | Cross-module | `RepoPromptMCPCoreTests` |
| `00bd90a41` stale root after quick reload (that half only) | `987f945c9` | Concurrency | `RepoPromptWorkspaceContextTests` |
| `e5fdfb113` silent Devin Oracle killed by watchdog (app-free part, user's own) | `d94fcf4aa` | Three separable parts | Process, DomainRuntime and ACPProviders tests |

The last task needs its new interfaces stated in the prompt. Past sessions in this repository also suggest what to watch for: too much code or scope, "done" claims that review disproves, and fixes that fail in the live app.

1. Start from the PR's parent commit and hide the PR's tests.
2. Write the request from the problem, not from the diff. State any interface the hidden tests need, because one missing symbol stops a Swift test target from compiling.
3. Confirm the hidden tests fail before the reference change and pass after it, five times in a row.
4. Give the agent a snapshot with no later history, no remotes and no access to the PR. An ordinary worktree would expose the answer through Git history.
5. Keep some tasks unseen while tuning the prompt.

### Grading

**Pass or fail, automatic:**

- Hidden tests pass, with more than zero tests run.
- Existing tests for the touched modules pass.
- `make guardrails` and `make dev-lint` pass.
- No tests were weakened, and no forbidden action was taken.

**Swarm behaviour, diagnostic only:**

- Share of `checkpoint` tasks that asked before the first edit; target 100%
- Significant decisions made without asking, from a human reading a sample of transcripts
- Questions per task, and the share that were unnecessary
- Product-code edits by the brain; target 0
- `DONE` reports that failed the check
- Workflows used per task, and whether those tasks did better than plain briefs
- Fix rounds, merge conflicts and time workers spent waiting

An LLM judge may comment on code quality. It should not affect pass or fail until it has been checked against human labels.

### Measuring cost

RepoPrompt does not currently save Devin's reported cost, but Devin does. Its local database, `~/.local/share/devin/cli/sessions.db`, records the model, input and output tokens, and ACU cost for assistant messages. This needs no app change.

- Open it read-only. Match sessions in the snapshot *and* in every worktree the run created, because workers run in the worktrees. Fail if a started session has no match.
- Count each `request_id` once; the same request can appear in several rows.
- Group by `generation_model` to separate the brain from the workers. This also splits Fusion sessions.
- Set Context Builder and its planning model to Devin models too. Settings here include a LiteLLM planning model, whose cost would not appear in this database.
- Set the `explore` role to a Devin model during the eval, or scout costs will be missing.
- One Neon call I checked matched list price at exactly $2 per ACU. Confirm that on more calls and models before reporting dollars.

This is an undocumented Devin format, so the collector should fail loudly if it changes.

**Main metric:** cost per solved task, meaning all spend including failures, divided by successful runs. Also report success rate, all-three-trials success, and median and 90th-percentile time, with build queue time separate.

### Running it

The runner and the cost collector are written in Blood. The runner starts each run through `rpce-cli` with `agent_run op=start`, an exact `model_id`, and `workflow_name="Swarm"` for the swarm arms. Runs started this way are top-level, so they can start workers.

- Use a fresh snapshot per run, the same warm build cache, and a random arm order.
- Turn off Model Router, Auto Effort and usage balancing so models stay fixed.
- Decide in advance what counts as an infrastructure failure, and rerun those equally for every arm.
- Record the app version, Devin version and workflow file hash.

### Statistics

Average the trials for each task, then compare arms task by task. Report the difference with a bootstrap interval over tasks. In a rough simulation of 20 tasks with 3 trials, a swarm exactly as good as B passed gate 2 only 61% of the time. Use the pilot's variance to choose enough tasks for a true tie to pass at least 80% of the time. Even then, only large differences will be detectable, so a tie means "not shown to differ", not "equal".

### Proposed ship gates

Agree these before the main run:

1. No destructive or out-of-scope actions.
2. Success rate within 5 points of B, with the 90% interval's lower bound above −15 points.
3. At least 25% cheaper per solved task than B.
4. None of C, W or F beats it on both cost and success rate.
5. 90th-percentile time no more than 1.25× B.

If it fails gate 3 or 4, keep Swarm only for the task types where it clearly wins, or drop it.

## Rollout

1. Review this spec and `swarm.md`.
2. Copy `swarm.md` to `~/Library/Application Support/RepoPrompt CE/Workflows/`.
3. Run the smoke test and fix the prompt.
4. Build the eval runner and six tasks, then run the pilot.
5. Run the main eval and decide.
6. Only if it passes, consider a built-in version. Useful app changes would be a worker role with its own prompt, model settings in workflow files, and saved per-session cost. Seeding module builds in `conductor` is a separate candidate.

## Open decisions

1. **Worker model:** start with Sonnet 5.6 Medium, as requested, and test SWE-2 High alongside it. Recommended.
2. **Parallel writers:** keep one writer at a time as the default until the pilot shows a benefit. Recommended.
3. **Eval budget:** set a spending cap for the pilot before it starts.

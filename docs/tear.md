# Tear tests

[Tear](https://github.com/anomalyco/tear) runs random sequences of actions against a real program, including actions that overlap. When something breaks it shrinks the sequence and prints a token that replays it. Here it drives the built `./rpce-blood`.

## Run them

You need Bun, and `make build` first. **The tests use whatever `./rpce-blood` is on disk**, so an old binary gives you an old answer.

```sh
make build
cd tools/tear
bun install
bunx tear test concurrent-workspace.tear.ts --runs 25
bunx tear test mcp-protocol.tear.ts --runs 25
```

Run from `tools/tear`, where the package is installed. If the launcher complains about Node, use `bunx --bun tear`. Both suites finish in a few seconds.

| Suite | What it does | Rules it checks |
| :--- | :--- | :--- |
| `concurrent-workspace.tear.ts` | Up to three CLI processes at once on one state directory | `valid-store-json`, `no-escape-file`, `tabs-preserved`, `zero-crashes` |
| `mcp-protocol.tear.ts` | One long-lived MCP server, ten kinds of request | `server-alive`, `valid-jsonrpc-replies`, `protocol-codes-exact`, `tool-count-32` |

## The race it found

One process set the selection while another created a tab. Both exited 0 and reported success, but the new tab was gone:

```
1. [select_set {"files":["pkg/core/lib.blood"]} | create_tab {"name":"tear-tab-0-a"}]
   tabs-preserved: created tabs missing from store.json
```

- With `--concurrency 1` it passed 6 of 6 runs. With `--concurrency 2` it failed on the third (**reported**). That pointed straight at a race.
- The cause was one code path that loaded and saved the store without the lock.
- The fix was `manage_selection_at`, which holds the lock for the whole operation.
- After the fix the same token passed with `--twice` (**reported**), and 12 of 12 new runs passed when I ran them.

The Blood tests could not have found this. They run one action at a time, in one process, on an in-memory file system.

## Replay a failure

```sh
bunx tear test concurrent-workspace.tear.ts --test concurrent-workspace --replay <token> --twice
```

`--twice` runs it two times and compares them, which shows whether the failure is repeatable. Tear controls the choice of actions, but not how the operating system schedules separate processes. One passing replay of a race is therefore weak evidence, so follow it with a larger `--runs`.

## Write a new one

1. Start small: one program, two to four actions, one or two rules, about ten steps.
2. Give each trial a new state directory and create the initial state in `open`.
3. Start real processes in `round` with `Promise.all`, so that they truly overlap.
4. Check facts you can observe, such as "a tab reported as created is in the file". Do not rebuild the program's logic in the test.
5. Replace random ids in output with a placeholder, or replays will never match.
6. Add `cover` for each action, so that a run that never reaches an action fails.
7. **Show that it can fail.** `mcp-protocol.tear.ts` has a planted bug: `--plant-bug` must fail on `protocol-codes-exact`. The bug is planted in the test's reply reader, so it proves that the check works, not that the server was broken.
8. Keep any token that found a real bug and replay it after the fix.

## Limits

- Tear samples. Passing runs are evidence, not proof.
- `concurrent-workspace` checks store JSON validity, zero crashes/non-zero exits, path-escape rejection, and tab preservation under 3-way concurrency, while OS-level `flock` (`rp_core.acquire_exclusive_lock`) serializes workspace, settings, oracle, and agent index writes.
- Both suites (`bun run test:all` + `mcp-protocol --plant-bug`) run automatically in `.github/workflows/ci.yml` and via `make tear`.

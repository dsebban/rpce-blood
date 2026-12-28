# Testing and verification in Blood

## Pick the cheapest test that can fail for your risk

| Risk | Use |
| :--- | :--- |
| One known input and output | A plain `test` |
| A rule that holds for every input | `verify.property` |
| A fast version must match a simple one | `verify.compare` |
| States and the actions between them | `verify.Model` with `explore` |
| Real code drifting from that model | `conform` or `refine` |
| Overlapping processes, or the built binary | [Tear](tear.md) |
| Behavior differing from the original | A live comparison (`tools/bench/verify_parity.py`) |
| The shipped binary does not start or answer | `tools/ci/smoke.sh` |

[verify-starter.md](verify-starter.md) has a small package that shows most of these.

## Commands

```sh
export PATH="$HOME/.blood/bin:$PATH"
blood check pkg/fs                          # while editing
blood test pkg/fs/fs_tests.blood -k confine # one file, by name
make verify                                 # before you finish: check, lint, test, bandage, build, smoke
```

`make verify` needs bandage. Run `make install-bandage` once, or pass `BANDAGE=/path/to/bandage`.

Blood caches test verdicts. A full uncached run took 66 seconds and a repeat took 16. Set `BLOOD_NO_VERDICT_CACHE=1` to force a full run.

## Swap the outside world with layers

Code that declares `needs` can run against test versions:

```blood
test "credentials come from the environment first" {
    provide { std.sys.Env.Test, std.sys.MemFs } {
        std.sys.Env.Test.set("REPOPROMPT_STATE_DIR", "/state/rp")
        assert credentials_file_path() == "/state/rp/credentials.json"
    }
}
```

| Real thing | Test layer |
| :--- | :--- |
| Files | `std.sys.MemFs`, or a real `std.r#test.TempDir` |
| Environment variables | `std.sys.Env.Test` |
| Time and randomness | `std.sys.Clock.Fixed`, `Clock.Test`, `std.sys.Random.Fixed` |
| Child processes | `std.sys.Process.Test` |
| HTTP | `http.Client.Stub(http.ClientStubConfig.empty())` with `http.ClientStubCtrl.on_post(...)` |
| Output | `std.sys.Stdio.Capture`, and `Stdio.BrokenPipe` for a client that went away |
| Parallel tasks | `std.tasks.Tasks.Deterministic` |

Use `MemFs` for logic. Use `TempDir` for symlinks, permissions, `.gitignore` walking and running scripts, because those depend on the real file system.

## Property and comparison tests

`pkg/fs/verify_fs_tests.blood` checks path confinement, glob matching and edits with generated inputs.

- **Generate nasty inputs on purpose:** `..`, near-miss prefixes, empty strings, CRLF.
- **Keep inputs small.** Short strings over a few letters collide often, and collisions find bugs.
- **Write the reference to be obviously right, not fast.** The glob matcher is compared with a simple recursive version.
- **Fix the seed** so that CI is repeatable. A failure prints a `bt1_` replay token and a shrunk input.

## Models

A model is a small state machine: initial states, actions, one `step`, and a `check` for broken rules. `explore` visits every reachable state. This repo has five state-machine models (plus `rp_fs` and `rp_oracle` property/comparison proofs):

| Model | Size | Checks |
| :--- | :--- | :--- |
| Workspaces, tabs, selection, export (`pkg/context/verify_models_tests.blood`) | 872 states | A tab is always active, removed folders leave no selection, export never leaks outside files |
| MCP protocol, both eras (`pkg/mcp/verify_protocol_tests.blood`) | 50 states, 550 edges | Unsupported versions, null ids and batches are rejected |
| Settings CAS & unknown fields (`pkg/settings/verify_settings_tests.blood`) | >40 states | Stale SHA-256 writes rejected with `conflict`, monotonic revision, unknown fields preserved |
| Managed skills lifecycle (`pkg/workflows/verify_workflows_tests.blood`) | 10 states | Unmanaged skills never overwritten (`force=false` / `update` / `uninstall`), legacy flat files cleaned |
| Agent session tree & cleanup (`pkg/agents/verify_agents_tests.blood`) | >20 states | `reparent` never creates cycles, `cleanup_sessions` never deletes active or non-MCP sessions |

Always do all three steps:

1. **Prove it.** `assert_proved()`, and assert the state count so that a model that shrinks to nothing fails.
2. **Break it.** Add a `bug` field and check with `verify.assert_all_break` that each bug is caught by the rule you expect. This shows that the rules are not empty.
3. **Connect it.** Implement `verify.Sut` over the real functions and run `conform`. Without this step you have only proved a drawing.

### What to know about conformance

- `conform` replays from the start for each path. `refine` saves and restores snapshots, which suits bigger models.
- `conform` needs `verify.Named` on the model as well as `verify.Model`. Without it you get an unhelpful `trait_impl` refusal.
- `refine` gives up with `Unknown` after 64 concrete versions of one model state. Sort lists whose order does not matter before saving the snapshot.
- **Keep decisions out of the adapter.** If the adapter refuses an action itself, that refusal was never tested in the real code. Only bound artificial state-space caps (`max_tabs`, `max_rev`) in the adapter; delegate domain refusals and idempotence to the production entry points.
- **Call the function that production calls.** The workspace adapter calls the real locked `manage_selection_at`, `manage_workspaces_at`, and `workspace_context_at` entry points directly.
- A proof covers the model's states with one action at a time. It says nothing about overlapping processes.

## Other `blood test` modes

Linux `x86_64` CI checks the literal scanner against its line-by-line reference under AddressSanitizer and compares parallel search with sequential search under ThreadSanitizer. Blood `0.0.24` needs the compiler-rt package matching Clang (`libclang-rt-dev` on Ubuntu). To reproduce:

```sh
blood test pkg/fs/verify_fs_tests.blood -k 'seek-first literal scan' --asan
blood test pkg/fs/fs_tests.blood -k 'work-stealing batches' --tsan
```

Both focused checks also passed locally on macOS 27.2 arm64 with Blood `0.0.24` and Apple Clang 21. This covers the two search tests only. The full sanitizer suite was not rerun on macOS.

Historical macOS arm64 results with Blood `0.0.22` (227 tests passed in the default mode):

| Mode | Result |
| :--- | :--- |
| `--release` | 226 passed, 1 refused, 27 s |
| `--ubsan` | 226 passed, 1 refused, 36 s |
| `--release --guard` | 225 passed, 1 refused, 1 timed out (the full `refine` test, at the 60 s limit) |
| `--asan` | Unusable here: tests time out at 60 s, even in a six-test package |
| `--tsan` | Unusable here: every test crashes with signal 11, even in a six-test package |

- The refused test uses simulated tasks, which only run with `--engine vm`. It passes there. Run it separately.
- The macOS `--asan` and `--tsan` failures also occurred in the starter package.
- For more seeds, write `test "name" (seed: u64, mut t: std.Tape)`, then run `--seeds 500 --engine vm` or `--fuzz 30s`. A tape test without the `seed` parameter is refused.

`--release` is worth adding to CI because it tests optimized code, which is what ships.

## Features this port did not use

- `verify`'s `linearizable`, for concurrent histories. It suits the store lock.
- `verify`'s `liveness`, for "this eventually finishes". It suits agent and oracle sessions.
- `requires` and `ensures` contracts on functions.
- `@budget`, to fail a test when a hot path starts allocating.

## Bandage

`make bandage` finds dead code, dependency cycles, broken layer rules, duplication and complex functions. The layer rules are the most useful part during a port, because they stop shortcuts between packages. Errors fail the build. The current 65 complexity and duplication warnings do not.

`bandage` subcommands take one path. Passing two gives "unexpected argument".

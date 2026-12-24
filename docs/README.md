# Porting to Blood: what we learned

These documents record what we learned rewriting RepoPrompt CE (Swift, macOS) as `rpce-blood` (pure Blood, Linux and macOS). Use them to port another project to Blood, or to work on this one.

| Document | Read it when you are |
| :--- | :--- |
| [porting-playbook.md](porting-playbook.md) | Planning a port: order of work, parity, splitting work between agents, reviews |
| [blood-pitfalls.md](blood-pitfalls.md) | Writing Blood and hitting a compiler refusal or a design trap |
| [testing.md](testing.md) | Choosing a kind of test, or using `verify`, test layers and `blood test` modes |
| [verify-starter.md](verify-starter.md) | Starting your first model, conformance and property tests (complete, runnable package) |
| [tear.md](tear.md) | Testing the built binary for races and protocol errors |
| [ci-cd.md](ci-cd.md) | Setting up or changing CI, releases and Docker images |
| [performance.md](performance.md) | Profiling, cutting memory, and benchmarking against the original |
| [mipmux-coverage.md](mipmux-coverage.md) | Mapping upstream `w-winter/mipmux` tests and contracts to `rpce-blood` |
| [known-gaps.md](known-gaps.md) | Looking for what is still wrong or unproven in this repo |

## The ten lessons that matter most

1. **Write the spec from the original source before writing Blood.** Then compare the two programs live. Tests you write from memory only check your memory.
2. **Look up every API with `blood show` or `blood guide`.** Guessed names were one of the most common causes of refused builds.
3. **Design ownership and `needs` into function signatures early.** Most other refusals came from these two.
4. **Put all effects behind `needs`.** Tests can then swap in memory files, fixed clocks and stub HTTP without mocks.
5. **Prove the model, break the model, then run the real code against it.** A model that never fails and never touches real code proves little.
6. **Test the real binary with overlapping processes.** Every unit and model test passed while two processes could silently lose each other's writes. Tear found it.
7. **Hold one lock across load, change and save.** An atomic file write does not prevent lost updates.
8. **Profile before optimizing.** The big wins came from not doing work, not from faster loops.
9. **Pin versions and checksums, and run every CI path once.** Steps that only run on pull requests or tags can stay broken unnoticed.
10. **Give each parallel agent its own files and its own `--db`.**

## Where this comes from

- The main porting session and its worker reports, 23 to 24 December 2026.
- The source at commit `50cdf7d`, with Blood 0.0.22, bandage 0.1.0 and Tear 0.4.0.
- Commands re-run while writing these documents, on macOS arm64. Results that were only reported by the porting session are marked **reported**.

Blood changes quickly. If a document disagrees with `blood guide` or the compiler, trust the compiler and fix the document.

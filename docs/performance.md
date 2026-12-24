# Performance

All numbers here are **reported** by the porting session, on one Mac, against a 4,122-file repository. I did not repeat them.

## Results

| Work | Before | Latest | Swift original |
| :--- | ---: | ---: | ---: |
| Structure of one file | 3,510 ms, 207 MiB | 2.3 ms, 4.2 MiB | 90 ms, but it returns only a stub |
| Full file tree | 216 ms | 42 ms | 83 ms |
| Set a selection | 1,952 ms | 563 ms | 2.7 ms, but it does less work |
| Seven-tool session | 4,434 ms | 2,346 ms, 26.8 MiB | 7,218 ms, 365 MiB |

"Before" is the earliest figure recorded for each row, so the rows do not all start from the same version.

## How to find the problem

```sh
blood profile --bin ./rpce-blood --alloc --limit 15 -- -c file_search -j '{"pattern":"state_root_dir"}'
/usr/bin/time -l ./rpce-blood -c get_file_tree -j '{}'   # peak memory on macOS
make bench                                               # benchmarks in cli/bench.blood
./tools/bench/compare_rpce.sh                            # against rpce-cli
```

Use a large repository. The problems below were invisible on a small one.

## What helped, biggest first

1. **Do only the work that was asked for.** Asking for one file's structure used to parse all 4,122. Now it reads that file, and scans others only when their relationships are needed.
2. **Reject files early.** Search the raw bytes for the pattern before splitting a file into lines.
3. **Work in small batches.** `std.tasks.par_map` over everything keeps every result in memory. Batches of 16 files cut the peak.
4. **Stop allocating per line.** One function that removed comments made 1.7 million allocations. Reuse one buffer, and skip lines that have no comments or strings.
5. **Change trees in place.** Cloning a subtree on each insert makes building it quadratic.
6. **Skip `stat` calls** until something needs the size or time.
7. **Use Blood's own packages.** `walk` replaced a hand-written directory walker, and `cache.Lru` replaced ad hoc caching.
8. **SIMD last.** `std.bytes.find_byte` already uses it. Only newline counting needed hand-written `std.simd`.

## Hidden copies

- `v.get(i)`, `map.get(k)` and `vec.slice(a, b)` copy. Prefer `v[i]`, `get_view` and `view_of()[a..b]`.
- Taking `view str` avoids copies in helpers, but you cannot return a view into a buffer that you are also changing. Returning a `bool` and letting the caller read its own buffer solved this in `extract.blood`.
- Run `blood guide perf` for the full list.

## LLM prompt caching

Providers reuse work only when the start of the prompt is byte-for-byte identical.

- Put shared repository context first, and the question and mode-specific instructions last.
- Sort files and code maps, so that the same selection always gives the same text.
- Keep the system prompt the same in every mode.
- Send one request first to fill the cache, then the parallel ones.

With this order, later calls read 99% of their input from the cache (**reported**).

## Benchmark honestly

- Compare the same work. Setting a selection is slower here than in the original (563 ms against 2.7 ms) because the original does not compute related files in headless mode.
- **Check that both programs finished.** The original first appeared to take 640 ms. It had stopped early because its input closed. Keeping the input open gave the real figure of about 7 seconds.
- Record peak memory together with time.
- Alternate the two programs, and use several runs with a warm-up.
- Re-run the tests after each optimization. A fast wrong answer is easy to produce.

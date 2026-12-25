# Performance

All numbers here are **reported** by the porting session, on one Mac, against a 4,122-file repository. I did not repeat them.

## Results (Apple M2 Pro, 4,122-file Swift repository)

| Workload | `v0.3.0` (`origin/main`) | Current (`--lto full --opt 3`) | Swift `rpce-cli` (`1.10.0`) | Notes |
| :--- | ---: | ---: | ---: | :--- |
| Cold MCP handshake (`initialize` + `tools/list`) | 4.5 ms | **4.26 ms** (2.5 MiB) | 173.2 ms | **40.7x faster** (1 dylib vs 34) |
| Warm `get_file_tree(full)` (MCP stdio) | 42 ms | **20.52 ms** | 63.14 ms | **3.08x faster**; index-based `TreeNode` rendering |
| `get_code_structure` (1 file / 37 files) | 2.3 ms | **0.96 ms / 24.8 ms** | 2.97 ms / 222.9 ms | **3.1x / 9.0x faster** + native `.blood` grammar |
| `manage_selection` (2 files + 56 1-hop codemaps) | 724.6 ms | **68.0 ms** warm (605 ms cold) | 2.7 ms *(no codemaps)* | **10.7x faster** via stat-validated negative filter |
| `workspace_context` (full snapshot + token breakdown) | 775.4 ms | **70.5 ms** CLI / **47.5 ms** MCP | 3.1 ms *(stub only)* | **11.0x faster**; computes real tree + codemap tokens |
| `context_builder` (`clarify`, plan, 4.1k files) | 2,178.3 ms (416 MiB alloc) | **842.0 ms** (78.1 MiB alloc) | N/A | **2.59x faster**, **5.3x fewer allocated bytes** |
| `context_builder` (`clarify`, generic git review) | 2,312.7 ms | **239.5 ms** (23.7 MiB RSS) | N/A | **9.66x faster**; single-walk + zero-open metadata fast path |
| `file_search` literal (`DirectHeadlessRuntime`) | 788 ms | **788.8 ms** | 6,036.8 ms | **7.65x faster**; whole-buffer seek-first + `u8x32` SIMD |
| Seven-tool MCP session peak RSS | 26.8 MiB | **26.16 MiB** | 363.52 MiB | **13.9x lower RSS**, **25.3x smaller binary** (`5.93 MiB`) |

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
2. **Reject files early for literal searches.** Check the raw bytes before walking lines. Run regexes per line: a whole-file check can miss an anchored match in the middle of a file.
3. **Work in small batches.** `std.tasks.par_map` over everything keeps every result in memory. Batches of 16 files cut the peak.
4. **Stop allocating per line.** One function that removed comments made 1.7 million allocations. Reuse one buffer, and skip lines that have no comments or strings.
5. **Change trees in place.** Cloning a subtree on each insert makes building it quadratic.
6. **Skip `stat` calls** until something needs the size or time.
7. **Use Blood's own packages.** `walk` replaced a hand-written directory walker, and `cache.Lru` replaced ad hoc caching.
8. **SIMD last.** `std.bytes.find_byte` already uses it. Only newline counting needed hand-written `std.simd`.

## Wave-2 architecture wins (stat-validated negative-filter index, seek-first search, single-walk builder)

1. **`bgrep`-style stat-validated persistent negative-filter codemap index (`pkg/codemap/index.blood`, `pkg/codemap/graph.blood`):**
   - On macOS/Linux VFS caches, `lstat` across 4,100 files takes **~4 ms** across 8 worker threads, whereas `open() + close()` takes **~790 ms**.
   - `<state_dir>/_codemap_cache/<xxh64(root)>.idx` (`RPCM0002` magic + `xxh64` integrity footer) stores `(dev, inode, size, mtime_ns, ctime_ns)` + two 1024-bit 3-hash Bloom filters (`decl_bloom` for exported declarations, `ident_bloom` for referenced identifiers) + a 2s filesystem-probe racy-timestamp guard.
   - **Prove-absence-only invariant:** the index is consulted *only* to prove that an unchanged file contains none of the target symbols; every candidate hit is opened and parsed from disk identically to uncached execution, guaranteeing **zero false negatives** and **100% output equivalence** (`verify.property` proven across warm, mutated, racy-mtime, truncated, and bit-flipped indices).
   - Paired with a bucketed SIMD `IdentNeedleSet` (`std.bytes.ByteSet` + `byte_to_bucket: [i32; 256]`, cutting `contains_any_ident` CPU instructions **4.03x** from `8.96B` to `2.22B`), warm `manage_selection` dropped **`10.7x`** (`724.6 ms -> 68.0 ms`) and `workspace_context` dropped **`11.0x`** (`775.4 ms -> 70.5 ms`).
2. **Whole-buffer seek-first literal search + `u8x32` SIMD newline counting (`pkg/fs/search.blood`):**
   - Instead of splitting every file into lines, literal `file_search` jumps directly from match to match via `std.bytes.find` / `find_bytes_ascii_fold` and counts skipped newlines between hits with `u8x32` SIMD (`verify.compare` proven byte-identical to per-line reference search across CRLF, multi-hit lines, overlapping needles, and non-ASCII UTF-8).
3. **Single-walk `context_builder` & index-based `TreeNode` rendering (`pkg/oracle/builder.blood`, `pkg/context/tree.blood`, `pkg/context/packaging.blood`):**
   - `context_builder` walks workspace roots **once** (`walk_builder_roots`) and threads `walked_by_root` + precomputed `auto_codemaps` through candidate ranking, tree rendering (`build_file_tree_text_with_walked`), and prompt packaging (`package_context_with_walked`), eliminating 3 redundant full-repo directory walks and dropping heap allocations **5.3x** (`416.2 MiB -> 78.1 MiB`).
   - Tree construction inserts relative paths by byte-slice ranges (`0` `split("/")` allocations) and renders via precomputed `vis_idx` / `emit_idx` index scratch buffers (`0` recursive `TreeNode` clones).

## Pulse-style bounded path search & bdiff-style multi-hunk edit previews

Neither project is a runtime dependency. Both patterns are now implemented directly in pure Blood and measured on Apple Silicon (`macOS arm64`, release `--lto thin --opt 3`, alternating runs with warm-up):

- **Bounded 4-tier path search (`pkg/fs/search.blood`, `pkg/fs/walk.blood`, `pkg/settings/catalog.blood` — inspired by [Pulse’s finder](https://github.com/moKshagna-p/pulse/blob/a5dac653be5ff1212d3284c565d5969c079d69c0/examples/finder/search.blood)):**
  - `CompiledPathQuery` precomputes a 256-bit ASCII case-folded byte presence mask (`[u64; 4]`) and classifies basename vs directory matches in a single zero-allocation byte pass (`classify_path_match`).
  - `PathTierBuckets` keeps at most `max_results` strings total across all 4 tiers (`exact -> prefix -> substring -> dir/other`) with cross-tier dominance pruning, while counting every hit (`total_path_matches`), preserving walk order within each tier, and letting a Tier-0 exact match in the last root beat an early substring in root 0 (`verify.compare` proven over 500 multi-root trials).
  - Combined with lean `walk_rel_paths`, zero-alloc `is_always_ignored_path`, and table-free `setting_catalog` lookups, a broad multi-root `file_search` (`pattern: "e"`, `mode: "path"`, `max_results: 50` across 4,220 files in 2 roots) dropped from **`32.59 ms` / `52.4K` allocs (`7.7 MiB` allocated, `7.3 MiB` RSS)** to **`21.73 ms` / `33.0K` allocs (`4.1 MiB` allocated, `5.6 MiB` RSS)** — **1.50x faster**, **47% fewer bytes allocated**, with byte-identical output and counts.
- **Anchor-split multi-hunk unified diff preview (`pkg/fs/edit.blood` — inspired by [bdiff’s bounded search](https://github.com/smrdotgg/bdiff/blob/a35ba6411176fdb8971d5417601c2a290fe88832/src/direct.blood)):**
  - Trims exact `LineSpan` prefix/suffix (preserving `\r\n`, `\n`, and `\ No newline at end of file`), aligns small sub-gaps (`<= 64` lines) exactly, and splits larger spans at unique, non-periodic rolling-hash anchor runs (`>= 7` unchanged lines = `2 * context + 1`) chained monotonically, falling back cleanly to one hunk when repeated lines make anchors ambiguous.
  - Editing lines `10` and `10,000` of a `10,004`-line file shrank the `apply_edits` response from **`1,417,380` bytes (`1.42 MiB`, `11.02 ms`, `10.0 MiB` RSS)** to **`1,535` bytes (`9.43 ms`, `8.7 MiB` RSS)** — a **923.4x smaller diff payload** (`2` compact hunks instead of printing 9,990 unchanged lines twice), verified byte-for-byte with `verify.property` and `git apply` forward + `-R` reverse!
  - Nearby edits (`lines 5,000 & 5,004`, `gap = 3 <= 6`) merge into a single compact hunk (`1,320` bytes, `6.98 ms` vs `7.79 ms`).

## Release build flags

`release.yml` and `make build` use `--lto full --opt 3`. CI and `make build-debug` keep `--lto thin`, which keeps the loop short. `make build-pgo` builds with `--pgo generate`, trains on `tools/ci/smoke.sh`, merges with `llvm-profdata` (`LLVM_PROFDATA` overrides it) and rebuilds with `--pgo use`.

Measured on one `macOS arm64` machine: thin 6.6 MB, full 6.1 MB, full + PGO 6.3 MB. Run times were too noisy to show a speed difference, so none is claimed. The smoke training is narrow: the compiler reports about 1,600 live functions unprofiled.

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

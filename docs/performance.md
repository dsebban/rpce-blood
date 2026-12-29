# Performance

Current figures for every MCP tool operation are in the [README](../README.md#benchmarks). This page keeps before-and-after measurements and what we learned from them.

## Linux: wide trees and multi-term queries improved most

These are end-to-end timings for `3b976b0` and `0.10.0` on one Linux x86_64 host (4 vCPUs, Blood `0.0.24`, `--lto full --opt 3`). The new Linux build also disables packed relocations for [glibc compatibility](ci-cd.md#linux-tarball-compatibility). Each cell gives the **median in milliseconds (min to max)** for ten alternating runs per build after one warm-up. CLI includes process startup and `/usr/bin/time`. MCP measures a request and reply on an initialized stdio server.

| Workload | CLI before | CLI after | MCP before | MCP after |
| :--- | ---: | ---: | ---: | ---: |
| `file_search`, ignore case, count `eRRor` | 51.3 (47.7–71.4) | 33.9 (30.3–41.9) | 41.7 (39.8–47.7) | 23.6 (22.4–31.3) |
| `context_builder`, short query | 184.3 (179.6–226.3) | 117.0 (113.4–145.3) | 179.2 (171.0–191.7) | 111.1 (104.0–123.2) |
| Same query, CodeMaps disabled | 191.8 (169.2–207.4) | 49.3 (45.9–68.9) | 159.8 (155.5–174.3) | 41.7 (39.0–55.0) |
| `context_builder`, long query | 386.9 (373.0–412.6) | 208.5 (204.0–221.9) | 413.0 (375.0–477.6) | 222.8 (196.4–253.4) |
| `context_builder`, `WorkspaceRoot` only | 135.1 (126.1–164.3) | 125.8 (121.4–136.0) | 120.3 (115.7–135.1) | 122.0 (108.5–129.8) |
| Full tree, actual checkout | 20.0 (19.5–22.6) | 18.3 (17.7–20.2) | 16.7 (16.6–24.0) | 15.6 (15.3–18.7) |
| Full tree, 12,000 sibling files | 247.1 (243.1–267.2) | 16.6 (15.6–25.6) | 240.6 (237.6–292.2) | 14.0 (12.7–17.6) |
| Full tree, 5,000 sibling directories | 213.6 (210.4–226.0) | 54.8 (52.8–61.8) | 216.9 (208.6–231.0) | 48.7 (47.9–49.8) |

The checkout was [RepoPrompt CE at `d0d00cfa`](https://github.com/repoprompt/repoprompt-ce/tree/d0d00cfa5df08fe0afd0c65f0f1a590e90d3371d), with 4,014 files scanned. The last two rows are synthetic stress cases, with one `src.swift` per directory in the last row. The single-term query and the actual checkout's tree had overlapping ranges. Don't extrapolate the wide-tree results to typical repositories.

The builder ran local heuristic discovery in `clarify` mode, without provider latency. The short query was `Trace WorkspaceRoot selection tokens file tree filters and context discovery`. The long query appended `project settings pattern overview isolation import owner generics schema compilation initialization diagnostics`. Both builds used separate state directories seeded with the same workspace IDs. Across 15 workloads on each transport, all 300 measured pairs returned identical CLI output or MCP tool text. The harness also verified the exported context packs against their references.

- The old builder spent about 74% of sampled user CPU in two byte-search routines on the long query. It now scores exact symbols first, then folds each worker's buffer once for all keywords. Disabled CodeMaps skip discovery entirely. Peak MCP RSS with CodeMaps disabled fell from 34.0 to 15.1 MiB.
- Literal search tests two bytes at a time across 32 candidate positions and verifies each surviving match. The `eRRor` case still counted 31,320 matching lines across 1,890 files.
- The tree builder uses the walkers' grouped paths to avoid scanning every sibling on insertion. The walker indexes directory names until it sorts the final output. Peak CLI RSS on the sibling-directory case rose from 14.0 to 14.6 MiB. A separate six-file `manage_selection` case also used more peak MCP memory (22.0 to 25.6 MiB).

## Historical results (Apple M2 Pro, 4,122-file Swift repository)

The porting session reported the Mac measurements below. They used a different checkout and were not repeated in the Linux comparison.

| Workload | `v0.3.0` | Porting build (`--lto full --opt 3`) | Swift `rpce-cli` (`1.10.0`) | Notes |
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

## Historical results (live model, prompt cache)

Measured on an earlier release (Blood `0.0.22`) with `litellm-claude-sonnet-5-6` and not repeated since, because they need live provider calls. **Reported.**

Verified via proxy replay forensics across sequential (`chat -> plan -> review`), 4x concurrent `context_builder` (`new_tab: true`), and end-to-end 4-step subagent coding workflows:

| Workload (`litellm-claude-sonnet-5-6`) | `rpce-blood` | `rpce-cli` (`--backend app`) | Key Takeaway |
| :--- | :--- | :--- | :--- |
| **`chat -> plan -> review` KV Cache Reuse** | `0%` -> **`99.8%` (`60,413` read)** -> **`77.8%` (`60,413` read)** | `0%` -> `0%` -> `0%` (`189,774` cache-write tokens) | 3-block `cache_control` reuses `<workspace_context>` even in `review` mode! |
| **4x Concurrent `context_builder` Tasks (same repo)** | **20.1s wall** (`13.0 MiB` RSS/worker, 5/5 tabs preserved) | **24.3s wall** (`363 MiB` App + CLI) | Lockfile-serialized store + parallel autonomous discovery |
| **3x Concurrent Tasks on Shared `context_pack_ref`** | **`99%` KV cache hit (`249,788 / 249,903` tokens)** across `plan` + `question` + `review` (`9.2 MiB` RSS) | Unsupported (`context_pack_ref` unavailable in app mode) | Zero redundant prompt tokenization across parallel subagents |
| **4-Step Subagent Pipeline (`search` + `structure` + `builder` + `plan`)** | **40.4s** (`10.4 MiB` peak RSS, `.blood` CodeMaps + `99%` cache hit on Step 4) | **69.8s** (`304.0 MiB` combined RSS, `.blood` unsupported) | **1.73x faster**, **29.2x less memory** |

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
8. **SIMD last.** `std.bytes.find_byte` already uses it. Profile before adding specialized loops for newline counting or ASCII folding.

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

#!/usr/bin/env python3
"""
End-to-end Deep Swarm hill-climb benchmark:
  Stage 1: 50 parallel `fxBlood:claude-haiku-5-5` web explorers (`exa-cli`) -> workspace markdown cards
  Stage 2: Deterministic index + attention-ordered dedup -> `swarm-research/<slug>/index.md`
  Stage 3: `context_builder` (`anthropic/claude-haiku-5-5` discovery) -> `Oracle Brain` (`devin:gemini-4-neon-high`)
           seeing BOTH the 50-scout markdown dossiers AND the repo's code tree + codemaps!

Measures wall-clock, per-stage latency, 429/failure rates, card yield, unique primary URLs,
Anthropic prompt-cache hit %, tokens, USD cost, and Oracle synthesis quality.
"""
import argparse, concurrent.futures, json, os, re, shutil, subprocess, sys, tempfile, time
from pathlib import Path

LENSES_50 = [
    # Axis 1: Frontier Papers & Benchmarks (8)
    ("01", "frontier-papers", "arXiv 2025-2026 incremental parsing tree-sitter error recovery incremental AST"),
    ("02", "frontier-papers", "learned code graph indexing repository-level code intelligence benchmark 2025 2026"),
    ("03", "frontier-papers", "RepoMap Aider PageRank call graph symbol ranking token budget evaluation paper"),
    ("04", "frontier-papers", "static call graph construction precision vs speed polyglot multi-language paper"),
    ("05", "frontier-papers", "stack graphs GitHub precise cross-file name resolution incremental indexing paper"),
    ("06", "frontier-papers", "LSIF SCIP Sourcegraph precise code navigation index format benchmark"),
    ("07", "frontier-papers", "codebase context selection LLM coding agent benchmark token efficiency 2025 2026"),
    ("08", "frontier-papers", "parallel file tree walking lock-free work-stealing directory traversal benchmark"),
    # Axis 2: Forgotten & Pre-2018 Literature (8)
    ("09", "pre2018-lit", "Wagner Graham 1998 incremental parsing lexing software development environments"),
    ("10", "pre2018-lit", "Salsa incremental computation query-based compiler architecture rust-analyzer Adapton"),
    ("11", "pre2018-lit", "fuzzy parsing island grammars Moonen 2001 lightweight syntax extraction without full parser"),
    ("12", "pre2018-lit", "ctags universal-ctags regex vs parser symbol extraction speed tradeoffs pre-2018"),
    ("13", "pre2018-lit", "Cscope Sourcetrail Kythe build-independent cross-reference indexing architecture"),
    ("14", "pre2018-lit", "Aho-Corasick Boyer-Moore SIMD literal prefilter regex search Russ Cox trigram index"),
    ("15", "pre2018-lit", "BurntSushi ripgrep ignore gitignore automaton globset SIMD performance"),
    ("16", "pre2018-lit", "content-addressed AST Merkle tree incremental build cache Nix Bazel Buck2"),
    # Axis 3: Niche Blogs, Mailing Lists & Forums (8)
    ("17", "niche-blogs", "matklad rust-analyzer architecture incremental indexing syntax trees blog"),
    ("18", "niche-blogs", "Sourcegraph engineering blog Zoekt trigram code search memory layout"),
    ("19", "niche-blogs", "Zed editor engineering blog rope tree-sitter multi-buffer performance"),
    ("20", "niche-blogs", "Andrew Gallant BurntSushi ripgrep blog fast directory walking regex"),
    ("21", "niche-blogs", "Hacker News Lobsters fast code indexing without LSP ctags tree-sitter"),
    ("22", "niche-blogs", "Cursor Windsurf Claude Code RepoPrompt codebase indexing architecture engineering blog"),
    ("23", "niche-blogs", "SQLite FTS5 vs custom inverted index vs mmap binary index latency blog"),
    ("24", "niche-blogs", "Zig Rust C++ zero-copy mmap arena allocator fast file scanning blog"),
    # Axis 4: White Papers, RFCs, Patents & Theses (5)
    ("25", "theses-rfcs", "PhD thesis incremental syntax analysis error recovery interactive editors"),
    ("26", "theses-rfcs", "Google Kythe white paper universal code graph schema cross-references"),
    ("27", "theses-rfcs", "Microsoft Roslyn Red-Green immutable syntax trees persistent incremental parsing"),
    ("28", "theses-rfcs", "LLVM clangd background index dex posting lists fuzzy symbol search design doc"),
    ("29", "theses-rfcs", "Meta Glean code indexing deductive database facts schema design paper"),
    # Axis 5: Open-Source Git Archaeology (5)
    ("30", "git-archaeology", "github tree-sitter performance bottleneck large file query cursor timeout issue"),
    ("31", "git-archaeology", "github aider repomap.py PageRank tree-sitter cache sqlite issues optimization"),
    ("32", "git-archaeology", "github sourcegraph scip-typescript scip-rust indexing speed memory issues"),
    ("33", "git-archaeology", "github ripgrep ignore walkParallel thread scaling macOS Linux APFS issue"),
    ("34", "git-archaeology", "github universal-ctags readtags performance incremental update PR discussion"),
    # Axis 6: Cross-Domain / TRIZ Analogies (7)
    ("35", "triz-analogy", "database query optimizer cardinality estimation bloom filter skipping untouched blocks"),
    ("36", "triz-analogy", "LSM-tree compaction tiered delta index fast point updates read amplification"),
    ("37", "triz-analogy", "game engine spatial hashing dirty-flag ECS dependency graph incremental rebuild"),
    ("38", "triz-analogy", "network packet DPI Hyperscan SIMD multi-pattern matching finite automaton"),
    ("39", "triz-analogy", "filesystem watchman fsevents inotify dircache git fsmonitor stat-cache"),
    ("40", "triz-analogy", "columnar Parquet Roaring bitmap inverted index posting list intersection SIMD"),
    ("41", "triz-analogy", "content-defined chunking FastCDC rolling hash deduplication incremental diff"),
    # Axis 7: Adversarial / Failure & Lower-Bound Lanes (5)
    ("42", "adversarial", "why full AST parsing fails for LLM code context noisy generated files minified JS"),
    ("43", "adversarial", "macOS APFS stat syscall bottleneck parallel directory traversal mutex contention"),
    ("44", "adversarial", "false positives in regex symbol extraction comments strings macros nested types"),
    ("45", "adversarial", "PageRank hub bias in dependency graphs utility modules logging drowning domain symbols"),
    ("46", "adversarial", "SQLite write lock contention WAL checkpoint stalls concurrent multi-process indexers"),
    # Axis 8: Dark-Horse & Citation-Chain Hops (4)
    ("47", "dark-horse", "lexer-only structural skeleton extraction bracket matching indent-based outline speed"),
    ("48", "dark-horse", "binary flatbuffer rkyv capnproto zero-deserialization symbol graph cache mmap"),
    ("49", "dark-horse", "hybrid two-tier index fast coarse structural scan lazy precise symbol resolution"),
    ("50", "dark-horse", "personalizable PageRank biased by git recency co-change frequency commit history"),
]

SYSTEM_PROMPT = (
    "You are an ultra-fast, frugal web research scout. "
    "Use shell to run ONE targeted `exa-cli search` (with `--type neural --num-results 5 --contents --max-characters 1800 --plain` "
    "or `--type fast`), then write a tight <=180-word markdown evidence card to the exact output path given. "
    "Every claim MUST include an exact URL returned by exa-cli and a concrete mechanism or number. "
    "NEVER invent URLs. Reject SEO fluff. Do NOT read repo files. After writing the file, reply with ONE line: DONE <url_count>."
)

def run_one_scout(idx_tuple, out_dir: Path, state_dir: Path, cwd: Path, mode: str, stagger_leader: bool = False):
    sid, axis, topic = idx_tuple
    card_path = out_dir / f"scout-{sid}.md"
    t0 = time.monotonic()
    prompt = (
        f"Scout ID: {sid} | Axis: {axis}\n"
        f"Target problem: Making a pure-Blood polyglot CodeMap + symbol dependency graph (`pkg/codemap/`) "
        f"10x faster and higher-precision on 100k-file repos without requiring LSPs.\n"
        f"Your disjoint lens: {topic}\n"
        f"Steps (keep to 1-2 tool calls total!):\n"
        f"1. Run: exa-cli search \"{topic}\" --type neural --num-results 4 --contents --max-characters 1500 --plain\n"
        f"2. Write a compact <=160-word markdown card to {card_path} with:\n"
        f"   # Scout {sid} ({axis}): {topic}\n"
        f"   - 3-4 concrete findings: `[Mechanism]` — concrete number/detail — `<exact URL>`\n"
        f"   - 1 Failure mode / caveat (with URL)\n"
        f"   - 1 Dark-horse actionable idea for a fast polyglot CodeMap engine\n"
        f"Reply with ONLY: DONE <url_count>"
    )

    if mode == "rpce-detached":
        # Full rpce-blood agent_run detach -> wait
        req = {
            "op": "start",
            "model_id": "fxBlood:claude-haiku-5-5",
            "session_name": f"Scout {sid}: {axis}",
            "message": prompt,
            "detach": True,
            "timeout": 120,
        }
        env = os.environ.copy()
        env["REPOPROMPT_STATE_DIR"] = str(state_dir)
        p = subprocess.run(
            ["rpce-blood", "-c", "agent_run", "-j", json.dumps(req), "--raw-json"],
            cwd=str(cwd), env=env, capture_output=True, text=True, timeout=30
        )
        if p.returncode != 0:
            return {"id": sid, "ok": False, "err": f"start rc={p.returncode}: {p.stderr[:160]}", "sec": time.monotonic() - t0}
        sess_id = json.loads(p.stdout)["session_id"]
        w = subprocess.run(
            ["rpce-blood", "-c", "agent_run", "-j", json.dumps({"op": "wait", "session_ids": [sess_id], "timeout": 120}), "--raw-json"],
            cwd=str(cwd), env=env, capture_output=True, text=True, timeout=135
        )
        sfile = state_dir / "agents" / "sessions" / f"{sess_id}.json"
        usage = {}
        status = "unknown"
        if sfile.exists():
            sj = json.loads(sfile.read_text())
            status = sj.get("status", "unknown")
            usage = {
                "in": sj.get("input_tokens", 0),
                "out": sj.get("output_tokens", 0),
                "cr": sj.get("cache_read_tokens", 0),
                "cw": sj.get("cache_creation_tokens", 0),
            }
        ok = card_path.exists() and card_path.stat().st_size > 80
        return {"id": sid, "axis": axis, "ok": ok, "status": status, "sec": round(time.monotonic() - t0, 2), "usage": usage, "bytes": card_path.stat().st_size if card_path.exists() else 0}
    else:
        # Direct fx-blood invocation (same binary rpce-blood uses) with shared FX_HOME & custom lean --system
        fx_home = state_dir / "shared-fx-home"
        env = os.environ.copy()
        env["FX_HOME"] = str(fx_home)
        cmd = [
            "fx-blood", "ask",
            "--provider", "anthropic",
            "--model", "claude-haiku-5-5",
            "--full-access",
            "--no-save",
            "--system", SYSTEM_PROMPT,
            "--stream-events",
        ]
        p = subprocess.run(cmd, input=prompt, cwd=str(cwd), env=env, capture_output=True, text=True, timeout=120)
        usage = {"in": 0, "out": 0, "cr": 0, "cw": 0}
        err = ""
        for line in p.stdout.splitlines():
            line = line.strip()
            if not line.startswith("{"):
                continue
            try:
                ev = json.loads(line)
            except Exception:
                continue
            if ev.get("type") == "result":
                u = ev.get("usage") or {}
                usage = {
                    "in": u.get("input_tokens", 0) or 0,
                    "out": u.get("output_tokens", 0) or 0,
                    "cr": u.get("cache_read_tokens", 0) or 0,
                    "cw": u.get("cache_write_tokens", 0) or 0,
                }
                if ev.get("error"):
                    err = str(ev.get("error"))[:160]
        if p.returncode != 0 and not err:
            err = (p.stderr or p.stdout)[-160:]
        ok = card_path.exists() and card_path.stat().st_size > 80
        return {"id": sid, "axis": axis, "ok": ok, "rc": p.returncode, "err": err, "sec": round(time.monotonic() - t0, 2), "usage": usage, "bytes": card_path.stat().st_size if card_path.exists() else 0}

def build_index(scouts_dir: Path, index_path: Path, compact: bool = False):
    t0 = time.monotonic()
    cards = sorted(scouts_dir.glob("scout-*.md"))
    url_re = re.compile(r'https?://[^\s\)\]>,"\'`]+')
    unique_urls = set()
    by_axis = {}
    for c in cards:
        txt = c.read_text(errors="replace").strip()
        urls = set(url_re.findall(txt))
        unique_urls.update(urls)
        m = re.search(r'\(([^)]+)\):', txt.splitlines()[0] if txt else "")
        axis = m.group(1) if m else "other"
        by_axis.setdefault(axis, []).append((c.name, txt, len(urls)))

    # Attention-aware ordering: Adversarial FIRST, core mechanisms MIDDLE, Dark-Horse & TRIZ LAST!
    order = [
        "adversarial",
        "frontier-papers",
        "pre2018-lit",
        "theses-rfcs",
        "git-archaeology",
        "niche-blogs",
        "triz-analogy",
        "dark-horse",
        "other",
    ]
    lines = [
        "# Deep Swarm Research Index (Deduplicated & Attention-Ordered)\n",
        f"- **Scouts completed:** {len(cards)} | **Unique URLs:** {len(unique_urls)}",
        "- **Ordering:** Adversarial FIRST → Core Literature MIDDLE → TRIZ & Dark-Horse LAST.\n",
        "| Scout | Axis | Claim / Mechanism / Caveat | URL |",
        "|---|---|---|---|",
    ]
    seen_url_glob = set()
    for ax in order:
        for fname, txt, _ in by_axis.get(ax, []):
            sid = fname.replace(".md", "")
            for ln in txt.splitlines():
                urls = url_re.findall(ln)
                if not urls:
                    continue
                u = urls[0].rstrip(".,;:")
                if u in seen_url_glob:
                    continue
                seen_url_glob.add(u)
                claim = url_re.sub("", ln).strip(" -*•|`—:")
                claim = re.sub(r'\s+', ' ', claim)[:165].replace("|", "/")
                lines.append(f"| {sid} | {ax} | {claim} | {u} |")
    index_path.write_text("\n".join(lines))
    zero_url_cards = sum(1 for c in cards if not url_re.findall(c.read_text(errors="replace")))
    return {
        "sec": round(time.monotonic() - t0, 3),
        "cards": len(cards),
        "cards_with_urls": len(cards) - zero_url_cards,
        "zero_url_cards": zero_url_cards,
        "unique_urls": len(unique_urls),
        "index_bytes": index_path.stat().st_size,
    }

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--count", type=int, default=50)
    ap.add_argument("--concurrency", type=int, default=10)
    ap.add_argument("--mode", choices=["fx-direct", "rpce-detached"], default="fx-direct")
    ap.add_argument("--stagger-first", action="store_true", help="Warm Anthropic prompt cache with Scout 1 before launching rest")
    ap.add_argument("--run-oracle", action="store_true", help="Run Stage 3: context_builder (anthropic/claude-haiku-5-5) + Oracle (devin:gemini-4-neon-high)")
    ap.add_argument("--slug", default="codemap-10x")
    ap.add_argument("--reuse-scouts", action="store_true")
    ap.add_argument("--response-type", choices=["plan", "question"], default="question")
    ap.add_argument("--compact-index", action="store_true")
    args = ap.parse_args()

    repo = Path(__file__).resolve().parents[2]
    research_dir = repo / "swarm-research" / args.slug
    scouts_dir = research_dir / "scouts"
    scouts_dir.mkdir(parents=True, exist_ok=True)
    if not args.reuse_scouts:
        for f in scouts_dir.glob("scout-*.md"):
            f.unlink()

    # Write problem.md inside workspace so context_builder + Oracle see it
    (research_dir / "problem.md").write_text(
        "# Hard Problem: 10x Faster, Higher-Precision Polyglot CodeMap Engine in `rpce-blood`\n\n"
        "- **Target module:** `pkg/codemap/` (`extract.blood`, `graph.blood`, `lib.blood`) + `pkg/fs/walk.blood`.\n"
        "- **Core bottleneck:** Fast build-independent symbol extraction + cross-file `uses`/`used_by` dependency graph + PageRank/relevance ranking on 100k-file polyglot repos without requiring external LSPs.\n"
        "- **Constraints:** 100% pure Blood (`0.0.24`), zero Apple/external runtime deps, deterministic output, safe concurrent incremental updates.\n"
        "- **Goal for Oracle Brain (`devin:gemini-4-neon-high`):** Synthesize the 50 scout dossiers in `swarm-research/" + args.slug + "/index.md` WITH the real `pkg/codemap/` source code & codemaps curated by `context_builder`, resolve `[DIVERGENCE]` conflicts, and output 4 ranked falsifiable prototype hypotheses (`H1..H4`, incl. 1 dark horse) with exact file:symbol seams, benchmark commands, and numeric kill criteria.\n"
    )

    state_dir = Path(tempfile.mkdtemp(prefix="rpce-ds-bench-"))
    fx_home = state_dir / "shared-fx-home"
    fx_home.mkdir(parents=True, exist_ok=True)
    (fx_home / "settings.json").write_text(json.dumps({
        "provider": "anthropic",
        "models": {"anthropic": "claude-haiku-5-5"},
        "providers": {
            "anthropic": {
                "protocol": "anthropic-messages",
                "base_url": "https://api.anthropic.com/v1",
                "auth": {"type": "bearer", "env": "ANTHROPIC_API_KEY"},
            }
        },
    }))

    # Bind workspace in isolated state dir
    env = os.environ.copy()
    env["REPOPROMPT_STATE_DIR"] = str(state_dir)
    subprocess.run(
        ["rpce-blood", "-c", "bind_context", "-j", json.dumps({"op": "bind", "working_dirs": [str(repo)]}), "--raw-json"],
        cwd=str(repo), env=env, capture_output=True, text=True, check=True
    )

    selected = LENSES_50[:args.count]
    results = []
    t_stage1 = time.monotonic()

    if not args.reuse_scouts:
        if args.stagger_first and len(selected) > 1:
            print(f"[Stage 1] Warming Anthropic prompt cache with leader scout 01...", flush=True)
            r0 = run_one_scout(selected[0], scouts_dir, state_dir, repo, args.mode, True)
            results.append(r0)
            print(f"  leader done: ok={r0['ok']} sec={r0['sec']} usage={r0.get('usage')}", flush=True)
            rest = selected[1:]
        else:
            rest = selected

        print(f"[Stage 1] Running {len(rest)} scouts (mode={args.mode}, concurrency={args.concurrency})...", flush=True)
        with concurrent.futures.ThreadPoolExecutor(max_workers=args.concurrency) as ex:
            futs = [ex.submit(run_one_scout, item, scouts_dir, state_dir, repo, args.mode) for item in rest]
            for fut in concurrent.futures.as_completed(futs):
                r = fut.result()
                results.append(r)
                if len(results) % 10 == 0 or not r["ok"]:
                    print(f"  progress {len(results)}/{len(selected)} | id={r['id']} ok={r['ok']} sec={r['sec']} err={r.get('err','')}", flush=True)

    stage1_sec = round(time.monotonic() - t_stage1, 2)
    tot_in = sum(r.get("usage", {}).get("in", 0) for r in results)
    tot_out = sum(r.get("usage", {}).get("out", 0) for r in results)
    tot_cr = sum(r.get("usage", {}).get("cr", 0) for r in results)
    tot_cw = sum(r.get("usage", {}).get("cw", 0) for r in results)
    ok_cnt = sum(1 for r in results if r.get("ok"))
    cache_pct = round(100.0 * tot_cr / max(1, tot_in + tot_cr + tot_cw), 1)
    # Anthropic Haiku 5.5 pricing: $0.10/1M in, $0.01/1M cached read, $0.125/1M cache write, $0.50/1M out (or standard Haiku 4.5 $1/$0.1/$1.25/$5 - report both!)
    haiku55_usd = (tot_in * 0.10 + tot_cr * 0.01 + tot_cw * 0.125 + tot_out * 0.50) / 1_000_000.0

    # Stage 2: Deterministic index
    idx_stats = build_index(scouts_dir, research_dir / "index.md", compact=args.compact_index)

    summary = {
        "config": {"count": args.count, "concurrency": args.concurrency, "mode": args.mode, "stagger_first": args.stagger_first},
        "stage1_scouts": {
            "wall_sec": stage1_sec,
            "ok": ok_cnt,
            "failed": len(results) - ok_cnt,
            "p50_sec": sorted(r["sec"] for r in results)[len(results)//2] if results else 0,
            "p95_sec": sorted(r["sec"] for r in results)[int(len(results)*0.95)] if results else 0,
            "input_tokens": tot_in,
            "output_tokens": tot_out,
            "cache_read_tokens": tot_cr,
            "cache_write_tokens": tot_cw,
            "cache_hit_pct": cache_pct,
            "est_haiku55_usd": round(haiku55_usd, 4),
        },
        "stage2_index": idx_stats,
    }

    if args.run_oracle:
        # Configure context_builder.model = anthropic/claude-haiku-5-5 and planning_model = devin:gemini-4-neon-high
        subprocess.run(["rpce-blood", "-c", "app_settings", "-j", json.dumps({"op": "set", "key": "context_builder.model", "value": "anthropic/claude-haiku-5-5"}), "--raw-json"], cwd=str(repo), env=env, check=True, capture_output=True)
        subprocess.run(["rpce-blood", "-c", "app_settings", "-j", json.dumps({"op": "set", "key": "models.planning_model", "value": "devin:gemini-4-neon-high"}), "--raw-json"], cwd=str(repo), env=env, check=True, capture_output=True)

        t_cb = time.monotonic()
        cb_instructions = (
            f"Read swarm-research/{args.slug}/problem.md and swarm-research/{args.slug}/index.md (consolidating all 50 scouts — "
            f"do NOT select individual files under swarm-research/{args.slug}/scouts/) "
            f"together with pkg/codemap/extract.blood, pkg/codemap/graph.blood, pkg/codemap/index.blood, pkg/codemap/lib.blood, and pkg/fs/walk.blood. "
            f"Output ONLY these 5 tight sections (STRICTLY <= 1200 words total, compact tables + bullets, zero repetition): "
            f"1. Verified Mechanisms Table (top 8: Mechanism | Metric | URL | Exact file:symbol seam), "
            f"2. [DIVERGENCE] Contradictions (top 4), "
            f"3. Graveyard & Hard Constraints (top 5), "
            f"4. Dark-Horse Gems (top 3 URLs -> Blood adaptation), "
            f"5. Ranked Falsifiable Hypotheses H1..H4 (each <= 5 bullets: seam, predicted delta, benchmark cmd, numeric kill criterion)."
        )
        # First run clarify (discovery + packaging) so we can time discovery vs Oracle separately!
        p_clar = subprocess.run(
            ["rpce-blood", "-c", "context_builder", "-j", json.dumps({"instructions": cb_instructions, "response_type": "clarify"}), "--raw-json"],
            cwd=str(repo), env=env, capture_output=True, text=True, timeout=180
        )
        cb_disc_sec = round(time.monotonic() - t_cb, 2)
        clar_j = json.loads(p_clar.stdout) if p_clar.returncode == 0 else {"error": p_clar.stderr[:300]}
        pack_ref = clar_j.get("context_pack_ref", "")
        sel_paths = clar_j.get("selected_paths", [])

        # Guarantee problem.md + index.md are in selection if discovery missed them, and time Oracle Brain turn!
        has_index = any(p.endswith(f"swarm-research/{args.slug}/index.md") for p in sel_paths)
        t_or = time.monotonic()
        if not has_index:
            # Pin research markdown explicitly and invoke ask_oracle (plan mode) on Neon High
            subprocess.run(
                ["rpce-blood", "-c", "manage_selection", "-j", json.dumps({"op": "add", "paths": [f"swarm-research/{args.slug}/problem.md", f"swarm-research/{args.slug}/index.md"]}), "--raw-json"],
                cwd=str(repo), env=env, capture_output=True, text=True
            )
            p_or = subprocess.run(
                ["rpce-blood", "-c", "ask_oracle", "-j", json.dumps({"message": cb_instructions, "mode": "chat" if args.response_type == "question" else "plan", "new_chat": True, "export_response": True}), "--raw-json"],
                cwd=str(repo), env=env, capture_output=True, text=True, timeout=600
            )
        else:
            p_or = subprocess.run(
                ["rpce-blood", "-c", "context_builder", "-j", json.dumps({"instructions": cb_instructions, "context_pack_ref": pack_ref, "response_type": args.response_type, "export_response": True}), "--raw-json"],
                cwd=str(repo), env=env, capture_output=True, text=True, timeout=600
            )
        oracle_sec = round(time.monotonic() - t_or, 2)
        or_j = json.loads(p_or.stdout) if p_or.returncode == 0 else {"error": p_or.stderr[:300]}
        resp_text = or_j.get("response", "") or ""
        (research_dir / "synthesis.md").write_text(resp_text)
        summary["stage3_cb_oracle"] = {
            "cb_discovery_sec": cb_disc_sec,
            "cb_discovery_mode": clar_j.get("discovery_mode"),
            "cb_selected_count": len(sel_paths),
            "cb_auto_included_index": has_index,
            "cb_selected_tokens": clar_j.get("selected_tokens"),
            "oracle_sec": oracle_sec,
            "oracle_model": or_j.get("model"),
            "oracle_chat_id": or_j.get("chat_id"),
            "oracle_response_chars": len(resp_text),
            "oracle_usage": {
                "in": or_j.get("input_tokens", 0),
                "out": or_j.get("output_tokens", 0),
                "cr": or_j.get("cache_read_tokens", 0),
                "cw": or_j.get("cache_creation_tokens", 0),
            },
            "oracle_has_all_5_sections": all(k in resp_text for k in ["DIVERGENCE", "H1", "H2", "H3", "H4"]),
            "error": or_j.get("error", ""),
        }

    total_e2e = round(
        summary["stage1_scouts"]["wall_sec"]
        + summary["stage2_index"]["sec"]
        + (summary.get("stage3_cb_oracle", {}).get("cb_discovery_sec", 0) or 0)
        + (summary.get("stage3_cb_oracle", {}).get("oracle_sec", 0) or 0),
        2,
    )
    summary["total_e2e_sec"] = total_e2e
    print("\n=== BENCHMARK SUMMARY ===")
    print(json.dumps(summary, indent=2))
    (research_dir / "bench-summary.json").write_text(json.dumps(summary, indent=2))
    shutil.rmtree(state_dir, ignore_errors=True)

if __name__ == "__main__":
    main()

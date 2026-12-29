#!/usr/bin/env python3
"""Time `manage_worktree op=create` end to end (process start included) for several builds.

  python3 bench_worktree.py --bin new=./rpce-blood --bin old=/path/old --repo name=/path/repo --fs host

`--fs` takes `host` (the temp directory) or, on Linux as root, `ext4`, `xfs` and `btrfs` loop mounts.
Builds alternate within each run, in rotating order, with a sync before each timing. `+git` after a label sets SAP_NO_CLONE=1.
"""

import argparse
import json
import os
import shutil
import statistics
import subprocess
import tempfile
import time

MKFS = {"ext4": ["mkfs.ext4", "-q"], "xfs": ["mkfs.xfs", "-q", "-m", "reflink=1"], "btrfs": ["mkfs.btrfs", "-q"]}


def sh(*cmd, env=None):
    p = subprocess.run(cmd, capture_output=True, text=True, env=env)
    if p.returncode:
        raise SystemExit(f"{cmd}: {p.stderr}{p.stdout}")
    return p.stdout


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", action="append", required=True)
    ap.add_argument("--repo", action="append", required=True)
    ap.add_argument("--fs", default="host")
    ap.add_argument("--runs", type=int, default=9)
    ap.add_argument("--out", required=True)
    a = ap.parse_args()
    bins = [b.split("=", 1) for b in a.bin]
    rows = []
    for fs in a.fs.split(","):
        root = os.path.realpath(tempfile.mkdtemp(prefix="rpce-wt-"))
        image = f"{root}.img"
        try:
            if fs in MKFS:
                sh("truncate", "-s", "3G", image)
                sh(*MKFS[fs], image)
                sh("mount", "-o", "loop", image, root)
            for name, source in (r.split("=", 1) for r in a.repo):
                repo = f"{root}/{name}"
                sh("git", "clone", "-q", "--no-hardlinks", source, repo)
                files = len(sh("git", "-C", repo, "ls-files").splitlines())
                env = {**os.environ, "REPOPROMPT_STATE_DIR": f"{root}/state-{name}", "GIT_CONFIG_GLOBAL": os.devnull}
                samples = {label: [] for label, _ in bins}
                backends = {}
                for i in range(a.runs + 1):
                    for label, binary in bins[i % len(bins):] + bins[:i % len(bins)]:
                        extra = {"SAP_NO_CLONE": "1"} if label.endswith("+git") else {}
                        path = f"{root}/wt"
                        args = json.dumps({"op": "create", "path": path, "detach": True, "base_ref": "HEAD"})
                        os.sync()  # don't charge one build for the previous removal
                        t0 = time.perf_counter()
                        out = sh(binary, "--working-dir", repo, "-c", "manage_worktree", "-j", args, "--raw-json", env={**env, **extra})
                        ms = (time.perf_counter() - t0) * 1000
                        backends[label] = json.loads(out).get("checkout_backend", "git")
                        if sh("git", "-C", path, "status", "--porcelain"):
                            raise SystemExit(f"{label}: dirty worktree on {fs}")
                        sh("git", "-C", repo, "worktree", "remove", "--force", path)
                        if i:  # the first run warms caches
                            samples[label].append(ms)
                for label, values in samples.items():
                    rows.append({"fs": fs, "repo": name, "files": files, "build": label, "backend": backends[label],
                                 "median_ms": statistics.median(values), "runs": len(values)})
                    print(fs, name, label, backends[label], f"{rows[-1]['median_ms']:.1f} ms", flush=True)
        finally:
            if fs in MKFS:
                subprocess.run(["umount", root], capture_output=True)
                if os.path.exists(image):
                    os.remove(image)
            shutil.rmtree(root, ignore_errors=True)
    with open(a.out, "w") as f:
        json.dump(rows, f, indent=1)


if __name__ == "__main__":
    main()

"""Run isolated app windows against immutable copies of the same two-replica fixture."""
import argparse
import csv
import json
import math
import os
from pathlib import Path
import shutil
import statistics
import subprocess
import tempfile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("work", type=Path, help="Output directory of scripts/build-sync-bench.sh")
parser.add_argument("--apps", nargs="+", choices=["Tasks", "Notes", "Journal"], default=["Tasks", "Notes", "Journal"])
parser.add_argument("--variants", nargs="+", default=["current"],
                    choices=["historical", "current", "order", "after"])
parser.add_argument("--passes", type=int, default=1)
parser.add_argument("--count", type=int, default=10000)
parser.add_argument("--out", type=Path, required=True)
parser.add_argument("--sample", action="store_true")
args = parser.parse_args()
if not str(args.work).startswith("/tmp/haru-interactions.") or not 250 <= args.count <= 100000 or args.passes < 1:
    parser.error("Use a temporary haru-interactions directory, 250–100000 records and at least one pass")
if "order" in args.variants and args.apps != ["Notes"]:
    parser.error("The ordering-only build is specific to Notes")
args.out.mkdir(exist_ok=True, parents=True)
env = dict(os.environ, HARU_BENCH_COUNT=str(args.count), HARU_GROUPS="64")


def save_metrics(path, product, variant, index, row):
    times = sorted(row["elapsed"])
    def p(values, fraction):
        return round(sorted(values)[math.ceil(fraction * len(values))-1], 3) if values else ""
    asynchronous = row.get("asynchronous", False)
    publication_steps = [row["elapsed"][i] for i in row.get("publications", [])]
    metrics = dict(app=product, variant=variant, run=index+1, phase=row["phase"], n=len(times),
                   p50_ms=round(statistics.median(times), 3), p95_ms=p(times, .95), max_ms=p(times, 1),
                   over_50_ms=sum(t > 50 for t in times), layout_p95_ms=p(row["layout"], .95),
                   cpu_ms=round(row["cpuMS"], 2), wall_ms=round(row["seconds"]*1000, 2),
                   reports=len(row["reload"]), reload_ms="" if asynchronous else round(sum(row["reload"]), 2),
                   refresh_ms="" if asynchronous else round(sum(row["refresh"]), 2),
                   enqueue_ms=round(sum(row["reload"]), 2) if asynchronous else "",
                   async_refresh_ms=round(sum(row["refresh"]), 2) if asynchronous else "",
                   publication_step_p50_ms=p(publication_steps, .50), publication_step_max_ms=p(publication_steps, 1),
                   merge_ms=round(sum(row["merge"]), 2),
                   publication_p50_ms=p(row["lag"], .50), publication_max_ms=p(row["lag"], 1),
                   verified=row["verified"], batches_during_scroll=row.get("duringScroll", ""))
    with path.open("a", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=metrics, lineterminator="\n")
        if f.tell() == 0:
            writer.writeheader()
        writer.writerow(metrics)


def trial(product, variant, index, seed):
    paths = {"historical": "before", "current": "", "after": "after", "order": "optimized"}
    src = args.work / paths[variant] / product / "replay"
    name = f"{product}-{variant}-{index}"
    with tempfile.TemporaryDirectory(dir=args.work, prefix="trial-") as tmp:
        root = Path(tmp)
        shutil.copytree(seed, root, dirs_exist_ok=True)
        runner = root / f"{product}-{root.name}"
        shutil.copy2(src, runner)
        path = args.out / (name + ".log")
        with path.open("w") as log, subprocess.Popen([runner, "run"], stdout=log, stderr=log,
                env=dict(env, HARU_TEST_DIR=tmp, HARU_VARIANT=variant)) as proc:
            sampler = None
            if args.sample:
                sampler = subprocess.Popen(["sample", str(proc.pid), "60", "3", "-file", str(args.out / (name + ".sample"))])
            try:
                code = proc.wait(timeout=240)
            finally:
                if proc.poll() is None:
                    proc.kill()
                    proc.wait()
                if sampler:
                    sampler.wait(timeout=45)
        result = [json.loads(line[7:]) for line in path.read_text().splitlines() if line.startswith("RESULT ")]
        if code or len(result) != 2 or result[-1]["verified"] != 12:
            raise RuntimeError(f"{name} exited {code}, see {path}")
        for row in result:
            save_metrics(args.out / "results.csv", product, variant, index, row)
            times = sorted(row["elapsed"])
            print(name, row["phase"], "p50/p95/max", *(round(t, 1) for t in
                  (statistics.median(times), times[math.ceil(.95 * len(times))-1], times[-1])),
                  "cpu", round(row["cpuMS"]), "enqueue" if row.get("asynchronous") else "reload", round(sum(row["reload"])),
                  "refresh", round(sum(row["refresh"])), "merge", round(sum(row["merge"])),
                  "max lag", round(max(row["lag"], default=0)), flush=True)


for product in args.apps:
    seed = args.work / f"seed-{product}"
    if not seed.exists():
        seed.mkdir()
        runner = args.work / product / "replay"
        subprocess.run([runner, "seed"], env=dict(env, HARU_TEST_DIR=str(seed)), timeout=600, check=True)
    if not (seed / "feed.json").is_file():
        raise RuntimeError(f"Incomplete fixture in {seed}")
    for index in range(args.passes):
        for variant in (args.variants if index % 2 == 0 else args.variants[::-1]):
            trial(product, variant, index, seed)

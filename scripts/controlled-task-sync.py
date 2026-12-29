"""Gate paired macOS Tasks trials on system load, independently of their timings."""
import argparse
import csv
import hashlib
import json
import os
from pathlib import Path
import statistics
import subprocess
import sys
import time

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("work", type=Path)
parser.add_argument("--out", required=True, type=Path)
parser.add_argument("--pairs", type=int, default=4)
parser.add_argument("--load", choices=("quiet", "moderate"), default="quiet",
                    help="Require 80%% or 65%% mean idle before launch, respectively")
parser.add_argument("--max-attempts", type=int, help="Total attempts including prior runs (default 3 per pair)")
parser.add_argument("--resume", action="store_true", help="Extend an interrupted run with unchanged builds and seed")
args = parser.parse_args()
target = 80 if args.load == "quiet" else 65
if args.pairs < 1 or not (args.work / "seed-Tasks/feed.json").is_file():
    parser.error("Provide the existing two-replica seed and a positive number of pairs")
scripts = Path(__file__).parent
cpus = os.cpu_count() or 1
feed = (args.work / "seed-Tasks/feed.json").read_bytes()
if [len(batch) for batch in json.loads(feed)["batches"]] != [2] * 12:
    parser.error("Expected 12 two-packet batches")
# Resume only with the same apps, harnesses and full database snapshot.
seed = args.work / "seed-Tasks"
inputs = [path for path in seed.rglob("*") if path.is_file()]
inputs.extend(root / "Tasks" / name for root in (args.work, args.work / "after")
              for name in ("replay", "libHaruBench.dylib"))
hashes = {}
for path in inputs:
    with path.open("rb") as source:
        digest = hashlib.sha256()
        for block in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(block)
        hashes[str(path.relative_to(args.work))] = digest.hexdigest()
metadata = dict(cpus=cpus, load=args.load, target_idle=target, sha256=hashes)


def idle():
    # Discard the since-boot line. The last line covers one second.
    output = subprocess.check_output(["iostat", "-w", "1", "-c", "2"], text=True)
    if "us sy id" not in " ".join(output.split()):
        raise RuntimeError("Unexpected macOS iostat format")
    value = int(output.splitlines()[-1].split()[-4])
    if not 0 <= value <= 100:
        raise RuntimeError(output)
    return value


def trial(folder, variant):
    window = []
    deadline = time.monotonic() + 300
    while time.monotonic() < deadline:
        window = (window + [idle()])[-3:]
        load = os.getloadavg()[0]
        if len(window) == 3 and min(window) >= target - 5 and statistics.mean(window) >= target and load <= cpus:
            break
    else:
        raise TimeoutError(f"No {args.load} window in five minutes, load={load}, idle={window}")
    samples = []
    command = [sys.executable, scripts / "bench-sync.py", args.work, "--apps", "Tasks",
               "--variants", variant, "--out", folder]
    with subprocess.Popen(command) as proc:
        while proc.poll() is None:
            samples.append(idle())
        if proc.returncode:
            raise subprocess.CalledProcessError(proc.returncode, command)
    with (folder / "results.csv").open() as data:
        sync = next(row for row in csv.DictReader(data) if row["phase"] == "sync" and row["variant"] == variant)
    return dict(variant=variant, load_before=round(load, 2), pre_idle=window, idle=samples,
                mean_idle=round(statistics.mean(samples), 2), batches=int(sync["batches_during_scroll"]))


attempts = []
accepted = []


def checkpoint():
    temporary = args.out / "load.json.tmp"
    temporary.write_text(json.dumps({**metadata, "attempts": attempts}, indent=2) + "\n")
    temporary.replace(args.out / "load.json")


if args.resume:
    saved = json.loads((args.out / "load.json").read_text())
    if any(saved.get(key) != value for key, value in metadata.items()):
        parser.error("Cannot combine different builds, fixtures, load policies or CPU counts")
    attempts = saved["attempts"]
    accepted = [args.out / f"pair-{a['pair']:02}" for a in attempts if a["included"]]
    if len(accepted) > args.pairs:
        parser.error("Cannot drop previously accepted pairs")
else:
    args.out.mkdir(parents=True, exist_ok=False)
    checkpoint()
limit = args.max_attempts if args.max_attempts is not None else 3 * args.pairs
start = 1 + max((int(p.name[5:]) for p in args.out.glob("pair-[0-9]*") if p.name[5:].isdigit()), default=0)
for attempt in range(start, limit + 1):
    if len(accepted) == args.pairs:
        break
    order = ["current", "after"]
    if len(accepted) % 2:
        order.reverse()
    folder = args.out / f"pair-{attempt:02}"
    try:
        results = [trial(folder, v) for v in order]
    except TimeoutError as error:
        print(error, file=sys.stderr)
        break
    valid = all(min(r["idle"]) >= target - 15 and r["mean_idle"] >= target - 5 and r["batches"] == 12 for r in results)
    valid &= abs(results[0]["mean_idle"] - results[1]["mean_idle"]) <= 5
    attempts.append(dict(pair=attempt, included=valid, runs=results))
    checkpoint()
    print(folder.name, "accepted" if valid else "excluded", [r["mean_idle"] for r in results], flush=True)
    if valid:
        accepted.append(folder)

if accepted:
    subprocess.run([sys.executable, scripts / "summarize-task-sync.py", *accepted,
                    "--out", args.out / "comparison.csv"], check=True)
    with (args.out / "steps.csv").open("w") as steps, (args.out / "lag.csv").open("w") as lag:
        sw = csv.writer(steps, lineterminator="\n")
        lw = csv.writer(lag, lineterminator="\n")
        sw.writerow("pair variant phase step elapsed_ms layout_ms published".split())
        lw.writerow("pair variant batch operation merge_ms commit_to_publication_ms".split())
        for pair, folder in enumerate(accepted, 1):
            for variant in ("current", "after"):
                lines = (folder / f"Tasks-{variant}-0.log").read_text().splitlines()
                for row in (json.loads(line[7:]) for line in lines if line.startswith("RESULT ")):
                    for i, elapsed in enumerate(row["elapsed"]):
                        sw.writerow([pair, variant, row["phase"], i, round(elapsed, 5),
                                     round(row["layout"][i], 5), int(i in row["publications"])])
                    for i, latency in enumerate(row["lag"]):
                        lw.writerow([pair, variant, i, "insert" if i < 6 else "edit",
                                     round(row["merge"][i], 5), round(latency, 5)])
if len(accepted) < args.pairs:
    raise SystemExit(f"Only {len(accepted)} qualifying pairs, see load.json")

"""Compare matched SyncReplay logs without allowing late batches to hide stalls."""
import argparse
import csv
import json
import math
import statistics
from pathlib import Path

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("trials", type=Path, nargs="+", help="bench-sync.py output directories in order")
parser.add_argument("--out", type=Path, required=True, help="Per-run comparison CSV")
args = parser.parse_args()
variants = ("current", "after")
runs = []


def percentile(values, p):
    return sorted(values)[math.ceil(len(values) * p) - 1]


def read(path):
    rows = [json.loads(line[7:]) for line in path.read_text().splitlines() if line.startswith("RESULT ")]
    if [r["phase"] for r in rows] != ["quiet", "sync"] or rows[1]["verified"] != 12:
        raise ValueError(f"Incomplete replay in {path}")
    for row in rows:
        if len(row["elapsed"]) != 96 or len(row["lag"]) != (12 if row["phase"] == "sync" else 0):
            raise ValueError(f"Unexpected workload in {path}")
    return rows


for folder in args.trials:
    count = len(list(folder.glob("Tasks-current-*.log")))
    if not count or count != len(list(folder.glob("Tasks-after-*.log"))):
        raise ValueError(f"Expected matching Tasks-current and Tasks-after logs in {folder}")
    for i in range(count):
        runs.append({v: read(folder / f"Tasks-{v}-{i}.log") for v in variants})


def measurements(rows):
    steps = [t for row in rows for t in row["elapsed"]]
    published = [row["elapsed"][i] for row in rows for i in row["publications"]]
    lag = [t for row in rows for t in row["lag"]]
    return dict(steps=len(steps), over50=sum(t > 50 for t in steps),
                p95_ms=round(percentile(steps, .95), 3), max_ms=round(max(steps), 3),
                published_steps=len(published), published_over50=sum(t > 50 for t in published),
                published_median_ms=round(statistics.median(published), 3) if published else "",
                published_max_ms=round(max(published), 3) if published else "",
                lag_median_ms=round(statistics.median(lag), 3) if lag else "",
                lag_p95_ms=round(percentile(lag, .95), 3) if lag else "",
                lag_max_ms=round(max(lag), 3) if lag else "",
                cpu_ms=round(statistics.mean(row["cpuMS"] for row in rows), 2),
                wall_ms=round(statistics.mean(row["seconds"] for row in rows) * 1000, 2))


matched = []
with args.out.open("w", newline="") as output:
    writer = None
    for index, pair in enumerate(runs, 1):
        complete = all(pair[v][1]["duringScroll"] == 12 for v in variants)
        if complete:
            matched.append(pair)
        for variant, rows in pair.items():
            for row in rows:
                result = dict(pair=index, included=complete, variant=variant, phase=row["phase"],
                              batches_during_scroll=row["duringScroll"], **measurements([row]))
                if writer is None:
                    writer = csv.DictWriter(output, fieldnames=result, lineterminator="\n")
                    writer.writeheader()
                writer.writerow(result)

if not matched:
    raise SystemExit("No complete pairs. See the CSV for actual overlap.")
print(f"Fully overlapping pairs: {len(matched)}/{len(runs)}")
for phase in (0, 1):
    for variant in variants:
        rows = [pair[variant][phase] for pair in matched]
        print(variant, rows[0]["phase"], measurements(rows))

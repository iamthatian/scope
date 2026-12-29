"""Summarize app presentation intervals and main-thread costs in milliseconds."""
import argparse
import csv
import math
from collections import defaultdict
from pathlib import Path


def percentile(values, fraction):
    return sorted(values)[math.ceil(len(values) * fraction) - 1]


def report(path, verify=False):
    passed = True
    streams = defaultdict(list)
    with open(path, newline="") as handle:
        for row in csv.DictReader(handle):
            key = (int(row["rate"]), row["phase"], row["kind"])
            streams[key].append((int(row["frame"]), float(row["time"]), float(row["ms"])))
    baseline = Path(path).stem.startswith("baseline")
    rates = sorted({key[0] for key in streams})
    if rates not in ([120], [60, 120]):
        raise ValueError("Expected 60/120 Hz or 120 Hz only")
    duration = len(streams[rates[0], "drag", "input"]) / rates[0]
    if not duration.is_integer() or duration < 1:
        raise ValueError("Incomplete drag samples")
    print(path)
    if verify and (baseline or 120 not in rates or duration < 10):
        raise ValueError("Verification needs at least 10 seconds per gesture at 120 Hz")
    print(" Hz phase    inputs draws shown    fps  draw95  work95   gpu95  gpu>cut   gap95  maxGap late missing")
    for rate in rates:
        for phase in ("drag", "pan", "zoom"):
            inputs, draws, presents = [
                streams[rate, phase, k] for k in ("input", "draw", "present")
            ]
            if len(inputs) != rate * duration or not draws:
                raise ValueError(f"Incomplete run for {phase} at {rate} Hz")
            cpu = percentile([v for _, _, v in draws], 0.95)
            work = defaultdict(float)
            for frame, _, ms in inputs + draws:
                work[frame] += ms
            combined = percentile(list(work.values()), 0.95)
            gpu = [ms for _, _, ms in streams[rate, phase, "gpu"]]
            gpu95 = f"{percentile(gpu, .95):.3f}" if gpu else "-"
            deadlines = {f: t for f, t, _ in streams[rate, phase, "deadline"]}
            ends = {f: t for f, t, _ in streams[rate, phase, "gpu"]}
            # Compare with the present-call cutoff, a conservative reference.
            # A GPU finish after that point isn't proof the app submitted late.
            after = "-"
            if len(ends) == len(inputs) and ends.keys() == deadlines.keys():
                after = str(sum(ends[f] > deadlines[f] for f in ends))
            # A zero presentedTime represents a frame which was never shown.
            shown = sorted((stamp, frame) for frame, stamp, _ in presents if stamp > 0)
            # Multiple drawables with one timestamp represent a single refresh.
            timestamps = sorted({stamp for stamp, _ in shown})
            fps, gap, worst, late, missing = "-", "-", "-", "-", "-"
            if len(timestamps) > 1:
                intervals = [1000 * (b - a) for a, b in zip(timestamps, timestamps[1:])]
                fps = f"{1000 * len(intervals) / sum(intervals):.2f}"
                gap = f"{percentile(intervals, 0.95):.3f}"
                worst = f"{max(intervals):.3f}"
                late = str(sum(t > 1500 / rate for t in intervals))
                missing = str(len(inputs) - len(timestamps))
            elif not baseline:
                raise ValueError(f"No presentation data for {phase} at {rate} Hz")
            if verify and rate == 120:
                budget = 1000 / rate
                passed &= (
                    len(draws) == len(inputs) == len(timestamps) == len(presents)
                    and [f for _, f in shown] == list(range(len(inputs)))
                    and abs(1000 * len(intervals) / sum(intervals) - rate) <= 0.1
                    and all(0.5 * budget < gap_ms < 1.5 * budget for gap_ms in intervals)
                )
            count = "-" if baseline else str(len(timestamps))
            print(f"{rate:3} {phase:6} {len(inputs):6} {len(draws):5} {count:>5}"
                  f" {fps:>6} {cpu:7.3f} {combined:7.3f} {gpu95:>7} {after:>8} {gap:>7} {worst:>7} {late:>4} {missing:>7}")

    if verify:
        print("Sustained 120 Hz:", "PASS" if passed else "FAIL")
    return passed


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--verify-120", action="store_true")
    parser.add_argument("files", nargs="+")
    args = parser.parse_args()
    results = [report(source, args.verify_120) for source in args.files]
    raise SystemExit(0 if all(results) else 1)

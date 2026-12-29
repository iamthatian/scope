"""Join synthetic fixture frames to the Simulator drag service's touch-up log."""
import csv
import json
import os
from pathlib import Path
import re
import sys


def measure(run, lifts):
    route = run["route"]
    up = run["touchEnd"]
    reference = "UITouch"
    if route in ("board", "matrix"):
        if up is not None or run["sessionEnd"] is None:
            raise ValueError(f"{route}: unexpected drag lifecycle")
        times = [stamp * run["secondsPerTick"] - run["offset"]
                 for pid, stamp in lifts if pid == run["pid"]]
        matches = [t for t in times if run["start"] < t < run["last"]]
        if len(matches) != 1:
            raise ValueError(f"{route}: expected one OS touch-up, found {len(matches)}")
        up = matches[0]
        reference = "DragUI"
    if up is None or not run["start"] < up < run["last"] - 0.2 or run["stable"] < run["start"]:
        raise ValueError(f"{route}: missing release or incomplete frame coverage")
    delta = (run["stable"] - up) * 1000
    callback = run["sessionEnd"]
    return [route, reference, run["pid"], run["hz"], run["frames"], f"{up:.6f}",
            f"{run['stable']:.6f}", f"{delta:.3f}",
            "" if callback is None else f"{(callback - up)*1000:.3f}",
            delta < 1000 / run["hz"]]


def main(folder, count):
    lifts = []
    for line in (folder / "lifts.jsonl").read_text().splitlines():
        record = json.loads(line)
        match = re.fullmatch(r"Observed touch up for touch \d+ .* pid (\d+)", record.get("eventMessage", ""))
        if match and record.get("subsystem") == "com.apple.DragUI":
            lifts.append((int(match[1]), record["machTimestamp"]))
    out = csv.writer(sys.stdout, lineterminator="\n")
    out.writerow(["route", "reference", "pid", "hz", "frames", "up_s", "stable_s",
                  "stable_relative_ms", "callback_after_up_ms", "under_frame"])
    missed = False
    for route in ("canvas", "board", "matrix", "timeline"):
        lines = (folder / (route + ".txt")).read_text().splitlines()
        runs = [json.loads(line) for line in lines if line.startswith("{")]
        if len(runs) != count or any(r["route"] != route for r in runs):
            raise ValueError(f"{route}: expected {count} verified drops, found {len(runs)}")
        for run in runs:
            row = measure(run, lifts)
            out.writerow(row)
            missed |= not row[-1]
    if missed and os.environ.get("HARU_REQUIRE_FRAME") == "1":
        sys.exit(4)


if __name__ == "__main__":
    main(Path(sys.argv[1]), int(sys.argv[2]))

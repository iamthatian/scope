"""Pair equivalent scale-results.py rows from two CSVs. Write comparisons to stdout."""
import argparse
import csv
import sys

KEY = ("app", "records", "groups", "phase", "action", "sample")
METRICS = ("status", "n", "median_ms", "p95_ms", "max_ms", "cpu_ms", "peak_MiB",
           "delta_MiB", "host_released", "model_released", "teardown_MiB")


def read_trials(path):
    with open(path, newline="") as stream:
        trials = {}
        for row in csv.DictReader(stream):
            # The original pilot used two rounds. The dedicated controls also
            # used different index visibility. Keep them out of primary deltas.
            if row["run"] in {"pilot", "visible", "hidden", "control"}:
                continue
            if row["phase"] == "split":
                continue
            # A crash leaves a pending action without a sample number. Pair
            # that attempt with the next ordinal, leaving its timing blank.
            if not row["sample"]:
                ordinal = 1
                prefix = tuple(row[column] for column in KEY[:-1])
                while (*prefix, str(ordinal)) in trials:
                    ordinal += 1
                row["sample"] = str(ordinal)
            key = tuple(row[column] for column in KEY)
            if key in trials:
                raise ValueError(f"Ambiguous comparison in {path}: {key}")
            trials[key] = row
    return trials


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("before")
    parser.add_argument("after")
    args = parser.parse_args()
    before = read_trials(args.before)
    after = read_trials(args.after)
    writer = csv.writer(sys.stdout, lineterminator="\n")
    writer.writerow([*KEY, "median_change_pct"] +
                    [f"{side}_{metric}" for metric in METRICS for side in ("before", "after")])
    for key in dict.fromkeys([*before, *after]):
        old = before.get(key, {})
        new = after.get(key, {})
        delta = ""
        if old.get("median_ms") and new.get("median_ms") and old["n"] == new["n"]:
            baseline = float(old["median_ms"])
            if baseline > 0:
                delta = round(100 * (float(new["median_ms"]) / baseline - 1), 2)
        writer.writerow([*key, delta] +
                        [row.get(metric, "") for metric in METRICS for row in (old, new)])


if __name__ == "__main__":
    main()

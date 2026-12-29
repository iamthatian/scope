"""Join Animation Hitches tables for a single four-second task list sweep.

Pass the trace produced by HARU_HITCH_TRACE=1. The densest four-second
interval is an estimate of the sweep and excludes most setup/teardown work.
Frame lifetimes are Instruments events, not a physical display measurement.
"""
import argparse
import subprocess
import xml.etree.ElementTree as ET
from bisect import bisect_left
from pathlib import Path


def table(trace, schema):
    data = subprocess.check_output([
        "xcrun", "xctrace", "export", "--input", str(trace), "--xpath",
        f"/trace-toc/run[@number='1']/data/table[@schema='{schema}']",
    ])
    root = ET.fromstring(data)
    names = [node.text for node in root.findall(".//schema/col/mnemonic")]
    ids = {node.get("id"): node for node in root.iter() if node.get("id")}
    for row in root.iter("row"):
        record = {}
        for key, node in zip(names, row):
            if node.get("ref"):
                node = ids[node.get("ref")]
            if key in ("start", "duration"):
                record[key] = int(node.text)
            else:
                record[key] = node.get("fmt", node.text)
        yield record


def summarize(get_table, app):
    def ours(row):
        return row["process"].startswith(app + " (")

    updates = [row for row in get_table("hitches-updates") if ours(row)]
    starts = sorted(row["start"] for row in updates)
    if not starts:
        raise ValueError(f"No Instruments updates for {app}")
    window = 4_000_000_000
    start = max(starts, key=lambda t: bisect_left(starts, t + window) - bisect_left(starts, t))

    def during(row):
        return start <= row["start"] < start + window

    updates = [row for row in updates if during(row)]
    swaps = {row["swap-id"] for row in updates}
    renders = [row for row in get_table("hitches-renders") if row["swap-id"] in swaps]
    ends = sorted({row["start"] + row["duration"]
                   for row in get_table("hitches-frame-lifetimes") if row["swap-id"] in swaps})
    hitches = sum(ours(row) and during(row) for row in get_table("hitches"))
    if len(ends) < 2 or not renders:
        raise ValueError("Missing frame lifetimes or render events")
    print(f"Window starts at {start/1e9:.3f}s, {len(updates)} updates, {len(renders)} renders, "
          f"{len(ends)} distinct lifetime ends ({len(ends)/4:.2f}/s), {hitches} hitches")
    for name, values in [
        ("update", [row["duration"] for row in updates]),
        ("render", [row["duration"] for row in renders]),
        ("end gap", [b - a for a, b in zip(ends, ends[1:])]),
    ]:
        values.sort()
        print(name, "p50/p95/max ms", *(round(values[int((len(values)-1)*p)]/1e6, 2)
                                        for p in (0.5, 0.95, 1)))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("trace", type=Path)
    parser.add_argument("--app", default="runner-Tasks")
    args = parser.parse_args()
    summarize(lambda schema: table(args.trace, schema), args.app)

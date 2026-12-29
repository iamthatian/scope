"""Compare exported Animation Hitches tables within the same launch window."""
import argparse
import csv
import sys
import xml.etree.ElementTree as ET
from pathlib import Path


def events(path, app):
    root = ET.parse(path).getroot()
    ids = {node.get("id"): node for node in root.iter() if node.get("id")}

    def resolve(node):
        return ids[node.get("ref")] if node.get("ref") else node

    for row in root.iter("row"):
        if resolve(row[2]).get("fmt", "").startswith(app + " ("):
            yield int(resolve(row[0]).text), int(resolve(row[1]).text)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("previous", type=Path)
    parser.add_argument("current", type=Path)
    parser.add_argument("--seconds", type=float, default=7)
    args = parser.parse_args()
    writer = csv.writer(sys.stdout, lineterminator="\n")
    writer.writerow(["app", "run", "start_ms", "duration_ms"])
    for app in ("Tasks", "Notes", "Journal"):
        for label, directory in (("previous", args.previous), ("current", args.current)):
            path = directory / f"{app}-hitches.xml"
            longer = directory / f"{app}-hitches-long.xml"
            if longer.exists():
                path = longer
            runs = [(label, path)]
            repeat = directory / f"{app}-hitches-repeat.xml"
            if repeat.exists():
                runs.append((label + "-repeat", repeat))
            for run, source in runs:
                for start, duration in events(source, app):
                    if start + duration <= args.seconds * 1e9:
                        writer.writerow([app, run, start / 1e6, duration / 1e6])


if __name__ == "__main__":
    main()

"""Convert bench-scale.py output directories into a CSV on stdout."""
import csv
from pathlib import Path
import re
import sys

writer = csv.writer(sys.stdout, lineterminator="\n")
writer.writerow("run app records groups phase status action sample n median_ms p95_ms max_ms cpu_ms peak_MiB delta_MiB host_released model_released teardown_MiB".split())
timing = re.compile(r"(.+) n=(\d+) ms median=(\S+) p95=(\S+) max=(\S+) cpu/op=(\S+) MiB peak=(\S+) delta=(\S+)")
for root in map(Path, sys.argv[1:]):
    for log in sorted(root.glob("*-*-*-*.log")):
        app, count, groups, phase = log.stem.split("-")
        lines = log.read_text(errors="replace").splitlines()
        status = next((s.split()[1] for s in reversed(lines) if s.startswith("status ")), "incomplete")
        prefix = [root.name, app, count, groups, phase, status]
        teardown = re.search(r"hostReleased=(\w+) modelReleased=(\w+) MiB=([\d.]+)", "\n".join(lines))
        released = list(teardown.groups()) if teardown else [""] * 3
        if teardown:
            released[2] = round(float(released[2]), 1)
        samples = {}
        pending = None
        for line in lines:
            if line.startswith("load "):
                _, ms, memory = line.split()
                writer.writerow(prefix + ["load", 1, 1, round(float(ms), 2), "", "", "", round(float(memory), 1), ""] + released)
            if line.startswith("begin "):
                pending = line[6:]
            if match := timing.fullmatch(line.split(" gpu=")[0]):
                action, *values = match.groups()
                samples[action] = samples.get(action, 0) + 1
                writer.writerow(prefix + [action, samples[action]] + values + released)
                pending = None
        if pending:
            writer.writerow(prefix + [pending] + [""]*8 + released)

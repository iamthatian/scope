"""Render the strict editor audit JSON without reclassifying failed scenarios."""

import json
import sys
from pathlib import Path

root = Path(sys.argv[1])


def load(k):
    return json.loads((root / (k + ".json")).read_text())


def table(headers, rows):
    print("| " + " | ".join(headers) + " |")
    print("|" + "---|" * len(headers))
    for row in rows:
        print(
            "| "
            + " | ".join(f"{x:.2f}" if isinstance(x, float) else str(x) for x in row)
            + " |"
        )
    print()


suite = load("suite")
fail = [x for x in suite["assertions"] if not x["pass"]]
print("# Editor audit measurements\n")
print("## Optimized Mac corpus\n")
print(
    len(suite["assertions"]) - len(fail),
    "of",
    len(suite["assertions"]),
    "checks passed. All timing columns are milliseconds.\n",
)
if fail:
    table(
        ["Failed check", "Observed"],
        [(x["name"], x["detail"].replace("|", "/")) for x in fail],
    )
metrics = ["typingAtEOF", "formatting", "widthResize", "steadyScroll", "rapidScroll"]
a = suite["results"]


def corpus_table(results):
    table(
        ["Fixture p95"] + metrics + ["Drag p95", "Release"],
        [
            [k]
            + [v[m]["p95Ms"] for m in metrics]
            + [v["liveResize"]["p95Ms"], v["liveResize"]["releaseMs"]]
            for k, v in results.items()
            if "steadyScroll" in v
        ],
    )


corpus_table(a)
print(
    "The corpus uses offscreen drawing. The formatting test changes a short range within each fixture. The following editor microbenchmarks exclude presentation.\n"
)
table(
    ["Editor action", "p95"], [(k, v["p95Ms"]) for k, v in a["editingFrames"].items()]
)
doc = load("scroll")
if (root / "repeat.json").exists():
    repeat = load("repeat")
    print("## Repeat of the optimized Mac corpus\n")
    failed = [x for x in repeat["assertions"] if not x["pass"]]
    print(f"{len(failed)} failed checks on repeat. The first run is retained above.\n")
    if failed:
        table(["Failed check", "Observed"], [(x["name"], x["detail"].replace("|", "/")) for x in failed])
    corpus_table(repeat["results"])
print("## Tasks with navigation and properties open\n")
print(f"Fixture {doc['document']} ({doc['bytes']:,} bytes)\n")
print(
    f"The full window contains {doc['backgroundTasks']:,} background tasks. Runs add 32 rich sections to the text fixture. Missed ticks are inferred from callback intervals. The denominator is the number of callbacks sampled. A pass requires the original strict timing and correctness gates.\n"
)
if (root / "display.log").exists():
    print("Separate editor-only resize display callbacks\n")
    for line in (root / "display.log").read_text().splitlines():
        if line.startswith("requestedHz "):
            print("-", line)
    print()
rows = []
ops = []
for scenario in ["scroll", "edit", "middle"]:
    for x in load(scenario)["scroll"]:
        knob = x["scroller"]
        name = f"{scenario} {x['requestedHz']} Hz {x['pointsPerSecond']} pt/s"
        rows.append(
            [
                name,
                x["clock"],
                x["workP95Ms"],
                x["workP99Ms"],
                f"{x['missedTicks']}/{x['frames']}",
                knob["reversals"],
                knob["heightChanges"],
                knob["maxErrorPt"],
                knob["maxTypingDriftPt"],
                x["emptyFrames"],
                x["stationaryFrames"],
                x["pass"],
                ", ".join(x["failures"]) or "—",
            ]
        )
        for key, y in x["operations"].items():
            ops.append([key, name, y["samples"], y["p50Ms"], y["p95Ms"], y["maxMs"]])
table(
    [
        "Scenario",
        "Clock",
        "p95 work",
        "p99 work",
        "Missed / sampled",
        "Knob reversals",
        "Height changes",
        "Knob error pt",
        "Typing drift pt",
        "Empty",
        "Stalls",
        "Pass",
        "Content failures",
    ],
    rows,
)
r = load("return")["scroll"][0]
print(
    f"Return above existing content recorded {r['keys']} keys, {r['lateReveals']} late reveals and {r['clippedSamples']} clipped samples. Content preserved = {r['preserved']}.\n"
)
print("## Command and media timings\n")
x = load("operation")["scroll"][0]
if "maxInnerOffset" in x:
    print(f"Maximum inner editor vertical offset was {x['maxInnerOffset']:.2f} pt.\n")
print(
    "Timings include synchronous display work. One sample gives a single observation. Three samples give only a rough indication. The media actions do not time playback to completion. Failures recorded",
    x["failures"] or "none",
    "\n",
)
table(
    ["Action", "Count", "p50", "p95", "Maximum"],
    [
        [k, y["samples"], y["p50Ms"], y["p95Ms"], y["maxMs"]]
        for k, y in x["operations"].items()
    ],
)
if (root / "video.json").exists():
    video = load("video")["scroll"][0]
    print("## Inline video during editing\n")
    print("Passed." if video["pass"] else "Failed.", *video.get("failures", []))
    print("Samples check native view visibility, player identity and readiness. They cannot detect every on-screen flash.\n")
    if "samples" in video:
        table(
            ["Samples", "Hidden", "Replaced", "Unready", "Paused", "Playback (s)"],
            [[video.get(k, "—") for k in ("samples", "hidden", "replaced", "unready", "paused", "playbackSeconds")]],
        )

print("## Alternating editing and scrolling\n")
table(["Action", "Scenario", "Count", "p50", "p95", "Maximum"], sorted(ops))

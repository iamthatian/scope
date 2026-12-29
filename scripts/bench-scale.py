"""Build first with HARU_SCALE=1 scripts/bench-views.sh. Run from repo root."""
import argparse
import os
from pathlib import Path
import subprocess
import shutil
import tempfile
import time

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--apps", nargs="+", default=["Notes", "Journal", "Tasks"],
                    choices=["Notes", "Journal", "Tasks"])
parser.add_argument("--counts", type=int, nargs="+", default=[1000, 10000, 50000, 100000])
parser.add_argument("--groups", type=int, nargs="+", default=[16, 1024])
parser.add_argument("--phases", nargs="+", default=["nav", "split", "views", "graph", "endurance"],
                    choices=["nav", "split", "views", "endurance", "graph", "all"])
parser.add_argument("--rounds", type=int, default=2)
parser.add_argument("--blocks", type=int, default=10)
parser.add_argument("--timeout", type=int, default=600)
parser.add_argument("--hide-index", action="store_true", help="Hide the Notes list before splitting")
parser.add_argument("--out", type=Path, default=Path("build/scale/results"))
parser.add_argument("--comparison", action="store_true",
                    help="Use the published scale suite instead of --phases, --rounds and --blocks")
args = parser.parse_args()
args.out.mkdir(exist_ok=True, parents=True)


def run(app, name, phase, env):
    path = args.out / f"{name}-{phase}.log"
    start = time.monotonic()
    print("Starting", path, flush=True)
    # Unbundled macOS runners share UserDefaults by executable name. Never
    # restore a split saved by a different process or an interrupted trial.
    root = Path(env["HARU_TEST_DIR"])
    runner = root / f"HaruScale-{app}-{root.name}-{phase}"
    shutil.copy2(Path(os.getenv("HARU_SCALE_BIN", "build/scale")) / app, runner)
    with path.open("w") as log:
        with subprocess.Popen([str(runner), "seed" if phase == "seed" else "run"],
                              env=dict(env, HARU_PHASE=phase), stdout=log, stderr=log) as p:
            try:
                while p.poll() is None:
                    if time.monotonic() - start > args.timeout:
                        raise subprocess.TimeoutExpired(p.args, args.timeout)
                    rss = subprocess.run(["ps", "-o", "rss=", "-p", str(p.pid)],
                                         capture_output=True, text=True).stdout.strip()
                    if rss and int(rss) > 6 * 1024 * 1024:
                        p.kill()
                        p.wait()
                        code = "6GiB"
                        break
                    time.sleep(0.5)
                else:
                    code = p.returncode
            except subprocess.TimeoutExpired:
                p.kill()
                p.wait()
                code = "timeout"
            except BaseException:
                p.kill()
                raise
        print("status", code, "seconds", round(time.monotonic()-start, 2), file=log)
    print(name, phase, code, flush=True)
    return code


def trials(app, count, groups):
    if not args.comparison:
        for phase in args.phases:
            if phase != "graph" or app != "Journal":
                yield phase, args.rounds, args.blocks, args.hide_index
        return
    if groups == 1024:
        yield "nav", 1, 0, False
        return
    yield "all", 1, 0, False
    if count in (1000, 100000):
        yield "endurance", 1, 10 if count == 1000 else 1, False
    if count == 100000 or (app == "Notes" and count in (10000, 50000)):
        yield "views", 2, 0, False
        if app != "Journal":
            yield "graph", 1, 0, False
    if app == "Notes" and count in (10000, 100000):
        yield "split", 1, 0, True


failures = 0
for groups in args.groups:
    for count in args.counts:
        if not 250 <= count <= 100000 or not 4 <= groups <= 10000:
            parser.error("Expected 250–100000 records and 4–10000 groups")
        for app in args.apps:
            name = f"{app}-{count}-{groups}"
            with tempfile.TemporaryDirectory(dir="/tmp", prefix="haru-interactions.") as root:
                env = dict(os.environ, HARU_TEST_DIR=root, HARU_CYCLES="1", HARU_SCALE="1",
                           HARU_GROUPS=str(groups), HARU_BENCH_COUNT=str(count),
                           HARU_HIDE_INDEX=str(int(args.hide_index)), HARU_BENCH_DETAILS="0",
                           HARU_BLOCKS=str(args.blocks), HARU_ROUNDS=str(args.rounds))
                if run(app, name, "seed", env):
                    failures += 1
                    continue
                for phase, rounds, blocks, hide in trials(app, count, groups):
                    trial = dict(env, HARU_ROUNDS=str(rounds), HARU_BLOCKS=str(blocks),
                                 HARU_HIDE_INDEX=str(int(hide)))
                    if run(app, name, phase, trial):
                        failures += 1
raise SystemExit(bool(failures))

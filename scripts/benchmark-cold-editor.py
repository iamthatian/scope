"""Compare fresh renderer processes. Run on macOS outside an active build."""
import argparse
import concurrent.futures
import fcntl
import hashlib
import os
from pathlib import Path
import subprocess
import tempfile
import threading
import time

ROOT = Path(__file__).resolve().parents[1]


def cpu(stop):
    block = bytes(256 * 1024)
    while not stop.is_set():
        hashlib.sha256(block).digest()


def io(stop, path):
    # Keep writes bounded. Re-read a scratch file without the OS file cache.
    block = os.urandom(1024 * 1024)
    with path.open("w+b", buffering=0) as file:
        fcntl.fcntl(file, fcntl.F_NOCACHE, 1)
        for _ in range(64):
            file.write(block)
        while not stop.is_set():
            file.seek(0)
            for _ in range(64):
                if stop.is_set():
                    return
                file.read(len(block))
                stop.wait(0.005)


def measure(binary, rounds, workers, simulator):
    if binary and not os.access(os.environ.get("HARU_PREVIEW_HELPER", ""), os.X_OK):
        raise ValueError("Build the preview helper with HARU_COLD_BENCH=1 scripts/check-task-workflows.sh")
    stop = threading.Event()
    with tempfile.TemporaryDirectory() as scratch, concurrent.futures.ThreadPoolExecutor(workers+1) as pool:
        load = []
        if workers:
            load = [pool.submit(cpu, stop) for _ in range(workers)]
            load.append(pool.submit(io, stop, Path(scratch)/"scratch"))
        try:
            time.sleep(0.5)
            if simulator:
                subprocess.run([ROOT / "scripts/benchmark-first-paste-ios.sh", simulator],
                               cwd=ROOT, check=True)
                return
            for i in range(rounds):
                for size in (100, 5000):
                    for mode in (["1", "0"] if i % 2 == 0 else ["0", "1"]):
                        for job in load:
                            if job.done():
                                job.result()
                                raise RuntimeError("Load stopped early")
                        with tempfile.TemporaryDirectory(dir="/tmp", prefix="haru-workflows.") as d:
                            env = dict(os.environ, HARU_TEST_DIR=d, HARU_COLD_CONTROL=mode, HARU_FIRST_ONLY=str(size))
                            output = subprocess.check_output([binary], cwd=ROOT, env=env, text=True, timeout=90)
                        print(f"round={i+1} workers={workers} control={mode} nodes={size}",
                              " ".join(output.strip().splitlines()), flush=True)
        finally:
            stop.set()
            for job in load:
                job.result()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("runner", type=Path, nargs="?")
    parser.add_argument("--simulator", help="Identifier of a booted iPhone simulator")
    parser.add_argument("--rounds", type=int, default=3)
    parser.add_argument("--stress", action="store_true", help="Add CPU workers and uncached disk reads")
    args = parser.parse_args()
    if bool(args.runner) == bool(args.simulator):
        parser.error("Supply one runner path or --simulator DEVICE_ID")
    workers = max(1, (os.cpu_count() or 2) - 1) if args.stress else 0
    measure(args.runner.resolve() if args.runner else None, args.rounds, workers, args.simulator)

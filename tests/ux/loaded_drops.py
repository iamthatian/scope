"""Run a disposable native drag fixture under bounded CPU contention."""
import os
import subprocess
import sys


def main():
    count = int(os.environ["HARU_DROP_WORKERS"])
    if not 1 <= count < (os.cpu_count() or 1):
        sys.exit("Choose fewer HARU_DROP_WORKERS than logical CPUs")
    workers = []
    try:
        for _ in range(count):
            workers.append(subprocess.Popen([sys.executable, "-c",
                "import math,time\nend=time.monotonic()+120\nwhile time.monotonic()<end: math.sqrt(47)"]))
        result = subprocess.call(sys.argv[1:])
        if any(w.poll() is not None for w in workers):
            sys.exit("Load expired during measurement. Reduce HARU_DROP_SAMPLES.")
        return result
    finally:
        for worker in workers:
            worker.terminate()
        for worker in workers:
            worker.wait()


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/python3
"""Daily Haru build-cache maintenance. Preview by default, --apply to prune."""
import argparse
import fcntl
import os
import plistlib
import shutil
import subprocess
import time
from contextlib import ExitStack
from pathlib import Path

GIB = 1024 ** 3
DAY = 86400
LIMITS = {"Cargo": 30, "Xcode": 12}
CARGO = ("deps", "build", ".fingerprint", "incremental")
XCODE = ("Build/Intermediates.noindex", "ModuleCache.noindex", "Index.noindex",
         "CompilationCache.noindex", "SDKExplicitPrecompiledModules", "SDKStatCaches.noindex")
PROJECTS = {"Haru.xcodeproj", "HaruPhone.xcodeproj", "Haru.xcworkspace"}


def directory(path):
    return path.is_dir() and path.resolve() == path and not path.is_mount()


def local_roots(build, depth=4):
    if not directory(build):
        return
    yield build
    if not depth or (build / "CACHEDIR.TAG").exists():
        return
    for child in build.iterdir():
        if child.name.startswith(".") or child.name in ("Build", "SourcePackages", "Logs"):
            continue
        if child.suffix in (".app", ".xcarchive", ".noindex", ".bundle", ".framework", ".dSYM"):
            continue
        if child.is_dir() and not child.is_symlink():
            yield from local_roots(child, depth - 1)


def groups(root, derived):
    for base in [root / "target", *local_roots(root / "build"),
                 *derived.glob("Haru*-*")]:
        if not directory(base):
            continue
        tag = base / "CACHEDIR.TAG"
        if tag.is_file() and not tag.is_symlink() and base.parent != derived:
            with tag.open("rb") as stream:
                if not stream.read(160).startswith(b"Signature: 8a477f597d28d172789f06886806bc55\n# This file is a cache directory tag created by cargo."):
                    continue
            for target in [base, *base.glob("*-apple-*")]:
                for mode in ("debug", "release"):
                    profile = target / mode
                    if directory(profile) and (profile / ".cargo-lock").is_file():
                        yield "Cargo", profile, CARGO
        info = base / "info.plist"
        if info.is_file() and not info.is_symlink():
            try:
                with info.open("rb") as stream:
                    project = Path(plistlib.load(stream)["WorkspacePath"])
            except (ValueError, KeyError, TypeError, plistlib.InvalidFileException):
                continue
            if project.name in PROJECTS and root in project.resolve().parents:
                yield "Xcode", base, XCODE


def measure(paths):
    size = newest = 0
    def fail(error):
        raise error
    for path in paths:
        for folder, dirs, files in os.walk(path, onerror=fail):
            newest = max(newest, os.stat(folder).st_mtime)
            for name in files:
                stat = os.lstat(os.path.join(folder, name))
                size += stat.st_blocks * 512
                newest = max(newest, stat.st_mtime)
    return newest, size


def processes():
    return {Path(line.strip()).name for line in
            subprocess.check_output(["/bin/ps", "-Aco", "comm="], text=True).splitlines()}


def busy():
    return bool(processes().intersection({"cargo", "rustc", "xcodebuild", "swiftc", "swift-frontend",
                                          "clang", "clang++", "ld", "swift-build", "swift-test"}))


def in_use(base):
    # Xcode can stay open for weeks. Protect the DerivedData trees it has open.
    result = subprocess.run(["/usr/sbin/lsof", "-nP", "-Fn", "-c", "Xcode",
                             "-c", "XCBBuildService", "-c", "SourceKit"],
                            stdout=subprocess.PIPE, text=True, errors="replace")
    if result.returncode:
        return "Xcode" in processes()
    return any(line.startswith(f"n{base}/") for line in result.stdout.splitlines())


def prune(kind, base, paths):
    with ExitStack() as locks:
        if kind == "Cargo":
            for name in (".cargo-lock", ".cargo-build-lock", ".cargo-artifact-lock"):
                lock = base / name
                if lock.exists():
                    handle = locks.enter_context(lock.open("rb"))
                    fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
        elif in_use(base):
            return False
        if busy() or any(not directory(path) for path in paths):
            return False
        for path in paths:
            shutil.rmtree(path)
    return True


def run(root, derived, apply):
    print(time.strftime("%Y-%m-%d %H:%M"), "apply" if apply else "preview", root)
    if not (root / "Cargo.toml").is_file() or not (root / "apple/Haru.xcworkspace").is_dir():
        raise SystemExit("Haru workspace unavailable")
    deferred = False
    inventory = list(groups(root, derived))
    for kind, limit in LIMITS.items():
        if apply and busy():
            print(kind, "deferred while tools are running")
            deferred = True
            continue
        rows = []
        for category, base, names in inventory:
            if category != kind:
                continue
            paths = [base / name for name in names if directory(base / name)]
            if paths:
                try:
                    newest, size = measure(paths)
                    if kind == "Xcode":
                        newest = max(newest, (base / "info.plist").stat().st_mtime)
                    rows.append((newest, size, base, paths))
                except OSError as error:
                    print("Skipped", base, error)
        total = sum(row[1] for row in rows)
        print(f"{kind} managed {total/GIB:.2f} GiB, soft limit {limit} GiB")
        for newest, size, base, paths in sorted(rows):
            age = time.time() - newest
            if age < DAY or (age < 14 * DAY and total <= limit * GIB):
                continue
            try:
                if apply and not prune(kind, base, paths):
                    print("Deferred", base)
                    deferred = True
                    continue
                print("Pruned" if apply else "Would prune", f"{size/GIB:.2f} GiB", base)
                total -= size
            except BlockingIOError:
                print("Deferred while locked", base)
                deferred = True
            except OSError as error:
                print("Skipped", base, error)
    return deferred


def maintain(root, derived, apply, retry_busy):
    # launchd runs only one instance of this job, including during the wait.
    while run(root, derived, apply) and retry_busy:
        print("Build artifacts in use. Retrying in one hour.", flush=True)
        time.sleep(3600)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--apply", action="store_true")
    parser.add_argument("--retry-busy", action="store_true",
                        help="Retry deferred cleanup hourly until no work is blocked")
    parser.add_argument("--workspace", type=Path, default=Path(__file__).resolve().parents[1])
    args = parser.parse_args()
    maintain(args.workspace.resolve(), Path.home() / "Library/Developer/Xcode/DerivedData",
             args.apply, args.retry_busy)

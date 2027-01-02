#!/usr/bin/env python3
"""Reject new unmanaged macOS interaction paths, including untracked Swift files."""
import re
import subprocess
import sys
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BASE = sys.argv[1] if len(sys.argv) > 1 else "HEAD"
RULES = {
    "event monitor": r"\bNSEvent\.addLocalMonitorForEvents\b",
    "cursor stack": r"\bNSCursor(?:\.\w+)?\.(?:push|pop)\(",
    "raw tooltip": r"\.addToolTip\(|\.toolTip\s*=(?!=)\s*(?!\s*nil\b)|\.help\(",
    "tooltip host": r"\.(?:haruTooltipHost|HaruTooltipHostModifier)\(",
    "Escape interception": r"keyCode\s*==\s*53\b|case 53:|\.onExitCommand\b|\.onKeyPress\(\.escape",
}
# Only the policy and native mounting boundary may add these paths.
EXCEPTIONS = {
    "apple/Packages/HaruInteraction/Ownership/InteractionContext.swift": {"Escape interception"},
    "apple/Packages/HaruPresentation/Modals/NativeModalHost.swift": {"tooltip host"},
    "apple/Packages/HaruInteraction/Pointer/HaruHover.swift": {"event monitor"},
}


def git(*args):
    return subprocess.check_output(["git", *args], cwd=ROOT).decode()


def inventory(source):
    for number, line in enumerate(source.splitlines(), 1):
        code = line.partition("//")[0]
        for name, pattern in RULES.items():
            for _ in re.finditer(pattern, code):
                yield name, number


def main():
    tracked = set(git("ls-tree", "-r", "--name-only", BASE, "apple").splitlines())
    changed = set(git("diff", "--name-only", BASE, "--", "apple").splitlines())
    changed.update(git("ls-files", "--others", "--exclude-standard", "--", "apple").splitlines())
    # A source move preserves the old file's budgets. Match deleted tracked
    # files by unique basename so reorganizing directories does not look like
    # newly introduced interaction policy.
    deleted_by_name = {}
    for old in tracked:
        if old.endswith(".swift") and not (ROOT / old).exists():
            deleted_by_name.setdefault(Path(old).name, []).append(old)
    errors = 0
    for path in sorted(changed):
        file = ROOT / path
        if not path.endswith(".swift") or not file.is_file():
            continue
        baseline = path if path in tracked else None
        if baseline is None:
            moved = deleted_by_name.get(Path(path).name, [])
            if len(moved) == 1:
                baseline = moved[0]
        old = git("show", f"{BASE}:{baseline}") if baseline else ""
        budget = Counter(name for name, _ in inventory(old))
        # One root can be legitimate in a new scene or sheet. Additional
        # registrations in the same file need review.
        budget["tooltip host"] = max(1, budget["tooltip host"])
        for name, line in inventory(file.read_text()):
            budget[name] -= 1
            if budget[name] < 0 and name not in EXCEPTIONS.get(path, set()):
                print(f"{path}:{line}: review new {name} against INTERACTION.md")
                errors += 1
    return int(errors != 0)


if __name__ == "__main__":
    sys.exit(main())

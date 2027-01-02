#!/usr/bin/env python3
"""Enforce native UI boundaries. Use --strict to check every Mac and phone source."""
import argparse
import re
from pathlib import Path

APPLE = Path(__file__).resolve().parents[1] / "apple"
NATIVE = (
    "Share",
    "Apps/Tasks/Navigation/TaskToolbar.swift",
    "Packages/HaruCloudKit",
    "Packages/HaruCoreBridge",
    "Packages/HaruDocument",
    "Packages/HaruPlatform",
    "Packages/HaruEditor/EditorContextActions.swift",
    "Packages/HaruEditor/ListTextView.swift",
    "Packages/HaruEditor/PencilSheet.swift",
    "Packages/HaruEditor/SelectionBar.swift",
    "Packages/HaruComponents/Attachments/ImageLightbox.swift",
    "Apps/Tasks/Features/Board/PhoneBoardCard.swift",
    "Apps/Tasks/Features/Matrix/PhoneMatrixRow.swift",
    "Apps/Tasks/Features/List/PhoneTaskCells.swift",
    "Apps/Tasks/Features/Board/TaskBoardPanels.swift",
    "Packages/HaruPresentation/Tooltips/TooltipBubble.swift",
    "Packages/HaruPresentation/Tooltips/TooltipContent.swift",
    "Packages/HaruComponents/Editor/WritingAction.swift",
    "Phone/RecordViewport.swift",
    "Phone/SupplementViewport.swift",
)
HOSTED_CELL = re.compile(r"\bUIHostingConfiguration\b")
SWIFTUI = re.compile(
    r"\b(?:SwiftUI|AnyView|ViewBuilder|FileDocument|Binding|EnvironmentValues|NSHostingView|"
    r"(?:NS|UI)HostingController|UIHostingConfiguration|(?:NS|UI)View(?:Controller)?Representable)\b"
    r"|@(?:State|StateObject|ObservedObject|Environment|EnvironmentObject|AppStorage|SceneStorage|FocusState)\b"
    r"|\b(?:some|any)\s+View\b|:\s*(?:View|ViewModifier|App|Scene|Commands)\b"
)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--strict", action="store_true", help="require native UI across all app sources")
    args = parser.parse_args()
    violations = 0
    for path in sorted(APPLE.rglob("*.swift")):
        relative = path.relative_to(APPLE)
        if relative.parts[0] in ("Watch", "Widgets"):
            continue
        native = args.strict or any(relative == Path(scope) or Path(scope) in relative.parents for scope in NATIVE)
        pattern = SWIFTUI if native else HOSTED_CELL
        for number, line in enumerate(path.read_text().splitlines(), 1):
            match = pattern.search(line.partition("//")[0])
            if match:
                print(f"apple/{relative}:{number}: unexpected {match.group().strip()}")
                violations += 1
                break
    if violations:
        raise SystemExit(f"Native UI check failed in {violations} files")
    print("PASS native UI boundaries")


if __name__ == "__main__":
    main()

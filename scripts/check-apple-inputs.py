#!/usr/bin/env python3
"""Flag app-owned native selectors. Use --inventory to review other input surfaces."""
import argparse
import re
from collections import Counter
from pathlib import Path

APPLE = Path(__file__).resolve().parents[1] / "apple"
# LibraryActions also supplies the system File menu. The writing editor
# reads AppKit's text services as data for the Haru action list.
SYSTEM_MENUS = {
    "Packages/HaruComponents/Settings/LibrarySettings.swift": "struct LibraryActions",
    "Apps/Tasks/Workspace/TaskUtilities.swift": "struct TaskWorkspaceCommands",  # macOS View menu
}
PRIMITIVES = {
    # Shared button menus and submenus. Feature code still goes through NativeChoice.
    **{api: "Packages/HaruComponents/Pickers/NativeChoice.swift" for api in (
        "NSMenu", "NSMenuItem", "UIMenu", "showsMenuAsPrimaryAction"
    )},
    "NSSegmentedControl": "Packages/HaruComponents/Controls/NativePanel.swift",
    "UISegmentedControl": "Packages/HaruComponents/Controls/NativePanel.swift",
    "Slider": "Packages/HaruComponents/Inputs/HaruNumericInputs.swift",
    "ColorPicker": "Packages/HaruComponents/Pickers/HaruVisualPickers.swift",
}
SELECTORS = set(PRIMITIVES) | set("""
    Menu MenuButton contextMenu UIMenu UIContextMenuInteraction NSMenu NSMenuItem
    Picker Stepper DatePicker MultiDatePicker NSPopUpButtonCell
    NSPopUpButton NSComboBox NSComboBoxCell NSSegmentedControl NSDatePicker
    NSStepper NSSlider NSColorWell UIPickerView UIDatePicker
    UISegmentedControl UIStepper UISlider UIColorWell UIColorPickerViewController
    showsMenuAsPrimaryAction menuStyle menuIndicator pickerStyle datePickerStyle toolbarTitleMenu
""".split())
# These pages and their secondary sheets use the shared Haru controls. Keep the
# primitives in the shared controls themselves so they can retain native semantics.
SETTINGS_VIEWS = {
    f"Packages/HaruComponents/Settings/{stem}.swift"
    for stem in """
        LibrarySettings SettingsPage DataSettings TagSettingsView ArchiveExchange
        TextExchange BackupControls ProtectionControls SyncSecurityControls PrintExport
    """.split()
} | {
    "Packages/HaruPresentation/Confirmations/ConfirmationPresenter.swift",
    "Packages/HaruPresentation/Confirmations/ConfirmationView.swift",
}
SETTINGS_INPUTS = {"Button", "Toggle", "TextField", "SecureField", "DisclosureGroup", "confirmationDialog"}
REVIEW = SETTINGS_INPUTS | set("""
    TextField SecureField TextEditor Toggle PhotosPicker ShareLink
    NSTextField NSSecureTextField NSSearchField NSTextView UITextField UITextView NSPopover
    UISwitch NSSwitch UISearchBar searchable confirmationDialog MenuBarExtra
    toggleStyle textFieldStyle NSOpenPanel NSSavePanel NSColorPanel
    fileImporter fileExporter photosPicker
""".split())
TOKEN = re.compile(
    r'//[^\n]*|/\*.*?\*/|""".*?"""|"(?:\\.|[^"\\])*"|'
    r'(?P<scope>\b(?:struct|func)\s+\w+)|(?P<brace>[{}])|'
    r'(?P<api>\b(?:' + '|'.join(sorted(SELECTORS | REVIEW)) + r')\b)', re.S
)


def audit(path):
    name = path.relative_to(APPLE).as_posix()
    source = path.read_text()
    stack = []
    pending = None
    for match in TOKEN.finditer(source):
        if match["scope"]:
            pending = match["scope"]
        elif match["brace"] == "{":
            stack.append(pending)
            pending = None
        elif match["brace"] == "}":
            if stack:
                stack.pop()
        elif api := match["api"]:
            if api == "NSMenu" and source.startswith(
                (".didBeginTrackingNotification", ".didEndTrackingNotification"), match.end()
            ):
                continue
            if api == "searchable" and not re.match(r"\s*\(", source[match.end():]):
                continue
            allowed = api in REVIEW or PRIMITIVES.get(api) == name
            if api in SETTINGS_INPUTS and (
                name in SETTINGS_VIEWS or "struct JournalLockSettings" in stack
            ):
                allowed = False
            if api == "Menu":
                allowed = SYSTEM_MENUS.get(name, "") in stack
            if api == "NSMenu" and not allowed:
                allowed = name in {
                    "Packages/HaruEditor/EditorContextActions.swift",
                    "Packages/HaruEditor/ListTextView.swift",
                } and not re.match(r"\s*[.(]", source[match.end():])
            if api == "NSMenuItem" and not allowed:
                # The Find panel uses an action sender carrying the finder tag.
                allowed = name == "Packages/HaruEditor/ListTextView.swift" and any(
                    scope in stack for scope in ("func showFind", "func showReplace")
                )
            line = source.count("\n", 0, match.start()) + 1
            yield allowed, api, f"apple/{name}:{line}: {api}"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--inventory", action="store_true", help="include system and editing controls")
    args = parser.parse_args()
    counts = Counter()
    errors = 0
    for path in sorted(APPLE.rglob("*.swift")):
        for allowed, api, location in audit(path):
            counts[api] += 1
            if not allowed:
                errors += 1
                print("Unexpected selector", location)
            elif args.inventory:
                print(location)
    print(" ".join(f"{key}={counts[key]}" for key in sorted(counts)))
    print(f"{errors} unexpected native selectors")
    return int(errors > 0)


if __name__ == "__main__":
    raise SystemExit(main())

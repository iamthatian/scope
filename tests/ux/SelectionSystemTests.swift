import Foundation
import SwiftUI

enum Kind: String, CaseIterable {
  case tasks = "Tasks"
  case notes = "Notes"
  case journal = "Journal"
}

private func check(
  _ condition: Bool, _ message: String, file: StaticString = #file, line: UInt = #line
) {
  if !condition {
    fputs("FAIL \(file):\(line): \(message)\n", stderr)
    exit(1)
  }
}

@main
@MainActor
struct SelectionSystemTests {
  static func main() {
    testFilteringAndStableOrdering()
    testKeyboardNavigationSkipsDisabledAndWraps()
    testHighlightReconciliationOnRenameReorderAndDelete()
    testSingleAndMultiCommitSemantics()
    testClearingOptionalFilter()
    testPresentationCoordinatorPeerAndWindowIsolation()
    print("PASS SelectionSystemTests")
  }

  static func sampleOptions() -> [HaruSelectionOption<String>] {
    [
      .init(id: "p0", title: "None", keywords: ["clear", "default"]),
      .init(id: "p1", title: "Low", subtitle: "Whenever possible"),
      .init(id: "p2", title: "Blocked", isEnabled: false, disabledReason: "Cycle detected"),
      .init(id: "p3", title: "Medium", keywords: ["normal"]),
      .init(id: "p4", title: "High", subtitle: "Urgent work", keywords: ["p1", "critical"]),
    ]
  }

  static func testFilteringAndStableOrdering() {
    let options = sampleOptions()
    var state = HaruSelectionState<String>()
    check(state.filteredOptions(from: options).map(\.id) == ["p0", "p1", "p2", "p3", "p4"], "empty query preserves order")

    state.query = "urgent"
    check(state.filteredOptions(from: options).map(\.id) == ["p4"], "matches subtitle")

    state.query = "CRITICAL"
    check(state.filteredOptions(from: options).map(\.id) == ["p4"], "matches keywords case-insensitively")

    state.query = "zzz"
    check(state.filteredOptions(from: options).isEmpty, "no matches returns empty")
  }

  static func testKeyboardNavigationSkipsDisabledAndWraps() {
    let options = sampleOptions()
    var state = HaruSelectionState<String>()
    state.reconcileHighlight(in: options)
    check(state.highlightedID == "p0", "initial highlight is first enabled option")

    state.moveHighlight(by: 1, in: options)
    check(state.highlightedID == "p1", "down moves to p1")

    state.moveHighlight(by: 1, in: options)
    check(state.highlightedID == "p3", "down skips disabled p2")

    state.moveHighlight(by: 1, in: options)
    check(state.highlightedID == "p4", "down moves to p4")

    state.moveHighlight(by: 1, in: options)
    check(state.highlightedID == "p0", "down wraps to p0")

    state.moveHighlight(by: -1, in: options)
    check(state.highlightedID == "p4", "up wraps to last enabled p4")

    state.highlightFirst(in: options)
    check(state.highlightedID == "p0", "highlightFirst picks first enabled")

    state.highlightLast(in: options)
    check(state.highlightedID == "p4", "highlightLast picks last enabled")
  }

  static func testHighlightReconciliationOnRenameReorderAndDelete() {
    var state = HaruSelectionState<String>(committedIDs: ["p3"], highlightedID: "p3")

    // Rename & reorder: stable ID keeps highlight intact
    let reordered: [HaruSelectionOption<String>] = [
      .init(id: "p4", title: "Critical"),
      .init(id: "p3", title: "Normal Renamed"),
      .init(id: "p0", title: "None"),
    ]
    state.reconcileHighlight(in: reordered)
    check(state.highlightedID == "p3", "rename + reorder preserves highlighted ID")

    // Delete highlighted option: falls back to first enabled
    let deleted = reordered.filter { $0.id != "p3" }
    state.reconcileHighlight(in: deleted)
    check(state.highlightedID == "p4", "deleted highlight falls back to first enabled")

    // Reconcile when committed option exists and highlight is nil
    var fresh = HaruSelectionState<String>(committedIDs: ["p0"])
    fresh.reconcileHighlight(in: reordered)
    check(fresh.highlightedID == "p0", "prefers committed visible option when highlight is nil")
  }

  static func testSingleAndMultiCommitSemantics() {
    let options = sampleOptions()
    var single = HaruSelectionState<String>(committedIDs: ["p0"], isPresented: true)

    // Disabled option cannot be committed
    check(single.commitSingle(id: "p2", in: options) == nil, "disabled option rejected")
    check(single.committedIDs == ["p0"] && single.isPresented, "state unchanged on disabled commit")

    // Enabled option commits and dismisses
    check(single.commitSingle(id: "p4", in: options) == "p4", "enabled option commits")
    check(single.committedIDs == ["p4"] && !single.isPresented, "single select closes on commit")

    // Multi-select toggles without dismissing
    var multi = HaruSelectionState<String>(committedIDs: ["p1"], isPresented: true)
    check(multi.toggleMultiple(id: "p2", in: options) == nil, "multi-select rejects disabled")
    check(multi.toggleMultiple(id: "p3", in: options) == ["p1", "p3"], "multi-select adds option")
    check(multi.isPresented, "multi-select stays open after toggle")
    check(multi.toggleMultiple(id: "p1", in: options) == ["p3"], "multi-select removes option")
    check(multi.isPresented, "multi-select stays open after removal")
  }

  static func testClearingOptionalFilter() {
    let options: [HaruSelectionOption<String?>] = [
      .init(id: nil, title: "Any tag"),
      .init(id: "work", title: "Work"),
    ]
    var state = HaruSelectionState<String?>(committedIDs: ["work"], isPresented: true)
    state.reconcileHighlight(in: options)
    state.moveHighlight(by: -1, in: options)
    let result = state.commitHighlighted(multiSelect: false, in: options)
    check(result == .some(nil), "Any tag commits a nil filter value")
    check(state.committedIDs == [nil] && !state.isPresented, "clearing a filter closes its selector")
  }

  static func testPresentationCoordinatorPeerAndWindowIsolation() {
    let windowA = HaruPresentationCoordinator()
    let windowB = HaruPresentationCoordinator()

    windowA.open(peerID: "status")
    windowB.open(peerID: "priority")
    check(windowA.isPeerActive("status"), "windowA tracks status")
    check(windowB.isPeerActive("priority"), "windowB tracks priority independently")

    // Opening another peer in windowA replaces activePeerID in windowA only
    let first = windowA.open(peerID: "labels")
    check(windowA.isPeerActive("labels") && !windowA.isPeerActive("status"), "peer replaces peer in same window")
    check(windowB.isPeerActive("priority"), "windowB unaffected by windowA")

    // Nested presentation does not clobber active peer
    windowA.open(peerID: "custom-color", allowNesting: true)
    check(windowA.isPeerActive("labels"), "nested presentation keeps parent peer active")

    let second = windowA.open(peerID: "labels")
    windowA.close(first)
    check(windowA.isPeerActive("labels"), "late callback cannot close replacement")
    windowA.close(second)
    check(windowA.activePeerID == nil, "closing active peer clears state")
  }
}

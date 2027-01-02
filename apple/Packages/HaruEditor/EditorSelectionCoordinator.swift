import AppKit

struct EditorSelectionSnapshot {
  struct State: Equatable {
    let record: UUID?
    let revision: UInt64
    let ranges: [NSRange]
    let affinity: NSSelectionAffinity
    let tracking, composing, focused, rich, editable: Bool
  }
  struct Endpoints: Equatable {
    let anchor, head: Int
  }
  let endpoints: Endpoints?
  let state: State
  let generation: UInt64
  let typed: BlockSelection?
  let capabilities: SelectionCapabilities?
}

@MainActor final class EditorSelectionCoordinator {
  private(set) var snapshot: EditorSelectionSnapshot?
  let membership = AttachmentMembership()
  var geometry: (SelectionGeometry.Key, SelectionGeometry)?
  var normalizing = false
  var trackingMouse = false
  var gestureAnchor: Int?
  func extensionAnchor(in editor: ListTextView) -> Int? {
    guard editor.selectedRanges.count == 1, !editor.hasMarkedText() else { return nil }
    let range = editor.selectedRange()
    if range.length == 0 { return range.location }
    guard let snapshot, snapshot.state.record == editor.projection.recordID,
      snapshot.state.revision == editor.documentRevision, snapshot.state.ranges == [range]
    else { return nil }
    return snapshot.endpoints?.anchor
  }
  var replayAnchor: Int?
  var trackingNative = false
  var tracking: Bool { trackingMouse || trackingNative }
  var previewing = false
  var generation: UInt64 { snapshot?.generation ?? 0 }
  private var reconciling = false
  private var pending = false

  func reconcile(_ editor: ListTextView, focused: Bool? = nil) {
    guard !normalizing, !previewing, let storage = editor.textStorage else { return }
    if reconciling { pending = true; return }
    reconciling = true
    defer { reconciling = false }
    repeat {
      pending = false
      let state = EditorSelectionSnapshot.State(record: editor.projection.recordID, revision: editor.documentRevision,
        ranges: editor.selectedRanges.map(\.rangeValue), affinity: editor.selectionAffinity, tracking: tracking,
        composing: editor.hasMarkedText(), focused: focused ?? (editor.window?.firstResponder === editor),
        rich: editor.richEditing && !editor.sourceMode, editable: editor.isEditable)
      guard snapshot?.state != state else { continue }
      let settled = !state.composing && !state.tracking
      let typed = settled && state.rich ? SelectionProjection.resolve(ranges: state.ranges, in: storage) : nil
      let selection = state.ranges.first
      // Large selections resolve their full command mask on demand, never on drag.
      let capabilities = typed != nil && (selection?.length ?? 0) <= 8192
        ? selection.map { SelectionCapabilities($0, in: storage) } : nil
      let extended = state.ranges.contains { $0.length > 0 }
      let repaint = extended || snapshot?.state.ranges.contains { $0.length > 0 } == true
      // Only a known gesture origin establishes direction. Native ranges
      // are sorted and affinity describes line association, not direction.
      var endpoints: EditorSelectionSnapshot.Endpoints?
      if let selection, state.ranges.count == 1, !state.composing {
        if selection.length == 0 {
          endpoints = .init(anchor: selection.location, head: selection.location)
        } else if let anchor = replayAnchor ?? gestureAnchor, anchor == selection.location || anchor == NSMaxRange(selection) {
          endpoints = .init(anchor: anchor, head: anchor == selection.location ? NSMaxRange(selection) : selection.location)
        } else if snapshot?.state.ranges == state.ranges, snapshot?.state.record == state.record,
          snapshot?.state.revision == state.revision {
          endpoints = snapshot?.endpoints
        }
      }
      snapshot = EditorSelectionSnapshot(endpoints: endpoints, state: state, generation: generation &+ 1,
        typed: typed, capabilities: capabilities)
      membership.update(state.focused && !state.composing && extended ? state.ranges : [])
      if repaint { editor.setNeedsDisplay(editor.visibleRect) }
      editor.selectionChanged?()
    } while pending
  }
}

extension ListTextView: AttachmentSelectionOwner {
  var attachmentMembership: AttachmentMembership { selectionCoordinator.membership }
  func reconcileSelection() { selectionCoordinator.reconcile(self) }
}

extension ListTextView {
  /// AppKit sorts selected ranges. Preserve a known gesture's anchor separately
  /// from the upstream/downstream affinity used at a wrapped line boundary.
  func historyBookmark() -> SelectionBookmark {
    let range = selectedRange()
    let affinity: SelectionAffinity = selectionAffinity == .upstream ? .upstream : .downstream
    guard let snapshot = selectionCoordinator.snapshot,
      snapshot.state.revision == documentRevision, snapshot.state.record == projection.recordID,
      snapshot.state.ranges == [range], let endpoints = snapshot.endpoints
    else { return SelectionBookmark(range: range, affinity: affinity) }
    return .text(anchor: DocumentPosition(offset: endpoints.anchor),
      head: DocumentPosition(offset: endpoints.head), affinity: affinity)
  }

  func restoreHistorySelection(_ bookmark: SelectionBookmark) {
    guard let range = bookmark.nsRange, let storage = textStorage, NSMaxRange(range) <= storage.length else { return }
    guard case .text(let anchor, _, let affinity) = bookmark else {
      setSelectedRange(range)
      return
    }
    selectionCoordinator.replayAnchor = anchor.offset
    setSelectedRanges([NSValue(range: range)], affinity: affinity == .upstream ? .upstream : .downstream,
      stillSelecting: false)
  }
}

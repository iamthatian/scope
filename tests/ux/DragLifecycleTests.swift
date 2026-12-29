#if TASKS && os(macOS)
import AppKit
import Foundation

private final class TestCardView: NSView {
  override var isFlipped: Bool { true }
  override func draw(_ dirtyRect: NSRect) {
    NSColor.systemBlue.setFill()
    dirtyRect.fill()
  }
}

private final class MockDraggingInfo: NSObject, NSDraggingInfo {
  var capturedView: NSView? = NSView()
  var capturedFrames: [NSRect] = []
  var animatesToDestination: Bool = false
  var draggingDestinationWindow: NSWindow? { nil }
  var draggingSourceOperationMask: NSDragOperation { .move }
  var draggingLocation: NSPoint { .zero }
  var draggedImageLocation: NSPoint { .zero }
  var draggedImage: NSImage? { nil }
  var draggingPasteboard: NSPasteboard { .general }
  var draggingSource: Any? { nil }
  var draggingSequenceNumber: Int { 1 }
  var draggingFormation: NSDraggingFormation = .default
  var numberOfValidItemsForDrop: Int = 1
  var springLoadingHighlight: NSSpringLoadingHighlight { .none }

  func slideDraggedImage(to screenPoint: NSPoint) {}
  func resetSpringLoading() {}

  func enumerateDraggingItems(
    options enumOpts: NSDraggingItemEnumerationOptions = [],
    for view: NSView?,
    classes classArray: [AnyClass],
    searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
    using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
  ) {
    capturedView = view
    let item = NSDraggingItem(pasteboardWriter: NSPasteboardItem())
    var stop: ObjCBool = false
    block(item, 0, &stop)
    capturedFrames.append(item.draggingFrame)
  }
}

@MainActor
private func testSettleDraggingItemsUsesScreenCoordinatesAndPadding() {
  let drag = DragSessionCoordinator.shared
  drag.endDrag(committed: false)
  let info = MockDraggingInfo()
  let target = NSRect(x: 420, y: 260, width: 254, height: 126)

  settleDraggingItems(info, toScreen: target, padding: 10)

  precondition(info.animatesToDestination, "settleDraggingItems must enable animatesToDestination")
  precondition(info.capturedView == nil, "enumerateDraggingItems must pass nil view for screen coordinates")
  precondition(info.capturedFrames.count == 1)
  let settled = info.capturedFrames[0]
  precondition(abs(settled.origin.x - 410) < 0.01 && abs(settled.origin.y - 250) < 0.01,
    "Settled frame origin should expand outward by shadow padding, got \(settled)")
  precondition(abs(settled.width - 274) < 0.01 && abs(settled.height - 146) < 0.01,
    "Settled frame size should match padded preview size 1:1, got \(settled)")
}

@MainActor
private func testBitmapToPointPreviewContract() {
  NativeDragPreview.resetFallbackCount()
  let card = TestCardView(frame: NSRect(x: 0, y: 0, width: 254, height: 126))

  guard let image2x = NativeDragPreview.snapshot(of: card, padding: 10, cornerRadius: 10, scale: 2) else {
    fatalError("2x snapshot returned nil")
  }
  precondition(abs(image2x.size.width - 274) < 0.5 && abs(image2x.size.height - 146) < 0.5,
    "2x logical size mismatch: \(image2x.size)")
  var rect2x = NSRect(origin: .zero, size: image2x.size)
  guard let cg2x = image2x.cgImage(forProposedRect: &rect2x, context: nil, hints: nil) else {
    fatalError("2x snapshot missing CGImage")
  }
  precondition(cg2x.width == 548 && cg2x.height == 292,
    "2x pixel dimensions mismatch: \(cg2x.width)x\(cg2x.height)")

  guard let image1x = NativeDragPreview.snapshot(of: card, padding: 10, cornerRadius: 10, scale: 1) else {
    fatalError("1x snapshot returned nil")
  }
  precondition(abs(image1x.size.width - 274) < 0.5 && abs(image1x.size.height - 146) < 0.5,
    "1x logical size mismatch: \(image1x.size)")
  var rect1x = NSRect(origin: .zero, size: image1x.size)
  guard let cg1x = image1x.cgImage(forProposedRect: &rect1x, context: nil, hints: nil) else {
    fatalError("1x snapshot missing CGImage")
  }
  precondition(cg1x.width == 274 && cg1x.height == 146,
    "1x pixel dimensions mismatch: \(cg1x.width)x\(cg1x.height)")

  // Sub-rect snapshot (list row excluding selection gutter).
  let rowView = TestCardView(frame: NSRect(x: 0, y: 0, width: 420, height: 34))
  let leading = TaskLeadingLayout(showsPriority: true)
  let visual = leading.visualRect(depth: 1, width: 420, y: 0, height: 34)
  guard let subImage = NativeDragPreview.snapshot(of: rowView, rect: visual, padding: 10, scale: 2) else {
    fatalError("Sub-rect snapshot returned nil")
  }
  precondition(abs(subImage.size.width - (visual.width + 20)) < 0.5
    && abs(subImage.size.height - (visual.height + 20)) < 0.5,
    "Sub-rect logical size mismatch: \(subImage.size) vs \(visual.size)")
  precondition(NativeDragPreview.fallbackCount == 0, "Live snapshot should not trigger fallback")
}

@MainActor
private func testTaskLeadingVisualGeometry() {
  let layout = TaskLeadingLayout(showsPriority: true)
  let gutterRightEdge = TaskRowMetrics.selectionCenterX + TaskRowMetrics.selectionGlyph / 2
  let start0 = layout.visualStartX(depth: 0)
  let start1 = layout.visualStartX(depth: 1)
  let start2 = layout.visualStartX(depth: 2)

  precondition(start0 == layout.priorityX(depth: 0) - 4, "visualStartX must start 4pt before priorityX")
  precondition(start0 > gutterRightEdge, "Hover/visual bounds must not extend into selection checkbox gutter")
  precondition(abs((start1 - start0) - TaskRowMetrics.indentation) < 0.01, "Depth 1 must shift by indentation")
  precondition(abs((start2 - start1) - TaskRowMetrics.indentation) < 0.01, "Depth 2 must shift by indentation")

  let rect = layout.visualRect(depth: 1, width: 500, y: 4, height: 34)
  precondition(abs(rect.minX - start1) < 0.01)
  precondition(abs(rect.maxX - (500 - TaskRowMetrics.rowHighlightInset)) < 0.01)
  precondition(abs(rect.height - 34) < 0.01)
}

@MainActor
private func testTokenSafeSessionCleanup() {
  let drag = DragSessionCoordinator.shared
  let controller = MacDragController.shared
  drag.endDrag(committed: false)

  let taskA = UUID()
  let taskB = UUID()
  let objA = NSObject()
  let objB = NSObject()
  let keyA = ObjectIdentifier(objA)
  let keyB = ObjectIdentifier(objB)
  var endedA = false
  var endedB = false

  drag.beginTaskDrag(ids: [taskA], sourceKind: .listRow)
  drag.localPayload = "A"
  let tokenA = drag.session
  controller.registerActiveSessionForTesting(key: keyA, token: tokenA) { _ in
    endedA = true
    drag.endDrag(committed: false, session: tokenA)
  }

  drag.beginTaskDrag(ids: [taskB], sourceKind: .listRow)
  drag.localPayload = "B"
  let tokenB = drag.session
  controller.registerActiveSessionForTesting(key: keyB, token: tokenB) { ok in
    endedB = true
    drag.endDrag(committed: ok, session: tokenB)
  }

  // Delayed callback from session A arrives after session B started.
  controller.completeSession(key: keyA, committed: false)
  precondition(!endedA, "Delayed session A callback must not run after session B started")
  precondition(drag.localPayload == "B", "Session A callback must not clear session B payload")
  precondition(drag.activeTaskIDSet == [taskB], "Session A callback must not clear session B tasks")

  // Now session B finishes normally.
  controller.completeSession(key: keyB, committed: true)
  precondition(endedB, "Session B callback must run when session B finishes")
  precondition(drag.activeTaskIDSet.isEmpty && drag.localPayload == nil && drag.phase == .idle)
}

@MainActor
private func testPresentationScopedSourceVisibility() {
  let drag = DragSessionCoordinator.shared
  drag.endDrag(committed: false)

  let paneAObj = NSObject()
  let paneBObj = NSObject()
  let paneA = DropPresentationID(windowID: 1, paneID: ObjectIdentifier(paneAObj), surface: "list")
  let paneB = DropPresentationID(windowID: 1, paneID: ObjectIdentifier(paneBObj), surface: "list")
  let taskID = UUID()

  drag.beginTaskDrag(ids: [taskID], itemHeight: 34, itemWidth: 320, sourceKind: .listRow, sourceScope: paneA)
  precondition(drag.isSourceSuppressed(taskID, in: paneA), "Owning pane must suppress source")
  precondition(!drag.isSourceSuppressed(taskID, in: paneB), "Unrelated split pane must NOT suppress source")
  precondition(drag.suppressedSourceTaskIDs(in: paneB).isEmpty)

  drag.cancelDrag()
  precondition(!drag.isSourceSuppressed(taskID, in: paneA), "Cancellation must restore source visibility")
  precondition(drag.phase == .idle)
}

@MainActor
private func testPreBeginGeometryCapture() {
  let drag = DragSessionCoordinator.shared
  drag.endDrag(committed: false)

  let view = TestCardView(frame: NSRect(x: 0, y: 0, width: 254, height: 126))
  let down = NSEvent.mouseEvent(
    with: .leftMouseDown,
    location: NSPoint(x: 60, y: 40),
    modifierFlags: [],
    timestamp: 0,
    windowNumber: 0,
    context: nil,
    eventNumber: 0,
    clickCount: 1,
    pressure: 1
  )!
  let captured = DragSessionCoordinator.measurePreviewGeometry(
    view: view,
    contentRect: view.bounds,
    snapshotSize: CGSize(width: 274, height: 146),
    downEvent: down
  )
  // Simulate source view collapsing after onBegin.
  view.frame.size.height = 0.5
  drag.beginTaskDrag(ids: [UUID()], sourceKind: .boardCard)
  drag.applyPreviewGeometry(captured)

  precondition(drag.previewGeometry?.sourceSize == CGSize(width: 254, height: 126))
  precondition(drag.previewGeometry?.imagePadding == 10)
  precondition(drag.draggedItemHeight == 126 && drag.draggedItemWidth == 254)
  drag.endDrag(committed: false)
}

@MainActor
private func testStalePendingHeightCleared() {
  var heights: [Int: CGFloat] = [2: 34]
  var pending: [Int: CGFloat] = [:]

  func sync(row: Int, desired: CGFloat) {
    let committed = heights[row] ?? 34
    if abs(committed - desired) <= 0.01 {
      pending.removeValue(forKey: row)
    } else {
      pending[row] = desired
    }
  }

  // Pointer enters row 2 -> gap expands desired height to 68.
  sync(row: 2, desired: 68)
  precondition(pending[2] == 68)
  // Pointer leaves before layout runs -> desired returns to committed 34.
  sync(row: 2, desired: 34)
  precondition(pending[2] == nil, "Stale pending height must be removed when desired matches committed")
  heights.merge(pending) { _, new in new }
  precondition(heights[2] == 34)
}

@main
struct DragLifecycleTests {
  @MainActor
  static func main() {
    _ = NSApplication.shared
    testSettleDraggingItemsUsesScreenCoordinatesAndPadding()
    testBitmapToPointPreviewContract()
    testTaskLeadingVisualGeometry()
    testTokenSafeSessionCleanup()
    testPresentationScopedSourceVisibility()
    testPreBeginGeometryCapture()
    testStalePendingHeightCleared()
    print("All drag lifecycle regression tests passed!")
  }
}
#endif

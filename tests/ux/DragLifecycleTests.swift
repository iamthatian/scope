#if TASKS && os(macOS)
import AppKit
import Foundation
import SwiftUI

private final class Synthetic300x100View: NSView {
  override var isFlipped: Bool { true }
  override func draw(_ dirtyRect: NSRect) {
    NSColor.systemBlue.setFill()
    bounds.fill()
    NSColor.white.setStroke()
    let border = NSBezierPath(rect: bounds.insetBy(dx: 2, dy: 2))
    border.lineWidth = 4
    border.stroke()
  }
}

private final class MockDraggingInfo: NSObject, NSDraggingInfo {
  var capturedView: NSView? = NSView()
  var capturedFrames: [NSRect] = []
  var animatesToDestination: Bool = false
  var mockLocation: NSPoint = .zero
  var mockWindow: NSWindow?
  var draggingDestinationWindow: NSWindow? { mockWindow }
  var draggingSourceOperationMask: NSDragOperation { .move }
  var draggingLocation: NSPoint { mockLocation }
  var draggedImageLocation: NSPoint { mockLocation }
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

/// Measures the bounding box of actually painted (non-transparent) pixels in
/// points, verifying the visible content inside the snapshot was not shrunk.
private func paintedContentSizeInPoints(_ image: NSImage, alphaThreshold: UInt8 = 40) -> CGSize {
  var rect = NSRect(origin: .zero, size: image.size)
  guard let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return .zero }
  let w = cg.width, h = cg.height
  guard w > 0, h > 0 else { return .zero }
  let scaleX = CGFloat(w) / max(1, image.size.width)
  let scaleY = CGFloat(h) / max(1, image.size.height)
  var pixels = [UInt8](repeating: 0, count: w * h * 4)
  guard let ctx = CGContext(
    data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
    space: CGColorSpaceCreateDeviceRGB(),
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
  ) else { return .zero }
  ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
  var minX = w, minY = h, maxX = -1, maxY = -1
  for y in 0..<h {
    for x in 0..<w {
      if pixels[(y * w + x) * 4 + 3] > alphaThreshold {
        if x < minX { minX = x }
        if x > maxX { maxX = x }
        if y < minY { minY = y }
        if y > maxY { maxY = y }
      }
    }
  }
  guard maxX >= minX, maxY >= minY else { return .zero }
  return CGSize(
    width: CGFloat(maxX - minX + 1) / scaleX,
    height: CGFloat(maxY - minY + 1) / scaleY
  )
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
private func testPreviewPipelineAcrossSurfaces() {
  NativeDragPreview.resetFallbackCount()
  let window = NSWindow(
    contentRect: NSRect(x: 100, y: 100, width: 760, height: 500),
    styleMask: [.titled, .closable],
    backing: .buffered,
    defer: false
  )
  let root = NSView(frame: NSRect(x: 0, y: 0, width: 760, height: 500))
  window.contentView = root

  // 1. Controlled synthetic 300x100 view through production MacDragController.startDrag
  let synthetic = Synthetic300x100View(frame: NSRect(x: 40, y: 320, width: 300, height: 100))
  root.addSubview(synthetic)
  synthetic.displayIfNeeded()

  guard let synImage = NativeDragPreview.snapshot(
    of: synthetic, padding: 10, cornerRadius: 8,
    surface: NSColor.windowBackgroundColor, shadow: true, scale: 2
  ) else { fatalError("Synthetic snapshot failed") }

  precondition(abs(synImage.size.width - 320) < 1 && abs(synImage.size.height - 120) < 1,
    "Synthetic logical size mismatch: \(synImage.size)")
  let synPainted = paintedContentSizeInPoints(synImage)
  precondition(synPainted.width >= 299 && synPainted.height >= 99,
    "Synthetic visible painted content shrunk! got \(synPainted)")

  var capturedStages: [MacDragController.DragPipelineSnapshot] = []
  MacDragController.shared.diagnosticHandler = { capturedStages.append($0) }
  defer { MacDragController.shared.diagnosticHandler = nil }

  let down = NSEvent.mouseEvent(
    with: .leftMouseDown,
    location: NSPoint(x: 120, y: 370),
    modifierFlags: [],
    timestamp: ProcessInfo.processInfo.systemUptime,
    windowNumber: window.windowNumber,
    context: nil,
    eventNumber: 1,
    clickCount: 1,
    pressure: 1
  )!
  MacDragController.shared.startDrag(
    text: "task:synthetic",
    preview: synImage,
    anchorView: synthetic,
    sourceView: synthetic,
    sourceContentRect: synthetic.bounds,
    downEvent: down,
    currentEvent: down,
    onBegin: {
      // Simulate source view collapsing after onBegin.
      synthetic.frame.size.height = 0.5
      DragSessionCoordinator.shared.beginTaskDrag(ids: [UUID()], itemHeight: 100, itemWidth: 300, sourceKind: .boardCard)
    },
    onEnd: { DragSessionCoordinator.shared.endDrag(committed: $0) }
  )
  let stage3 = capturedStages.first { $0.stage == "stage3-item" }
  precondition(stage3 != nil, "Stage 3 diagnostic must be emitted")
  precondition(abs((stage3?.draggingFrame.width ?? 0) - 320) < 1
    && abs((stage3?.draggingFrame.height ?? 0) - 120) < 1,
    "Stage 3 draggingFrame shrunk: \(String(describing: stage3?.draggingFrame))")
  precondition(stage3?.componentFrames.first.map { abs($0.width - 320) < 1 && abs($0.height - 120) < 1 } == true,
    "Stage 3 component frame shrunk: \(String(describing: stage3?.componentFrames))")
  DragSessionCoordinator.shared.endDrag(committed: false)

  // 2. Real AppKitTaskCell preview (List surface)
  let w = TaskList()
  let task = Todo(title: "Haru Tasks — Consolidated planning", taskDate: TaskDate(.now), revision: 1)
  let section = TaskSection(day: nil, label: "Today", stage: nil, listID: nil, rows: [task], habits: [])
  let style = TaskCellStyle(BoardStyle(displayScale: 2, dark: false, rtl: false))
  let cell = AppKitTaskCell(frame: NSRect(x: 0, y: 200, width: 640, height: 34))
  root.addSubview(cell)
  cell.configure(w, row: task, section: section, properties: Set(TaskPropertyKey.allCases),
    compactSubtasks: false, flatView: false, width: 640, artwork: AppKitTaskCell.Artwork(), style: style)
  cell.layoutSubtreeIfNeeded()
  cell.displayIfNeeded()

  let leading = TaskLeadingLayout(showsPriority: true)
  let visual = leading.visualRect(depth: 0, width: 640, y: 0, height: 34)
  guard let listPreview = NativeDragPreview.snapshot(
    of: cell, rect: visual, padding: 10, cornerRadius: 7,
    surface: boardColor(HaruColors.surfaceBase),
    outline: NSColor.labelColor.withAlphaComponent(0.08),
    shadow: true, scale: 2
  ) else { fatalError("Real AppKitTaskCell snapshot failed") }
  precondition(abs(listPreview.size.width - (visual.width + 20)) < 1
    && abs(listPreview.size.height - (visual.height + 20)) < 1,
    "List preview logical size mismatch: \(listPreview.size) vs \(visual.size)")
  let listPainted = paintedContentSizeInPoints(listPreview)
  precondition(listPainted.width >= visual.width - 1 && listPainted.height >= visual.height - 1,
    "List preview visible content shrunk: \(listPainted) vs \(visual.size)")

  // 3. Board card surface preview (254x126) & Matrix row surface preview (300x52)
  let boardCard = Synthetic300x100View(frame: NSRect(x: 0, y: 0, width: 254, height: 126))
  guard let boardImg = NativeDragPreview.snapshot(of: boardCard, padding: 10, cornerRadius: 10,
    surface: boardColor(HaruColors.surfaceBase), shadow: true, scale: 2) else {
    fatalError("Board card snapshot failed")
  }
  precondition(abs(boardImg.size.width - 274) < 1 && abs(boardImg.size.height - 146) < 1)
  let boardPainted = paintedContentSizeInPoints(boardImg)
  precondition(boardPainted.width >= 253 && boardPainted.height >= 125,
    "Board preview visible content shrunk: \(boardPainted)")

  let matrixRow = Synthetic300x100View(frame: NSRect(x: 0, y: 0, width: 300, height: 52))
  guard let matrixImg = NativeDragPreview.snapshot(of: matrixRow, padding: 10, cornerRadius: 7,
    surface: boardColor(HaruColors.surfaceSidebar), shadow: true, scale: 2) else {
    fatalError("Matrix row snapshot failed")
  }
  precondition(abs(matrixImg.size.width - 320) < 1 && abs(matrixImg.size.height - 72) < 1)
  let matrixPainted = paintedContentSizeInPoints(matrixImg)
  precondition(matrixPainted.width >= 299 && matrixPainted.height >= 51,
    "Matrix preview visible content shrunk: \(matrixPainted)")

  precondition(NativeDragPreview.fallbackCount == 0, "Live snapshots must not increment fallbackCount")
  _ = boardPreview(task)
  precondition(NativeDragPreview.fallbackCount == 1, "Fallback boardPreview must increment fallbackCount")
}

@MainActor
private func testProductionListPresentationAndStress() {
  let drag = DragSessionCoordinator.shared
  drag.endDrag(committed: false)

  let w = TaskList()
  w.browse(.all)
  w.setGrouping(nil)
  // Seed 25 real tasks into the disposable library, including an expanded parent
  // with 2 nested children, so `w.plan.depth`, `w.sections`, and `commitTaskDrop`
  // exercise the full production model.
  var seeded: [Todo] = []
  for i in 0..<23 {
    seeded.append(Todo(title: "Task Row \(i) — Verify Title & Metadata", taskDate: TaskDate(.now), revision: 1))
  }
  let parentTask = seeded[4]
  let childA = Todo(title: "Nested Child A", parentID: parentTask.id.uuidString, revision: 1)
  let childB = Todo(title: "Nested Child B", parentID: parentTask.id.uuidString, revision: 1)
  seeded.append(childA)
  seeded.append(childB)
  _ = try! TaskAccess.create(seeded)
  w.reload()
  w.folded.remove(parentTask.id)
  let sections = w.sections
  precondition(sections.count == 1 && sections[0].rows.count == 25,
    "Expected 1 section with 25 tasks, got \(sections.count) sections / \(sections.first?.rows.count ?? 0) rows")
  let tasks = sections[0].rows
  let parentIndex = tasks.firstIndex(where: { $0.id == parentTask.id })!
  let lastChildID = tasks.last(where: { $0.parentID == parentTask.id.uuidString })!.id

  let surface = TaskTableSurface(
    w: w,
    sections: sections,
    folded: [],
    foldedTasks: [],
    habitsCollapsed: false,
    properties: Set(TaskPropertyKey.allCases),
    compactSubtasks: false,
    flatView: false,
    inlineSubtaskParentID: nil,
    listWidth: 640,
    contentInset: 0,
    selecting: false,
    selection: [],
    remainder: []
  )
  let coordinator = TaskTableSurface.Coordinator(surface)
  let scroll = surface.makeScroll(coordinator)
  let window = NSWindow(
    contentRect: NSRect(x: 100, y: 100, width: 680, height: 960),
    styleMask: [.titled, .closable],
    backing: .buffered,
    defer: false
  )
  scroll.frame = NSRect(x: 0, y: 0, width: 680, height: 960)
  window.contentView = scroll
  let style = BoardStyle(displayScale: 2, dark: false, rtl: false)
  coordinator.update(surface, style: style)
  guard let table = coordinator.table else { fatalError("Table missing") }
  table.layoutSubtreeIfNeeded()
  table.displayIfNeeded()

  let hasHeader = sections[0].label != nil || sections[0].day != nil
  let expectedInitial = 25 + (hasHeader ? 1 : 0) + 1
  let initialCount = coordinator.items.count
  precondition(initialCount == expectedInitial,
    "Expected \(expectedInitial) items, got \(initialCount)")
  let scope = DropPresentationID(windowID: window.windowNumber, paneID: ObjectIdentifier(w), surface: "list")

  // Helper to verify every mounted AppKitTaskCell has intact height, alpha, and backing bitmap.
  func verifyMountedCells(context label: String) {
    table.layoutSubtreeIfNeeded()
    table.displayIfNeeded()
    var checked = 0
    table.enumerateAvailableRowViews { rowView, row in
      guard let cell = rowView.view(atColumn: 0) as? AppKitTaskCell else { return }
      checked += 1
      if cell.needsDisplay || cell.layer?.contents == nil {
        cell.updateLayer()
        cell.needsDisplay = false
      }
      precondition(abs(cell.bounds.height - TaskRowMetrics.rowHeight) < 0.5,
        "[\(label)] Task cell at row \(row) resized to \(cell.bounds.height)pt!")
      precondition(abs(cell.alphaValue - 1) < 0.01,
        "[\(label)] Mounted task cell at row \(row) has alpha \(cell.alphaValue)")
      precondition(cell.layer?.contents != nil,
        "[\(label)] Task cell at row \(row) lost its backing bitmap!")
      if let cg = cell.layer?.contents as! CGImage? {
        let expectedPxH = Int(ceil(cell.bounds.height * (window.backingScaleFactor)))
        precondition(abs(cg.height - expectedPxH) <= 2,
          "[\(label)] Backing bitmap height \(cg.height) mismatch with bounds \(expectedPxH)")
      }
    }
    precondition(checked >= 15, "[\(label)] Expected >= 15 mounted visible task cells, got \(checked)")
  }

  verifyMountedCells(context: "baseline")

  // Start dragging a top-level non-parent task and move the insertion slot rapidly across 22 rows.
  let draggedTask = tasks.first(where: { $0.id != parentTask.id && $0.parentID == nil })!
  drag.beginTaskDrag(ids: [draggedTask.id], itemHeight: 34, itemWidth: 600, sourceKind: .listRow, sourceScope: scope)
  drag.localPayload = draggedTask.referenceText
  drag.beginDragging()

  precondition(!coordinator.items.contains(.task(0, draggedTask.id)),
    "Suppressed source task must be removed from presentation list rather than collapsed to 0.5pt")
  verifyMountedCells(context: "after-pickup")

  let info = MockDraggingInfo()
  info.mockWindow = window
  let sweepTargets = tasks.filter { $0.id != draggedTask.id }.prefix(22)
  for targetTask in sweepTargets {
    let layout = coordinator.projectedLayout()
    guard let rowIdx = coordinator.items.firstIndex(of: .task(0, targetTask.id)) else {
      fatalError("Missing task \(targetTask.title) in presented items")
    }
    // Aim pointer into the bottom quarter of the displayed row using projected layout.
    let docY = layout.starts[rowIdx] + layout.heights[rowIdx] * 0.8
    info.mockLocation = table.convert(NSPoint(x: 120, y: docY), to: nil)
    let op = coordinator.draggingUpdated(info)
    precondition(op == .move, "Expected .move over task \(targetTask.title)")
    precondition(coordinator.items.contains(.insertionSlot), "Insertion slot must be present")
  }
  verifyMountedCells(context: "after-22-row-sweep")

  // Verify expanded parent task places the insertion slot AFTER its last visible child.
  let layoutBeforeParent = coordinator.projectedLayout()
  let parentRowIdx = coordinator.items.firstIndex(of: .task(0, tasks[parentIndex].id))!
  info.mockLocation = table.convert(
    NSPoint(x: 120, y: layoutBeforeParent.starts[parentRowIdx] + layoutBeforeParent.heights[parentRowIdx] * 0.85),
    to: nil
  )
  _ = coordinator.draggingUpdated(info)
  let slotIdx = coordinator.items.firstIndex(of: .insertionSlot)!
  let lastChildIdx = coordinator.items.firstIndex(of: .task(0, lastChildID))!
  precondition(slotIdx == lastChildIdx + 1,
    "Insertion slot after expanded parent must sit after its last visible child (got \(slotIdx) vs \(lastChildIdx + 1))")
  verifyMountedCells(context: "expanded-parent-subtree")

  // Test release before animation finishes: prepare -> perform -> conclude.
  precondition(coordinator.prepareForDragOperation(info), "prepareForDragOperation must succeed")
  precondition(drag.phase == .settling, "prepareForDragOperation must enter settling phase")
  precondition(w.dropSections == nil, "dropSections must remain nil during settlement")
  let performed = coordinator.performDragOperation(info)
  precondition(performed, "performDragOperation must succeed")
  precondition(info.capturedView == nil && info.capturedFrames.count == 1,
    "List settlement must use screen coordinates via settleDraggingItems")
  coordinator.concludeDragOperation(info)
  precondition(drag.phase == .idle)
  let timeout = Date().addingTimeInterval(3)
  while coordinator.activeSlot != nil && Date() < timeout {
    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
  }
  precondition(!coordinator.items.contains(.insertionSlot),
    "Storage handoff must clear the insertion slot")

  // Test leaving the list entirely, re-entering, leaving again, and cancelling:
  // the list must collapse cleanly on exit, re-open on re-entry, and restore
  // cleanly with `lastDragCommitted == false` on cancel.
  let exitPick = tasks[1]
  drag.beginTaskDrag(ids: [exitPick.id], itemHeight: 34, itemWidth: 600, sourceKind: .listRow, sourceScope: scope)
  drag.localPayload = exitPick.referenceText
  drag.beginDragging()
  if let r = coordinator.items.firstIndex(of: .task(0, tasks[5].id)) {
    let l = coordinator.projectedLayout()
    info.mockLocation = table.convert(NSPoint(x: 120, y: l.starts[r] + l.heights[r] * 0.25), to: nil)
    precondition(coordinator.draggingUpdated(info) == .move)
    precondition(coordinator.items.contains(.insertionSlot))
  }
  coordinator.draggingExited()
  precondition(!coordinator.items.contains(.insertionSlot), "Leaving list must collapse insertion slot")
  if let r = coordinator.items.firstIndex(of: .task(0, tasks[8].id)) {
    let l = coordinator.projectedLayout()
    info.mockLocation = table.convert(NSPoint(x: 120, y: l.starts[r] + l.heights[r] * 0.75), to: nil)
    precondition(coordinator.draggingEntered(info) == .move)
    precondition(coordinator.items.contains(.insertionSlot), "Re-entering list must re-open insertion slot")
  }
  coordinator.draggingExited()
  precondition(!coordinator.items.contains(.insertionSlot))
  drag.cancelDrag()
  precondition(!drag.lastDragCommitted, "Cancelled out-of-list drag must record lastDragCommitted == false")
  precondition(coordinator.items.count == initialCount && coordinator.items.contains(.task(0, exitPick.id)),
    "Cancelled out-of-list drag must restore row cleanly in place")
  verifyMountedCells(context: "after-exit-reenter-cancel")

  // Repeat drag and cancellation 50 times without residual gaps or height drift.
  for cycle in 0..<50 {
    let pick = tasks[cycle % 20]
    drag.beginTaskDrag(ids: [pick.id], itemHeight: 34, itemWidth: 600, sourceKind: .listRow, sourceScope: scope)
    drag.localPayload = pick.referenceText
    drag.beginDragging()
    let target = tasks[(cycle + 3) % 20]
    if let r = coordinator.items.firstIndex(of: .task(0, target.id)) {
      let l = coordinator.projectedLayout()
      info.mockLocation = table.convert(NSPoint(x: 120, y: l.starts[r] + l.heights[r] * 0.25), to: nil)
      _ = coordinator.draggingUpdated(info)
    }
    drag.cancelDrag()
    precondition(!coordinator.items.contains(.insertionSlot),
      "Residual insertion slot after cancel cycle \(cycle)")
    precondition(coordinator.items.count == initialCount,
      "Item count drifted after cancel cycle \(cycle): \(coordinator.items.count) vs \(initialCount)")
  }
  verifyMountedCells(context: "after-50-cancel-cycles")
}

@MainActor
private func testTaskLeadingVisualGeometry() {
  precondition(TaskRowMetrics.rowHeight == 34 && TaskRowMetrics.indentation == 20)
  for scale: CGFloat in [1, 2, 3] {
    for rtl in [true, false] {
      let parent = CGRect(x: 0, y: 0, width: 500, height: 34)
      func geometry(_ height: CGFloat, slot: Bool = false) -> TaskHierarchyGeometry {
        TaskHierarchyGeometry(depth: 0, parent: parent,
          last: CGRect(x: 0, y: 102, width: 500, height: height), placeholder: slot,
          width: 500, rtl: rtl, scale: scale, backingOriginX: 0.25)
      }
      let normal = geometry(34)
      precondition(normal.wash == CGRect(x: rtl ? 14 : 42, y: 1, width: 444, height: 134))
      precondition(normal.guide.minY == 36 && normal.guide.maxY == 127)
      precondition(normal.guide.width == 1 / scale)
      precondition(abs(normal.guide.minX * scale + 0.25 - (rtl ? 444 : 56) * scale) < 0.001)
      precondition(geometry(72).guide.maxY == 127 && geometry(72).wash.maxY == 173)
      let tall = geometry(162, slot: true)
      precondition(tall.wash.maxY - tall.guide.maxY == 8)
    }
  }
  let repeated = UUID()
  let child = UUID()
  let tree = TaskHierarchyIndex([
    .init(section: 0, depth: 6, task: repeated), .init(section: 0, depth: 7, task: child, parentID: repeated),
    .init(section: 0, depth: 8, task: UUID(), parentID: child),
    .init(section: 0, depth: 7, task: nil, parentID: repeated),
    .init(section: 1, depth: 8, task: repeated), nil,
  ])
  precondition(tree.ends == [3, 2, 2, 3, 4, 5])
  precondition(tree.owner(at: 3, collapsed: []) == 0 && tree.owner(at: 4, collapsed: []) == nil)
  let filtered = TaskHierarchyIndex([
    .init(section: 0, depth: 0, task: repeated),
    .init(section: 0, depth: 1, task: child, parentID: UUID()),
  ])
  precondition(filtered.ends == [0, 1] && filtered.parents[1] == nil)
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

  controller.completeSession(key: keyA, committed: false)
  precondition(!endedA, "Delayed session A callback must not run after session B started")
  precondition(drag.localPayload == "B", "Session A callback must not clear session B payload")
  precondition(drag.activeTaskIDSet == [taskB], "Session A callback must not clear session B tasks")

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
private func testSubtreeDragCarryAndEdgeCases() {
  let drag = DragSessionCoordinator.shared
  drag.endDrag(committed: false)

  let w = TaskList()
  w.browse(.all)
  w.setGrouping(nil)

  // Build:
  // - rootA (with childA1, childA2, and grandchildA1a -> 3 descendants, maxRelativeDepth = 2)
  // - bigParent (with 7 children -> triggers "+4 more subtasks" overflow cap)
  // - sibling (normal top-level task)
  let rootA = Todo(title: "Parent A", taskDate: TaskDate(.now), revision: 1)
  let childA1 = Todo(title: "Child A1", parentID: rootA.id.uuidString, revision: 1)
  let grandchildA1a = Todo(title: "Grandchild A1a", parentID: childA1.id.uuidString, revision: 1)
  let childA2 = Todo(title: "Child A2", parentID: rootA.id.uuidString, revision: 1)
  let bigParent = Todo(title: "Big Parent", taskDate: TaskDate(.now), revision: 1)
  let bigChildren = (0..<7).map { i in
    Todo(title: "Big Child \(i)", parentID: bigParent.id.uuidString, revision: 1)
  }
  let sibling = Todo(title: "Standalone Sibling", taskDate: TaskDate(.now), revision: 1)

  _ = try! TaskAccess.create([rootA, childA1, grandchildA1a, childA2, bigParent, sibling] + bigChildren)
  w.reload()
  w.folded.remove(rootA.id)
  w.folded.remove(childA1.id)
  w.folded.remove(bigParent.id)

  let sections = w.sections
  let surface = TaskTableSurface(
    w: w,
    sections: sections,
    folded: [],
    foldedTasks: [],
    habitsCollapsed: false,
    properties: Set(TaskPropertyKey.allCases),
    compactSubtasks: false,
    flatView: false,
    inlineSubtaskParentID: nil,
    listWidth: 640,
    contentInset: 0,
    selecting: false,
    selection: [],
    remainder: []
  )
  let coordinator = TaskTableSurface.Coordinator(surface)
  let scroll = surface.makeScroll(coordinator)
  let window = NSWindow(
    contentRect: NSRect(x: 100, y: 100, width: 680, height: 800),
    styleMask: [.titled, .closable],
    backing: .buffered,
    defer: false
  )
  scroll.frame = NSRect(x: 0, y: 0, width: 680, height: 800)
  window.contentView = scroll
  let style = BoardStyle(displayScale: 2, dark: false, rtl: false)
  coordinator.update(surface, style: style)
  guard let table = coordinator.table else { fatalError("Table missing") }
  table.layoutSubtreeIfNeeded()
  table.displayIfNeeded()

  let initialCount = coordinator.items.count
  let scope = DropPresentationID(windowID: window.windowNumber, paneID: ObjectIdentifier(w), surface: "list")
  let otherScope = DropPresentationID(windowID: window.windowNumber, paneID: ObjectIdentifier(NSObject()), surface: "list")

  // 1. Expanded 3-level subtree (rootA + childA1 + grandchildA1a + childA2 = 4 rows)
  let rootARow = coordinator.items.firstIndex(of: .task(0, rootA.id))!
  let original = coordinator.projectedLayout()
  let frames = coordinator.items.indices.map { table.rect(ofRow: $0) }
  window.contentView?.wantsLayer = true
  table.scrollToVisible(frames[rootARow].union(frames[rootARow + 3]))
  window.displayIfNeeded()
  let nestedRow = coordinator.items.firstIndex(of: .task(0, childA1.id))!
  let leafRow = coordinator.items.firstIndex(of: .task(0, grandchildA1a.id))!
  let otherLeaf = coordinator.items.firstIndex(of: .task(0, childA2.id))!
  for (hovered, owner) in [(rootARow, rootARow), (nestedRow, nestedRow),
    (leafRow, nestedRow), (otherLeaf, rootARow), (-1, -1)] {
    let router = table as! HoverTarget
    if hovered < 0 { router.clearHover() }
    else { router.movePointer(to: table.convert(CGPoint(x: 120, y: frames[hovered].midY), to: nil)) }
    precondition(!((table.layer?.sublayers ?? []).contains { $0.cornerRadius == 6 && $0.opacity > 0 }))
    for parent in [rootARow, nestedRow] {
      let guide = table.layer?.sublayers?.first {
        $0.frame.width == 1 / window.backingScaleFactor && $0.frame.minY == frames[parent].maxY + 2
      }
      precondition(guide?.opacity == (parent == owner ? 0.45 : 0.135),
        "Only the hovered branch's guide should gain contrast")
    }
    let current = coordinator.projectedLayout()
    precondition(current.starts == original.starts && current.heights == original.heights)
    precondition(frames == coordinator.items.indices.map { table.rect(ofRow: $0) })
  }
  let rootACell = table.view(atColumn: 0, row: rootARow, makeIfNecessary: true) as! AppKitTaskCell
  rootACell.layoutSubtreeIfNeeded()
  let capsule = rootACell.layoutSnapshot().parts.first { $0.kind == "subtaskDisclosure" }!
  precondition(capsule.frame.height == 20 && capsule.frame.width >= 28)
  let outline = capsule.frame.insetBy(dx: 0, dy: 2)
  func checkDisclosure(_ point: CGPoint?, chevron: Bool) {
    if let point { rootACell.movePointer(to: rootACell.convert(point, to: nil)) }
    else { rootACell.clearHover() }
    rootACell.updateLayer()
    precondition(rootACell.layoutSnapshot().parts.contains(capsule))
    guard let host = rootACell.layer?.sublayers?.first(where: { $0.frame == outline && $0.masksToBounds }),
      let contents = host.sublayers, contents.count == 3 else { fatalError("Missing disclosure capsule") }
    precondition(host.borderWidth > 0 && host.cornerRadius == outline.height / 2)
    let fill = contents[0], count = contents[1], arrow = contents[2]
    precondition(fill.opacity == count.opacity && count.opacity == (chevron ? 0 : 1))
    precondition(arrow.opacity == (chevron ? 1 : 0))
    precondition(abs(count.transform.m11 - (chevron ? 0.85 : 1)) < 0.001)
    precondition(abs(arrow.transform.m11 + (chevron ? 1 : 0.85)) < 0.001, "Expanded chevron points up")
  }
  checkDisclosure(CGPoint(x: outline.minX - 4, y: outline.midY), chevron: false)
  checkDisclosure(CGPoint(x: outline.minX + 1, y: outline.minY + 1), chevron: false)
  checkDisclosure(CGPoint(x: outline.midX, y: outline.midY), chevron: true)
  checkDisclosure(CGPoint(x: outline.midX, y: outline.minY - 1), chevron: false)
  checkDisclosure(CGPoint(x: outline.midX, y: outline.midY), chevron: true)
  checkDisclosure(nil, chevron: false)
  guard let bundleA = coordinator.makeSubtreeDragBundle(from: rootACell, roots: [rootA]) else {
    fatalError("Expected SubtreeDragBundle for expanded parent")
  }
  precondition(bundleA.carriedDescendantIDs == [childA1.id, grandchildA1a.id, childA2.id],
    "Expected all 3 contiguous descendants carried, got \(bundleA.carriedDescendantIDs)")
  precondition(bundleA.maxRelativeDepth == 2,
    "Expected maxRelativeDepth 2 for 3-level tree, got \(bundleA.maxRelativeDepth)")
  let expectedStackHeight = TaskRowMetrics.rowHeight * 4
  precondition(abs(bundleA.contentRect.height - expectedStackHeight) < 1,
    "Subtree contentRect height mismatch: \(bundleA.contentRect.height) vs \(expectedStackHeight)")
  precondition(abs(bundleA.preview.size.height - (expectedStackHeight + 20)) < 1,
    "Subtree preview padded height mismatch: \(bundleA.preview.size.height)")
  let paintedA = paintedContentSizeInPoints(bundleA.preview)
  precondition(paintedA.height >= expectedStackHeight - 1,
    "Subtree preview visible content shrunk: \(paintedA)")

  // Begin drag and verify all 4 rows are suppressed in owning pane, none in unrelated pane.
  drag.beginTaskDrag(
    ids: [rootA.id],
    itemHeight: bundleA.contentRect.height,
    itemWidth: bundleA.contentRect.width,
    sourceKind: .listRow,
    sourceScope: scope,
    carriedDescendantIDs: bundleA.carriedDescendantIDs,
    draggedSubtreeDepth: bundleA.maxRelativeDepth
  )
  drag.localPayload = rootA.referenceText
  drag.beginDragging()

  precondition(drag.activeTaskIDSet == [rootA.id], "activeTaskIDSet must contain only normalized roots")
  precondition(drag.suppressedSourceTaskIDs(in: scope).count == 4, "Owning pane must suppress root + 3 descendants")
  precondition(drag.suppressedSourceTaskIDs(in: otherScope).isEmpty, "Other split pane must NOT suppress subtree")
  for id in [rootA.id, childA1.id, grandchildA1a.id, childA2.id] {
    precondition(!coordinator.items.contains(.task(0, id)), "Carried subtree task \(id) was left stranded in list!")
  }

  // Hover over sibling and verify insertion slot matches stacked subtree height.
  let info = MockDraggingInfo()
  info.mockWindow = window
  let sibRow = coordinator.items.firstIndex(of: .task(0, sibling.id))!
  let layout = coordinator.projectedLayout()
  info.mockLocation = table.convert(NSPoint(x: 120, y: layout.starts[sibRow] + layout.heights[sibRow] * 0.8), to: nil)
  precondition(coordinator.draggingUpdated(info) == .move)
  precondition(abs((coordinator.activeSlot?.height ?? 0) - expectedStackHeight) < 1,
    "Insertion slot height must match carried subtree height")

  // Cancel drag and verify all 4 rows return intact.
  drag.cancelDrag()
  precondition(coordinator.items.count == initialCount, "Cancel must restore entire subtree")
  for id in [rootA.id, childA1.id, grandchildA1a.id, childA2.id] {
    precondition(coordinator.items.contains(.task(0, id)), "Subtree task \(id) missing after cancel")
  }

  // 2. Large subtree (> 4 visible children): all 7 suppressed, preview capped at 1 + 3 + 26pt overflow.
  let bigRow = coordinator.items.firstIndex(of: .task(0, bigParent.id))!
  let bigCell = table.view(atColumn: 0, row: bigRow, makeIfNecessary: true) as! AppKitTaskCell
  bigCell.layoutSubtreeIfNeeded()
  guard let bigBundle = coordinator.makeSubtreeDragBundle(from: bigCell, roots: [bigParent]) else {
    fatalError("Expected SubtreeDragBundle for big parent")
  }
  precondition(bigBundle.carriedDescendantIDs.count == 7,
    "All 7 children must be suppressed, got \(bigBundle.carriedDescendantIDs.count)")
  let expectedCappedHeight = TaskRowMetrics.rowHeight * 4 + 26
  precondition(abs(bigBundle.contentRect.height - expectedCappedHeight) < 1,
    "Large subtree preview must cap at 4 rows + 26pt overflow, got \(bigBundle.contentRect.height)")

  // 3. Collapsed parent: single-row preview, 0 carried IDs, but maxRelativeDepth still tracked!
  w.setFold(rootA.id, collapsed: true)
  let foldedSurface = TaskTableSurface(
    w: w, sections: w.sections, folded: [], foldedTasks: w.folded, habitsCollapsed: false,
    properties: Set(TaskPropertyKey.allCases), compactSubtasks: false, flatView: false,
    inlineSubtaskParentID: nil, listWidth: 640, contentInset: 0, selecting: false, selection: [], remainder: []
  )
  coordinator.update(foldedSurface, style: style)
  let foldedRootRow = coordinator.items.firstIndex(of: .task(0, rootA.id))!
  let foldedRootCell = table.view(atColumn: 0, row: foldedRootRow, makeIfNecessary: true) as! AppKitTaskCell
  guard let foldedBundle = coordinator.makeSubtreeDragBundle(from: foldedRootCell, roots: [rootA]) else {
    fatalError("Expected bundle for collapsed parent")
  }
  precondition(foldedBundle.carriedDescendantIDs.isEmpty, "Collapsed parent must not carry hidden IDs visually")
  precondition(abs(foldedBundle.contentRect.height - TaskRowMetrics.rowHeight) < 1, "Collapsed parent preview must be 1 row")
  precondition(foldedBundle.maxRelativeDepth == 2, "Collapsed parent must still report full subtree depth")

  // A stationary pointer over the upper body stays eligible even when the
  // ordinary slot opens under it and displaces the collapsed parent.
  func hoverCollapsed() {
    drag.beginTaskDrag(ids: [sibling.id], sourceKind: .listRow, sourceScope: scope)
    drag.localPayload = sibling.referenceText
    drag.beginDragging()
    let row = coordinator.items.firstIndex(of: .task(0, rootA.id))!
    let start = coordinator.projectedLayout().starts[row]
    info.mockLocation = table.convert(NSPoint(x: 120, y: start + 14), to: nil)
    precondition(coordinator.draggingUpdated(info) == .move)
    precondition(coordinator.activeSlot?.destination.beforeID == rootA.id)
    precondition(coordinator.draggingUpdated(info) == .move)
  }
  hoverCollapsed()
  drag.cancelDrag()
  drag.beginTaskDrag(ids: [childA2.id], sourceKind: .listRow, sourceScope: scope)
  drag.localPayload = childA2.referenceText
  let footer = coordinator.items.firstIndex(of: .footer)!
  info.mockLocation = table.convert(NSPoint(x: 100, y: coordinator.projectedLayout().starts[footer] + 4), to: nil)
  precondition(coordinator.draggingUpdated(info) == .move)
  RunLoop.main.run(until: Date().addingTimeInterval(DragDropTuning.nestingDwell + 0.1))
  precondition(coordinator.activeSlot?.indent == 0 && coordinator.activeSlot?.destination.anchorID == nil)
  precondition(w.effectiveFolded.contains(rootA.id))
  drag.cancelDrag()
  hoverCollapsed()
  RunLoop.main.run(until: Date().addingTimeInterval(DragDropTuning.nestingDwell + 0.1))
  precondition(coordinator.activeSlot?.nested == true)
  precondition(coordinator.activeSlot?.destination.parentID == rootA.id.uuidString)
  precondition(w.folded.contains(rootA.id) && !w.effectiveFolded.contains(rootA.id))
  precondition(w.sections.flatMap { $0.rows }.contains { $0.id == childA1.id })
  drag.cancelDrag()
  precondition(w.effectiveFolded.contains(rootA.id))

  // Force a revision conflict after native acceptance. The async callback
  // must reconcile temporary folds and leave the failed move unapplied.
  var stale = w.item(sibling.id)!
  stale.revision += 1
  let failedSession = drag.session
  w.revealForDrop(rootA.id, session: failedSession)
  var failed: Bool?
  var move = TaskMoveSpec()
  move.parent = .set(rootA.id.uuidString)
  precondition(w.commitTaskDrop([stale], spec: move) { success in
    failed = !success
    w.finishDropExpansion(session: failedSession, destination: success ? rootA.id.uuidString : nil)
  })
  let deadline = Date().addingTimeInterval(3)
  while failed == nil && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
  precondition(failed == true && w.error != nil && w.effectiveFolded.contains(rootA.id))
  precondition(w.item(sibling.id)?.parentID == nil)

  // 4. Max nesting depth guard in TaskListDropResolver:
  // targetDepth=4 + 1 + subtreeDepth=2 = 7 > maxVisualDepth(6) -> must NOT nest!
  let deepBlocked = TaskListDropResolver.resolve(
    draggedIDs: [rootA.id],
    targetRow: sibling,
    targetDepth: 4,
    rowHeight: 34,
    location: CGPoint(x: 0, y: 28),
    allByID: w.tasksByID,
    isManuallySorted: true,
    isGrouped: false,
    sectionID: "all",
    intent: .appendChild(parentID: sibling.id),
    draggedSubtreeDepth: 2
  )
  precondition(!deepBlocked.isNestingIntoTarget,
    "Must not nest a depth-2 subtree under a depth-4 task (would exceed maxVisualDepth 6)")

  let deepAllowed = TaskListDropResolver.resolve(
    draggedIDs: [rootA.id],
    targetRow: sibling,
    targetDepth: 3,
    rowHeight: 34,
    location: CGPoint(x: 0, y: 28),
    allByID: w.tasksByID,
    isManuallySorted: true,
    isGrouped: false,
    sectionID: "all",
    intent: .appendChild(parentID: sibling.id),
    draggedSubtreeDepth: 2
  )
  precondition(deepAllowed.isNestingIntoTarget && deepAllowed.resolvedIndentLevel == 4,
    "Nesting a depth-2 subtree under a depth-3 task (max depth 6) must be allowed")

  // 5. Flat view must not carry/suppress scattered children visually.
  w.setFold(rootA.id, collapsed: false)
  let flatSurface = TaskTableSurface(
    w: w, sections: w.sections, folded: [], foldedTasks: [], habitsCollapsed: false,
    properties: Set(TaskPropertyKey.allCases), compactSubtasks: false, flatView: true,
    inlineSubtaskParentID: nil, listWidth: 640, contentInset: 0, selecting: false, selection: [], remainder: []
  )
  coordinator.update(flatSurface, style: style)
  let flatRow = coordinator.items.firstIndex(of: .task(0, rootA.id))!
  let flatCell = table.view(atColumn: 0, row: flatRow, makeIfNecessary: true) as! AppKitTaskCell
  guard let flatBundle = coordinator.makeSubtreeDragBundle(from: flatCell, roots: [rootA]) else {
    fatalError("Expected bundle in flat view")
  }
  precondition(flatBundle.carriedDescendantIDs.isEmpty, "Flat view must not suppress scattered children")
  precondition(abs(flatBundle.contentRect.height - TaskRowMetrics.rowHeight) < 1)

  // 6. Grouped view cross-section boundary: child in another section is NOT carried visually,
  // and cycle prevention still rejects dropping parent onto that child.
  let sec0 = TaskSection(day: nil, label: "Today", stage: nil, listID: nil, rows: [rootA], habits: [])
  let sec1 = TaskSection(day: nil, label: "Tomorrow", stage: nil, listID: nil, rows: [childA1], habits: [])
  let groupedSurface = TaskTableSurface(
    w: w, sections: [sec0, sec1], folded: [], foldedTasks: [], habitsCollapsed: false,
    properties: Set(TaskPropertyKey.allCases), compactSubtasks: false, flatView: false,
    inlineSubtaskParentID: nil, listWidth: 640, contentInset: 0, selecting: false, selection: [], remainder: []
  )
  coordinator.update(groupedSurface, style: style)
  let groupedRow = coordinator.items.firstIndex(of: .task(0, rootA.id))!
  let groupedCell = table.view(atColumn: 0, row: groupedRow, makeIfNecessary: true) as! AppKitTaskCell
  guard let groupedBundle = coordinator.makeSubtreeDragBundle(from: groupedCell, roots: [rootA]) else {
    fatalError("Expected bundle in grouped view")
  }
  precondition(groupedBundle.carriedDescendantIDs.isEmpty,
    "Grouped view must not steal child from a different section")
  let cycleDecision = TaskListDropResolver.resolve(
    draggedIDs: [rootA.id],
    targetRow: childA1,
    targetDepth: 0,
    rowHeight: 34,
    location: CGPoint(x: 0, y: 20),
    allByID: w.tasksByID,
    isManuallySorted: true,
    isGrouped: true,
    sectionID: sec1.id
  )
  precondition(!cycleDecision.isValid && cycleDecision.proposal == .invalid,
    "Cycle prevention must still reject dropping parent onto child in another section")

  w.setFold(bigParent.id, collapsed: true)
  w.setFold(rootA.id, collapsed: true)
  coordinator.update(foldedSurface, style: style)
  hoverCollapsed()
  w.revealForDrop(bigParent.id, session: drag.session)
  RunLoop.main.run(until: Date().addingTimeInterval(DragDropTuning.nestingDwell + 0.1))
  precondition(coordinator.activeSlot?.nested == true)
  precondition(coordinator.prepareForDragOperation(info) && coordinator.performDragOperation(info))
  coordinator.concludeDragOperation(info)
  let handoff = Date().addingTimeInterval(3)
  while w.item(sibling.id)?.parentID == nil && Date() < handoff {
    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
  }
  precondition(w.item(sibling.id)?.parentID == rootA.id.uuidString)
  precondition(w.visible.last { $0.parentID == rootA.id.uuidString }?.id == sibling.id)
  precondition(!w.folded.contains(rootA.id) && w.effectiveFolded.contains(bigParent.id))
}

@MainActor
private func testMatrixPresentationReconciliationAndAnimations() {
  let drag = DragSessionCoordinator.shared
  drag.endDrag(committed: false)

  // 1. Shared NSView.moveWithSpring supports both row displacement and container geometry.
  let view = NSView(frame: CGRect(x: 10, y: 20, width: 200, height: 100))
  view.wantsLayer = true
  view.moveWithSpring(to: CGRect(x: 10, y: 60, width: 200, height: 150), reduceMotion: false)
  precondition(view.frame == CGRect(x: 10, y: 60, width: 200, height: 150),
    "moveWithSpring must update model frame immediately")
  precondition(view.layer?.animation(forKey: "displace.y") != nil,
    "moveWithSpring must attach additive y-displacement spring")
  precondition(view.layer?.animation(forKey: "displace.h") != nil,
    "moveWithSpring must attach additive height spring for container geometry")

  let reducedView = NSView(frame: CGRect(x: 0, y: 0, width: 100, height: 40))
  reducedView.wantsLayer = true
  reducedView.moveWithSpring(to: CGRect(x: 0, y: 80, width: 100, height: 90), reduceMotion: true)
  precondition(reducedView.frame == CGRect(x: 0, y: 80, width: 100, height: 90))
  precondition(reducedView.layer?.animation(forKey: "displace.y") == nil,
    "Reduced Motion must not attach spring animations")

  // 2. PriorityMatrix conforms to DragPresentationSurface and resolves/presents quadrants
  // with a dedicated BoardGap placeholder and stable reconciliation.
  let w = TaskList()
  w.browse(.all)
  w.setGrouping(nil)
  let t1 = Todo(title: "Urgent Important Task", taskDate: TaskDate(.now), priority: 2, pinned: true, revision: 1)
  let t2 = Todo(title: "Later Low Task", priority: 1, pinned: false, revision: 1)
  _ = try! TaskAccess.create([t1, t2])
  w.reload()

  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
    styleMask: [.titled, .closable],
    backing: .buffered,
    defer: false
  )
  let matrix = PriorityMatrix(w: w) { _ in }
  matrix.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
  window.contentView = matrix
  let style = BoardStyle(displayScale: 2, dark: false, rtl: false)
  matrix.update(style)

  let surface: any DragPresentationSurface = matrix
  precondition(surface.dragPresentationID?.surface == "matrix",
    "PriorityMatrix must report matrix dragPresentationID")
  guard let scope = surface.dragPresentationID else { fatalError("Missing matrix scope") }

  drag.beginTaskDrag(ids: [t1.id], itemHeight: 44, itemWidth: 320, sourceKind: .other, sourceScope: scope)
  let dest = TaskDropDestination(containerID: "matrix-3", parentID: nil, beforeID: nil, afterID: nil, depth: 0)
  surface.presentDestination(dest)
  let placeholderRect = surface.destinationScreenRect(for: dest)
  precondition(placeholderRect != nil && (placeholderRect?.height ?? 0) >= 26,
    "Matrix destination must expose a valid placeholder screen rect for native settlement")

  surface.completeSettlement(committed: false)
  drag.endDrag(committed: false)
}

@MainActor
private func testSuiteWideDragLifecycleAndReferenceCopy() {
  let drag = DragSessionCoordinator.shared
  drag.endDrag(committed: false)

  // Presentation kind mapping
  precondition(DropProposal.taskDestination(.init(containerID: "c", parentID: nil, beforeID: nil, afterID: nil, depth: 0)).presentationKind == .insertion)
  precondition(DropProposal.containerHighlight(targetID: "sidebar").presentationKind == .containerTransfer)
  precondition(DropProposal.timeBlockPreview(day: .now, start: .now, durationMinutes: 60, hasConflict: false).presentationKind == .temporalPlacement)
  precondition(DropProposal.referenceCopy(targetID: "note-1").presentationKind == .referenceCopy)

  // Reference-copy drags must never suppress source rows
  let refScope = DropPresentationID(windowID: 1, surface: "library")
  drag.beginReferenceDrag(payload: "haru://note/123", sourceScope: refScope)
  precondition(drag.isDragging && !drag.suppressesSource,
    "Reference-copy drag must not suppress source row visibility")
  precondition(drag.suppressedSourceTaskIDs(in: refScope).isEmpty)
  drag.endDrag(committed: true)
  precondition(!drag.isDragging && drag.phase == .idle)

  // Calendar event drags preserve actual event duration
  let calScope = DropPresentationID(windowID: 1, surface: "calendar")
  drag.beginEventDrag(payload: "evt-90m", durationMinutes: 90, sourceScope: calScope)
  precondition(drag.activeEventPayload == "evt-90m" && drag.activeEventDurationMinutes == 90,
    "Event drag must preserve actual duration for hourly timeline preview")
  drag.endDrag(committed: true)
  precondition(drag.activeEventDurationMinutes == nil && !drag.isDragging)

  // Habit drags participate in shared lifecycle
  let habitID = UUID()
  drag.beginHabitDrag(id: habitID, durationMinutes: 45, sourceScope: calScope)
  precondition(drag.isDragging && drag.activeHabitID == habitID && drag.activeEventDurationMinutes == 45)
  drag.endDrag(committed: false)
  precondition(!drag.isDragging && drag.activeHabitID == nil)

  // Sidebar list drags track scope and clean up on cancel
  let sidebarScope = DropPresentationID(windowID: 1, surface: "sidebar")
  drag.beginListDrag(id: "project-1", sourceScope: sidebarScope)
  precondition(drag.isDragging && drag.activeListID == "project-1")
  drag.cancelDrag()
  precondition(!drag.isDragging && drag.activeListID == nil && drag.phase == .idle)
}

@MainActor
private func testHoverSelectionCheckboxAndDragExclusion() {
  let w = TaskList()
  let openTask = Todo(title: "Hoverable Open Task", taskDate: TaskDate(.now), revision: 1)
  var doneTask = Todo(title: "Hoverable Completed Task", taskDate: TaskDate(.now), revision: 1)
  doneTask.completed = Date()
  let section = TaskSection(day: nil, label: "All", stage: nil, listID: nil, rows: [openTask, doneTask], habits: [])
  let style = TaskCellStyle(BoardStyle(displayScale: 2, dark: false, rtl: false))

  let window = NSWindow(
    contentRect: NSRect(x: 100, y: 100, width: 700, height: 300),
    styleMask: [.titled, .closable],
    backing: .buffered,
    defer: false
  )
  let root = NSView(frame: NSRect(x: 0, y: 0, width: 700, height: 300))
  window.contentView = root

  for (idx, row) in [openTask, doneTask].enumerated() {
    let cell = AppKitTaskCell(frame: NSRect(x: 0, y: CGFloat(idx * 40), width: 640, height: 34))
    root.addSubview(cell)
    cell.configure(w, row: row, section: section, properties: Set(TaskPropertyKey.allCases),
      compactSubtasks: false, flatView: false, width: 640, artwork: AppKitTaskCell.Artwork(), style: style)
    cell.layoutSubtreeIfNeeded()
    cell.updateLayer()
    cell.needsDisplay = false

    // Allocation edges and insertion gaps cannot reveal row controls.
    let rightEdgeInWindow = cell.convert(NSPoint(x: 640, y: 17), to: nil)
    precondition(!cell.acceptsPointer(rightEdgeInWindow))
    let pendingDisplay = cell.needsDisplay
    cell.movePointer(to: rightEdgeInWindow)
    precondition(cell.needsDisplay == pendingDisplay, "Outer margin must not invalidate the row")
    precondition(cell.layoutSnapshot().parts.first { $0.kind == "select" }?.enabled == false)
    let inside = cell.convert(NSPoint(x: 640 - TaskRowMetrics.rowHighlightInset - 1, y: 17), to: nil)
    precondition(cell.acceptsPointer(inside))
    cell.movePointer(to: inside)
    precondition(cell.layoutSnapshot().parts.first { $0.kind == "select" }?.enabled == true)
    let selectAX = (cell.accessibilityChildren() as? [NSAccessibilityElement])?
      .first(where: { $0.accessibilityRole() == .checkBox })
    precondition(selectAX != nil, "Hovered row must expose selection checkbox")
    if row.completed != nil {
      precondition(cell.needsDisplay, "Completed row must invalidate display when hovered")
    }
    cell.clearHover()
  }
}

// Opt in with HARU_DRAG_FRAMES=1 on a Mac with an active display.
// Use an empty HARU_TEST_DIR, just like the regular lifecycle suite.
@MainActor private final class ListFrameProbe: NSObject {
  let model = TaskList()
  let window = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 1080, height: 740),
    styleMask: [.titled, .resizable], backing: .buffered, defer: false)
  let drag = DragSessionCoordinator.shared
  let info = MockDraggingInfo()
  var table: NSTableView!
  var coordinator: TaskTableSurface.Coordinator!
  var phase = "rest"
  var samples: [String: Int] = [:]
  var worst: [String: CGFloat] = [:]
  var rows: [Todo] = []

  func pump(_ seconds: Double) {
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
  }

  func locate(_ view: NSView) -> NSTableView? {
    if let list = view as? NSTableView, list.dataSource is TaskTableSurface.Coordinator { return list }
    for child in view.subviews { if let hit = locate(child) { return hit } }
    return nil
  }

  func index(_ i: Int) -> Int {
    coordinator.items.firstIndex(of: .task(0, rows[i].id))!
  }

  @objc func frame(_ link: CADisplayLink) {
    func top(_ i: Int) -> CGFloat? {
      guard let row = table.rowView(atRow: index(i), makeIfNecessary: false) else { return nil }
      return row.layer?.presentation()?.frame.minY ?? row.frame.minY
    }
    // Read presentation layers, never the already-updated model frames.
    let layers = table.layer?.sublayers ?? []
    let x = TaskRowMetrics.hierarchyGuideX(parentDepth: 0)
    guard let parent = top(0), let next = top(4),
      let guide = layers.first(where: { $0.frame.width <= 1 && abs($0.frame.minX - x) <= 1 }),
      let line = guide.presentation()?.frame else { return }
    var error = max(abs(line.minY - parent - 36), abs(line.maxY - next + 9))
    if let wash = layers.first(where: { $0.cornerRadius == 6 })?.presentation(), wash.opacity > 0.002 {
      error = max(error, abs(wash.frame.minY - parent - 1), abs(wash.frame.maxY - next + 1))
    }
    samples[phase, default: 0] += 1
    worst[phase] = max(worst[phase] ?? 0, error)
  }

  func pickup() {
    let scope = DropPresentationID(windowID: window.windowNumber, paneID: ObjectIdentifier(model), surface: "list")
    drag.beginTaskDrag(ids: [rows[6].id], itemHeight: 34, sourceKind: .listRow, sourceScope: scope)
    drag.localPayload = rows[6].referenceText
    drag.beginDragging()
  }

  func point(_ i: Int, _ y: CGFloat) {
    info.mockLocation = table.convert(CGPoint(x: 145, y: coordinator.projectedLayout().starts[index(i)] + y), to: nil)
    precondition(table.draggingUpdated(info) == .move)
  }

  func run() throws {
    for i in 0..<8 {
      var row = Todo(title: "Frame sample \(i)", revision: 1)
      row.listRank = i * 100
      if (1...3).contains(i) { row.parentID = rows[0].id.uuidString }
      rows.append(row)
    }
    try TaskAccess.create(rows)
    model.reload()
    model.browse(.all)
    model.layout = .list
    model.setGrouping(nil)
    window.contentView = taskDesktop(model)
    window.isReleasedWhenClosed = false
    window.makeKeyAndOrderFront(nil)
    pump(0.5)
    table = locate(window.contentView!)
    coordinator = table.dataSource as? TaskTableSurface.Coordinator
    info.mockWindow = window
    let link = window.displayLink(target: self, selector: #selector(frame(_:)))
    link.add(to: .main, forMode: .common)
    pump(0.15)
    phase = "pickup"
    pickup()
    pump(0.24)
    phase = "inside"
    point(2, 3)
    pump(0.30)
    phase = "outside"
    point(5, 31)
    pump(0.30)
    for i in 0..<16 {
      phase = "rapid"
      point([1, 3, 5, 2][i % 4], 3)
      pump(0.044)
    }
    phase = "cancel"
    drag.cancelDrag()
    pump(0.36)
    phase = "pending"
    pickup()
    point(0, 14)
    pump(0.29)
    phase = "leave"
    coordinator.draggingExited()
    drag.cancelDrag()
    pump(0.32)
    phase = "hold"
    pickup()
    point(0, 14)
    pump(0.78)
    precondition(coordinator.activeSlot?.nested == true)
    phase = "settle"
    precondition(table.prepareForDragOperation(info) && table.performDragOperation(info))
    pump(0.20)
    phase = "handoff"
    table.concludeDragOperation(info)
    pump(0.38)
    link.invalidate()
    for name in samples.keys.sorted() {
      print(name, samples[name]!, "frames, maximum alignment error (pt)", worst[name]!)
    }
    for name in ["inside", "outside", "rapid", "cancel", "hold", "settle", "handoff"] {
      precondition(samples[name, default: 0] > 0, "No presentation frames for \(name)")
      precondition(worst[name, default: 0] <= 1 / window.backingScaleFactor,
        "Hierarchy detached from its rows during \(name)")
    }
    precondition(model.item(rows[6].id)?.parentID == rows[0].id.uuidString)
    window.orderOut(nil)
  }
}

@main
struct DragLifecycleTests {
  @MainActor
  static func main() {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    if ProcessInfo.processInfo.environment["HARU_DRAG_FRAMES"] == "1" {
      app.finishLaunching()
      try! ListFrameProbe().run()
      return
    }
    testSettleDraggingItemsUsesScreenCoordinatesAndPadding()
    testProductionListPresentationAndStress()
    testSubtreeDragCarryAndEdgeCases()
    testHoverSelectionCheckboxAndDragExclusion()
    testTaskLeadingVisualGeometry()
    testTokenSafeSessionCleanup()
    testPresentationScopedSourceVisibility()
    testMatrixPresentationReconciliationAndAnimations()
    testSuiteWideDragLifecycleAndReferenceCopy()
    // The synthetic native drag starts a tracking loop on the next run-loop turn.
    testPreviewPipelineAcrossSurfaces()
    print("All production drag lifecycle regression tests passed!")
  }
}
#endif

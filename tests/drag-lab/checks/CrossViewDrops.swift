import AppKit

@MainActor private final class DropBoard: BoardOperations {
  let w: TaskList
  var projection: BoardProjection
  init(_ w: TaskList) throws {
    self.w = w
    projection = try w.boardProjection()
  }
  func load() {
    if let next = try? w.boardProjection() { projection = next }
  }
}

@MainActor func checkCrossViewDrops(_ w: TaskList, grid: NSView, days: [CGRect], dates: [Date]) async throws {
  let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HARU_TEST_DIR"]!)
  let account = "drag-replay"
  let transport = DomainTransport(domain: .tasks, account: account)
  func peer(_ operation: HaruOperation) throws -> Storage.Reply<Todo> {
    try Storage.perform(Storage.Request(benchmark: .tasks, operation: operation, directory: root), as: Todo.self)
  }
  _ = try transport.bind()
  _ = try peer(.syncBind(account: account))
  let rows = ["First draft", "Second draft"].map { Todo(title: $0, revision: 1) }
  _ = try TaskAccess.create(rows)
  w.reload()
  let drag = DragSessionCoordinator.shared
  let regions = Regions.shared
  let refs = rows.map(\.referenceText)
  func start(_ kind: TaskDragSourceKind, _ surface: String) {
    drag.beginTaskDrag(ids: rows.map(\.id), sourceKind: kind,
      sourceScope: DropPresentationID(paneID: ObjectIdentifier(w), surface: surface))
    drag.localPayload = refs.joined(separator: "\n")
    drag.beginDragging()
  }
  func waitFor(_ condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(4)
    while !condition() {
      precondition(Date() < deadline, "Timed out waiting for cross-view move")
      try await Task.sleep(for: .milliseconds(20))
    }
  }
  func scheduled(_ date: Date?) -> Bool {
    rows.allSatisfy { w.item($0.id) != nil && w.item($0.id)?.taskDate?.start == date }
  }
  func target(_ i: Int, commit: Bool = false) -> Bool {
    regions.track(CGPoint(x: days[i].midX, y: days[i].midY), in: grid, commit: commit)
  }
  start(.other, "sidebar-tasks")
  let sidebar = DropPresentationID(paneID: ObjectIdentifier(w), surface: "sidebar-tasks")
  let schedule = DropPresentationID(paneID: ObjectIdentifier(w), surface: "sidebar-schedule")
  precondition(drag.suppressedSourceTaskIDs(in: sidebar) == Set(rows.map(\.id)))
  precondition(drag.suppressedSourceTaskIDs(in: schedule).isEmpty)
  precondition(target(6, commit: true))
  try await waitFor { scheduled(dates[6]) }
  w.reverseChange()
  try await waitFor { scheduled(nil) }
  print("PASS sidebar multi-task scheduling, source isolation and undo")
  start(.listRow, "list")
  precondition(target(7))
  try await Task.sleep(for: .milliseconds(300))
  grid.window?.displayIfNeeded()
  let slot = regions.landing(in: grid)
  var landing: CGRect?
  precondition(regions.track(CGPoint(x: days[7].midX, y: days[7].midY), in: grid,
    commit: true, nativeLanding: { landing = $0 }))
  precondition(slot != nil && landing == slot)
  try await waitFor { scheduled(dates[7]) }
  w.reload()
  precondition(scheduled(dates[7]))
  w.reverseChange()
  try await waitFor { scheduled(nil) }
  w.reverseChange(redo: true)
  try await waitFor { scheduled(dates[7]) }
  print("PASS multi-row list to calendar, reload, undo and redo")

  let oldGrouping = w.boardGrouping
  defer { w.boardGrouping = oldGrouping }
  w.boardGrouping = "Section"
  let board = try DropBoard(w)
  start(.other, "calendar")
  precondition(board.commitBoardDrop(refs, to: nil, column: TaskBoardColumn(id: "Drafts", title: "Drafts")))
  try await waitFor { rows.allSatisfy { w.item($0.id)?.section == "Drafts" } }
  precondition(scheduled(dates[7]))
  start(.boardCard, "board")
  precondition(target(9))
  regions.leave()
  precondition(target(10))
  regions.leave()
  drag.endDrag(committed: false)
  precondition(scheduled(dates[7]))
  start(.boardCard, "board")
  precondition(target(9, commit: true))
  try await waitFor { scheduled(dates[9]) }
  print("PASS calendar to board and back, exit, re-entry and cancellation")

  start(.other, "calendar")
  let moving = w.droppedTasks(from: refs)
  let list = TaskSection(day: dates[11], rows: [])
  let move = w.makeMoveSpec(for: moving, to: list)
  precondition(w.commitTaskDrop(moving, spec: move.spec))
  drag.endDrag(committed: true)
  try await waitFor { scheduled(dates[11]) }
  print("PASS calendar to dated list section")

  let packets = try transport.pending()
  precondition(!packets.isEmpty)
  for packet in packets {
    for _ in 0..<2 {
      _ = try peer(.syncImport(account: account, name: packet.name, payload: packet.payload.base64EncodedString()))
    }
  }
  try transport.acknowledge(packets.map(\.name))
  let restored = try peer(.load(version: nil)).rows ?? []
  for row in rows {
    let saved = restored.first { $0.id == row.id }
    precondition(saved?.taskDate?.start == dates[11] && saved?.section == "Drafts")
  }
  print("PASS duplicate packet replay to independent store")
}

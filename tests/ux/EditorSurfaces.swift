import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

@MainActor private func checkControls() {
  ExtensionRegistryTests.run()
  let container = MediaPreviewContainer(frame: CGRect(x: 0, y: 0, width: 624, height: 220))
  var fraction: CGFloat = 0.5
  container.fraction = { fraction }
  let card = PlatformView(frame: .zero)
  container.addSubview(card)
  container.placeCard()
  precondition(container.metrics.height(aspect: 1.5) == 220)
  precondition(card.frame == CGRect(x: 156, y: 4, width: 312, height: 212))
  fraction = 1
  container.placeCard()
  precondition(card.frame.width == 612)
  container.frame.size.width = 114
  container.placeCard()
  precondition(container.metrics.width == 90 && card.frame.width == 102)
  let image = CGContext(data: nil, width: 100, height: 60, bitsPerComponent: 8, bytesPerRow: 400,
    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
  let canvas = MediaPreviewImage.Canvas(frame: card.bounds)
  canvas.install()
  canvas.display(MediaPreviewImage(image: image))
  precondition(canvas.bitmap.contentsGravity == .resizeAspect)
  canvas.display(MediaPreviewImage(image: image, fill: true))
  precondition(canvas.bitmap.contentsGravity == .resizeAspectFill && canvas.bitmap.contents as AnyObject? === image)

  var actions = [String]()
  func row(_ title: String, remove: Bool) -> RelationshipRow {
    RelationshipRow(destination: NativeChoice(label: title, title: title, action: { actions.append(title) }),
      badge: "Cycle", remove: remove ? NativeChoice(label: "Remove", title: "", symbol: "xmark",
        action: { actions.append("remove " + title) }) : nil)
  }
  let controls = row("Old", remove: true).makeCoordinator()
  controls.update(row("Old", remove: true), enabled: true)
  controls.update(row("New", remove: true), enabled: true)
  controls.open.activate()
  controls.unlink.activate()
  precondition(actions == ["New", "remove New"])
  controls.update(row("Other", remove: false), enabled: false)
  precondition(!controls.open.isEnabled && controls.unlink.isHidden)
  controls.unlink.activate()
  precondition(actions.count == 2)
  checkEditorV3()
  #if os(macOS)
  checkNativeV3Persistence()
  checkObjectPublication()
  checkMoveIdentity()
  checkStructuralBoundaries()
  #endif
  print("PASS native attachment layout, image reuse and relationship actions")
}

#if os(macOS)
@MainActor private func checkStructuralBoundaries() {
  let list = NSMutableAttributedString(string: "• Parent\n  ☑ A\u{2028}a\n    • child\n  7. B\n• Next\n  • C")
  let ns = list.string as NSString
  let second = ns.range(of: "  7. B").location
  let next = ns.range(of: "• Next").location
  let a = BlockDropResolver.structuralBlock(at: 15, in: list, logicalLength: list.length)!
  let b = BlockDropResolver.structuralBlock(at: second, in: list, logicalLength: list.length)!
  func destination(_ item: BlockDropResolver.StructuralBlock, _ direction: Int) -> Int? {
    BlockDropResolver.adjacentMoveDestination(for: item, direction: direction, in: list, logicalLength: list.length)
  }
  precondition(a.moveRange == NSRange(location: 9, length: second - 9))
  precondition(destination(a, -1) == nil && destination(a, 1) == next)
  precondition(destination(b, -1) == 9 && destination(b, 1) == nil)
  let patch = BlockDropResolver.planMoveBlock(sourceBlock: a.moveRange, to: next, in: list,
    logicalLength: list.length, newlineAttributes: [:])!
  list.replaceCharacters(in: patch.range, with: patch.content)
  precondition(list.string == "• Parent\n  7. B\n  ☑ A\u{2028}a\n    • child\n• Next\n  • C")

  for (key, first, second, id) in [
    ("fence", "swift", "rust", "a"), ("fence", "swift", "swift", "b"),
    ("quote", "1", "NOTE", "a"), ("quote", "TIP", "TIP", "b"),
  ] {
    let cards = NSMutableAttributedString(string: "one\n\ntwo\nend")
    let left = NSRange(location: 0, length: 5)
    let right = NSRange(location: 5, length: 4)
    let end = NSRange(location: 9, length: 3)
    cards.addAttributes([RichRun.key(key): first, RichRun.key("blockId"): "a"], range: left)
    cards.addAttributes([RichRun.key(key): second, RichRun.key("blockId"): id], range: right)
    let anchors = BlockDropResolver.visualBlocks(in: cards, logicalLength: cards.length)
    precondition(anchors.map(\.range) == [left, right, end])
    precondition(BlockDropResolver.structuralBlock(at: 4, in: cards, logicalLength: cards.length)?.moveRange == left)
    precondition(BlockDropResolver.structuralBlock(at: 5, in: cards, logicalLength: cards.length)?.moveRange == right)
    let gap = BlockDropResolver.resolveDropGap(at: 50, sourceBlock: end, in: cards, logicalLength: cards.length) {
      CGRect(x: 0, y: CGFloat($0.location * 10), width: 80, height: CGFloat(($0.length + 1) * 10))
    }
    precondition(gap?.insertionOffset == 5 && gap?.guideY == 50 && gap?.gapIndex == 1)
    if key == "fence" {
      guard case .replace(let exit) = EditorKeyboard.codeReturnAction(in: cards,
        selection: NSRange(location: 4, length: 0), attributes: { _ in [:] }) else { preconditionFailure() }
      precondition(exit.range == NSRange(location: 3, length: 2))
    }
  }
}

@MainActor private func checkMoveIdentity() {
  for duplicate in [false, true] {
    let editor = NativeTextSystem.makeEditor()
    editor.allowsUndo = true
    editor.isRichText = true
    let original = duplicate ? "Aaa\nAaa\nAaa" : "Aaa\nBbb\nCcc"
    let moved = duplicate ? original : "Bbb\nCcc\nAaa"
    let marks = duplicate ? [] : [RichRun(kind: "bold", start: 0, length: 3, value: "1")]
    editor.loadRich(original, runs: marks, embeds: [])
    editor.setSelectedRange(NSRange(location: 0, length: 0))
    let storage = editor.textStorage!
    let ids = editor.projection.publication(in: storage).nativeBlocks.blocks.map(\.id)
    func check(moving: Bool) {
      let snapshot = editor.projection.publication(in: storage)
      let expected = moving ? [ids[1], ids[2], ids[0]] : ids
      let nodes = try! snapshot.typed!.dictionary()["nodes"] as! [[String: Any]]
      precondition(snapshot.nativeBlocks.blocks.map(\.id) == expected)
      precondition(nodes.map { $0["id"] as! String } == expected)
      precondition(snapshot.body == (moving ? moved : original))
      precondition(editor.selectedRange() == (moving ? NSRange(location: 8, length: 3) : NSRange(location: 0, length: 0)))
      if !duplicate {
        precondition(snapshot.runs == [RichRun(kind: "bold", start: moving ? 8 : 0, length: 3, value: "1")])
      }
      var note = Note(title: "Moved paragraphs", body: snapshot.body)
      note.richBlocks = snapshot.nativeBlocks
      note.richDocumentV3 = snapshot.typed
      note.richVersion = .v3
      let restored = try! JSONDecoder().decode(Note.self, from: JSONEncoder().encode(note))
      precondition(restored.richBlocks == snapshot.nativeBlocks && restored.richDocumentV3 == snapshot.typed)
    }
    check(moving: false)
    editor.moveEmbeddedRange(NSRange(location: 0, length: 4), to: 11)
    check(moving: true)
    precondition(editor.performSemanticUndo())
    check(moving: false)
    precondition(editor.performSemanticRedo())
    check(moving: true)
  }
}

@MainActor private func checkObjectPublication() {
  // Exercise the synchronous coordinator without writing to a user library.
  let store = Library<Note>()
  for table in [false, true] {
    let editor = NativeTextSystem.makeEditor()
    editor.isRichText = true
    editor.isEditable = true
    editor.allowsUndo = true
    editor.syncTypography(base: HaruDocumentTypography.bodyFont())
    let image = HaruEmbedAttachment(embedID: "photo", mediaKey: "key", kindRaw: "image")
    editor.makeAttachment = { _ in image }
    let block = HaruTableBlock.fromMarkdown("| A | B |\n| --- | --- |\n| One | Two |")!
    var row = Note(title: "Object acceptance", body: "\u{fffc}")
    row.revision = 1
    if !table { row.embeds = [DocumentEmbed(offset: 0, id: image.embedID)] }
    let runs = table ? RichDocument.runs(in: block.attributedPayload()) : []
    try! row.setSemanticRuns(runs)
    store.items = [row]
    editor.projection.bind(to: store, record: row.id)
    editor.loadRich(row.body, runs: runs, embeds: row.embeds ?? [], revision: row.revision)
    let coordinator = WritingView.Coordinator(.constant(""), record: row.id)
    var publications = 0
    var allow = false
    var sizes: [Double] = []
    coordinator.documentChanged = { snapshot in
      publications += 1
      guard allow else { return }
      if let size = snapshot.receipt?.resizes.first { sizes.append(size.updatedFraction) }
      try! snapshot.session!.publishProjection(snapshot.typed!, record: row.id, history: snapshot.history) { true }
      snapshot.accepted()
    }
    editor.delegate = coordinator
    let attachment = editor.textStorage!.attribute(.attachment, at: 0, effectiveRange: nil) as? HaruTableAttachment
    var next = block
    next.rows[0].cells[0] = HaruTableCell("Changed")
    func change() {
      if table { attachment!.onCommit?(next) }
      else {
        image.onResizeBegin?()
        image.displayFraction = 0.5
        image.onResize?(0.5)
      }
    }
    func changed() -> Bool { table ? attachment!.table == next : image.displayFraction == 0.5 }
    change()
    precondition(!changed() && !editor.editorHistory.canUndo && publications == 1)
    allow = true
    change()
    precondition(changed() && editor.editorHistory.undoDepth == 1 && publications == 2)
    allow = false
    precondition(!editor.performSemanticUndo() && changed() && publications == 3)
    precondition(editor.editorHistory.undoDepth == 1 && !editor.editorHistory.canRedo)
    allow = true
    precondition(editor.performSemanticUndo() && !changed() && publications == 4)
    precondition(editor.performSemanticRedo() && changed() && publications == 5)
    if !table { precondition(sizes == [0.5, 1, 0.5]) }
    withExtendedLifetime(coordinator) {}
  }
}

@MainActor private func checkNativeV3Persistence() {
  let root = ProcessInfo.processInfo.environment["HARU_TEST_DIR"] ?? NSTemporaryDirectory()
  let path = URL(fileURLWithPath: root).appendingPathComponent("native-v3-\(UUID().uuidString).sqlite").path
  let editor = NativeTextSystem.makeEditor()
  editor.isRichText = true
  editor.loadRich("", runs: [], embeds: [])
  editor.setSelectedRange(NSRange(location: 0, length: 0))
  for character in "- [ ] Native checklist" {
    editor.insertText(String(character), replacementRange: editor.selectedRange())
  }
  precondition(editor.string == "☐ Native checklist")
  let snapshot = editor.projection.publication(in: editor.textStorage!)
  if ProcessInfo.processInfo.environment["HARU_TEST_DIR"]?.hasPrefix("/tmp/haru-editor-check.") == true {
    #if TASKS
    let tasks = TaskList()
    let original = Todo(title: "Schedule stability")
    tasks.items = [original]
    var typed = original
    typed.body = snapshot.body
    typed.richVersion = .v3
    typed.richBlocks = snapshot.nativeBlocks
    typed.richDocumentV3 = snapshot.typed
    let revision = tasks.rowsRevision
    tasks.recordReplaced(original, with: typed)
    precondition(tasks.rowsRevision == revision, "Body publication rebuilt the task schedule")
    typed.reminder = Date()
    tasks.recordReplaced(original, with: typed)
    precondition(tasks.rowsRevision != revision, "Reminder change skipped the task schedule")
    #endif
    let store = Library<Note>()
    var previous = Note(title: "Refused local edit", body: "previous")
    previous.revision = 10
    store.items = [previous]
    store.recoveryOnly = true
    let readOnly = EditorProjection()
    readOnly.bind(to: store, record: previous.id)
    precondition(!readOnly.supportsEditing)
    precondition(!snapshot.save(to: store, record: previous.id))
    precondition(store.item(previous.id)?.body == "previous")
    precondition(store.pendingEditorDraft(for: previous.id)?.body == snapshot.body)
    precondition(store.pendingEditorDraft(for: UUID()) == nil)
    previous.revision += 1
    store.items = [previous]
    precondition(store.pendingEditorDraft(for: previous.id) == nil)

    store.recoveryOnly = false
    let other = Note(title: "Next record", body: "untouched")
    let ime = NativeTextSystem.makeEditor()
    ime.isRichText = true
    ime.allowsUndo = true
    ime.projection.bind(to: store, record: previous.id)
    ime.loadRich(previous.body, runs: [], embeds: [], revision: previous.revision)
    let owner = WritingView.Coordinator(.constant(""), record: previous.id)
    var saves: [EditorProjection.Publication] = []
    owner.documentChanged = { saves.append($0) }
    ime.delegate = owner
    let end = NSRange(location: previous.body.utf16.count, length: 0)
    let marked = NSRange(location: NSNotFound, length: 0)
    ime.setSelectedRange(end)
    ime.setMarkedText("ㅎ", selectedRange: NSRange(location: 1, length: 0), replacementRange: marked)
    precondition(ime.projection.session.composition.active?.provisionalText == "ㅎ")
    ime.setMarkedText("한글", selectedRange: NSRange(location: 1, length: 0), replacementRange: marked)
    precondition(ime.projection.session.composition.active?.provisionalText == "한글" && saves.isEmpty)
    ime.notePublishedRevision(previous.revision)
    previous.body = "Remote replacement"
    store.items = [previous, other]
    ime.projection.deferCompositionRefresh()
    ime.projection.deferCompositionRefresh()
    precondition(ime.projection.session.composition.deferredRemoteRevisions == [UInt64(previous.revision)])
    ime.finishCompositionForHandoff()
    ime.finishCompositionForHandoff()
    precondition(!ime.projection.session.composition.isComposing && saves.map(\.body) == ["previous한글"])
    precondition(!saves[0].save(to: store, record: other.id))
    precondition(!saves[0].save(to: store, record: previous.id))
    precondition(store.item(previous.id)?.body == previous.body && store.item(other.id)?.body == other.body)
    precondition(store.conflictingEditorDrafts(for: previous.id).map(\.body) == ["previous한글"])
    precondition(store.conflictingEditorDrafts(for: other.id).isEmpty)
    ime.insertText("!", replacementRange: marked)
    precondition(saves.count == 2 && !saves[1].save(to: store, record: previous.id))
    precondition(store.item(previous.id)?.body == "Remote replacement")
    precondition(!ime.loadRich("previous", runs: [], embeds: [], revision: previous.revision))
    let oldRevision = ime.projection.session.revision
    ime.projection.bind(to: store, record: previous.id)
    precondition(ime.projection.session.revision == oldRevision + 1)
    precondition(ime.loadRich(previous.body, runs: previous.richRuns, embeds: [], revision: previous.revision))
    precondition(!ime.projection.compositionConflicted && ime.string == previous.body)
    ime.projection.bind(to: store, record: other.id)
    ime.resetDocumentRevisionTracking()
    ime.loadRich(other.body, runs: [], embeds: [], revision: other.revision)
    ime.finishCompositionForHandoff()
    precondition(ime.string == "untouched" && saves.count == 2)
    withExtendedLifetime(owner) {}
  }
  var note = Note(title: "Native V3 checklist", body: snapshot.body)
  note.revision = 1
  try! note.setSemanticRuns(snapshot.runs)
  precondition(note.richVersion == .v3 && note.richDocumentV3 != nil)
  let payload = String(data: try! JSONEncoder().encode(note), encoding: .utf8)!
  let context = HaruContext(domain: "Notes", path: path, index: nil, now: Date().timeIntervalSince1970)
  _ = try! haruExecute(operation: .save(data: payload, media: nil), context: context, key: nil)

  // A background worker has its own Rust thread-local store and opens the same
  // file again, exercising persistence across a fresh connection.
  let completed = DispatchSemaphore(value: 0)
  let original = note
  Thread.detachNewThread {
    defer { completed.signal() }
    let response = try! haruExecute(operation: .load(version: nil), context: context, key: nil)
    let loaded = try! JSONSerialization.jsonObject(with: response) as! [String: Any]
    let rows = loaded["rows"] as! [[String: Any]]
    let row = rows.first { ($0["id"] as? String)?.lowercased() == original.id.uuidString.lowercased() }!
    let restored = try! JSONDecoder().decode(Note.self, from: JSONSerialization.data(withJSONObject: row))
    precondition(restored.body == original.body)
    precondition(restored.richVersion == .v3 && restored.richDocumentV3 == original.richDocumentV3)
    let nodes = try! restored.richDocumentV3!.dictionary()["nodes"] as! [[String: Any]]
    precondition(nodes.last?["kind"] as? String == "checklist")
  }
  precondition(completed.wait(timeout: .now() + 15) == .success)
  print("PASS native checklist V3 save and reopen")
}
#endif

@MainActor private func checkStructuralPublication() {
  typealias Node = [String: Any]
  let record = UUID()
  let first: Node = ["id": "first", "kind": "heading", "level": 1, "content": ["text": "First"]]
  let second: Node = ["id": "second", "kind": "heading", "level": 1, "content": ["text": "Second"]]
  let line: Node = ["id": "line", "kind": "paragraph", "content": ["text": "🌱"]]
  let item: Node = ["id": "item", "kind": "listItem", "children": [line]]
  let list: Node = ["id": "list", "kind": "bulletList", "items": [item]]
  let divider: Node = ["id": "rule", "kind": "divider"]
  let code: Node = ["id": "code", "kind": "codeBlock", "language": "swift", "source": "a\nb"]
  func typed(_ roots: [Node]) -> SemanticDocumentV3 {
    try! SemanticDocumentV3(validating: ["version": 3, "nodes": roots])
  }
  var requests = 0
  let live = EditorSession(executor: { requests += 1; return haruCommand(input: $0) })
  live.markerLengths = ["line": 2, "code": 1]
  try! live.synchronizeRecord(id: record.uuidString, revision: 1, body: "", blocks: nil,
    typed: typed([first, line, second]))
  try! live.openReplica(for: record)
  func publish(_ roots: [Node]) {
    let next = typed(roots)
    try! live.publishProjection(next, record: record) { true }
    let fresh = EditorSession(executor: { haruCommand(input: $0) })
    fresh.markerLengths = live.markerLengths
    fresh.visibility = live.visibility
    try! fresh.install(next.dictionary())
    precondition(live.projection == fresh.projection && live.outline == fresh.outline)
    precondition((try! SemanticDocumentV3(validating: live.documentJSON!)) == next)
    precondition(requests == 1, "A non-heading publication rebuilt the outline")
  }
  // A rejected insertion must leave the original descriptors and lookup
  // tables intact, including the newline on the last visible leaf.
  let initial = live.projection
  let rejected = typed([divider, first, line, second])
  precondition((try? live.publishProjection(rejected, record: record) { false }) == nil)
  precondition(live.projection == initial)
  publish([divider, first, line, second])
  publish([first, line, second])
  publish([first, list, second])
  publish([first, list, divider, second])
  publish([first, divider, second])
  publish([first, line, second])
  publish([first, divider, second])
  publish([first, divider, code, second])
  publish([first, divider, code, second, list])
  let tail: Node = ["id": "tail", "kind": "divider"]
  publish([first, divider, code, second, list, tail])
  publish([first, divider, code, second, list])
  publish([first, divider, code, second])
  live.visibility.narrow(to: "first")
  live.rebuildProjection()
  publish([first, divider, second])
  live.visibility.cycleVisibility(headingID: "first", outline: live.outline)
  live.rebuildProjection()
  publish([first, list, divider, second])
}

@MainActor private func checkNativePublication() {
  checkStructuralPublication()
  var row = Note(title: "Native publication", body: "é")
  row.revision = 9
  try! row.setSemanticRuns([])
  // Invalid history must fail before installation. A retry after host
  // rejection must publish exactly one inverse with its retained native values.
  do {
    let store = Library<Note>()
    store.items = [row]
    let adapter = EditorProjection()
    adapter.bind(to: store, record: row.id)
    let history = EditorHistory(documentID: row.id)
    history.projection = adapter
    let start = adapter.session.revision
    func candidate(_ origin: EditOrigin) -> EditorProjection.Publication {
      let point = NSRange(location: 1, length: 0)
      precondition(history.record(origin: origin, intent: .typing, policy: .coalesce,
        operation: .replaceText(TextReplacementOp(range: point, removed: NSAttributedString(string: ""),
          inserted: NSAttributedString(string: "a"))),
        selectionBefore: SelectionBookmark(range: point),
        selectionAfter: SelectionBookmark(range: NSRange(location: 2, length: 0)),
        awaitingPublication: true))
      return adapter.publicationForSave(in: NSTextStorage(string: "éa"))
    }
    let invalid = candidate(.remoteSync)
    precondition((try? adapter.session.publishProjection(invalid.typed!, record: row.id, history: invalid.history) {
      preconditionFailure("Invalid history reached the host")
    }) == nil)
    let edit = candidate(.userKeyboard)
    precondition((try? adapter.session.publishProjection(edit.typed!, record: row.id, history: edit.history) { false }) == nil)
    precondition(adapter.session.revision == start && !history.canUndo)
    try! adapter.session.publishProjection(edit.typed!, record: row.id, history: edit.history) { true }
    edit.accepted()
    precondition(adapter.session.revision == start + 1 && history.undoDepth == 1)
    precondition(history.performUndo { $0.operations.count == 1 } != nil)
    precondition(!history.canUndo && history.redoDepth == 1)
  }
  // A stale typing callback must not erase the redo branch or change
  // the coordinates from which the next live history rebase will start.
  do {
    let store = Library<Note>()
    store.items = [row]
    let adapter = EditorProjection()
    adapter.bind(to: store, record: row.id)
    let history = EditorHistory(documentID: row.id)
    history.projection = adapter
    let point = NSRange(location: 1, length: 0)
    func type(_ text: String, waiting: Bool) -> Bool {
      history.record(origin: .userKeyboard, intent: .typing, policy: .coalesce,
        operation: .replaceText(TextReplacementOp(range: point, removed: NSAttributedString(string: ""),
          inserted: NSAttributedString(string: text))),
        selectionBefore: SelectionBookmark(range: point),
        selectionAfter: SelectionBookmark(range: NSRange(location: 2, length: 0)),
        awaitingPublication: waiting)
    }
    precondition(type("a", waiting: false))
    precondition(history.performUndo { _ in true } != nil)
    adapter.sharedLedger?.projectedBody = row.body
    precondition(type("b", waiting: true))
    let stale = adapter.publicationForSave(in: NSTextStorage(string: "éb"))
    var remote = row
    remote.body = "different"
    try! remote.setSemanticRuns([])
    store.items = [remote]
    precondition(!stale.save(to: store, record: row.id))
    precondition(adapter.compositionConflicted && adapter.sharedLedger?.projectedBody == row.body)
    precondition(!history.canUndo && history.redoDepth == 1)
    precondition(store.conflictingEditorDrafts(for: row.id).first?.body == "éb")
    adapter.bind(to: store, record: row.id)
    adapter.didInstallConflictRefresh(EditorProjection.CompositionBase(remote))
    precondition(!adapter.compositionConflicted && adapter.session.matchesSource(remote,
      generation: adapter.session.projectedRevision))
  }
  // A record write outside the document (title, properties, links) advances
  // the revision without changing the payload. The next publication adopts
  // that revision instead of being refused into a session-only draft.
  do {
    let store = Library<Note>()
    store.items = [row]
    let adapter = EditorProjection()
    adapter.bind(to: store, record: row.id)
    let publication = adapter.publicationForSave(in: NSTextStorage(string: "éa"))
    var renamed = row
    renamed.title = "Renamed elsewhere"
    renamed.revision = row.revision + 1
    store.items = [renamed]
    precondition(!adapter.session.matchesSource(renamed, generation: publication.projectedRevision))
    precondition(!adapter.session.isSynchronized(renamed))
    precondition(adapter.session.acceptsSource(renamed, generation: publication.projectedRevision))
    precondition(adapter.session.isSynchronized(renamed))
    try! adapter.session.publishProjection(publication.typed!, record: row.id) { true }
    publication.accepted()
    precondition(adapter.session.revision == publication.projectedRevision! + 1)
    var saved = renamed
    saved.body = "éa"
    try! saved.setSemanticRuns([])
    saved.revision = renamed.revision + 1
    adapter.session.acknowledgeProjection(saved)
    precondition(adapter.session.isSynchronized(saved))
    var altered = saved
    altered.body = "changed elsewhere"
    try! altered.setSemanticRuns([])
    precondition(!adapter.session.acceptsSource(altered, generation: adapter.session.projectedRevision))
    var retitled = renamed
    retitled.title = "Third title"
    retitled.revision = renamed.revision + 1
    precondition(EditorProjection.CompositionBase(renamed).matches(EditorProjection.CompositionBase(retitled)))
    precondition(!EditorProjection.CompositionBase(renamed).matches(EditorProjection.CompositionBase(altered)))
  }
  let shared = EditorSession.DocumentState()
  let live = EditorSession(document: shared, executor: { haruCommand(input: $0) })
  try! live.synchronizeRecord(id: row.id.uuidString, revision: Int64(row.revision),
    body: row.body, blocks: row.richBlocks, typed: row.richDocumentV3)
  try! live.openReplica(for: row.id)
  let second = EditorSession(document: shared, executor: { haruCommand(input: $0) })
  second.rebuildProjection()
  try! second.adoptSelection(anchor: 1, head: 1)
  let start = live.revision
  var next = row
  next.body = "e\u{301}🌱"
  try! next.setSemanticRuns([])
  let typed = next.richDocumentV3!
  precondition((try? live.publishProjection(typed, record: row.id) { false }) == nil)
  precondition(live.revision == start && live.matchesSource(row, generation: start))
  try! live.publishProjection(typed, record: row.id) { true }
  live.acknowledgeProjection(next)
  precondition(live.revision == start + 1 && shared.replica.documentRevision == live.revision)
  precondition(!second.matchesSource(next, generation: start))
  second.rebuildProjection()
  precondition((second.selection?["head"] as? [String: Any])?["offset"] as? Int == 4)
  row = next
  try! next.setSemanticRuns([RichRun(kind: "bold", start: 2, length: 2, value: "1")])
  let styled = next.richDocumentV3!
  try! live.publishProjection(styled, record: row.id) { true }
  live.acknowledgeProjection(next)
  precondition(live.revision == start + 2 && live.lastChangeMap?.transforms.isEmpty == true)
  precondition(!live.matchesSource(row, generation: live.revision))
  precondition(live.matchesSource(next, generation: live.revision))
  var failed = next
  failed.revision -= 1
  shared.realignSource(preserving: failed, failed: next.revision)
  precondition(live.matchesSource(failed, generation: live.revision))
  let id = live.projection.nodes[0].nodeID
  let command = try! live.dispatchStructural(steps: [["step": "replaceText", "node_id": id,
    "start": 0, "removed_len": 0, "text": "!"]])
  let doc = try! SemanticDocumentV3(validating: command["doc"] as! [String: Any])
  try! live.publishProjection(doc, record: row.id) { true }
  precondition(live.revision == start + 3 && shared.replica.documentRevision == live.revision)
  precondition((try! live.search(query: "!")).count == 1)
}

@MainActor private func checkEditorV3() {
  checkNativePublication()
  // 1. Live Rust UniFFI EditorV3 session: V2->V3 migration, outline, search & atomic replaceAll
  do {
    let plain = EditorSession(executor: { haruCommand(input: $0) })
    try! plain.synchronizeRecord(id: "breaks", revision: 1, body: "a\u{2028}b\r\nc",
      blocks: nil, typed: nil)
    precondition(plain.projection.nodes.count == 2)
    precondition(SemanticDocumentV3.Value.object(["text": .string("é")]) !=
      .object(["text": .string("e\u{301}")]))
  }
  do {
    var requests = 0
    let live = EditorSession(executor: { requests += 1; return haruCommand(input: $0) })
    var prior: SemanticBlocks?
    var priorDocument: SemanticDocumentV3?
    for (index, text) in ["ab", "a\nb", "a\n🌱\nb", "ab"].enumerated() {
      let body = "Start\n" + text + "\nEnd\nAfter"
      let runs = [RichRun(kind: "heading", start: 0, length: 5, value: "1"),
        RichRun(kind: "heading", start: 7 + text.utf16.count, length: 3, value: "2")]
      let blocks = SemanticBlocks(body: body, runs: runs, embeds: [], previous: prior, edit: nil)
      let doc = try! SemanticDocumentV3.converting(blocks, previous: prior, document: priorDocument)
      try! live.synchronizeRecord(id: "splits", revision: Int64(index + 1), body: body, blocks: blocks, typed: doc)
      let fresh = EditorSession(executor: { haruCommand(input: $0) })
      try! fresh.install(doc.dictionary())
      precondition(live.outline == fresh.outline && live.projection == fresh.projection && live.outline.count == 2)
      precondition(requests == 1, "A paragraph split or join rebuilt the heading outline")
      prior = blocks
      priorDocument = doc
    }
  }
  let session = EditorSession(executor: { haruCommand(input: $0) })
  let v2Blocks: [[String: Any]] = [
    ["id": "h-arch", "kind": "heading", "text": "Architecture\n", "marks": [["kind": "heading", "start": 0, "length": 12, "value": "1"]], "objects": []],
    ["id": "h-model", "kind": "heading", "text": "Model\n", "marks": [["kind": "heading", "start": 0, "length": 5, "value": "2"]], "objects": []],
    ["id": "p-body", "kind": "paragraph", "text": "Haru engine prose\n", "marks": [], "objects": []],
    ["id": "c-code", "kind": "code", "text": "let haru = 3;\n", "marks": [["kind": "fence", "start": 0, "length": 14, "value": "rust"]], "objects": []],
    ["id": "t-blk", "kind": "table", "text": "\u{fffc}", "marks": [], "objects": [[
      "id": "tbl-1", "offset": 0, "kind": "table",
      "table": [
        "alignments": ["l"],
        "header": ["cells": [["text": "Col", "runs": []]]],
        "rows": [["cells": [["text": "Haru cell", "runs": []]]]]
      ]
    ]]]
  ]
  // Exercise one headless compound command across UniFFI, including a failure
  // after two valid steps. No mounted table or attachment provider participates.
  do {
    let headless = EditorSession(executor: { haruCommand(input: $0) })
    _ = try! headless.loadFromV2Blocks(v2Blocks)
    let before = headless.revision
    let steps: [[String: Any]] = [
      ["step": "insertNode", "index": 5, "node": ["id": "drawing", "kind": "drawing", "attachment": "asset"]],
      ["step": "tableEdit", "table_id": "tbl-1", "op": ["op": "setCellText", "row": 1, "col": 0,
        "start": 0, "removed_len": 9, "text": "Updated cell"] as [String: Any]],
      ["step": "insertNode", "index": 6, "node": ["id": "entity", "kind": "entityEmbed", "entity_id": "note"]]
    ]
    let invalid = Array(steps.prefix(2)) + [["step": "deleteNode", "node_id": "unknown"]]
    precondition((try? headless.dispatchStructural(steps: invalid)) == nil)
    precondition(headless.revision == before && (try! headless.search(query: "Updated cell")).isEmpty)
    let response = try! headless.dispatchStructural(steps: steps)
    precondition(headless.revision == before + 1 && (try! headless.search(query: "Updated cell")).count == 1)
    let doc = response["doc"] as! [String: Any]
    let nodes = doc["nodes"] as! [[String: Any]]
    precondition(nodes[5]["attachment"] as? String == "asset" && nodes[6]["entity_id"] as? String == "note")
    let copied = try! headless.callRust(op: "extractSlice", payload: ["doc": doc, "selection": ["kind": "all"]])
    precondition(copied["status"] as? String == "content")
  }
  _ = try! session.loadFromV2Blocks(v2Blocks)
  precondition(session.outline.count == 2)
  precondition(session.outline[0].headingID == "h-arch" && session.outline[0].directChildHeadingIDs == ["h-model"])

  // Rust unified search across paragraph + code + table cell
  let hits = try! session.search(query: "haru")
  precondition(hits.count == 3, "Expected 3 V3 search hits across prose, code, and table cell, got \(hits.count)")
  let changed = try! session.replaceAll(query: "haru", replacement: "Scope")
  precondition(changed.count == 3)
  precondition((try! session.search(query: "haru")).isEmpty)
  precondition((try! session.search(query: "Scope")).count == 3)

  // 2. ProjectionIndex: bidirectional mapping + incremental delta equivalence + decorator cache
  session.rebuildProjection()
  precondition(session.projection.decoratorPositions["tbl-1"] != nil)
  let pPoint = SemanticTextPoint(nodeID: "p-body", utf16Offset: 5)
  let nativeOff = session.projection.nativeOffset(for: pPoint)!
  let roundTripped = session.projection.semanticPoint(forNativeOffset: nativeOff)!
  precondition(roundTripped.nodeID == "p-body" && roundTripped.utf16Offset == 5)
  var incremental = session.projection
  precondition(incremental.applyTextDelta(nodeID: "p-body", deltaUTF16: 4))
  precondition(incremental.totalUTF16Length == session.projection.totalUTF16Length + 4)

  // 3. VisibilityState: Org-mode Folded -> Children -> Subtree cycling & narrowing
  var vis = VisibilityState()
  precondition(vis.cycleVisibility(headingID: "h-arch", outline: session.outline) == .folded)
  let foldedMask = vis.visibleNodeMask(nodeCount: 5, outline: session.outline)
  precondition(foldedMask == [true, false, false, false, false])
  precondition(vis.cycleVisibility(headingID: "h-arch", outline: session.outline) == .children)
  let childrenMask = vis.visibleNodeMask(nodeCount: 5, outline: session.outline)
  precondition(childrenMask == [true, true, false, false, false])
  vis.reveal(nodeIndex: 2, outline: session.outline)
  precondition(vis.visibleNodeMask(nodeCount: 5, outline: session.outline) == [true, true, true, true, true])
  vis.narrow(to: "h-model")
  precondition(vis.visibleNodeMask(nodeCount: 5, outline: session.outline) == [false, true, true, true, true])
  var disclosures = VisibilityState()
  precondition(disclosures.toggleDisclosure("outer") == true)
  precondition(disclosures.isDisclosureCollapsed("outer"))
  precondition(disclosures.toggleDisclosure("inner") == true)
  precondition(disclosures.toggleDisclosure("outer") == false)
  precondition(!disclosures.isDisclosureCollapsed("outer") && disclosures.isDisclosureCollapsed("inner"))
  disclosures.expandAllDisclosures()
  precondition(disclosures.collapsedDisclosureIDs.isEmpty)
  vis.widen()

  // 4. CompositionCoordinator + ExtensionRegistry IME safety
  var comp = CompositionCoordinator()
  let ext = ExtensionRegistry.haruDefaults()
  precondition(ext.matchInputRule(lineText: "## ", caretUTF16: 3, composition: comp)?.payload == "2")
  comp.beginComposition(nodeID: "p-body", originSelection: pPoint, markedRange: NSRange(location: 0, length: 1), provisionalText: "ㅎ")
  precondition(!comp.shouldPublishNativeEdit && !comp.shouldTriggerInputRules && !comp.shouldReconcileSelection)
  precondition(ext.matchInputRule(lineText: "## ", caretUTF16: 3, composition: comp) == nil)
  precondition(comp.classifyRemoteUpdate(revision: 4, affectedNodeIDs: ["c-code"]) == .applyImmediately)
  precondition(comp.classifyRemoteUpdate(revision: 5, affectedNodeIDs: ["p-body"]) == .deferUntilCommit)
  let committed = comp.commitComposition(finalText: "한글", survivingNodeIDs: ["h-arch"])
  precondition(committed.recovery == .insertRecoveredParagraph(text: "한글") && committed.deferredRevisions == [5])

  // 5. Movement capabilities are separated from editing roles (Linear-style handles)
  precondition(BlockSchema.spec(for: .paragraph).editingRole == .textFlow)
  precondition(BlockSchema.spec(for: .paragraph).capabilities.moveUnit == .node)
  precondition(BlockSchema.spec(for: .heading).capabilities.moveUnit == .outlineSection)
  precondition(BlockSchema.spec(for: .list).capabilities.moveUnit == .subtree)
  precondition(BlockSchema.spec(for: .quote).capabilities.moveUnit == .subtree)
  precondition(BlockSchema.spec(for: .code).capabilities.moveUnit == .node)
  precondition(BlockSchema.spec(for: .table).capabilities.moveUnit == .node)
  precondition(BlockSchema.spec(for: .equation).capabilities.moveUnit == .node)
  precondition(BlockSchema.spec(for: .diagram).capabilities.moveUnit == .node)
  precondition(BlockSchema.spec(for: .media).capabilities.moveUnit == .node)
  precondition(BlockSchema.isHandleEligible(kind: .paragraph, text: "Hello", isEditable: true))
  precondition(!BlockSchema.isHandleEligible(kind: .paragraph, text: "", isEditable: true))
  precondition(!BlockSchema.isHandleEligible(kind: .paragraph, text: " \t\n ", isEditable: true))
  precondition(BlockSchema.isHandleEligible(kind: .code, text: "", isEditable: true))
  precondition(BlockSchema.isHandleEligible(kind: .table, text: "", isEditable: true))
  precondition(!BlockSchema.isHandleEligible(kind: .paragraph, text: "Hello", isEditable: false))
  precondition(!BlockSchema.isHandleEligible(kind: .paragraph, text: "Hello", isEditable: true, hasConflictingInteraction: true))

  // 5b. Nested semantic projection: listItem -> paragraph/nested list, containers,
  // section span, deep offset mapping, and anchored structural transactions.
  let nested = EditorSession(executor: { haruCommand(input: $0) })
  let nestedBlocks: [[String: Any]] = [
    ["id": "h-one", "kind": "heading", "text": "One\n", "marks": [["kind": "heading", "start": 0, "length": 3, "value": "1"]], "objects": []],
    ["id": "p-body", "kind": "paragraph", "text": "Body\n", "marks": [], "objects": []],
    ["id": "l-parent", "kind": "list", "text": "• Parent\n", "marks": [], "objects": []],
    ["id": "l-child", "kind": "list", "text": "  • Child\n", "marks": [], "objects": []],
    ["id": "p-tail", "kind": "paragraph", "text": "Tail\n", "marks": [], "objects": []],
    ["id": "h-two", "kind": "heading", "text": "Two\n", "marks": [["kind": "heading", "start": 0, "length": 3, "value": "1"]], "objects": []],
    ["id": "p-last", "kind": "paragraph", "text": "Last\n", "marks": [], "objects": []],
  ]
  _ = try! nested.loadFromV2Blocks(nestedBlocks)
  precondition(nested.outline.count == 2)
  nested.rebuildProjection()
  let nestedProj = nested.projection
  precondition(nestedProj.node(forID: "l-parent:list") != nil)
  precondition(nestedProj.node(forID: "l-parent")?.parentID == "l-parent:list")
  precondition(nestedProj.node(forID: "l-parent")?.depth == 1)
  precondition(nestedProj.node(forID: "l-parent:p")?.parentID == "l-parent")
  precondition(nestedProj.node(forID: "l-parent:p")?.depth == 2)
  precondition(nestedProj.node(forID: "l-child:p")?.depth == 4)
  let childPoint = SemanticTextPoint(nodeID: "l-child:p", utf16Offset: 2)
  let childNative = nestedProj.nativeOffset(for: childPoint)!
  let childRound = nestedProj.semanticPoint(forNativeOffset: childNative)!
  precondition(childRound.nodeID == "l-child:p" && childRound.utf16Offset == 2,
    "Deepest semantic mapping must resolve nested leaf nodes: \(childRound)")
  let parentSpan = nestedProj.subtreeRange(for: "l-parent")!
  precondition(parentSpan.length > 0 && NSLocationInRange(childNative, parentSpan),
    "List item container span must include nested descendants")
  precondition(nestedProj.containerRange(for: "l-parent:list") == parentSpan)
  let sectionOne = nestedProj.sectionRange(for: "h-one")!
  let hTwoNode = nestedProj.node(forID: "h-two")!
  precondition(sectionOne.location == nestedProj.node(forID: "h-one")!.location)
  precondition(NSMaxRange(sectionOne) == hTwoNode.location,
    "Heading section must stop before the next heading of equal/higher level")

  // Anchored move across a heading boundary, routed through the shared transaction engine.
  let moveResult = try! nested.moveNode("p-tail", anchor: .after("h-one"))
  precondition((moveResult["changedNodes"] as? [String])?.contains("p-tail") == true)
  let afterMoveIDs = (nested.documentJSON!["nodes"] as! [[String: Any]]).map { $0["id"] as! String }
  precondition(afterMoveIDs.prefix(3) == ["h-one", "p-tail", "p-body"], "Unexpected anchored order: \(afterMoveIDs)")
  let movedOutline = try! nested.relocateSection(headingID: "h-two", destination: ["After": "h-one"])
  precondition(movedOutline.contains { $0.headingID == "h-two" })
  let afterRelocateIDs = (nested.documentJSON!["nodes"] as! [[String: Any]]).map { $0["id"] as! String }
  precondition(afterRelocateIDs.contains("p-last"))
  precondition(afterRelocateIDs.first == "h-one")

  // 6. Live OutlineNavigatorModel (EditorSession + VisibilityState + Rust outline commands)
  let outlineDocument = EditorSession.DocumentState()
  let nav = OutlineNavigatorModel(document: outlineDocument)
  let outlineBody = "Architecture\nModel\nModel body\nRendering\nTextKit\nTextKit body"
  let headingRuns = ["Architecture", "Model", "Rendering", "TextKit"].enumerated().map { index, title in
    let range = (outlineBody as NSString).range(of: title)
    return RichRun(kind: "heading", start: range.location, length: range.length,
      value: ["1", "2", "2", "3"][index])
  }
  let outlineBlocks = SemanticBlocks(body: outlineBody, runs: headingRuns,
    embeds: [], previous: nil, edit: nil)
  nav.sync(noteID: "note-outline-1", revision: 1, body: outlineBody,
    richBlocks: outlineBlocks, document: outlineDocument, typed: try! SemanticDocumentV3.converting(outlineBlocks))
  precondition(nav.entries.count == 4)
  precondition(nav.entries[0].title == "Architecture" && nav.entries[0].level == 1)
  nav.cycleVisibility(headingID: nav.entries[0].id)
  precondition(nav.entries[0].visibility == .folded && nav.entries[1].isHiddenByAncestor)
  nav.cycleVisibility(headingID: nav.entries[0].id)
  precondition(nav.entries[0].visibility == .children && !nav.entries[1].isHiddenByAncestor && nav.entries[3].isHiddenByAncestor)
  nav.toggleNarrow(headingID: nav.entries[2].id)
  precondition(nav.narrowedTitle == "Rendering")
  nav.widen()
  precondition(nav.narrowedTitle == nil)
  let promoted = nav.applyOutlineCommand("Promote", headingID: nav.entries[2].id)
  precondition(promoted == outlineBody && nav.entries[2].level == 1 && nav.entries[3].level == 2)
  precondition(nav.committedPayload != nil && nav.nativeBlocks?.runs.filter { $0.kind == "heading" }
    .map(\.value) == ["1", "2", "1", "2"])

  let richBody = "One\n☑ Keep\n  • Nested\nTwo\nTail"
  let secondHeading = (richBody as NSString).range(of: "Two")
  let blocks = SemanticBlocks(body: richBody, runs: [
    RichRun(kind: "heading", start: 0, length: 3, value: "1"),
    RichRun(kind: "heading", start: secondHeading.location, length: 3, value: "1"),
    RichRun(kind: "bold", start: 6, length: 4, value: "1")
  ], embeds: [], previous: nil, edit: nil)
  let richDocument = EditorSession.DocumentState()
  nav.sync(noteID: "rich", revision: 2, body: richBody, richBlocks: blocks, document: richDocument)
  precondition(nav.session.document === richDocument)
  precondition(nav.entries.count == 2 && nav.entries[1].utf16Offset == secondHeading.location)
  let moved = nav.applyOutlineCommand("MoveUp", headingID: nav.entries[1].id)
  precondition(moved == "Two\nTail\nOne\n☑ Keep\n  • Nested", "Outline move lost list content: \(String(describing: moved))")
  precondition(nav.nativeBlocks?.blocks.map(\.id) == [3, 4, 0, 1, 2].map { blocks.blocks[$0].id })
  precondition(nav.nativeBlocks?.runs.contains { $0.kind == "bold" && $0.start == 15 } == true)

  let peerOutline = OutlineNavigatorModel(document: richDocument)
  let revisionAfterMove = nav.session.revision
  peerOutline.sync(noteID: "rich", revision: 2, body: richBody, richBlocks: blocks,
    document: nav.session.document)
  precondition(peerOutline.entries.first?.title == "Two")
  precondition(peerOutline.nativeBlocks == nav.nativeBlocks && nav.session.revision == revisionAfterMove)
  peerOutline.cycleGlobalVisibility()
  precondition(nav.session.document === peerOutline.session.document)
  precondition(nav.session !== peerOutline.session)

  // Entity writes always produce a validated V3 payload and preserve it across coding.
  var sampleNote = Note(title: "V3 Entity Test", body: "Hello")
  try! sampleNote.setSemanticRuns([])
  precondition(sampleNote.richVersion == .v3 && sampleNote.richDocumentV3 != nil)
  let reopened = try! JSONDecoder().decode(Note.self, from: JSONEncoder().encode(sampleNote))
  precondition(reopened.richDocumentV3 == sampleNote.richDocumentV3)
  let maxUnsignedMetadata = Data(#"{"version":3,"nodes":[{"id":"p","kind":"paragraph","native":{"counter":18446744073709551615}}]}"#.utf8)
  let metadata = try! JSONDecoder().decode(SemanticDocumentV3.self, from: maxUnsignedMetadata)
  let metadataRoundTrip = String(data: try! JSONEncoder().encode(metadata), encoding: .utf8)!
  precondition(metadataRoundTrip.contains("18446744073709551615"), "V3 metadata UInt64 changed during Codable round-trip")
  let originalText = "Before\nA🌱lpha\nAfter"
  let originalBlocks = SemanticBlocks(body: originalText, runs: [], embeds: [], previous: nil, edit: nil)
  let originalV3 = try! SemanticDocumentV3.converting(originalBlocks)
  let nsOriginal = originalText as NSString
  let replaced = nsOriginal.range(of: "🌱")
  let updatedText = nsOriginal.replacingCharacters(in: replaced, with: "e\u{301}")
  let unicodeEdit = EditorPositionMap(removed: replaced, insertedLength: "e\u{301}".utf16.count)
  let updatedBlocks = SemanticBlocks(body: updatedText, runs: [], embeds: [], previous: originalBlocks, edit: unicodeEdit)
  let incrementalV3 = try! SemanticDocumentV3.converting(updatedBlocks,
    previous: originalBlocks, document: originalV3)
  let fullV3 = try! SemanticDocumentV3.converting(updatedBlocks)
  let originalNodes = try! originalV3.dictionary()["nodes"] as! [[String: Any]]
  let incrementalNodes = try! incrementalV3.dictionary()["nodes"] as! [[String: Any]]
  func paragraphText(_ node: [String: Any]) -> String {
    let content = node["content"] as! [String: Any]
    return content["text"] as! String
  }
  precondition(incrementalV3 == fullV3, "Incremental UTF-16 conversion differs from full conversion")
  precondition(originalNodes[0]["id"] as? String == incrementalNodes[0]["id"] as? String
    && originalNodes[2]["id"] as? String == incrementalNodes[2]["id"] as? String,
    "Incremental conversion changed sibling node IDs")
  precondition(paragraphText(originalNodes[1]) == "A🌱lpha"
    && paragraphText(incrementalNodes[1]) == "Ae\u{301}lpha",
    "Incremental conversion lost old/new Unicode text")
  let splitText = (updatedText as NSString).replacingCharacters(in: NSRange(location: 7, length: 0), with: "\n")
  let splitBlocks = SemanticBlocks(body: splitText, runs: [], embeds: [], previous: updatedBlocks,
    edit: EditorPositionMap(removed: NSRange(location: 7, length: 0), insertedLength: 1))
  let splitV3 = try! SemanticDocumentV3.converting(splitBlocks, previous: updatedBlocks, document: incrementalV3)
  precondition(splitV3 == (try! SemanticDocumentV3.converting(splitBlocks)))
  let joinedV3 = try! SemanticDocumentV3.converting(updatedBlocks, previous: splitBlocks, document: splitV3)
  precondition(joinedV3 == fullV3)

  // Grouped native blocks are normalized only as their affected group. The
  // surrounding semantic roots and the complete result must match a full
  // conversion for list, quote and code edits.
  let groupedText = "Before\n• one\n• two\n• three\nBetween\nQuote one\nQuote two\nAfter quote\nCode one\nCode two\nCode three\nAfter\n"
  let groupedNS = groupedText as NSString
  var groupedRuns = [RichRun]()
  for needle in ["Quote one", "Quote two"] {
    let range = groupedNS.range(of: needle)
    groupedRuns.append(RichRun(kind: "quote", start: range.location,
      length: needle.utf16.count, value: "1"))
  }
  for needle in ["Code one", "Code two", "Code three"] {
    let range = groupedNS.range(of: needle)
    groupedRuns.append(RichRun(kind: "fence", start: range.location,
      length: needle.utf16.count, value: "swift"))
  }
  let groupedBlocks = SemanticBlocks(body: groupedText, runs: groupedRuns, embeds: [], previous: nil, edit: nil)
  let groupedV3 = try! SemanticDocumentV3.converting(groupedBlocks)
  // A large splice touches many independent roots. Every changed source
  // must be represented, including the roots between two distant changes.
  let lines = (0..<256).map { "Line \($0)\n" }.joined()
  let before = "Prefix\n" + lines + "Suffix"
  let after = "Prefix\n" + lines.replacingOccurrences(of: "Line", with: "Body") + "Suffix"
  let base = SemanticBlocks(body: before, runs: [], embeds: [], previous: nil, edit: nil)
  let manyChanges = SemanticBlocks(body: after, runs: [], embeds: [], previous: base,
    edit: EditorPositionMap(removed: NSRange(location: 7, length: lines.utf16.count), insertedLength: lines.utf16.count))
  var convertedRoots = [Int]()
  let spliced = try! SemanticDocumentV3.converting(manyChanges, previous: base, document: SemanticDocumentV3.converting(base),
    onConvertedBlockCount: { convertedRoots.append($0) })
  precondition(spliced == (try! SemanticDocumentV3.converting(manyChanges)) && convertedRoots == [256])
  let groupedSource = groupedText as NSString
  let groupedCases: [(String, Int)] = [("two", 3), ("Quote two", 2), ("Code two", 3)]
  for (needle, expectedBlockCount) in groupedCases {
    let target = groupedSource.range(of: needle)
    precondition(target.location != NSNotFound)
    let changedText = groupedSource.replacingCharacters(in: target, with: String(repeating: "X", count: target.length))
    let changedMap = EditorPositionMap(removed: target, insertedLength: target.length)
    let changedBlocks = SemanticBlocks(body: changedText, runs: groupedRuns, embeds: [],
      previous: groupedBlocks, edit: changedMap)
    var convertedCounts = [Int]()
    let changedDocument = try! SemanticDocumentV3.converting(changedBlocks,
      previous: groupedBlocks, document: groupedV3,
      onConvertedBlockCount: { convertedCounts.append($0) })
    let fullDocument = try! SemanticDocumentV3.converting(changedBlocks)
    precondition(changedDocument == fullDocument,
      "Incremental grouped conversion differed from full conversion for \(needle)")
    precondition(convertedCounts == [expectedBlockCount],
      "Expected bounded \(needle) conversion of \(expectedBlockCount) blocks, got \(convertedCounts)")
    let oldNodes = try! groupedV3.dictionary()["nodes"] as! [[String: Any]]
    let newNodes = try! changedDocument.dictionary()["nodes"] as! [[String: Any]]
    precondition(oldNodes.first?["id"] as? String == newNodes.first?["id"] as? String
      && oldNodes.last?["id"] as? String == newNodes.last?["id"] as? String,
      "Grouped edit changed an unrelated sibling identity")
  }
  let listLine = groupedSource.range(of: "two\n")
  let splitAt = listLine.location + listLine.length - 1
  let splitMap = EditorPositionMap(removed: NSRange(location: splitAt, length: 0), insertedLength: 1)
  let splitListText = groupedSource.replacingCharacters(in: splitMap.removed, with: "\n")
  func mapRuns(_ runs: [RichRun], through map: EditorPositionMap) -> [RichRun] {
    runs.map { run in
      var mapped = run
      let range = map.map(run.range)
      mapped.start = range.location
      mapped.length = range.length
      return mapped
    }
  }
  let splitListBlocks = SemanticBlocks(body: splitListText, runs: mapRuns(groupedRuns, through: splitMap), embeds: [],
    previous: groupedBlocks,
    edit: splitMap)
  let splitListV3 = try! SemanticDocumentV3.converting(splitListBlocks,
    previous: groupedBlocks, document: groupedV3)
  precondition(splitListV3 == (try! SemanticDocumentV3.converting(splitListBlocks)),
    "List split changed grouped semantic conversion")
  let joinMap = EditorPositionMap(removed: NSRange(location: splitAt, length: 1), insertedLength: 0)
  let joinedListText = (splitListText as NSString).replacingCharacters(in: joinMap.removed, with: "")
  let joinedListBlocks = SemanticBlocks(body: joinedListText,
    runs: mapRuns(mapRuns(groupedRuns, through: splitMap), through: joinMap), embeds: [],
    previous: splitListBlocks,
    edit: joinMap)
  let joinedListV3 = try! SemanticDocumentV3.converting(joinedListBlocks,
    previous: splitListBlocks, document: splitListV3)
  precondition(joinedListV3 == (try! SemanticDocumentV3.converting(joinedListBlocks)),
    "List join changed grouped semantic conversion")

  // A split moves the roots after the list. Exercise the shifted cache, its
  // decoded (uncached) equivalent, and the original snapshot independently.
  let splitWire = try! JSONEncoder().encode(splitListV3)
  let splitFields = try! JSONSerialization.jsonObject(with: splitWire) as! [String: Any]
  precondition(Set(splitFields.keys) == ["version", "nodes"])
  let decodedSplit = try! JSONDecoder().decode(SemanticDocumentV3.self, from: splitWire)
  precondition(decodedSplit == splitListV3)
  let suffixRange = (splitListText as NSString).range(of: "Code three")
  let suffixText = (splitListText as NSString).replacingCharacters(in: suffixRange, with: "Code THREE")
  let suffixBlocks = SemanticBlocks(body: suffixText, runs: mapRuns(groupedRuns, through: splitMap), embeds: [],
    previous: splitListBlocks, edit: EditorPositionMap(removed: suffixRange, insertedLength: suffixRange.length))
  let suffixFull = try! SemanticDocumentV3.converting(suffixBlocks)
  for base in [splitListV3, decodedSplit] {
    var counts = [Int]()
    let suffix = try! SemanticDocumentV3.converting(suffixBlocks, previous: splitListBlocks, document: base,
      onConvertedBlockCount: { counts.append($0) })
    precondition(suffix == suffixFull && counts == [3], "Shifted code group lost its source roots")
  }

  let mediaText = "Before\n\u{fffc}\nAfter\n"
  let mediaBlocks = SemanticBlocks(body: mediaText, runs: [],
    embeds: [DocumentEmbed(offset: 7, id: "media-before")], previous: nil, edit: nil)
  let mediaV3 = try! SemanticDocumentV3.converting(mediaBlocks)
  let updatedMediaBlocks = SemanticBlocks(body: mediaText, runs: [],
    embeds: [DocumentEmbed(offset: 7, id: "media-after")], previous: mediaBlocks, edit: nil)
  var mediaCounts = [Int]()
  let updatedMediaV3 = try! SemanticDocumentV3.converting(updatedMediaBlocks,
    previous: mediaBlocks, document: mediaV3, onConvertedBlockCount: { mediaCounts.append($0) })
  precondition(updatedMediaV3 == (try! SemanticDocumentV3.converting(updatedMediaBlocks))
    && mediaCounts == [1], "Media object update did not use one bounded block conversion")

  let oldTable = HaruTableBlock(alignments: [.left],
    header: HaruTableRow(strings: ["Name"]), rows: [HaruTableRow(strings: ["Old"])])
  let newTable = HaruTableBlock(alignments: [.left],
    header: HaruTableRow(strings: ["Name"]), rows: [HaruTableRow(strings: ["New"])])
  let tableText = "Before\n\u{fffc}\nAfter\n"
  func tablePayload(_ table: HaruTableBlock) -> String {
    String(data: try! JSONEncoder().encode(table), encoding: .utf8)!
  }
  let tableRuns = [RichRun(kind: "payload", start: 7, length: 1, value: tablePayload(oldTable))]
  let tableBlocks = SemanticBlocks(body: tableText, runs: tableRuns, embeds: [], previous: nil, edit: nil)
  let tableV3 = try! SemanticDocumentV3.converting(tableBlocks)
  let updatedTableBlocks = SemanticBlocks(body: tableText,
    runs: [RichRun(kind: "payload", start: 7, length: 1, value: tablePayload(newTable))],
    embeds: [], previous: tableBlocks, edit: nil)
  var tableCounts = [Int]()
  let updatedTableV3 = try! SemanticDocumentV3.converting(updatedTableBlocks,
    previous: tableBlocks, document: tableV3, onConvertedBlockCount: { tableCounts.append($0) })
  precondition(updatedTableV3 == (try! SemanticDocumentV3.converting(updatedTableBlocks))
    && tableCounts == [1], "Table object update did not use one bounded block conversion")

  let tableStorage = NSTextStorage(attributedString: NSAttributedString(string: tableText))
  let tableSlot = NSRange(location: 7, length: 1)
  tableStorage.addAttribute(RichRun.key("payload"), value: tablePayload(oldTable), range: tableSlot)
  let tableProjection = EditorProjection()
  var publicationCounts = [Int]()
  tableProjection.onV3ConversionBlockCount = { publicationCounts.append($0) }
  let initialTablePublication = tableProjection.publication(in: tableStorage)
  precondition(initialTablePublication.typed == (try! SemanticDocumentV3.converting(initialTablePublication.nativeBlocks)))
  publicationCounts.removeAll()
  tableStorage.addAttribute(RichRun.key("payload"), value: tablePayload(newTable), range: tableSlot)
  tableProjection.invalidate()
  let updatedTablePublication = tableProjection.publication(in: tableStorage)
  precondition(updatedTablePublication.typed == (try! SemanticDocumentV3.converting(updatedTablePublication.nativeBlocks))
    && publicationCounts == [1],
    "EditorProjection publication converted the whole document for a table-object change")
  let tableSession = EditorSession(executor: { haruCommand(input: $0) })
  try! tableSession.synchronizeRecord(id: "table-projection", revision: 1, body: tableText,
    blocks: initialTablePublication.nativeBlocks, typed: initialTablePublication.typed)
  try! tableSession.synchronizeRecord(id: "table-projection", revision: 2, body: tableText,
    blocks: updatedTablePublication.nativeBlocks, typed: updatedTablePublication.typed)
  let expectedTableData = try! JSONSerialization.data(withJSONObject: updatedTablePublication.typed!.dictionary(),
    options: [.sortedKeys])
  let actualTableData = try! JSONSerialization.data(withJSONObject: tableSession.documentJSON!,
    options: [.sortedKeys])
  precondition(actualTableData == expectedTableData,
    "EditorSession did not adopt the bounded table projection publication")

  let second = EditorSession(document: session.document, executor: { haruCommand(input: $0) })
  second.rebuildProjection()
  try! session.adoptSelection(anchor: nativeOff, head: nativeOff)
  let firstBefore = session.selection as NSDictionary?
  try! second.adoptSelection(anchor: 0, head: 1)
  precondition(firstBefore == (session.selection as NSDictionary?)
    && second.selection?["kind"] as? String == "text"
    && (second.selection?["head"] as? [String: Any])?["offset"] as? Int == 1)
  let edit: [String: Any] = ["step": "replaceText", "node_id": "p-body",
    "start": 0, "removed_len": 0, "text": "x"]
  try! session.dispatchStructural(steps: [edit], origin: "nativeTyping")
  precondition(session.lastChangeMap?.map(SemanticTextPoint(nodeID: "p-body", utf16Offset: 5))?.utf16Offset == 6)
  precondition(second.revision == session.revision && second.projectedRevision != session.revision)
  precondition((try? second.dispatchStructural(steps: [edit])) == nil)
  precondition((session.selection?["head"] as? [String: Any])?["offset"] as? Int == 6)
  second.rebuildProjection()
  try! second.adoptSelection(anchor: nativeOff + 1, head: nativeOff - 1)
  try! session.dispatchStructural(steps: [edit], origin: "nativeTyping")
  second.rebuildProjection()
  precondition((second.selection?["anchor"] as? [String: Any])?["offset"] as? Int == 7 &&
    (second.selection?["head"] as? [String: Any])?["offset"] as? Int == 5)
  try! session.dispatchStructural(steps: [edit], origin: "nativeTyping")
  try! session.dispatchStructural(steps: [edit], origin: "nativeTyping")
  second.rebuildProjection()
  precondition(second.selection == nil, "A partial map cannot restore a stale selection")
  try! sampleNote.setSemanticRuns([])
  precondition(sampleNote.richVersion == .v3 && sampleNote.richDocumentV3 == reopened.richDocumentV3)
  sampleNote.body = "Edited"
  try! sampleNote.setSemanticRuns([])
  precondition(sampleNote.richVersion == .v3 && sampleNote.richDocumentV3 != reopened.richDocumentV3)
  var legacy = Note(title: "Legacy", body: "Hello")
  legacy.richVersion = .v2
  try! legacy.setSemanticRuns([])
  precondition(legacy.richVersion == .v3 && legacy.richDocumentV3 != nil)

  print("PASS Editor V3 session, typed entity persistence, ProjectionIndex, VisibilityState, CompositionCoordinator, ExtensionRegistry & OutlineNavigator")
}

#if os(macOS)
@main struct EditorSurfaces {
  @MainActor static func main() async {
    _ = NSApplication.shared
    checkNativeSelection()
    // A23. A read-only click establishes a cell selection. Exercise the real
    // grid key handler, then enable editing to verify that final Tab still appends.
    do {
      let original = HaruTableBlock(alignments: [.left],
        header: HaruTableRow(strings: ["Name"]), rows: [HaruTableRow(strings: ["Last"])])
      let attachment = HaruTableAttachment(table: original, baseFont: .systemFont(ofSize: 14))
      attachment.isEditable = false
      var commits = 0
      attachment.onCommit = { [weak attachment] update in
        commits += 1
        attachment?.table = update
      }
      let grid = HaruTableView(attachment: attachment)
      grid.frame = NSRect(x: 0, y: 0, width: 420, height: 200)
      grid.recomputeLayoutNow()
      grid.beginEditing(cell: HaruTableCellPos(row: original.totalRowCount - 1, col: 0))
      let tab = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
        timestamp: 0, windowNumber: 0, context: nil, characters: "\t",
        charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48)!
      grid.keyDown(with: tab)
      precondition(commits == 0 && attachment.table == original, "Read-only Tab committed a row")
      attachment.isEditable = true
      grid.keyDown(with: tab)
      precondition(commits == 1 && attachment.table.totalRowCount == original.totalRowCount + 1)
    }
    checkControls()
    // Match the native interaction harness. No WindowServer activation or
    // stealing focus from the foreground application for a geometry fixture.
    final class EditorTestWindow: NSWindow {
      override var isKeyWindow: Bool { true }
    }
    let window = EditorTestWindow(contentRect: NSRect(x: -3000, y: 100, width: 500, height: 300),
      styleMask: .borderless, backing: .buffered, defer: false)
    checkTableFocus(window: window)
    let editor = NativeTextSystem.makeEditor()
    editor.frame = CGRect(x: 0, y: 0, width: 500, height: 180)
    editor.isRichText = true
    editor.allowsUndo = true
    let original = "🌱 red red"
    editor.string = original
    window.contentView!.addSubview(editor)
    let bar = DocumentFindView(frame: CGRect(x: 0, y: 185, width: 320, height: 66))
    window.contentView!.addSubview(bar)
    let model = DocumentFindSession()
    editor.connectFindSession(model)
    editor.setSelectedRange(NSRange(location: 0, length: 0))
    model.open(initialQuery: "red", showReplace: true)
    bar.update(model, tint: .systemBlue)
    bar.layoutSubtreeIfNeeded()
    try? await Task.sleep(for: .milliseconds(80))
    precondition(model.matches.count == 2 && bar.measure(320).height == 66)
    precondition(window.makeFirstResponder(bar.query))
    let field = bar.query.currentEditor() as! NSTextView
    field.setSelectedRange(NSRange(location: 1, length: 0))
    precondition(bar.query.onCommand?(.next) == true && model.activeIndex == 1)
    bar.update(model, tint: .systemBlue)
    precondition(field.selectedRange().location == 1)
    field.setMarkedText("한", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: 0, length: 3))
    precondition(field.hasMarkedText())
    bar.update(model, tint: .systemBlue)
    precondition(field.hasMarkedText() && field.string == "한")
    field.unmarkText()
    precondition(window.makeFirstResponder(editor))
    editor.setSelectedRange(NSRange(location: original.utf16.count, length: 0))
    model.open(initialQuery: "red", showReplace: true)
    bar.replacement.onTextChanged?("blue")
    let undo = editor.undoManager!
    undo.removeAllActions()
    undo.groupsByEvent = false
    undo.beginUndoGrouping()
    model.replaceAll()
    undo.endUndoGrouping()
    precondition(editor.string == "🌱 blue blue" && editor.selectedRange().location == editor.string.utf16.count)
    undo.undo()
    precondition(editor.string == original)
    undo.redo()
    precondition(editor.string == "🌱 blue blue")
    undo.groupsByEvent = true
    model.query = "["
    model.options.regularExpression = true
    model.optionsChanged()
    bar.update(model, tint: .systemBlue)
    precondition(model.regexError != nil && bar.measure(260).height > 66)
    model.canReplace = false
    bar.update(model, tint: .systemBlue)
    precondition(bar.replacement.isHiddenOrHasHiddenAncestor)
    precondition(bar.query.onCommand?(.dismiss) == true && !model.isPresented)
    print("PASS AppKit Find, marked text, caret, regex validation, Replace All, undo and redo")
    await checkFindTargets()
    checkBlockModelInvariants(window: window)
  }

  @MainActor private static func checkTableFocus(window: NSWindow) {
    let editor = NativeTextSystem.makeEditor()
    editor.isRichText = true
    editor.allowsUndo = true
    editor.frame = window.contentView!.bounds
    window.contentView!.addSubview(editor)
    defer { window.makeFirstResponder(nil); editor.removeFromSuperview() }
    var submissions = 0
    editor.submitDraft = { submissions += 1 }
    let table = HaruTableBlock(alignments: [.left], header: HaruTableRow(strings: ["Name"]),
      rows: [HaruTableRow(strings: ["Last"])])
    let payload = String(decoding: try! JSONEncoder().encode(table), as: UTF8.self)
    editor.loadRich("\u{fffc}", runs: [
      RichRun(kind: "tableHeader", start: 0, length: 1, value: table.alignmentCode),
      RichRun(kind: "payload", start: 0, length: 1, value: payload)], embeds: [])
    editor.syncTables()
    let storage = editor.textStorage!
    let attachment = storage.attribute(.attachment, at: 0, effectiveRange: nil) as! HaruTableAttachment
    let grid = attachment.hostView ?? HaruTableView(attachment: attachment)
    if grid.window == nil {
      grid.frame = editor.bounds
      editor.addSubview(grid)
    }
    grid.recomputeLayoutNow()
    func key(_ code: UInt16, _ text: String, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
      NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
        timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: text,
        charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!
    }
    let first = HaruTableCellPos(row: 0, col: 0)
    let last = HaruTableCellPos(row: 1, col: 0)
    let before = editor.editorHistory.undoStack.count
    grid.beginEditing(cell: first)
    let cell = window.firstResponder as! NSTextView
    cell.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    precondition(window.firstResponder === cell && cell.string == "Last")
    cell.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    precondition(window.firstResponder === grid)
    let exit = key(36, "\r", .command)
    precondition(!cell.performKeyEquivalent(with: exit), "Inactive cell stole Command-Return")
    grid.keyDown(with: key(53, "\u{1b}"))
    precondition(window.firstResponder === editor && editor.selectedRange().location == 1)
    precondition(storage.string == "\u{fffc}" && editor.editorHistory.undoStack.count == before)

    grid.beginEditing(cell: last)
    cell.insertText("!", replacementRange: cell.selectedRange())
    precondition(cell.performKeyEquivalent(with: key(6, "z", .command)))
    precondition(window.firstResponder === editor && attachment.table == table)
    precondition(editor.editorHistory.undoStack.count == before)
    grid.beginEditing(cell: last)
    precondition(cell.string == "Last")
    cell.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    precondition(grid.performKeyEquivalent(with: key(6, "z", [.command, .shift])))
    precondition(window.firstResponder === editor && attachment.table.cell(row: 1, col: 0).text == "Last!")
    precondition(editor.editorHistory.undoStack.count == before + 1)
    grid.beginEditing(cell: last)
    let menuTarget = window.firstResponder as! TableHistoryResponder
    menuTarget.performTableHistory(redo: false)
    precondition(window.firstResponder === editor && attachment.table == table)
    grid.beginEditing(cell: first)
    precondition(cell.performKeyEquivalent(with: exit))
    precondition(window.firstResponder === editor && submissions == 0)
    precondition(HaruBlockSentinel.logicalString(of: storage) == "\u{fffc}\n")
    print("PASS AppKit table Return, Escape, focus handoff and document undo/redo")
  }

  @MainActor private static func checkNativeSelection() {
    final class EditorTestWindow: NSWindow { override var isKeyWindow: Bool { true } }
    let window = EditorTestWindow(contentRect: NSRect(x: -3000, y: 0, width: 440, height: 1450),
      styleMask: .borderless, backing: .buffered, defer: false)
    let editor = NativeTextSystem.makeEditor()
    editor.frame = window.contentView!.bounds
    defer { window.makeFirstResponder(nil); editor.removeFromSuperview() }
    editor.isRichText = true
    editor.drawsBackground = false
    editor.baseFont = .systemFont(ofSize: 15)
    editor.allowsUndo = true
    window.contentView!.addSubview(editor)
    precondition(window.makeFirstResponder(editor))
    precondition(editor.textLayoutManager is HaruTextLayoutManager && editor.textContainer!.widthTracksTextView)
    // Inspect AppKit's actual composite, including the transparent tail.
    editor.loadRich("a      b\nShort", runs: [], embeds: [])
    editor.refreshFormatting()
    editor.textLayoutManager!.ensureLayout(for: editor.textLayoutManager!.documentRange)
    editor.layoutSubtreeIfNeeded()
    editor.setSelectedRange(NSRange(location: 0, length: 12))
    let sample = editor.geometry.selection(in: editor.bounds)
    let line = sample.text.first!.rect
    let region = NSRect(x: 0, y: 0, width: editor.bounds.width, height: ceil(line.maxY + 1))
    let bitmap = editor.bitmapImageRepForCachingDisplay(in: region)!
    editor.cacheDisplay(in: region, to: bitmap)
    func opacity(_ x: CGFloat) -> CGFloat {
      let px = Int(x * CGFloat(bitmap.pixelsWide) / region.width)
      let py = Int(line.midY * CGFloat(bitmap.pixelsHigh) / region.height)
      return bitmap.colorAt(x: px, y: py)!.alphaComponent
    }
    precondition(opacity(line.midX) > 0 && opacity(region.midX) == 0,
      "Expected selection on the selected spaces and a transparent line tail")
    let body = "Heading\nWrapped " + String(repeating: "한글 日本語 e\u{301} שלום abc ", count: 6)
      + "\n\n1. Parent\n  • Child\n☐ Open\n☑ Done\n  let 가족 = \"👨‍👩‍👧‍👦\"\nQuote\nCallout\n\u{fffc}\nBetween\n\u{fffc}\n\u{fffc}\n—\nEnd\n"
    let ns = body as NSString
    func mark(_ name: String, _ text: String, _ value: String = "1") -> RichRun {
      let range = ns.range(of: text)
      return RichRun(kind: name, start: range.location, length: range.length, value: value)
    }
    let first = ns.range(of: "\u{fffc}").location
    let second = NSMaxRange(ns.range(of: "Between")) + 1
    let code = mark("fence", "  let 가족 = \"👨‍👩‍👧‍👦\"", "swift")
    let table = HaruTableBlock(alignments: [.left], header: HaruTableRow(strings: ["A"]),
      rows: [HaruTableRow(strings: ["B"])])
    let tableJSON = String(decoding: try! JSONEncoder().encode(table), as: UTF8.self)
    editor.makeAttachment = { id in HaruEmbedAttachment(embedID: id, title: "photo.png", kindRaw: "image") }
    editor.loadRich(body, runs: [mark("heading", "Heading"), mark("italic", "Wrapped"),
      mark("highlight", "日本語", "yellow"), code, mark("quote", "Quote"), mark("callout", "Callout", "NOTE"),
      RichRun(kind: "tableHeader", start: second + 2, length: 1, value: table.alignmentCode),
      RichRun(kind: "payload", start: second + 2, length: 1, value: tableJSON), mark("rule", "—")],
      embeds: [DocumentEmbed(offset: first, id: "same"), DocumentEmbed(offset: second, id: "same")])
    editor.refreshFormatting()
    let storage = editor.textStorage!, layout = editor.textLayoutManager!
    layout.ensureLayout(for: layout.documentRange)
    editor.layoutSubtreeIfNeeded()
    let before = editor.documentRevision, size = editor.frame.size
    let all = NSRange(location: 0, length: ns.length)
    let caret = editor.caretSelectionRect(for: NSRange(location: 1, length: 0))
    editor.setSelectedRanges([NSValue(range: all)], affinity: .upstream, stillSelecting: true)
    precondition(editor.selectionCoordinator.snapshot?.state.tracking == true)
    precondition(editor.attachmentMembership.contains(first) && editor.attachmentMembership.contains(second))
    editor.setSelectedRange(all)
    let generation = editor.selectionCoordinator.generation
    editor.reconcileSelection()
    precondition(generation == editor.selectionCoordinator.generation)
    let shape = editor.geometry.selection(in: editor.bounds)
    precondition(!shape.text.isEmpty && !shape.breaks.isEmpty)
    precondition(shape.breaks.allSatisfy { $0.width <= 3.01 }, "\(shape.breaks)")
    precondition(shape.text.allSatisfy { run in
      !shape.objects.values.contains { run.rect.intersects($0) } && NSMaxRange(run.range) <= ns.length
    })
    precondition(editor.documentRevision == before && editor.frame.size == size && editor.selectedRange() == all)
    precondition(editor.caretSelectionRect(for: NSRange(location: 1, length: 0)) == caret)
    let mask = SelectionCapabilities(all, in: storage)
    for index in [first, second, second + 2, ns.range(of: "☐").location, code.start, ns.range(of: "—").location] {
      precondition(!mask.eligible.contains { NSLocationInRange(index, $0) })
    }
    let history = editor.editorHistory.undoStack.count
    editor.applyStyle(WritingAction.inline[0])
    precondition(editor.editorHistory.undoStack.count == history + 1)
    precondition(storage.attribute(RichRun.key("bold"), at: 0, effectiveRange: nil) != nil)
    for index in [first, second, code.start, ns.range(of: "☐").location] {
      precondition(storage.attribute(RichRun.key("bold"), at: index, effectiveRange: nil) == nil)
    }
    editor.undo(nil)
    precondition(storage.attribute(RichRun.key("bold"), at: 0, effectiveRange: nil) == nil)
    editor.setSelectedRange(NSRange(location: second, length: 1))
    precondition(!editor.attachmentMembership.contains(first) && editor.attachmentMembership.contains(second))
    let detached = AttachmentPresentation()
    let other = NativeTextSystem.makeEditor()
    let image = HaruEmbedAttachment(embedID: "same", title: "photo.png", kindRaw: "image")
    detached.bind(to: editor.attachmentMembership, editor: editor, attachment: image, offset: second)
    precondition(detached.selected)
    detached.bind(to: other.attachmentMembership, editor: other, attachment: image, offset: second)
    editor.setSelectedRange(all)
    precondition(!detached.selected)
    print("PASS mixed native selection geometry, tracking, occurrence isolation and mark undo")
  }

  @MainActor private static func checkFindTargets() async {
    let editor = NativeTextSystem.makeEditor()
    editor.isEditable = true
    editor.allowsUndo = true
    editor.string = "red blue"
    let session = DocumentFindSession()
    editor.connectFindSession(session)
    let bar = DocumentFindView(frame: .zero)
    session.options.regularExpression = true
    session.open(initialQuery: "red", showReplace: true)
    session.replacement = "X"
    bar.update(session, tint: .systemBlue)

    @MainActor func assertRefused() {
      let body = editor.string, selection = editor.selectedRange()
      let undo = editor.editorHistory.undoStack.count, redo = editor.editorHistory.redoStack.count
      precondition(!session.canNavigate)
      precondition(bar.query.onCommand?(.next) == true && !session.hasNavigated)
      precondition(bar.replacement.onCommand?(.submit) == true)
      session.replaceAll()
      precondition(editor.string == body && editor.selectedRange() == selection)
      precondition(editor.editorHistory.undoStack.count == undo && editor.editorHistory.redoStack.count == redo)
    }

    bar.query.onTextChanged?("blue")
    precondition(session.matches.isEmpty && editor.appliedSearchHighlightRanges.isEmpty)
    assertRefused()
    try? await Task.sleep(for: .milliseconds(240))
    precondition(session.activeMatch == NSRange(location: 4, length: 4))
    session.open(initialQuery: "red")
    editor.string = "new red blue"
    session.documentDidChange(text: editor.string, revision: editor.documentRevision)
    assertRefused()
    bar.query.onTextChanged?("[")
    assertRefused()
    try? await Task.sleep(for: .milliseconds(240))
    precondition(session.regexError != nil)
    assertRefused()

    bar.query.onTextChanged?("blue")
    session.close()
    session.open(initialQuery: "red")
    try? await Task.sleep(for: .milliseconds(240))
    precondition(session.activeMatch == NSRange(location: 4, length: 3))
    session.options.caseSensitive.toggle()
    assertRefused()
    session.optionsChanged()
    let revision = editor.documentRevision
    editor.editorHistory.reset(documentID: UUID())
    precondition(editor.documentRevision == revision)
    assertRefused()
    session.open()
    editor.textStorage!.replaceCharacters(in: NSRange(location: 0, length: 3), with: "other")
    assertRefused()

    editor.string = String(repeating: "a", count: 10_001)
    session.open(initialQuery: "a", showReplace: true)
    session.replacement = "bb"
    precondition(session.truncated && session.message != nil)
    session.replaceAll()
    precondition(editor.string.utf16.count == 10_001 && editor.editorHistory.undoStack.isEmpty)
    editor.richEditing = true
    for body in ["a a\u{fffc}", "a\n• item"] {
      editor.string = body
      session.open(initialQuery: "a\u{fffc}|a|• ")
      precondition(session.matches.count == 2)
      session.replaceAll()
      precondition(session.replacementError != nil && editor.string == body && editor.editorHistory.undoStack.isEmpty)
    }
    editor.string = "red"
    session.open(initialQuery: "(red)")
    session.replacement = "$1"
    session.replaceCurrent()
    precondition(editor.string == "$1")
    print("PASS Find invalidation, cancellation, record identity, protected targets, cap and literal replacement")
  }

  @MainActor private static func checkBlockModelInvariants(window: NSWindow) {
    let editor = NativeTextSystem.makeEditor()
    editor.frame = CGRect(x: 0, y: 0, width: 520, height: 300)
    editor.isRichText = true
    editor.allowsUndo = true
    editor.baseFont = NSFont.systemFont(ofSize: 15)
    editor.textContainer?.size = CGSize(width: 520, height: CGFloat.greatestFiniteMagnitude)
    editor.textContainer?.lineFragmentPadding = 0
    window.contentView!.addSubview(editor)
    precondition(window.makeFirstResponder(editor))

    for prefix in ["☐ ", "☑ ", "• ", "123. ", "  • "] {
      let value = NSAttributedString(string: prefix + "Body")
      let start = prefix.utf16.count
      for index in 0..<start {
        precondition(!ListProjection.permitsNativeEdit(NSRange(location: index, length: 0), in: value))
        precondition(!ListProjection.permitsNativeEdit(NSRange(location: index, length: 1), in: value))
      }
      precondition(ListProjection.permitsNativeEdit(NSRange(location: start, length: 0), in: value))
      precondition(ListProjection.permitsNativeEdit(NSRange(location: 0, length: value.length), in: value))
    }
    let styled = NSMutableAttributedString(string: "☑ 🌱\n• Next")
    styled.addAttribute(RichRun.key("bold"), value: "1", range: NSRange(location: 2, length: 2))
    precondition(ListProjection.applyPrefixes("indent", to: styled, caret: 2) == 4)
    precondition(styled.string == "  ☑ 🌱\n  • Next")
    precondition(styled.attribute(RichRun.key("bold"), at: 4, effectiveRange: nil) as? String == "1")
    precondition(ListProjection.applyPrefixes("outdent", to: styled, caret: 4) == 2)
    precondition(styled.string == "☑ 🌱\n• Next")
    precondition(ListProjection.selectionAfterPrefixes(NSRange(location: 2, length: 14),
      command: "indent", in: "• Parent\n• Child") == NSRange(location: 4, length: 16),
      "Prefix planning must map both selection endpoints through multi-line indentation")
    precondition(ListProjection.selectionAfterPrefixes(NSRange(location: 4, length: 16),
      command: "outdent", in: "  • Parent\n  • Child") == NSRange(location: 2, length: 14),
      "Prefix planning must map both selection endpoints through multi-line outdent")
    let detachedList = NSAttributedString(string: "• Item")
    precondition(EditorKeyboard.tab(in: detachedList,
      selection: NSRange(location: detachedList.length, length: 0), backwards: false,
      projection: nil, acceptSuggestion: { false }) == nil,
      "A list Tab must not mutate a rich projection without its V3 session")
    let detachedParagraph = NSAttributedString(string: "Item")
    let checklistAction = WritingAction.lists[0]
    precondition(Formatting.styled(detachedParagraph,
      selection: NSRange(location: 0, length: detachedParagraph.length),
      action: checklistAction, projection: nil) == nil,
      "A toolbar list command must not publish a native-only prefix patch")
    let slashQuery = NSAttributedString(string: "/check")
    precondition(Formatting.slashStyle(checklistAction, in: slashQuery,
      trigger: NSRange(location: 0, length: slashQuery.length),
      base: NSFont.systemFont(ofSize: 15), projection: nil) == nil,
      "A slash list command must not publish a native-only prefix patch")
    let history = EditorHistory()
    editor.loadRich("• Parent\n• Child", runs: [], embeds: [])
    editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
    let beforeIndent = editor.projection.session.revision
    editor.insertTab(nil)
    precondition(editor.string == "• Parent\n  • Child" && editor.projection.session.revision == beforeIndent + 1)
    editor.insertBacktab(nil)
    precondition(editor.string == "• Parent\n• Child")
    editor.setSelectedRange(NSRange(location: 2, length: 14))
    editor.insertTab(nil)
    precondition(editor.string == "  • Parent\n  • Child")
    precondition(editor.selectedRange() == NSRange(location: 4, length: 16),
      "Indent must preserve the selected content endpoints after list-prefix patches")
    editor.insertBacktab(nil)
    precondition(editor.string == "• Parent\n• Child")
    precondition(editor.selectedRange() == NSRange(location: 2, length: 14),
      "Outdent must restore the selected content endpoints")
    editor.loadRich("alpha", runs: [], embeds: [])
    editor.setSelectedRange(NSRange(location: 5, length: 0))
    editor.applyStyle(WritingAction.lists[0])
    precondition(editor.string == "☐ alpha")
    let listNodes = editor.projection.session.documentJSON?["nodes"] as? [[String: Any]]
    precondition(listNodes?.first?["kind"] as? String == "checklist")
    editor.applyStyle(WritingAction.lists[0])
    precondition(editor.string == "alpha")
    let bullet = WritingAction.all.first { $0.marker == "• " }!
    for value in ["/ul", "first\n/ul", "/ul🌱"] {
      editor.loadRich(value, runs: [], embeds: [])
      let trigger = (value as NSString).range(of: "/ul")
      editor.setSelectedRange(NSRange(location: NSMaxRange(trigger), length: 0))
      let revision = editor.projection.session.revision
      editor.executeSlashStyle(bullet, replacing: trigger)
      precondition(editor.string == value.replacingOccurrences(of: "/ul", with: "• "),
        "List command left slash query in \(editor.string.debugDescription)")
      precondition(editor.projection.session.revision == revision + 1)
      precondition(editor.selectedRange().location == trigger.location + 2)
    }
    for value in ["/heading1", "first\n/heading1\nnext"] {
      editor.loadRich(value, runs: [], embeds: [])
      let trigger = (value as NSString).range(of: "/heading1")
      editor.setSelectedRange(NSRange(location: NSMaxRange(trigger), length: 0))
      let picker = EditorSuggestions()
      picker.selection = { (editor.string, editor.selectedRange()) }
      picker.insertRich = { range, action, _ in
        precondition(action?.marker == "# ")
        editor.executeSlashStyle(action!, replacing: range)
      }
      picker.willEdit(NSRange(location: trigger.location, length: 0), replacement: "/")
      picker.willEdit(NSRange(location: trigger.location + 1, length: 0), replacement: "heading1")
      picker.changed()
      precondition(picker.handle(.accept))
      let storage = editor.textStorage!
      precondition(editor.selectedRange().location == trigger.location)
      precondition(storage.attribute(RichRun.key("heading"), at: trigger.location, effectiveRange: nil) as? String == "1")
      editor.sanitizeTypingAttributes()
      precondition(editor.typingAttributes[RichRun.key("heading")] as? String == "1")
      editor.deleteBackward(nil)
      precondition(editor.selectedRange().location == trigger.location)
      precondition(storage.attribute(RichRun.key("heading"), at: trigger.location, effectiveRange: nil) == nil)
      precondition(editor.typingAttributes[RichRun.key("heading")] == nil)
      editor.undo(nil)
      precondition(storage.attribute(RichRun.key("heading"), at: trigger.location, effectiveRange: nil) as? String == "1")
      editor.insertText("Title", replacementRange: editor.selectedRange())
      precondition(storage.attribute(RichRun.key("heading"), at: trigger.location, effectiveRange: nil) as? String == "1")
      editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
      precondition(RichDocument.insertionContext(in: storage, at: editor.selectedRange().location) == .body)
    }
    let otherHistory = EditorHistory()
    let firstProjection = EditorProjection()
    let otherProjection = EditorProjection()
    let shared = EditorSession.DocumentState()
    let documentID = UUID()
    firstProjection.bind(to: shared, record: documentID)
    otherProjection.bind(to: shared, record: documentID)
    history.projection = firstProjection
    otherHistory.projection = otherProjection
    for offset in 0..<3 {
      let range = NSRange(location: offset, length: 0)
      precondition(history.record(origin: .userKeyboard, intent: .structural, policy: .isolate,
        operation: .replaceText(TextReplacementOp(range: range, removed: NSAttributedString(string: ""),
          inserted: NSAttributedString(string: "x"))), selectionBefore: SelectionBookmark(range: range),
        selectionAfter: SelectionBookmark(range: NSRange(location: offset + 1, length: 0))))
    }
    let ids = history.undoStack.map(\.id)
    otherHistory.reset(documentID: documentID)
    precondition(otherHistory.undoStack.map(\.id) == ids)
    var routedToInitiator = false
    history.replayInView = { event, undo in
      routedToInitiator = undo && event.id == ids.last
      return routedToInitiator
    }
    precondition(otherHistory.performUndo { _ in false }?.id == ids.last && routedToInitiator)
    precondition(history.undoDepth == 2 && history.redoDepth == 1)
    precondition(history.performRedo { history.originatedHere($0) }?.id == ids.last)
    precondition(history.performUndo { _ in false } == nil && history.undoDepth == 3)
    for id in ids.reversed() { precondition(history.performUndo { _ in true }?.id == id) }
    for id in ids { precondition(history.performRedo { _ in true }?.id == id) }
    history.clear()
    precondition(!history.canUndo && !history.canRedo)

    // Type each character, including the space that first produces a bullet.
    editor.loadRich("", runs: [], embeds: [])
    editor.setSelectedRange(NSRange(location: 0, length: 0))
    for character in "- [ ] " {
      editor.insertText(String(character), replacementRange: editor.selectedRange())
    }
    precondition(editor.string == "☐ ", "Typed checklist produced \(editor.string.debugDescription)")
    editor.deleteBackward(nil)
    precondition(editor.string.isEmpty, "Backspace left a marker in the empty composer")
    precondition(editor.performSemanticUndo() && editor.string == "☐ ")
    precondition(editor.performSemanticRedo() && editor.string.isEmpty)

    for (prefix, marker) in [("-", "• "), ("1.", "1. "), ("- [ ]", "☐ "), ("- [x]", "☑ ")] {
      let lead = "prior\n"
      editor.loadRich(lead + prefix, runs: [], embeds: [])
      editor.setSelectedRange(NSRange(location: (lead + prefix).utf16.count, length: 0))
      editor.insertText(" ", replacementRange: editor.selectedRange())
      let content = (lead + marker).utf16.count
      precondition(editor.string == lead + marker, "Conversion failed for \(prefix): \(editor.string.debugDescription)")
      precondition(editor.selectedRange() == NSRange(location: content, length: 0))
      let storage = editor.textStorage!
      let previous = editor.selectedRange()
      editor.moveLeft(nil)
      precondition(editor.selectedRange().location == 5, "Native Left entered the list preamble")
      editor.setSelectedRange(previous)
      editor.moveLeftAndModifySelection(nil)
      precondition(editor.selectedRange() == previous, "Shift-Left selected a partial marker")
      let snapshot = editor.projection.publication(in: storage)
      var note = Note(title: "Native list", body: snapshot.body)
      try! note.setSemanticRuns(snapshot.runs)
      let restored = try! JSONDecoder().decode(Note.self, from: JSONEncoder().encode(note))
      let restoredNodes = try! restored.richDocumentV3!.dictionary()["nodes"] as! [[String: Any]]
      let expectedKind = marker == "• " ? "bulletList" : (marker == "1. " ? "orderedList" : "checklist")
      precondition(restoredNodes.last?["kind"] as? String == expectedKind)
      precondition(restored.body == snapshot.body && restored.richDocumentV3 == note.richDocumentV3)
      let left = NSRange(location: content - 1, length: 0)
      precondition(ListProjection.protectedSelection(left, previous: previous, in: storage).location == 5)
      let extend = NSRange(location: content - 1, length: 1)
      precondition(ListProjection.protectedSelection(extend, previous: previous, in: storage) == previous)
      if marker == "☐ " {
        let before = editor.caretSelectionRect(for: previous)!
        let anchor = editor.visibleRect.origin
        precondition(editor.toggleCheck(at: lead.utf16.count))
        let after = editor.caretSelectionRect(for: previous)!
        precondition(editor.selectedRange() == previous && editor.visibleRect.origin == anchor)
        precondition(abs(before.minX - after.minX) < 0.5 && abs(before.minY - after.minY) < 0.5
          && abs(before.height - after.height) < 0.5, "Checkbox changed native caret geometry from \(before) to \(after)")
        precondition(editor.toggleCheck(at: lead.utf16.count))
      }
      editor.deleteBackward(nil)
      precondition(editor.projection.publication(in: storage).body == lead, "One Backspace must remove the whole marker")
      precondition(editor.performSemanticUndo() && editor.string == lead + marker)
      precondition(editor.performSemanticRedo() && editor.projection.publication(in: storage).body == lead)
    }
    editor.loadRich("☑ 🌱hello", runs: [], embeds: [])
    editor.setSelectedRange(NSRange(location: 4, length: 0))
    editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    precondition(editor.string == "☑ 🌱\n☐ hello", "Split must reset the new checkbox")
    precondition(editor.performSemanticUndo() && editor.string == "☑ 🌱hello")
    precondition(editor.performSemanticRedo() && editor.string == "☑ 🌱\n☐ hello")
    print("PASS native list conversion, protected boundaries, caret geometry, Backspace and history")

    // 1. Zero-shift trailing empty line (0.0 pt delta between empty trailing line, typed 'd', deleted 'd', and Hangul IME)
    let baseText = "Currently right click is our own thing.\n\n"
    editor.loadRich(baseText, runs: [], embeds: [])
    let storage = editor.textStorage!
    let layout = editor.textLayoutManager!
    precondition(HaruBlockSentinel.hasSentinel(in: storage), "Trailing empty line should have view-only sentinel")
    precondition(HaruBlockSentinel.logicalLength(of: storage) == baseText.utf16.count)
    precondition(editor.projection.publication(in: storage).body == baseText, "Sentinel must never leak into published body")
    precondition(!editor.projection.publication(in: storage).body.contains("\u{200B}"))

    // Caret clamping: attempting to place caret past logicalLength clamps before sentinel.
    editor.setSelectedRange(NSRange(location: storage.length, length: 0))
    precondition(editor.selectedRange().location == baseText.utf16.count, "Caret must clamp before sentinel")
    let emptyHeight = WritingView.fullHeightMeasurement(layout: layout, textLength: storage.length, inset: editor.textContainerInset).height
    let emptyCaretRect = editor.caretSelectionRect(for: editor.selectedRange())!

    // Type 'd' on the trailing empty line: caret minY and document height must shift by 0.0 pt!
    editor.insertText("d", replacementRange: editor.selectedRange())
    precondition(!HaruBlockSentinel.hasSentinel(in: storage), "Sentinel must be removed once text is typed")
    precondition(editor.projection.publication(in: storage).body == baseText + "d")
    let typedHeight = WritingView.fullHeightMeasurement(layout: layout, textLength: storage.length, inset: editor.textContainerInset).height
    let typedCaretRect = editor.caretSelectionRect(for: editor.selectedRange())!
    precondition(abs(typedCaretRect.minY - emptyCaretRect.minY) < 0.5,
      "Caret shifted vertically on typing first char: empty=\(emptyCaretRect.minY) typed=\(typedCaretRect.minY)")
    precondition(abs(typedHeight - emptyHeight) < 0.5,
      "Editor height shifted on typing first char: empty=\(emptyHeight) typed=\(typedHeight)")

    // Delete 'd': sentinel returns, geometry stays identical (0.0 pt shift).
    editor.deleteBackward(nil)
    precondition(HaruBlockSentinel.hasSentinel(in: storage), "Sentinel must return when trailing line becomes empty again")
    precondition(editor.projection.publication(in: storage).body == baseText)
    let deletedHeight = WritingView.fullHeightMeasurement(layout: layout, textLength: storage.length, inset: editor.textContainerInset).height
    let deletedCaretRect = editor.caretSelectionRect(for: editor.selectedRange())!
    precondition(abs(deletedCaretRect.minY - emptyCaretRect.minY) < 0.5,
      "Caret shifted vertically on deleting char: empty=\(emptyCaretRect.minY) deleted=\(deletedCaretRect.minY)")
    precondition(abs(deletedHeight - emptyHeight) < 0.5,
      "Editor height shifted on deleting char: empty=\(emptyHeight) deleted=\(deletedHeight)")

    // Hangul IME composition on trailing empty line: sentinel stripped during marked text, restored on cancel/delete, 0 pt shift.
    editor.setMarkedText("ㅎ", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
    precondition(editor.hasMarkedText() && !HaruBlockSentinel.hasSentinel(in: storage))
    precondition(editor.projection.session.composition.active?.provisionalText == "ㅎ")
    let generationBeforeCommit = editor.documentRevision
    let imeHeight = WritingView.fullHeightMeasurement(layout: layout, textLength: storage.length, inset: editor.textContainerInset).height
    precondition(abs(imeHeight - emptyHeight) < 0.5,
      "Editor height shifted during Hangul IME: empty=\(emptyHeight) ime=\(imeHeight)")
    editor.insertText("한", replacementRange: NSRange(location: NSNotFound, length: 0))
    precondition(!editor.hasMarkedText() && editor.projection.publication(in: storage).body == baseText + "한")
    editor.unmarkText()
    precondition(!editor.projection.session.composition.isComposing && editor.documentRevision == generationBeforeCommit + 1)
    let historyBeforeCancel = editor.editorHistory.undoDepth
    editor.setMarkedText("ㅎ", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
    editor.insertText("", replacementRange: NSRange(location: NSNotFound, length: 0))
    editor.unmarkText()
    precondition(!editor.projection.session.composition.isComposing && editor.documentRevision == generationBeforeCommit + 1)
    precondition(editor.editorHistory.undoDepth == historyBeforeCancel && editor.string == baseText + "한")

    // Clipboard copy must never leak sentinel.
    editor.loadRich(baseText, runs: [], embeds: [])
    editor.setSelectedRange(NSRange(location: 0, length: storage.length))
    precondition(editor.selectedRange().length == baseText.utf16.count, "Select All must exclude sentinel")
    let stripped = HaruBlockSentinel.strip(from: storage)
    precondition(stripped.string == baseText && !stripped.string.contains("\u{200B}"))

    // 2. Single-gap drag-and-drop over empty lines (BlockDropResolver)
    let dropDoc = NSMutableAttributedString(string: "Alpha\n\n\nBeta\n\u{fffc}\nGamma")
    let blocks = BlockDropResolver.visualBlocks(in: dropDoc, logicalLength: dropDoc.length)
    precondition(blocks.filter { !$0.isEmpty }.count == 4, "Should have 4 non-empty visual blocks")
    // Provide synthetic non-overlapping Y rects for the 4 non-empty blocks: [0..20], [50..70], [80..180], [190..210].
    let yMap: [Int: CGRect] = [
      0: CGRect(x: 0, y: 0, width: 400, height: 20),
      8: CGRect(x: 0, y: 50, width: 400, height: 20),
      13: CGRect(x: 0, y: 80, width: 400, height: 100),
      15: CGRect(x: 0, y: 190, width: 400, height: 20),
    ]
    let sourceBlock = NSRange(location: 13, length: 2) // "\u{fffc}\n"
    // Without layout for intermediate lines, use the nearest measured neighbors.
    let gapTop = BlockDropResolver.resolveDropGap(at: 25, sourceBlock: sourceBlock, in: dropDoc, logicalLength: dropDoc.length) { yMap[$0.location] }
    let gapMid = BlockDropResolver.resolveDropGap(at: 35, sourceBlock: sourceBlock, in: dropDoc, logicalLength: dropDoc.length) { yMap[$0.location] }
    let gapBot = BlockDropResolver.resolveDropGap(at: 48, sourceBlock: sourceBlock, in: dropDoc, logicalLength: dropDoc.length) { yMap[$0.location] }
    precondition(gapTop != nil && gapTop == gapMid && gapMid == gapBot,
      "Unmeasured lines must not invent guide geometry")
    // Hovering immediately before or after the dragged source block itself must be a no-op (nil).
    let noOpBefore = BlockDropResolver.resolveDropGap(at: 75, sourceBlock: sourceBlock, in: dropDoc, logicalLength: dropDoc.length) { yMap[$0.location] }
    let noOpAfter = BlockDropResolver.resolveDropGap(at: 185, sourceBlock: sourceBlock, in: dropDoc, logicalLength: dropDoc.length) { yMap[$0.location] }
    precondition(noOpBefore == nil && noOpAfter == nil, "Adjacent no-op gaps around source block must return nil")

    // Edge auto-scroll velocity math (flipped and non-flipped clip views)
    precondition(BlockDropResolver.autoScrollDelta(pointerYInClip: 250, clipHeight: 500, isFlipped: true) == 0,
      "Mid-viewport pointer must not auto-scroll")
    precondition(BlockDropResolver.autoScrollDelta(pointerYInClip: 10, clipHeight: 500, isFlipped: true) < 0,
      "Pointer near top edge of flipped clip must scroll up (negative)")
    precondition(BlockDropResolver.autoScrollDelta(pointerYInClip: -30, clipHeight: 500, isFlipped: true)
      < BlockDropResolver.autoScrollDelta(pointerYInClip: 20, clipHeight: 500, isFlipped: true),
      "Pointer above viewport must scroll up faster than inner edge zone")
    precondition(BlockDropResolver.autoScrollDelta(pointerYInClip: 490, clipHeight: 500, isFlipped: true) > 0,
      "Pointer near bottom edge of flipped clip must scroll down (positive)")
    precondition(BlockDropResolver.autoScrollDelta(pointerYInClip: 490, clipHeight: 500, isFlipped: false) < 0,
      "Pointer near top edge of non-flipped clip must scroll up (negative)")
    precondition(BlockDropResolver.autoScrollDelta(pointerYInClip: 10, clipHeight: 500, isFlipped: false) > 0,
      "Pointer near bottom edge of non-flipped clip must scroll down (positive)")

    // Blank lines with layout rects are distinct valid drop targets (Linear parity)
    let fullYMap: [Int: CGRect] = [
      0: CGRect(x: 0, y: 0, width: 400, height: 20),     // "Alpha\n"
      6: CGRect(x: 0, y: 20, width: 400, height: 20),    // "\n" (blank 1)
      7: CGRect(x: 0, y: 40, width: 400, height: 20),    // "\n" (blank 2)
      8: CGRect(x: 0, y: 60, width: 400, height: 20),    // "Beta\n"
      13: CGRect(x: 0, y: 80, width: 400, height: 100),  // "\u{fffc}\n" (source)
      15: CGRect(x: 0, y: 180, width: 400, height: 20),  // "Gamma"
    ]
    let blankGap1 = BlockDropResolver.resolveDropGap(at: 25, sourceBlock: sourceBlock, in: dropDoc, logicalLength: dropDoc.length) { fullYMap[$0.location] }
    let blankGap2 = BlockDropResolver.resolveDropGap(at: 45, sourceBlock: sourceBlock, in: dropDoc, logicalLength: dropDoc.length) { fullYMap[$0.location] }
    precondition(blankGap1?.insertionOffset == 6 && blankGap1?.guideY == 20)
    precondition(blankGap2?.insertionOffset == 7 && blankGap2?.guideY == 40)
    let trailing = NSAttributedString(string: "A\n\n\n")
    let lastGap = BlockDropResolver.resolveDropGap(at: 55, sourceBlock: NSRange(location: 0, length: 2),
      in: trailing, logicalLength: trailing.length) { range in
        CGRect(x: 0, y: range.location == 0 ? 0 : (range.location - 1) * 20, width: 400, height: 20)
      }
    precondition(lastGap?.insertionOffset == 4 && lastGap?.guideY == 60)
    let moved = BlockDropResolver.planMoveBlock(sourceBlock: NSRange(location: 0, length: 2),
      to: 4, in: trailing, logicalLength: 4, newlineAttributes: [:])
    precondition(moved?.content.string == "\n\nA\n")

    // Semantic drop resolution anchors to node IDs rather than raw text offsets.
    let semanticBlocks = [
      BlockDropResolver.SemanticBlock(nodeID: "alpha", range: NSRange(location: 0, length: 6), isEmpty: false),
      BlockDropResolver.SemanticBlock(nodeID: "blank", range: NSRange(location: 6, length: 3), isEmpty: true),
      BlockDropResolver.SemanticBlock(nodeID: "beta", range: NSRange(location: 9, length: 5), isEmpty: false),
    ]
    let semanticRects: [String: CGRect] = [
      "alpha": CGRect(x: 0, y: 0, width: 400, height: 20),
      "beta": CGRect(x: 0, y: 60, width: 400, height: 20),
    ]
    let measuredBlank = BlockDropResolver.resolveSemanticDropGap(
      at: 25, sourceNodeID: nil, blocks: semanticBlocks,
      rectForNode: { $0 == "blank" ? CGRect(x: 0, y: 20, width: 400, height: 40) : semanticRects[$0] })
    precondition(measuredBlank?.targetNodeID == "blank" && measuredBlank?.guideY == 20)
    let semanticGap = BlockDropResolver.resolveSemanticDropGap(
      at: 35, sourceNodeID: nil, blocks: semanticBlocks, rectForNode: { semanticRects[$0] })
    precondition(semanticGap?.targetNodeID == "beta" && semanticGap?.placement == .before,
      "Semantic drop must target the following non-empty node: got \(String(describing: semanticGap))")
    let semanticAfter = BlockDropResolver.resolveSemanticDropGap(
      at: 110, sourceNodeID: "alpha", blocks: semanticBlocks, rectForNode: { semanticRects[$0] })
    precondition(semanticAfter?.targetNodeID == "beta" && semanticAfter?.placement == .after)
    let semanticNoOp = BlockDropResolver.resolveSemanticDropGap(
      at: 10, sourceNodeID: "alpha", blocks: semanticBlocks, rectForNode: { semanticRects[$0] })
    precondition(semanticNoOp == nil, "Adjacent gap around source node must be a no-op")

    // 3. Callout Enter-Enter exit & Backspace re-entry (BlockCommands — Linear Clip 3 parity)
    let bodyAttrs = HaruDocumentTypography.defaultTypingAttributes(base: NSFont.systemFont(ofSize: 15))
    let calloutDoc = NSMutableAttributedString(string: "test\n\nNextBlock")
    calloutDoc.addAttribute(RichRun.key("quote"), value: "NOTE", range: NSRange(location: 0, length: 6)) // "test\n\n"
    // Pressing Return on the empty trailing line (offset 5) lifts it cleanly out of the callout.
    let exitPatch = BlockCommands.calloutReturn(in: calloutDoc, logicalLength: calloutDoc.length,
      selection: NSRange(location: 5, length: 0), bodyAttributes: bodyAttrs)
    precondition(exitPatch != nil, "Return on empty trailing callout line must lift out of callout")
    calloutDoc.replaceCharacters(in: exitPatch!.range, with: exitPatch!.content)
    precondition(calloutDoc.string == "test\n\nNextBlock")
    precondition(calloutDoc.attribute(RichRun.key("quote"), at: 5, effectiveRange: nil) == nil,
      "Exited paragraph must not retain quote attribute")
    precondition(calloutDoc.attribute(RichRun.key("quote"), at: 4, effectiveRange: nil) == nil,
      "Separating newline must not keep quote attribute")
    // Now Backspace at offset 5 (empty paragraph after callout) deletes the empty paragraph and
    // returns caret to end of "test" (offset 4) WITHOUT fusing "NextBlock" into the callout!
    let backPatch = BlockCommands.containerBackspace(in: calloutDoc, logicalLength: calloutDoc.length,
      selection: NSRange(location: 5, length: 0), bodyAttributes: bodyAttrs)
    precondition(backPatch != nil, "Backspace on empty paragraph after callout must delete empty paragraph")
    calloutDoc.replaceCharacters(in: backPatch!.range, with: backPatch!.content)
    precondition(calloutDoc.string == "test\nNextBlock" && backPatch!.selection.location == 4,
      "Backspace must return caret to end of callout without fusing NextBlock: got '\(calloutDoc.string)' sel=\(backPatch!.selection)")

    // Callout double-Return exit at EOF must match mid-document behavior (2nd Return exits, not 3rd).
    let eofCallout = NSMutableAttributedString(string: "Hello\n")
    eofCallout.addAttribute(RichRun.key("quote"), value: "NOTE", range: NSRange(location: 0, length: 6))
    let eofExit = BlockCommands.calloutReturn(
      in: eofCallout, logicalLength: eofCallout.length,
      selection: NSRange(location: 6, length: 0), bodyAttributes: bodyAttrs)
    precondition(eofExit != nil, "Second Return at EOF inside callout must exit cleanly")
    eofCallout.replaceCharacters(in: eofExit!.range, with: eofExit!.content)
    precondition(eofCallout.string == "Hello\n")
    precondition(eofCallout.attribute(RichRun.key("quote"), at: 0, effectiveRange: nil) != nil)
    precondition(eofCallout.attribute(RichRun.key("quote"), at: 5, effectiveRange: nil) == nil,
      "EOF callout exit must strip quote from separator newline")

    // 4. Unified BlockSearchIndex across flat prose, collapsed HaruTableBlock cells, equations, diagrams, and embeds
    let tableBlock = HaruTableBlock(
      alignments: [.left, .right],
      header: HaruTableRow([HaruTableCell(text: "Metric"), HaruTableCell(text: "Target")]),
      rows: [HaruTableRow([HaruTableCell(text: "FrameBudget"), HaruTableCell(text: "8.33ms")])]
    )
    let searchStorage = NSMutableAttributedString(string: "Target prose\n\u{fffc}\n\u{fffc}\n\u{fffc}\n")
    searchStorage.addAttribute(RichRun.key("payload"), value: HaruTablePayload(table: tableBlock, encoded: "{}"), range: NSRange(location: 13, length: 1))
    searchStorage.addAttribute(RichRun.key("payload"), value: "\"E = mc^2 Target\"", range: NSRange(location: 15, length: 1))
    searchStorage.addAttribute(RichRun.key("math"), value: "tex", range: NSRange(location: 15, length: 1))
    let embedAtt = HaruEmbedAttachment(embedID: "emb-1", title: "TargetSpec.pdf", kindRaw: "pdf")
    searchStorage.addAttribute(.attachment, value: embedAtt, range: NSRange(location: 17, length: 1))
    if case .success(let hits) = BlockSearchIndex.search(query: "target", in: searchStorage) {
      precondition(hits.count == 4, "Expected 4 unified hits (prose + table cell + equation + embed title), got \(hits.count)")
      guard case .text(let r0) = hits[0].target, r0 == NSRange(location: 0, length: 6) else {
        preconditionFailure("Hit 0 should be prose text")
      }
      guard case .tableCell(let tOff, let row, let col, _) = hits[1].target, tOff == 13, row == 0, col == 1 else {
        preconditionFailure("Hit 1 should be table header col 1")
      }
      guard case .objectSource(let oOff, let kind, _) = hits[2].target, oOff == 15, kind == .equation else {
        preconditionFailure("Hit 2 should be equation source")
      }
      guard case .embedTitle(let eOff, _, _) = hits[3].target, eOff == 17 else {
        preconditionFailure("Hit 3 should be embed title")
      }
    } else {
      preconditionFailure("Unified BlockSearchIndex.search failed")
    }

    // 5. BlockSchema (V3 Section 9.1 roles & capabilities) & BlockSelection
    precondition(BlockSchema.spec(for: .paragraph).editingRole == .textFlow)
    precondition(BlockSchema.spec(for: .paragraph).capabilities.moveUnit == .node)
    precondition(BlockSchema.spec(for: .heading).capabilities.moveUnit == .outlineSection)
    precondition(BlockSchema.spec(for: .heading).capabilities.collapsible)
    precondition(BlockSchema.spec(for: .list).capabilities.moveUnit == .subtree)
    precondition(BlockSchema.spec(for: .quote).editingRole == .editableContainer
      && BlockSchema.spec(for: .quote).returnPolicy == .splitContainerOrLiftEmpty
      && BlockSchema.spec(for: .quote).capabilities.moveUnit == .subtree)
    precondition(BlockSchema.spec(for: .code).returnPolicy == .source(exitAfterTrailingBreaks: 2))
    precondition(BlockSchema.spec(for: .equation).returnPolicy == .source(exitAfterTrailingBreaks: 2))
    precondition(BlockSchema.spec(for: .diagram).returnPolicy == .source(exitAfterTrailingBreaks: 2))
    // Non-table 0xFFFC payloads must not be misclassified as tables by BlockDropResolver.
    let eqBlock = BlockDropResolver.structuralBlock(at: 15, in: searchStorage, logicalLength: searchStorage.length)
    precondition(eqBlock?.kind == .equation, "Expected equation payload classification, got \(String(describing: eqBlock?.kind))")
    let tblBlock = BlockDropResolver.structuralBlock(at: 13, in: searchStorage, logicalLength: searchStorage.length)
    precondition(tblBlock?.kind == .table, "Expected table payload classification, got \(String(describing: tblBlock?.kind))")
    precondition(BlockSchema.spec(for: .table).editingRole == .interactiveObject
      && BlockSchema.spec(for: .table).isContainer
      && BlockSchema.spec(for: .table).capabilities.moveUnit == .node)
    precondition(BlockSchema.spec(for: .media).capabilities.moveUnit == .node)
    precondition(BlockSchema.spec(for: .section).editingRole == .editableContainer
      && BlockSchema.spec(for: .section).returnPolicy == .section
      && BlockSchema.spec(for: .section).capabilities.moveUnit == .subtree
      && BlockSchema.spec(for: .section).capabilities.collapsible)
    precondition(BlockSchema.isHandleEligible(kind: .paragraph, text: "Text", isEditable: true))
    precondition(!BlockSchema.isHandleEligible(kind: .paragraph, text: "   ", isEditable: true))
    let nodeSel = BlockSelection.resolve(selection: NSRange(location: 17, length: 1), in: searchStorage)
    precondition(nodeSel == .node(range: NSRange(location: 17, length: 1), kind: .media))
    editor.loadRich("First\nSecond\nThird", runs: [], embeds: [])
    editor.moveEmbeddedRange(NSRange(location: 0, length: 6), to: 18)
    precondition(HaruBlockSentinel.logicalString(of: editor.textStorage!) == "Second\nThird\nFirst",
      "Expected 'Second\\nThird\\nFirst', got '\(HaruBlockSentinel.logicalString(of: editor.textStorage!))'")

    // N01 & N02: Typing over selected object replaces it (undoable); arrow navigation does not mutate content.
    do {
      editor.loadRich("Tail", runs: [], embeds: [])
      editor.setSelectedRange(NSRange(location: 0, length: 0))
      let img = HaruEmbedAttachment(embedID: "n01-img", kindRaw: "image")
      precondition(editor.insertEmbeds([img]))
      editor.setSelectedRange(NSRange(location: 0, length: 1))
      let beforeNav = HaruBlockSentinel.logicalString(of: editor.textStorage!)
      let revBeforeNav = editor.documentRevision
      editor.doCommand(by: #selector(NSResponder.moveLeft(_:)))
      precondition(HaruBlockSentinel.logicalString(of: editor.textStorage!) == beforeNav,
        "N02: Left arrow on selected object must not insert newline or mutate content")
      precondition(editor.documentRevision == revBeforeNav, "N02: Arrow navigation must not bump revision")
      editor.setSelectedRange(NSRange(location: 0, length: 1))
      editor.insertText("X", replacementRange: NSRange(location: NSNotFound, length: 0))
      let afterType = HaruBlockSentinel.logicalString(of: editor.textStorage!)
      precondition(afterType == "X\nTail", "N01: Typing over selected object must replace it, got \(afterType.debugDescription)")
      precondition(editor.selectedRange() == NSRange(location: 1, length: 0))
    }

    // 6. Contextual hover handle: nonempty paragraphs, wrapped paragraphs, headings,
    // list subtrees, code blocks; suppressed on empty/whitespace-only paragraphs;
    // fixed single overlay, zero layout shift and untouched selection.
    do {
      editor.unifiedGutterEnabled = true
      editor.frame = NSRect(x: 0, y: 0, width: 420, height: 340)
      editor.textContainer?.size = CGSize(width: 420 - 56, height: CGFloat.greatestFiniteMagnitude)
      let docText = "Alpha\n\n   \nBeta\nHeading\nHeading body\nNext\nEnd\n"
      let ns = docText as NSString
      let headingRange = ns.range(of: "Heading")
      let nextHeadingRange = ns.range(of: "Next")
      let wrapped = String(repeating: "Wrapped paragraph text that spans several visual lines. ", count: 4)
      editor.loadRich(docText, runs: [
        RichRun(kind: "heading", start: headingRange.location, length: headingRange.length, value: "1"),
        RichRun(kind: "heading", start: nextHeadingRange.location, length: nextHeadingRange.length, value: "1"),
      ], embeds: [])
      editor.refreshFormatting()
      editor.setSelectedRange(NSRange(location: 2, length: 0))
      let frameBefore = editor.frame
      let layoutBefore = editor.layoutRevision
      let selectionBefore = editor.selectedRange()

      func gutterPoint(onLineAt offset: Int) -> NSPoint? {
        guard let box = editor.blockBounds(for: NSRange(location: offset, length: 1), ensureLayout: true) else {
          return editor.caretSelectionRect(for: NSRange(location: offset, length: 0)).map {
            NSPoint(x: editor.textContainerOrigin.x - 1, y: $0.midY)
          }
        }
        return NSPoint(x: editor.textContainerOrigin.x - 1, y: box.midY)
      }

      // Nonempty paragraph: one handle, correct native move range.
      let alphaRange = ns.range(of: "Alpha")
      if let point = gutterPoint(onLineAt: alphaRange.location) {
        let body = NSPoint(x: editor.textContainerOrigin.x + 20, y: point.y)
        editor.updateMoveHandle(at: body)
        precondition(editor.contextualGutterMode == nil, "Reading across text must leave the gutter quiet")
        editor.updateMoveHandle(at: NSPoint(x: editor.textContainerOrigin.x + 4, y: point.y))
        precondition(editor.contextualGutterMode == .move, "Approaching the left edge reveals the grip")
        editor.updateMoveHandle(at: body)
        precondition(editor.contextualGutterMode == nil, "Returning to text dismisses the grip")
        editor.updateMoveHandle(at: point)
        precondition(editor.contextualMoveHandleFrame != nil, "Nonempty paragraph must show a handle")
        precondition(editor.contextualGutterMode == .move)
        precondition(editor.contextualMoveHandleFrame!.width == 24
          && editor.contextualMoveHandleFrame!.maxX < editor.textContainerOrigin.x,
          "Native gutter must remain outside the TextKit content lane")
        precondition(editor.contextualMoveRange == NSRange(location: 0, length: 6))
        if case .node = editor.contextualMoveSource {} else {
          preconditionFailure("Paragraph must use MoveUnit.node source")
        }
        // Hovering the handle itself keeps it reachable.
        editor.updateMoveHandle(at: NSPoint(x: editor.contextualMoveHandleFrame!.midX, y: editor.contextualMoveHandleFrame!.midY))
        precondition(editor.contextualMoveHandleFrame != nil, "Handle must stay reachable in the gutter")
      }

      // Empty paragraph: semantic node retained, no handle.
      let emptyLine = ns.range(of: "Alpha").location + alphaRange.length + 1 // after "Alpha\n" -> empty line
      if let point = gutterPoint(onLineAt: emptyLine) {
        editor.updateMoveHandle(at: point)
        precondition(editor.contextualMoveHandleFrame == nil, "Empty paragraph must not show a handle")
      }
      // Whitespace-only paragraph: no handle.
      let spacesLine = ns.range(of: "   ").location
      if let point = gutterPoint(onLineAt: spacesLine) {
        editor.updateMoveHandle(at: point)
        precondition(editor.contextualMoveHandleFrame == nil, "Whitespace-only paragraph must not show a handle")
      }

      // Heading: section source spans Heading + Heading body, stops at next H1.
      if let point = gutterPoint(onLineAt: headingRange.location) {
        editor.updateMoveHandle(at: point)
        precondition(editor.contextualMoveRange?.location == headingRange.location)
        precondition(NSMaxRange(editor.contextualMoveRange!) == nextHeadingRange.location,
          "Heading handle must move the complete logical section")
        if case .section = editor.contextualMoveSource {} else {
          preconditionFailure("Heading must use MoveUnit.outlineSection source")
        }
      }

      editor.movesHeadingSections = false
      editor.updateMoveHandle(at: gutterPoint(onLineAt: headingRange.location)!)
      precondition(editor.contextualMoveRange == ns.lineRange(for: headingRange))
      editor.movesHeadingSections = true

      // Hover never changes view frame, layout revision, or selection.
      precondition(editor.frame == frameBefore && editor.layoutRevision == layoutBefore,
        "Hover must not change layout")
      precondition(editor.selectedRange() == selectionBefore,
        "Hover must not move the caret")
      editor.updateMoveHandle(at: NSPoint(x: -50, y: -50))
      precondition(editor.contextualMoveHandleFrame == nil, "Leaving the block hides the handle")

      // The same native lane follows an empty paragraph's caret for insertion.
      window.makeFirstResponder(editor)
      editor.setSelectedRange(NSRange(location: emptyLine, length: 0))
      precondition(editor.contextualGutterMode == .insert,
        "An empty paragraph caret must show the native plus control")
      // The native gutter is a real VoiceOver button. Its spoken name must
      // track the current action as the same control changes between move and insert.
      let gutter = editor.subviews.compactMap { $0 as? EditorGutterView }.first
      precondition(gutter?.isAccessibilityElement() == true
        && gutter?.accessibilityRole() == .button
        && gutter?.accessibilityLabel() == "Insert block",
        "Insertion gutter must be exposed as an 'Insert block' accessibility button")
      precondition(editor.contextualMoveHandleFrame!.maxX < editor.textContainerOrigin.x,
        "The insertion control must remain outside the TextKit content lane")
      func checkInsertionAnchor() {
        editor.layoutSubtreeIfNeeded()
        let caret = editor.caretSelectionRect(for: editor.selectedRange())!
        precondition(editor.contextualGutterMode == .insert
          && abs(editor.contextualMoveHandleFrame!.midY - caret.midY) <= 1,
          "Insertion gutter detached from caret in \(editor.string.debugDescription)")
        precondition(gutter?.layer?.animation(forKey: GutterMotion.key) == nil,
          "Caret positioning must cancel in-flight hover travel")
      }
      checkInsertionAnchor()
      let insertionX = editor.contextualMoveHandleFrame!.midX
      editor.updateMoveHandle(at: gutterPoint(onLineAt: alphaRange.location)!)
      precondition(editor.contextualGutterMode == .move && editor.contextualMoveHandleFrame?.midX == insertionX)
      precondition(gutter?.accessibilityLabel() == "Move block",
        "The gutter accessibility label must follow its move action")
      editor.updateMoveHandle(at: NSPoint(x: -50, y: -50))
      precondition(editor.contextualGutterMode == .insert)
      checkInsertionAnchor()
      for _ in 0..<3 {
        editor.updateMoveHandle(at: gutterPoint(onLineAt: alphaRange.location)!)
        editor.updateMoveHandle(at: gutterPoint(onLineAt: headingRange.location)!)
        editor.updateMoveHandle(at: NSPoint(x: -50, y: -50))
        checkInsertionAnchor()
      }
      let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 420, height: 90))
      window.contentView!.addSubview(scroll)
      editor.removeFromSuperview()
      scroll.documentView = editor
      window.makeFirstResponder(editor)
      editor.setSelectedRange(NSRange(location: emptyLine, length: 0))
      editor.updateMoveHandle(at: gutterPoint(onLineAt: alphaRange.location)!)
      editor.updateMoveHandle(at: gutterPoint(onLineAt: headingRange.location)!)
      scroll.contentView.scroll(to: NSPoint(x: 0, y: 20))
      precondition(scroll.contentView.bounds.minY > 0)
      precondition(gutter?.layer?.animation(forKey: GutterMotion.key) == nil)
      editor.updateMoveHandle(at: NSPoint(x: -50, y: -50))
      checkInsertionAnchor()
      scroll.documentView = nil
      scroll.removeFromSuperview()
      window.contentView!.addSubview(editor)
      window.makeFirstResponder(editor)
      let modal = NSView()
      let token = window.interaction.begin(modal)
      editor.updateMoveHandle(at: gutterPoint(onLineAt: alphaRange.location)!)
      precondition(editor.contextualGutterMode == nil && editor.contextualMoveRange == nil)
      window.interaction.didDismiss(token)
      window.makeFirstResponder(editor)
      editor.setSelectedRange(NSRange(location: docText.utf16.count, length: 0))
      precondition(editor.contextualGutterMode == .insert,
        "The final empty paragraph must retain a caret anchored insertion control")

      checkInsertionAnchor()
      editor.loadRich("\nPlanning notes", runs: [], embeds: [])
      editor.setSelectedRange(NSRange(location: 0, length: 0))
      checkInsertionAnchor()
      for _ in 0..<3 {
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        checkInsertionAnchor()
      }
      for _ in 0..<3 {
        editor.deleteBackward(nil)
        checkInsertionAnchor()
      }
      for action in WritingAction.lists {
        editor.applyStyle(action)
        checkInsertionAnchor()
        let painted = storage.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as! NSParagraphStyle
        precondition(painted.headIndent > 0 && painted == editor.typingAttributes[.paragraphStyle] as? NSParagraphStyle)
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        precondition(editor.isEmptyLine(at: 0))
        checkInsertionAnchor()
      }
      editor.frame.size.width = 300
      editor.baseFont = .systemFont(ofSize: 21)
      editor.refreshFormatting()
      checkInsertionAnchor()
      editor.frame.size.width = 420
      editor.baseFont = .systemFont(ofSize: 15)
      editor.refreshFormatting()
      checkInsertionAnchor()

      for sample in ["f", "• "] {
        editor.loadRich(sample, runs: [], embeds: [])
        editor.refreshFormatting()
        let caret = editor.caretSelectionRect(for: NSRange(location: sample.utf16.count, length: 0))!
        let layout = editor.textLayoutManager!
        let fragment = layout.textLayoutFragment(for: layout.documentRange.location)!
        let baseline = fragment.textLineFragments[0].locationForCharacter(at: 0).y
        let capCenter = editor.textContainerOrigin.y + fragment.layoutFragmentFrame.minY
          + baseline - editor.baseFont!.capHeight / 2
        precondition(abs(caret.midY - capCenter) <= 1, "Caret drift in \(sample): \(caret.midY) vs \(capCenter)")
      }

      // Exercise the actual grip and AppKit release path, including partial endpoints.
      let group = "1. First\nMiddle\nLast\nTail"
      editor.loadRich(group, runs: [], embeds: [])
      editor.refreshFormatting()
      editor.setSelectedRange(NSRange(location: 7, length: 11))
      editor.drawsBackground = false
      let groupBounds = editor.blockBounds(for: NSRange(location: 0, length: group.utf16.count))!
      let middle = gutterPoint(onLineAt: 9)!
      editor.updateMoveHandle(at: middle)
      let grip = editor.contextualMoveHandleFrame!
      func mouse(_ type: NSEvent.EventType, _ point: NSPoint) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: editor.convert(point, to: nil), modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
      }
      let start = NSPoint(x: grip.midX, y: grip.midY)
      let drop = NSPoint(x: 90, y: groupBounds.maxY - 1)
      gutter!.mouseDown(with: mouse(.leftMouseDown, start))
      gutter!.mouseDragged(with: mouse(.leftMouseDragged, drop))
      let ghost = window.contentView!.subviews.compactMap { $0 as? NSImageView }.last!
      precondition(ghost.frame.height >= editor.blockBounds(for: NSRange(location: 0, length: 21))!.height)
      let bitmap = ghost.image!.representations.first as! NSBitmapImageRep
      for y in 0..<bitmap.pixelsHigh {
        precondition(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: y)!.alphaComponent == 0,
          "The selection background leaked into the drag image")
      }
      precondition(editor.selectedRange() == NSRange(location: 7, length: 11))
      precondition(NSCursor.current == .closedHand)
      NSApp.sendEvent(mouse(.leftMouseUp, drop))
      precondition(ghost.superview == nil)
      precondition(HaruBlockSentinel.logicalString(of: storage) == "Tail\n1. First\nMiddle\nLast", editor.string)
      editor.undo(nil)
      precondition(HaruBlockSentinel.logicalString(of: storage) == group)
      let image = HaruEmbedAttachment(embedID: "drag-image", title: "image.png", kindRaw: "image")
      editor.loadRich("Before\nAfter", runs: [], embeds: [])
      editor.setSelectedRange(NSRange(location: 7, length: 0))
      editor.insertEmbed(image)
      let beforeMedia = editor.projection.publication(in: storage).nativeBlocks.blocks
      let top = editor.convert(NSPoint(x: 75, y: 1), to: nil)
      image.onMove!(nil, top, false)
      NSApp.sendEvent(mouse(.leftMouseUp, NSPoint(x: 75, y: 1)))
      precondition(storage.attribute(.attachment, at: 0, effectiveRange: nil) as? HaruEmbedAttachment === image,
        "Media must move on release with its identity intact")
      let afterMedia = editor.projection.publication(in: storage).nativeBlocks.blocks
      precondition(!beforeMedia[1].objects.isEmpty && afterMedia[0].objects == beforeMedia[1].objects)
      precondition(afterMedia[0].id == beforeMedia[1].id && afterMedia[1].id == beforeMedia[0].id)

      // Wrapped paragraph: one handle aligned to the first visual line.
      editor.loadRich(wrapped, runs: [], embeds: [])
      editor.setSelectedRange(NSRange(location: 1, length: 0))
      let wrappedSelection = editor.selectedRange()
      editor.refreshFormatting()
      editor.drawsBackground = false
      let whole = NSRange(location: 0, length: wrapped.utf16.count)
      let (preview, frame) = editor.structuralPreview(for: whole)!
      precondition(preview.size == frame.size && frame.width >= editor.textContainer!.size.width)
      let measured = editor.blockBounds(for: whole)!
      precondition(frame.height >= measured.height, "Wrapped preview \(frame) clipped layout \(measured)")
      let pixels = preview.representations.first as! NSBitmapImageRep
      precondition(pixels.colorAt(x: pixels.pixelsWide - 1, y: 0)!.alphaComponent == 0)
      if let caret = editor.caretSelectionRect(for: NSRange(location: 0, length: 0)),
        let point = gutterPoint(onLineAt: 0)
      {
        editor.updateMoveHandle(at: point)
        let frame = editor.contextualMoveHandleFrame
        precondition(frame != nil, "Wrapped paragraph must show a handle")
        precondition(abs(frame!.midY - caret.midY) <= 6,
          "Handle must align to first visual line: handle=\(frame!) caret=\(caret)")
        precondition(editor.contextualMoveRange == NSRange(location: 0, length: wrapped.utf16.count))
      }

      precondition(editor.selectedRange() == wrappedSelection, "Wrapped hover must not move the caret")
      editor.updateMoveHandle(at: NSPoint(x: -50, y: -50))
      precondition(editor.contextualMoveHandleFrame == nil)

      // List item: handle moves item plus nested descendants.
      let listText = "• Parent\n  • Child\n• Sibling\nBody"
      editor.loadRich(listText, runs: [], embeds: [])
      editor.refreshFormatting()
      if let point = gutterPoint(onLineAt: 0) {
        editor.updateMoveHandle(at: point)
        let nodeRange = (listText as NSString).range(of: "• Parent\n  • Child\n")
        precondition(editor.contextualMoveRange == nodeRange,
          "List handle must include nested descendants: got \(String(describing: editor.contextualMoveRange))")
        if case .subtree = editor.contextualMoveSource {} else {
          preconditionFailure("List item must use MoveUnit.subtree source")
        }
      }

      // Code block: handle moves the complete source block even if it is empty.
      let codeText = "fn main() {\n    println!();\n}"
      editor.loadRich(codeText + "\nAfter", runs: [
        RichRun(kind: "fence", start: 0, length: codeText.utf16.count, value: "rust")
      ], embeds: [])
      editor.refreshFormatting()
      if let point = gutterPoint(onLineAt: 0) {
        editor.updateMoveHandle(at: point)
        precondition(editor.contextualMoveRange?.location == 0 && (editor.contextualMoveRange?.length ?? 0) >= codeText.utf16.count,
          "Code block handle must cover complete source: got \(String(describing: editor.contextualMoveRange))")
        if case .node = editor.contextualMoveSource {} else {
          preconditionFailure("Code block must use MoveUnit.node source")
        }
      }

      let codeRange = BlockDropResolver.structuralBlock(at: 0, in: editor.textStorage!,
        logicalLength: editor.string.utf16.count, isEditable: true)!.moveRange
      let codeIDs = editor.projection.publication(in: storage).nativeBlocks.blocks.map(\.id)
      editor.moveEmbeddedRange(codeRange, to: editor.string.utf16.count)
      precondition(editor.string == "After\n" + codeText)
      precondition(editor.projection.publication(in: storage).nativeBlocks.blocks.map(\.id)
        == [codeIDs[3], codeIDs[0], codeIDs[1], codeIDs[2]])

      // The handle, preview and committed insertion use the same card gap.
      editor.loadRich("one\ntwo\nend", runs: [
        RichRun(kind: "fence", start: 0, length: 8, value: "swift"),
        RichRun(kind: "blockId", start: 0, length: 4, value: "a"),
        RichRun(kind: "blockId", start: 4, length: 4, value: "b"),
      ], embeds: [])
      editor.refreshFormatting()
      let secondCard = NSRange(location: 4, length: 4)
      let cardPoint = gutterPoint(onLineAt: 4)!
      editor.updateMoveHandle(at: cardPoint)
      precondition(editor.contextualMoveRange == secondCard)
      let cardPreview = editor.structuralPreview(for: secondCard)!
      precondition(cardPreview.1.minY >= editor.blockBounds(for: secondCard)!.minY - 1)
      editor.moveEmbeddedRange(NSRange(location: 8, length: 3), to: secondCard.location)
      precondition(editor.string == "one\nend\ntwo")
      precondition(storage.attribute(RichRun.key("blockId"), at: 8, effectiveRange: nil) as? String == "b")

      // Structural range move (list subtree) is one atomic isolated transaction.
      editor.loadRich("One\n• Parent\n  • Child\nTwo", runs: [], embeds: [])
      editor.refreshFormatting()
      let depthBefore = editor.editorHistory.undoDepth
      let subtreeIDs = editor.projection.publication(in: editor.textStorage!).nativeBlocks.blocks.map(\.id)
      editor.moveEmbeddedRange(NSRange(location: 4, length: 19), to: 26)
      let movedIDs = editor.projection.publication(in: editor.textStorage!).nativeBlocks.blocks.map(\.id)
      precondition(movedIDs == [subtreeIDs[0], subtreeIDs[3], subtreeIDs[1], subtreeIDs[2]])
      let logical = HaruBlockSentinel.logicalString(of: editor.textStorage!)
      precondition(logical == "One\nTwo\n• Parent\n  • Child", "Unexpected subtree move: \(logical.debugDescription)")
      precondition(editor.editorHistory.undoDepth == depthBefore + 1)
      editor.undoManager?.undo()
      precondition(HaruBlockSentinel.logicalString(of: editor.textStorage!) == "One\n• Parent\n  • Child\nTwo")

      precondition(editor.projection.publication(in: editor.textStorage!).nativeBlocks.blocks.map(\.id) == subtreeIDs)

      // planMoveBlock block semantics across up/down, EOF, and nested subtrees:
      // moving down preserves the document's trailing-newline convention.
      func plannedMove(_ text: String, source: NSRange, to destination: Int) -> String? {
        let storage = NSMutableAttributedString(string: text)
        guard let patch = BlockDropResolver.planMoveBlock(
          sourceBlock: source, to: destination, in: storage,
          logicalLength: storage.length, newlineAttributes: [:])
        else { return nil }
        let result = NSMutableAttributedString(attributedString: storage)
        result.replaceCharacters(in: patch.range, with: patch.content)
        return result.string
      }
      precondition(
        plannedMove("First\nSecond\n", source: NSRange(location: 0, length: 6), to: 13) == "Second\nFirst\n",
        "Moving down to EOF in a newline-terminated document must keep the trailing newline")
      precondition(
        plannedMove("First\nSecond", source: NSRange(location: 0, length: 6), to: 12) == "Second\nFirst",
        "Moving down to EOF in a non-terminated document must not add a trailing newline")
      precondition(
        plannedMove("First\nSecond\n", source: NSRange(location: 6, length: 7), to: 0) == "Second\nFirst\n",
        "Moving up must preserve the trailing newline")
      precondition(plannedMove("X\n\nZ", source: NSRange(location: 3, length: 1), to: 2) == "X\nZ\n",
        "Moving above a blank paragraph must retain that paragraph")
      precondition(
        plannedMove("Alpha\nBeta", source: NSRange(location: 6, length: 4), to: 0) == "Beta\nAlpha",
        "Moving the unterminated last block up must not introduce a trailing newline")
      precondition(
        plannedMove("First\n\u{fffc}\nSecond\n", source: NSRange(location: 6, length: 2), to: 15)
          == "First\nSecond\n\u{fffc}\n",
        "Moving an embed block down to EOF in a terminated document keeps its trailing newline")
      precondition(
        plannedMove("A\nB\nC\n", source: NSRange(location: 0, length: 2), to: 4) == "B\nA\nC\n",
        "Moving down to a middle gap keeps one newline separator")
      precondition(
        plannedMove("A\n• P\n  • C\nZ\n", source: NSRange(location: 2, length: 10), to: 14)
          == "A\nZ\n• P\n  • C\n",
        "Moving a nested list subtree down to EOF must preserve the trailing newline")
      precondition(
        BlockDropResolver.planMoveBlock(
          sourceBlock: NSRange(location: 0, length: 2), to: 0,
          in: NSAttributedString(string: "A\nB\n"), logicalLength: 4, newlineAttributes: [:]) == nil,
        "Moving onto the source itself must remain a no-op")
    }

    print("PASS block model: 0pt trailing shift, Hangul IME, single-gap drag/drop, callout exit/re-entry, unified block search, contextual handles, V3 movement capabilities")
  }
}
#else
@main struct EditorSurfaces: App {
  var body: some Scene {
    WindowGroup {
      Text("Editor checks").task { @MainActor in
        checkControls()
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
        verifyGutterAnchors(in: window)
        window.isHidden = true
        print("PASS UIKit gutter anchors")
        precondition(verifyEditorP2Probe(), "UIKit editor P2 probe failed")
        precondition(verifyStructuralMovementProbe(), "UIKit structural movement probe failed")
        print("PASS UIKit editor P2: block escape, callout identity, undo/redo, IME, boundary navigation")
        print("PASS UIKit structural movement: shared block classification, handle suppression, subtree drag, single-transaction undo/redo")
        fflush(stdout)
        exit(0)
      }
    }
  }
}
#endif

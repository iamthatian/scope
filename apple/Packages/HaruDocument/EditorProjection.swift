#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Derived state only. Native storage is authoritative during editing. A
/// replacement within a pending insertion (e.g. IME composition) can be
/// represented by one splice. Unrelated mutations require a fresh snapshot.
@MainActor final class EditorProjection {
  private(set) var session = EditorSession(executor: { haruCommand(input: $0) })
  private(set) var recordID: UUID?
  var sharedLedger: EditorHistory.Ledger? { recordID == nil ? nil : session.document.history }
  private var blocks: SemanticBlocks?
  private var committedProjection: (blocks: SemanticBlocks, document: SemanticDocumentV3)?
  var onV3ConversionBlockCount: ((Int) -> Void)?
  private(set) var supportsEditing = true
  private(set) var failureReason: String?

  func bind<Record: Entity>(to library: Library<Record>, record: UUID?) {
    guard let record else {
      supportsEditing = true
      failureReason = nil
      if recordID != nil {
        session = EditorSession(executor: { haruCommand(input: $0) })
        recordID = nil
        blocks = nil
        committedProjection = nil
      }
      return
    }
    bind(to: library.editorDocument(for: record), record: record)
    guard let item = library.item(record) else { return }
    // A typed document may contain a node with no lossless native adapter.
    // It may be read and synced, but editing the flat fallback would destroy it.
    failureReason = nil
    supportsEditing = item.richVersion != .v3 || losslesslyProjects(item)
    if !supportsEditing {
      failureReason = "The V3 document does not round-trip through the native block adapter."
    }
    do {
      try session.synchronizeRecord(id: record.uuidString, revision: Int64(item.revision), body: item.body,
        blocks: item.richBlocks, typed: item.richDocumentV3)
      blocks = session.document.sourceBlocks
    } catch {
      // Keep the previously validated document intact if a remote payload is invalid.
      supportsEditing = false
      failureReason = error.localizedDescription
      return
    }
  }

  /// A V3 payload with node data outside the native block adapter is readable,
  /// but native editing would discard that data. Enable editing only when the
  /// Rust conversion round-trips the committed typed document exactly.
  private func losslesslyProjects<Record: Entity>(_ item: Record) -> Bool {
    guard let typed = item.richDocumentV3, let blocks = item.richBlocks else { return false }
    if let cached = committedProjection, cached.document == typed, cached.blocks == blocks { return true }
    guard let projected = try? SemanticDocumentV3.converting(blocks), projected == typed else { return false }
    committedProjection = (blocks, typed)
    return true
  }

  func bind(to document: EditorSession.DocumentState, record: UUID) {
    guard document !== session.document else { return }
    recordID = record
    committedProjection = nil
    session = EditorSession(document: document, executor: { haruCommand(input: $0) })
    blocks = document.sourceBlocks
    session.rebuildProjection()
  }

  /// Adopt pending native typing before a structural command. Keep actual block
  /// identities, marks and objects while the V2 compatibility projection is live.
  func prepareListCommand(in storage: NSTextStorage, at offset: Int, converting: Bool) throws -> (String, EditorSession) {
    guard supportsEditing, session.projectedRevision == nil || session.projectedRevision == session.revision
    else { throw CocoaError(.coderInvalidValue) }
    let body = HaruBlockSentinel.logicalString(of: storage)
    let current = SemanticBlocks(body: body, runs: runs(in: storage), embeds: embeds(in: storage),
      previous: blocks, edit: nil)
    let data = try JSONEncoder().encode(current)
    guard var input = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
      throw CocoaError(.coderReadCorrupt)
    }
    var markers: [String: Int] = [:]
    var cursor = 0
    for block in current.blocks {
      if block.kind == .list, let marker = ListProjection.at(cursor, in: storage) {
        markers[block.id + ":p"] = marker.preamble.length
      }
      cursor += block.text.utf16.count
    }
    var start = 0
    for (i, block) in current.blocks.enumerated() {
      defer { start += block.text.utf16.count }
      guard start == offset else { continue }
      // The partially typed checkbox may already have a bullet prefix.
      // Keep the entire trigger editable until the terminating space commits.
      if converting { input[i]["kind"] = "paragraph" }
      let migrated = try session.callRust(op: "migrateV2", payload: ["blocks": input])
      guard let doc = migrated["doc"] as? [String: Any] else { throw CocoaError(.coderReadCorrupt) }
      let draft = session.draftForNativeInput()
      draft.markerLengths = markers
      try draft.install(doc, revision: session.revision)
      blocks = current
      return (block.id, draft)
    }
    throw CocoaError(.coderInvalidValue)
  }

  /// Publish a command only once its native prefix patches and semantic result
  /// have both been prepared. A slash query never becomes document content.
  func commitListCommand(_ command: String, in source: NSAttributedString, at start: Int,
    selection: NSRange, removing trigger: NSRange? = nil, projected part: NSAttributedString) -> Bool {
    guard let storage = source as? NSTextStorage, supportsEditing,
      session.projectedRevision == nil || session.projectedRevision == session.revision else { return false }
    do {
      let input: NSTextStorage
      let adapter: EditorProjection
      if let trigger {
        input = NSTextStorage(attributedString: storage)
        input.deleteCharacters(in: trigger)
        adapter = EditorProjection()
        adapter.session = session
        adapter.blocks = blocks
      } else {
        input = storage
        adapter = self
      }
      let (id, draft) = try adapter.prepareListCommand(in: input, at: start, converting: false)
      guard let current = adapter.blocks, let first = current.blocks.firstIndex(where: { $0.id == id })
      else { return false }
      let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(current))
      let text = part.string as NSString
      var cursor = 0
      var index = first
      var original = start
      var before: [SemanticTextPoint] = []
      var after: [SemanticTextPoint] = []
      let endpoints = [selection.location, trigger == nil ? NSMaxRange(selection) : selection.location]
      repeat {
        guard index < current.blocks.count else { return false }
        let block = current.blocks[index]
        let line = text.lineRange(for: NSRange(location: cursor, length: 0))
        let oldPrefix = draft.markerLengths[block.id + ":p"] ?? 0
        let newPrefix = ListProjection.at(cursor, in: part)?.preamble.length ?? 0
        let end = original + block.text.utf16.count
        let contentEnd = end - (block.text.hasSuffix("\n") ? 1 : 0)
        while before.count < 2 && (endpoints[before.count] < end || NSMaxRange(line) == text.length) {
          let offset = max(0, min(contentEnd, endpoints[before.count]) - original - oldPrefix)
          before.append(SemanticTextPoint(nodeID: block.id + (oldPrefix > 0 ? ":p" : ""), utf16Offset: offset))
          after.append(SemanticTextPoint(nodeID: block.id + (newPrefix > 0 ? ":p" : ""), utf16Offset: offset))
        }
        draft.markerLengths[block.id + ":p"] = newPrefix > 0 ? newPrefix : nil
        cursor = NSMaxRange(line)
        original = end
        index += 1
      } while cursor < text.length
      try draft.dispatchStructural(steps: [["step": "reconcileListCommand", "command": command,
        "blocks": encoded, "first": first, "count": index - first]],
        selectionBefore: EditorSession.textSelection(anchor: before[0], head: before[1]),
        selectionAfter: EditorSession.textSelection(anchor: after[0], head: after[1]))
      try session.publishNativeInput(draft)
      blocks = current
      return true
    } catch { return false }
  }

  private weak var storage: NSTextStorage?
  private var observer: NSObjectProtocol?
  // Keep only the last large publication. The saved document already
  // shares this immutable String until the next character edit.
  private var publishedBody: String?
  private var cachedRuns: [RichRun]?
  private var cachedEmbeds: [DocumentEmbed]?
  private var length = 0
  private var edit: EditorPositionMap?
  private var publicationEdit: EditorPositionMap?
  private var compound = false
  func takeEdit() -> EditorPositionMap? {
    defer { publicationEdit = nil; compound = false }
    return compound ? nil : publicationEdit
  }
  var onStorageEdit: (() -> Void)?
  var onCharacters: ((NSRange, NSRange) -> Void)?
  /// Set while adding/removing the view-only trailing-break sentinel so
  /// sentinel housekeeping never dirties projections, revisions, or edit maps.
  var suppressingSentinelChanges = false

  #if os(macOS)
  private var replayDeletion: NSRange?

  /// TextKit needs a nonempty edited range at this boundary. Preserve the
  /// terminator in the storage splice, but exclude it from semantic edits.
  func deleteBeforeNewline(_ range: NSRange, in storage: NSTextStorage) {
    let newline = storage.attributedSubstring(from: NSRange(location: NSMaxRange(range), length: 1))
    replayDeletion = range
    defer { replayDeletion = nil }
    storage.replaceCharacters(in: NSRange(location: range.location, length: range.length + 1), with: newline)
  }
  #endif

  deinit {
    if let observer { NotificationCenter.default.removeObserver(observer) }
  }

  func observe(_ storage: NSTextStorage) {
    guard self.storage !== storage else { return }
    if let observer { NotificationCenter.default.removeObserver(observer) }
    self.storage = storage
    invalidate()
    observer = NotificationCenter.default.addObserver(
      forName: NSTextStorage.didProcessEditingNotification, object: storage, queue: nil
    ) { [weak self] notification in
      MainActor.assumeIsolated {
        guard let self, let storage = notification.object as? NSTextStorage else { return }
        if self.suppressingSentinelChanges { return }
        if storage.editedMask.contains(.editedCharacters) { self.publishedBody = nil }
        self.onStorageEdit?()
        guard storage.editedMask.contains(.editedCharacters) else { return }
        var new = storage.editedRange
        #if os(macOS)
        if let deletion = self.replayDeletion, storage.changeInLength == -deletion.length,
          new == NSRange(location: deletion.location, length: 1) {
          new.length = 0
        }
        #endif
        let old = NSRange(location: new.location, length: max(0, new.length - storage.changeInLength))
        if let combined = self.record(old, new), let notify = self.onCombinedCharacters {
          notify(combined.removed, combined.inserted, old, new)
        } else {
          self.onCharacters?(old, new)
        }
      }
    }
  }

  func invalidate() {
    publishedBody = nil
    compound = true
    cachedRuns = nil
    cachedEmbeds = nil
    edit = nil
    publicationEdit = nil
  }

  func invalidateEmbeds() { cachedEmbeds = nil }

  func seed(_ runs: [RichRun], length: Int) {
    publishedBody = nil
    cachedRuns = runs
    compound = false
    self.length = length
    edit = nil
    publicationEdit = nil
    cachedEmbeds = nil
  }

  var onCombinedCharacters: ((NSRange, NSRange, NSRange, NSRange) -> Void)?

  // Attribute splices update semantic runs without changing the UTF-16 body.
  func recordAttributes(in range: NSRange) {
    _ = record(range, range)
  }

  private func record(_ old: NSRange, _ new: NSRange) -> EditorPositionMap? {
    // AppKit replaces the marked range when committing it. These coordinates
    // refer to the inserted text, so the original removal stays unchanged.
    if let prior = edit, old.length > 0, old.location == new.location,
      old.location >= prior.inserted.location, NSMaxRange(old) <= NSMaxRange(prior.inserted) {
      let combined = EditorPositionMap(removed: prior.removed,
        insertedLength: prior.insertedLength - old.length + new.length)
      edit = combined
      publicationEdit = combined
      HaruEditorTrace.count("projection.combinedSplices")
      return combined
    }
    guard edit == nil, old.location == new.location, old.location >= 0,
      old.location <= length - old.length else { invalidate(); return nil }
    edit = EditorPositionMap(removed: old, insertedLength: new.length)
    compound = compound || publicationEdit != nil
    publicationEdit = edit
    return nil
  }

  func runs(in storage: NSTextStorage) -> [RichRun] {
    observe(storage)
    reconcile(storage)
    if let cachedRuns { return cachedRuns }
    let runs = RichDocument.runs(in: storage)
    cachedRuns = runs
    HaruEditorTrace.count("RichDocument.runs.fullFallbacks")
    return runs
  }

  func embeds(in storage: NSTextStorage) -> [DocumentEmbed] {
    observe(storage)
    reconcile(storage)
    if let cachedEmbeds { return cachedEmbeds }
    let result = scan(storage, NSRange(location: 0, length: HaruBlockSentinel.logicalLength(of: storage)))
    cachedEmbeds = result
    return result
  }

  private func scan(_ storage: NSTextStorage, _ range: NSRange) -> [DocumentEmbed] {
    var result: [DocumentEmbed] = []
    storage.enumerateAttribute(.attachment, in: range) { value, span, _ in
      if let embed = value as? HaruEmbedAttachment {
        result.append(DocumentEmbed(offset: span.location, id: embed.embedID))
      }
    }
    return result
  }

  private func reconcile(_ storage: NSTextStorage) {
    let logicalLen = HaruBlockSentinel.logicalLength(of: storage)
    defer { length = logicalLen; edit = nil }
    guard let edit else {
      if length != logicalLen { invalidate() }
      return
    }
    guard length - edit.removed.length + edit.insertedLength == logicalLen,
      NSMaxRange(edit.inserted) <= logicalLen else { invalidate(); return }
    if let runs = cachedRuns {
      let replacement = RichDocument.runs(in: storage, range: edit.inserted)
      // Appending unmarked prose cannot shift or split an existing mark.
      if edit.removed.location != length || !replacement.isEmpty {
        cachedRuns = RichDocument.spliceRuns(runs, replacing: edit.removed,
          newLength: edit.insertedLength, with: replacement)
      }
      if cachedRuns != nil { HaruEditorTrace.count("RichDocument.runs.incrementalSplices") }
    }
    if let embeds = cachedEmbeds {
      let inserted = scan(storage, edit.inserted)
      if embeds.isEmpty { cachedEmbeds = inserted; return }
      var result = embeds.filter { $0.offset < edit.removed.location }
      result.append(contentsOf: inserted)
      for embed in embeds where embed.offset >= NSMaxRange(edit.removed) {
        result.append(DocumentEmbed(offset: embed.offset + edit.insertedLength - edit.removed.length, id: embed.id))
      }
      cachedEmbeds = result
    }
  }
}

extension EditorProjection {
  // Native adapters own focus, undo targets, styling and scroll restoration.
  // Only install a replacement after the caller has checked composition and revision.
  func install(_ document: RichDocument, in storage: NSTextStorage, selection: NSRange,
    prepare: () -> Void, restore: (NSRange) -> Void
  ) -> Bool {
    guard let projected = externalSelection(for: document, in: storage, selection: selection) else { return false }
    prepare()
    invalidate()
    storage.setAttributedString(document.attributed())
    restore(projected)
    let logicalLen = HaruBlockSentinel.logicalLength(of: storage)
    seed(document.runs.filter {
      $0.start >= 0 && $0.length > 0 && $0.start <= logicalLen - $0.length
    }, length: logicalLen)
    return true
  }

  /// A local publication can echo back through SwiftUI before a durable save.
  /// Replace native storage only for a different body or semantic marks.
  func externalSelection(for document: RichDocument, in storage: NSTextStorage,
    selection: NSRange) -> NSRange? {
    let current = HaruBlockSentinel.logicalString(of: storage)
    if current == document.body {
      return runs(in: storage) == document.runs ? nil : selection
    }
    return Writing.project(selection, from: current, to: document.body)
  }

  struct Publication {
    let body: String
    let embeds: [DocumentEmbed]
    let runs: [RichRun]
    let edit: EditorPositionMap?
    /// The exact native snapshot encoded through the Rust V3 migration path.
    /// A failed conversion remains nil so persistence can reject the edit.
    let typed: SemanticDocumentV3?
    let nativeBlocks: SemanticBlocks

    @MainActor func save<Record: Entity>(to library: Library<Record>?, record: UUID) {
      library?.updateBodyAndEmbeds(body, embeds: embeds, for: record, runs: runs, edit: edit,
        typed: typed, nativeBlocks: nativeBlocks, requireTyped: true)
    }
  }

  func publication(in storage: NSTextStorage) -> Publication {
    observe(storage)
    // Snapshot once in native Swift storage. Comparing separate bridged
    // NSTextStorage strings on a style-only edit repeatedly normalizes text.
    let body: String
    let logicalLen = HaruBlockSentinel.logicalLength(of: storage)
    // An open editing transaction may not have delivered its notification yet.
    let reusable = logicalLen >= 32_768 && !storage.editedMask.contains(.editedCharacters)
    if reusable, let publishedBody {
      body = publishedBody
    } else {
      body = HaruBlockSentinel.logicalString(of: storage)
    }
    sharedLedger?.projectedBody = body
    let currentRuns = runs(in: storage)
    let currentEmbeds = embeds(in: storage)
    let currentEdit = takeEdit()
    let currentBlocks = SemanticBlocks(body: body, runs: currentRuns, embeds: currentEmbeds,
      previous: blocks, edit: currentEdit)
    let typed = try? SemanticDocumentV3.converting(currentBlocks,
      previous: committedProjection?.blocks, document: committedProjection?.document,
      onConvertedBlockCount: onV3ConversionBlockCount)
    if let typed {
      blocks = currentBlocks
      committedProjection = (currentBlocks, typed)
    }
    let snapshot = Publication(body: body, embeds: currentEmbeds, runs: currentRuns,
      edit: currentEdit, typed: typed, nativeBlocks: currentBlocks)
    publishedBody = reusable ? body : nil
    return snapshot
  }
}

extension EditorProjection {
  /// Reconcile metadata separately from text. An unchanged document can still
  /// gain a downloaded file, new transcript, or corrected image dimensions.
  func syncAttachments(_ embeds: [(Int, String)], in storage: NSTextStorage,
    describe: ((String) -> HaruEmbedDescriptor?)?,
    make: ((String) -> HaruEmbedAttachment?)?,
    configure: (HaruEmbedAttachment) -> Void = { _ in }
  ) -> [NSRange] {
    let desired = Dictionary(embeds, uniquingKeysWith: { _, last in last })
    let text = storage.mutableString
    var changed = [NSRange]()
    storage.beginEditing()
    defer { storage.endEditing() }
    storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) {
      value, range, _ in
      if let existing = value as? HaruEmbedAttachment, desired[range.location] != existing.embedID {
        storage.removeAttribute(.attachment, range: range)
        changed.append(range)
      }
    }
    for (offset, id) in desired {
      guard offset >= 0, offset < text.length, text.character(at: offset) == 0xfffc else { continue }
      var fresh: HaruEmbedAttachment?
      if let existing = storage.attribute(.attachment, at: offset, effectiveRange: nil) as? HaruEmbedAttachment,
        existing.embedID == id {
        if existing.resizing { continue }
        if let describe {
          if describe(id)?.matches(existing) ?? existing.isUnavailable { continue }
        } else {
          fresh = make?(id)
          if fresh?.descriptor.matches(existing) != false { continue }
        }
        HaruEditorTrace.count("attachment.replaced")
      }
      if let attachment = fresh ?? make?(id) {
        configure(attachment)
        let range = NSRange(location: offset, length: 1)
        storage.addAttribute(.attachment, value: attachment, range: range)
        changed.append(range)
      }
    }
    if !changed.isEmpty { invalidateEmbeds() }
    return changed
  }

  func needsAttachmentRefresh(_ embeds: [(Int, String)], in storage: NSTextStorage,
    describe: ((String) -> HaruEmbedDescriptor?)?
  ) -> Bool {
    embeds.contains { offset, id in
      guard offset >= 0, offset < storage.length,
        let existing = storage.attribute(.attachment, at: offset, effectiveRange: nil) as? HaruEmbedAttachment,
        existing.embedID == id else { return true }
      if existing.resizing { return false }
      guard let describe else { return true }
      return !(describe(id)?.matches(existing) ?? existing.isUnavailable)
    }
  }
}

extension EditorReplacement {
  @MainActor static func embed(_ attachment: HaruEmbedAttachment, in storage: NSAttributedString,
    selection: NSRange, attributes: [NSAttributedString.Key: Any]) -> EditorReplacement? {
    let ns = storage.string as NSString
    guard selection.location >= 0, selection.length >= 0, selection.location <= ns.length - selection.length else { return nil }
    let inline = attachment.kindRaw == "entity"
    let end = NSMaxRange(selection)
    let reuseBreak = !inline && end < ns.length && ns.character(at: end) == 10
    let content = NSMutableAttributedString(string: "")
    let newline = NSAttributedString(string: "\n", attributes: attributes)
    if !inline, selection.location > 0, ns.character(at: selection.location - 1) != 10 { content.append(newline) }
    let glyph = NSMutableAttributedString(attachment: attachment)
    glyph.addAttributes(attributes, range: NSRange(location: 0, length: glyph.length))
    content.append(glyph)
    if !inline && !reuseBreak { content.append(newline) }
    let caret = selection.location + content.length + (reuseBreak ? 1 : 0)
    return EditorReplacement(selection, content, selection: NSRange(location: caret, length: 0))
  }
}

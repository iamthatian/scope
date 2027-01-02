#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Derived state only. Native storage is authoritative during editing. A
/// replacement within a pending insertion (e.g. IME composition) can be
/// represented by one splice. Unrelated mutations require a fresh snapshot.
@MainActor final class EditorProjection {
  private(set) var bindingID = UUID()
  private(set) var session: EditorSession {
    didSet {
      oldValue.composition.cancelComposition()
      pendingHistory.removeAll()
      compositionOrigin = nil
      compositionConflicted = false
      publishingBase = nil
      bindingID = UUID()
    }
  }

  init(extensions: ExtensionRegistry = .haruDefaults()) {
    session = EditorSession(extensions: extensions, executor: { haruCommand(input: $0) })
  }
  private(set) var recordID: UUID?
  struct CompositionBase {
    let record: UUID
    let revision: Int
    let body: String
    let blocks: SemanticBlocks?
    let embeds: [DocumentEmbed]
    let typed: SemanticDocumentV3?
    let runs: [RichRun]?

    init<Record: Entity>(_ item: Record) {
      record = item.id
      revision = item.revision
      body = item.body
      blocks = item.richBlocks
      embeds = item.embeds ?? []
      typed = item.richDocumentV3
      runs = item.richRuns
    }

    // A record revision advanced by fields outside the document (title,
    // properties, links) keeps the composed base. Only the document payload
    // decides whether the marked edit still targets the same content.
    func matches(_ other: CompositionBase) -> Bool {
      record == other.record && Writing.sameText(body, other.body)
        && blocks == other.blocks && runs == other.runs && embeds == other.embeds && typed == other.typed
    }
  }

  private var currentBase: (() -> CompositionBase?)?
  private var refreshRecord: (() -> Void)?
  private var compositionOrigin: (range: NSRange, removed: NSAttributedString, length: Int,
    selection: SelectionBookmark, base: CompositionBase?)?
  private var publishingBase: CompositionBase?
  private(set) var compositionConflicted = false

  // A rejected composition still lives in the native buffer until the host
  // installs the current record. Keep any intervening keystrokes on the same
  // rejected base, even when both model versions share an optimistic revision.
  var conflictRefresh: CompositionBase? {
    guard compositionConflicted, let current = currentBase?(), current.record == recordID else { return nil }
    return current
  }

  func didInstallConflictRefresh(_ base: CompositionBase) {
    guard let current = conflictRefresh, current.matches(base) else { return }
    compositionConflicted = false
    publishingBase = nil
  }

  func beginComposition(in storage: NSTextStorage, range: NSRange, selection: SelectionBookmark) {
    let length = HaruBlockSentinel.logicalLength(of: storage)
    guard compositionOrigin == nil, range.location >= 0, range.length >= 0,
      range.location <= length, range.length <= length - range.location else { return }
    let point = session.projection.semanticPoint(forNativeOffset: range.location)
      ?? SemanticTextPoint(nodeID: bindingID.uuidString, utf16Offset: range.location)
    compositionOrigin = (range, storage.attributedSubstring(from: range), length, selection, publishingBase ?? currentBase?())
    session.composition.beginComposition(nodeID: point.nodeID, originSelection: point,
      markedRange: range, provisionalText: "")
  }

  func updateComposition(in storage: NSTextStorage, marked: NSRange) {
    guard marked.location >= 0, marked.location <= storage.length, marked.length >= 0,
      marked.length <= storage.length - marked.location else { return }
    session.composition.updateComposition(markedRange: marked,
      provisionalText: storage.mutableString.substring(with: marked))
  }

  // A whole-record snapshot cannot safely patch around a marked range. Request
  // a fresh render after unmark instead of retaining a potentially stale closure.
  func deferCompositionRefresh() {
    guard let active = session.composition.active, let base = compositionOrigin?.base,
      let incoming = currentBase?(), incoming.record == base.record, incoming.revision >= base.revision else { return }
    _ = session.composition.classifyRemoteUpdate(revision: UInt64(clamping: incoming.revision),
      affectedNodeIDs: [active.nodeID])
  }

  func finishComposition(in storage: NSTextStorage, publish: (TextReplacementOp, SelectionBookmark) -> Void) {
    guard let origin = compositionOrigin, let active = session.composition.active else { return }
    compositionOrigin = nil
    let deferred = !session.composition.deferredRemoteRevisions.isEmpty
    defer {
      if !compositionConflicted { publishingBase = nil }
      if deferred || compositionConflicted { refreshRecord?() }
    }
    // A candidate may commit with its caret in the middle of the marked run.
    let length = HaruBlockSentinel.logicalLength(of: storage)
    let count = length - origin.length + origin.range.length
    guard count >= 0, origin.range.location <= length - count else {
      session.composition.cancelComposition()
      return
    }
    let inserted = storage.attributedSubstring(from: NSRange(location: origin.range.location, length: count))
    guard !Writing.sameText(origin.removed.string, inserted.string) else {
      session.composition.cancelComposition()
      return
    }
    // Keep a conflicting draft out of the live document's shared undo ledger.
    // Without a validated rebase, even a surviving node may have moved.
    if let base = origin.base {
      compositionConflicted = (currentBase?()).map { !base.matches($0) } ?? true
    }
    session.composition.commitComposition(finalText: inserted.string,
      survivingNodeIDs: compositionConflicted ? [] : [active.nodeID])
    publishingBase = origin.base
    publish(TextReplacementOp(range: origin.range, removed: origin.removed, inserted: inserted), origin.selection)
  }

  // The native delegate fires after storage mutation. Keep its candidate
  // inverse view-local until the same snapshot has passed both Rust and the
  // library. A rejected edit must not coalesce into a prior event or drop redo.
  private var pendingHistory: [EditorHistory.PendingEntry] = []
  private var usesLibrary: Bool { recordID != nil && currentBase != nil }

  // Object gestures and replay can be rolled back synchronously. The host
  // must acknowledge this exact publication before the history cursor moves.
  final class Receipt {
    var accepted = false
    var active = true
    var resizes: [AttachmentResizeChange] = []
  }
  private var receipt: Receipt?

  func publishCommand(_ publish: () -> Void) -> Bool {
    guard usesLibrary else { publish(); return true }
    guard receipt == nil, !compositionConflicted, canResolveOccurrences else { return false }
    let ticket = Receipt()
    let binding = bindingID
    let prior = (blocks, committedProjection)
    receipt = ticket
    publish()
    receipt = nil
    ticket.active = false
    guard binding == bindingID else { return false }
    if !ticket.accepted {
      (blocks, committedProjection) = prior
      pendingIdentity = nil
      invalidate()
    }
    return ticket.accepted
  }

  func publishReplay(_ steps: [ReplayStep], in storage: NSTextStorage, apply: () -> Bool) -> Bool {
    guard usesLibrary else { return apply() }
    let binding = bindingID
    // Pure object edits leave the surrounding text untouched. Only mixed
    // or text replay needs to preserve a copy of the attributed buffer.
    let changesText = steps.contains { step in
      switch step {
      case .replaceText, .setAttributes: return true
      default: return false
      }
    }
    let original = changesText ? NSAttributedString(attributedString: storage) : nil
    var restore: [() -> Void] = []
    for step in steps {
      switch step {
      case .resize(let embed, _, _):
        let old = embed.displayFraction
        restore.append { embed.displayFraction = old; embed.onReflow?() }
      #if os(macOS)
      case .table(let table, let offset, _):
        let old = table.table
        let attributes = changesText ? nil : storage.attributes(at: offset, effectiveRange: nil)
        restore.append {
          table.table = old
          if let attributes { storage.setAttributes(attributes, range: NSRange(location: offset, length: 1)) }
          table.hostView?.refreshLayout()
          table.onReflow?()
        }
      #endif
      default: break
      }
    }
    var applied = false
    let accepted = publishCommand { applied = apply() }
    guard applied, accepted else {
      if applied && binding == bindingID {
        for reset in restore { reset() }
        if let original { storage.setAttributedString(original) }
        invalidate()
      }
      return false
    }
    return true
  }

  func stageResize(_ embed: HaruEmbedAttachment, at offset: Int, from old: Double, to new: Double) {
    if let receipt {
      receipt.resizes.append(AttachmentResizeChange(occurrence: occurrence(of: embed),
        attachmentID: embed.embedID, kind: embed.kindRaw, mediaKey: embed.mediaKey,
        offset: offset, previousFraction: old, updatedFraction: new))
    } else if !usesLibrary {
      embed.updateDraftFraction?(new)
    }
  }

  func wireResize(_ embed: HaruEmbedAttachment, in storage: NSTextStorage,
    generation: @escaping () -> UInt64?, commit: @escaping (HaruEmbedAttachment, Int, Double, Double) -> Bool
  ) {
    guard embed.kindRaw == "image" || embed.kindRaw == "video" else { return }
    var start: (UUID, UInt64?, Double, String, String, AttachmentOccurrence)?
    embed.onResizeBegin = { [weak self, weak embed, weak storage] in
      guard let self, let embed, let storage else { return }
      self.bindOccurrences(in: storage)
      start = (self.bindingID, generation(), embed.displayFraction, embed.mediaKey, embed.kindRaw, self.occurrence(of: embed))
    }
    embed.onResize = { [weak self, weak embed, weak storage] fraction in
      guard let embed, let (binding, revision, old, key, kind, occurrence) = start else { return }
      start = nil
      guard old != fraction else { return }
      if let self, let storage, binding == self.bindingID, let revision, generation() == revision,
        key == embed.mediaKey, kind == embed.kindRaw, self.canResolveOccurrences,
        self.matches(occurrence, attachment: embed), (0.1...1).contains(fraction),
        let offset = self.uniqueOffset(of: embed, in: storage),
        commit(embed, offset, old, fraction) { return }
      if embed.displayFraction == fraction { embed.displayFraction = old }
      embed.onReflow?()
    }
  }

  func uniqueOffset(of target: NSTextAttachment, in storage: NSTextStorage) -> Int? {
    let identity = placements.object(forKey: target)?.id
    var found: Int?
    storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
      guard let attachment = value as? NSTextAttachment, attachment === target ||
        (identity.map { self.matches($0, attachment: attachment) } == true) else { return }
      guard attachment === target, found == nil, range.length == 1,
        storage.mutableString.character(at: range.location) == 0xfffc else {
        found = nil
        stop.pointee = true
        return
      }
      found = range.location
    }
    return found
  }

  func stageHistory(_ entry: EditorHistory.PendingEntry) -> Bool {
    guard usesLibrary else { return false }
    pendingHistory.append(entry)
    return true
  }

  func rejectStalePublication() {
    compositionConflicted = true
    refreshRecord?()
  }

  var sharedLedger: EditorHistory.Ledger? { recordID == nil ? nil : session.document.history }
  private let placements = NSMapTable<NSTextAttachment, Placement>(
    keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)
  private var blocks: SemanticBlocks?
  private var pendingIdentity: (offset: Int, move: SemanticBlocks.IdentityChange)?

  func stageIdentity(_ move: SemanticBlocks.IdentityChange?, at offset: Int, in storage: NSTextStorage) {
    guard let move else { return }
    // A host without a save callback may replay before the last move was published.
    if pendingIdentity != nil || publicationEdit != nil || compound {
      _ = publication(in: storage)
    }
    pendingIdentity = (offset, move)
  }
  private var committedProjection: (blocks: SemanticBlocks, document: SemanticDocumentV3)?
  var onV3ConversionBlockCount: ((Int) -> Void)?
  private(set) var supportsEditing = true
  private(set) var failureReason: String?

  func bind<Record: Entity>(to library: Library<Record>, record: UUID?) {
    currentBase = { [weak library] in
      guard let record, let item = library?.item(record), !item.trashed else { return nil }
      return CompositionBase(item)
    }
    refreshRecord = { [weak library] in
      DispatchQueue.main.async { [weak library] in library?.objectWillChange.send() }
    }
    guard let record else {
      supportsEditing = true
      failureReason = nil
      if recordID != nil {
        placements.removeAllObjects()
        session = EditorSession(extensions: session.extensions, executor: { haruCommand(input: $0) })
        recordID = nil
        blocks = nil
        committedProjection = nil
      }
      return
    }
    bind(to: library.editorDocument(for: record), record: record)
    guard let item = library.item(record), !item.trashed else {
      supportsEditing = false
      failureReason = "This document is unavailable."
      return
    }
    // A typed document may contain a node with no lossless native adapter.
    // It may be read and synced, but editing the flat fallback would destroy it.
    failureReason = nil
    supportsEditing = !library.isReadOnly(record) && (item.richVersion != .v3 || losslesslyProjects(item))
    if library.isReadOnly(record) {
      failureReason = "This document is read-only during recovery."
    } else if !supportsEditing {
      failureReason = "The V3 document does not round-trip through the native block adapter."
    }
    do {
      try session.synchronizeRecord(id: record.uuidString, revision: Int64(item.revision), body: item.body,
        blocks: item.richBlocks, typed: item.richDocumentV3, refreshingConflict: compositionConflicted)
      if supportsEditing { try session.openReplica(for: record) }
      blocks = library.pendingEditorDraft(for: record)?.nativeBlocks ?? session.document.sourceBlocks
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
    placements.removeAllObjects()
    recordID = record
    committedProjection = nil
    session = EditorSession(document: document, extensions: session.extensions, executor: { haruCommand(input: $0) })
    blocks = document.sourceBlocks
    session.rebuildProjection()
  }

  /// Adopt pending native typing before a structural command. Uses the live V3
  /// document directly when synchronized, falling back to V2 migration only when
  /// converting an unmigrated trigger or reconciling out-of-sync native text.
  func prepareListCommand(in storage: NSTextStorage, at offset: Int, converting: Bool) throws -> (String, EditorSession) {
    guard supportsEditing, session.projectedRevision == nil || session.projectedRevision == session.revision
    else { throw CocoaError(.coderInvalidValue) }
    let body = HaruBlockSentinel.logicalString(of: storage)

    // Fast path: when not converting a newly typed trigger and the live V3 session
    // already matches `storage`, reuse the authoritative V3 tree without `migrateV2`.
    if !converting,
      let docDict = session.documentJSON,
      let existingBlocks = blocks,
      session.projection.totalUTF16Length == body.utf16.count,
      existingBlocks.blocks.map(\.text).joined() == body
    {
      var markers: [String: Int] = [:]
      var cursor = 0
      var matchedID: String?
      for block in existingBlocks.blocks {
        if cursor == offset { matchedID = block.id }
        if block.kind == .list, let marker = ListProjection.at(cursor, in: storage) {
          markers[block.id + ":p"] = marker.preamble.length
        }
        cursor += block.text.utf16.count
      }
      if let matchedID {
        let draft = session.draftForNativeInput()
        draft.markerLengths = markers
        try draft.install(docDict, revision: session.revision)
        return (matchedID, draft)
      }
    }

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
        let line = text.paragraphRange(for: NSRange(location: cursor, length: 0))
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
        let new = storage.editedRange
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
    pendingIdentity = nil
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
    if Writing.sameText(current, document.body) {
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
    var compositionBase: CompositionBase? = nil
    var session: EditorSession? = nil
    var projectedRevision: UInt64? = nil
    weak var owner: EditorProjection?
    var wasConflicted = false
    var receipt: Receipt?
    fileprivate(set) var history: [EditorHistory.PendingEntry] = []

    var recoveryCopy: Self {
      var copy = self
      copy.history = []
      copy.owner = nil
      return copy
    }

    @MainActor func accepted() {
      guard let session else { return }
      receipt?.accepted = true
      session.document.history.projectedBody = body
    }

    @discardableResult @MainActor func save<Record: Entity>(to library: Library<Record>?, record: UUID) -> Bool {
      library?.acceptEditorPublication(self, for: record) ?? false
    }
  }

  func publicationForSave(in storage: NSTextStorage) -> Publication {
    var snapshot = publication(in: storage)
    snapshot.receipt = receipt
    snapshot.history = pendingHistory
    pendingHistory.removeAll()
    return snapshot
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
    if !usesLibrary && !compositionConflicted { sharedLedger?.projectedBody = body }
    let currentRuns = runs(in: storage)
    let currentEmbeds = embeds(in: storage)
    let currentEdit = takeEdit()
    let trailingSection: SemanticBlocks.SectionRef? = HaruBlockSentinel.hasSentinel(in: storage)
      ? SectionEditing.ref(in: storage, at: storage.length - 1) : nil
    var currentBlocks = SemanticBlocks(body: body, runs: currentRuns, embeds: currentEmbeds,
      previous: blocks, edit: currentEdit, trailingSection: trailingSection)
    if let pendingIdentity, let blocks {
      currentBlocks.applyIdentity(pendingIdentity.move, at: pendingIdentity.offset, from: blocks)
    }
    pendingIdentity = nil
    let typed = try? SemanticDocumentV3.converting(currentBlocks,
      previous: committedProjection?.blocks, document: committedProjection?.document,
      onConvertedBlockCount: onV3ConversionBlockCount)
    if let typed {
      blocks = currentBlocks
      committedProjection = (currentBlocks, typed)
    }
    let snapshot = Publication(body: body, embeds: currentEmbeds, runs: currentRuns,
      edit: currentEdit, typed: typed, nativeBlocks: currentBlocks, compositionBase: publishingBase,
      session: usesLibrary ? session : nil, projectedRevision: session.projectedRevision, owner: self,
      wasConflicted: compositionConflicted)
    publishedBody = reusable ? body : nil
    return snapshot
  }
}

extension EditorProjection {
  /// Weak, view-local bindings survive provider recreation without retaining
  /// discarded mounts. Only an accepted projection may assign semantic IDs.
  private final class Placement {
    let id: AttachmentOccurrence
    init(_ id: AttachmentOccurrence) { self.id = id }
  }

  func occurrence(of attachment: NSTextAttachment) -> AttachmentOccurrence {
    if let known = placements.object(forKey: attachment) { return known.id }
    let id = AttachmentOccurrence.native(UUID())
    placements.setObject(Placement(id), forKey: attachment)
    return id
  }

  var canResolveOccurrences: Bool {
    supportsEditing && (session.documentJSON == nil || session.projectedRevision == session.revision)
  }

  func matches(_ occurrence: AttachmentOccurrence, attachment: NSTextAttachment) -> Bool {
    placements.object(forKey: attachment)?.id == occurrence
  }

  func bindOccurrences(in storage: NSTextStorage) {
    guard recordID != nil, let blocks, canResolveOccurrences,
      blocks.length == HaruBlockSentinel.logicalLength(of: storage),
      blocks.blocks.contains(where: { !$0.objects.isEmpty }),
      Writing.sameText(blocks.blocks.map(\.text).joined(), HaruBlockSentinel.logicalString(of: storage))
    else { return }
    var start = 0
    for block in blocks.blocks {
      defer { start += block.text.utf16.count }
      for object in block.objects {
        let offset = start + object.offset
        guard !object.id.isEmpty, let attachment = storage.attribute(.attachment, at: offset,
          effectiveRange: nil) as? NSTextAttachment else { continue }
        if let embed = attachment as? HaruEmbedAttachment {
          guard object.kind == .media, object.attachment == embed.embedID else { continue }
        } else {
          #if os(macOS)
            guard let table = attachment as? HaruTableAttachment,
              object.kind == .table, object.table == table.table else { continue }
          #else
            continue
          #endif
        }
        let occurrence = AttachmentOccurrence.object(object.id)
        if !matches(occurrence, attachment: attachment) {
          placements.setObject(Placement(occurrence), forKey: attachment)
        }
      }
    }
  }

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
      var prior: Placement?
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
        prior = placements.object(forKey: existing)
        HaruEditorTrace.count("attachment.replaced")
      }
      if let attachment = fresh ?? make?(id) {
        if let prior { placements.setObject(prior, forKey: attachment) }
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
    embeds([attachment], in: storage, selection: selection, attributes: attributes)
  }

  @MainActor static func embeds(_ attachments: [HaruEmbedAttachment], in storage: NSAttributedString,
    selection: NSRange, attributes: [NSAttributedString.Key: Any]) -> EditorReplacement? {
    guard let first = attachments.first else { return nil }
    let ns = storage.string as NSString
    guard selection.location >= 0, selection.length >= 0, selection.location <= ns.length - selection.length else { return nil }
    let inline = first.kindRaw == "entity"
    let end = NSMaxRange(selection)
    let reuseBreak = !inline && end < ns.length && ns.character(at: end) == 10
    let content = NSMutableAttributedString(string: "")
    let newline = NSAttributedString(string: "\n", attributes: attributes)
    if !inline, selection.location > 0, ns.character(at: selection.location - 1) != 10 { content.append(newline) }
    for (index, attachment) in attachments.enumerated() {
      if index > 0 { content.append(newline) }
      let glyph = NSMutableAttributedString(attachment: attachment)
      glyph.addAttributes(attributes, range: NSRange(location: 0, length: glyph.length))
      content.append(glyph)
    }
    if !inline && !reuseBreak { content.append(newline) }
    let caret = selection.location + content.length + (reuseBreak ? 1 : 0)
    return EditorReplacement(selection, content, selection: NSRange(location: caret, length: 0))
  }
}

extension EditorProjection {
  var canExportSelection: Bool {
    #if JOURNAL
      guard !Privacy.shared.locked else { return false }
    #endif
    guard let recordID, let currentBase else { return true }
    return currentBase()?.record == recordID
  }

  // Bound the encoded fragment independently of the editor viewport threshold.
  private static let maximumSliceBytes = 4 * 1024 * 1024
  private func transferDraft(_ storage: NSTextStorage, _ range: NSRange) throws -> (EditorSession, SemanticBlocks) {
    guard supportsEditing, range.location >= 0, range.length >= 0,
      range.location <= storage.length - range.length,
      session.projectedRevision == nil || session.projectedRevision == session.revision
    else { throw CocoaError(.coderInvalidValue) }
    let body = HaruBlockSentinel.logicalString(of: storage)
    let current = SemanticBlocks(body: body, runs: runs(in: storage), embeds: embeds(in: storage),
      previous: blocks, edit: nil)
    let draft = session.draftForNativeInput()
    draft.markerLengths = try transferMarkers(current, storage)
    let doc = try SemanticDocumentV3.converting(current).dictionary()
    // Custom callout IDs and partial quote styles can collapse into ordinary
    // quotes during migration. Keep the native fallback for those documents.
    if current.runs.contains(where: { $0.kind == "quote" }) {
      let result = try draft.callRust(op: "nativeProjection", payload: ["doc": doc])
      guard let restored = transferBlocks(result), restored.runs.count == current.runs.count,
        Set(restored.runs) == Set(current.runs),
        restored.blocks.map(\.id) == current.blocks.map(\.id),
        restored.blocks.map(\.text).joined().utf16.elementsEqual(body.utf16)
      else { throw CocoaError(.coderInvalidValue) }
    }
    try draft.install(doc, revision: session.revision)
    guard draft.projection.totalUTF16Length == body.utf16.count else { throw CocoaError(.coderInvalidValue) }
    try draft.adoptSelection(anchor: range.location, head: NSMaxRange(range))
    return (draft, current)
  }

  private func transferMarkers(_ current: SemanticBlocks, _ storage: NSAttributedString) throws -> [String: Int] {
    var markers: [String: Int] = [:]
    var offset = 0
    for block in current.blocks {
      guard [.paragraph, .heading, .list, .quote, .media].contains(block.kind),
        block.objects.allSatisfy({ $0.kind == .media && $0.attachment != nil }),
        block.objects.count == block.text.utf16.lazy.filter({ $0 == 0xfffc }).count
      else { throw CocoaError(.coderInvalidValue) }
      if block.kind == .list, let marker = ListProjection.at(offset, in: storage) {
        markers[block.id + ":p"] = marker.preamble.length
      }
      offset += block.text.utf16.count
    }
    return markers
  }

  private func transferBlocks(_ result: [String: Any]) -> SemanticBlocks? {
    guard let rows = result["blocks"] as? [[String: Any]],
      let data = try? JSONSerialization.data(withJSONObject: rows) else { return nil }
    return try? JSONDecoder().decode(SemanticBlocks.self, from: data)
  }

  // Native storage has one quote style per line. A heading inside a quote
  // would flatten, and adjacent equal-style containers would reopen as one.
  private func preservesQuotes(_ doc: [String: Any], in projected: SemanticBlocks) -> Bool {
    guard projected.blocks.contains(where: { $0.kind == .quote }) else { return true }
    guard let nodes = doc["nodes"] as? [[String: Any]] else { return false }
    var containers: [String] = []
    for node in nodes {
      guard let kind = node["kind"] as? String, kind == "blockquote" || kind == "callout" else { continue }
      guard let id = node["id"] as? String, let children = node["children"] as? [[String: Any]],
        children.allSatisfy({ $0["kind"] as? String == "paragraph" }) else { return false }
      containers.append(id)
    }
    var previous: String?
    var starts: [String] = []
    for block in projected.blocks {
      guard block.kind == .quote else { previous = nil; continue }
      guard let style = block.marks.first(where: { $0.kind == "quote" && $0.start == 0 }) else { return false }
      if style.value != previous { starts.append(block.id) }
      previous = style.value
    }
    return starts == containers
  }

  // Project one ordinary paragraph for small inline transfers. Its surrounding
  // document and block identities stay in the native edit pipeline. A whole
  // paragraph would imply Selection::All in isolation, so keep it on the
  // structural path along with lists, objects, and multiline ranges.
  private func inlineWindow(_ storage: NSTextStorage, _ range: NSRange) -> (NSTextStorage, NSRange)? {
    guard storage.length >= 32_768, range.length >= 0, range.length <= 4096,
      range.location >= 0, range.location <= storage.length - range.length else { return nil }
    var start = 0, end = 0
    (storage.string as NSString).getParagraphStart(&start, end: nil, contentsEnd: &end, for: range)
    guard end >= NSMaxRange(range), start <= range.location, end - start <= 8192,
      end - start > range.length else { return nil }
    let part = storage.attributedSubstring(from: NSRange(location: start, length: end - start))
    guard !part.string.contains("\n"), !part.string.contains("\u{fffc}"),
      ListProjection.at(0, in: part) == nil,
      !RichDocument.runs(in: part).contains(where: { ["quote", "heading", "fence", "rule", "payload"].contains($0.kind) })
    else { return nil }
    return (NSTextStorage(attributedString: part), NSRange(location: range.location - start, length: range.length))
  }

  func copySlice(in storage: NSTextStorage, range: NSRange, authorized: [String: String] = [:]) -> Data? {
    guard canExportSelection, supportsEditing, range.length > 0,
      session.projectedRevision == nil || session.projectedRevision == session.revision else { return nil }
    if let (part, selection) = inlineWindow(storage, range) {
      let isolated = EditorProjection()
      return isolated.copySlice(in: part, range: selection)
    }
    guard let (draft, _) = try? transferDraft(storage, range),
      let doc = draft.documentJSON, let selection = draft.selection,
      let result = try? draft.callRust(op: "extractSlice", payload: ["doc": doc, "selection": selection]),
      let slice = result["slice"] as? [String: Any], let ids = slice["attachments"] as? [String],
      Set(ids) == Set(authorized.keys),
      let plain = result["plainText"] as? String,
      let data = try? JSONSerialization.data(withJSONObject: [
        "version": 3, "slice": slice, "plainText": plain, "resources": authorized,
      ]),
      data.count <= Self.maximumSliceBytes else { return nil }
    return data
  }

  func pasteSlice(_ data: Data, in storage: NSTextStorage, range: NSRange,
    resolve: ((String) -> HaruEmbedAttachment?)? = nil,
    configure: (HaruEmbedAttachment) -> Void = { _ in }
  ) -> EditorReplacement? {
    guard supportsEditing, session.projectedRevision == nil || session.projectedRevision == session.revision,
      data.count <= Self.maximumSliceBytes, let envelope = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      envelope["version"] as? Int == 3, let slice = envelope["slice"] as? [String: Any],
      let ids = slice["attachments"] as? [String], ids.count <= 4096,
      Set(ids).count == ids.count, ids.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 1024 }) else { return nil }
    let resources = envelope["resources"] as? [String: String] ?? [:]
    guard Set(ids) == Set(resources.keys) else { return nil }
    if ids.isEmpty, slice["open_start"] as? Int == 1, slice["open_end"] as? Int == 1,
      let nodes = slice["nodes"] as? [[String: Any]], nodes.count == 1,
      nodes[0]["kind"] as? String == "paragraph", let (part, selection) = inlineWindow(storage, range) {
      let isolated = EditorProjection()
      guard let local = isolated.fitSlice(slice, resources: resources, in: part, range: selection,
        resolve: nil, configure: { _ in }, previewOnly: true), local.range == selection,
        !local.content.string.contains("\n") else { return nil }
      return EditorReplacement(range, local.content)
    }
    return fitSlice(slice, resources: resources, in: storage, range: range, resolve: resolve, configure: configure, previewOnly: false)
  }

  private func fitSlice(_ slice: [String: Any], resources: [String: String], in storage: NSTextStorage, range: NSRange,
    resolve: ((String) -> HaruEmbedAttachment?)?, configure: (HaruEmbedAttachment) -> Void,
    previewOnly: Bool
  ) -> EditorReplacement? {
    guard let (draft, before) = try? transferDraft(storage, range), let doc = draft.documentJSON,
      let selection = draft.selection else { return nil }
    // Only destination-owned attachments may be reused. A cross-record transfer
    // falls back to the importer's byte-bearing representation.
    var available: [String: HaruEmbedAttachment] = [:]
    for (id, key) in resources {
      guard let attachment = resolve?(id), attachment.embedID == id, attachment.mediaKey == key,
        !attachment.isUnavailable, attachment.kindRaw != "entity" else { return nil }
      available[id] = attachment
    }
    let fields: [String: Any] = ["slice": slice, "allowedResources": Array(resources.keys), "editable": true,
      "singleLine": false, "requireNativeProjection": true]
    // Preflight untrusted input and native representability before advancing the replica.
    let preview = fields.merging(["doc": doc, "selection": selection]) { current, _ in current }
    guard let result = try? draft.callRust(op: "replaceSlice", payload: preview),
      let body = result["body"] as? String, let projected = transferBlocks(result),
      let after = result["selection"] as? [String: Any],
      let next = result["doc"] as? [String: Any], preservesQuotes(next, in: projected) else { return nil }
    let content = RichDocument(body: body, runs: projected.runs, embeds: []).attributed()
    let index = session.draftForNativeInput()
    guard let markers = try? transferMarkers(projected, content) else { return nil }
    index.markerLengths = markers
    guard (try? index.install(next)) != nil, index.projection.totalUTF16Length == content.length else { return nil }
    let caret: Int
    if let head = after["head"] as? [String: Any], let id = head["node_id"] as? String,
      let offset = head["offset"] as? Int,
      let location = index.projection.nativeOffset(for: SemanticTextPoint(nodeID: id, utf16Offset: offset)) {
      caret = location
    } else if let position = after["position"] as? [String: Any], position["side"] as? String == "after",
      let id = position["node_id"] as? String, let location = index.projection.decoratorPositions[id] {
      caret = location + 1
    } else { return nil }
    // Keep unrelated marks and history targets outside the splice. A structural
    // fit may also change sibling markers or the containing paragraph.
    let original = RichDocument(body: HaruBlockSentinel.logicalString(of: storage),
      runs: runs(in: storage), embeds: []).attributed()
    // Preserve untouched occurrences by semantic ID, and give every pasted
    // occurrence its own view even when multiple marks refer to one resource.
    var existing: [String: HaruEmbedAttachment] = [:]
    var start = 0
    for block in before.blocks {
      for object in block.objects {
        let at = start + object.offset
        guard let attachment = storage.attribute(.attachment, at: at, effectiveRange: nil) as? HaruEmbedAttachment,
          attachment.embedID == object.attachment else { return nil }
        existing[object.id] = attachment
        original.addAttribute(.attachment, value: attachment, range: NSRange(location: at, length: 1))
      }
      start += block.text.utf16.count
    }
    start = 0
    var used = Set(existing.values.map { ObjectIdentifier($0) })
    for block in projected.blocks {
      for object in block.objects {
        guard let id = object.attachment else { return nil }
        let attachment: HaruEmbedAttachment
        if let retained = existing[object.id], retained.embedID == id {
          attachment = retained
        } else {
          guard let key = resources[id], let fresh = available.removeValue(forKey: id) ?? resolve?(id),
            fresh.embedID == id, fresh.mediaKey == key, !fresh.isUnavailable, fresh.kindRaw != "entity",
            used.insert(ObjectIdentifier(fresh)).inserted else { return nil }
          configure(fresh)
          attachment = fresh
        }
        content.addAttribute(.attachment, value: attachment, range: NSRange(location: start + object.offset, length: 1))
      }
      start += block.text.utf16.count
    }
    guard available.isEmpty else { return nil }
    let inserted = content.length - (original.length - range.length)
    let selectionAfter = NSRange(location: caret, length: 0)
    var patch = EditorReplacement(NSRange(location: 0, length: original.length), content, selection: selectionAfter)
    if inserted >= 0, range.location <= content.length - inserted {
      let part = content.attributedSubstring(from: NSRange(location: range.location, length: inserted))
      original.replaceCharacters(in: range, with: part)
      if original.string.utf16.elementsEqual(content.string.utf16), original.isEqual(to: content) {
        patch = EditorReplacement(range, part, selection: selectionAfter)
      }
    }
    guard patch.valid(in: storage) else { return nil }
    if previewOnly { return patch }
    guard let committed = try? draft.replaceSlice(fields),
      let actual = transferBlocks(committed),
      let committedMarkers = try? transferMarkers(actual, content) else { return nil }
    draft.markerLengths = committedMarkers
    draft.rebuildProjection()
    guard (try? session.publishNativeInput(draft)) != nil else { return nil }
    blocks = before
    patch.identityChange = .replacing(before, with: actual)
    return patch
  }
}

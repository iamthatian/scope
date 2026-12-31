#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Derived state only. Native storage is authoritative during editing. A
/// replacement within a pending insertion (e.g. IME composition) can be
/// represented by one splice. Unrelated mutations require a fresh snapshot.
@MainActor final class EditorProjection {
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

    @MainActor func save<Record: Entity>(to library: Library<Record>?, record: UUID) {
      library?.updateBodyAndEmbeds(body, embeds: embeds, for: record, runs: runs, edit: edit)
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
    let snapshot = Publication(body: body, embeds: embeds(in: storage), runs: runs(in: storage), edit: takeEdit())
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

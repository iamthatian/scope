import SwiftUI
import UniformTypeIdentifiers

struct DocumentSnapshot: Equatable {
  let body: String
  let runs: [RichRun]?
  let embeds: [DocumentEmbed]
  let revision: Int
}

struct WritingView: NSViewRepresentable {
  let view: ListTextView
  @State private var mediaRevision = 0
  @Binding var bodyText: String
  var embeds: [DocumentEmbed] = []
  var snapshot: DocumentSnapshot? = nil
  let focus: Bool
  var fitsContent = false
  var journal = false
  var placeholder = ""
  var query = ""
  var makeEmbed: ((String) -> HaruEmbedAttachment?)?
  var documentChanged: ((String, [DocumentEmbed]) -> Void)?
  var onTextDidChange: ((String, UInt64) -> Void)?
  var onAttachFile: (() -> Void)? = nil
  var onRecordAudio: (() -> Void)? = nil
  var onDraw: (() -> Void)? = nil
  @AppStorage("HaruEditorScale") private var scale = 1.0
  var draftRuns: [RichRun]?
  private var writingFont: NSFont {
    let baseSize = journal ? HaruDocumentTypography.journalBodySize : HaruDocumentTypography.bodySize
    return .systemFont(ofSize: ((baseSize * CGFloat(scale)) * 2).rounded() / 2)
  }
  private var resolvedSnapshot: DocumentSnapshot {
    if let snapshot { return snapshot }
    if let record, let item = library.item(record) {
      return DocumentSnapshot(
        body: item.body,
        runs: item.richRuns,
        embeds: item.embeds ?? [],
        revision: item.revision)
    }
    return DocumentSnapshot(
      body: bodyText,
      runs: draftRuns,
      embeds: embeds,
      revision: 0)
  }
  let library: AppModel
  let record: UUID?
  let presenter: AttachmentPresenter<Row>
  func makeCoordinator() -> Coordinator { Coordinator($bodyText, library: library, record: record) }
  func makeNSView(context: Context) -> NSScrollView {
    HaruAttachmentViewProvider.register()
    let scroll = WritingScrollView()
    scroll.tooltipCoordinator = context.environment.haruTooltipCoordinator
    scroll.toolbarTint = library.kind.tint
    view.showContextActions = { [weak view] point, commands in
      view?.presentContextActions(at: point, commands: commands)
    }
    let suggestions = context.coordinator.suggestions
    suggestions.storage = view.textStorage
    suggestions.textAtCaret = { [weak view] in
      guard let view, view.window?.firstResponder === view, !view.hasMarkedText(),
        view.isEditable, !view.sourceMode, view.selectedRanges.count == 1, let storage = view.textStorage
      else { return nil }
      return (storage.mutableString, view.selectedRange())
    }
    suggestions.selection = { [weak view] in
      guard let view, view.window?.firstResponder === view, !view.hasMarkedText(),
        view.isEditable, !view.sourceMode, view.selectedRanges.count == 1 else { return nil }
      return (view.string, view.selectedRange())
    }
    suggestions.position = { [weak suggestions, weak view] in
      if let view { suggestions?.present(view, caretRect: view.caretSelectionRect(for: view.selectedRange())) }
    }
    suggestions.apply = { [weak view] result in _ = view?.applyEdit(result) }
    suggestions.removeRange = { [weak view] range in
      view?.replaceRich(range, with: NSAttributedString(string: ""))
    }
    suggestions.embedRequest = { [weak view, weak library, record] kind, range in
      guard let view, let library, let record else { return }
      view.presentEmbedPicker(
        kind: kind,
        source: EntityRef(domain: library.kind, id: record),
        replacing: range)
    }
    suggestions.insertRich = { [weak view] range, style, insert in
      guard let view else { return }
      if let style {
        view.executeSlashStyle(style, replacing: range)
      } else {
        view.replaceRich(range, with: RichDocument(body: insert, runs: nil, embeds: []).attributed())
      }
    }
    suggestions.insertCommand = { [weak view] command, range in
      guard let view else { return }
      if let object = WritingObject.new(command) {
        view.editWritingObject(object, replacing: range)
      } else {
        view.executeSlashCommand(command, replacing: range)
      }
    }
    suggestions.linkRequest = { [weak view] range in
      guard let view, view.isEditable, !view.hasMarkedText(),
        let storage = view.textStorage, NSMaxRange(range) <= storage.length else { return }
      view.setSelectedRange(range)
      view.presentLinkPicker()
    }
    suggestions.dateMentionRequest = { [weak view] source, range in
      guard let view, view.isEditable, !view.hasMarkedText(),
        let storage = view.textStorage, NSMaxRange(range) <= storage.length,
        let part = WritingObject.dateMention(source) else { return }
      view.replaceRich(range, with: part)
    }
    suggestions.attachFileRequest = { [weak view] range in
      guard let view, let storage = view.textStorage, NSMaxRange(range) <= storage.length else { return }
      // Preserve the trigger token until insertion succeeds so canceling never deletes typed input.
      view.setSelectedRange(range)
      onAttachFile?()
    }
    suggestions.recordAudioRequest = { [weak view] range in
      guard let view, let storage = view.textStorage, NSMaxRange(range) <= storage.length else { return }
      view.setSelectedRange(range)
      onRecordAudio?()
    }
    if onAttachFile == nil { suggestions.attachFileRequest = nil }
    if onRecordAudio == nil { suggestions.recordAudioRequest = nil }
    view.suggestionEdit = { [weak suggestions] in suggestions?.willEdit($0, replacement: $1) }
    view.suggestionKey = { [weak suggestions] in suggestions?.handle($0) ?? false }
    scroll.suggestions = suggestions
    scroll.reposition = suggestions.position
    view.selectionChanged = { [weak scroll, weak suggestions] in
      suggestions?.validate()
      scroll?.refreshSelection()
    }
    context.coordinator.documentChanged = documentChanged.map { callback in
      { snapshot in callback(snapshot.body, snapshot.embeds) }
    }
    context.coordinator.onTextDidChange = onTextDidChange
    view.placeholder = placeholder.isEmpty ? nil : placeholder
    view.inlineFile = { [weak library, record] target in
      guard let library, let record else { return nil }
      return InlineObjects.file(target, library: library, record: record)
    }
    view.makeAttachment = makeEmbed ?? { [weak view, weak library, weak presenter, record] id in
      guard let library, let presenter, let record else { return nil }
      return AttachmentFactory.makeEmbed(
        id: id, library: library, rowID: record, presenter: presenter,
        onSelect: { [weak view] in view?.selectEmbed(id: id) })
    }
    view.describeAttachment = makeEmbed != nil ? nil : { [weak library, record] id in
      guard let library, let record else { return nil }
      return AttachmentFactory.descriptor(id: id, library: library, rowID: record)
    }
    view.linkTargets = { [weak library, record] in library?.linkTargets(excluding: record) ?? [] }
    view.linkPlaceholder = library.kind.linkPlaceholder
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = !fitsContent
    view.setAccessibilityLabel(record == nil ? "Description" : (journal ? "Journal entry" : "Body"))
    view.isRichText = true
    view.importsGraphics = false
    view.registerForDraggedTypes(view.registeredDraggedTypes + [.fileURL])
    view.allowsUndo = true
    view.usesFindBar = false
    view.usesFindPanel = false
    view.isIncrementalSearchingEnabled = false
    view.drawsBackground = false
    view.isAutomaticQuoteSubstitutionEnabled = false
    view.isAutomaticDashSubstitutionEnabled = false
    view.caretMarkers = Formatting.CaretMarkers(for: library.kind)
    view.syncTypography(base: writingFont)
    view.textColor = .labelColor
    view.insertionPointColor = .textInsertionPointColor
    view.textContainer?.lineFragmentPadding = 0
    view.textContainer?.widthTracksTextView = true
    view.isVerticallyResizable = true
    view.autoresizingMask = [.width]
    view.maxSize = NSSize(
      width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    let initialSnapshot = resolvedSnapshot
    view.resetDocumentRevisionTracking()
    context.coordinator.lastRecord = record
    view.loadRich(
      initialSnapshot.body, runs: initialSnapshot.runs, embeds: initialSnapshot.embeds,
      revision: record == nil ? nil : initialSnapshot.revision,
      durableRevision: record.map { library.durableRevision(for: $0) })
    view.baseFont = view.baseFont ?? view.font ?? HaruDocumentTypography.bodyFont()
    view.refreshFormatting()
    view.delegate = context.coordinator
    scroll.documentView = view
    if focus { DispatchQueue.main.async { view.window?.makeFirstResponder(view) } }
    return scroll
  }
  struct HeightFragment: Equatable {
    let start: Int
    let end: Int
    let height: CGFloat
  }

  struct HeightMeasurement {
    let height: CGFloat
    let rawHeight: CGFloat
    let fragments: [HeightFragment]
    let textLength: Int
  }

  func sizeThatFits(
    _ proposal: ProposedViewSize, nsView: NSScrollView, context: Context
  ) -> CGSize? {
    guard fitsContent, let width = proposal.width, width.isFinite, width > 0,
      let container = view.textContainer, let layout = view.textLayoutManager
    else { return nil }

    let trace = HaruEditorTrace.begin("WritingView.sizeThatFits")
    defer { trace.end() }
    HaruEditorTrace.count("sizeThatFits.calls")

    // Pure scrolling, hover and selection must not force a full-document measurement.
    let backingScale = nsView.window?.backingScaleFactor ?? 2
    let key = Coordinator.LayoutKey(
      widthInPixels: Int((width * backingScale).rounded()),
      fontHalfPoints: Int((writingFont.pointSize * 2).rounded())
    )
    let coordinator = context.coordinator
    let inset = view.textContainerInset
    let lineWidth = max(1, width - 2 * inset.width)
    // Cached measurements are keyed by width, but the shared TextContainer
    // still has to follow the latest proposal when SwiftUI revisits an older
    // cached width during a drag-resize.
    let currentWidthMatches = container.size.width.isFinite
      && abs(container.size.width - lineWidth) * backingScale < 0.5
    if !currentWidthMatches {
      container.size = CGSize(width: lineWidth, height: .greatestFiniteMagnitude)
      HaruEditorTrace.count("sizeThatFits.containerWidthChanges")
    }
    if view.estimatesDocumentHeight {
      return CGSize(width: width, height: view.viewportHeight(for: lineWidth))
    }
    if let cached = coordinator.measuredHeights[key],
      cached.documentRevision == view.documentRevision,
      cached.layoutRevision == view.layoutRevision
    {
      coordinator.touchMeasurement(key)
      HaruEditorTrace.count("sizeThatFits.cacheHits")
      return CGSize(width: width, height: cached.measurement.height)
    }
    HaruEditorTrace.count("sizeThatFits.cacheMisses")
    let textLength = view.textStorage?.length ?? 0
    // Coalesce contiguous edits only when every layout revision is
    // accounted for. Independent geometry changes still require a full pass.
    if let cached = coordinator.measuredHeights[key],
      cached.layoutRevision &+ (view.layoutEditSerial &- cached.editSerial) == view.layoutRevision,
      let (oldEdit, edit) = view.layoutChange(since: cached.editSerial),
      let local = Self.localLayoutRange(view: view, edit: edit),
      let measured = Self.measureIncrementalHeight(
        layout: layout, cached: cached.measurement, oldEdit: oldEdit, newEdit: edit,
        localRange: local, textLength: textLength, inset: inset)
    {
      coordinator.storeMeasurement(
        measured, for: key, documentRevision: view.documentRevision,
        layoutRevision: view.layoutRevision, editSerial: view.layoutEditSerial)
      HaruEditorTrace.count("sizeThatFits.incremental")
      return CGSize(width: width, height: measured.height)
    }
    let measured = Self.fullHeightMeasurement(
      layout: layout, textLength: textLength, inset: inset)
    coordinator.storeMeasurement(
      measured, for: key, documentRevision: view.documentRevision,
      layoutRevision: view.layoutRevision, editSerial: view.layoutEditSerial)
    return CGSize(width: width, height: measured.height)
  }

  /// Layout region that must be refreshed for one text edit: the touched
  /// lines plus neighbors (paragraph spacing can change across boundaries) and
  /// any enclosing code block (gutter digit changes can reflow every line).
  static func localLayoutRange(view: ListTextView, edit: NSRange) -> NSRange? {
    guard let storage = view.textStorage else { return nil }
    let ns = storage.string as NSString
    let length = ns.length
    guard length > 0 else { return nil }
    let editStart = min(max(0, edit.location), length)
    let editEnd = min(length, max(editStart, edit.location + edit.length))
    var line = ns.lineRange(for: NSRange(location: min(editStart, length - 1), length: 0))
    if editEnd > editStart {
      line = NSUnionRange(
        line,
        ns.lineRange(for: NSRange(location: min(length - 1, editEnd - 1), length: 0)))
    }
    var start = line.location
    var end = NSMaxRange(line)
    if start > 0 { start = ns.lineRange(for: NSRange(location: start - 1, length: 0)).location }
    if end < length {
      end = NSMaxRange(ns.lineRange(for: NSRange(location: end, length: 0)))
    }
    let fenceKey = RichRun.key("fence")
    let payloadKey = RichRun.key("payload")
    let full = NSRange(location: 0, length: length)
    var cursor = start
    while cursor < end, cursor < length {
      let current = ns.lineRange(for: NSRange(location: cursor, length: 0))
      if storage.attribute(fenceKey, at: cursor, effectiveRange: nil) != nil,
        storage.attribute(payloadKey, at: cursor, effectiveRange: nil) == nil
      {
        var run = NSRange()
        _ = storage.attribute(fenceKey, at: cursor, longestEffectiveRange: &run, in: full)
        if run.length > 0 {
          let first = ns.lineRange(
            for: NSRange(location: min(run.location, length - 1), length: 0)).location
          let lastPosition = min(length - 1, max(run.location, NSMaxRange(run) - 1))
          let last = NSMaxRange(
            ns.lineRange(for: NSRange(location: lastPosition, length: 0)))
          start = min(start, first)
          end = max(end, last)
          if start > 0 {
            start = ns.lineRange(for: NSRange(location: start - 1, length: 0)).location
          }
          if end < length {
            end = NSMaxRange(ns.lineRange(for: NSRange(location: end, length: 0)))
          }
          cursor = last
          continue
        }
      }
      let next = NSMaxRange(current)
      if next <= cursor { break }
      cursor = next
    }
    let clampedEnd = min(end, length)
    guard clampedEnd >= start else { return nil }
    return NSRange(location: start, length: clampedEnd - start)
  }

  static func fullHeightMeasurement(
    layout: NSTextLayoutManager, textLength: Int, inset: NSSize
  ) -> HeightMeasurement {
    let trace = HaruEditorTrace.begin("ensureLayout")
    HaruEditorTrace.count("ensureLayout.calls")
    HaruEditorTrace.count("ensureLayout.requestedCharacters", UInt64(textLength))
    layout.ensureLayout(for: layout.documentRange)
    trace.end()
    var fragments: [HeightFragment] = []
    var total: CGFloat = 0
    if let content = layout.textContentManager {
      let documentStart = content.documentRange.location
      layout.enumerateTextLayoutFragments(
        from: nil, options: [.ensuresExtraLineFragment]
      ) { fragment in
        let start = content.offset(from: documentStart, to: fragment.rangeInElement.location)
        let end = content.offset(from: documentStart, to: fragment.rangeInElement.endLocation)
        let height = fragment.layoutFragmentFrame.height
        fragments.append(HeightFragment(start: start, end: end, height: height))
        total += height
        return true
      }
    }
    let boundsHeight = layout.usageBoundsForTextContainer.maxY
    let caretBottom = finalCaretBottom(layout: layout, textLength: textLength) ?? 0
    let raw = max(max(total, boundsHeight.isFinite ? boundsHeight : 0), caretBottom)
    return HeightMeasurement(
      height: max(28, ceil(raw + 2 * inset.height)), rawHeight: raw,
      fragments: fragments, textLength: textLength)
  }

  /// TextKit can report a document usage bound that ends at the last glyph
  /// while the insertion caret after a terminal newline occupies an additional
  /// line fragment. Include that actual fragment geometry in the fitted size.
  static func finalCaretBottom(layout: NSTextLayoutManager, textLength: Int) -> CGFloat? {
    guard let content = layout.textContentManager,
      let location = content.location(content.documentRange.location, offsetBy: textLength),
      let range = NSTextRange(location: location, end: location)
    else { return nil }
    layout.ensureLayout(for: range)
    var bottom: CGFloat?
    layout.enumerateTextSegments(in: range, type: .selection, options: .rangeNotRequired) {
      _, segment, _, _ in
      bottom = segment.maxY
      return false
    }
    return bottom
  }

  /// Updates a cached full measurement using only fragments intersecting the
  /// edited lines. Fragments cached from the previous measurement supply the
  /// removed height, including for paragraphs TextKit has since discarded.
  static func measureIncrementalHeight(
    layout: NSTextLayoutManager,
    cached: HeightMeasurement,
    oldEdit: NSRange,
    newEdit: NSRange,
    localRange: NSRange,
    textLength: Int,
    inset: NSSize
  ) -> HeightMeasurement? {
    guard let content = layout.textContentManager, textLength > 0, cached.textLength > 0 else {
      return nil
    }
    let delta = newEdit.length - oldEdit.length
    let sentinelDelta = textLength - (cached.textLength + delta)
    guard abs(sentinelDelta) <= 1 else { return nil }
    let effectiveDelta = delta + sentinelDelta
    let localStart = max(0, min(localRange.location, textLength))
    let rawLocalEnd = max(localStart, min(NSMaxRange(localRange), textLength))
    let localEnd = sentinelDelta != 0 ? textLength : rawLocalEnd
    guard localEnd > localStart, oldEdit.location == newEdit.location,
      localStart <= newEdit.location, NSMaxRange(newEdit) <= localEnd
    else { return nil }
    // The refreshed region encloses the entire replacement. At a collapsed
    // deletion its leading edge maps before the deleted text and its trailing
    // edge maps after it, including when the new document ends at the caret.
    let oldStart = localStart
    let oldEnd = max(oldStart, min(cached.textLength, localEnd - effectiveDelta))
    // Fragments are in document order. Locate the changed slice without
    // filtering and sorting the entire document on every keystroke.
    let previous = cached.fragments
    var lower = 0
    var upper = previous.count
    while lower < upper {
      let mid = lower + (upper - lower) / 2
      let fragment = previous[mid]
      if fragment.end < oldStart || (fragment.end == oldStart && fragment.start < oldStart) {
        lower = mid + 1
      } else {
        upper = mid
      }
    }
    var removedHeight: CGFloat = 0
    while upper < previous.count {
      let fragment = previous[upper]
      if fragment.start > oldEnd || (fragment.start == oldEnd && fragment.end > oldEnd) { break }
      removedHeight += fragment.height
      upper += 1
    }
    guard let startLocation = content.location(
      content.documentRange.location, offsetBy: localStart)
    else { return nil }
    let documentStart = content.documentRange.location
    var newFragments: [HeightFragment] = []
    var newHeight: CGFloat = 0
    layout.enumerateTextLayoutFragments(
      from: startLocation, options: [.ensuresLayout, .ensuresExtraLineFragment]
    ) { fragment in
      let start = content.offset(from: documentStart, to: fragment.rangeInElement.location)
      let end = content.offset(from: documentStart, to: fragment.rangeInElement.endLocation)
      if start > localEnd { return false }
      if start == localEnd && end > start { return false }
      if end < localStart { return true }
      if end == localStart && end > start { return true }
      let height = fragment.layoutFragmentFrame.height
      newFragments.append(HeightFragment(start: start, end: end, height: height))
      newHeight += height
      return true
    }
    guard !newFragments.isEmpty else { return nil }
    var fragments = previous
    fragments.replaceSubrange(lower..<upper, with: newFragments)
    if effectiveDelta != 0 {
      for index in (lower + newFragments.count)..<fragments.count {
        let old = fragments[index]
        fragments[index] = HeightFragment(start: old.start + effectiveDelta, end: old.end + effectiveDelta, height: old.height)
      }
    }
    var raw = max(0, cached.rawHeight - removedHeight + newHeight)
    if newEdit.location == textLength || NSMaxRange(newEdit) == textLength {
      raw = max(raw, finalCaretBottom(layout: layout, textLength: textLength) ?? 0)
    }
    return HeightMeasurement(
      height: max(28, ceil(raw + 2 * inset.height)), rawHeight: raw,
      fragments: fragments, textLength: textLength)
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    _ = mediaRevision
    view.onMediaLayout = { [binding = $mediaRevision] in binding.wrappedValue &+= 1 }
    context.coordinator.text = $bodyText
    context.coordinator.library = library
    context.coordinator.record = record
    context.coordinator.suggestions.configure(library, id: record)
    #if TASKS
      let commands = context.coordinator.suggestions
      commands.extraCommands = []
      if let onDraw { commands.extraCommands.append(("draw", "Draw", onDraw)) }
      if let record {
        if library.canAddSubtask(to: record) {
          commands.extraCommands.append(("subtask", "Add subtask", { [weak library] in
            if let row = library?.item(record) { library?.openInlineSubtaskComposer(for: row) }
          }))
        }
        commands.extraCommands.append(("labels", "Choose labels…", { [weak library] in
          if let row = library?.item(record) { library?.present(.tag, [row]) }
        }))
      }
    #endif
    context.coordinator.documentChanged = documentChanged.map { callback in
      { snapshot in callback(snapshot.body, snapshot.embeds) }
    }
    context.coordinator.onTextDidChange = onTextDidChange
    view.placeholder = placeholder.isEmpty ? nil : placeholder
    view.inlineFile = { [weak library, record] target in
      guard let library, let record else { return nil }
      return InlineObjects.file(target, library: library, record: record)
    }
    view.makeAttachment = makeEmbed ?? { [weak view, weak library, weak presenter, record] id in
      guard let library, let presenter, let record else { return nil }
      return AttachmentFactory.makeEmbed(
        id: id, library: library, rowID: record, presenter: presenter,
        onSelect: { [weak view] in view?.selectEmbed(id: id) })
    }
    view.describeAttachment = makeEmbed != nil ? nil : { [weak library, record] id in
      guard let library, let record else { return nil }
      return AttachmentFactory.descriptor(id: id, library: library, rowID: record)
    }
    view.linkTargets = { [weak library, record] in library?.linkTargets(excluding: record) ?? [] }
    view.linkPlaceholder = library.kind.linkPlaceholder
    view.isEditable = context.environment.isEnabled
    let snap = resolvedSnapshot
    if context.coordinator.lastRecord != record {
      context.coordinator.lastRecord = record
      context.coordinator.lastHandledWriteFailure = nil
      view.resetDocumentRevisionTracking()
    }
    if let record,
      let failure = library.lastWriteFailure,
      failure.recordID == record,
      failure != context.coordinator.lastHandledWriteFailure,
      snap.revision == failure.durableRevision
    {
      context.coordinator.lastHandledWriteFailure = failure
      view.realignAfterWriteFailure(durableRevision: failure.durableRevision)
    }
    if !view.isEditable { context.coordinator.suggestions.dismiss() }
    if !view.hasMarkedText(),
      view.baseFont != writingFont || view.font != writingFont
    {
      view.syncTypography(base: writingFont)
      view.refreshFormatting()
    }
    let previousRevision = view.documentRevision
    let accepted = view.loadRich(
      snap.body, runs: snap.runs, embeds: snap.embeds,
      revision: record == nil ? nil : snap.revision,
      durableRevision: record.map { library.durableRevision(for: $0) })
    if accepted && view.documentRevision != previousRevision {
      context.coordinator.suggestions.dismiss()
    }
    if context.coordinator.lastQuery != query && !view.hasMarkedText() {
      context.coordinator.lastQuery = query
      view.navigate(query, first: true)
    }
  }
  static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
    coordinator.suggestions.dismiss()
    (scroll.documentView as? ListTextView)?.linkPopover?.close()
  }
    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
      struct LayoutKey: Hashable {
        let widthInPixels: Int
        let fontHalfPoints: Int
      }
      struct Measurement {
        let measurement: WritingView.HeightMeasurement
        let documentRevision: UInt64
        let layoutRevision: UInt64
        let editSerial: UInt64
        var lastUse: UInt64
      }
      let suggestions = EditorSuggestions()
      var lastQuery = ""
      var measuredHeights: [LayoutKey: Measurement] = [:]
      private var measurementTick: UInt64 = 0
      func touchMeasurement(_ key: LayoutKey) {
        measurementTick &+= 1
        measuredHeights[key]?.lastUse = measurementTick
      }
      func storeMeasurement(
        _ measurement: WritingView.HeightMeasurement, for key: LayoutKey,
        documentRevision: UInt64, layoutRevision: UInt64, editSerial: UInt64
      ) {
        measurementTick &+= 1
        measuredHeights[key] = Measurement(
          measurement: measurement, documentRevision: documentRevision,
          layoutRevision: layoutRevision, editSerial: editSerial, lastUse: measurementTick)
        while measuredHeights.count > 16,
          let victim = measuredHeights.min(by: { $0.value.lastUse < $1.value.lastUse })?.key
        {
          measuredHeights.removeValue(forKey: victim)
        }
      }
    var documentChanged: ((EditorProjection.Publication) -> Void)?
    var onTextDidChange: ((String, UInt64) -> Void)?
    var text: Binding<String>
    weak var library: AppModel?
    var record: UUID?
    var lastRecord: UUID?
    var lastHandledWriteFailure: AppModel.DocumentWriteFailure?
    init(_ text: Binding<String>, library: AppModel? = nil, record: UUID? = nil) {
      self.text = text
      self.library = library
      self.record = record
    }
    func textViewDidChangeSelection(_ notification: Notification) {
      guard let view = notification.object as? ListTextView, view.window?.firstResponder === view
      else { return }
      view.selectionChanged?()
      view.updateMarkers(focused: true)
    }
    func textDidChange(_ notification: Notification) {
      if let view = notification.object as? ListTextView, !view.hasMarkedText(),
        let transaction = view.takePublication()
      {
        guard let storage = view.textStorage else { return }
        let snapshot = view.projection.publication(in: storage)
        let publishedBody = snapshot.body, currentEmbeds = snapshot.embeds, publishedRuns = snapshot.runs
        view.notePublishedDocument(
          body: publishedBody, runs: publishedRuns, embeds: currentEmbeds,
          generation: transaction.generation)
        if let documentChanged {
          documentChanged(snapshot)
        } else if let library, let record {
          snapshot.save(to: library, record: record)
          if let rev = library.item(record)?.revision {
            view.notePublishedRevision(rev, durableRevision: library.durableRevision(for: record))
          }
        } else {
          text.wrappedValue = publishedBody
        }
        onTextDidChange?(publishedBody, transaction.generation)
      }
      suggestions.changed()
    }
  }
}

@MainActor final class EditorOwner: ObservableObject {
  @Published var focused = false
  @Published var pickingFile = false
  @Published var recordingAudio = false
  #if TASKS
  func insertBoard() {
    guard let bytes = SketchBoard().png() else { NSSound.beep(); return }
    view.attach?(bytes, SketchBoard.filename)
  }
  #endif
  let view = ListTextView(usingTextLayoutManager: true)
  let presenter = AttachmentPresenter<Row>()
  let findSession: DocumentFindSession
  private var routerID: UUID?

  init(findSession: DocumentFindSession? = nil) {
    self.findSession = findSession ?? DocumentFindSession()
    view.focusChanged = { [weak self] active in
      DispatchQueue.main.async { self?.focused = active }
    }
    wireFindSession()
  }

  deinit {
    let id = routerID
    if let id {
      Task { @MainActor in HaruSearchRouter.shared.unregister(id) }
    }
  }

  private func wireFindSession() {
    findSession.currentTextProvider = { [weak view] in
      guard let view else { return ("", 0, nil) }
      let cursor = view.selectedRange().location
      return (view.string, view.documentRevision, cursor == NSNotFound ? nil : cursor)
    }
    findSession.onMatchesUpdated = { [weak view, weak findSession] in
      guard let view, let findSession else { return }
      if findSession.isPresented && !findSession.matches.isEmpty {
        view.applySearchHighlights(findSession.matches, activeIndex: findSession.activeIndex)
      } else {
        view.clearSearchHighlights()
      }
    }
    findSession.onNavigateToMatch = { [weak view] range in
      view?.scrollSearchMatchToVisible(range)
    }
    findSession.onReplaceCurrent = { [weak view, weak findSession] range, replacement in
      guard let view, let findSession else { return }
      if view.replaceSearchMatch(range, with: replacement) {
        findSession.refreshMatches(immediate: true, preserveIndex: true)
      }
    }
    findSession.onReplaceAll = { [weak view, weak findSession] matches, replacement, expectedRev in
      guard let view, let findSession else { return }
      if view.replaceAllSearchMatches(matches, with: replacement, expectedRevision: expectedRev) {
        findSession.refreshMatches(immediate: true, preserveIndex: false)
      }
    }
    findSession.onDismiss = { [weak view] navigatedRange in
      guard let view else { return }
      view.clearSearchHighlights()
      view.window?.makeFirstResponder(view)
      if let navigatedRange, view.isEditable,
        NSMaxRange(navigatedRange) <= (view.string as NSString).length
      {
        view.setSelectedRange(NSRange(location: navigatedRange.location, length: 0))
      }
    }
    view.onDocumentFindAction = { [weak self] showReplace in
      guard let self else { return }
      self.findSession.canReplace = self.view.isEditable
      self.findSession.open(showReplace: showReplace)
    }
    view.onSearchStep = { [weak self] backward in
      guard let self else { return }
      if self.findSession.isPresented {
        self.findSession.step(backward ? -1 : 1)
      } else if !self.findSession.query.isEmpty {
        self.findSession.open(showReplace: false)
        self.findSession.step(backward ? -1 : 1)
      }
    }
    view.onUseSelectionForFind = { [weak self] in
      guard let self, let selected = self.view.selectedFindText() else { return }
      self.findSession.canReplace = self.view.isEditable
      self.findSession.open(initialQuery: selected, showReplace: false)
    }
  }

  func registerSearch(library: AppModel, isPaneActive: @escaping () -> Bool = { true }) {
    if let existing = routerID {
      HaruSearchRouter.shared.unregister(existing)
    }
    let reg = HaruSearchRouter.Registration(
      priority: 100,
      isActive: { [weak self] in
        guard let self, let window = self.view.window, window.isKeyWindow,
          !self.view.isHiddenOrHasHiddenAncestor
        else { return false }
        return isPaneActive()
      },
      openFind: { [weak self] initialQuery, showReplace in
        guard let self else { return false }
        self.findSession.canReplace = self.view.isEditable
        self.findSession.open(initialQuery: initialQuery, showReplace: showReplace)
        return true
      },
      stepMatch: { [weak self] backward in
        guard let self, self.findSession.isPresented || !self.findSession.query.isEmpty else { return false }
        if !self.findSession.isPresented {
          self.findSession.open(showReplace: false)
        }
        self.findSession.step(backward ? -1 : 1)
        return true
      },
      useSelectionForFind: { [weak self] in
        guard let self, let selected = self.view.selectedFindText() else { return false }
        self.findSession.canReplace = self.view.isEditable
        self.findSession.open(initialQuery: selected, showReplace: false)
        return true
      }
    )
    routerID = reg.id
    HaruSearchRouter.shared.register(reg)
  }

  func unregisterSearch() {
    findSession.close()
    if let id = routerID {
      HaruSearchRouter.shared.unregister(id)
      routerID = nil
    }
  }
  func remember(_ library: AppModel, _ row: Row) {
    guard !view.hasMarkedText() else { return }
    library.readingPositions[row.id] = (
      view.string.hashValue, view.selectedRange(),
      view.enclosingScrollView?.contentView.bounds.origin ?? .zero
    )
  }
  func revealBlock(_ library: AppModel, _ row: Row) {
    guard library.blockVisit?.record == row.id else { return }
    DispatchQueue.main.async { [weak view] in
      guard let view, !view.hasMarkedText(),
        let range = library.requestedBlock(row.id, in: view.string) else { return }
      view.jumpToHeading(range.location)
      view.setSelectedRange(range)
      view.scrollRangeToVisible(range)
    }
  }
  func revealSearchMatch(_ library: AppModel, _ row: Row) {
    guard library.searchMatchVisit?.record == row.id else { return }
    DispatchQueue.main.async { [weak view] in
      guard let view, !view.hasMarkedText(),
        let query = library.consumeSearchMatch(for: row.id), !query.isEmpty
      else { return }
      view.unfold()
      view.navigate(query, first: true)
    }
  }
  func restore(_ library: AppModel, _ row: Row) {
    library.readPosition[row.id] = { [weak view] in
      guard let view, !view.hasMarkedText() else { return nil }
      return (
        (
          view.string.hashValue, view.selectedRange(),
          view.enclosingScrollView?.contentView.bounds.origin ?? .zero
        ),
        view.window?.firstResponder === view
      )
    }
    if library.blockVisit?.record == row.id { revealBlock(library, row); return }
    if library.searchMatchVisit?.record == row.id { revealSearchMatch(library, row); return }
    let traveling = library.restoring == row.id
    if traveling {
      library.restoring = nil
      let focus = library.focusBody == row.id
      DispatchQueue.main.async { [weak view] in
        guard let view, !view.hasMarkedText() else { return }
        if focus {
          view.window?.makeFirstResponder(view)
        } else if view.window?.firstResponder === view {
          view.window?.makeFirstResponder(nil)
        }
      }
    }
    guard traveling || library.query.isEmpty, let saved = library.readingPositions[row.id],
      saved.hash == row.body.hashValue
    else { return }
    DispatchQueue.main.async { [weak view] in
      guard let view, view.string.hashValue == saved.hash, !view.hasMarkedText(),
        let scroll = view.enclosingScrollView
      else { return }
      view.setSelectedRange(saved.selection)
      scroll.contentView.scroll(to: saved.scroll)
      scroll.reflectScrolledClipView(scroll.contentView)
    }
  }
  func wireAttach(_ library: AppModel, _ row: Row) {
    view.attach = { [weak view, weak library, weak presenter] bytes, name in
      guard let library, let view, view.isEditable, !view.hasMarkedText() else { return }
      do {
        guard bytes.count <= TextCapture.fileLimit else { throw CocoaError(.fileReadTooLarge) }
        let record = try library.stagePendingAttachment(bytes, named: name, for: row.id)
        if let presenter {
          let embed = AttachmentFactory.makeEmbed(
            id: record.id, library: library, rowID: row.id, presenter: presenter,
            onSelect: { [weak view] in view?.selectEmbed(id: record.id) })
          view.insertEmbed(embed)
        }
      } catch { library.error = error.localizedDescription }
    }
    view.importEmbed = { [weak view, weak library, weak presenter] copied in
      guard let library, let view, let presenter, view.isEditable, !view.hasMarkedText(),
        let bytes = copied.data, bytes.count <= TextCapture.fileLimit
      else { return nil }
      do {
        let filename = copied.title.isEmpty ? "Attachment" : copied.title
        let fraction = abs(copied.displayFraction - 1) > 0.001
          ? min(1, max(0.1, copied.displayFraction)) : nil
        let record = try library.stagePendingAttachment(
          bytes, named: filename, for: row.id, displayFraction: fraction)
        return AttachmentFactory.makeEmbed(
          id: record.id, library: library, rowID: row.id, presenter: presenter,
          onSelect: { [weak view] in view?.selectEmbed(id: record.id) })
      } catch {
        library.error = error.localizedDescription
        return nil
      }
    }
  }
  func attachPickedFile(_ url: URL, library: AppModel, row: Row) {
    let access = url.startAccessingSecurityScopedResource()
    defer { if access { url.stopAccessingSecurityScopedResource() } }
    do {
      let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
      view.attach?(bytes, url.lastPathComponent)
    } catch { library.error = error.localizedDescription }
  }
  func wireParagraphLink(_ library: AppModel, _ row: Row) {
    // The owner retains the text view, which retains this callback.
    view.copyParagraphLink = { [weak self, weak library] in
      guard let library else { return }
      self?.copyBlock(library, row)
    }
  }
  func copyBlock(_ library: AppModel, _ row: Row) {
    guard row.revision > 0, !row.trashed, !view.hasMarkedText(),
      view.performEdit("linkBlock", label: UUID().uuidString.replacingOccurrences(of: "-", with: ""),
        copied: { anchor in
          let board = NSPasteboard.general
          board.clearContents()
          board.setString(row.referenceText + "#" + anchor, forType: .string)
        }) else {
      library.error = "Place the caret in one saved text paragraph and finish composing."
      return
    }
  }
}
  private struct WritingLineCommands: ViewModifier {
    let owner: EditorOwner
    let text: String
    private final class Hover {
      var y: CGFloat?
      var pending: DispatchWorkItem?
    }
    @SwiftUI.State private var hover = Hover()
    @SwiftUI.State private var center: CGFloat?
    private let gutter: CGFloat = 24

    func body(content: Content) -> some View {
      content
        .padding(.leading, gutter)
        .overlay(alignment: .topLeading) {
          if let center {
            Button {
              guard let line = line(at: center) else { return }
              let view = owner.view
              view.window?.makeFirstResponder(view)
              view.setSelectedRange(line.range)
              view.insertText("/", replacementRange: line.range)
            } label: {
              Image(systemName: "plus")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: gutter, height: 20)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Insert")
            .offset(y: max(0, center - 10))
          }
        }
        .onContinuousHover { phase in
          switch phase {
          case .active(let point): hover.y = point.y
          case .ended: hover.y = nil
          }
          updateHover()
        }
        .onDisappear {
          hover.y = nil
          updateHover()
        }
        .onChange(of: text) { updateHover() }
        .padding(.leading, -gutter)
    }

    // A stationary pointer receives hover events as the document scrolls.
    // AppKit insertion hit-testing forces another TextKit viewport layout.
    // Keep just the latest position and resolve it once scrolling settles.
    private func updateHover() {
      guard let y = hover.y else {
        hover.pending?.cancel()
        hover.pending = nil
        if center != nil { center = nil }
        return
      }
      let delay = owner.view.scrollSettleDelay
      if delay > 0 {
        if center != nil { center = nil }
        guard hover.pending == nil else { return }
        let work = DispatchWorkItem {
          hover.pending = nil
          updateHover()
        }
        hover.pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        return
      }
      let next = line(at: y)?.center
      if next != center { center = next }
    }

    // Hit-test in the scrolled document, including wrapped text and the final empty line.
    private func line(at y: CGFloat) -> (range: NSRange, center: CGFloat)? {
      let view = owner.view
      guard view.isEditable, !view.sourceMode, !view.hasMarkedText(),
        let window = view.window, let clip = view.enclosingScrollView?.contentView
      else { return nil }
      let point = view.convert(NSPoint(x: clip.bounds.minX + 1, y: clip.bounds.minY + y), from: clip)
      let index = view.characterIndexForInsertion(at: point)
      guard view.isEmptyLine(at: index) else { return nil }
      let range = NSRange(location: index, length: 0)
      let screen = view.firstRect(forCharacterRange: range, actualRange: nil)
      let rect = view.convert(window.convertFromScreen(screen), from: nil)
      guard rect.insetBy(dx: 0, dy: -4).minY <= point.y, point.y <= rect.maxY + 4 else { return nil }
      return (range, view.convert(rect, to: clip).midY - clip.bounds.minY)
    }

  }

#if TASKS
  struct TaskDetails: View {
    @ObservedObject var w: AppModel
    let row: Row
    @Binding var text: String
    let query: String
    @StateObject private var owner: EditorOwner

    init(
      w: AppModel,
      row: Row,
      text: Binding<String>,
      query: String,
      findSession: DocumentFindSession? = nil
    ) {
      self.w = w
      self.row = row
      self._text = text
      self.query = query
      self._owner = StateObject(wrappedValue: EditorOwner(findSession: findSession))
    }

    var body: some View {
      let current = w.item(row.id) ?? row
      let snapshot = DocumentSnapshot(
        body: current.body,
        runs: current.richRuns,
        embeds: current.embeds ?? [],
        revision: current.revision
      )
      VStack(alignment: .leading, spacing: 10) {
        HStack(alignment: .top, spacing: 8) {
          WritingView(
            view: owner.view, bodyText: $text, embeds: snapshot.embeds, snapshot: snapshot,
            focus: false,
            fitsContent: true, placeholder: "Add details…",
            query: w.filter.titleOnly ? "" : query,
            onTextDidChange: { text, rev in
              owner.findSession.documentDidChange(text: text, revision: rev)
            },
            onAttachFile: { owner.pickingFile = true },
            onRecordAudio: { owner.recordingAudio = true },
            onDraw: { owner.insertBoard() },
            library: w, record: row.id,
            presenter: owner.presenter)
            .focusedValue(\.writingEditor, owner.view)
            .modifier(WritingLineCommands(owner: owner, text: text))
          if !query.isEmpty && !w.filter.titleOnly {
            OccurrenceControls { owner.view.navigate(query, backward: $0) }
              .buttonStyle(.borderless)
          }
        }

        AttachmentShelf(library: w, row: row, defaultExpanded: row.hasAnyAttachments)
      }
      .onAppear {
        owner.wireAttach(w, row)
        owner.wireParagraphLink(w, row)
        owner.restore(w, row)
        owner.registerSearch(library: w) { [weak lib = w] in
          guard let lib else { return false }
          let root = (lib.sourceLibrary as? TaskList) ?? lib
          return root.activePane === lib
        }
      }
      .onChange(of: w.blockVisit) { owner.revealBlock(w, row) }
      .onChange(of: w.visitNumber) { if w.restoring == row.id { owner.restore(w, row) } }
      .onDisappear {
        owner.unregisterSearch()
        owner.remember(w, row)
      }
      .fileImporter(isPresented: $owner.pickingFile, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
        if case .success(let urls) = result {
          for url in urls { owner.attachPickedFile(url, library: w, row: row) }
        }
      }
      .sheet(isPresented: $owner.recordingAudio) {
        VStack(alignment: .leading, spacing: 12) {
          VoiceAttachment { data, transcript in
            try w.appendRecording(data, to: row.id, transcript: transcript)
            owner.recordingAudio = false
          }
          HStack {
            Spacer()
            HaruButton("Close") { owner.recordingAudio = false }
          }
        }
        .padding(20)
        .frame(minWidth: 320).haruTooltipHost()
      }
      .attachmentPresenter(owner.presenter, library: w, rowID: row.id)
    }
  }
#else
  struct Manuscript: View {
    @ObservedObject var w: AppModel
    let row: Row
    @StateObject private var owner = EditorOwner()
    @SwiftUI.State private var titleFocused = false
    var secondary = false
    var onFocus: (() -> Void)?
    var journal: Bool { w.kind == .journal }
    private var prompt: String {
      #if JOURNAL
        return Calendar.current.isDateInToday(row.date)
          ? "What stayed with you today?" : "What do you remember?"
      #else
        return "Start writing…"
      #endif
    }
    var body: some View {
      let current = w.item(row.id) ?? row
      let snapshot = DocumentSnapshot(
        body: current.body,
        runs: current.richRuns,
        embeds: current.embeds ?? [],
        revision: current.revision
      )
      VStack(alignment: .leading, spacing: 18) {
        #if NOTES
          TaskTitleField(text: w.binding(row, \.title), editing: $titleFocused,
            size: NSFont.preferredFont(forTextStyle: .largeTitle).pointSize, completed: false,
            placeholder: "Add title", accessibilityTitle: "Add title", bold: true,
            submit: { owner.view.window?.makeFirstResponder(owner.view) })
        #endif
        WritingView(
          view: owner.view, bodyText: w.binding(row, \.body), embeds: snapshot.embeds,
          snapshot: snapshot,
          focus: w.focusBody == row.id,
          journal: journal, placeholder: prompt,
          query: w.filter.titleOnly ? "" : w.query,
          onTextDidChange: { text, rev in
            owner.findSession.documentDidChange(text: text, revision: rev)
          },
          onAttachFile: { owner.pickingFile = true },
          onRecordAudio: { owner.recordingAudio = true },
          library: w, record: row.id,
          presenter: owner.presenter
        )
        .focusedValue(\.writingEditor, owner.view)
        .frame(maxHeight: .infinity)
        .modifier(WritingLineCommands(owner: owner, text: row.body))
        .overlay(alignment: .topTrailing) {
          if owner.findSession.isPresented {
            HaruDocumentFindBar(session: owner.findSession, tint: w.kind.tint)
              .padding(.top, 4)
              .padding(.trailing, 4)
              .transition(.opacity)
          }
        }
        if (!w.query.isEmpty && !w.filter.titleOnly) || !row.body.isEmpty {
          HStack(spacing: 12) {
            if !w.query.isEmpty && !w.filter.titleOnly {
              OccurrenceControls { owner.view.navigate(w.query, backward: $0) }
            }
            Spacer(minLength: 0)
            if !row.body.isEmpty, let stats = Writing.statistics(row.body) {
              Text(stats.words == 1 ? "1 word" : "\(stats.words) words")
                .font(.caption)
                .monospacedDigit()
                .haruTooltip(String(localized: "\(stats.characters) characters"))
            }
          }
          .frame(minHeight: 22)
          .foregroundStyle(.secondary)
          .buttonStyle(.plain)
        }
        AttachmentShelf(library: w, row: row) { att in
          let textView = owner.view
          let embed = AttachmentFactory.makeEmbed(
            id: att.id, library: w, rowID: row.id, presenter: owner.presenter,
            onSelect: { [weak textView] in textView?.selectEmbed(id: att.id) })
          textView.insertEmbed(embed)
        }
      }.disabled(row.trashed)
        .onChange(of: titleFocused) { if titleFocused { onFocus?() } }
        .onChange(of: owner.focused) { if owner.focused { onFocus?() } }
        .onChange(of: w.blockVisit) { owner.revealBlock(w, row) }
        .onChange(of: w.searchMatchVisit) { owner.revealSearchMatch(w, row) }
        .onChange(of: w.visitNumber) { if w.restoring == row.id { owner.restore(w, row) } }
        .onDisappear {
          owner.unregisterSearch()
          owner.remember(w, row)
        }
        .onAppear {
          owner.wireAttach(w, row)
          owner.wireParagraphLink(w, row)
          owner.restore(w, row)
          owner.registerSearch(library: w) { [weak view = owner.view, weak lib = w] in
            guard let view, let lib, let window = view.window else { return false }
            #if JOURNAL
              return true
            #else
              // In Notes, if the note list is visible and user is focused in the list/collection
              // (or collection search is already active), let ⌘F filter the note list.
              // When the editor or title has focus (or list is hidden), ⌘F opens Document Find.
              if lib.viewSearchActive && !owner.findSession.isPresented { return false }
              if !secondary && (lib.hiddenIndex || lib.focusMode) { return true }
              if let responder = window.firstResponder as? NSView {
                if responder === view || responder.isDescendant(of: view) { return true }
                if !secondary && responder is NSTextView { return true }
              }
              return !secondary && lib.splitID == nil && !lib.viewSearchActive
            #endif
          }
          if w.focusTitle == row.id {
            titleFocused = true
            w.focusTitle = nil
          }
          if w.focusBody == row.id { w.focusBody = nil }
        }
        .fileImporter(isPresented: $owner.pickingFile, allowedContentTypes: [.item]) { result in
          if case .success(let url) = result { owner.attachPickedFile(url, library: w, row: row) }
        }
        .sheet(isPresented: $owner.recordingAudio) {
          VStack(alignment: .leading, spacing: 12) {
            VoiceAttachment { data, transcript in
              try w.appendRecording(data, to: row.id, transcript: transcript)
              owner.recordingAudio = false
            }
            HStack {
              Spacer()
              HaruButton("Close") { owner.recordingAudio = false }
            }
          }
          .padding(20)
          .frame(minWidth: 320).haruTooltipHost()
        }
        .attachmentPresenter(owner.presenter, library: w, rowID: row.id)
    }
  }
#endif

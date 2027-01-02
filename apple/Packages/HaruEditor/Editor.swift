import AppKit
import Combine
import UniformTypeIdentifiers

struct DocumentSnapshot: Equatable {
  let body: String
  let runs: [RichRun]?
  let embeds: [DocumentEmbed]
  let revision: Int
}

class WritingView: WritingScrollView {
  let view: ListTextView
  private var bodyText: String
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
  private var scale: Double { UserDefaults.standard.object(forKey: "HaruEditorScale") as? Double ?? 1 }
  var draftRuns: [RichRun]?
  private var writingFont: NSFont {
    let baseSize = journal ? HaruDocumentTypography.journalBodySize : HaruDocumentTypography.bodySize
    return .systemFont(ofSize: ((baseSize * CGFloat(scale)) * 2).rounded() / 2)
  }
  private var resolvedSnapshot: DocumentSnapshot {
    if let current = view.projection.conflictRefresh, current.record == record {
      return DocumentSnapshot(body: current.body, runs: current.runs, embeds: current.embeds, revision: current.revision)
    }
    if documentChanged == nil, let record, let draft = library.pendingEditorDraft(for: record),
      let row = library.item(record) {
      return DocumentSnapshot(body: draft.body, runs: draft.runs, embeds: draft.embeds, revision: row.revision)
    }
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
  private let coordinator: Coordinator
  private var settings: AnyCancellable?
  private var previousScale: Double?
  private var scheduled = false
  var onMeasurementInvalidated: (() -> Void)?

  init(view: ListTextView, bodyText: String, embeds: [DocumentEmbed] = [], snapshot: DocumentSnapshot? = nil,
    focus: Bool = false, fitsContent: Bool = false, journal: Bool = false,
    placeholder: String = "", query: String = "", makeEmbed: ((String) -> HaruEmbedAttachment?)? = nil,
    documentChanged: ((String, [DocumentEmbed]) -> Void)? = nil,
    onTextDidChange: ((String, UInt64) -> Void)? = nil, onAttachFile: (() -> Void)? = nil,
    onRecordAudio: (() -> Void)? = nil, onDraw: (() -> Void)? = nil, draftRuns: [RichRun]? = nil,
    library: AppModel, record: UUID?, presenter: AttachmentPresenter<Row>
  ) {
    self.view = view
    self.bodyText = bodyText
    self.embeds = embeds
    self.snapshot = snapshot
    self.focus = focus
    self.fitsContent = fitsContent
    self.journal = journal
    self.placeholder = placeholder
    self.query = query
    self.makeEmbed = makeEmbed
    self.documentChanged = documentChanged
    self.onTextDidChange = onTextDidChange
    self.onAttachFile = onAttachFile
    self.onRecordAudio = onRecordAudio
    self.onDraw = onDraw
    self.draftRuns = draftRuns
    self.library = library
    self.record = record
    self.presenter = presenter
    coordinator = Coordinator(library: library, record: record)
    super.init(frame: .zero)
    previousScale = scale
    settings = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
      .receive(on: DispatchQueue.main).sink { [weak self] _ in
        guard let self, self.previousScale != self.scale else { return }
        self.previousScale = self.scale
        self.refresh()
        self.invalidateMeasurement()
      }
    configure()
    refresh()
  }
  required init?(coder: NSCoder) { nil }

  private func configure() {
    view.projection.bind(to: library, record: record)
    let scroll = self
    toolbarTint = library.kind.tint
    let suggestions = coordinator.suggestions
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
    suggestions.attachFileRequest = { [weak view, weak self] range in
      guard let view, let storage = view.textStorage, NSMaxRange(range) <= storage.length else { return }
      // Preserve the trigger token until insertion succeeds so canceling never deletes typed input.
      view.setSelectedRange(range)
      self?.onAttachFile?()
    }
    suggestions.recordAudioRequest = { [weak view, weak self] range in
      guard let view, let storage = view.textStorage, NSMaxRange(range) <= storage.length else { return }
      view.setSelectedRange(range)
      self?.onRecordAudio?()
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
    wireDocument()
    view.onMediaLayout = { [weak self] in self?.invalidateMeasurement() }
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = !fitsContent
    view.setAccessibilityLabel(record == nil ? "Description" : (journal ? "Journal entry" : "Body"))
    view.isRichText = true
    view.importsGraphics = false
    view.registerForDraggedTypes(view.registeredDraggedTypes + [.fileURL])
    if #available(macOS 15, *) { view.writingToolsBehavior = .none }
    view.allowsUndo = true
    view.usesFindBar = false
    view.usesFindPanel = false
    view.isIncrementalSearchingEnabled = false
    view.drawsBackground = false
    view.isAutomaticQuoteSubstitutionEnabled = false
    view.isAutomaticDashSubstitutionEnabled = false
    view.caretMarkers = Formatting.CaretMarkers(for: library.kind)
    view.syncTypography(base: writingFont)
    view.unifiedGutterEnabled = true
    view.movesHeadingSections = !fitsContent
    view.textColor = .labelColor
    view.insertionPointColor = .textInsertionPointColor
    view.textContainer?.lineFragmentPadding = 0
    view.textContainer?.widthTracksTextView = true
    view.isVerticallyResizable = !fitsContent
    view.autoresizingMask = fitsContent ? [.width, .height] : [.width]
    view.maxSize = NSSize(
      width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    let initialSnapshot = resolvedSnapshot
    view.resetDocumentRevisionTracking()
    view.loadRich(
      initialSnapshot.body, runs: initialSnapshot.runs, embeds: initialSnapshot.embeds,
      revision: record == nil ? nil : initialSnapshot.revision,
      durableRevision: record.map { library.durableRevision(for: $0) })
    view.baseFont = view.baseFont ?? view.font ?? HaruDocumentTypography.bodyFont()
    view.refreshFormatting()
    view.delegate = coordinator
    scroll.documentView = view
    if focus { DispatchQueue.main.async { [weak view] in if let view { view.window?.makeFirstResponder(view) } } }
  }

  private func invalidateMeasurement() {
    guard fitsContent, !scheduled else { return }
    scheduled = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.scheduled = false
      self.invalidateIntrinsicContentSize()
      self.superview?.needsLayout = true
      self.superview?.invalidateIntrinsicContentSize()
      self.onMeasurementInvalidated?()
    }
  }

  override var intrinsicContentSize: NSSize {
    guard let measured = measure(width: bounds.width) else { return super.intrinsicContentSize }
    return NSSize(width: NSView.noIntrinsicMetric, height: measured.height)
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

  func measure(width: CGFloat) -> CGSize? {
    guard fitsContent, width.isFinite, width > 0,
      let container = view.textContainer, let layout = view.textLayoutManager
    else { return nil }

    let trace = HaruEditorTrace.begin("WritingView.sizeThatFits")
    defer { trace.end() }
    HaruEditorTrace.count("sizeThatFits.calls")

    // Pure scrolling, hover and selection must not force a full-document measurement.
    let backingScale = window?.backingScaleFactor ?? 2
    let key = Coordinator.LayoutKey(
      widthInPixels: Int((width * backingScale).rounded()),
      fontHalfPoints: Int((writingFont.pointSize * 2).rounded())
    )
    let inset = view.textContainerInset
    let lineWidth = max(1, width - 2 * inset.width)
    // Cached measurements are keyed by width, but the shared TextContainer
    // still has to follow the latest viewport when revisiting an older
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
    let measured: HeightMeasurement
    if view.usesViewportSizing, let storage = view.textStorage {
      // Full layout on the editing stack makes TextKit update every later
      // paragraph on each insertion. Keep that work on a disposable stack.
      let system = NativeTextSystem()
      system.container.size = container.size
      system.container.lineFragmentPadding = container.lineFragmentPadding
      system.content.addTextLayoutManager(system.layout)
      system.layout.textContainer = system.container
      let backing = NSTextStorage(attributedString: storage)
      system.content.textStorage = backing
      measured = withExtendedLifetime((system, backing)) {
        Self.fullHeightMeasurement(layout: system.layout, textLength: textLength, inset: inset)
      }
    } else {
      measured = Self.fullHeightMeasurement(
        layout: layout, textLength: textLength, inset: inset)
    }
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
    // After a long seek TextKit's absolute Y is an estimate. The
    // measured fragments already include the extra insertion line.
    if textLength < ListTextView.viewportThreshold, NSMaxRange(newEdit) == textLength {
      raw = max(raw, finalCaretBottom(layout: layout, textLength: textLength) ?? 0)
    }
    return HeightMeasurement(
      height: max(28, ceil(raw + 2 * inset.height)), rawHeight: raw,
      fragments: fragments, textLength: textLength)
  }

  func update(bodyText: String, embeds: [DocumentEmbed] = [], draftRuns: [RichRun]? = nil) {
    self.bodyText = bodyText
    self.embeds = embeds
    self.draftRuns = draftRuns
    snapshot = nil
    refresh()
  }

  private func wireDocument() {
    coordinator.suggestions.configure(library, id: record)
    #if TASKS
      let commands = coordinator.suggestions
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
    coordinator.documentChanged = documentChanged.map { callback in
      { snapshot in callback(snapshot.body, snapshot.embeds) }
    }
    coordinator.onTextDidChange = { [weak self] text, generation in
      guard let self else { return }
      self.bodyText = text
      self.onTextDidChange?(text, generation)
      self.invalidateMeasurement()
    }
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
  }

  func refresh() {
    if view.hasMarkedText() || view.projection.session.composition.isComposing {
      view.projection.deferCompositionRefresh()
      return
    }
    wireDocument()
    // Field writes, another view's splice and a refused publication move the
    // shared session away from the row. Re-synchronize it before presenting
    // the row so the next edit publishes instead of repeating the conflict.
    if let record, let row = library.item(record),
      view.projection.compositionConflicted || !view.projection.session.isSynchronized(row)
    {
      view.projection.bind(to: library, record: record)
    }
    let writable = record.map { !library.isReadOnly($0) && library.item($0)?.trashed == false } ?? true
    view.isEditable = writable && view.projection.supportsEditing
    let snap = resolvedSnapshot
    let previousAcceptedRevision = view.acceptedRevision
    if let record,
      let failure = library.lastWriteFailure,
      failure.recordID == record,
      failure != coordinator.lastHandledWriteFailure,
      snap.revision == failure.durableRevision
    {
      coordinator.lastHandledWriteFailure = failure
      view.realignAfterWriteFailure(attemptedRevision: failure.attemptedRevision, durableRevision: failure.durableRevision)
    }
    if !view.isEditable { coordinator.suggestions.dismiss() }
    if !view.hasMarkedText(),
      view.baseFont != writingFont || (!view.richEditing && view.font != writingFont)
    {
      view.syncTypography(base: writingFont)
      view.refreshFormatting()
    }
    let previousRevision = view.documentRevision
    let accepted = view.loadRich(
      snap.body, runs: snap.runs, embeds: snap.embeds,
      revision: record == nil ? nil : snap.revision,
      durableRevision: record.map { library.durableRevision(for: $0) })
    view.reconcileSelection()
    if accepted && view.documentRevision != previousRevision {
      coordinator.suggestions.dismiss()
      invalidateMeasurement()
    }
    // Remote loads bypass textDidChange. Commands already validate the live
    // snapshot. Publish refreshed highlights after loading.
    if previousAcceptedRevision != view.acceptedRevision || previousRevision != view.documentRevision,
      let onTextDidChange
    {
      DispatchQueue.main.async { [weak view] in
        guard let view else { return }
        onTextDidChange(view.string, view.documentRevision)
      }
    }
    if coordinator.lastQuery != query && !view.hasMarkedText() {
      coordinator.lastQuery = query
      view.navigate(query, first: true)
    }
  }
  override func viewWillMove(toWindow next: NSWindow?) {
    if window != nil && next !== window {
      view.finishCompositionForHandoff()
      coordinator.suggestions.dismiss()
      view.linkPopover?.close()
    }
    super.viewWillMove(toWindow: next)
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
    weak var library: AppModel?
    var record: UUID?
    var lastHandledWriteFailure: AppModel.DocumentWriteFailure?
    init(library: AppModel? = nil, record: UUID? = nil) {
      self.library = library
      self.record = record
    }
    func textViewDidChangeSelection(_ notification: Notification) {
      guard let view = notification.object as? ListTextView,
        view.projection.session.composition.shouldReconcileSelection, view.window?.firstResponder === view
      else { return }
      view.reconcileSelection()
      view.updateMarkers(focused: true)
    }
    func textDidChange(_ notification: Notification) {
      if let view = notification.object as? ListTextView, !view.hasMarkedText(),
        let transaction = view.takePublication()
      {
        guard let storage = view.textStorage else { return }
        let snapshot = view.projection.publicationForSave(in: storage)
        let publishedBody = snapshot.body, currentEmbeds = snapshot.embeds, publishedRuns = snapshot.runs
        view.notePublishedDocument(
          body: publishedBody, runs: publishedRuns, embeds: currentEmbeds,
          generation: transaction.generation)
        if let documentChanged {
          documentChanged(snapshot)
        } else if let library, let record {
          if snapshot.save(to: library, record: record), let rev = library.item(record)?.revision {
            view.notePublishedRevision(rev, durableRevision: library.durableRevision(for: record))
          }
        }
        onTextDidChange?(publishedBody, transaction.generation)
      }
      suggestions.changed()
    }
  }
}

@MainActor final class EditorOwner: ObservableObject {
  @Published var focused = false
  @Published var recordingAudio = false
  #if TASKS
  func insertBoard() {
    guard let bytes = SketchBoard().png() else { NSSound.beep(); return }
    view.attach?(bytes, SketchBoard.filename)
  }
  #endif
  let view = NativeTextSystem.makeEditor()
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
    view.connectFindSession(findSession)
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
    view.attachBatch = { [weak view, weak library, weak presenter, id = row.id] files in
      guard let library, let view, let presenter, view.isEditable, !view.hasMarkedText(),
        view.projection.recordID == id, view.projection.supportsEditing else { return false }
      do {
        return try library.withPendingAttachments(files, for: id) { records in
          view.insertEmbeds(records.map { record in
            AttachmentFactory.makeEmbed(
              id: record.id, library: library, rowID: id, presenter: presenter,
              supplied: record, onSelect: { [weak view] in view?.selectEmbed(id: record.id) })
          })
        }
      } catch { library.error = error.localizedDescription; return false }
    }
    view.attach = { [weak view] bytes, name in _ = view?.attachBatch?([(bytes, name)]) }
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
  private var pendingPicker: HaruPasteContext?
  func pickFiles(_ library: AppModel, multiple: Bool) {
    guard let window = view.window, view.isEditable, !view.hasMarkedText(),
      let target = HaruPasteContext(projection: view.projection, generation: view.documentRevision,
        selection: view.selectedRange()) else { return }
    pendingPicker = target
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = multiple
    panel.beginSheetModal(for: window) { [weak self, weak library, weak window] response in
      guard let self, let library, let window,
        target.consume(&self.pendingPicker, projection: self.view.projection,
          generation: self.view.documentRevision, selection: self.view.selectedRange(),
          editable: self.view.isEditable && !self.view.hasMarkedText() && self.view.window === window),
        response == .OK, library.item(target.documentID)?.trashed == false else { return }
      do { self.view.attachFiles(try HaruClipboard.readFiles(panel.urls)) }
      catch { library.error = error.localizedDescription }
    }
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

/// Each mounted document owns its text system, history and find session. The
/// scroll view is fitted to the text in Tasks and owns scrolling elsewhere.
class DocumentPane: NSView {
  override var isFlipped: Bool { true }
  let owner: EditorOwner
  let writing: WritingView
  let w: AppModel
  private let id: UUID
  var recordID: UUID { id }
  private let shelf: NSView
  private let findBar = DocumentFindView()
  private let secondary: Bool
  private var subscriptions = Set<AnyCancellable>()
  private var lastVisit: Int
  private var lastBlock: AppModel.BlockVisit?
  private var lastMatch: AppModel.SearchMatchVisit?
  private var query: String
  private var scheduled = false
  private let previous = HaruTooltipNSButton(frame: .zero)
  private let next = HaruTooltipNSButton(frame: .zero)
  #if !TASKS
    private let words = HaruTooltipNSButton(frame: .zero)
    private let onFocus: () -> Void
    #if NOTES
      private let titleField: TaskTitleField
    #endif
  #endif

  init(w: AppModel, row: Row, secondary: Bool, query: String, findSession: DocumentFindSession?,
    focusTitle: (() -> Void)?, onFocus: @escaping () -> Void
  ) {
    self.w = w
    self.secondary = secondary
    id = row.id
    self.query = query
    lastVisit = w.visitNumber
    lastBlock = w.blockVisit
    lastMatch = w.searchMatchVisit
    let owner = EditorOwner(findSession: findSession)
    self.owner = owner
    let prompt: String
    var draw: (() -> Void)?
    #if TASKS
      prompt = "Add details…"
      draw = { [weak owner] in owner?.insertBoard() }
      if let focusTitle { owner.view.focusPrevious = { focusTitle(); return true } }
      shelf = AttachmentShelf(library: w, row: row, defaultExpanded: row.hasAnyAttachments)
    #else
      self.onFocus = onFocus
      #if JOURNAL
        prompt = Calendar.current.isDateInToday(row.date) ? "What stayed with you today?" : "What do you remember?"
      #else
        prompt = "Start writing…"
        titleField = TaskTitleField(value: row.title, placeholder: "Add title",
          size: NSFont.preferredFont(forTextStyle: .largeTitle).pointSize, bold: true, label: "Add title") { [weak w] title in
            w?.update(row.id) { $0.title = title }
          }
        titleField.submit = { [weak owner] in if let view = owner?.view { view.window?.makeFirstResponder(view) } }
      #endif
      shelf = AttachmentShelf(library: w, row: row, defaultExpanded: false, onEmbed: { [weak owner, weak w] file in
        guard let owner, let w, owner.view.isEditable else { return }
        let view = owner.view
        let embed = AttachmentFactory.makeEmbed(id: file.id, library: w, rowID: row.id, presenter: owner.presenter,
          onSelect: { [weak view] in view?.selectEmbed(id: file.id) })
        view.insertEmbed(embed)
      })
    #endif
    writing = WritingView(view: owner.view, bodyText: row.body, fitsContent: w.kind == .tasks,
      journal: w.kind == .journal, placeholder: prompt, query: w.filter.titleOnly ? "" : query,
      onTextDidChange: { [weak owner] text, revision in
        owner?.findSession.documentDidChange(text: text, revision: revision)
      }, onAttachFile: { [weak owner, weak w] in
        if let w { owner?.pickFiles(w, multiple: w.kind == .tasks) }
      }, onRecordAudio: { [weak owner] in owner?.recordingAudio = true }, onDraw: draw,
      library: w, record: row.id, presenter: owner.presenter)
    super.init(frame: .zero)
    writing.onMeasurementInvalidated = { [weak self] in self?.preferredHeightNeedsUpdate() }
    addSubview(writing)
    addSubview(shelf)
    addSubview(findBar)
    findBar.isHidden = true
    for button in [previous, next] {
      let backwards = button === previous
      let label = backwards ? "Previous match" : "Next match"
      button.image = NSImage(systemSymbolName: backwards ? "chevron.up" : "chevron.down", accessibilityDescription: label)
      button.haruTip = HaruTooltipContent(title: label)
      button.target = self
      button.action = #selector(occurrence(_:))
      addSubview(button)
    }
    #if !TASKS
      words.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
      words.contentTintColor = HaruColors.textSecondary
      words.alignment = .right
      addSubview(words)
      owner.$focused.filter { $0 }.sink { _ in onFocus() }.store(in: &subscriptions)
      #if NOTES
        addSubview(titleField)
        NotificationCenter.default.publisher(for: NSControl.textDidBeginEditingNotification, object: titleField.field)
          .sink { _ in onFocus() }.store(in: &subscriptions)
      #endif
    #endif
    w.objectWillChange.sink { [weak self] _ in self?.schedule() }.store(in: &subscriptions)
    owner.findSession.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
      self?.updateFind()
    }.store(in: &subscriptions)
    owner.$recordingAudio.removeDuplicates().filter { $0 }.receive(on: DispatchQueue.main)
      .sink { [weak self] _ in self?.record() }.store(in: &subscriptions)
    owner.wireAttach(w, row)
    owner.wireParagraphLink(w, row)
    owner.presenter.install(in: self, library: w, rowID: row.id)
    refresh()
  }
  required init?(coder: NSCoder) { nil }

  override func viewWillMove(toWindow next: NSWindow?) {
    if window != nil && next !== window {
      owner.view.finishCompositionForHandoff()
      owner.unregisterSearch()
      if let row = w.item(id) { owner.remember(w, row) }
    }
    super.viewWillMove(toWindow: next)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard window != nil, let row = w.item(id) else { return }
    owner.restore(w, row)
    owner.registerSearch(library: w) { [weak self] in
      guard let self else { return false }
      #if TASKS
        return ((self.w.sourceLibrary as? TaskList) ?? self.w).activePane === self.w
      #elseif JOURNAL
        return true
      #else
        if self.w.viewSearchActive && !self.owner.findSession.isPresented { return false }
        if !self.secondary && (self.w.hiddenIndex || self.w.focusMode) { return true }
        if let responder = self.window?.firstResponder as? NSView {
          if responder.isDescendant(of: self) || responder === self.owner.view { return true }
          if self.titleField.field.currentEditor() === responder { return true }
          if !self.secondary && responder is NSTextView { return true }
        }
        return !self.secondary && self.w.splitID == nil && !self.w.viewSearchActive
      #endif
    }
    schedule()
  }

  private func schedule() {
    guard !scheduled else { return }
    scheduled = true
    DispatchQueue.main.async { [weak self] in
      self?.scheduled = false
      self?.refresh()
    }
  }

  func refresh() {
    guard let row = w.item(id) else { owner.view.isEditable = false; return }
    #if !TASKS
      query = w.query
    #endif
    writing.query = w.filter.titleOnly ? "" : query
    writing.refresh()
    previous.isHidden = writing.query.isEmpty
    next.isHidden = previous.isHidden
    #if !TASKS
      #if NOTES
        titleField.field.isEditable = owner.view.isEditable
        if titleField.field.currentEditor() == nil && titleField.field.stringValue != row.title {
          titleField.field.stringValue = row.title
        }
        if let window, w.focusTitle == id && !secondary {
          window.makeFirstResponder(titleField.field)
          w.focusTitle = nil
        }
      #else
        owner.view.placeholder = Calendar.current.isDateInToday(row.date) ? "What stayed with you today?" : "What do you remember?"
      #endif
      if let window, w.focusBody == id && !secondary {
        window.makeFirstResponder(owner.view)
        w.focusBody = nil
      }
      if !row.body.isEmpty, let stats = Writing.statistics(row.body) {
        words.title = stats.words == 1 ? "1 word" : "\(stats.words) words"
        words.haruTip = HaruTooltipContent(title: "\(stats.characters) characters")
        words.isHidden = false
      } else { words.isHidden = true }
    #endif
    if lastBlock != w.blockVisit { lastBlock = w.blockVisit; owner.revealBlock(w, row) }
    if lastMatch != w.searchMatchVisit { lastMatch = w.searchMatchVisit; owner.revealSearchMatch(w, row) }
    if lastVisit != w.visitNumber {
      lastVisit = w.visitNumber
      if w.restoring == id { owner.restore(w, row) }
    }
    updateFind()
    needsLayout = true
    invalidateIntrinsicContentSize()
    preferredHeightNeedsUpdate()
  }

  private func updateFind() {
    findBar.isHidden = !owner.findSession.isPresented
    if !findBar.isHidden { findBar.update(owner.findSession, tint: w.kind.tint) }
    needsLayout = true
  }
  @objc private func occurrence(_ sender: NSButton) {
    owner.view.navigate(writing.query, backward: sender === previous)
  }
  // MARK: Advanced writing commands

  var templates: [CollectionRecord] { w.catalog.groups(.template) }
  var canModifyDocument: Bool { !owner.view.hasMarkedText() && !owner.view.sourceMode }

  func applyTemplate(_ template: CollectionRecord) {
    guard !template.body.isEmpty, canModifyDocument, owner.view.isEditable else { return }
    owner.view.performEdit("template", label: template.body)
  }

  func manageTemplates() { w.managing = .template }

  func copyParagraphLink() { owner.view.copyParagraphLink?() }
  var canCopyParagraphLink: Bool { owner.view.copyParagraphLink != nil && !owner.view.hasMarkedText() }

  func embedItem(_ kind: Kind) {
    guard owner.view.isEditable, !owner.view.hasMarkedText(), !owner.view.sourceMode else { return }
    let range = owner.view.selectedRange()
    let text = owner.view.string as NSString
    let selected = range.length > 0 && NSMaxRange(range) <= text.length
      ? text.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines) : ""
    owner.view.presentEmbedPicker(
      kind: kind, source: EntityRef(domain: w.kind, id: recordID),
      replacing: range, initialQuery: String(selected.prefix(180)))
  }

  #if NOTES
    var canExtractSelection: Bool {
      let range = owner.view.selectedRange()
      guard let row = w.item(recordID), row.revision > 0, !row.trashed,
        !w.hasDrafts, owner.view.isEditable, !owner.view.hasMarkedText(),
        !owner.view.sourceMode, range.length > 0
      else { return false }
      let text = owner.view.string as NSString
      return range.location >= 0 && NSMaxRange(range) <= text.length
        && !text.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func extractSelection() {
      guard canExtractSelection, let row = w.item(recordID) else { return }
      w.extract(row, selection: owner.view.selectedRange())
    }
  #endif

  var canConvertSelectionToUnicodeMath: Bool {
    let range = owner.view.selectedRange()
    guard range.length > 0, !owner.view.hasMarkedText(), !owner.view.sourceMode,
      owner.view.isEditable
    else { return false }
    return NSMaxRange(range) <= (owner.view.string as NSString).length
  }

  func convertSelectionToUnicodeMath() {
    guard canConvertSelectionToUnicodeMath else { return }
    owner.view.window?.makeFirstResponder(owner.view)
    owner.view.performEdit("notation")
  }

  func insertDisplayEquation() {
    guard canModifyDocument, owner.view.isEditable else { return }
    owner.view.window?.makeFirstResponder(owner.view)
    owner.view.performEdit("formula")
  }

  func insertFootnote() {
    guard canModifyDocument, owner.view.isEditable else { return }
    owner.view.window?.makeFirstResponder(owner.view)
    owner.view.performEdit("footnote")
  }

  func insertTable() {
    guard canModifyDocument, owner.view.isEditable else { return }
    owner.view.window?.makeFirstResponder(owner.view)
    owner.view.applyStyle(WritingAction.table)
  }

  var canEditTable: Bool {
    guard canModifyDocument, owner.view.isEditable, let storage = owner.view.textStorage else { return false }
    let text = storage.string as NSString
    let selection = owner.view.selectedRange()
    guard selection.location >= 0, selection.location <= text.length, text.length > 0 else { return false }
    let probe = selection.location < text.length ? selection.location : text.length - 1
    let line = text.lineRange(for: NSRange(location: probe, length: 0))
    return line.length > 0 && text.character(at: line.location) == 0xfffc
      && HaruTablePayload.table(
        in: storage.attribute(RichRun.key("payload"), at: line.location, effectiveRange: nil)) != nil
  }

  func insertTableRow() {
    guard canModifyDocument, owner.view.isEditable else { return }
    owner.view.window?.makeFirstResponder(owner.view)
    owner.view.performEdit("row")
  }

  func insertTableColumn() {
    guard canModifyDocument, owner.view.isEditable else { return }
    owner.view.window?.makeFirstResponder(owner.view)
    owner.view.performEdit("column")
  }

  var isMarkdownSource: Bool { owner.view.sourceMode }
  func toggleMarkdownSource() {
    guard !owner.view.hasMarkedText() else { return }
    owner.view.sourceMode.toggle()
  }

  var canPastePlainText: Bool {
    owner.view.isEditable && !owner.view.hasMarkedText()
      && NSPasteboard.general.string(forType: .string) != nil
  }

  func pastePlainText() {
    guard canPastePlainText else { return }
    owner.view.window?.makeFirstResponder(owner.view)
    owner.view.pasteAsPlainText(nil)
  }

  func foldOrUnfoldSection() {
    guard canModifyDocument else { return }
    owner.view.window?.makeFirstResponder(owner.view)
    owner.view.toggleFoldAtCaret()
  }

  var canFoldOrUnfoldSection: Bool {
    canModifyDocument && owner.view.isEditable
  }

  var hasFoldedSections: Bool { !owner.view.folds.isEmpty }
  func expandAllSections() {
    guard owner.view.hasFolds else { return }
    owner.view.unfold()
  }

  var outlineHeadings: [Storage.Heading] { Storage.outline(owner.view.string) }
  func jumpToOutlineHeading(_ offset: Int) { owner.view.jumpToHeading(offset) }

  private func record() {
    guard let window, window.attachedSheet == nil else { owner.recordingAudio = false; return }
    let controller = VoiceAttachment(onSave: { [weak self] bytes, transcript in
      guard let self else { return }
      try self.w.appendRecording(bytes, to: self.id, transcript: transcript)
      self.owner.recordingAudio = false
    })
    let panel = NSWindow(contentViewController: controller)
    panel.isReleasedWhenClosed = false
    installHaruTooltips(in: panel)
    window.beginSheet(panel) { [weak self] _ in self?.owner.recordingAudio = false }
  }
  private var shelfHeight: CGFloat { max(0, shelf.intrinsicContentSize.height) }
  private var navigationWidth: CGFloat { previous.isHidden ? 0 : 60 }
  private var lastPreferredWidth: CGFloat?
  private var measuredPreferredHeight: CGFloat?

  /// Width-dependent height of the editor and its attachment shelf. Uses the
  /// existing TextKit measurement cache in `WritingView.measure(width:)`.
  func preferredHeight(for width: CGFloat) -> CGFloat {
    let available = width.isFinite && width > 0 ? width : max(1, bounds.width)
    lastPreferredWidth = available
    let height = computePreferredHeight(for: available)
    measuredPreferredHeight = height
    return height
  }

  /// Called after a coalesced text/layout invalidation. Only notify when the
  /// measured height actually changes; hover, selection and scrolling never
  /// invalidate this measurement.
  private func preferredHeightNeedsUpdate() {
    guard window != nil, onPreferredSizeChanged != nil else { return }
    let width = lastPreferredWidth ?? bounds.width
    guard width.isFinite, width > 0 else { return }
    let height = computePreferredHeight(for: width)
    guard let measuredPreferredHeight else {
      self.measuredPreferredHeight = height
      return
    }
    guard height != measuredPreferredHeight else { return }
    self.measuredPreferredHeight = height
    onPreferredSizeChanged?()
  }

  private func computePreferredHeight(for width: CGFloat) -> CGFloat {
    let writingWidth = max(1, width - navigationWidth)
    let writingHeight = writing.measure(width: writingWidth)?.height ?? 28
    let attachmentsHeight = shelfHeight > 0 ? 10 + shelfHeight : 0
    return ceil(writingHeight + attachmentsHeight)
  }

  var onPreferredSizeChanged: (() -> Void)?

  override var intrinsicContentSize: NSSize {
    #if TASKS
    return NSSize(width: NSView.noIntrinsicMetric,
      height: preferredHeight(for: max(1, bounds.width)))
    #else
    return super.intrinsicContentSize
    #endif
  }

  override func layout() {
    super.layout()
    let width = bounds.width
    let height = bounds.height
    let shelfHeight = self.shelfHeight
    shelf.frame = CGRect(x: 0, y: height - shelfHeight, width: width, height: shelfHeight)
    #if TASKS
      let leading = max(0, width - (previous.isHidden ? 0 : 60))
      previous.frame = CGRect(x: leading + 8, y: 0, width: 24, height: 24)
      next.frame = previous.frame.offsetBy(dx: 26, dy: 0)
      writing.frame = CGRect(x: 0, y: 0, width: leading, height: max(0, height - (shelfHeight > 0 ? shelfHeight + 10 : 0)))
    #else
      var y: CGFloat = 0
      #if NOTES
        let titleHeight = max(30, titleField.intrinsicContentSize.height)
        titleField.frame = CGRect(x: 0, y: 0, width: width, height: titleHeight)
        y += titleHeight + 18
      #endif
      var end = height - (shelfHeight > 0 ? shelfHeight + 18 : 0)
      if !previous.isHidden || !words.isHidden {
        previous.frame = CGRect(x: 0, y: end - 22, width: 24, height: 22)
        next.frame = previous.frame.offsetBy(dx: 26, dy: 0)
        words.frame = CGRect(x: width - 116, y: end - 22, width: 116, height: 22)
        end -= 40
      }
      writing.frame = CGRect(x: 0, y: y, width: width, height: max(0, end - y))
    #endif
    if !findBar.isHidden {
      let size = findBar.measure(max(1, min(320, width - 8)))
      findBar.frame = CGRect(origin: CGPoint(x: width - size.width - 4, y: writing.frame.minY + 4), size: size)
    }
  }
}

#if TASKS
final class TaskDetails: DocumentPane {
  init(w: TaskList, row: Todo, query: String = "", focusTitle: @escaping () -> Void,
    findSession: DocumentFindSession? = nil
  ) {
    super.init(w: w, row: row, secondary: false, query: query, findSession: findSession, focusTitle: focusTitle, onFocus: {})
  }
  required init?(coder: NSCoder) { nil }
}
#else
final class Manuscript: DocumentPane {
  init(w: AppModel, row: Row, secondary: Bool = false, onFocus: @escaping () -> Void = {}) {
    super.init(w: w, row: row, secondary: secondary, query: w.query, findSession: nil, focusTitle: nil, onFocus: onFocus)
  }
  required init?(coder: NSCoder) { nil }
}
#endif

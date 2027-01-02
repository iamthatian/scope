#if TASKS
import Combine
#if os(macOS)
import AppKit
#else
import UIKit
#endif

  enum SubtaskOrdering: String, CaseIterable, Codable {
    case manual
    case priority
    case dueDate
    case title
    case modified

    var title: String {
      switch self {
      case .manual: String(localized: "Manual")
      case .priority: String(localized: "Priority")
      case .dueDate: String(localized: "Due date")
      case .title: String(localized: "Title")
      case .modified: String(localized: "Modified")
      }
    }
  }

  enum SubtaskCompletedVisibility: String, CaseIterable, Codable {
    case showAll
    case hideCompleted
    case incompleteFirst

    var title: String {
      switch self {
      case .showAll: String(localized: "Show all")
      case .hideCompleted: String(localized: "Hide completed")
      case .incompleteFirst: String(localized: "Incomplete first")
      }
    }
  }

  struct SubtaskDisplayPreferences: Codable, Equatable {
    static let storageKey = "haru.tasks.subtaskDisplayPreferences"

    static let configurableKeys: [TaskPropertyKey] = [
      .priority, .identifier, .labels, .date, .estimate, .project, .blocked, .subtasks,
    ]

    var ordering: SubtaskOrdering = .manual
    var completed: SubtaskCompletedVisibility = .showAll
    var nested: Bool = true
    var visiblePropertyRawValues: [String] = [
      TaskPropertyKey.priority.rawValue,
      TaskPropertyKey.date.rawValue,
      TaskPropertyKey.subtasks.rawValue,
    ]

    var visibleProperties: Set<TaskPropertyKey> {
      get {
        TaskPropertyKey.migrated(Set(visiblePropertyRawValues))
      }
      set { visiblePropertyRawValues = newValue.map(\.rawValue).sorted() }
    }

    static func load() -> SubtaskDisplayPreferences {
      guard let data = UserDefaults.standard.data(forKey: storageKey),
        let decoded = try? JSONDecoder().decode(SubtaskDisplayPreferences.self, from: data)
      else {
        return SubtaskDisplayPreferences()
      }
      return decoded
    }

    func save() {
      if let data = try? JSONEncoder().encode(self) {
        UserDefaults.standard.set(data, forKey: Self.storageKey)
      }
    }

    static func propertyTitle(_ key: TaskPropertyKey) -> String {
      key == .identifier ? String(localized: "ID") : key.title
    }
  }

  // MARK: - Indexed Subtask Projection

  struct SubtaskDisplayNode: Identifiable {
    let task: Todo
    let depth: Int
    let directDone: Int
    let directTotal: Int
    let isExpanded: Bool
    var id: UUID { task.id }
    var hasChildren: Bool { directTotal > 0 }
  }

  private struct SubtaskDirectCounts {
    var done = 0
    var total = 0
  }

  /// Parent-to-children index and sorted visible tree. Rebuilt only when the
  /// library content or the visible projection roots change, not on unrelated
  /// selection, hover, editing, or layout refreshes.
  @MainActor private final class SubtaskProjection {
    private struct DisplayKey: Equatable {
      let revision: UUID
      let roots: Set<UUID>?
      let parentID: UUID
      let ordering: SubtaskOrdering
      let completed: SubtaskCompletedVisibility
      let nested: Bool
      let expanded: Set<UUID>
    }

    private var indexedRevision: UUID?
    private var indexedRoots: Set<UUID>?
    private var childrenByParent: [String: [Todo]] = [:]
    private var directCounts: [String: SubtaskDirectCounts] = [:]
    private var displayKey: DisplayKey?
    private var cachedNodes: [SubtaskDisplayNode] = []
    private(set) var generation = 0

    func nodes(
      w: TaskList,
      parentID: UUID,
      prefs: SubtaskDisplayPreferences,
      expanded: Set<UUID>,
      maxNestedDepth: Int
    ) -> [SubtaskDisplayNode] {
      let revision = w.libraryRevision
      let roots = w.plan.projectionRoots
      if indexedRevision != revision || indexedRoots != roots {
        rebuildIndex(w: w, revision: revision, roots: roots)
      }
      let key = DisplayKey(revision: revision, roots: roots, parentID: parentID,
        ordering: prefs.ordering, completed: prefs.completed, nested: prefs.nested, expanded: expanded)
      if displayKey != key {
        displayKey = key
        cachedNodes = buildNodes(parentID: parentID, ordering: prefs.ordering,
          completed: prefs.completed, nested: prefs.nested, expanded: expanded,
          maxNestedDepth: maxNestedDepth)
        generation &+= 1
      }
      return cachedNodes
    }

    private func rebuildIndex(w: TaskList, revision: UUID, roots: Set<UUID>?) {
      var grouped = [String: [Todo]]()
      var counts = [String: SubtaskDirectCounts]()
      for task in w.items where !task.trashed {
        guard let parentID = w.displayedParentID(of: task) else { continue }
        grouped[parentID, default: []].append(task)
        var entry = counts[parentID] ?? SubtaskDirectCounts()
        entry.total += 1
        if task.completed != nil { entry.done += 1 }
        counts[parentID] = entry
      }
      childrenByParent = grouped
      directCounts = counts
      indexedRevision = revision
      indexedRoots = roots
      displayKey = nil
    }

    private func sortSiblings(_ tasks: [Todo], ordering: SubtaskOrdering,
      completed: SubtaskCompletedVisibility) -> [Todo] {
      let baseSorted: [Todo] = switch ordering {
      case .manual:
        tasks.sorted { ($0.position ?? Int.max, $0.name) < ($1.position ?? Int.max, $1.name) }
      case .priority:
        tasks.sorted {
          let p0 = $0.priority ?? 0
          let p1 = $1.priority ?? 0
          if p0 != p1 { return p0 > p1 }
          return ($0.position ?? Int.max, $0.name) < ($1.position ?? Int.max, $1.name)
        }
      case .dueDate:
        tasks.sorted {
          switch ($0.date, $1.date) {
          case let (d0?, d1?):
            if d0 != d1 { return d0 < d1 }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
          case (_?, nil): return true
          case (nil, _?): return false
          case (nil, nil): return ($0.position ?? Int.max, $0.name) < ($1.position ?? Int.max, $1.name)
          }
        }
      case .title:
        tasks.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
      case .modified:
        tasks.sorted { $0.modified > $1.modified }
      }

      switch completed {
      case .showAll:
        return baseSorted
      case .hideCompleted:
        return baseSorted.filter { $0.completed == nil && $0.canceled == nil }
      case .incompleteFirst:
        let openTasks = baseSorted.filter { $0.completed == nil && $0.canceled == nil }
        let closedTasks = baseSorted.filter { $0.completed != nil || $0.canceled != nil }
        return openTasks + closedTasks
      }
    }

    private func buildNodes(
      parentID: UUID,
      ordering: SubtaskOrdering,
      completed: SubtaskCompletedVisibility,
      nested: Bool,
      expanded: Set<UUID>,
      maxNestedDepth: Int
    ) -> [SubtaskDisplayNode] {
      var result: [SubtaskDisplayNode] = []
      var visited = Set<UUID>([parentID])
      func appendChildren(of parent: UUID, depth: Int) {
        let raw = childrenByParent[parent.uuidString] ?? []
        for child in sortSiblings(raw, ordering: ordering, completed: completed) {
          guard visited.insert(child.id).inserted else { continue }
          let counts = directCounts[child.id.uuidString] ?? SubtaskDirectCounts()
          let isExpanded = nested && depth < maxNestedDepth && expanded.contains(child.id)
          result.append(SubtaskDisplayNode(
            task: child,
            depth: depth,
            directDone: counts.done,
            directTotal: counts.total,
            isExpanded: isExpanded
          ))
          if isExpanded { appendChildren(of: child.id, depth: depth + 1) }
        }
      }
      appendChildren(of: parentID, depth: 0)
      return result
    }
  }

  // MARK: - Section State

  @MainActor private final class SubtaskSectionController {
    let w: TaskList
    let id: UUID
    private var snapshot: Todo
    var prefs: SubtaskDisplayPreferences
    var expandedSubtasks = Set<UUID>()
    var quickAddActive = false
    var quickAddTargetParentID: UUID?
    var quickAddText = ""
    var quickAddFocusNonce = 0
    var pendingMultilineTitles: [String] = []
    let maxNestedDepth = 2
    var onStateChange: (() -> Void)?

    private let projection = SubtaskProjection()
    private(set) var nodes: [SubtaskDisplayNode] = []
    private var lastVisibleIDs: Set<UUID>?

    init(w: TaskList, row: Todo) {
      self.w = w
      self.id = row.id
      self.snapshot = row
      self.prefs = SubtaskDisplayPreferences.load()
    }

    var nodesGeneration: Int { projection.generation }
    var parent: Todo { w.item(id) ?? snapshot }
    var canAddToParent: Bool {
      let current = parent
      return !current.trashed && w.canAddSubtask(to: current.id)
    }
    var activeQuickAddParent: Todo {
      if let targetID = quickAddTargetParentID, let target = w.item(targetID), !target.trashed {
        return target
      }
      return parent
    }
    var inlineComposerActive: Bool {
      w.inlineSubtaskComposer.isActive(for: id, surface: .detail) && w.canAddSubtask(to: id)
    }
    var quickAddDepth: Int {
      let targetID = activeQuickAddParent.id
      guard targetID != id, let node = nodes.first(where: { $0.task.id == targetID }) else {
        return 0
      }
      return max(0, node.depth + 1)
    }
    var quickAddNestedParentTitle: String? {
      let targetID = activeQuickAddParent.id
      guard targetID != id else { return nil }
      return activeQuickAddParent.name
    }

    @discardableResult
    func reload() -> Bool {
      nodes = projection.nodes(w: w, parentID: id, prefs: prefs,
        expanded: expandedSubtasks, maxNestedDepth: maxNestedDepth)
      let ids = Set(nodes.map(\.task.id))
      let changed = ids != lastVisibleIDs
      if let previous = lastVisibleIDs, previous != ids {
        lastVisibleIDs = ids
        if w.selecting { w.reconcileSelection(visibleIDs: ids) }
      } else {
        lastVisibleIDs = ids
      }
      return changed
    }

    func updatePreferences(_ change: (inout SubtaskDisplayPreferences) -> Void) {
      change(&prefs)
      prefs.save()
      reload()
      onStateChange?()
    }

    func toggleExpanded(_ taskID: UUID) {
      if !expandedSubtasks.insert(taskID).inserted { expandedSubtasks.remove(taskID) }
      reload()
      onStateChange?()
    }

    func expand(_ taskID: UUID) {
      guard expandedSubtasks.insert(taskID).inserted else { return }
      reload()
      onStateChange?()
    }

    func toggleSelection(for task: Todo) {
      w.toggleSelection(task.id, in: nodes.map(\.task))
      onStateChange?()
    }

    func startQuickAdd(for parentID: UUID) {
      guard w.canAddSubtask(to: parentID) else { return }
      quickAddTargetParentID = parentID
      quickAddActive = true
      pendingMultilineTitles = []
      quickAddFocusNonce &+= 1
      onStateChange?()
    }

    func setQuickAddTarget(_ parentID: UUID?) {
      quickAddTargetParentID = parentID
      onStateChange?()
    }

    @discardableResult
    func commitQuickAdd(keepOpen: Bool, overrides: TaskCreationContext? = nil) -> Bool {
      let target = activeQuickAddParent
      guard w.canAddSubtask(to: target.id) else { return false }
      let trimmed = quickAddText.trimmingCharacters(in: .whitespacesAndNewlines)
      if trimmed.isEmpty {
        if !keepOpen { cancelQuickAdd() }
        return false
      }
      let created: Bool
      if var context = overrides {
        context.origin = .subtask
        context.parentId = target.id.uuidString
        context.projectId = context.projectId ?? target.collectionID
        created = w.createInlineTask(trimmed, context: context)
      } else {
        created = w.createQuickSubtasks(titles: [trimmed], parent: target)
      }
      guard created else { return false }
      quickAddText = ""
      pendingMultilineTitles = []
      if keepOpen {
        quickAddFocusNonce &+= 1
      } else {
        quickAddActive = false
        quickAddTargetParentID = nil
      }
      onStateChange?()
      return true
    }

    func cancelQuickAdd() {
      quickAddActive = false
      quickAddText = ""
      quickAddTargetParentID = nil
      pendingMultilineTitles = []
      onStateChange?()
    }

    func expandQuickAddToFullComposer() {
      let draftTitle = quickAddText.trimmingCharacters(in: .whitespacesAndNewlines)
      let target = activeQuickAddParent
      quickAddActive = false
      quickAddText = ""
      quickAddTargetParentID = nil
      pendingMultilineTitles = []
      w.openInlineSubtaskComposer(
        for: target,
        surface: .detail,
        initialTitle: draftTitle.isEmpty ? nil : draftTitle
      )
      onStateChange?()
    }

    func createPendingMultilineSubtasks() {
      let titles = pendingMultilineTitles
      pendingMultilineTitles = []
      quickAddText = ""
      guard !titles.isEmpty else { return }
      let target = activeQuickAddParent
      _ = w.createQuickSubtasks(titles: titles, parent: target)
      quickAddFocusNonce &+= 1
      onStateChange?()
    }

    func keepPendingMultilineAsOne() {
      let titles = pendingMultilineTitles
      pendingMultilineTitles = []
      quickAddText = titles.joined(separator: " ")
      quickAddFocusNonce &+= 1
      onStateChange?()
    }

    func cleanupOnDisappear() {
      if quickAddActive { quickAddText = "" }
      if w.selecting && w.selected != id { w.endSelection() }
      if w.inlineSubtaskComposer.isActive(for: id, surface: .detail) {
        w.inlineSubtaskComposer.dismiss()
      }
    }
  }

  // MARK: - Shared Row Geometry

  enum SubtaskRowGeometry {
    static var minHeight: CGFloat { HaruMetrics.TaskDetail.subtaskRowHeight }
    static var indent: CGFloat { HaruMetrics.TaskDetail.subtaskIndent }
    static var accessoryWidth: CGFloat { HaruMetrics.TaskDetail.subtaskAccessoryWidth }
    static var accessoryGap: CGFloat { HaruMetrics.TaskDetail.subtaskAccessoryGap }
    static var titleX: CGFloat { accessoryWidth + accessoryGap }
    static let selectionLane: CGFloat = 24
    static let trailingInset: CGFloat = 4
    static let propertyGap: CGFloat = 8
    static let disclosureGap: CGFloat = 6
    static let chipHeight: CGFloat = 20
    static let actionControl: CGFloat = 24
    static let headerHeight: CGFloat = 26
    static let addRowHeight: CGFloat = 32
    static let quickRowHeight: CGFloat = 32
    static let composerPadding: CGFloat = 12
  }

  private func subtaskFormatDuration(_ minutes: Int) -> String {
    if minutes >= 60 && minutes % 60 == 0 { return "\(minutes / 60)h" }
    return "\(minutes)m"
  }

  private func subtaskDateColor(task: Todo, presentation: TaskDate) -> HaruColors.Native {
    if task.completed == nil && task.canceled == nil {
      if presentation.overdue() { return HaruColors.statusOverdue }
      if Calendar.current.isDateInToday(presentation.due) { return Kind.tasks.tint }
    }
    return HaruColors.textSecondary
  }

  private func subtaskDisclosureLabel(
    taskName: String, done: Int, total: Int, canToggle: Bool, expanded: Bool
  ) -> (label: String, hint: String?) {
    let base = String(localized: "\(taskName), \(done) of \(total) subtasks complete")
    if canToggle {
      let state = expanded ? String(localized: "Expanded") : String(localized: "Collapsed")
      let hint = expanded ? String(localized: "Collapse subtasks") : String(localized: "Expand subtasks")
      return ("\(base), \(state)", hint)
    }
    return (base, String(localized: "Open task"))
  }

#if os(macOS)

  // MARK: - Native macOS Inline Input

  @MainActor final class SubtaskCompletionField: NSView, NSTextFieldDelegate {
    let field = NSTextField()
    var completionController: TaskCompletionController?
    var onTextChange: ((String) -> Void)?
    var onReturn: (() -> Void)?
    var onCommandReturn: (() -> Void)?
    var onShiftCommandReturn: (() -> Void)?
    var onEscape: (() -> Void)?
    var onPasteLines: (([String]) -> Void)?
    var placeholder: String = "" {
      didSet {
        field.placeholderString = placeholder
        field.setAccessibilityLabel(placeholder)
      }
    }
    var font: NSFont = HaruTypography.body {
      didSet { field.font = font }
    }
    private var lastFocusNonce = -1
    private var awaitingInitialFocus = false

    override init(frame frameRect: NSRect) {
      super.init(frame: frameRect)
      field.delegate = self
      field.isBordered = false
      field.isBezeled = false
      field.drawsBackground = false
      field.focusRingType = .none
      field.textColor = HaruColors.textPrimary
      field.usesSingleLineMode = true
      field.cell?.isScrollable = true
      field.cell?.wraps = false
      field.lineBreakMode = .byTruncatingTail
      addSubview(field)
    }
    required init?(coder: NSCoder) { nil }

    override func layout() {
      super.layout()
      field.frame = bounds
    }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if window != nil, awaitingInitialFocus {
        awaitingInitialFocus = false
        focusNow()
      }
    }

    var text: String {
      get { field.stringValue }
      set { setText(newValue) }
    }

    func setText(_ value: String) {
      let editor = field.currentEditor() as? NSTextView
      if editor?.hasMarkedText() != true && field.stringValue != value {
        field.stringValue = value
      }
    }

    func focus(focusNonce: Int) {
      guard lastFocusNonce != focusNonce else { return }
      lastFocusNonce = focusNonce
      if window != nil {
        focusNow()
      } else {
        awaitingInitialFocus = true
      }
    }

    func focusNow() {
      DispatchQueue.main.async { [weak self] in
        guard let self, let window = self.window, window.firstResponder !== self.field.currentEditor() else { return }
        window.makeFirstResponder(self.field)
        if let editor = self.field.currentEditor() {
          editor.selectedRange = NSRange(location: (self.field.stringValue as NSString).length, length: 0)
        }
      }
    }

    func controlTextDidChange(_ obj: Notification) {
      guard let field = obj.object as? NSTextField,
        let editor = field.currentEditor() as? NSTextView
      else { return }
      let value = field.stringValue
      if let onPasteLines {
        let raw = value.contains(where: { $0 == "\n" || $0 == "\r" }) ? value : editor.string
        let lines = raw
          .components(separatedBy: .newlines)
          .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
          .filter { !$0.isEmpty }
        if lines.count > 1 {
          completionController?.dismiss()
          field.stringValue = lines[0]
          onTextChange?(lines[0])
          onPasteLines(lines)
          return
        }
      }
      let composing = editor.hasMarkedText()
      if !composing, let onTextChange { onTextChange(value) }
      completionController?.handleTextFieldChange(field) { [weak self] updated in
        self?.onTextChange?(updated)
      }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
      completionController?.titleFieldDidEndEditing()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
      if textView.hasMarkedText() { return false }
      let flags = NSApp.currentEvent?.modifierFlags.intersection(.deviceIndependentFlagsMask) ?? []
      switch commandSelector {
      case #selector(NSResponder.moveUp(_:)),
        #selector(NSResponder.moveDown(_:)),
        #selector(NSResponder.insertTab(_:)):
        return completionController?.handleTextFieldCommand(commandSelector, textView: textView) ?? false
      case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertLineBreak(_:)):
        if flags.contains(.command) {
          if flags.contains(.shift), let onShiftCommandReturn {
            completionController?.titleFieldDidEndEditing()
            onShiftCommandReturn()
            return true
          }
          if let onCommandReturn {
            completionController?.titleFieldDidEndEditing()
            onCommandReturn()
            return true
          }
        }
        if completionController?.handleTextFieldCommand(commandSelector, textView: textView) == true {
          return true
        }
        onReturn?()
        return true
      case #selector(NSResponder.cancelOperation(_:)):
        if completionController?.handleTextFieldCommand(commandSelector, textView: textView) == true {
          return true
        }
        onEscape?()
        return true
      default:
        return false
      }
    }
  }

  // MARK: - Native macOS Row Surface & Controls

  @MainActor final class SubtaskRowSurface: NSView {
    weak var owner: EmbeddedSubtaskRow?
    private var tracking: NSTrackingArea?
    override var isFlipped: Bool { true }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      let area = NSTrackingArea(rect: .zero,
        options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
        owner: self, userInfo: nil)
      tracking = area
      addTrackingArea(area)
    }
    override func mouseEntered(with event: NSEvent) {
      guard window?.interaction.permits(.hover, self) != false else { return }
      owner?.setHovered(true)
    }
    override func mouseExited(with event: NSEvent) {
      owner?.setHovered(false)
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
      if newWindow == nil, let tracking { removeTrackingArea(tracking); self.tracking = nil }
      super.viewWillMove(toWindow: newWindow)
    }
    override func draw(_ dirtyRect: NSRect) {
      owner?.drawRowSurface(in: bounds)
    }
  }

  @MainActor final class SubtaskTitleButton: NSButton {
    var click: (() -> Void)?
    private var titleText = ""
    private var titleStyle: NSMutableParagraphStyle = {
      let style = NSMutableParagraphStyle()
      style.lineBreakMode = .byWordWrapping
      return style
    }()
    private var titleAttributes: [NSAttributedString.Key: Any] = [:]

    override var isFlipped: Bool { true }
    override init(frame frameRect: NSRect) {
      super.init(frame: frameRect)
      isBordered = false
      title = ""
      setButtonType(.momentaryChange)
      target = self
      action = #selector(activate)
      focusRingType = .none
    }
    required init?(coder: NSCoder) { nil }
    @objc private func activate() { click?() }

    func configure(text: String, font: NSFont, strike: Bool, color: NSColor, rtl: Bool) {
      titleText = text
      titleStyle.alignment = rtl ? .right : .left
      var attributes: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: color,
        .paragraphStyle: titleStyle,
      ]
      if strike { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
      titleAttributes = attributes
      setAccessibilityLabel(text)
      needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
      guard !titleText.isEmpty else { return }
      NSAttributedString(string: titleText, attributes: titleAttributes)
        .draw(with: bounds, options: [.usesLineFragmentOrigin, .usesFontLeading])
    }
  }

  @MainActor final class SubtaskDisclosureButton: NSButton {
    var click: (() -> Void)?
    private var countText = ""
    private var showsCount = false
    private var expanded = false
    private var canToggle = true
    var taskName = ""
    var done = 0
    var total = 0
    private var hovered = false
    private var tracking: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override init(frame frameRect: NSRect) {
      super.init(frame: frameRect)
      isBordered = false
      title = ""
      setButtonType(.momentaryChange)
      target = self
      action = #selector(activate)
      focusRingType = .none
    }
    required init?(coder: NSCoder) { nil }
    @objc private func activate() { click?() }

    func configure(countText: String, showsCount: Bool, expanded: Bool, canToggle: Bool,
      taskName: String, done: Int, total: Int) {
      self.countText = countText
      self.showsCount = showsCount
      self.expanded = expanded
      self.canToggle = canToggle
      self.taskName = taskName
      self.done = done
      self.total = total
      let copy = subtaskDisclosureLabel(taskName: taskName, done: done, total: total,
        canToggle: canToggle, expanded: expanded)
      setAccessibilityLabel(copy.label)
      setAccessibilityHelp(copy.hint)
      setAccessibilityValue(expanded ? String(localized: "Expanded") : String(localized: "Collapsed"))
      needsDisplay = true
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      let area = NSTrackingArea(rect: .zero,
        options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
        owner: self, userInfo: nil)
      tracking = area
      addTrackingArea(area)
    }
    override func mouseEntered(with event: NSEvent) {
      hovered = true
      needsDisplay = true
    }
    override func mouseExited(with event: NSEvent) {
      hovered = false
      needsDisplay = true
    }
    override func becomeFirstResponder() -> Bool {
      needsDisplay = true
      return super.becomeFirstResponder()
    }
    override func resignFirstResponder() -> Bool {
      needsDisplay = true
      return super.resignFirstResponder()
    }

    override func draw(_ dirtyRect: NSRect) {
      let focused = window?.firstResponder === self
      let showChevron = !showsCount || hovered || focused
      if showChevron {
        guard let symbol = NSImage(systemSymbolName: "arrowtriangle.right.fill", accessibilityDescription: nil)?
          .withSymbolConfiguration(.init(pointSize: 8, weight: .regular)
            .applying(.init(paletteColors: [NSColor.tertiaryLabelColor])))
        else { return }
        let side = symbol.size
        let rect = CGRect(x: bounds.midX - side.width / 2, y: bounds.midY - side.height / 2,
          width: side.width, height: side.height)
        if expanded {
          guard let context = NSGraphicsContext.current?.cgContext else { return }
          context.saveGState()
          context.translateBy(x: rect.midX, y: rect.midY)
          context.rotate(by: .pi / 2)
          symbol.draw(in: CGRect(x: -side.width / 2, y: -side.height / 2, width: side.width, height: side.height),
            from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
          context.restoreGState()
        } else {
          symbol.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
      } else {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        let attributes: [NSAttributedString.Key: Any] = [
          .font: font,
          .foregroundColor: NSColor.tertiaryLabelColor,
        ]
        let text = NSAttributedString(string: countText, attributes: attributes)
        let size = text.size()
        text.draw(at: CGPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
      }
    }
  }

  @MainActor final class SubtaskDropGapView: NSView {
    private var depth: Int = 0
    private var totalWidth: CGFloat = 0
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    func configure(depth: Int, width: CGFloat) {
      self.depth = depth
      totalWidth = width
      needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
      let inset: CGFloat = 2
      let height = max(0, bounds.height - inset * 2)
      guard height > 1, totalWidth > 1 else { return }
      let indent = CGFloat(max(0, depth)) * SubtaskRowGeometry.indent
      let rect = CGRect(x: indent + 2, y: inset,
        width: max(1, totalWidth - indent - 2 - 4), height: height)
      let shape = NSBezierPath(roundedRect: rect,
        xRadius: DragDropTuning.previewCornerRadius, yRadius: DragDropTuning.previewCornerRadius)
      Kind.tasks.tint.withAlphaComponent(0.075).setFill()
      shape.fill()
      Kind.tasks.tint.withAlphaComponent(0.28).setStroke()
      shape.lineWidth = 1
      shape.setLineDash([3, 2], count: 2, phase: 0)
      shape.stroke()
    }
  }

  // MARK: - Embedded Subtask Row (macOS)

  @MainActor final class EmbeddedSubtaskRow: NSView {
    private let surface = SubtaskRowSurface(frame: .zero)
    private let titleButton = SubtaskTitleButton(frame: .zero)
    private let disclosureButton = SubtaskDisclosureButton(frame: .zero)
    private var completionButton: TaskCompletionButton?
    private let selectionButton = NSButton()
    private let blockedChip = HaruTooltipNSButton(frame: .zero)
    private let contextOverlay = HaruSecondaryClickView()
    private let dropGapView = SubtaskDropGapView(frame: .zero)
    private weak var w: TaskList?
    private(set) var node: SubtaskDisplayNode?
    private var dragEnabled = false
    private var dragRegistered = false
    private var suppressed = false
    private var prefs = SubtaskDisplayPreferences()
    private var rowLayout = EmbeddedSubtaskRowLayout()
    private var hovered = false
    private var isSelecting = false
    private var isSelected = false
    private var rowTask: Todo?
    private var lastCompletionState = ""

    var onOpen: ((Todo) -> Void)?
    var onToggleExpand: ((SubtaskDisplayNode) -> Void)?
    var onToggleSelection: ((Todo) -> Void)?
    var onContextMenu: ((EmbeddedSubtaskRow, CGPoint) -> NSMenu?)?
    var onDropTargetChanged: ((UUID?, UUID?) -> Void)?
    var dragScopeProvider: (() -> DropPresentationID?)?

    override var isFlipped: Bool { true }
    override init(frame frameRect: NSRect) {
      super.init(frame: frameRect)
      surface.owner = self
      addSubview(dropGapView)
      addSubview(surface)
      surface.addSubview(titleButton)
      surface.addSubview(disclosureButton)
      surface.addSubview(selectionButton)
      surface.addSubview(blockedChip)
      surface.addSubview(contextOverlay)
      titleButton.click = { [weak self] in
        guard let self, let task = self.rowTask else { return }
        self.onOpen?(task)
      }
      disclosureButton.click = { [weak self] in
        guard let self, let node = self.node else { return }
        self.onToggleExpand?(node)
      }
      selectionButton.isBordered = false
      selectionButton.setButtonType(.momentaryChange)
      selectionButton.target = self
      selectionButton.action = #selector(toggleSelection)
      selectionButton.imagePosition = .imageOnly
      selectionButton.focusRingType = .none
      blockedChip.isBordered = false
      blockedChip.imagePosition = .imageOnly
      blockedChip.setButtonType(.momentaryChange)
      blockedChip.target = nil
      blockedChip.action = nil
      contextOverlay.onOpen = { [weak self] point in
        guard let self, let menu = self.onContextMenu?(self, point) else { return }
        menu.popUp(positioning: nil, at: point, in: self.contextOverlay)
      }
      setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { nil }

    @objc private func toggleSelection() {
      guard let task = rowTask else { return }
      onToggleSelection?(task)
    }

    func configure(
      w: TaskList,
      node: SubtaskDisplayNode,
      prefs: SubtaskDisplayPreferences,
      maxNestedDepth: Int,
      width: CGFloat,
      isSelecting: Bool,
      isSelected: Bool,
      rowIndex: Int,
      dropGap: CGFloat,
      suppressed: Bool,
      dragEnabled: Bool
    ) {
      self.w = w
      self.node = node
      self.prefs = prefs
      self.isSelecting = isSelecting
      self.isSelected = isSelected
      self.rowTask = node.task
      self.suppressed = suppressed
      self.dragEnabled = dragEnabled
      let task = node.task
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      let rowHeight = EmbeddedSubtaskRowLayout.preferredHeight(
        w: w, node: node, prefs: prefs, width: width, maxNestedDepth: maxNestedDepth, rtl: rtl)
      let indent = CGFloat(max(0, node.depth)) * SubtaskRowGeometry.indent
      let contentWidth = max(1, width - indent)
      surface.frame = CGRect(x: indent, y: dropGap, width: contentWidth, height: rowHeight)
      surface.isHidden = suppressed
      dropGapView.isHidden = dropGap <= 0 || suppressed
      if dropGap > 0, !suppressed {
        dropGapView.frame = CGRect(x: 0, y: 0, width: width, height: dropGap)
        dropGapView.configure(depth: node.depth, width: width)
      }
      updateDragRegistration()
      rowLayout = EmbeddedSubtaskRowLayout.compute(
        w: w, node: node, prefs: prefs, contentWidth: contentWidth,
        maxNestedDepth: maxNestedDepth, rtl: rtl)

      let closed = task.completed != nil || task.canceled != nil
      let titleColor: NSColor = closed || task.title.isEmpty ? .secondaryLabelColor : .labelColor
      titleButton.configure(text: task.name, font: HaruTypography.body,
        strike: closed, color: titleColor, rtl: rtl)
      titleButton.frame = rowLayout.titleFrame

      // Completion control: keep one button for the row identity, but reflect
      // current task state on reuse and on model changes.
      let state = w.statePresentation(for: task)
      if completionButton == nil || lastCompletionState != state.symbol {
        completionButton?.removeFromSuperview()
        let button = TaskCompletionButton(w: w, row: task, size: 16)
        surface.addSubview(button)
        completionButton = button
        lastCompletionState = state.symbol
      }
      if let completionButton {
        completionButton.image = NSImage(systemSymbolName: state.symbol, accessibilityDescription: state.accessibilityLabel)?
          .withSymbolConfiguration(.init(pointSize: 16, weight: .regular))
        completionButton.contentTintColor = state.tint
        completionButton.isEnabled = !task.trashed && !w.isReadOnly(task.id)
        completionButton.setAccessibilityLabel(state.accessibilityLabel)
        completionButton.frame = rowLayout.completionFrame
        surface.addSubview(completionButton, positioned: .below, relativeTo: titleButton)
      }

      if let disclosureFrame = rowLayout.disclosureFrame {
        disclosureButton.isHidden = false
        disclosureButton.frame = disclosureFrame
        disclosureButton.configure(countText: rowLayout.disclosureCountText,
          showsCount: rowLayout.showsDisclosureCount, expanded: node.isExpanded,
          canToggle: rowLayout.canToggleDisclosure, taskName: task.name,
          done: node.directDone, total: node.directTotal)
      } else {
        disclosureButton.isHidden = true
      }

      if let blockedFrame = rowLayout.blockedFrame, let blocked = rowLayout.blockedChip {
        blockedChip.isHidden = false
        blockedChip.frame = blockedFrame
        blockedChip.image = NSImage(systemSymbolName: blocked.symbol, accessibilityDescription: blocked.title)?
          .withSymbolConfiguration(.init(pointSize: 11, weight: .medium)
            .applying(.init(paletteColors: [HaruColors.statusOverdue])))
        blockedChip.haruTip = HaruTooltipContent(title: blocked.tooltip ?? blocked.title)
        blockedChip.setAccessibilityLabel(blocked.title)
      } else {
        blockedChip.isHidden = true
        blockedChip.haruTip = nil
      }

      selectionButton.frame = rowLayout.selectionFrame
      updateSelectionButton()
      surface.needsDisplay = true
      needsLayout = true
    }

    func updateSelection(selecting: Bool, selected: Bool) {
      isSelecting = selecting
      isSelected = selected
      updateSelectionButton()
      surface.needsDisplay = true
    }

    func setHovered(_ value: Bool) {
      guard hovered != value else { return }
      hovered = value
      updateSelectionButton()
      surface.needsDisplay = true
    }

    private func updateSelectionButton() {
      let selected = isSelected
      let show = hovered || selected || isSelecting || NSWorkspace.shared.isVoiceOverEnabled
      selectionButton.isHidden = !show
      selectionButton.image = NSImage(systemSymbolName: selected ? "checkmark.square.fill" : "square",
        accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 13, weight: .regular)
          .applying(.init(paletteColors: [selected ? Kind.tasks.tint : NSColor.secondaryLabelColor])))
      selectionButton.contentTintColor = selected ? Kind.tasks.tint : .secondaryLabelColor
      selectionButton.setAccessibilityLabel(selected ? String(localized: "Deselect \(rowTask?.name ?? "")")
        : String(localized: "Select \(rowTask?.name ?? "")"))
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if window != nil {
        updateDragRegistration()
        MacDragController.shared.register(dragEntry(), for: self)
        dragRegistered = true
      } else {
        if dragRegistered {
          MacDragController.shared.unregister(for: self)
          dragRegistered = false
        }
      }
    }

    private func updateDragRegistration() {
      if dragEnabled {
        registerForDraggedTypes([.string, .URL, .init("public.plain-text")])
      } else {
        unregisterDraggedTypes()
      }
    }

    private func dragEntry() -> MacDragController.Entry {
      MacDragController.Entry(
        view: self,
        direct: true,
        isEnabled: { [weak self] in
          guard let self, self.dragEnabled, !self.suppressed,
            let window = self.window, window.interaction.permits(.beginDrag, self)
          else { return false }
          return true
        },
        payload: { [weak self] in self?.rowTask?.referenceText ?? "" },
        nativePreview: { [weak self] in self?.dragPreviewImage() ?? NSImage() },
        sourceView: { [weak self] in self },
        sourceContentRect: { [weak self] in
          guard let self else { return nil }
          return self.surface.frame
        },
        onBegin: { [weak self] in
          guard let self, let w = self.w, let task = self.rowTask,
            let scope = self.dragScopeProvider?() else { return }
          let size = self.surface.bounds.size
          DragSessionCoordinator.shared.beginTaskDrag(
            ids: [task.id],
            itemHeight: size.height,
            itemWidth: size.width,
            sourceKind: .listRow,
            sourceScope: scope
          )
          _ = w
        },
        onEnd: { [weak self] committed in
          DragSessionCoordinator.shared.endDrag(committed: committed)
          self?.onDropTargetChanged?(nil, nil)
        }
      )
    }

    private func dragPreviewImage() -> NSImage {
      let size = surface.bounds.size
      guard size.width > 1, size.height > 1,
        let rep = surface.bitmapImageRepForCachingDisplay(in: surface.bounds)
      else { return NSImage() }
      surface.cacheDisplay(in: surface.bounds, to: rep)
      let image = NSImage(size: size)
      image.addRepresentation(rep)
      return image
    }

    private func draggedSourceTask(_ sender: NSDraggingInfo) -> Todo? {
      guard let w else { return nil }
      let drag = DragSessionCoordinator.shared
      if let id = drag.activeTaskIDs.first, let task = w.item(id) { return task }
      return w.droppedTasks(from: taskDropValues(sender)).first
    }

    private func canAcceptDrop(_ sender: NSDraggingInfo) -> Todo? {
      guard dragEnabled, !suppressed, let task = rowTask, let w,
        let window, window.interaction.permits(.receiveDrop, self),
        let source = draggedSourceTask(sender), source.id != task.id,
        !source.trashed, !task.trashed,
        !w.isDescendant(task.id, ofAny: [source.id])
      else { return nil }
      return source
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
      draggingUpdated(sender)
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
      guard let source = canAcceptDrop(sender), let task = rowTask
      else {
        onDropTargetChanged?(nil, nil)
        return []
      }
      onDropTargetChanged?(task.id, source.id)
      return sender.draggingSourceOperationMask.contains(.move) ? .move : .copy
    }
    override func draggingExited(_ sender: NSDraggingInfo?) {
      onDropTargetChanged?(nil, nil)
    }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
      canAcceptDrop(sender) != nil
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
      defer { onDropTargetChanged?(nil, nil) }
      guard let source = canAcceptDrop(sender), let task = rowTask, let w else { return false }
      let ok = w.reorderSubtask(source, relativeTo: task, reparent: false)
      if DragSessionCoordinator.shared.localPayload == nil {
        DragSessionCoordinator.shared.endDrag(committed: ok)
      }
      return ok
    }

    func drawRowSurface(in bounds: CGRect) {
      guard let task = rowTask else { return }
      let selected = isSelected
      let fill: NSColor
      if selected {
        fill = Kind.tasks.tint.withAlphaComponent(0.11)
      } else if hovered {
        fill = HaruColors.surfaceSelected.withAlphaComponent(0.45)
      } else {
        fill = .clear
      }
      if fill.alphaComponent > 0 {
        fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
      }
      for chip in rowLayout.chips {
        switch chip.kind {
        case .blocked:
          break // Drawn by the tooltip-enabled subview.
        case .priority(let glyph):
          let size: CGFloat = 12
          let rect = CGRect(x: chip.frame.midX - size / 2, y: chip.frame.midY - size / 2,
            width: size, height: size)
          TaskGlyphImages.priority(glyph, size: size).draw(in: rect, from: .zero,
            operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        case .labels(let colors):
          let dot: CGFloat = 6
          var x = chip.frame.minX
          for color in colors {
            let rect = CGRect(x: x, y: chip.frame.midY - dot / 2, width: dot, height: dot)
            (color ?? NSColor.tertiaryLabelColor).setFill()
            NSBezierPath(ovalIn: rect).fill()
            x += dot + 3
          }
        case .text(let text, let font, let color, let truncate):
          let style = NSMutableParagraphStyle()
          style.lineBreakMode = truncate ? .byTruncatingTail : .byClipping
          style.alignment = userInterfaceLayoutDirection == .rightToLeft ? .right : .left
          let attributed = NSAttributedString(string: text, attributes: [
            .font: font, .foregroundColor: color, .paragraphStyle: style,
          ])
          let height = ceil(attributed.size().height)
          attributed.draw(with: CGRect(x: chip.frame.minX, y: chip.frame.midY - height / 2,
            width: chip.frame.width, height: height),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
      }
      _ = task
    }

    override func layout() {
      super.layout()
      if !contextOverlay.isHidden { surface.addSubview(contextOverlay, positioned: .above, relativeTo: nil) }
      contextOverlay.frame = surface.bounds
    }
  }

  // MARK: - Row Layout Calculation (macOS)

  @MainActor private struct EmbeddedSubtaskRowLayout {
    enum ChipKind {
      case priority(TaskPriorityGlyph)
      case labels([NSColor?])
      case text(String, NSFont, NSColor, Bool)
      case blocked
    }
    struct Chip {
      let kind: ChipKind
      let frame: CGRect
      let accessibility: String
    }
    struct BlockedChip {
      let title: String
      let symbol: String
      let tooltip: String?
    }

    var rowHeight: CGFloat = SubtaskRowGeometry.minHeight
    var titleFrame: CGRect = .zero
    var disclosureFrame: CGRect?
    var completionFrame: CGRect = .zero
    var selectionFrame: CGRect = .zero
    var chips: [Chip] = []
    var blockedFrame: CGRect?
    var blockedChip: BlockedChip?
    var disclosureCountText = ""
    var showsDisclosureCount = false
    var canToggleDisclosure = false

    static func preferredHeight(
      w: TaskList,
      node: SubtaskDisplayNode,
      prefs: SubtaskDisplayPreferences,
      width: CGFloat,
      maxNestedDepth: Int,
      rtl: Bool
    ) -> CGFloat {
      let indent = CGFloat(max(0, node.depth)) * SubtaskRowGeometry.indent
      let contentWidth = max(1, width - indent)
      return compute(w: w, node: node, prefs: prefs, contentWidth: contentWidth,
        maxNestedDepth: maxNestedDepth, rtl: rtl).rowHeight
    }

    static func compute(
      w: TaskList,
      node: SubtaskDisplayNode,
      prefs: SubtaskDisplayPreferences,
      contentWidth: CGFloat,
      maxNestedDepth: Int,
      rtl: Bool
    ) -> EmbeddedSubtaskRowLayout {
      let task = node.task
      let visible = prefs.visibleProperties
      let font = HaruTypography.body
      let captionFont = NSFont.systemFont(ofSize: 11, weight: .regular)
      let digitsFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
      let identifierFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
      let lineHeight = ceil(font.ascender - font.descender + font.leading)
      let closed = task.completed != nil || task.canceled != nil

      struct ChipSpec {
        let kind: ChipKind
        let width: CGFloat
        let importance: Int
        let accessibility: String
      }
      var specs = [ChipSpec]()

      if visible.contains(.priority) {
        let glyph = TaskPriorityGlyph(priority: task.priority)
        specs.append(ChipSpec(kind: .priority(glyph), width: 14, importance: 80,
          accessibility: String(localized: "Priority: \(glyph.title)")))
      }
      if visible.contains(.identifier), let identifier = w.catalog.identifier(for: task) {
        let width = min(100, textWidth(identifier, font: identifierFont))
        specs.append(ChipSpec(kind: .text(identifier, identifierFont, HaruColors.textTertiary, true),
          width: width, importance: 40, accessibility: String(localized: "Identifier: \(identifier)")))
      }
      if visible.contains(.blocked), let condition = w.availability(for: task) {
        let tooltip = w.blockedTooltipDetail(for: task)
        specs.append(ChipSpec(kind: .blocked, width: 14, importance: 95,
          accessibility: tooltip ?? condition.title))
      }
      if visible.contains(.labels) {
        let tags = Array(w.labelPrefix(for: task).prefix(2))
        if !tags.isEmpty {
          let dot: CGFloat = 6
          let width = CGFloat(tags.count) * dot + CGFloat(max(0, tags.count - 1)) * 3
          specs.append(ChipSpec(kind: .labels(tags.map(\.tint)), width: width, importance: 65,
            accessibility: tags.map(\.name).joined(separator: ", ")))
        }
      }
      if visible.contains(.project), let pid = task.collectionID {
        let name = w.catalog.label(pid)
        if !name.isEmpty {
          let width = min(140, textWidth(name, font: captionFont))
          specs.append(ChipSpec(kind: .text(name, captionFont, HaruColors.textTertiary, true),
            width: width, importance: 75, accessibility: String(localized: "Source list: \(name)")))
        }
      }
      if visible.contains(.estimate), let duration = task.estimate {
        let text = subtaskFormatDuration(duration)
        let width = textWidth(text, font: digitsFont)
        specs.append(ChipSpec(kind: .text(text, digitsFont, HaruColors.textSecondary, false),
          width: width, importance: 50, accessibility: String(localized: "Duration: \(text)")))
      }
      if visible.contains(.date), let presentation = task.taskDate {
        let text = presentation.label
        let width = min(224, textWidth(text, font: digitsFont))
        specs.append(ChipSpec(kind: .text(text, digitsFont, subtaskDateColor(task: task, presentation: presentation), true),
          width: width, importance: 90, accessibility: String(localized: "Due date: \(text)")))
      }

      let titleX = SubtaskRowGeometry.titleX
      let disclosureWidth: CGFloat = node.hasChildren
        ? (visible.contains(.subtasks) ? TaskDisclosureMetrics.width(for: "\(node.directDone)/\(node.directTotal)") : 24)
        : 0
      let disclosureReserve = node.hasChildren ? disclosureWidth + SubtaskRowGeometry.disclosureGap : 0
      let selectionLane = SubtaskRowGeometry.selectionLane
      let trailingRight = max(titleX, contentWidth - selectionLane - SubtaskRowGeometry.trailingInset)
      let span = max(0, trailingRight - titleX - disclosureReserve)
      let intrinsicTitle = textWidth(task.name, font: font)
      let candidates = specs.map {
        TaskRowLayout.Candidate(preferred: $0.width, minimum: $0.width, importance: $0.importance)
      }
      let widths = TaskRowLayout.allocate(candidates, span: span, title: intrinsicTitle,
        editing: false, gap: SubtaskRowGeometry.propertyGap)

      var placed: [(ChipSpec, CGRect)] = []
      var cursor = trailingRight
      for index in specs.indices.reversed() {
        let width = widths[index]
        guard width > 0 else { continue }
        let frame = CGRect(x: cursor - width, y: 0, width: width, height: SubtaskRowGeometry.chipHeight)
        placed.append((specs[index], frame))
        cursor = frame.minX - SubtaskRowGeometry.propertyGap
      }
      placed.reverse()

      let titleTrailing = cursor
      let maxTitleWidth = max(1, titleTrailing - titleX - disclosureReserve)
      let titleWidth = max(1, min(intrinsicTitle, maxTitleWidth))
      let style = NSMutableParagraphStyle()
      style.lineBreakMode = .byWordWrapping
      style.alignment = rtl ? .right : .left
      let titleHeight = ceil((task.name as NSString).boundingRect(
        with: CGSize(width: titleWidth, height: CGFloat.greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading],
        attributes: [.font: font, .paragraphStyle: style],
        context: nil).height)
      let multiline = titleHeight > lineHeight + 1
      let rowHeight = max(SubtaskRowGeometry.minHeight,
        multiline ? titleHeight + 8 : SubtaskRowGeometry.minHeight)
      let titleY = multiline ? 4 : max(0, (rowHeight - titleHeight) / 2)
      let firstLineCenter = titleY + lineHeight / 2

      var result = EmbeddedSubtaskRowLayout()
      result.rowHeight = rowHeight
      result.titleFrame = CGRect(x: titleX, y: titleY, width: titleWidth, height: titleHeight)
      result.completionFrame = CGRect(x: 0, y: firstLineCenter - 12, width: 24, height: 24)
      result.selectionFrame = CGRect(x: contentWidth - selectionLane, y: firstLineCenter - 12,
        width: 24, height: 24)
      if node.hasChildren {
        result.disclosureFrame = CGRect(
          x: titleX + titleWidth + SubtaskRowGeometry.disclosureGap,
          y: firstLineCenter - 10, width: disclosureWidth, height: 20)
        result.disclosureCountText = "\(node.directDone)/\(node.directTotal)"
        result.showsDisclosureCount = visible.contains(.subtasks)
        result.canToggleDisclosure = prefs.nested && node.depth < maxNestedDepth
      }
      for (spec, raw) in placed {
        var frame = raw
        frame.origin.y = firstLineCenter - frame.height / 2
        if case .blocked = spec.kind {
          if let actual = w.availability(for: task) {
            result.blockedChip = BlockedChip(title: actual.title, symbol: actual.symbol,
              tooltip: w.blockedTooltipDetail(for: task))
          }
          result.blockedFrame = frame
        }
        result.chips.append(Chip(kind: spec.kind, frame: frame, accessibility: spec.accessibility))
      }
      if rtl {
        func mirror(_ rect: CGRect) -> CGRect {
          CGRect(x: contentWidth - rect.maxX, y: rect.minY, width: rect.width, height: rect.height)
        }
        result.titleFrame = mirror(result.titleFrame)
        result.completionFrame = mirror(result.completionFrame)
        result.selectionFrame = mirror(result.selectionFrame)
        if let disclosure = result.disclosureFrame { result.disclosureFrame = mirror(disclosure) }
        if let blocked = result.blockedFrame { result.blockedFrame = mirror(blocked) }
        result.chips = result.chips.map { chip in
          Chip(kind: chip.kind, frame: mirror(chip.frame), accessibility: chip.accessibility)
        }
      }
      return result
    }

    private static func textWidth(_ string: String, font: NSFont) -> CGFloat {
      ceil((string as NSString).size(withAttributes: [.font: font]).width)
    }
  }

  // MARK: - Quick Add View (macOS)

  @MainActor final class SubtaskQuickAddView: NSView {
    private let field = SubtaskCompletionField(frame: .zero)
    private let completion = TaskCompletionController()
    private let accessory = NSImageView()
    private let expandButton = BoardButton("", symbol: "arrow.up.left.and.arrow.down.right") {}
    private let cancelButton = BoardButton("", symbol: "xmark") {}
    private let nestedLabel = NSTextField(labelWithString: "")
    private let clearParentButton = BoardButton("", symbol: "xmark.circle.fill") {}
    private let confirmLabel = NSTextField(labelWithString: "")
    private let createButton = BoardButton("") {}
    private let keepButton = BoardButton("") {}
    private var pendingContext = TaskCreationContext()
    private var hasPendingContext = false
    private var completionLibrary: TaskList?
    private var completionParentID: UUID?
    private var depth = 0
    private var nestedTitle: String?
    private var pendingTitles: [String] = []
    private var hovered = false
    private var tracking: NSTrackingArea?

    var onTextChange: ((String) -> Void)?
    var onSubmitAndContinue: ((TaskCreationContext?) -> Void)?
    var onSubmitAndExit: ((TaskCreationContext?) -> Void)?
    var onCancel: (() -> Void)?
    var onExpand: (() -> Void)?
    var onClearParent: (() -> Void)?
    var onCreateMultiline: (() -> Void)?
    var onKeepAsOne: (() -> Void)?

    override var isFlipped: Bool { true }
    override init(frame: NSRect) {
      super.init(frame: frame)
      accessory.image = NSImage(systemSymbolName: "circle", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 15, weight: .regular)
          .applying(.init(paletteColors: [NSColor.tertiaryLabelColor])))
      accessory.imageScaling = .scaleNone
      accessory.setAccessibilityElement(false)
      addSubview(accessory)
      addSubview(field)
      addSubview(expandButton)
      addSubview(cancelButton)
      addSubview(nestedLabel)
      addSubview(clearParentButton)
      addSubview(confirmLabel)
      addSubview(createButton)
      addSubview(keepButton)

      nestedLabel.font = HaruTypography.supporting
      nestedLabel.textColor = HaruColors.textSecondary
      nestedLabel.lineBreakMode = .byTruncatingTail
      confirmLabel.font = HaruTypography.supporting
      confirmLabel.textColor = HaruColors.textSecondary
      confirmLabel.lineBreakMode = .byTruncatingTail
      for button in [expandButton, cancelButton, clearParentButton] {
        button.font = .systemFont(ofSize: 11)
        button.setAccessibilityLabel("")
      }
      expandButton.haruTip = HaruTooltipContent(title: String(localized: "Expand composer"))
      expandButton.setAccessibilityLabel(String(localized: "Expand subtask composer"))
      expandButton.click = { [weak self] in self?.onExpand?() }
      cancelButton.haruTip = HaruTooltipContent(title: String(localized: "Cancel"))
      cancelButton.setAccessibilityLabel(String(localized: "Cancel subtask creation"))
      cancelButton.click = { [weak self] in self?.onCancel?() }
      clearParentButton.haruTip = HaruTooltipContent(title: String(localized: "Use main task as parent"))
      clearParentButton.setAccessibilityLabel(String(localized: "Use main task as parent"))
      clearParentButton.click = { [weak self] in self?.onClearParent?() }
      createButton.font = HaruTypography.compactControlMedium
      createButton.click = { [weak self] in self?.onCreateMultiline?() }
      keepButton.font = HaruTypography.compactControl
      keepButton.click = { [weak self] in self?.onKeepAsOne?() }

      field.placeholder = String(localized: "Subtask title")
      field.font = HaruTypography.body
      field.onTextChange = { [weak self] text in self?.onTextChange?(text) }
      field.onReturn = { [weak self] in
        guard let self else { return }
        self.onSubmitAndContinue?(self.consumeContext())
      }
      field.onCommandReturn = { [weak self] in
        guard let self else { return }
        self.onSubmitAndExit?(self.consumeContext())
      }
      field.onEscape = { [weak self] in self?.onCancel?() }
      field.onPasteLines = { [weak self] lines in
        guard let self else { return }
        self.field.completionController?.dismiss()
        self.onTextChange?(lines.first ?? "")
        self.onPasteLines?(lines)
      }
    }
    required init?(coder: NSCoder) { nil }

    var onPasteLines: (([String]) -> Void)?

    private func consumeContext() -> TaskCreationContext? {
      defer {
        pendingContext = TaskCreationContext()
        hasPendingContext = false
        completion.dismiss()
      }
      return hasPendingContext ? pendingContext : nil
    }

    func configure(
      w: TaskList,
      parent: Todo,
      text: String,
      focusNonce: Int,
      depth: Int,
      nestedTitle: String?,
      pendingTitles: [String]
    ) {
      if completionLibrary !== w || completionParentID != parent.id {
        completionLibrary = w
        completionParentID = parent.id
        pendingContext = TaskCreationContext()
        hasPendingContext = false
        completion.configure(library: w, excludingTaskID: parent.id, enableDuplicates: false) {
          [weak self] action in
          guard let self else { return nil }
          return TaskCompletionController.prepareAction(
            action,
            from: self.pendingContext,
            apply: { [weak self] context in
              self?.pendingContext = context
              self?.hasPendingContext = context != TaskCreationContext()
            },
            in: w
          )
        }
        completion.prepare()
      }
      self.depth = depth
      self.nestedTitle = nestedTitle
      self.pendingTitles = pendingTitles
      field.completionController = completion
      field.setText(text)
      field.focus(focusNonce: focusNonce)
      nestedLabel.stringValue = nestedTitle.map { String(localized: "Subtask of \($0)") } ?? ""
      nestedLabel.isHidden = nestedTitle == nil
      clearParentButton.isHidden = nestedTitle == nil
      let count = pendingTitles.count
      let showingConfirm = count > 1
      confirmLabel.stringValue = showingConfirm ? String(localized: "Create \(count) subtasks?") : ""
      createButton.title = showingConfirm ? String(localized: "Create \(count)") : ""
      keepButton.title = showingConfirm ? String(localized: "Keep as one") : ""
      confirmLabel.isHidden = !showingConfirm
      createButton.isHidden = !showingConfirm
      keepButton.isHidden = !showingConfirm
      createButton.setAccessibilityLabel(createButton.title)
      keepButton.setAccessibilityLabel(keepButton.title)
      needsLayout = true
      needsDisplay = true
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      if newWindow == nil { completion.dismiss() }
      super.viewWillMove(toWindow: newWindow)
    }
    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      let area = NSTrackingArea(rect: .zero,
        options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
        owner: self, userInfo: nil)
      tracking = area
      addTrackingArea(area)
    }
    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }

    private var nestedRowHeight: CGFloat { nestedTitle == nil ? 0 : 20 }
    private var confirmRowHeight: CGFloat { pendingTitles.count > 1 ? 30 : 0 }
    private var confirmGap: CGFloat { pendingTitles.count > 1 ? 6 : 0 }
    private var nestedGap: CGFloat { nestedTitle == nil ? 0 : 4 }

    func preferredHeight(forWidth width: CGFloat) -> CGFloat {
      nestedRowHeight + nestedGap + SubtaskRowGeometry.quickRowHeight + confirmGap + confirmRowHeight
    }

    override func layout() {
      super.layout()
      let width = bounds.width
      let indent = CGFloat(max(0, depth)) * SubtaskRowGeometry.indent
      var y: CGFloat = 0
      if nestedTitle != nil {
        nestedLabel.frame = CGRect(x: indent + SubtaskRowGeometry.titleX, y: 2,
          width: max(0, width - indent - SubtaskRowGeometry.titleX - 28), height: 18)
        clearParentButton.frame = CGRect(x: indent + width * 0 + 0, y: 0, width: 24, height: 20)
        clearParentButton.frame.origin.x = min(width - 26, nestedLabel.frame.maxX + 2)
        y += nestedRowHeight + nestedGap
      }
      let contentX = indent
      let contentWidth = max(1, width - contentX)
      let rowRect = CGRect(x: contentX, y: y, width: contentWidth, height: SubtaskRowGeometry.quickRowHeight)
      accessory.frame = CGRect(x: contentX + 1, y: y + (SubtaskRowGeometry.quickRowHeight - 24) / 2,
        width: 22, height: 24)
      cancelButton.frame = CGRect(x: contentX + contentWidth - 24,
        y: y + (SubtaskRowGeometry.quickRowHeight - 24) / 2, width: 24, height: 24)
      expandButton.frame = CGRect(x: cancelButton.frame.minX - 4 - 24,
        y: y + (SubtaskRowGeometry.quickRowHeight - 24) / 2, width: 24, height: 24)
      let fieldX = contentX + SubtaskRowGeometry.titleX
      field.frame = CGRect(x: fieldX, y: y + (SubtaskRowGeometry.quickRowHeight - 22) / 2,
        width: max(40, expandButton.frame.minX - 8 - fieldX), height: 22)
      y += SubtaskRowGeometry.quickRowHeight
      if pendingTitles.count > 1 {
        y += 6
        let confirmRect = CGRect(x: contentX, y: y, width: contentWidth, height: 30)
        let labelWidth = max(60, confirmRect.width - 220)
        confirmLabel.frame = CGRect(x: confirmRect.minX + 10, y: confirmRect.minY + 6,
          width: labelWidth, height: 18)
        createButton.sizeToFit()
        keepButton.sizeToFit()
        let keepWidth = max(72, keepButton.frame.width + 10)
        let createWidth = max(64, createButton.frame.width + 10)
        createButton.frame = CGRect(x: confirmRect.maxX - 8 - createWidth, y: confirmRect.minY + 3,
          width: createWidth, height: 24)
        keepButton.frame = CGRect(x: createButton.frame.minX - 6 - keepWidth, y: confirmRect.minY + 3,
          width: keepWidth, height: 24)
      }
      _ = rowRect
    }

    override func draw(_ dirtyRect: NSRect) {
      let width = bounds.width
      let indent = CGFloat(max(0, depth)) * SubtaskRowGeometry.indent
      let contentX = indent
      let contentWidth = max(1, width - contentX)
      var y = nestedTitle == nil ? 0 : nestedRowHeight + nestedGap
      let quickRect = CGRect(x: contentX, y: y, width: contentWidth, height: SubtaskRowGeometry.quickRowHeight)
      (hovered ? HaruColors.surfaceSelected.withAlphaComponent(0.5)
        : HaruColors.surfaceSelected.withAlphaComponent(0.35)).setFill()
      NSBezierPath(roundedRect: quickRect, xRadius: 6, yRadius: 6).fill()
      y += SubtaskRowGeometry.quickRowHeight
      if pendingTitles.count > 1 {
        y += 6
        let confirmRect = CGRect(x: contentX, y: y, width: contentWidth, height: 30)
        HaruColors.surfaceSelected.withAlphaComponent(0.6).setFill()
        NSBezierPath(roundedRect: confirmRect, xRadius: 8, yRadius: 8).fill()
      }
    }
  }

  // MARK: - TaskSubtasksSection (macOS)

  @MainActor final class TaskSubtasksSection: NSView {
    private let w: TaskList
    private let id: UUID
    private let open: (Todo) -> Void
    private let controller: SubtaskSectionController
    private let header = SubtaskSectionHeaderView(frame: .zero)
    private let scroll = SubtaskTableScrollView(frame: .zero)
    private let table = NSTableView()
    private var quickAddView: SubtaskQuickAddView?
    private var inlineComposer: TaskComposerView?
    private var composerSizeObservation: AnyCancellable?
    private var addRow: SubtaskAddRowView?
    private var nodesObservation: AnyCancellable?
    private var selectionObservation: AnyCancellable?
    private var composerOpenObservation: AnyCancellable?
    private var composerParentObservation: AnyCancellable?
    private var composerSurfaceObservation: AnyCancellable?
    private var sizeObservation: AnyCancellable?
    private var attached = false
    private var observingSelection = false
    private var tableIDs: [UUID] = []
    private var rowHeights: [CGFloat] = []
    private var lastHeightWidth: CGFloat = -1
    private var lastTableWidth: CGFloat = -1
    private var lastTableGeneration = -1
    private var lastTableProperties: Set<TaskPropertyKey> = []
    private var lastHeightGeneration = -1
    private var lastHeightProperties: Set<TaskPropertyKey> = []
    private var contentHeight: CGFloat = 0
    private var lastPublishedHeight: CGFloat = -1
    private var panel: BoardPanel?
    private var pendingLayoutNotification = false
    private var dropTargetID: UUID?
    private var dropSourceID: UUID?
    private var dragObservation: AnyCancellable?
    private var lastDragRelevant = false

    override var isFlipped: Bool { true }
    var hasVisibleContent: Bool {
      controller.reload()
      if !controller.nodes.isEmpty { return true }
      if controller.inlineComposerActive { return true }
      if controller.quickAddActive && !controller.parent.trashed
        && w.canAddSubtask(to: controller.activeQuickAddParent.id) { return true }
      return controller.canAddToParent
    }

    init(w: TaskList, row: Todo, open: @escaping (Todo) -> Void) {
      self.w = w
      self.id = row.id
      self.open = open
      self.controller = SubtaskSectionController(w: w, row: row)
      super.init(frame: .zero)
      controller.onStateChange = { [weak self] in self?.refresh() }
      setupViews()
      attachObservers()
      refresh()
    }
    required init?(coder: NSCoder) { nil }
    deinit {
      nodesObservation?.cancel()
      selectionObservation?.cancel()
      composerOpenObservation?.cancel()
      composerParentObservation?.cancel()
      composerSurfaceObservation?.cancel()
    }

    private func setupViews() {
      header.onDisplayOptions = { [weak self] button in
        self?.showDisplayMenu(from: button)
      }
      addSubview(header)
      scroll.drawsBackground = false
      scroll.hasVerticalScroller = false
      scroll.hasHorizontalScroller = false
      scroll.autohidesScrollers = true
      scroll.verticalScrollElasticity = .none
      scroll.horizontalScrollElasticity = .none
      scroll.documentView = table
      scroll.contentView.drawsBackground = false
      table.headerView = nil
      table.style = .plain
      table.backgroundColor = .clear
      table.intercellSpacing = .zero
      table.rowHeight = SubtaskRowGeometry.minHeight
      table.usesAutomaticRowHeights = false
      table.selectionHighlightStyle = .none
      table.allowsEmptySelection = true
      table.allowsMultipleSelection = false
      table.delegate = self
      table.dataSource = self
      let column = NSTableColumn(identifier: .init("subtasks"))
      column.resizingMask = .autoresizingMask
      table.addTableColumn(column)
      table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
      table.autoresizingMask = [.width]
      addSubview(scroll)
    }

    private func attachObservers() {
      guard !attached else { return }
      attached = true
      nodesObservation = w.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in
        self?.refresh()
      }
      let coordinator = w.inlineSubtaskComposer
      composerOpenObservation = coordinator.$isPresented.receive(on: DispatchQueue.main)
        .sink { [weak self] _ in self?.refresh() }
      composerParentObservation = coordinator.$inlineParentID.receive(on: DispatchQueue.main)
        .sink { [weak self] _ in self?.refresh() }
      composerSurfaceObservation = coordinator.$inlineSurface.receive(on: DispatchQueue.main)
        .sink { [weak self] _ in self?.refresh() }
      composerSizeObservation = NotificationCenter.default
        .publisher(for: .nativePresentationContentSizeDidChange)
        .receive(on: DispatchQueue.main)
        .sink { [weak self] note in
          guard let self, let view = self.inlineComposer?.view,
            (note.object as AnyObject?) === view else { return }
          self.needsLayout = true
          self.invalidateIntrinsicContentSize()
          self.scheduleParentLayout()
        }
      dragObservation = DragSessionCoordinator.shared.$stateRevision
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in self?.dragStateChanged() }
    }

    private func detachObservers() {
      attached = false
      nodesObservation?.cancel(); nodesObservation = nil
      selectionObservation?.cancel(); selectionObservation = nil
      composerOpenObservation?.cancel(); composerOpenObservation = nil
      composerParentObservation?.cancel(); composerParentObservation = nil
      composerSurfaceObservation?.cancel(); composerSurfaceObservation = nil
      composerSizeObservation?.cancel(); composerSizeObservation = nil
      sizeObservation?.cancel(); sizeObservation = nil
      dragObservation?.cancel(); dragObservation = nil
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if window != nil {
        attachObservers()
        refresh()
      }
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
      if newWindow == nil {
        cleanupOnDisappear()
        detachObservers()
      }
      super.viewWillMove(toWindow: newWindow)
    }

    private func cleanupOnDisappear() {
      quickAddView?.removeFromSuperview(); quickAddView = nil
      inlineComposer?.view.removeFromSuperview(); inlineComposer = nil
      panel?.close(); panel = nil
      controller.cleanupOnDisappear()
    }

    private var dragScope: DropPresentationID? {
      DropPresentationID(windowID: window?.windowNumber ?? 0,
        paneID: ObjectIdentifier(w), surface: "subtasks:\(id.uuidString)")
    }

    private var dropGapHeight: CGFloat {
      max(24, DragSessionCoordinator.shared.draggedItemHeight ?? 28)
    }

    private func isSourceSuppressed(_ node: SubtaskDisplayNode) -> Bool {
      guard let scope = dragScope else { return false }
      return DragSessionCoordinator.shared.isSourceSuppressed(node.task.id, in: scope)
    }

    private func effectiveRowHeight(at index: Int) -> CGFloat {
      guard controller.nodes.indices.contains(index), rowHeights.indices.contains(index) else {
        return SubtaskRowGeometry.minHeight
      }
      let node = controller.nodes[index]
      if isSourceSuppressed(node) { return 0 }
      var height = rowHeights[index]
      if dropTargetID == node.id { height += dropGapHeight }
      return height
    }

    private func dragStateChanged() {
      let drag = DragSessionCoordinator.shared
      let scope = dragScope
      let relevant = drag.isDragging && (drag.sourceScope == scope || dropTargetID != nil)
      if drag.phase == .idle || !relevant {
        if dropTargetID != nil {
          dropTargetID = nil
          dropSourceID = nil
          refreshDragPresentation()
        } else if lastDragRelevant {
          lastDragRelevant = false
          refreshDragPresentation()
        }
        return
      }
      lastDragRelevant = true
      if let target = dropTargetID, !controller.nodes.contains(where: { $0.id == target }) {
        dropTargetID = nil
        dropSourceID = nil
      }
      refreshDragPresentation()
    }

    private func setDropTarget(_ targetID: UUID?, sourceID: UUID?) {
      guard dropTargetID != targetID || dropSourceID != sourceID else { return }
      dropTargetID = targetID
      dropSourceID = sourceID
      refreshDragPresentation()
    }

    private func refreshDragPresentation() {
      guard controller.nodes.count == rowHeights.count else { return }
      let all = IndexSet(integersIn: 0..<controller.nodes.count)
      if table.numberOfRows == controller.nodes.count {
        table.noteHeightOfRows(withIndexesChanged: all)
      }
      refreshVisibleRows()
      let total = (0..<controller.nodes.count).reduce(0) { $0 + effectiveRowHeight(at: $1) }
      scroll.frame.size.height = total
      table.frame.size.height = total
      needsLayout = true
      invalidateIntrinsicContentSize()
      scheduleParentLayout()
    }

    // MARK: Refresh

    private func refresh() {
      controller.reload()
      observeSelectionIfNeeded()
      updateHeader()
      updateQuickAdd()
      updateComposer()
      updateAddRow()
      updateTable()
      needsLayout = true
      invalidateIntrinsicContentSize()
      scheduleParentLayout()
    }

    private func observeSelectionIfNeeded() {
      guard attached, !observingSelection else { return }
      observingSelection = true
      withObservationTracking {
        _ = w.selecting
        _ = w.selection
      } onChange: { [weak self] in
        DispatchQueue.main.async {
          guard let self else { return }
          self.observingSelection = false
          self.refresh()
        }
      }
    }

    private func updateHeader() {
      let visible = !controller.nodes.isEmpty
      header.isHidden = !visible
      header.configure(prefs: controller.prefs)
    }

    private func updateQuickAdd() {
      let active = controller.quickAddActive && !controller.inlineComposerActive
        && !controller.parent.trashed && w.canAddSubtask(to: controller.activeQuickAddParent.id)
      guard active else {
        quickAddView?.removeFromSuperview()
        quickAddView = nil
        return
      }
      let view: SubtaskQuickAddView
      if let existing = quickAddView {
        view = existing
      } else {
        view = SubtaskQuickAddView(frame: .zero)
        view.onTextChange = { [weak self] text in self?.controller.quickAddText = text }
        view.onSubmitAndContinue = { [weak self] context in
          _ = self?.controller.commitQuickAdd(keepOpen: true, overrides: context)
        }
        view.onSubmitAndExit = { [weak self] context in
          _ = self?.controller.commitQuickAdd(keepOpen: false, overrides: context)
        }
        view.onCancel = { [weak self] in self?.controller.cancelQuickAdd() }
        view.onExpand = { [weak self] in self?.controller.expandQuickAddToFullComposer() }
        view.onClearParent = { [weak self] in self?.controller.setQuickAddTarget(nil) }
        view.onCreateMultiline = { [weak self] in self?.controller.createPendingMultilineSubtasks() }
        view.onKeepAsOne = { [weak self] in self?.controller.keepPendingMultilineAsOne() }
        view.onPasteLines = { [weak self] lines in
          guard let self else { return }
          self.controller.pendingMultilineTitles = lines
          self.controller.onStateChange?()
        }
        addSubview(view)
        quickAddView = view
      }
      view.configure(
        w: w,
        parent: controller.activeQuickAddParent,
        text: controller.quickAddText,
        focusNonce: controller.quickAddFocusNonce,
        depth: controller.quickAddDepth,
        nestedTitle: controller.quickAddNestedParentTitle,
        pendingTitles: controller.pendingMultilineTitles
      )
    }

    private func updateComposer() {
      let active = controller.inlineComposerActive
      guard active else {
        inlineComposer?.view.removeFromSuperview()
        inlineComposer = nil
        return
      }
      if inlineComposer == nil {
        let composer = TaskComposerView(w: w, coordinator: w.inlineSubtaskComposer,
          maxHeight: 360, inline: true)
        addSubview(composer.view)
        inlineComposer = composer
      }
    }

    private func updateAddRow() {
      let visible = !controller.parent.trashed && !controller.quickAddActive
        && !controller.inlineComposerActive && w.canAddSubtask(to: controller.id)
      guard visible else {
        addRow?.removeFromSuperview()
        addRow = nil
        return
      }
      let row: SubtaskAddRowView
      if let existing = addRow {
        row = existing
      } else {
        row = SubtaskAddRowView(frame: .zero)
        row.click = { [weak self] in
          guard let self else { return }
          self.controller.startQuickAdd(for: self.id)
        }
        addSubview(row)
        addRow = row
      }
      row.title = String(localized: "Add subtask")
      row.needsDisplay = true
    }

    private func updateTable() {
      controller.reload()
      let nodes = controller.nodes
      let ids = nodes.map(\.id)
      let width = max(1, bounds.width)
      let props = controller.prefs.visibleProperties
      let tableDirty = width != lastTableWidth
        || controller.nodesGeneration != lastTableGeneration
        || props != lastTableProperties
        || rowHeights.count != nodes.count
      if tableDirty {
        if width != lastHeightWidth || controller.nodesGeneration != lastHeightGeneration
          || props != lastHeightProperties || rowHeights.count != nodes.count {
          lastHeightWidth = width
          lastHeightGeneration = controller.nodesGeneration
          lastHeightProperties = props
          rowHeights = nodes.map { node in
            EmbeddedSubtaskRowLayout.preferredHeight(
              w: w, node: node, prefs: controller.prefs, width: width,
              maxNestedDepth: controller.maxNestedDepth, rtl: userInterfaceLayoutDirection == .rightToLeft)
          }
        }
        lastTableWidth = width
        lastTableGeneration = controller.nodesGeneration
        lastTableProperties = props
      }
      let sameIDs = ids == tableIDs
      if sameIDs {
        if tableDirty {
          table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<rowHeights.count))
          refreshVisibleRows()
        } else {
          updateSelectionOnRows()
        }
      } else if tableIDs.isEmpty {
        tableIDs = ids
        table.reloadData()
      } else if applyIncrementalTableChange(from: tableIDs, to: ids) {
        tableIDs = ids
        refreshVisibleRows()
      } else {
        tableIDs = ids
        table.reloadData()
      }
      let total = (0..<controller.nodes.count).reduce(0) { $0 + effectiveRowHeight(at: $1) }
      scroll.frame.size.width = width
      scroll.frame.size.height = total
      table.frame.size.width = width
      table.frame.size.height = total
    }

    private func applyIncrementalTableChange(from old: [UUID], to new: [UUID]) -> Bool {
      guard table.numberOfRows == old.count else { return false }
      if new.count > old.count {
        var inserted = IndexSet()
        var oldIndex = 0
        for index in new.indices {
          if oldIndex < old.count, new[index] == old[oldIndex] {
            oldIndex += 1
          } else {
            inserted.insert(index)
          }
        }
        guard oldIndex == old.count, !inserted.isEmpty else { return false }
        table.beginUpdates()
        table.insertRows(at: inserted, withAnimation: [])
        table.endUpdates()
        return true
      }
      if new.count < old.count {
        var removed = IndexSet()
        var newIndex = 0
        for index in old.indices {
          if newIndex < new.count, old[index] == new[newIndex] {
            newIndex += 1
          } else {
            removed.insert(index)
          }
        }
        guard newIndex == new.count, !removed.isEmpty else { return false }
        table.beginUpdates()
        table.removeRows(at: removed, withAnimation: [])
        table.endUpdates()
        return true
      }
      return false
    }

    private func refreshVisibleRows() {
      table.enumerateAvailableRowViews { [weak self] rowView, row in
        guard let self, let cell = rowView.view(atColumn: 0) as? EmbeddedSubtaskRow,
          self.controller.nodes.indices.contains(row)
        else { return }
        self.configure(cell, nodeIndex: row)
      }
    }

    private func configure(_ cell: EmbeddedSubtaskRow, nodeIndex: Int) {
      let nodes = controller.nodes
      guard nodes.indices.contains(nodeIndex) else { return }
      let node = nodes[nodeIndex]
      let selected = w.selecting && w.selection.contains(node.task.id)
      cell.onOpen = { [weak self] task in self?.open(task) }
      cell.onToggleExpand = { [weak self] node in
        guard let self else { return }
        if self.controller.prefs.nested && node.depth < self.controller.maxNestedDepth {
          self.controller.toggleExpanded(node.task.id)
        } else {
          self.open(node.task)
        }
      }
      cell.onToggleSelection = { [weak self] task in
        self?.controller.toggleSelection(for: task)
      }
      cell.onContextMenu = { [weak self] row, point in
        self?.contextMenu(for: node.task, from: row, at: point)
      }
      cell.onDropTargetChanged = { [weak self] targetID, sourceID in
        self?.setDropTarget(targetID, sourceID: sourceID)
      }
      cell.dragScopeProvider = { [weak self] in self?.dragScope }
      let suppressed = isSourceSuppressed(node)
      let dropGap = dropTargetID == node.id ? dropGapHeight : 0
      cell.configure(
        w: w, node: node, prefs: controller.prefs,
        maxNestedDepth: controller.maxNestedDepth,
        width: max(1, table.bounds.width), isSelecting: w.selecting,
        isSelected: selected, rowIndex: nodeIndex,
        dropGap: dropGap, suppressed: suppressed,
        dragEnabled: controller.prefs.ordering == .manual && !controller.parent.trashed)
    }

    private func updateSelectionOnRows() {
      guard tableIDs.count == controller.nodes.count else { return }
      table.enumerateAvailableRowViews { [weak self] rowView, row in
        guard let self, let cell = rowView.view(atColumn: 0) as? EmbeddedSubtaskRow,
          self.controller.nodes.indices.contains(row)
        else { return }
        let task = self.controller.nodes[row].task
        let selected = self.w.selecting && self.w.selection.contains(task.id)
        cell.updateSelection(selecting: self.w.selecting, selected: selected)
      }
    }

    // MARK: Layout

    override var intrinsicContentSize: NSSize {
      let width = bounds.width > 0 ? bounds.width : 420
      let height = preferredHeight(for: width)
      return NSSize(width: NSView.noIntrinsicMetric, height: height)
    }

    func preferredHeight(for width: CGFloat) -> CGFloat {
      controller.reload()
      updateHeader()
      return layoutContent(width: max(1, width), apply: false)
    }

    private func layoutContent(width: CGFloat, apply: Bool) -> CGFloat {
      let w = max(1, width)
      // Ensure heights are current for this width before measuring.
      let props = controller.prefs.visibleProperties
      if w != lastHeightWidth || controller.nodesGeneration != lastHeightGeneration
        || props != lastHeightProperties || rowHeights.count != controller.nodes.count {
        lastHeightWidth = w
        lastHeightGeneration = controller.nodesGeneration
        lastHeightProperties = props
        rowHeights = controller.nodes.map { node in
          EmbeddedSubtaskRowLayout.preferredHeight(
            w: self.w, node: node, prefs: controller.prefs, width: w,
            maxNestedDepth: controller.maxNestedDepth, rtl: userInterfaceLayoutDirection == .rightToLeft)
        }
      }
      var y: CGFloat = 0
      if !header.isHidden {
        if apply { header.frame = CGRect(x: 0, y: y, width: w, height: SubtaskRowGeometry.headerHeight) }
        y += SubtaskRowGeometry.headerHeight + 2
      }
      let tableHeight = (0..<controller.nodes.count).reduce(0) { $0 + effectiveRowHeight(at: $1) }
      if apply {
        scroll.frame = CGRect(x: 0, y: y, width: w, height: tableHeight)
        table.frame.size.width = w
        table.frame.size.height = tableHeight
      }
      y += tableHeight
      if let quickAddView {
        let height = quickAddView.preferredHeight(forWidth: w)
        if apply {
          quickAddView.frame = CGRect(x: 0, y: y + (tableHeight > 0 ? 2 : 0),
            width: w, height: height)
        }
        y += height + (tableHeight > 0 ? 2 : 0)
      }
      if let inlineComposer {
        let size: CGSize
        if let sized = inlineComposer.view as? NativePresentationSized {
          size = sized.presentationSize(forWidth: w, maxHeight: 360)
        } else {
          size = CGSize(width: w, height: max(120, inlineComposer.view.fittingSize.height))
        }
        let height = max(120, ceil(size.height))
        if apply {
          let frame = CGRect(x: 0, y: y + (y > 0 ? 4 : 0), width: w, height: height)
          if inlineComposer.view.frame != frame {
            inlineComposer.view.frame = frame
            inlineComposer.view.layoutSubtreeIfNeeded()
          }
        }
        y += height + (y > 0 ? 4 : 0)
      }
      if let addRow {
        if apply { addRow.frame = CGRect(x: 0, y: y + (y > 0 ? 2 : 0),
          width: w, height: SubtaskRowGeometry.addRowHeight) }
        y += SubtaskRowGeometry.addRowHeight + (y > 0 ? 2 : 0)
      }
      contentHeight = y
      return y
    }

    override func layout() {
      super.layout()
      controller.reload()
      if bounds.width > 0, (bounds.width != lastTableWidth
        || controller.nodesGeneration != lastTableGeneration
        || controller.prefs.visibleProperties != lastTableProperties
        || tableIDs.count != controller.nodes.count) {
        updateTable()
      }
      let height = layoutContent(width: bounds.width, apply: true)
      if abs(height - lastPublishedHeight) > 0.5 {
        lastPublishedHeight = height
        invalidateIntrinsicContentSize()
        scheduleParentLayout()
      }
    }

    private func scheduleParentLayout() {
      guard !pendingLayoutNotification else { return }
      pendingLayoutNotification = true
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        self.pendingLayoutNotification = false
        var ancestor: NSView? = self.superview
        while let current = ancestor {
          current.needsLayout = true
          ancestor = current.superview
        }
      }
    }

    // MARK: Menus

    private func displayActions() -> [BoardAction] {
      func mark(_ selected: Bool) -> String? { selected ? "checkmark" : nil }
      let ordering = BoardAction(String(localized: "Sort"), "arrow.up.arrow.down",
        children: SubtaskOrdering.allCases.map { option in
          BoardAction(option.title, mark(controller.prefs.ordering == option)) {
            [weak self] in
            self?.controller.updatePreferences { $0.ordering = option }
          }
        })
      let completed = BoardAction(String(localized: "Completed"), "checkmark.circle",
        children: SubtaskCompletedVisibility.allCases.map { option in
          BoardAction(option.title, mark(controller.prefs.completed == option)) {
            [weak self] in
            self?.controller.updatePreferences { $0.completed = option }
          }
        })
      let nested = BoardAction(String(localized: "Nested subtasks"), "list.indent",
        selected: controller.prefs.nested) {
        [weak self] in
        self?.controller.updatePreferences { $0.nested.toggle() }
      }
      let properties = BoardAction(String(localized: "Display properties"), "slider.horizontal.3",
        children: SubtaskDisplayPreferences.configurableKeys.map { key in
          BoardAction(SubtaskDisplayPreferences.propertyTitle(key),
            mark(controller.prefs.visibleProperties.contains(key))) {
            [weak self] in
            self?.controller.updatePreferences { prefs in
              var visible = prefs.visibleProperties
              if visible.contains(key) { visible.remove(key) } else { visible.insert(key) }
              prefs.visibleProperties = visible
            }
          }
        })
      return [ordering, completed, nested, properties]
    }

    private func showDisplayMenu(from view: NSView, at point: CGPoint? = nil) {
      guard let window, window.interaction.permits(.activate, view) != false else { return }
      let menu = TaskMenuItem.menu(displayActions()) { _ in }
      let location = point ?? CGPoint(x: 0, y: view.isFlipped ? view.bounds.maxY : view.bounds.minY)
      menu.popUp(positioning: nil, at: location, in: view)
    }

    private func contextMenu(for task: Todo, from row: EmbeddedSubtaskRow, at point: CGPoint) -> NSMenu? {
      guard let window, window.interaction.permits(.activate, row) != false else { return nil }
      let selection = BoardAction(
        w.selection.contains(task.id) ? String(localized: "Deselect") : String(localized: "Select"),
        "checkmark.square"
      ) { [weak self] in
        self?.controller.toggleSelection(for: task)
      }
      let commands = BoardCommands(w: w, row: task, targets: [task])
      var actions = commands.menu(up: nil, down: nil, selection: selection)
      actions.insert(BoardAction(String(localized: "Open"), "arrow.right") { [weak self] in
        self?.open(task)
      }, at: 0)
      if !task.trashed {
        var add = BoardAction(String(localized: "Add subtask"), "plus.circle",
          enabled: w.canAddSubtask(to: task.id)) { [weak self] in
          guard let self else { return }
          self.controller.expand(task.id)
          self.controller.startQuickAdd(for: task.id)
        }
        if !add.enabled { add.disabledReason = TaskList.taskDepthHint }
        actions.insert(add, at: min(2, actions.count))
      }
      return TaskMenuItem.menu(actions) { [weak self, weak row] key in
        guard let self, let row, let current = self.w.item(task.id) else { return }
        let panel = BoardCommands(w: self.w, row: current, targets: [current]).editor(key)
        self.panel?.close()
        self.panel = panel
        panel.closed = { [weak self, weak panel] in
          guard let self, self.panel === panel else { return }
          self.panel = nil
        }
        panel.show(from: row, rect: CGRect(origin: point, size: CGSize(width: 1, height: 1)))
      }
    }

    override func rightMouseDown(with event: NSEvent) {
      showDisplayMenu(from: self, at: convert(event.locationInWindow, from: nil))
    }
  }

  #if TASKS && os(macOS)
  extension TaskSubtasksSection: TaskDetailSection {}
  #endif

  @MainActor final class SubtaskTableScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
      if let next = nextResponder { next.scrollWheel(with: event) }
      else { super.scrollWheel(with: event) }
    }
  }

  extension TaskSubtasksSection: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { tableIDs.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
      effectiveRowHeight(at: row)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
      let key = NSUserInterfaceItemIdentifier("embedded-subtask-row")
      let cell = tableView.makeView(withIdentifier: key, owner: self) as? EmbeddedSubtaskRow
        ?? EmbeddedSubtaskRow(frame: .zero)
      cell.identifier = key
      configure(cell, nodeIndex: row)
      return cell
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }
  }

  @MainActor final class SubtaskSectionHeaderView: NSView {
    private let label = NSTextField(labelWithString: String(localized: "Subtasks"))
    private let optionsButton = BoardButton("", symbol: "ellipsis") {}
    var onDisplayOptions: ((NSView) -> Void)?
    override var isFlipped: Bool { true }
    override init(frame: NSRect) {
      super.init(frame: frame)
      label.font = HaruTypography.sectionCaption
      label.textColor = HaruColors.textSecondary
      addSubview(label)
      optionsButton.haruTip = HaruTooltipContent(title: String(localized: "Subtask display options"))
      optionsButton.setAccessibilityLabel(String(localized: "Subtask display options"))
      optionsButton.click = { [weak self] in
        guard let self else { return }
        self.onDisplayOptions?(self.optionsButton)
      }
      addSubview(optionsButton)
    }
    required init?(coder: NSCoder) { nil }
    func configure(prefs: SubtaskDisplayPreferences) {
      label.stringValue = String(localized: "Subtasks")
    }
    override func layout() {
      super.layout()
      let height = bounds.height
      label.frame = CGRect(x: 0, y: (height - 18) / 2,
        width: max(0, bounds.width - 28), height: 18)
      optionsButton.frame = CGRect(x: max(0, bounds.width - 24), y: (height - 24) / 2, width: 24, height: 24)
    }
  }

  @MainActor final class SubtaskAddRowView: NSButton {
    var click: (() -> Void)?
    override var isFlipped: Bool { true }
    private var tracking: NSTrackingArea?
    private var hovered = false
    override init(frame: NSRect) {
      super.init(frame: frame)
      isBordered = false
      title = String(localized: "Add subtask")
      setButtonType(.momentaryChange)
      target = self
      action = #selector(activate)
      focusRingType = .none
      setAccessibilityLabel(String(localized: "Add subtask"))
    }
    required init?(coder: NSCoder) { nil }
    @objc private func activate() { click?() }
    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      let area = NSTrackingArea(rect: .zero,
        options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
        owner: self, userInfo: nil)
      tracking = area
      addTrackingArea(area)
    }
    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }
    override func draw(_ dirtyRect: NSRect) {
      if hovered {
        HaruColors.surfaceSelected.withAlphaComponent(0.35).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
      }
      let axisY = bounds.midY
      let text = title as NSString
      let font = HaruTypography.body
      let textHeight = ceil(font.ascender - font.descender + font.leading)
      let attributes: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: HaruColors.textSecondary,
      ]
      text.draw(at: CGPoint(x: SubtaskRowGeometry.titleX, y: axisY - textHeight / 2), withAttributes: attributes)
      let size: CGFloat = 11
      let plusRect = CGRect(x: (SubtaskRowGeometry.accessoryWidth - size) / 2,
        y: axisY - size / 2, width: size, height: size)
      if let symbol = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: size, weight: .medium)
          .applying(.init(paletteColors: [NSColor.secondaryLabelColor]))) {
        symbol.draw(in: plusRect, from: .zero, operation: .sourceOver, fraction: 1,
          respectFlipped: true, hints: nil)
      }
    }
  }

#else

  private enum SubtaskRowLayoutAllocation {
    struct Candidate {
      let preferred: CGFloat
      let minimum: CGFloat
      let importance: Int
      var continuous = false
      var intermediate: CGFloat?
    }

    static func allocate(_ candidates: [Candidate], span: CGFloat, title: CGFloat,
      editing: Bool, gap: CGFloat = 8) -> [CGFloat] {
      let protected = min(title, max(120, span * 0.4))
      var remaining = max(0, span - protected)
      var widths = Array(repeating: CGFloat.zero, count: candidates.count)
      let order = candidates.indices.sorted { candidates[$0].importance > candidates[$1].importance }
      func reserve(_ i: Int) {
        let minimum = candidates[i].minimum
        guard minimum > 0, minimum + gap <= remaining else { return }
        widths[i] = minimum
        remaining -= minimum + gap
      }
      func expand(_ i: Int, to desired: CGFloat) {
        guard widths[i] > 0 else { return }
        let extra = desired - widths[i]
        guard extra > 0, extra <= remaining || candidates[i].continuous else { return }
        let increase = min(remaining, extra)
        widths[i] += increase
        remaining -= increase
      }
      for i in order where candidates[i].importance >= 60 { reserve(i) }
      for i in order where candidates[i].importance >= 90 {
        expand(i, to: candidates[i].intermediate ?? candidates[i].preferred)
      }
      for i in order where candidates[i].importance < 60 { reserve(i) }
      for i in order {
        expand(i, to: candidates[i].preferred)
        if let step = candidates[i].intermediate { expand(i, to: step) }
      }
      return widths
    }
  }

  // MARK: - Native iOS Inline Input

  @MainActor final class SubtaskCompletionField: UIView, UITextFieldDelegate {
    final class Field: UITextField {
      weak var owner: SubtaskCompletionField?
      override func paste(_ sender: Any?) {
        if let owner, owner.handlePaste() { return }
        super.paste(sender)
      }
      override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if let owner, owner.handlePresses(presses) { return }
        super.pressesBegan(presses, with: event)
      }
    }

    let field = Field()
    var completionController: TaskCompletionController?
    var onTextChange: ((String) -> Void)?
    var onReturn: (() -> Void)?
    var onCommandReturn: (() -> Void)?
    var onShiftCommandReturn: (() -> Void)?
    var onEscape: (() -> Void)?
    var onPasteLines: (([String]) -> Void)?
    var placeholder: String = "" {
      didSet {
        field.placeholder = placeholder
        field.accessibilityLabel = placeholder
      }
    }
    var font: UIFont = HaruTypography.body {
      didSet { field.font = font }
    }
    private var lastFocusNonce = -1
    private var awaitingInitialFocus = false

    override init(frame: CGRect) {
      super.init(frame: frame)
      field.owner = self
      field.borderStyle = .none
      field.backgroundColor = .clear
      field.textColor = HaruColors.textPrimary
      field.font = font
      field.delegate = self
      field.addTarget(self, action: #selector(editingChanged), for: .editingChanged)
      field.accessibilityLabel = placeholder
      addSubview(field)
    }
    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
      super.layoutSubviews()
      field.frame = bounds
    }
    override func didMoveToWindow() {
      super.didMoveToWindow()
      if window != nil, awaitingInitialFocus {
        awaitingInitialFocus = false
        focusNow()
      }
    }

    var text: String {
      get { field.text ?? "" }
      set { setText(newValue) }
    }
    func setText(_ value: String) {
      guard field.markedTextRange == nil, field.text != value else { return }
      field.text = value
    }
    func focus(focusNonce: Int) {
      guard lastFocusNonce != focusNonce else { return }
      lastFocusNonce = focusNonce
      if window != nil {
        focusNow()
      } else {
        awaitingInitialFocus = true
      }
    }
    func focusNow() {
      DispatchQueue.main.async { [weak self] in
        guard let self, self.window != nil else { return }
        self.field.becomeFirstResponder()
        let end = self.field.endOfDocument
        self.field.selectedTextRange = self.field.textRange(from: end, to: end)
      }
    }

    private func currentSelection() -> NSRange {
      guard let range = field.selectedTextRange else { return NSRange(location: 0, length: 0) }
      let start = field.offset(from: field.beginningOfDocument, to: range.start)
      let end = field.offset(from: field.beginningOfDocument, to: range.end)
      return NSRange(location: start, length: max(0, end - start))
    }

    private func caretRect() -> CGRect {
      let position = field.selectedTextRange?.start ?? field.endOfDocument
      return field.caretRect(for: position)
    }

    private func editorAdapter() -> TaskTitleEditorAdapter {
      TaskTitleEditorAdapter(
        snapshot: { [weak self] in
          guard let self else { return nil }
          return TaskTitleEditorSnapshot(
            text: self.field.text ?? "",
            selection: self.currentSelection(),
            isComposing: self.field.markedTextRange != nil
          )
        },
        replace: { [weak self] range, replacement in
          guard let self, self.field.markedTextRange == nil,
            let start = self.field.position(from: self.field.beginningOfDocument, offset: range.location),
            let end = self.field.position(from: start, offset: range.length),
            let textRange = self.field.textRange(from: start, to: end)
          else { return false }
          self.field.replace(textRange, withText: replacement)
          if let caret = self.field.position(from: start, offset: (replacement as NSString).length) {
            self.field.selectedTextRange = self.field.textRange(from: caret, to: caret)
          }
          self.onTextChange?(self.field.text ?? "")
          return true
        },
        undoManager: { [weak self] in self?.field.undoManager }
      )
    }

    @objc private func editingChanged() {
      let value = field.text ?? ""
      let composing = field.markedTextRange != nil
      if !composing, let onPasteLines, value.contains(where: { $0 == "\n" || $0 == "\r" }) {
        let lines = value.components(separatedBy: .newlines)
          .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
          .filter { !$0.isEmpty }
        if lines.count > 1 {
          completionController?.dismiss()
          field.text = lines[0]
          onTextChange?(lines[0])
          onPasteLines(lines)
          return
        }
      }
      if !composing { onTextChange?(value) }
      completionController?.titleFieldDidChange(
        text: value,
        selection: currentSelection(),
        isComposing: composing,
        anchorRect: caretRect(),
        in: field,
        editor: editorAdapter()
      )
    }

    func handlePaste() -> Bool {
      guard field.markedTextRange == nil, let onPasteLines,
        let string = UIPasteboard.general.string else { return false }
      let lines = string.components(separatedBy: .newlines)
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
      guard lines.count > 1 else { return false }
      completionController?.dismiss()
      field.text = lines[0]
      onTextChange?(lines[0])
      onPasteLines(lines)
      return true
    }

    func handlePresses(_ presses: Set<UIPress>) -> Bool {
      guard field.markedTextRange == nil, presses.count == 1,
        let key = presses.first?.key else { return false }
      let mods = key.modifierFlags.intersection([.command, .shift, .alternate, .control])
      switch key.keyCode {
      case .keyboardEscape where mods.isEmpty:
        if completionController?.titleFieldHandleKey(.escape) == true { return true }
        onEscape?()
        return true
      case .keyboardReturnOrEnter where mods.contains(.command):
        completionController?.titleFieldDidEndEditing()
        if mods.contains(.shift), let onShiftCommandReturn {
          onShiftCommandReturn()
        } else if let onCommandReturn {
          onCommandReturn()
        } else { return false }
        return true
      case .keyboardTab where mods.isEmpty:
        return completionController?.titleFieldHandleKey(.tab) ?? false
      case .keyboardUpArrow where mods.isEmpty:
        return completionController?.titleFieldHandleKey(.up) ?? false
      case .keyboardDownArrow where mods.isEmpty:
        return completionController?.titleFieldHandleKey(.down) ?? false
      default:
        return false
      }
    }

    func textFieldDidChangeSelection(_ textField: UITextField) {
      let composing = field.markedTextRange != nil
      completionController?.titleFieldSelectionDidChange(
        text: field.text ?? "",
        selection: currentSelection(),
        isComposing: composing
      )
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
      guard field.markedTextRange == nil else { return false }
      if completionController?.titleFieldHandleKey(.enter) == true { return false }
      onReturn?()
      return false
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
      completionController?.titleFieldDidEndEditing()
    }
  }

  // MARK: - iOS Row Controls

  @MainActor final class SubtaskRowSurface: UIView {
    weak var owner: EmbeddedSubtaskRow?
    override init(frame: CGRect) {
      super.init(frame: frame)
      backgroundColor = .clear
      isOpaque = false
    }
    required init?(coder: NSCoder) { nil }
    override func draw(_ rect: CGRect) {
      owner?.drawRowSurface(in: bounds)
    }
  }

  @MainActor final class SubtaskTitleControl: UIControl {
    private let label = UILabel()
    override init(frame: CGRect) {
      super.init(frame: frame)
      label.numberOfLines = 0
      label.lineBreakMode = .byWordWrapping
      label.font = HaruTypography.body
      label.adjustsFontForContentSizeCategory = true
      label.isUserInteractionEnabled = false
      addSubview(label)
      isAccessibilityElement = true
      accessibilityTraits = .button
    }
    required init?(coder: NSCoder) { nil }
    override func layoutSubviews() {
      super.layoutSubviews()
      label.frame = bounds
    }
    func configure(text: String, strike: Bool, color: UIColor, rtl: Bool) {
      let style = NSMutableParagraphStyle()
      style.lineBreakMode = .byWordWrapping
      style.alignment = rtl ? .right : .natural
      var attributes: [NSAttributedString.Key: Any] = [
        .font: HaruTypography.body,
        .foregroundColor: color,
        .paragraphStyle: style,
      ]
      if strike { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
      label.attributedText = NSAttributedString(string: text, attributes: attributes)
      accessibilityLabel = text
    }
    override func accessibilityActivate() -> Bool {
      sendActions(for: .touchUpInside)
      return true
    }
  }

  @MainActor final class SubtaskDisclosureControl: UIControl {
    private var countText = ""
    private var showsCount = false
    private var expanded = false
    private var canToggle = true

    override init(frame: CGRect) {
      super.init(frame: frame)
      backgroundColor = .clear
      isAccessibilityElement = true
      accessibilityTraits = .button
    }
    required init?(coder: NSCoder) { nil }

    func configure(countText: String, showsCount: Bool, expanded: Bool, canToggle: Bool,
      taskName: String, done: Int, total: Int) {
      self.countText = countText
      self.showsCount = showsCount
      self.expanded = expanded
      self.canToggle = canToggle
      let copy = subtaskDisclosureLabel(taskName: taskName, done: done, total: total,
        canToggle: canToggle, expanded: expanded)
      accessibilityLabel = copy.label
      accessibilityHint = copy.hint
      accessibilityValue = expanded ? String(localized: "Expanded") : String(localized: "Collapsed")
      setNeedsDisplay()
    }
    override var isHighlighted: Bool { didSet { setNeedsDisplay() } }
    override func accessibilityActivate() -> Bool {
      sendActions(for: .touchUpInside)
      return true
    }
    override func draw(_ rect: CGRect) {
      let showChevron = !showsCount
      if showChevron {
        let config = UIImage.SymbolConfiguration(pointSize: 8, weight: .regular)
        guard let image = UIImage(systemName: "arrowtriangle.right.fill", withConfiguration: config)?
          .withTintColor(.tertiaryLabel, renderingMode: .alwaysOriginal) else { return }
        let size = image.size
        let target = CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
          width: size.width, height: size.height)
        if expanded, let context = UIGraphicsGetCurrentContext() {
          context.saveGState()
          context.translateBy(x: target.midX, y: target.midY)
          context.rotate(by: .pi / 2)
          image.draw(in: CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height))
          context.restoreGState()
        } else {
          image.draw(in: target)
        }
      } else {
        let font = UIFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        let text = NSAttributedString(string: countText, attributes: [
          .font: font, .foregroundColor: UIColor.tertiaryLabel,
        ])
        let size = text.size()
        text.draw(at: CGPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
      }
    }
  }

  @MainActor final class SubtaskAddRowControl: UIControl {
    var click: (() -> Void)?
    private let plus = UIImageView()
    private let label = UILabel()
    override init(frame: CGRect) {
      super.init(frame: frame)
      backgroundColor = .clear
      let config = UIImage.SymbolConfiguration(pointSize: 11, weight: .medium)
      plus.image = UIImage(systemName: "plus", withConfiguration: config)?
        .withTintColor(.secondaryLabel, renderingMode: .alwaysOriginal)
      plus.contentMode = .center
      plus.isUserInteractionEnabled = false
      label.text = String(localized: "Add subtask")
      label.font = HaruTypography.body
      label.adjustsFontForContentSizeCategory = true
      label.textColor = HaruColors.textSecondary
      label.isUserInteractionEnabled = false
      addSubview(plus)
      addSubview(label)
      addTarget(self, action: #selector(activate), for: .touchUpInside)
      isAccessibilityElement = true
      accessibilityTraits = .button
      accessibilityLabel = String(localized: "Add subtask")
    }
    required init?(coder: NSCoder) { nil }
    @objc private func activate() { click?() }
    override func layoutSubviews() {
      super.layoutSubviews()
      plus.frame = CGRect(x: 0, y: (bounds.height - 24) / 2, width: SubtaskRowGeometry.accessoryWidth, height: 24)
      label.frame = CGRect(x: SubtaskRowGeometry.titleX, y: 0,
        width: max(0, bounds.width - SubtaskRowGeometry.titleX), height: bounds.height)
    }
    override func accessibilityActivate() -> Bool {
      sendActions(for: .touchUpInside)
      return true
    }
    override var isHighlighted: Bool {
      didSet {
        backgroundColor = isHighlighted ? HaruColors.surfaceSelected.withAlphaComponent(0.35) : .clear
      }
    }
  }

  // MARK: - Embedded Subtask Row (iOS)

  @MainActor final class EmbeddedSubtaskRow: UIView, UIContextMenuInteractionDelegate, UIDropInteractionDelegate {
    private let surface = SubtaskRowSurface(frame: .zero)
    private let titleControl = SubtaskTitleControl(frame: .zero)
    private let disclosureControl = SubtaskDisclosureControl(frame: .zero)
    private var completionButton: TaskCompletionButton?
    private let selectionButton = UIButton(type: .system)
    private weak var w: TaskList?
    private(set) var node: SubtaskDisplayNode?
    private var prefs = SubtaskDisplayPreferences()
    private var rowLayout = EmbeddedSubtaskRowLayout()
    private var rowTask: Todo?
    private var isSelecting = false
    private var isSelected = false
    private var lastCompletionSignature = ""
    private var contextInteraction: UIContextMenuInteraction?
    private var dragSource: NativeDragSource?
    private var dropInteraction: UIDropInteraction?
    private var dragEnabled = false
    private(set) var isDropTarget = false

    var onOpen: ((Todo) -> Void)?
    var onToggleExpand: ((SubtaskDisplayNode) -> Void)?
    var onToggleSelection: ((Todo) -> Void)?
    var menuProvider: ((Todo) -> UIMenu?)?
    var onDropTargetChanged: ((UUID?, UUID?) -> Void)?
    var dragScopeProvider: (() -> DropPresentationID?)?

    override init(frame: CGRect) {
      super.init(frame: frame)
      backgroundColor = .clear
      surface.owner = self
      addSubview(surface)
      surface.addSubview(titleControl)
      surface.addSubview(disclosureControl)
      surface.addSubview(selectionButton)
      titleControl.addTarget(self, action: #selector(openTask), for: .touchUpInside)
      disclosureControl.addTarget(self, action: #selector(toggleExpand), for: .touchUpInside)
      selectionButton.setImage(UIImage(systemName: "square"), for: .normal)
      selectionButton.tintColor = .secondaryLabel
      selectionButton.addTarget(self, action: #selector(toggleSelection), for: .touchUpInside)
      let interaction = UIContextMenuInteraction(delegate: self)
      addInteraction(interaction)
      contextInteraction = interaction
      let source = NativeDragSource(view: self, enabled: false,
        payload: { [weak self] in self?.rowTask?.referenceText ?? "" },
        onBegin: { [weak self] in
          guard let self, let task = self.rowTask else { return }
          let size = self.surface.bounds.size
          DragSessionCoordinator.shared.beginTaskDrag(
            ids: [task.id],
            itemHeight: size.height,
            itemWidth: size.width,
            sourceKind: .listRow,
            sourceScope: self.dragScopeProvider?()
          )
        },
        onEnd: { [weak self] committed in
          DragSessionCoordinator.shared.endDrag(committed: committed)
          self?.onDropTargetChanged?(nil, nil)
        })
      dragSource = source
      let drop = UIDropInteraction(delegate: self)
      addInteraction(drop)
      dropInteraction = drop
      isAccessibilityElement = false
    }
    required init?(coder: NSCoder) { nil }

    @objc private func openTask() {
      guard let task = rowTask else { return }
      onOpen?(task)
    }
    @objc private func toggleExpand() {
      guard let node else { return }
      onToggleExpand?(node)
    }
    @objc private func toggleSelection() {
      guard let task = rowTask else { return }
      onToggleSelection?(task)
    }

    func configure(
      w: TaskList,
      node: SubtaskDisplayNode,
      prefs: SubtaskDisplayPreferences,
      maxNestedDepth: Int,
      width: CGFloat,
      isSelecting: Bool,
      isSelected: Bool,
      dragEnabled: Bool,
      isDropTarget: Bool
    ) {
      self.w = w
      self.node = node
      self.prefs = prefs
      self.isSelecting = isSelecting
      self.isSelected = isSelected
      self.dragEnabled = dragEnabled
      self.isDropTarget = isDropTarget
      self.rowTask = node.task
      dragSource?.enabled = dragEnabled
      dragSource?.dragInteraction?.isEnabled = dragEnabled
      let task = node.task
      let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
      let rowHeight = EmbeddedSubtaskRowLayout.preferredHeight(
        w: w, node: node, prefs: prefs, width: width, maxNestedDepth: maxNestedDepth, rtl: rtl)
      let indent = CGFloat(max(0, node.depth)) * SubtaskRowGeometry.indent
      let contentWidth = max(1, width - indent)
      surface.frame = CGRect(x: indent, y: 0, width: contentWidth, height: rowHeight)
      rowLayout = EmbeddedSubtaskRowLayout.compute(
        w: w, node: node, prefs: prefs, contentWidth: contentWidth,
        maxNestedDepth: maxNestedDepth, rtl: rtl)

      let closed = task.completed != nil || task.canceled != nil
      titleControl.configure(text: task.name, strike: closed,
        color: closed || task.title.isEmpty ? .secondaryLabel : .label, rtl: rtl)
      titleControl.frame = rowLayout.titleFrame
      let summary = rowLayout.chips.map(\.accessibility).filter { !$0.isEmpty }.joined(separator: ", ")
      titleControl.accessibilityHint = summary.isEmpty ? nil : summary

      let state = w.statePresentation(for: task)
      let signature = "\(task.id.uuidString)|\(state.symbol)|\(state.isWorkflow)"
      if completionButton == nil || lastCompletionSignature != signature {
        completionButton?.removeFromSuperview()
        let button = TaskCompletionButton(w: w, row: task, size: 16)
        button.frame = rowLayout.completionFrame
        surface.addSubview(button)
        surface.sendSubviewToBack(button)
        completionButton = button
        lastCompletionSignature = signature
      }
      if let completionButton {
        completionButton.setImage(UIImage(systemName: state.symbol,
          withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .regular)), for: .normal)
        completionButton.tintColor = state.tint
        completionButton.isEnabled = !task.trashed && !w.isReadOnly(task.id)
        completionButton.accessibilityLabel = state.accessibilityLabel
        completionButton.frame = rowLayout.completionFrame
      }

      if let frame = rowLayout.disclosureFrame {
        disclosureControl.isHidden = false
        disclosureControl.frame = frame
        disclosureControl.configure(countText: rowLayout.disclosureCountText,
          showsCount: rowLayout.showsDisclosureCount, expanded: node.isExpanded,
          canToggle: rowLayout.canToggleDisclosure, taskName: task.name,
          done: node.directDone, total: node.directTotal)
      } else {
        disclosureControl.isHidden = true
      }

      selectionButton.frame = rowLayout.selectionFrame
      updateSelectionButton()
      if let blocked = rowLayout.blockedChip {
        surface.setHaruTooltip(HaruTooltipContent(title: blocked.tooltip ?? blocked.title))
      } else {
        surface.setHaruTooltip(nil)
      }
      surface.setNeedsDisplay()
      setNeedsLayout()
    }

    func updateSelection(selecting: Bool, selected: Bool) {
      isSelecting = selecting
      isSelected = selected
      updateSelectionButton()
      surface.setNeedsDisplay()
    }

    private func updateSelectionButton() {
      let selected = isSelected
      selectionButton.isHidden = !(isSelecting || selected)
      let name = rowTask?.name ?? ""
      selectionButton.setImage(UIImage(systemName: selected ? "checkmark.square.fill" : "square",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .regular)), for: .normal)
      selectionButton.tintColor = selected ? Kind.tasks.tint : .secondaryLabel
      selectionButton.accessibilityLabel = selected
        ? String(localized: "Deselect \(name)") : String(localized: "Select \(name)")
      selectionButton.isSelected = selected
    }

    func drawRowSurface(in bounds: CGRect) {
      guard rowTask != nil else { return }
      if isSelected {
        Kind.tasks.tint.withAlphaComponent(0.11).setFill()
        UIBezierPath(roundedRect: bounds, cornerRadius: 6).fill()
      }
      if isDropTarget {
        Kind.tasks.tint.withAlphaComponent(0.14).setFill()
        UIBezierPath(roundedRect: bounds, cornerRadius: 6).fill()
        Kind.tasks.tint.setFill()
        UIBezierPath(rect: CGRect(x: 2, y: 0, width: max(0, bounds.width - 4), height: 2)).fill()
      }
      for chip in rowLayout.chips {
        switch chip.kind {
        case .blocked:
          guard let blocked = rowLayout.blockedChip, let context = UIGraphicsGetCurrentContext() else { continue }
          let config = UIImage.SymbolConfiguration(pointSize: 11, weight: .medium)
          if let image = UIImage(systemName: blocked.symbol, withConfiguration: config)?
            .withTintColor(HaruColors.statusOverdue, renderingMode: .alwaysOriginal)
          {
            let size = image.size
            image.draw(in: CGRect(x: chip.frame.midX - size.width / 2,
              y: chip.frame.midY - size.height / 2, width: size.width, height: size.height))
          }
          _ = context
        case .priority(let glyph):
          let size: CGFloat = 12
          let rect = CGRect(x: chip.frame.midX - size / 2, y: chip.frame.midY - size / 2,
            width: size, height: size)
          if let context = UIGraphicsGetCurrentContext() {
            context.saveGState()
            context.translateBy(x: rect.minX, y: rect.minY)
            context.setFillColor(glyph.color.cgColor)
            context.addPath(glyph.path(in: CGRect(origin: .zero, size: rect.size)))
            context.fillPath()
            context.restoreGState()
          }
        case .labels(let colors):
          let dot: CGFloat = 6
          var x = chip.frame.minX
          for color in colors {
            let rect = CGRect(x: x, y: chip.frame.midY - dot / 2, width: dot, height: dot)
            (color ?? UIColor.tertiaryLabel).setFill()
            UIBezierPath(ovalIn: rect).fill()
            x += dot + 3
          }
        case .text(let text, let font, let color, let truncate):
          let style = NSMutableParagraphStyle()
          style.lineBreakMode = truncate ? .byTruncatingTail : .byClipping
          style.alignment = effectiveUserInterfaceLayoutDirection == .rightToLeft ? .right : .left
          let attributed = NSAttributedString(string: text, attributes: [
            .font: font, .foregroundColor: color, .paragraphStyle: style,
          ])
          let height = ceil(attributed.size().height)
          attributed.draw(with: CGRect(x: chip.frame.minX, y: chip.frame.midY - height / 2,
            width: chip.frame.width, height: height),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
        }
      }
    }

    private func droppedSource(_ session: UIDropSession) -> Todo? {
      guard let w else { return nil }
      if let payload = DragSessionCoordinator.shared.localPayload {
        return w.droppedTasks(from: [payload]).first
      }
      if let id = DragSessionCoordinator.shared.activeTaskIDs.first, let task = w.item(id) {
        return task
      }
      return nil
    }

    private func validDropSource(_ source: Todo?) -> Todo? {
      guard dragEnabled, let task = rowTask, let w, let source,
        source.id != task.id, !source.trashed, !task.trashed,
        !w.isDescendant(task.id, ofAny: [source.id])
      else { return nil }
      return source
    }

    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
      guard dragEnabled, !(rowTask?.trashed ?? true) else { return false }
      return session.canLoadObjects(ofClass: NSString.self) || session.canLoadObjects(ofClass: NSURL.self)
    }

    func dropInteraction(_ interaction: UIDropInteraction,
      sessionDidUpdate session: UIDropSession) -> UIDropProposal {
      guard let task = rowTask else { return UIDropProposal(operation: .cancel) }
      if DragSessionCoordinator.shared.localPayload != nil || !DragSessionCoordinator.shared.activeTaskIDs.isEmpty {
        guard let source = validDropSource(droppedSource(session)) else {
          onDropTargetChanged?(nil, nil)
          return UIDropProposal(operation: .forbidden)
        }
        onDropTargetChanged?(task.id, source.id)
        return UIDropProposal(operation: .move)
      }
      guard session.canLoadObjects(ofClass: NSString.self) || session.canLoadObjects(ofClass: NSURL.self)
      else {
        onDropTargetChanged?(nil, nil)
        return UIDropProposal(operation: .forbidden)
      }
      return UIDropProposal(operation: .copy)
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidExit session: UIDropSession) {
      onDropTargetChanged?(nil, nil)
    }
    func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnd session: UIDropSession) {
      onDropTargetChanged?(nil, nil)
    }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
      defer { onDropTargetChanged?(nil, nil) }
      guard let task = rowTask, let w else { return }
      if DragSessionCoordinator.shared.localPayload != nil || !DragSessionCoordinator.shared.activeTaskIDs.isEmpty {
        guard let source = validDropSource(droppedSource(session)) else { return }
        _ = w.reorderSubtask(source, relativeTo: task, reparent: false)
        return
      }
      let targetID = task.id
      session.loadObjects(ofClass: NSString.self) { [weak self] objects in
        DispatchQueue.main.async {
          guard let self, let w = self.w, let target = w.item(targetID) else { return }
          let strings = objects.compactMap { $0 as? String }
          guard let source = w.droppedTasks(from: strings).first,
            source.id != target.id, !source.trashed, !target.trashed,
            !w.isDescendant(target.id, ofAny: [source.id])
          else { return }
          _ = w.reorderSubtask(source, relativeTo: target, reparent: false)
        }
      }
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
      configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
      guard let task = rowTask else { return nil }
      return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
        self?.menuProvider?(task) ?? UIMenu(children: [])
      }
    }
  }

  @MainActor private final class EmbeddedSubtaskCell: UITableViewCell {
    let row = EmbeddedSubtaskRow(frame: .zero)
    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      backgroundColor = .clear
      contentView.backgroundColor = .clear
      selectionStyle = .none
      contentView.addSubview(row)
    }
    required init?(coder: NSCoder) { nil }
    override func layoutSubviews() {
      super.layoutSubviews()
      row.frame = contentView.bounds
    }
  }

  // MARK: - Row Layout Calculation (iOS)

  @MainActor private struct EmbeddedSubtaskRowLayout {
    enum ChipKind {
      case priority(TaskPriorityGlyph)
      case labels([UIColor?])
      case text(String, UIFont, UIColor, Bool)
      case blocked
    }
    struct Chip {
      let kind: ChipKind
      let frame: CGRect
      let accessibility: String
    }
    struct BlockedChip {
      let title: String
      let symbol: String
      let tooltip: String?
    }

    var rowHeight: CGFloat = SubtaskRowGeometry.minHeight
    var titleFrame: CGRect = .zero
    var disclosureFrame: CGRect?
    var completionFrame: CGRect = .zero
    var selectionFrame: CGRect = .zero
    var chips: [Chip] = []
    var blockedChip: BlockedChip?
    var disclosureCountText = ""
    var showsDisclosureCount = false
    var canToggleDisclosure = false

    static func preferredHeight(
      w: TaskList, node: SubtaskDisplayNode, prefs: SubtaskDisplayPreferences,
      width: CGFloat, maxNestedDepth: Int, rtl: Bool
    ) -> CGFloat {
      let indent = CGFloat(max(0, node.depth)) * SubtaskRowGeometry.indent
      let contentWidth = max(1, width - indent)
      return compute(w: w, node: node, prefs: prefs, contentWidth: contentWidth,
        maxNestedDepth: maxNestedDepth, rtl: rtl).rowHeight
    }

    static func compute(
      w: TaskList, node: SubtaskDisplayNode, prefs: SubtaskDisplayPreferences,
      contentWidth: CGFloat, maxNestedDepth: Int, rtl: Bool
    ) -> EmbeddedSubtaskRowLayout {
      let task = node.task
      let visible = prefs.visibleProperties
      let font = HaruTypography.body
      let captionFont = UIFont.systemFont(ofSize: 11, weight: .regular)
      let digitsFont = UIFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
      let identifierFont = UIFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
      let lineHeight = ceil(font.lineHeight)
      let titleX = SubtaskRowGeometry.titleX

      struct ChipSpec {
        let kind: ChipKind
        let width: CGFloat
        let importance: Int
        let accessibility: String
      }
      var specs = [ChipSpec]()
      if visible.contains(.priority) {
        let glyph = TaskPriorityGlyph(priority: task.priority)
        specs.append(ChipSpec(kind: .priority(glyph), width: 14, importance: 80,
          accessibility: String(localized: "Priority: \(glyph.title)")))
      }
      if visible.contains(.identifier), let identifier = w.catalog.identifier(for: task) {
        let width = min(100, textWidth(identifier, font: identifierFont))
        specs.append(ChipSpec(kind: .text(identifier, identifierFont, HaruColors.textTertiary, true),
          width: width, importance: 40, accessibility: String(localized: "Identifier: \(identifier)")))
      }
      if visible.contains(.blocked), let condition = w.availability(for: task) {
        let tooltip = w.blockedTooltipDetail(for: task)
        specs.append(ChipSpec(kind: .blocked, width: 14, importance: 95,
          accessibility: tooltip ?? condition.title))
      }
      if visible.contains(.labels) {
        let tags = Array(w.labelPrefix(for: task).prefix(2))
        if !tags.isEmpty {
          let dot: CGFloat = 6
          let width = CGFloat(tags.count) * dot + CGFloat(max(0, tags.count - 1)) * 3
          specs.append(ChipSpec(kind: .labels(tags.map(\.tint)), width: width, importance: 65,
            accessibility: tags.map(\.name).joined(separator: ", ")))
        }
      }
      if visible.contains(.project), let pid = task.collectionID {
        let name = w.catalog.label(pid)
        if !name.isEmpty {
          let width = min(140, textWidth(name, font: captionFont))
          specs.append(ChipSpec(kind: .text(name, captionFont, HaruColors.textTertiary, true),
            width: width, importance: 75, accessibility: String(localized: "Source list: \(name)")))
        }
      }
      if visible.contains(.estimate), let duration = task.estimate {
        let text = subtaskFormatDuration(duration)
        let width = textWidth(text, font: digitsFont)
        specs.append(ChipSpec(kind: .text(text, digitsFont, HaruColors.textSecondary, false),
          width: width, importance: 50, accessibility: String(localized: "Duration: \(text)")))
      }
      if visible.contains(.date), let presentation = task.taskDate {
        let text = presentation.label
        let width = min(224, textWidth(text, font: digitsFont))
        specs.append(ChipSpec(kind: .text(text, digitsFont, subtaskDateColor(task: task, presentation: presentation), true),
          width: width, importance: 90, accessibility: String(localized: "Due date: \(text)")))
      }

      let disclosureWidth: CGFloat = node.hasChildren
        ? (visible.contains(.subtasks) ? TaskDisclosureMetrics.width(for: "\(node.directDone)/\(node.directTotal)") : 24)
        : 0
      let disclosureReserve = node.hasChildren ? disclosureWidth + SubtaskRowGeometry.disclosureGap : 0
      let trailingRight = max(titleX, contentWidth - SubtaskRowGeometry.selectionLane - SubtaskRowGeometry.trailingInset)
      let span = max(0, trailingRight - titleX - disclosureReserve)
      let intrinsicTitle = textWidth(task.name, font: font)
      let candidates = specs.map {
        SubtaskRowLayoutAllocation.Candidate(preferred: $0.width, minimum: $0.width, importance: $0.importance)
      }
      let widths = SubtaskRowLayoutAllocation.allocate(candidates, span: span, title: intrinsicTitle,
        editing: false, gap: SubtaskRowGeometry.propertyGap)
      var placed: [(ChipSpec, CGRect)] = []
      var cursor = trailingRight
      for index in specs.indices.reversed() {
        let width = widths[index]
        guard width > 0 else { continue }
        let frame = CGRect(x: cursor - width, y: 0, width: width, height: SubtaskRowGeometry.chipHeight)
        placed.append((specs[index], frame))
        cursor = frame.minX - SubtaskRowGeometry.propertyGap
      }
      placed.reverse()
      let maxTitleWidth = max(1, cursor - titleX - disclosureReserve)
      let titleWidth = max(1, min(intrinsicTitle, maxTitleWidth))
      let titleHeight = ceil((task.name as NSString).boundingRect(
        with: CGSize(width: titleWidth, height: CGFloat.greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading],
        attributes: [.font: font], context: nil).height)
      let multiline = titleHeight > lineHeight + 1
      let rowHeight = max(SubtaskRowGeometry.minHeight,
        multiline ? titleHeight + 8 : SubtaskRowGeometry.minHeight)
      let titleY = multiline ? 4 : max(0, (rowHeight - titleHeight) / 2)
      let firstLineCenter = titleY + lineHeight / 2

      var result = EmbeddedSubtaskRowLayout()
      result.rowHeight = rowHeight
      result.titleFrame = CGRect(x: titleX, y: titleY, width: titleWidth, height: titleHeight)
      result.completionFrame = CGRect(x: 0, y: firstLineCenter - 12, width: 24, height: 24)
      result.selectionFrame = CGRect(x: contentWidth - SubtaskRowGeometry.selectionLane,
        y: firstLineCenter - 12, width: 24, height: 24)
      if node.hasChildren {
        result.disclosureFrame = CGRect(
          x: titleX + titleWidth + SubtaskRowGeometry.disclosureGap,
          y: firstLineCenter - 10, width: disclosureWidth, height: 20)
        result.disclosureCountText = "\(node.directDone)/\(node.directTotal)"
        result.showsDisclosureCount = visible.contains(.subtasks)
        result.canToggleDisclosure = prefs.nested && node.depth < maxNestedDepth
      }
      for (spec, raw) in placed {
        var frame = raw
        frame.origin.y = firstLineCenter - frame.height / 2
        if case .blocked = spec.kind, let actual = w.availability(for: task) {
          result.blockedChip = BlockedChip(title: actual.title, symbol: actual.symbol,
            tooltip: w.blockedTooltipDetail(for: task))
        }
        result.chips.append(Chip(kind: spec.kind, frame: frame, accessibility: spec.accessibility))
      }
      if rtl {
        func mirror(_ rect: CGRect) -> CGRect {
          CGRect(x: contentWidth - rect.maxX, y: rect.minY, width: rect.width, height: rect.height)
        }
        result.titleFrame = mirror(result.titleFrame)
        result.completionFrame = mirror(result.completionFrame)
        result.selectionFrame = mirror(result.selectionFrame)
        if let disclosure = result.disclosureFrame { result.disclosureFrame = mirror(disclosure) }
        result.chips = result.chips.map { Chip(kind: $0.kind, frame: mirror($0.frame), accessibility: $0.accessibility) }
      }
      return result
    }

    private static func textWidth(_ string: String, font: UIFont) -> CGFloat {
      ceil((string as NSString).size(withAttributes: [.font: font]).width)
    }
  }

  // MARK: - Quick Add View (iOS)

  @MainActor final class SubtaskQuickAddView: UIView {
    private let field = SubtaskCompletionField(frame: .zero)
    private let completion = TaskCompletionController()
    private let accessory = UIImageView()
    private let expandButton = UIButton(type: .system)
    private let cancelButton = UIButton(type: .system)
    private let nestedLabel = UILabel()
    private let clearParentButton = UIButton(type: .system)
    private let confirmLabel = UILabel()
    private let createButton = UIButton(type: .system)
    private let keepButton = UIButton(type: .system)
    private var pendingContext = TaskCreationContext()
    private var hasPendingContext = false
    private var completionLibrary: TaskList?
    private var completionParentID: UUID?
    private var depth = 0
    private var nestedTitle: String?
    private var pendingTitles: [String] = []

    var onTextChange: ((String) -> Void)?
    var onSubmitAndContinue: ((TaskCreationContext?) -> Void)?
    var onSubmitAndExit: ((TaskCreationContext?) -> Void)?
    var onCancel: (() -> Void)?
    var onExpand: (() -> Void)?
    var onClearParent: (() -> Void)?
    var onCreateMultiline: (() -> Void)?
    var onKeepAsOne: (() -> Void)?
    var onPasteLines: (([String]) -> Void)?

    override init(frame: CGRect) {
      super.init(frame: frame)
      backgroundColor = .clear
      accessory.image = UIImage(systemName: "circle", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .regular))?
        .withTintColor(.tertiaryLabel, renderingMode: .alwaysOriginal)
      accessory.contentMode = .center
      accessory.isUserInteractionEnabled = false
      addSubview(accessory)
      addSubview(field)
      for button in [expandButton, cancelButton, clearParentButton] {
        button.tintColor = .secondaryLabel
      }
      expandButton.setImage(UIImage(systemName: "arrow.up.left.and.arrow.down.right",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .medium)), for: .normal)
      expandButton.accessibilityLabel = String(localized: "Expand subtask composer")
      expandButton.addAction(UIAction { [weak self] _ in self?.onExpand?() }, for: .touchUpInside)
      cancelButton.setImage(UIImage(systemName: "xmark",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .medium)), for: .normal)
      cancelButton.accessibilityLabel = String(localized: "Cancel subtask creation")
      cancelButton.addAction(UIAction { [weak self] _ in self?.onCancel?() }, for: .touchUpInside)
      clearParentButton.setImage(UIImage(systemName: "xmark.circle.fill",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .regular)), for: .normal)
      clearParentButton.accessibilityLabel = String(localized: "Use main task as parent")
      clearParentButton.addAction(UIAction { [weak self] _ in self?.onClearParent?() }, for: .touchUpInside)
      addSubview(expandButton)
      addSubview(cancelButton)
      addSubview(nestedLabel)
      addSubview(clearParentButton)

      nestedLabel.font = HaruTypography.supporting
      nestedLabel.textColor = HaruColors.textSecondary
      nestedLabel.lineBreakMode = .byTruncatingTail
      addSubview(confirmLabel)
      confirmLabel.font = HaruTypography.supporting
      confirmLabel.textColor = HaruColors.textSecondary
      confirmLabel.lineBreakMode = .byTruncatingTail
      confirmLabel.textAlignment = .left
      for button in [createButton, keepButton] {
        button.titleLabel?.font = HaruTypography.compactControlMedium
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.setTitleColor(HaruColors.textPrimary, for: .normal)
        addSubview(button)
      }
      createButton.addAction(UIAction { [weak self] _ in self?.onCreateMultiline?() }, for: .touchUpInside)
      keepButton.addAction(UIAction { [weak self] _ in self?.onKeepAsOne?() }, for: .touchUpInside)

      field.placeholder = String(localized: "Subtask title")
      field.font = HaruTypography.body
      field.onTextChange = { [weak self] text in self?.onTextChange?(text) }
      field.onReturn = { [weak self] in
        guard let self else { return }
        self.onSubmitAndContinue?(self.consumeContext())
      }
      field.onCommandReturn = { [weak self] in
        guard let self else { return }
        self.onSubmitAndExit?(self.consumeContext())
      }
      field.onEscape = { [weak self] in self?.onCancel?() }
      field.onPasteLines = { [weak self] lines in
        guard let self else { return }
        self.field.completionController?.dismiss()
        self.onTextChange?(lines.first ?? "")
        self.onPasteLines?(lines)
      }
    }
    required init?(coder: NSCoder) { nil }

    private func consumeContext() -> TaskCreationContext? {
      defer {
        pendingContext = TaskCreationContext()
        hasPendingContext = false
        completion.dismiss()
      }
      return hasPendingContext ? pendingContext : nil
    }

    func configure(
      w: TaskList,
      parent: Todo,
      text: String,
      focusNonce: Int,
      depth: Int,
      nestedTitle: String?,
      pendingTitles: [String]
    ) {
      if completionLibrary !== w || completionParentID != parent.id {
        completionLibrary = w
        completionParentID = parent.id
        pendingContext = TaskCreationContext()
        hasPendingContext = false
        completion.configure(library: w, excludingTaskID: parent.id, enableDuplicates: false) {
          [weak self] action in
          guard let self else { return nil }
          return TaskCompletionController.prepareAction(
            action,
            from: self.pendingContext,
            apply: { [weak self] context in
              self?.pendingContext = context
              self?.hasPendingContext = context != TaskCreationContext()
            },
            in: w
          )
        }
        completion.prepare()
      }
      self.depth = depth
      self.nestedTitle = nestedTitle
      self.pendingTitles = pendingTitles
      field.completionController = completion
      field.setText(text)
      field.focus(focusNonce: focusNonce)
      nestedLabel.text = nestedTitle.map { String(localized: "Subtask of \($0)") }
      nestedLabel.isHidden = nestedTitle == nil
      clearParentButton.isHidden = nestedTitle == nil
      let count = pendingTitles.count
      confirmLabel.text = count > 1 ? String(localized: "Create \(count) subtasks?") : nil
      confirmLabel.isHidden = count <= 1
      createButton.setTitle(count > 1 ? String(localized: "Create \(count)") : nil, for: .normal)
      createButton.isHidden = count <= 1
      keepButton.setTitle(count > 1 ? String(localized: "Keep as one") : nil, for: .normal)
      keepButton.isHidden = count <= 1
      setNeedsLayout()
      setNeedsDisplay()
    }

    private var nestedRowHeight: CGFloat { nestedTitle == nil ? 0 : 20 }
    private var nestedGap: CGFloat { nestedTitle == nil ? 0 : 4 }
    private var confirmRowHeight: CGFloat { pendingTitles.count > 1 ? 40 : 0 }
    private var confirmGap: CGFloat { pendingTitles.count > 1 ? 6 : 0 }
    private let quickRowHeight: CGFloat = 36

    func preferredHeight(forWidth width: CGFloat) -> CGFloat {
      nestedRowHeight + nestedGap + quickRowHeight + confirmGap + confirmRowHeight
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let width = bounds.width
      let indent = CGFloat(max(0, depth)) * SubtaskRowGeometry.indent
      var y: CGFloat = 0
      if nestedTitle != nil {
        let clearWidth: CGFloat = 24
        clearParentButton.frame = CGRect(x: width - clearWidth, y: 0, width: clearWidth, height: 20)
        nestedLabel.frame = CGRect(x: indent + SubtaskRowGeometry.titleX, y: 2,
          width: max(0, clearParentButton.frame.minX - 4 - (indent + SubtaskRowGeometry.titleX)), height: 16)
        y += nestedRowHeight + nestedGap
      }
      let contentX = indent
      let contentWidth = max(1, width - contentX)
      accessory.frame = CGRect(x: contentX, y: y + (quickRowHeight - 24) / 2, width: 24, height: 24)
      cancelButton.frame = CGRect(x: contentX + contentWidth - 32, y: y + 2, width: 32, height: 32)
      expandButton.frame = CGRect(x: cancelButton.frame.minX - 4 - 32, y: y + 2, width: 32, height: 32)
      let fieldX = contentX + SubtaskRowGeometry.titleX
      field.frame = CGRect(x: fieldX, y: y + 2,
        width: max(40, expandButton.frame.minX - 6 - fieldX), height: 32)
      y += quickRowHeight
      if pendingTitles.count > 1 {
        y += confirmGap
        let confirmWidth = max(1, contentWidth - 16)
        let keepSize = keepButton.sizeThatFits(CGSize(width: 200, height: 32))
        let createSize = createButton.sizeThatFits(CGSize(width: 200, height: 32))
        let keepW = max(72, ceil(keepSize.width) + 12)
        let createW = max(64, ceil(createSize.width) + 12)
        let createX = contentX + contentWidth - 8 - createW
        createButton.frame = CGRect(x: createX, y: y + 4, width: createW, height: 32)
        keepButton.frame = CGRect(x: createX - 6 - keepW, y: y + 4, width: keepW, height: 32)
        confirmLabel.frame = CGRect(x: contentX + 8, y: y + 4,
          width: max(1, keepButton.frame.minX - 6 - (contentX + 8)), height: 32)
        _ = confirmWidth
      }
    }

    override func draw(_ rect: CGRect) {
      let width = bounds.width
      let indent = CGFloat(max(0, depth)) * SubtaskRowGeometry.indent
      let contentX = indent
      let contentWidth = max(1, width - contentX)
      var y = nestedTitle == nil ? 0 : nestedRowHeight + nestedGap
      let quickRect = CGRect(x: contentX, y: y, width: contentWidth, height: quickRowHeight)
      HaruColors.surfaceSelected.withAlphaComponent(0.35).setFill()
      UIBezierPath(roundedRect: quickRect, cornerRadius: 6).fill()
      y += quickRowHeight
      if pendingTitles.count > 1 {
        y += confirmGap
        let confirmRect = CGRect(x: contentX, y: y, width: contentWidth, height: confirmRowHeight)
        HaruColors.surfaceSelected.withAlphaComponent(0.6).setFill()
        UIBezierPath(roundedRect: confirmRect, cornerRadius: 8).fill()
      }
    }
  }

  // MARK: - Header (iOS)

  @MainActor final class SubtaskSectionHeaderView: UIView {
    private let label = UILabel()
    private let optionsButton = UIButton(type: .system)
    override init(frame: CGRect) {
      super.init(frame: frame)
      label.text = String(localized: "Subtasks")
      label.font = HaruTypography.sectionCaption
      label.textColor = HaruColors.textSecondary
      addSubview(label)
      optionsButton.setImage(UIImage(systemName: "ellipsis",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .medium)), for: .normal)
      optionsButton.tintColor = HaruColors.textSecondary
      optionsButton.accessibilityLabel = String(localized: "Subtask display options")
      optionsButton.showsMenuAsPrimaryAction = true
      addSubview(optionsButton)
    }
    required init?(coder: NSCoder) { nil }
    func updateMenu(_ menu: UIMenu) {
      optionsButton.menu = menu
    }
    override func layoutSubviews() {
      super.layoutSubviews()
      label.frame = CGRect(x: 0, y: (bounds.height - 18) / 2, width: max(0, bounds.width - 36), height: 18)
      optionsButton.frame = CGRect(x: max(0, bounds.width - 32), y: (bounds.height - 32) / 2,
        width: 32, height: 32)
    }
  }

  // MARK: - TaskSubtasksSection (iOS)

  @MainActor final class TaskSubtasksSection: UIView, UITableViewDataSource, UITableViewDelegate {
    private let w: TaskList
    private let id: UUID
    private let open: (Todo) -> Void
    private let controller: SubtaskSectionController
    private let header = SubtaskSectionHeaderView(frame: .zero)
    private let table = UITableView(frame: .zero, style: .plain)
    private var quickAddView: SubtaskQuickAddView?
    private var inlineComposer: TaskComposerView?
    private var inlineComposerParent: UIViewController?
    private var addRow: SubtaskAddRowControl?
    private var observations = Set<AnyCancellable>()
    private var attached = false
    private var tableIDs: [UUID] = []
    private var rowHeights: [CGFloat] = []
    private var lastHeightWidth: CGFloat = -1
    private var lastHeightGeneration = -1
    private var lastHeightProperties: Set<TaskPropertyKey> = []
    private var lastTableWidth: CGFloat = -1
    private var lastTableGeneration = -1
    private var lastTableProperties: Set<TaskPropertyKey> = []
    private var contentHeight: CGFloat = 0
    private var lastPublishedHeight: CGFloat = -1
    private var dropTargetID: UUID?
    private var dropSourceID: UUID?

    init(w: TaskList, row: Todo, open: @escaping (Todo) -> Void) {
      self.w = w
      self.id = row.id
      self.open = open
      self.controller = SubtaskSectionController(w: w, row: row)
      super.init(frame: .zero)
      backgroundColor = .clear
      controller.onStateChange = { [weak self] in self?.refresh() }
      setupViews()
      attachObservers()
      refresh()
    }
    required init?(coder: NSCoder) { fatalError("Programmatic subtasks") }

    private func setupViews() {
      addSubview(header)
      table.dataSource = self
      table.delegate = self
      table.backgroundColor = .clear
      table.separatorStyle = .none
      table.isScrollEnabled = false
      table.isUserInteractionEnabled = true
      table.alwaysBounceVertical = false
      table.alwaysBounceHorizontal = false
      table.showsVerticalScrollIndicator = false
      table.contentInset = .zero
      table.contentInsetAdjustmentBehavior = .never
      table.rowHeight = SubtaskRowGeometry.minHeight
      table.estimatedRowHeight = 0
      table.estimatedSectionHeaderHeight = 0
      table.estimatedSectionFooterHeight = 0
      table.tableFooterView = UIView()
      table.tableHeaderView = UIView()
      table.register(EmbeddedSubtaskCell.self, forCellReuseIdentifier: "embedded-subtask-row")
      addSubview(table)
    }

    private var enclosingViewController: UIViewController? {
      var responder: UIResponder? = next
      while let current = responder {
        if let controller = current as? UIViewController { return controller }
        responder = current.next
      }
      return nil
    }

    private func attachObservers() {
      guard !attached else { return }
      attached = true
      w.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in
        self?.refresh()
      }.store(in: &observations)
      let coordinator = w.inlineSubtaskComposer
      coordinator.$isPresented.receive(on: DispatchQueue.main).sink { [weak self] _ in
        self?.refresh()
      }.store(in: &observations)
      coordinator.$inlineParentID.receive(on: DispatchQueue.main).sink { [weak self] _ in
        self?.refresh()
      }.store(in: &observations)
      coordinator.$inlineSurface.receive(on: DispatchQueue.main).sink { [weak self] _ in
        self?.refresh()
      }.store(in: &observations)
    }

    private func detachObservers() {
      attached = false
      observations.removeAll()
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      if window != nil {
        attachObservers()
        refresh()
      }
    }
    override func willMove(toWindow newWindow: UIWindow?) {
      if newWindow == nil {
        cleanupOnDisappear()
        detachObservers()
      }
      super.willMove(toWindow: newWindow)
    }

    private func cleanupOnDisappear() {
      quickAddView?.removeFromSuperview(); quickAddView = nil
      removeInlineComposer()
      controller.cleanupOnDisappear()
    }

    private func removeInlineComposer() {
      guard let composer = inlineComposer else { return }
      composer.viewIfLoaded?.removeFromSuperview()
      composer.willMove(toParent: nil)
      composer.removeFromParent()
      inlineComposer = nil
      inlineComposerParent = nil
    }

    // MARK: Refresh

    private func refresh() {
      controller.reload()
      updateHeader()
      updateQuickAdd()
      updateComposer()
      updateAddRow()
      updateTable()
      setNeedsLayout()
      invalidateIntrinsicContentSize()
    }

    private func updateHeader() {
      let visible = !controller.nodes.isEmpty
      header.isHidden = !visible
      if visible { header.updateMenu(displayMenu()) }
    }

    private func updateQuickAdd() {
      let active = controller.quickAddActive && !controller.inlineComposerActive
        && !controller.parent.trashed && w.canAddSubtask(to: controller.activeQuickAddParent.id)
      guard active else {
        quickAddView?.removeFromSuperview()
        quickAddView = nil
        return
      }
      let view: SubtaskQuickAddView
      if let existing = quickAddView {
        view = existing
      } else {
        view = SubtaskQuickAddView(frame: .zero)
        view.onTextChange = { [weak self] text in self?.controller.quickAddText = text }
        view.onSubmitAndContinue = { [weak self] context in
          _ = self?.controller.commitQuickAdd(keepOpen: true, overrides: context)
        }
        view.onSubmitAndExit = { [weak self] context in
          _ = self?.controller.commitQuickAdd(keepOpen: false, overrides: context)
        }
        view.onCancel = { [weak self] in self?.controller.cancelQuickAdd() }
        view.onExpand = { [weak self] in self?.controller.expandQuickAddToFullComposer() }
        view.onClearParent = { [weak self] in self?.controller.setQuickAddTarget(nil) }
        view.onCreateMultiline = { [weak self] in self?.controller.createPendingMultilineSubtasks() }
        view.onKeepAsOne = { [weak self] in self?.controller.keepPendingMultilineAsOne() }
        view.onPasteLines = { [weak self] lines in
          guard let self else { return }
          self.controller.pendingMultilineTitles = lines
          self.controller.onStateChange?()
        }
        addSubview(view)
        quickAddView = view
      }
      view.configure(
        w: w,
        parent: controller.activeQuickAddParent,
        text: controller.quickAddText,
        focusNonce: controller.quickAddFocusNonce,
        depth: controller.quickAddDepth,
        nestedTitle: controller.quickAddNestedParentTitle,
        pendingTitles: controller.pendingMultilineTitles
      )
    }

    private func updateComposer() {
      let active = controller.inlineComposerActive
      guard active else {
        removeInlineComposer()
        return
      }
      guard inlineComposer == nil else { return }
      let composer = TaskComposerView(w: w, coordinator: w.inlineSubtaskComposer,
        maxHeight: 360, inline: true)
      composer.closeAction = { [weak self, weak composer] in
        guard let self, let composer, self.inlineComposer === composer else { return }
        self.removeInlineComposer()
      }
      let parent = enclosingViewController
      if let parent {
        parent.addChild(composer)
        composer.didMove(toParent: parent)
      }
      addSubview(composer.view)
      inlineComposer = composer
      inlineComposerParent = parent
      DispatchQueue.main.async { [weak self, weak composer] in
        guard let self, let composer, self.inlineComposer === composer else { return }
        self.w.inlineSubtaskComposer.focusTitleNonce &+= 1
      }
    }

    private func updateAddRow() {
      let visible = !controller.parent.trashed && !controller.quickAddActive
        && !controller.inlineComposerActive && w.canAddSubtask(to: controller.id)
      guard visible else {
        addRow?.removeFromSuperview()
        addRow = nil
        return
      }
      let row: SubtaskAddRowControl
      if let existing = addRow {
        row = existing
      } else {
        row = SubtaskAddRowControl(frame: .zero)
        row.click = { [weak self] in
          guard let self else { return }
          self.controller.startQuickAdd(for: self.id)
        }
        addSubview(row)
        addRow = row
      }
      row.setNeedsLayout()
    }

    private func updateTable() {
      controller.reload()
      let nodes = controller.nodes
      let ids = nodes.map(\.id)
      let width = max(1, bounds.width)
      let props = controller.prefs.visibleProperties
      let tableDirty = width != lastTableWidth
        || controller.nodesGeneration != lastTableGeneration
        || props != lastTableProperties
        || rowHeights.count != nodes.count
      if tableDirty {
        if width != lastHeightWidth || controller.nodesGeneration != lastHeightGeneration
          || props != lastHeightProperties || rowHeights.count != nodes.count {
          lastHeightWidth = width
          lastHeightGeneration = controller.nodesGeneration
          lastHeightProperties = props
          rowHeights = nodes.map { node in
            EmbeddedSubtaskRowLayout.preferredHeight(
              w: w, node: node, prefs: controller.prefs, width: width,
              maxNestedDepth: controller.maxNestedDepth,
              rtl: effectiveUserInterfaceLayoutDirection == .rightToLeft)
          }
        }
        lastTableWidth = width
        lastTableGeneration = controller.nodesGeneration
        lastTableProperties = props
      }
      let sameIDs = ids == tableIDs
      if sameIDs {
        if tableDirty {
          table.reloadData()
        } else {
          updateVisibleRows()
        }
      } else {
        tableIDs = ids
        table.reloadData()
      }
    }

    private func updateVisibleRows() {
      for cell in table.visibleCells {
        guard let path = table.indexPath(for: cell),
          let cell = cell as? EmbeddedSubtaskCell,
          controller.nodes.indices.contains(path.row) else { continue }
        configure(cell, index: path.row)
      }
    }

    private func setDropTarget(_ targetID: UUID?, sourceID: UUID?) {
      guard dropTargetID != targetID || dropSourceID != sourceID else { return }
      dropTargetID = targetID
      dropSourceID = sourceID
      updateVisibleRows()
    }

    private func configure(_ cell: EmbeddedSubtaskCell, index: Int) {
      let nodes = controller.nodes
      guard nodes.indices.contains(index) else { return }
      let node = nodes[index]
      let row = cell.row
      row.onOpen = { [weak self] task in self?.open(task) }
      row.onToggleExpand = { [weak self] node in
        guard let self else { return }
        if self.controller.prefs.nested && node.depth < self.controller.maxNestedDepth {
          self.controller.toggleExpanded(node.task.id)
        } else {
          self.open(node.task)
        }
      }
      row.onToggleSelection = { [weak self] task in
        self?.controller.toggleSelection(for: task)
      }
      row.menuProvider = { [weak self] task in self?.contextMenu(for: task) }
      row.onDropTargetChanged = { [weak self] targetID, sourceID in
        self?.setDropTarget(targetID, sourceID: sourceID)
      }
      row.dragScopeProvider = { [weak self] in
        guard let self else { return nil }
        return DropPresentationID(paneID: ObjectIdentifier(self.w),
          surface: "subtasks:\(self.id.uuidString)")
      }
      row.configure(
        w: w, node: node, prefs: controller.prefs,
        maxNestedDepth: controller.maxNestedDepth,
        width: max(1, table.bounds.width > 0 ? table.bounds.width : bounds.width),
        isSelecting: w.selecting,
        isSelected: w.selecting && w.selection.contains(node.task.id),
        dragEnabled: controller.prefs.ordering == .manual && !controller.parent.trashed,
        isDropTarget: dropTargetID == node.id
      )
      cell.setNeedsLayout()
    }

    // MARK: Table Data Source

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
      tableIDs.count
    }
    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
      rowHeights.indices.contains(indexPath.row) ? rowHeights[indexPath.row] : SubtaskRowGeometry.minHeight
    }
    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
      let cell = tableView.dequeueReusableCell(withIdentifier: "embedded-subtask-row", for: indexPath)
        as! EmbeddedSubtaskCell
      configure(cell, index: indexPath.row)
      return cell
    }
    func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool { false }

    // MARK: Layout

    override var intrinsicContentSize: CGSize {
      let width = bounds.width > 0 ? bounds.width : 320
      return CGSize(width: UIView.noIntrinsicMetric, height: preferredHeightValue(for: width))
    }
    override func sizeThatFits(_ size: CGSize) -> CGSize {
      CGSize(width: size.width, height: preferredHeightValue(for: max(1, size.width)))
    }
    private func preferredHeightValue(for width: CGFloat) -> CGFloat {
      controller.reload()
      return layoutContent(width: max(1, width), apply: false)
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      if bounds.width > 0, bounds.width != lastTableWidth { updateTable() }
      let height = layoutContent(width: bounds.width, apply: true)
      if abs(height - lastPublishedHeight) > 0.5 {
        lastPublishedHeight = height
        invalidateIntrinsicContentSize()
      }
    }

    private func layoutContent(width: CGFloat, apply: Bool) -> CGFloat {
      let available = max(1, width)
      if controller.nodes.count != rowHeights.count
        || available != lastHeightWidth
        || controller.nodesGeneration != lastHeightGeneration
        || controller.prefs.visibleProperties != lastHeightProperties {
        lastHeightWidth = available
        lastHeightGeneration = controller.nodesGeneration
        lastHeightProperties = controller.prefs.visibleProperties
        rowHeights = controller.nodes.map { node in
          EmbeddedSubtaskRowLayout.preferredHeight(
            w: w, node: node, prefs: controller.prefs, width: available,
            maxNestedDepth: controller.maxNestedDepth,
            rtl: effectiveUserInterfaceLayoutDirection == .rightToLeft)
        }
      }
      var y: CGFloat = 0
      if !header.isHidden {
        if apply { header.frame = CGRect(x: 0, y: y, width: available, height: 32) }
        y += 34
      }
      let tableHeight = rowHeights.reduce(0, +)
      if apply {
        if table.frame != CGRect(x: 0, y: y, width: available, height: tableHeight) {
          table.frame = CGRect(x: 0, y: y, width: available, height: tableHeight)
        }
      }
      y += tableHeight
      if let quickAddView {
        let height = quickAddView.preferredHeight(forWidth: available)
        if apply {
          quickAddView.frame = CGRect(x: 0, y: y + (tableHeight > 0 ? 2 : 0),
            width: available, height: height)
        }
        y += height + (tableHeight > 0 ? 2 : 0)
      }
      if let inlineComposer {
        let height: CGFloat = 360
        if apply {
          let frame = CGRect(x: 0, y: y + (y > 0 ? 4 : 0), width: available, height: height)
          if inlineComposer.view.frame != frame {
            inlineComposer.view.frame = frame
            inlineComposer.view.layoutIfNeeded()
          }
        }
        y += height + (y > 0 ? 4 : 0)
      }
      if let addRow {
        if apply {
          addRow.frame = CGRect(x: 0, y: y + (y > 0 ? 2 : 0),
            width: available, height: SubtaskRowGeometry.addRowHeight)
        }
        y += SubtaskRowGeometry.addRowHeight + (y > 0 ? 2 : 0)
      }
      contentHeight = y
      return y
    }

    // MARK: Menus

    private func displayMenu() -> UIMenu {
      func action(_ title: String, selected: Bool, perform: @escaping () -> Void) -> UIAction {
        UIAction(title: title, state: selected ? .on : .off) { _ in perform() }
      }
      let ordering = UIMenu(title: String(localized: "Sort"), children: SubtaskOrdering.allCases.map { option in
        action(option.title, selected: controller.prefs.ordering == option) { [weak self] in
          self?.controller.updatePreferences { $0.ordering = option }
        }
      })
      let completed = UIMenu(title: String(localized: "Completed"),
        children: SubtaskCompletedVisibility.allCases.map { option in
          action(option.title, selected: controller.prefs.completed == option) { [weak self] in
            self?.controller.updatePreferences { $0.completed = option }
          }
        })
      let nested = UIAction(title: String(localized: "Nested subtasks"),
        state: controller.prefs.nested ? .on : .off) { [weak self] _ in
        self?.controller.updatePreferences { $0.nested.toggle() }
      }
      let properties = UIMenu(title: String(localized: "Display properties"),
        children: SubtaskDisplayPreferences.configurableKeys.map { key in
          action(SubtaskDisplayPreferences.propertyTitle(key),
            selected: controller.prefs.visibleProperties.contains(key)) { [weak self] in
            self?.controller.updatePreferences { prefs in
              var visible = prefs.visibleProperties
              if visible.contains(key) { visible.remove(key) } else { visible.insert(key) }
              prefs.visibleProperties = visible
            }
          }
        })
      return UIMenu(children: [ordering, completed, nested, properties])
    }

    private func contextMenu(for task: Todo) -> UIMenu {
      func action(_ title: String, _ symbol: String, attributes: UIMenuElement.Attributes = [],
        destructive: Bool = false, perform: @escaping () -> Void) -> UIAction {
        var resolved = attributes
        if destructive { resolved.insert(.destructive) }
        return UIAction(title: title, image: UIImage(systemName: symbol),
          attributes: resolved) { _ in perform() }
      }
      if task.trashed {
        return UIMenu(children: [
          action(String(localized: "Open"), "arrow.right") { [weak self] in self?.open(task) },
          action(String(localized: "Restore"), "arrow.uturn.backward") { [weak self] in self?.w.trash(task) },
        ])
      }
      let closed = task.completed != nil || task.canceled != nil
      let selected = w.selection.contains(task.id)
      var items: [UIMenuElement] = [
        action(String(localized: "Open"), "arrow.right") { [weak self] in self?.open(task) },
        action(closed ? String(localized: "Reopen") : String(localized: "Complete"),
          closed ? "arrow.uturn.backward.circle" : "checkmark.circle",
          attributes: task.canceled != nil ? .disabled : []) { [weak self] in self?.w.toggle(task) },
        action(selected ? String(localized: "Deselect") : String(localized: "Select"),
          selected ? "checkmark.square" : "square") { [weak self] in
          self?.controller.toggleSelection(for: task)
        },
      ]
      let canAdd = w.canAddSubtask(to: task.id)
      items.append(action(String(localized: "Add subtask"), "plus",
        attributes: canAdd ? [] : .disabled) { [weak self] in
        guard let self else { return }
        self.controller.expand(task.id)
        self.controller.startQuickAdd(for: task.id)
      })
      items.append(action(String(localized: "Move to…"), "folder") { [weak self] in
        self?.w.present(.move, [task])
      })
      items.append(action(String(localized: "View connections"), "arrow.triangle.branch",
        attributes: task.revision == 0 ? .disabled : []) { [weak self] in
        self?.w.showGraph(task.id)
      })
      items.append(action(String(localized: "Move to Trash"), "trash", destructive: true) { [weak self] in
        self?.w.trash(task)
      })
      return UIMenu(children: items)
    }
  }

#endif
#endif

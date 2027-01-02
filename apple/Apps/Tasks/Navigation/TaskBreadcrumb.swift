import AppKit

extension Todo {
  var breadcrumbSymbol: String {
    canceled != nil ? "xmark.circle" : completed != nil ? "checkmark.circle.fill" : "circle"
  }
}

@MainActor
enum TaskCrumb: Identifiable {
  case list(CollectionRecord)
  case task(Todo)
  case habits
  case inbox
  case scope(Scope)
  case history
  case projects

  nonisolated var id: String {
    switch self {
    case .habits: "scope.habits"
    case .list(let list): "list." + list.id
    case .task(let task): "task." + task.id.uuidString
    case .inbox: "scope.inbox"
    case .scope(let scope): "scope." + scope.rawValue
    case .history: "scope.history"
    case .projects: "scope.projects"
    }
  }

  var title: String {
    switch self {
    case .habits: Scope.habits.label
    case .list(let list): list.name
    case .task(let task): task.name
    case .inbox: Scope.inbox.label
    case .scope(let scope): scope.label
    case .history: String(localized: "History")
    case .projects: String(localized: "Projects")
    }
  }

  var icon: String {
    switch self {
    case .habits: Scope.habits.icon
    case .list(let list): list.listIconName
    case .task(let task): task.breadcrumbSymbol
    case .inbox: Scope.inbox.icon
    case .scope(let scope): scope.icon
    case .history: "book.closed"
    case .projects: "square.stack"
    }
  }

  var tint: NSColor {
    switch self {
    case .habits: Scope.habits.color
    case .list(let list): list.listTintColor
    case .task(let task): task.completed == nil ? .secondaryLabelColor : Kind.tasks.tint
    case .inbox: Scope.inbox.color
    case .scope(let scope): scope.color
    case .history: .secondaryLabelColor
    case .projects: Kind.tasks.tint
    }
  }

  func preview(in w: TaskList) -> HaruTooltipContent {
    switch self {
    case .list(let list):
      var preview = w.listPreview(list)
      preview.preferredPlacement = .bottom
      return preview
    case .task(let task):
      let stage = w.stage(task)
      var facts = [HaruTooltipDetail(label: String(localized: "Status"), value: stage.name, systemImage: stage.symbol)]
      if let list = w.propertyRecord(task.collectionID) {
        facts.append(.init(label: String(localized: "List"), value: list.name, systemImage: list.listIconName))
      }
      return .init(title: task.name, details: facts, preferredPlacement: .bottom)
    default:
      return .init(title: String(localized: "Return to \(title)"), preferredPlacement: .bottom)
    }
  }

  func open(in w: TaskList) {
    let owner = w.sourceLibrary as? TaskList ?? w
    if owner.secondPane != nil { owner.secondaryActive = owner !== w }
    func closeTask() {
      if w.graphFocus != nil { w.returnToGraphTask() }
      w.highlighted = nil
      w.selected = nil
    }
    switch self {
    case .list(let list):
      if w.group == list.id { closeTask() }
      else { w.browse(group: list.id); w.selected = nil }
    case .habits:
      if w.scope == .habits && w.group.isEmpty { closeTask() }
      else { w.browse(.habits) }
    case .inbox:
      if w.scope == .inbox && w.group.isEmpty { closeTask() }
      else { w.browse(.inbox); w.selected = nil }
    case .scope(let scope):
      if w.scope == scope && w.group.isEmpty { closeTask() }
      else { w.browse(scope); w.selected = nil }
    case .history, .projects:
      closeTask()
    case .task(let task):
      if w.graphFocus == task.id { w.returnToGraphTask() }
      else { w.selected = task.id }
    }
  }
}

extension TaskList {
  func breadcrumbAncestors(for row: Todo) -> [TaskCrumb] {
    if let project = currentProject {
      return catalog.listAncestors(of: project.id).map(TaskCrumb.list) + [.list(project)]
    }
    if !group.isEmpty, let list = catalog.activeGroup(group) {
      return catalog.listAncestors(of: list.id).map(TaskCrumb.list) + [.list(list)]
    }
    if paneLayout == .projects { return [.projects] }
    if isHistory { return [.history] }
    if scope == .inbox { return [.inbox] }
    if scope == .habits { return [.habits] }
    if group.isEmpty { return [.scope(scope)] }
    if let id = row.collectionID, let list = catalog.activeGroup(id) {
      return catalog.listAncestors(of: id).map(TaskCrumb.list) + [.list(list)]
    }
    return [.inbox]
  }

  func ownership(of row: Todo) -> [TaskCrumb] {
    breadcrumbAncestors(for: row) + [.task(row)]
  }
}

enum TaskBreadcrumbStyle {
  static let height: CGFloat = 26
  static let horizontalPadding: CGFloat = 6
  static let cornerRadius: CGFloat = 6
  static let maxTextWidth: CGFloat = 116
  static let separatorWidth: CGFloat = 10
  static let separatorStep: CGFloat = 14
  static let gap: CGFloat = 2
  static let identifierFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
  static let crumbFont = NSFont.systemFont(ofSize: 13, weight: .regular)
  static let titleFont = NSFont.systemFont(ofSize: 13, weight: .medium)
  static let crumbColor = NSColor.secondaryLabelColor
  static let crumbHoverColor = NSColor.labelColor
  static let ellipsisConfig = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
  static let separatorImage: NSImage? = NSImage(
    systemSymbolName: "chevron.right", accessibilityDescription: nil
  )?.withSymbolConfiguration(.init(pointSize: 9.5, weight: .semibold))

  static func crumbWidth(_ title: String) -> CGFloat {
    min(
      maxTextWidth + horizontalPadding * 2,
      HeaderPillButton.measureWidth(title: title, font: crumbFont))
  }

  static func ellipsisWidth() -> CGFloat {
    HeaderPillButton.measureWidth(
      title: "", font: crumbFont, leadingSymbol: "ellipsis", leadingConfig: ellipsisConfig)
  }
}

/// Shared typography for every native header control. Mixed-size runs (task
/// identifier at 12pt, task title at 13pt, crumb titles) derive their drawing
/// rects from one baseline so their glyphs sit on the same line.
enum HeaderTextMetrics {
  static func lineHeight(for font: NSFont) -> CGFloat {
    ceil(font.ascender - font.descender + font.leading)
  }

  /// Baseline distance from the top of `bounds` in flipped coordinates.
  static func baseline(in bounds: CGRect, referenceFont: NSFont) -> CGFloat {
    let line = lineHeight(for: referenceFont)
    let top = ((bounds.height - line) / 2).rounded(.toNearestOrAwayFromZero)
    return top + referenceFont.ascender
  }

  static func rect(
    font: NSFont, x: CGFloat, width: CGFloat, baseline: CGFloat
  ) -> CGRect {
    CGRect(
      x: x, y: baseline - font.ascender, width: max(0, width),
      height: lineHeight(for: font))
  }
}

/// Shared SF Symbol rendering for header pills, breadcrumbs and chevrons.
enum HeaderGlyph {
  static let chevronConfig = NSImage.SymbolConfiguration(pointSize: 9.5, weight: .semibold)
  static let chevronSize: CGSize = {
    NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
      .withSymbolConfiguration(chevronConfig)?.size ?? CGSize(width: 9, height: 6)
  }()
  static let leadingGap: CGFloat = 4

  static func configuration(for symbol: String) -> NSImage.SymbolConfiguration {
    NSImage.SymbolConfiguration(
      pointSize: symbol == "ellipsis" ? 12 : 12.5, weight: .medium)
  }

  static func image(
    _ name: String,
    configuration: NSImage.SymbolConfiguration,
    color: NSColor
  ) -> NSImage? {
    let colored = configuration.applying(.init(paletteColors: [color]))
      .applying(.preferringMonochrome())
    return NSImage(systemSymbolName: name, accessibilityDescription: nil)?
      .withSymbolConfiguration(colored)
  }

  /// Draws `name` centered vertically on `centerY` in flipped coordinates.
  @discardableResult
  static func draw(
    _ name: String,
    configuration: NSImage.SymbolConfiguration,
    color: NSColor,
    x: CGFloat,
    centerY: CGFloat
  ) -> CGSize {
    guard let image = image(name, configuration: configuration, color: color) else {
      return .zero
    }
    let size = image.size
    let y = (centerY - size.height / 2).rounded()
    image.draw(in: NSRect(x: x, y: y, width: size.width, height: size.height))
    return size
  }
}

final class TaskBreadcrumbSeparator: NSImageView {
  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    image = TaskBreadcrumbStyle.separatorImage
    imageScaling = .scaleNone
    contentTintColor = .tertiaryLabelColor
    setAccessibilityElement(false)
  }
  required init?(coder: NSCoder) { nil }
  override var isFlipped: Bool { true }
  override var intrinsicContentSize: NSSize {
    NSSize(width: TaskBreadcrumbStyle.separatorWidth, height: 10)
  }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

struct TaskBreadcrumbTextLayout: Equatable {
  let identifier: CGRect
  let title: CGRect
  let baseline: CGFloat
}

final class TaskBreadcrumbTitleControl: NSControl {
  static let identifierGap: CGFloat = 7

  private(set) var titleText = ""
  private(set) var identifierText: String?
  var onClick: (() -> Void)?
  private var hovering = false
  private var trackingArea: NSTrackingArea?
  private var pendingIntrinsicInvalidation: DispatchWorkItem?
  private let identifierFont = TaskBreadcrumbStyle.identifierFont
  private let titleFont = TaskBreadcrumbStyle.titleFont

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    setAccessibilityRole(.button)
  }
  required init?(coder: NSCoder) { nil }

  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { false }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  private func measured(_ text: String, font: NSFont) -> CGFloat {
    ceil((text as NSString).size(withAttributes: [.font: font]).width)
  }
  private var identifierWidth: CGFloat {
    guard let identifierText, !identifierText.isEmpty else { return 0 }
    return measured(identifierText, font: identifierFont)
  }
  private var titleNaturalWidth: CGFloat {
    guard !titleText.isEmpty else { return 0 }
    return measured(titleText, font: titleFont)
  }
  static var chevronWidth: CGFloat { ceil(HeaderGlyph.chevronSize.width) }
  static var trailingReserve: CGFloat {
    TaskBreadcrumbStyle.horizontalPadding + HeaderGlyph.leadingGap + chevronWidth
  }

  override var intrinsicContentSize: NSSize {
    let idWidth = identifierWidth
    let width = TaskBreadcrumbStyle.horizontalPadding + idWidth
      + (idWidth > 0 ? Self.identifierGap : 0) + titleNaturalWidth
      + Self.trailingReserve
    return NSSize(width: ceil(width), height: TaskBreadcrumbStyle.height)
  }
  override func invalidateIntrinsicContentSize() {
    super.invalidateIntrinsicContentSize()
    superview?.needsLayout = true
  }

  func configure(title: String, identifier: String?, deferLayout: Bool = false) {
    guard title != titleText || identifier != identifierText else { return }
    titleText = title
    identifierText = identifier
    let label = [identifier, title].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
    setAccessibilityLabel(String(localized: "Task actions for \(label)"))
    needsDisplay = true
    if !deferLayout {
      pendingIntrinsicInvalidation?.cancel()
      pendingIntrinsicInvalidation = nil
      invalidateIntrinsicContentSize()
      return
    }
    guard pendingIntrinsicInvalidation == nil else { return }
    // Keep live-typing commits inside the frame budget; the header resizes on
    // the next tick without invalidating the surrounding detail hierarchy.
    let work = DispatchWorkItem { [weak self] in
      self?.pendingIntrinsicInvalidation = nil
      self?.invalidateIntrinsicContentSize()
    }
    pendingIntrinsicInvalidation = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.012, execute: work)
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let trackingArea { removeTrackingArea(trackingArea) }
    let area = NSTrackingArea(
      rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
      owner: self, userInfo: nil)
    addTrackingArea(area)
    trackingArea = area
  }
  override func mouseEntered(with event: NSEvent) {
    hovering = true
    needsDisplay = true
  }
  override func mouseExited(with event: NSEvent) {
    hovering = false
    needsDisplay = true
  }
  override func accessibilityPerformPress() -> Bool {
    onClick?()
    return true
  }

  override func mouseDown(with event: NSEvent) {
    onClick?()
  }

  /// Drawing rects shared by `draw` and geometry tests. Identifier and title
  /// derive from one baseline instead of independently centered fixed heights.
  func textLayout(in bounds: CGRect) -> TaskBreadcrumbTextLayout {
    let baseline = HeaderTextMetrics.baseline(in: bounds, referenceFont: titleFont)
    let leading = TaskBreadcrumbStyle.horizontalPadding
    let textRight = bounds.maxX - Self.trailingReserve
    var x = leading
    var identifierRect = CGRect.null
    let idWidth = identifierWidth
    if let identifierText, !identifierText.isEmpty, idWidth > 0 {
      let width = min(idWidth, max(0, textRight - x))
      identifierRect = HeaderTextMetrics.rect(
        font: identifierFont, x: x, width: width, baseline: baseline)
      x += idWidth + Self.identifierGap
    }
    let titleRect = HeaderTextMetrics.rect(
      font: titleFont, x: x, width: max(0, textRight - x), baseline: baseline)
    return TaskBreadcrumbTextLayout(
      identifier: identifierRect, title: titleRect, baseline: baseline)
  }

  override func draw(_ dirtyRect: NSRect) {
    if hovering {
      NSColor.labelColor.withAlphaComponent(0.06).setFill()
      NSBezierPath(
        roundedRect: bounds, xRadius: TaskBreadcrumbStyle.cornerRadius,
        yRadius: TaskBreadcrumbStyle.cornerRadius
      ).fill()
    }
    let chevronX = bounds.maxX - TaskBreadcrumbStyle.horizontalPadding - Self.chevronWidth
    HeaderGlyph.draw(
      "chevron.down", configuration: HeaderGlyph.chevronConfig, color: .secondaryLabelColor,
      x: chevronX, centerY: bounds.midY)

    let layout = textLayout(in: bounds)
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byTruncatingTail
    paragraph.alignment = .left
    if let identifierText, !identifierText.isEmpty, !layout.identifier.isNull,
      layout.identifier.width > 0
    {
      (identifierText as NSString).draw(
        with: layout.identifier, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
        attributes: [
          .font: identifierFont, .foregroundColor: NSColor.secondaryLabelColor,
          .paragraphStyle: paragraph,
        ], context: nil)
    }
    guard !titleText.isEmpty, layout.title.width > 1 else { return }
    (titleText as NSString).draw(
      with: layout.title, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
      attributes: [
        .font: titleFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph,
      ], context: nil)
  }
}

enum TaskBreadcrumbBarTitle: Equatable {
  case none
  case task(id: UUID, title: String, identifier: String?)
  case label(String, interactive: Bool, showsChevron: Bool)
}

struct TaskBreadcrumbBarProgress: Equatable {
  let completed: Int
  let total: Int
  let estimated: Int
  let summary: String
}

/// Persistent breadcrumb + title surface shared by every page. It owns item
/// layout, overflow disclosure, text measurement, separators, chevrons and
/// reusable controls so collection and detail pages never exchange header
/// implementations or vertical alignment rules.
@MainActor
final class TaskBreadcrumbBar: NSView {
  private let w: TaskList
  var onShowAncestors: ((NSView, [TaskCrumb]) -> Void)?
  var onTaskMenu: ((UUID, NSView) -> Void)?
  var onTitleClick: ((NSView) -> Void)?
  /// Shared vertical axis in top-down coordinates, supplied by the owning
  /// navigation bar from `WindowChromeGeometry`.
  var controlCenterY: CGFloat = WindowChrome.barHeight / 2 {
    didSet { if oldValue != controlCenterY { needsLayout = true } }
  }
  var pixelScale: CGFloat = 1 {
    didSet { if oldValue != pixelScale { needsLayout = true } }
  }

  private let taskTitle = TaskBreadcrumbTitleControl(frame: .zero)
  private let plainTitle = HeaderPillButton("")
  private let progressPill = HeaderPillButton("")
  private let ellipsis = HeaderPillButton("")
  private let ellipsisSeparator = TaskBreadcrumbSeparator(frame: .zero)
  private var crumbButtons = [String: HeaderPillButton]()
  private var crumbSeparators = [String: TaskBreadcrumbSeparator]()
  private var lastCrumbs = [TaskCrumb]()
  private var crumbEntries = [(crumb: TaskCrumb, button: HeaderPillButton, separator: TaskBreadcrumbSeparator)]()
  private var titleMode: TaskBreadcrumbBarTitle = .none
  private var progress: TaskBreadcrumbBarProgress?
  private var titleView: NSView?
  private var progressView: HeaderPillButton?
  private var displayedTaskID: UUID?
  private var lastWindowX: CGFloat?

  init(w: TaskList) {
    self.w = w
    super.init(frame: .zero)
    wantsLayer = true
    for view in [taskTitle, plainTitle, progressPill, ellipsis, ellipsisSeparator] as [NSView] {
      view.isHidden = true
      addSubview(view)
    }
    ellipsis.leadingSymbol = "ellipsis"
    ellipsis.showsChevron = false
    ellipsis.isInteractive = true
    ellipsis.font = TaskBreadcrumbStyle.crumbFont
    ellipsis.textColor = TaskBreadcrumbStyle.crumbColor
    ellipsis.setAccessibilityLabel(String(localized: "Show ancestors"))
    ellipsis.haruTip = .init(title: String(localized: "Show ancestors"), preferredPlacement: .bottom)
    ellipsis.click = { [weak self] in
      guard let self else { return }
      self.onShowAncestors?(self.ellipsis, self.lastCrumbs)
    }
  }
  required init?(coder: NSCoder) { nil }

  override var isFlipped: Bool { true }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    needsLayout = true
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if newWindow == nil { lastWindowX = nil }
    super.viewWillMove(toWindow: newWindow)
  }
  override func viewDidHide() {
    super.viewDidHide()
    lastWindowX = nil
  }

  var taskTitleControl: TaskBreadcrumbTitleControl { taskTitle }

  /// Applies a semantic breadcrumb/title snapshot, reusing existing controls.
  func apply(
    crumbs: [TaskCrumb],
    title: TaskBreadcrumbBarTitle,
    progress: TaskBreadcrumbBarProgress?
  ) {
    lastCrumbs = crumbs
    titleMode = title
    self.progress = progress

    var activeCrumbs = Set<String>()
    var entries = [(crumb: TaskCrumb, button: HeaderPillButton, separator: TaskBreadcrumbSeparator)]()
    for crumb in crumbs {
      activeCrumbs.insert(crumb.id)
      let button: HeaderPillButton
      if let existing = crumbButtons[crumb.id] {
        button = existing
      } else {
        let created = HeaderPillButton("")
        created.font = TaskBreadcrumbStyle.crumbFont
        created.textColor = TaskBreadcrumbStyle.crumbColor
        created.leadingSymbol = nil
        created.showsChevron = false
        created.isInteractive = true
        addSubview(created)
        crumbButtons[crumb.id] = created
        button = created
      }
      button.isHidden = false
      if button.title != crumb.title { button.title = crumb.title }
      if button.font != TaskBreadcrumbStyle.crumbFont { button.font = TaskBreadcrumbStyle.crumbFont }
      button.textColor = TaskBreadcrumbStyle.crumbColor
      button.leadingSymbol = nil
      button.showsChevron = false
      button.isInteractive = true
      button.setAccessibilityLabel(crumb.title)
      button.haruTip = crumb.preview(in: w)
      button.click = { [weak self] in
        guard let self else { return }
        crumb.open(in: self.w)
      }
      let separator: TaskBreadcrumbSeparator
      if let existing = crumbSeparators[crumb.id] {
        separator = existing
      } else {
        let created = TaskBreadcrumbSeparator(frame: .zero)
        addSubview(created)
        crumbSeparators[crumb.id] = created
        separator = created
      }
      separator.isHidden = false
      entries.append((crumb, button, separator))
    }
    crumbEntries = entries
    for (id, button) in crumbButtons where !activeCrumbs.contains(id) {
      button.isHidden = true
    }
    for (id, separator) in crumbSeparators where !activeCrumbs.contains(id) {
      separator.isHidden = true
    }

    switch title {
    case .none:
      displayedTaskID = nil
      taskTitle.isHidden = true
      plainTitle.isHidden = true
      titleView = nil
    case .task(let id, let text, let identifier):
      displayedTaskID = id
      plainTitle.isHidden = true
      taskTitle.isHidden = false
      taskTitle.configure(title: text, identifier: identifier, deferLayout: false)
      taskTitle.onClick = { [weak self] in
        guard let self, case .task(let currentID, _, _) = self.titleMode else { return }
        self.onTaskMenu?(currentID, self.taskTitle)
      }
      _ = id
      titleView = taskTitle
    case .label(let text, let interactive, let showsChevron):
      displayedTaskID = nil
      taskTitle.isHidden = true
      plainTitle.isHidden = false
      if plainTitle.title != text { plainTitle.title = text }
      if plainTitle.font != TaskBreadcrumbStyle.titleFont {
        plainTitle.font = TaskBreadcrumbStyle.titleFont
      }
      plainTitle.textColor = .labelColor
      plainTitle.leadingSymbol = nil
      plainTitle.showsChevron = showsChevron
      plainTitle.isInteractive = interactive
      plainTitle.haruTip = nil
      plainTitle.setAccessibilityLabel(text)
      plainTitle.click = { [weak self] in
        guard let self, case .label(_, let interactive, _) = self.titleMode, interactive else { return }
        self.onTitleClick?(self.plainTitle)
      }
      titleView = plainTitle
    }

    if let progress {
      progressPill.isHidden = false
      progressPill.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
      progressPill.textColor = .secondaryLabelColor
      progressPill.leadingSymbol = nil
      progressPill.showsChevron = false
      progressPill.isInteractive = false
      progressPill.click = {}
      progressPill.setAccessibilityLabel(
        String(localized: "\(progress.completed) of \(progress.total) tasks completed today"))
      progressPill.haruTip = .init(title: progress.summary, preferredPlacement: .bottom)
      progressView = progressPill
    } else {
      progressPill.isHidden = true
      progressView = nil
    }
    needsLayout = true
  }

  /// Live title updates during inline editing avoid invalidating the whole
  /// breadcrumb bar on every keystroke.
  func updateLiveTaskTitle(_ title: String, identifier: String?) {
    guard let displayedTaskID, case .task(let id, _, _) = titleMode, id == displayedTaskID else {
      return
    }
    taskTitle.configure(title: title, identifier: identifier, deferLayout: true)
    titleMode = .task(id: id, title: title, identifier: identifier)
  }

  private var titleNaturalWidth: CGFloat {
    if titleView === taskTitle { return taskTitle.intrinsicContentSize.width }
    if let button = titleView as? HeaderPillButton {
      return HeaderPillButton.measureWidth(
        title: button.title, font: button.font ?? TaskBreadcrumbStyle.titleFont,
        showsChevron: button.showsChevron)
    }
    return 0
  }

  override func layout() {
    super.layout()
    let available = max(0, bounds.width)
    guard available > 0 else { return }
    let centerY = controlCenterY
    let crumbWidths = lastCrumbs.map { TaskBreadcrumbStyle.crumbWidth($0.title) }
    let count = lastCrumbs.count
    let ellipsisWidth = TaskBreadcrumbStyle.ellipsisWidth()
    let separatorStep = TaskBreadcrumbStyle.separatorStep
    let titleNatural = titleNaturalWidth

    func trailWidth(_ shown: Int) -> CGFloat {
      guard count > 0 else { return 0 }
      var total: CGFloat = 0
      if shown < count { total += ellipsisWidth + separatorStep }
      for width in crumbWidths.suffix(shown) { total += width + separatorStep }
      return total
    }
    let shownCount: Int
    if count == 0 {
      shownCount = 0
    } else if trailWidth(count) + titleNatural <= available {
      shownCount = count
    } else if count > 1 && trailWidth(1) + titleNatural <= available {
      shownCount = 1
    } else if trailWidth(count) + min(titleNatural, 120) <= available {
      shownCount = count
    } else if count > 1 && trailWidth(1) + min(titleNatural, 120) <= available {
      shownCount = 1
    } else {
      shownCount = 0
    }
    let showEllipsis = count > 0 && shownCount < count
    ellipsis.isHidden = !showEllipsis
    ellipsisSeparator.isHidden = !showEllipsis
    var x: CGFloat = 0
    if showEllipsis {
      ellipsis.frame = HeaderPlacement.frame(
        x: x, centerY: centerY, width: ellipsisWidth, height: TaskBreadcrumbStyle.height,
        scale: pixelScale)
      ellipsisSeparator.frame = HeaderPlacement.frame(
        x: x + ellipsisWidth + TaskBreadcrumbStyle.gap, centerY: centerY,
        width: TaskBreadcrumbStyle.separatorWidth, height: 10, scale: pixelScale)
      x += ellipsisWidth + separatorStep
    }
    let firstVisible = count - shownCount
    for (index, entry) in crumbEntries.enumerated() {
      let visible = index >= firstVisible
      entry.button.isHidden = !visible
      entry.separator.isHidden = !visible
      guard visible else { continue }
      let width = crumbWidths[index]
      entry.button.frame = HeaderPlacement.frame(
        x: x, centerY: centerY, width: width, height: TaskBreadcrumbStyle.height,
        scale: pixelScale)
      entry.separator.frame = HeaderPlacement.frame(
        x: x + width + TaskBreadcrumbStyle.gap, centerY: centerY,
        width: TaskBreadcrumbStyle.separatorWidth, height: 10, scale: pixelScale)
      x += width + separatorStep
    }
    if let titleView {
      let width = min(titleNatural, max(1, available - x - TaskBreadcrumbStyle.horizontalPadding))
      titleView.isHidden = false
      titleView.frame = HeaderPlacement.frame(
        x: x, centerY: centerY, width: max(1, width), height: TaskBreadcrumbStyle.height,
        scale: pixelScale)
      x += max(1, width) + TaskBreadcrumbStyle.horizontalPadding
    }
    if let progressView, let progress {
      let remaining = max(0, available - x - TaskBreadcrumbStyle.horizontalPadding)
      if remaining > 32 {
        let short = "\(progress.completed)/\(progress.total)"
        let text = remaining > 140 && progress.estimated > 0
          ? short + " · " + formatTaskDuration(progress.estimated) : short
        let font = progressView.font ?? NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        let natural = HeaderPillButton.measureWidth(title: text, font: font)
        let width = min(remaining, natural)
        if progressPill.title != text {
          progressPill.title = text
          progressPill.needsDisplay = true
        }
        progressView.isHidden = false
        progressView.frame = HeaderPlacement.frame(
          x: x, centerY: centerY, width: width, height: TaskBreadcrumbStyle.height,
          scale: pixelScale)
      } else {
        progressView.isHidden = true
      }
    }
    slideIfSplitMoved()
  }

  /// The split sidebar animation translates the pane; compensate visible
  /// breadcrumb content so it stays anchored instead of jumping with the pane.
  private func slideIfSplitMoved() {
    guard window != nil else { return }
    let currentWindowX = convert(CGPoint.zero, to: nil).x
    defer { lastWindowX = currentWindowX }
    guard let previous = lastWindowX, abs(previous - currentWindowX) > 0.5,
      window?.isVisible == true, !inLiveResize,
      NSApp.currentEvent?.type != .leftMouseDragged,
      !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    else { return }
    let delta = previous - currentWindowX
    for view in subviews where !view.isHidden {
      view.layer?.slideFromPreviousOrigin(delta)
    }
  }
}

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

final class TaskBreadcrumbTitleControl: NSControl {
  private(set) var titleText = ""
  private(set) var identifierText: String?
  var onClick: (() -> Void)?
  private var hovering = false
  private var trackingArea: NSTrackingArea?
  private var pendingIntrinsicInvalidation: DispatchWorkItem?
  private let identifierFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
  private let titleFont = NSFont.systemFont(ofSize: 13, weight: .medium)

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
  override var intrinsicContentSize: NSSize {
    let idWidth = identifierWidth
    return NSSize(width: idWidth + (idWidth > 0 ? 7 : 0) + titleNaturalWidth + 27, height: 26)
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

  override func draw(_ dirtyRect: NSRect) {
    if hovering {
      NSColor.labelColor.withAlphaComponent(0.06).setFill()
      NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }
    var content = bounds.insetBy(dx: 6, dy: 0)
    let caret = NSBezierPath()
    caret.move(to: NSPoint(x: content.maxX - 9, y: bounds.midY - 2))
    caret.line(to: NSPoint(x: content.maxX - 5, y: bounds.midY + 2))
    caret.line(to: NSPoint(x: content.maxX - 1, y: bounds.midY - 2))
    caret.lineWidth = 1.5
    caret.lineCapStyle = .round
    NSColor.secondaryLabelColor.setStroke()
    caret.stroke()
    content.size.width -= 15
    guard content.width > 0 else { return }
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byTruncatingTail
    paragraph.alignment = .left
    var x = content.minX
    let idWidth = identifierWidth
    if let identifierText, !identifierText.isEmpty, idWidth > 0 {
      let width = min(idWidth, content.width)
      let rect = CGRect(x: x, y: (bounds.height - 16) / 2, width: width, height: 16)
      (identifierText as NSString).draw(
        with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
        attributes: [.font: identifierFont, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: paragraph],
        context: nil)
      x += idWidth + 7
    }
    let remaining = content.maxX - x
    guard remaining > 1, !titleText.isEmpty else { return }
    let rect = CGRect(x: x, y: (bounds.height - 17) / 2, width: remaining, height: 17)
    (titleText as NSString).draw(
      with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
      attributes: [.font: titleFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph],
      context: nil)
  }
}

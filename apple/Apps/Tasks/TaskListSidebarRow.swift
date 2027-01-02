import AppKit

final class TaskPaneHeader: DesktopSurface {
  private let w: TaskList
  private let title = TaskBreadcrumbTitleControl(frame: .zero)
  private var items = [NSView]()
  private var trailing = [NSView]()
  private var panel: BoardPanel?

  init(_ w: TaskList) {
    self.w = w
    super.init()
    draggable = true
  }
  required init?(coder: NSCoder) { nil }

  func update() {
    items.forEach { $0.removeFromSuperview() }
    trailing.forEach { $0.removeFromSuperview() }
    items.removeAll()
    trailing.removeAll()
    let w = self.w
    let owner = w.sourceLibrary as? TaskList ?? w
    let task = w.item(w.selected)
    let crumbs = task.map { w.breadcrumbAncestors(for: $0) } ?? w.item(w.graphFocus).map { w.ownership(of: $0) } ?? []
    for crumb in crumbs {
      let button = BoardButton(crumb.title, symbol: crumb.icon) { crumb.open(in: w) }
      button.haruTip = crumb.preview(in: w)
      button.contentTintColor = crumb.tint
      items.append(button)
      items.append(NSImageView(image: NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)!))
    }
    if let task {
      title.configure(title: task.name, identifier: w.catalog.identifier(for: task))
      title.onClick = { [weak self] in
        guard let self else { return }
        let commands = BoardCommands(w: w, row: task)
        let menu = TaskMenuItem.menu(commands.menu(up: nil, down: nil)) { [weak self] key in
          guard let self else { return }
          self.panel = commands.editor(key)
          self.panel?.show(from: self.title, rect: self.title.bounds)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: self.title.bounds.height), in: self.title)
      }
      items.append(title)
      trailing.append(DesktopButton("xmark", label: "Close task") { w.selected = nil })
      trailing.append(DesktopButton("chevron.down", label: "Next task") { w.navigate(1) })
      trailing.append(DesktopButton("chevron.up", label: "Previous task") { w.navigate(-1) })
    } else {
      let label = w.selectedHabit?.name ?? (w.graphFocus != nil ? "Connections" : w.isHistory ? "History" :
        w.paneLayout == .projects ? "Projects" : w.currentProject?.name ?? w.scope.label)
      let field = NSTextField(labelWithString: label)
      field.font = HaruTypography.controlMedium
      items.append(field)
      trailing.append(DesktopButton(owner.secondPane == nil ? "sidebar.right" : "xmark", label: owner.secondPane == nil ? "Contextual sidebar" : "Close pane",
        tint: w.accessoryVisible ? Kind.tasks.tint : HaruColors.textSecondary) {
          if owner.secondPane != nil { owner.closePane(w) } else { w.accessoryVisible.toggle() }
        })
      if w.selectedHabit != nil { trailing.append(DesktopButton("chevron.left", label: "Habits") { w.selectedHabitID = nil }) }
      if w.isHistory {
        trailing.append(DesktopButton("chart.bar.doc.horizontal", label: "Review") { w.show(.review) })
        for scope in [Scope.sessionHistory, .habitHistory, .canceled, .done] {
          let button = BoardButton(scope.label) { w.browse(scope) }
          button.contentTintColor = w.scope == scope ? Kind.tasks.tint : HaruColors.textSecondary
          trailing.append(button)
        }
      }
    }
    (items + trailing).forEach { addSubview($0) }
    needsLayout = true
  }
  override func layout() {
    super.layout()
    var right = bounds.width
    for item in trailing {
      let width = max(26, item.intrinsicContentSize.width + 6)
      right -= width
      item.frame = CGRect(x: right, y: 9, width: width, height: 26)
    }
    var x: CGFloat = 0
    for item in items {
      let width = item === items.last ? max(0, right - x) : min(100, item.intrinsicContentSize.width + 6)
      item.isHidden = x + width > right - 60 && item !== items.last
      if item.isHidden { continue }
      item.frame = CGRect(x: x, y: item is NSTextField ? 14 : 9, width: width, height: 26)
      x += width + 2
    }
  }
}

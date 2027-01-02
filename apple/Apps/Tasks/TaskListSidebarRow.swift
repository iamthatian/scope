import AppKit
import Combine

final class TaskPaneHeader: DesktopSurface {
  private let w: TaskList
  private let title = TaskBreadcrumbTitleControl(frame: .zero)
  private let ellipsis = HeaderPillButton("")
  private let ellipsisSeparator = TaskBreadcrumbSeparator(frame: .zero)
  private var items = [NSView]()
  private var crumbItems = [(crumb: TaskCrumb, button: HeaderPillButton, separator: TaskBreadcrumbSeparator)]()
  private var trailing = [NSView]()
  private var keyed = [String: NSView]()
  private var titleObservation: AnyCancellable?
  private struct HeaderSnapshot: Equatable {
    struct CrumbKey: Equatable {
      let id: String
      let title: String
    }
    let taskID: UUID?
    let taskTitle: String?
    let taskIdentifier: String?
    let habitID: String?
    let plainLabel: String?
    let crumbs: [CrumbKey]
    let hasSecondPane: Bool
    let accessoryVisible: Bool
    let isHistory: Bool
    let scope: Scope
  }

  private var displayedTaskID: UUID?
  private var lastCrumbs = [TaskCrumb]()
  private var lastSnapshot: HeaderSnapshot?
  private var panel: BoardPanel?

  init(_ w: TaskList) {
    self.w = w
    super.init()
    draggable = true
    titleObservation = w.titleUpdates.sink { [weak self] id in
      MainActor.assumeIsolated {
        self?.titleDidChange(id)
      }
    }
  }
  required init?(coder: NSCoder) { nil }

  private func titleDidChange(_ id: UUID) {
    guard displayedTaskID == id, let task = w.item(id) else { return }
    title.configure(title: task.name, identifier: w.catalog.identifier(for: task), deferLayout: true)
    lastSnapshot = nil
    needsLayout = true
  }

  private func reuse<T: NSView>(_ key: String, active: inout Set<String>, make: () -> T) -> T {
    active.insert(key)
    if let existing = keyed[key] as? T { return existing }
    if let stale = keyed[key] { stale.removeFromSuperview() }
    let view = make()
    keyed[key] = view
    return view
  }

  private func showAncestors() {
    guard !lastCrumbs.isEmpty else { return }
    let actions = lastCrumbs.map { crumb in
      BoardAction(crumb.title) { [weak w] in
        if let w { crumb.open(in: w) }
      }
    }
    panel?.close()
    let next = BoardPanel(actions: actions, width: HaruMetrics.Menu.width, search: nil)
    panel = next
    next.show(from: ellipsis, rect: ellipsis.bounds)
  }

  func update() {
    let w = self.w
    let owner = w.sourceLibrary as? TaskList ?? w
    let habit = w.selectedHabit
    let task = w.showsTaskDetail ? w.item(w.selected) : nil
    let crumbs: [TaskCrumb]
    if habit != nil {
      crumbs = [.habits]
    } else if let task {
      crumbs = w.breadcrumbAncestors(for: task)
    } else if let root = w.item(w.graphFocus) {
      crumbs = w.ownership(of: root)
    } else if let project = w.currentProject, w.scope != .trash, w.paneLayout != .projects,
      w.attentionDrilldown == nil, !w.isHistory
    {
      crumbs = w.catalog.listAncestors(of: project.id).map(TaskCrumb.list)
    } else {
      crumbs = []
    }
    let taskIdentifier = task.flatMap { w.catalog.identifier(for: $0) }
    let plainLabel: String? = task == nil ? (
      habit?.name ?? (w.graphFocus != nil ? "Connections" : w.isHistory ? "History" :
        w.paneLayout == .projects ? "Projects" : w.currentProject?.name ?? w.scope.label)
    ) : nil
    let snapshot = HeaderSnapshot(
      taskID: task?.id,
      taskTitle: task?.name,
      taskIdentifier: taskIdentifier,
      habitID: habit?.id,
      plainLabel: plainLabel,
      crumbs: crumbs.map { .init(id: $0.id, title: $0.title) },
      hasSecondPane: owner.secondPane != nil,
      accessoryVisible: w.accessoryVisible,
      isHistory: w.isHistory,
      scope: w.scope
    )
    if snapshot == lastSnapshot { return }
    lastSnapshot = snapshot

    var active = Set<String>()
    var nextItems = [NSView]()
    var nextTrailing = [NSView]()
    lastCrumbs = crumbs

    if !crumbs.isEmpty {
      if ellipsis.title != "" { ellipsis.title = "" }
      if ellipsis.font != TaskBreadcrumbStyle.crumbFont { ellipsis.font = TaskBreadcrumbStyle.crumbFont }
      ellipsis.textColor = TaskBreadcrumbStyle.crumbColor
      ellipsis.leadingSymbol = "ellipsis"
      ellipsis.showsChevron = false
      ellipsis.isInteractive = true
      ellipsis.setAccessibilityLabel(String(localized: "Show ancestors"))
      ellipsis.haruTip = .init(
        title: String(localized: "Show ancestors"), preferredPlacement: .bottom)
      ellipsis.click = { [weak self] in self?.showAncestors() }
      let ellipsisView = reuse("crumb.ellipsis", active: &active) {
        ellipsis.isHidden = true
        return ellipsis
      }
      let ellipsisSep = reuse("separator.ellipsis", active: &active) {
        ellipsisSeparator.isHidden = true
        return ellipsisSeparator
      }
      nextItems.append(ellipsisView)
      nextItems.append(ellipsisSep)
    }

    var nextCrumbs = [(TaskCrumb, HeaderPillButton, TaskBreadcrumbSeparator)]()
    for crumb in crumbs {
      let button: HeaderPillButton = reuse("crumb." + crumb.id, active: &active) {
        let button = HeaderPillButton("")
        button.font = TaskBreadcrumbStyle.crumbFont
        button.textColor = TaskBreadcrumbStyle.crumbColor
        button.leadingSymbol = nil
        button.showsChevron = false
        button.isInteractive = true
        return button
      }
      if button.title != crumb.title { button.title = crumb.title }
      if button.font != TaskBreadcrumbStyle.crumbFont { button.font = TaskBreadcrumbStyle.crumbFont }
      button.textColor = TaskBreadcrumbStyle.crumbColor
      button.leadingSymbol = nil
      button.showsChevron = false
      button.isInteractive = true
      button.setAccessibilityLabel(crumb.title)
      button.click = { [weak w] in
        if let w { crumb.open(in: w) }
      }
      button.haruTip = crumb.preview(in: w)
      let separator = reuse("separator." + crumb.id, active: &active) {
        TaskBreadcrumbSeparator(frame: .zero)
      }
      nextItems.append(button)
      nextItems.append(separator)
      nextCrumbs.append((crumb, button, separator))
    }
    crumbItems = nextCrumbs

    if let task {
      displayedTaskID = task.id
      title.configure(title: task.name, identifier: taskIdentifier, deferLayout: false)
      let taskID = task.id
      title.onClick = { [weak self] in
        guard let self, let current = self.w.item(taskID) else { return }
        let commands = BoardCommands(w: self.w, row: current)
        let menu = TaskMenuItem.menu(commands.menu(up: nil, down: nil)) { [weak self] key in
          guard let self else { return }
          self.panel = commands.editor(key)
          self.panel?.show(from: self.title, rect: self.title.bounds)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: self.title.bounds.height), in: self.title)
      }
      nextItems.append(reuse("title.task", active: &active) { title })
      let close = reuse("action.close", active: &active) {
        DesktopButton("xmark", label: "Close task") {}
      }
      close.configure("xmark", label: "Close task")
      close.run = { [weak w] in w?.selected = nil }
      nextTrailing.append(close)
      let next = reuse("action.next", active: &active) {
        DesktopButton("chevron.down", label: "Next task") {}
      }
      next.configure("chevron.down", label: "Next task")
      next.run = { [weak w] in w?.navigate(1) }
      nextTrailing.append(next)
      let previous = reuse("action.previous", active: &active) {
        DesktopButton("chevron.up", label: "Previous task") {}
      }
      previous.configure("chevron.up", label: "Previous task")
      previous.run = { [weak w] in w?.navigate(-1) }
      nextTrailing.append(previous)
    } else {
      displayedTaskID = nil
      let label = plainLabel ?? ""
      let plain: HeaderPillButton = reuse("title.plain", active: &active) {
        let button = HeaderPillButton("")
        button.font = TaskBreadcrumbStyle.titleFont
        button.textColor = .labelColor
        button.leadingSymbol = nil
        button.showsChevron = false
        button.isInteractive = false
        return button
      }
      if plain.title != label { plain.title = label }
      if plain.font != TaskBreadcrumbStyle.titleFont { plain.font = TaskBreadcrumbStyle.titleFont }
      plain.textColor = .labelColor
      plain.leadingSymbol = nil
      plain.showsChevron = false
      plain.isInteractive = false
      plain.haruTip = nil
      nextItems.append(plain)
      let symbol = owner.secondPane == nil ? "sidebar.right" : "xmark"
      let paneLabel = owner.secondPane == nil ? "Contextual sidebar" : "Close pane"
      let tint = w.accessoryVisible ? Kind.tasks.tint : HaruColors.textSecondary
      let pane = reuse("action.pane", active: &active) {
        DesktopButton(symbol, label: paneLabel, tint: tint) {}
      }
      pane.configure(symbol, label: paneLabel, tint: tint)
      pane.run = { [weak owner, weak w] in
        guard let w else { return }
        if let owner, owner.secondPane != nil { owner.closePane(w) }
        else { w.accessoryVisible.toggle() }
      }
      nextTrailing.append(pane)
      if w.selectedHabit != nil {
        let back = reuse("action.habitBack", active: &active) {
          DesktopButton("chevron.left", label: "Habits") {}
        }
        back.configure("chevron.left", label: "Habits")
        back.run = { [weak w] in w?.selectedHabitID = nil }
        nextTrailing.append(back)
      }
      if w.isHistory {
        let review = reuse("action.review", active: &active) {
          DesktopButton("chart.bar.doc.horizontal", label: "Review") {}
        }
        review.configure("chart.bar.doc.horizontal", label: "Review")
        review.run = { [weak w] in w?.show(.review) }
        nextTrailing.append(review)
        for scope in [Scope.sessionHistory, .habitHistory, .canceled, .done] {
          let title = scope.label
          let button = reuse("action.history." + scope.rawValue, active: &active) {
            BoardButton(title) {}
          }
          if button.title != title { button.title = title }
          button.setAccessibilityLabel(title)
          button.contentTintColor = w.scope == scope ? Kind.tasks.tint : HaruColors.textSecondary
          button.click = { [weak w] in w?.browse(scope) }
          nextTrailing.append(button)
        }
      }
    }
    let staleKeys = keyed.keys.filter { !active.contains($0) }
    for key in staleKeys {
      keyed.removeValue(forKey: key)?.removeFromSuperview()
    }
    let ordered = nextItems + nextTrailing
    for (index, view) in ordered.enumerated() where view.superview !== self {
      if index > 0 {
        addSubview(view, positioned: .above, relativeTo: ordered[index - 1])
      } else if let first = subviews.first {
        addSubview(view, positioned: .below, relativeTo: first)
      } else {
        addSubview(view)
      }
    }
    items = nextItems
    trailing = nextTrailing
    needsLayout = true
  }

  override func layout() {
    super.layout()
    guard bounds.width > 0 else { return }
    var right = bounds.width
    let trailingY = max(4, floor((bounds.height - 28) / 2))
    for item in trailing {
      let width: CGFloat = item is DesktopButton
        ? 28 : max(28, item.intrinsicContentSize.width + 6)
      right -= width
      item.isHidden = false
      item.frame = CGRect(x: right, y: trailingY, width: width, height: 28)
      right -= 2
    }
    let titleItem = items.last
    var titleNatural: CGFloat = 0
    if let control = titleItem as? TaskBreadcrumbTitleControl {
      titleNatural = control.intrinsicContentSize.width
    } else if let button = titleItem as? HeaderPillButton {
      titleNatural = HeaderPillButton.measureWidth(
        title: button.title, font: button.font ?? TaskBreadcrumbStyle.titleFont)
    }

    let count = lastCrumbs.count
    let ellipsisW = TaskBreadcrumbStyle.ellipsisWidth()
    let sepStep = TaskBreadcrumbStyle.separatorStep
    let crumbWidths = lastCrumbs.map { TaskBreadcrumbStyle.crumbWidth($0.title) }
    let available = max(0, right - 8)
    func trailWidth(_ shown: Int) -> CGFloat {
      guard count > 0 else { return 0 }
      var total: CGFloat = 0
      if shown < count { total += ellipsisW + sepStep }
      for width in crumbWidths.suffix(shown) { total += width + sepStep }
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
    if let view = keyed["crumb.ellipsis"] { view.isHidden = !showEllipsis }
    if let view = keyed["separator.ellipsis"] { view.isHidden = !showEllipsis }
    var x: CGFloat = 0
    let crumbY = max(4, floor((bounds.height - TaskBreadcrumbStyle.height) / 2))
    let sepY = crumbY + floor((TaskBreadcrumbStyle.height - 10) / 2)
    if showEllipsis {
      ellipsis.frame = CGRect(
        x: x, y: crumbY, width: ellipsisW, height: TaskBreadcrumbStyle.height)
      ellipsisSeparator.frame = CGRect(
        x: x + ellipsisW + 2, y: sepY, width: TaskBreadcrumbStyle.separatorWidth, height: 10)
      x += ellipsisW + sepStep
    }
    let firstVisible = count - shownCount
    for (index, entry) in crumbItems.enumerated() {
      let visible = index >= firstVisible
      entry.button.isHidden = !visible
      entry.separator.isHidden = !visible
      guard visible else { continue }
      let width = crumbWidths[index]
      entry.button.frame = CGRect(
        x: x, y: crumbY, width: width, height: TaskBreadcrumbStyle.height)
      entry.separator.frame = CGRect(
        x: x + width + 2, y: sepY, width: TaskBreadcrumbStyle.separatorWidth, height: 10)
      x += width + sepStep
    }
    if let titleItem {
      let width = min(titleNatural, max(0, right - x - 8))
      titleItem.isHidden = false
      titleItem.frame = CGRect(
        x: x, y: crumbY, width: max(1, width), height: TaskBreadcrumbStyle.height)
    }
  }
}

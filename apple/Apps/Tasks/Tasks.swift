import Observation
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
import Combine
#endif

struct TaskNavigationAppearance {
  let symbol: String
  let color: NSColor

  static let calendar = TaskNavigationAppearance(symbol: "calendar", color: HaruColors.navCalendar)
  static let projects = TaskNavigationAppearance(symbol: "folder.fill", color: HaruColors.navProjects)
  static let history = TaskNavigationAppearance(symbol: "book.closed.fill", color: HaruColors.navHistory)
  static let trash = TaskNavigationAppearance(symbol: "trash.fill", color: HaruColors.navTrash)
}

extension Scope {
  var navigationAppearance: TaskNavigationAppearance {
    switch self {
    case .inbox: .init(symbol: "tray.fill", color: HaruColors.navInbox)
    case .today: .init(symbol: "sun.max.fill", color: HaruColors.navToday)
    case .upcoming: .init(symbol: "clock.fill", color: HaruColors.navUpcoming)
    case .all: .init(symbol: "square.stack.fill", color: HaruColors.navAllTasks)
    case .habits, .habitHistory: .init(symbol: "repeat.circle.fill", color: HaruColors.navHabits)
    case .sessionHistory: .init(symbol: "timer", color: HaruColors.navHistory)
    case .done: .init(symbol: "checkmark.circle.fill", color: HaruColors.statusDone)
    case .canceled: .init(symbol: "xmark.circle.fill", color: HaruColors.statusNeutral)
    case .trash: .trash
    }
  }

  var icon: String { navigationAppearance.symbol }
  var color: NSColor { navigationAppearance.color }
}
final class Product: DesktopSurface {
  static let kind = Kind.tasks
  static let width: CGFloat = 1020
  let w: TaskList
  private var owner: TaskList { w }
  private let sidebar = DesktopSurface(HaruColors.surfaceSidebar)
  private let outline = SidebarOutline(items: [], spacing: 2, inset: 12)
  private let rule = DesktopSurface(HaruColors.divider)
  private let workspace = TaskWorkspace()
  private let defaults = UserDefaults.standard
  private var subscriptions = Set<AnyCancellable>()
  private var otherChanges = Set<AnyCancellable>()
  private var navigationWidth: CGFloat { min(290, max(210, defaults.object(forKey: "TaskSidebarWidth") as? Double ?? HaruMetrics.navigationWidth)) }
  private var visible: Bool {
    get { defaults.object(forKey: "TaskSidebarVisible") as? Bool ?? true }
    set { defaults.set(newValue, forKey: "TaskSidebarVisible"); needsLayout = true }
  }
  private var crowded: Bool {
    (w.accessoryVisible && bounds.width < navigationWidth + 660) || (w.secondPane != nil && bounds.width < navigationWidth + 720)
  }
  private lazy var split = DesktopSplitController(sidebar: sidebar, content: workspace,
    width: navigationWidth, limits: 210...290, visible: visible) { [weak self] n in
      self?.defaults.set(n, forKey: "TaskSidebarWidth")
    }
  private lazy var history = SidebarFooter("History", icon: TaskNavigationAppearance.history.symbol, style: .task,
    tint: Kind.tasks.tint, iconTint: TaskNavigationAppearance.history.color,
    tooltip: "Drop tasks here to mark them complete", selected: false,
    drop: { [weak self] in self?.completeDroppedTasks($0) ?? false }) { [weak w] in
      if let pane = w?.activePane, !pane.isHistory { pane.browse(.done) }
    }
  private lazy var trash = SidebarFooter("Trash", icon: TaskNavigationAppearance.trash.symbol, style: .task,
    tint: Kind.tasks.tint, iconTint: TaskNavigationAppearance.trash.color,
    tooltip: "Drop tasks here to move them to Trash", selected: false,
    drop: { [weak self] in self?.trashDroppedTasks($0) ?? false }) { [weak w] in w?.activePane.browse(.trash) }
  private lazy var controls = [
    DesktopButton("sidebar.left", label: "Toggle sidebar") { [weak self] in
      guard let self else { return }
      if self.crowded { self.w.accessoryVisible = false; self.visible = true }
      else { self.visible.toggle() }
    },
    DesktopButton("chevron.left", label: "Back") { [weak w] in
      guard let pane = w?.activePane else { return }
      if pane.canGoBack { pane.travel(back: true, in: pane.visible) }
      else { pane.highlighted = nil; pane.selected = nil }
    },
    DesktopButton("chevron.right", label: "Forward") { [weak w] in
      if let pane = w?.activePane { pane.travel(back: false, in: pane.visible) }
    },
    DesktopButton("magnifyingglass", label: "Search tasks") { [weak w] in w?.activePane.openPalette(.search) }
  ]
  private var renaming: String?
  private var lastContext: String?
  private var observing = false
  private var lastState: Data?
  private var presented: NSWindow?

  init(w: TaskList) {
    self.w = w
    super.init()
    TaskSearchWarmup.start()
    if let data = defaults.data(forKey: "TaskSplit.v3"), let state = try? JSONDecoder().decode(TaskList.SplitState.self, from: data) {
      w.restoreSplit(state)
      lastState = data
    } else if let data = defaults.data(forKey: "TaskSplit.v2") { w.restoreLegacySplit(data) }
    defaults.removeObject(forKey: "TaskSplit.v2")
    sidebar.draggable = true
    [outline, rule, history, trash].forEach { sidebar.addSubview($0) }
    addSubview(split.view)
    controls.forEach { addSubview($0) }
    NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).sink { [weak self] _ in
      self?.needsLayout = true
    }.store(in: &subscriptions)
    NotificationCenter.default.publisher(for: ProjectRequest.notification).sink { [weak self] note in
      guard let self, let request = note.userInfo?["request"] as? ProjectRequest,
        let pane = note.object as? TaskList, let list = pane.currentProject else { return }
      self.projectAction(request, list)
    }.store(in: &subscriptions)
    w.composer.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.refresh() }.store(in: &subscriptions)
    w.accessory.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.refresh() }.store(in: &subscriptions)
    refresh()
  }
  required init?(coder: NSCoder) { nil }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil { refresh() }
  }

  override func layout() {
    super.layout()
    let shown = visible && !crowded
    split.update(visible: shown)
    split.view.frame = bounds
    let width = sidebar.bounds.width, height = sidebar.bounds.height
    outline.frame = CGRect(x: 0, y: 44, width: width, height: max(0, height - 122))
    rule.frame = CGRect(x: 18, y: height - 76, width: max(0, width - 36), height: 1)
    history.frame = CGRect(x: 12, y: height - 68, width: max(0, width - 24), height: 27)
    trash.frame = CGRect(x: 12, y: height - 39, width: max(0, width - 24), height: 27)
    for (i, button) in controls.enumerated() {
      button.frame = CGRect(x: WindowChrome.trafficLightClearance + CGFloat(i * 29), y: 9, width: 26, height: 26)
    }
    workspace.needsLayout = true
  }

  func refresh() {
    let pane = w.activePane
    if workspace.secondary?.w !== w.secondPane {
      otherChanges.removeAll()
      if let other = w.secondPane {
        other.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.refresh() }.store(in: &otherChanges)
        other.composer.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.refresh() }.store(in: &otherChanges)
      }
    }
    if lastContext != w.sidebarContext { lastContext = w.sidebarContext; w.accessory.project = nil }
    let state = w.splitState.flatMap { try? JSONEncoder().encode($0) }
    if state != lastState { defaults.set(state, forKey: "TaskSplit.v3"); lastState = state }
    if !observing {
      observing = true
      withObservationTracking {
        _ = w.layout; _ = w.selection; _ = w.selecting
        _ = w.secondPane?.layout; _ = w.secondPane?.selection; _ = w.secondPane?.selecting
      } onChange: { [weak self] in
        DispatchQueue.main.async { self?.observing = false; self?.refresh() }
      }
    }
    outline.update(items: navigationItems(composerPresented: pane.composer.isPresented))
    controls[1].isEnabled = pane.canGoBack || pane.selected != nil
    controls[2].isEnabled = pane.canGoForward
    controls[3].contentTintColor = pane.paletteMode == .search ? Kind.tasks.tint : HaruColors.textSecondary
    history.update(selected: pane.isHistory)
    trash.update(selected: pane.scope == .trash && pane.group.isEmpty)
    workspace.update(w)
    needsLayout = true
    presentPending(pane)
  }

  private func show(_ controller: NSViewController, dismiss: @escaping () -> Void = {}) {
    guard let window, window.attachedSheet == nil, presented == nil else { return }
    let sheet = NSWindow(contentViewController: controller)
    if controller.preferredContentSize.width > 0 { sheet.setContentSize(controller.preferredContentSize) }
    presented = sheet
    window.beginSheet(sheet) { [weak self] _ in
      self?.presented = nil
      dismiss()
      self?.refresh()
    }
  }

  private func presentPending(_ pane: TaskList) {
    guard let window, presented == nil, window.attachedSheet == nil, !Privacy.shared.locked else { return }
    if pane.composer.isPresented || pane.composer.pendingDiscardPrompt != nil {
      show(TaskComposerView(w: pane, coordinator: pane.composer)) { if pane.composer.isPresented { pane.composer.dismiss() } }
    } else if let panel = pane.panel {
      show(TaskChooser(w: pane, panel: panel, tool: panel.tool)) { if pane.panel?.id == panel.id { pane.panel = nil } }
    } else if let panel = pane.connection {
      show(TaskConnectionPicker(w: pane, rows: panel.rows, tool: panel.tool) { [weak window] in
        if let sheet = window?.attachedSheet { window?.endSheet(sheet) }
      }) { pane.connection = nil }
    } else if let task = pane.repeatTask {
      show(RepeatEditor(w: pane, task: task)) { pane.repeatTask = nil }
    } else if let list = pane.repeatProject {
      show(RepeatEditor(w: pane, group: list)) { pane.repeatProject = nil }
    } else if let list = pane.listSettingsTarget {
      show(ListSettingsSheet(w: pane, list: list)) { pane.listSettingsTarget = nil }
    } else if pane.managingLabels {
      show(TaskLabelManagement(library: pane)) { pane.managingLabels = false }
    } else if let mode = pane.review {
      show(TaskReview(w: pane, mode: mode)) { pane.review = nil }
    }
  }

  private func newList(_ parent: String?) {
    show(NewListSheet(w: w, initialParentID: parent) { [weak w] list in w?.activePane.browse(group: list.id) })
  }

  private func projectAction(_ request: ProjectRequest, _ list: CollectionRecord) {
    switch request {
    case .appearance: show(ListAppearanceSheet(w: w, list: list))
    case .child: newList(list.id)
    case .move: show(MoveListSheet(w: w, list: list))
    case .delete:
      if !w.catalog.listChildren(of: list.id).isEmpty { show(ListSubtreeDispositionSheet(w: w, list: list)); return }
      guard let window else { return }
      let alert = NSAlert()
      alert.messageText = "Delete “\(list.name)”?"
      let count = w.items.filter { !$0.trashed && $0.collectionID == list.id }.count
      alert.informativeText = "This list and its \(count) tasks will be moved to Trash."
      alert.addButton(withTitle: "Move List to Trash").hasDestructiveAction = true
      alert.addButton(withTitle: "Cancel")
      alert.beginSheetModal(for: window) { [weak w] result in
        if result == .alertFirstButtonReturn { _ = w?.deleteProject(list) }
      }
    }
  }
  private func dropOnListsRoot(_ values: [String]) -> Bool {
    var moved = false
    for value in values where value.hasPrefix("list:") {
      let id = String(value.dropFirst("list:".count))
      if let list = w.catalog.activeGroup(id), list.parentID != nil {
        moved = w.moveList(list, to: nil) || moved
      }
    }
    return moved
  }
  private func navigationItems(composerPresented: Bool) -> [SidebarItem] {
    let w = owner.activePane
    let tint = Kind.tasks.tint
    let newTitle = w.scope == .habits ? String(localized: "New habit") : String(localized: "New task")
    var items = [SidebarItem("compose", newTitle, icon: "plus", style: .compose,
      tint: tint, selected: composerPresented) { w.openComposer() }]
    items[0].tooltip = { .command(.newTask, titleOverride: newTitle) }
    for scope in [Scope.inbox, .today, .upcoming] {
      let active = w.scope == scope && w.group.isEmpty && w.namedView == nil && w.paneLayout != .projects
      let appearance = scope.navigationAppearance
      var item = SidebarItem("scope:" + scope.rawValue, scope.label, icon: appearance.symbol,
        style: .task, tint: tint, selected: active) { w.browse(scope) }
      item.iconTint = appearance.color
      item.tooltip = {
        switch scope {
        case .inbox: .init(title: String(localized: "Tasks without a list"))
        case .today: .init(title: String(localized: "Review today’s tasks and overdue work"))
        default: .init(title: String(localized: "Tasks scheduled after today"))
        }
      }
      item.canDrop = { values in
        !w.droppedTasks(from: values, includeTrashed: true).isEmpty
          || !w.droppedCalendarEvents(from: values).isEmpty
      }
      if w.canOpenBeside { item.menu = { close in
        let menu = DesktopActionMenu(close: close)
        menu.add("Open beside", "rectangle.split.2x1") { w.openBeside(.collection(scope)) }
        return menu
      } }
      item.drop = { [weak self] in self?.dropOnSidebarScope(scope, values: $0) ?? false }
      items.append(item)
    }
    do {
      let scope = Scope.all
      let active = w.scope == scope && w.group.isEmpty && w.namedView == nil && w.paneLayout != .projects
      let appearance = scope.navigationAppearance
      var item = SidebarItem("scope:" + scope.rawValue, scope.label, icon: appearance.symbol,
        style: .task, tint: tint, selected: active) { w.browse(scope) }
      item.iconTint = appearance.color
      item.tooltip = { .init(title: String(localized: "Browse tasks across all lists and the inbox")) }
      if w.canOpenBeside { item.menu = { close in
        let menu = DesktopActionMenu(close: close)
        menu.add("Open beside", "rectangle.split.2x1") { w.openBeside(.collection(scope)) }
        return menu
      } }
      item.drop = { [weak self] in self?.dropOnSidebarScope(scope, values: $0) ?? false }
      items.append(item)
    }
    do {
      let appearance = TaskNavigationAppearance.projects
      var item = SidebarItem("projects", String(localized: "Projects"), icon: appearance.symbol,
        style: .task, tint: tint, selected: w.paneLayout == .projects) { w.openPortfolio() }
      if w.canOpenBeside { item.menu = { close in
        let menu = DesktopActionMenu(close: close)
        menu.add("Open beside", "rectangle.split.2x1") { w.openBeside(.portfolio) }
        return menu
      } }
      item.tooltip = { .init(title: String(localized: "Compare project progress and target dates")) }
      item.iconTint = appearance.color
      items.append(item)
    }
    do {
      let appearance = Scope.habits.navigationAppearance
      var item = SidebarItem("habits", Scope.habits.label, icon: appearance.symbol,
        style: .task, tint: tint, selected: w.scope == .habits) { w.browse(.habits) }
      if w.canOpenBeside { item.menu = { close in
        let menu = DesktopActionMenu(close: close)
        menu.add("Open beside", "rectangle.split.2x1") { w.openBeside(.collection(.habits)) }
        return menu
      } }
      item.tooltip = { .init(title: String(localized: "Check in and review habit streaks")) }
      item.iconTint = appearance.color
      items.append(item)
    }
    let add: () -> Void = { [weak self] in self?.newList(nil) }
    var lists = SidebarItem("lists", String(localized: "Lists"), style: .caption, tint: tint, height: 32)
    lists.add = .init(label: String(localized: "New list"), perform: add)
    lists.drop = { [weak self] in self?.dropOnListsRoot($0) ?? false }
    items.append(lists)
    let projects = w.catalog.activeProjects
    let roots = w.catalog.listChildren(of: nil, using: projects)
    if roots.isEmpty {
      items.append(SidebarItem("empty", String(localized: "New list…"), icon: "plus", style: .create,
        tint: tint, activate: add))
    }
    return items + sidebarListOutline(roots, projects: projects, depth: 0)
  }

  private func sidebarListOutline(
    _ lists: [CollectionRecord], projects: [String: CollectionRecord], depth: Int
  ) -> [SidebarItem] {
    let w = owner.activePane
    return lists.map { list in
      let children = w.catalog.listChildren(of: list.id, using: projects)
      let hasChildren = !children.isEmpty
      let expanded = w.expandedLists.contains(list.id)
      let descendants = sidebarListOutline(children, projects: projects, depth: depth + 1)
      var item = SidebarItem("project:" + list.id, list.name, icon: list.listIconName, style: .project,
        tint: Kind.tasks.tint, selected: w.group == list.id, depth: depth, children: descendants,
        expanded: expanded) { w.browse(group: list.id) }
      item.tooltip = { w.listPreview(list) }
      item.iconTint = list.listTintColor
      item.editIcon = { [weak self] in self?.projectAction(.appearance, list) }
      if hasChildren { item.toggle = { w.toggleListExpanded(list.id) } }
      if renaming == list.id {
        item.editor = .init(initial: list.name, placeholder: String(localized: "List name")) { [weak self] value in
          self?.renaming = nil
          if let value, value != list.name, let current = w.catalog.activeGroup(list.id) { w.renameProject(current, to: value) }
          self?.refresh()
        }
      }
      item.menu = { [weak self] close in
        let menu = DesktopActionMenu(close: close)
        if w.canOpenBeside {
          menu.add("Project properties", "info.circle") { w.inspectProject(list.id) }
          menu.add("Open beside", "rectangle.split.2x1") { w.openBeside(.collection(.all, group: list.id)) }
        }
        menu.add("Rename", "pencil") { self?.renaming = list.id; self?.refresh() }
        menu.add("New task", "plus.circle") { w.browse(group: list.id); w.openComposer() }
        menu.add("Create sublist", "folder.badge.plus", enabled: w.catalog.canCreateChildList(under: list.id)) { self?.newList(list.id) }
        menu.add("Icon & color", "paintpalette") { self?.projectAction(.appearance, list) }
        menu.add("Move to…", "arrow.right.circle") { self?.projectAction(.move, list) }
        menu.add("List settings", "gearshape") { w.listSettingsTarget = list }
        menu.add("Move to Trash", "trash", destructive: true) { self?.projectAction(.delete, list) }
        return menu
      }
      item.drag = .init(id: list.id)
      item.canDrop = { values in
        if let listID = values.first(where: { $0.hasPrefix("list:") }).map({ String($0.dropFirst(5)) }) {
          return listID != list.id && !w.catalog.listDescendantIDs(of: listID).contains(list.id)
        }
        return !w.droppedTasks(from: values, includeTrashed: true).isEmpty
          || !w.droppedCalendarEvents(from: values).isEmpty
      }
      item.drop = { [weak self] values in
        let ok = self?.dropOnSidebarProject(list, values: values) ?? false
        if DragSessionCoordinator.shared.localPayload == nil {
          DragSessionCoordinator.shared.endDrag(committed: ok)
        }
        return ok
      }
      item.targeted = { targeted in
        if targeted {
          if hasChildren && !expanded {
            DragSessionCoordinator.shared.springLoader.hover(
              id: "sidebar:\(list.id)",
              delay: DragDropTuning.sidebarSpringLoadDelay,
              expand: {
                guard !w.expandedLists.contains(list.id) else { return false }
                w.expandedLists.insert(list.id)
                return true
              },
              revert: {
                w.expandedLists.remove(list.id)
              }
            )
          }
        } else {
          DragSessionCoordinator.shared.springLoader.cancelHover(for: "sidebar:\(list.id)")
        }
      }
      return item
    }
  }

  private func trashDroppedTasks(_ values: [String]) -> Bool {
    let targets = w.droppedTasks(from: values)
    guard !targets.isEmpty else { return false }
    return w.changeFromDrop(targets, "trash")
  }
  private func completeDroppedTasks(_ values: [String]) -> Bool {
    let targets = w.droppedTasks(from: values).filter { $0.completed == nil && $0.canceled == nil }
    guard !targets.isEmpty else { return false }
    return w.changeFromDrop(targets, "complete")
  }
  private func dropOnSidebarScope(_ targetScope: Scope, values: [String]) -> Bool {
    let allDropped = w.droppedTasks(from: values, includeTrashed: true)
    let trashed = allDropped.filter(\.trashed)
    let closed = allDropped.filter { !$0.trashed && ($0.completed != nil || $0.canceled != nil) }
    var changed = false
    if !trashed.isEmpty {
      changed = w.restoreFromTrash(trashed, destination: targetScope == .inbox ? "" : nil) || changed
    }
    if !closed.isEmpty {
      w.bulkReopen(closed)
      changed = true
    }
    let tasks = allDropped.compactMap { w.item($0.id) }.filter { !$0.trashed }
    let events = w.droppedCalendarEvents(from: values)
    switch targetScope {
    case .inbox:
      if !tasks.isEmpty {
        var spec = TaskMoveSpec()
        spec.project = .clear
        return w.commitTaskDrop(tasks, spec: spec, actionLabel: "project", toastDestination: "Inbox") || changed
      }
      if !events.isEmpty {
        return w.createTasks(from: events, projectID: nil)
      }
    case .today:
      if !tasks.isEmpty {
        var spec = TaskMoveSpec()
        spec.schedule = .set(Date())
        return w.commitTaskDrop(tasks, spec: spec, actionLabel: "schedule", toastDestination: "Today") || changed
      }
      if !events.isEmpty {
        return w.createTasks(from: events, plannedOverride: Date())
      }
    case .upcoming:
      let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date()
      if !tasks.isEmpty {
        var spec = TaskMoveSpec()
        spec.schedule = .set(tomorrow)
        return w.commitTaskDrop(tasks, spec: spec, actionLabel: "schedule", toastDestination: "Tomorrow") || changed
      }
      if !events.isEmpty {
        return w.createTasks(from: events, plannedOverride: tomorrow)
      }
    case .all:
      if !events.isEmpty {
        return w.createTasks(from: events)
      }
    default:
      break
    }
    return changed
  }
  private func dropOnSidebarProject(_ project: CollectionRecord, values: [String]) -> Bool {
    var movedList = false
    for value in values where value.hasPrefix("list:") {
      let id = String(value.dropFirst("list:".count))
      if let dragged = w.catalog.activeGroup(id), w.catalog.canMoveList(dragged.id, to: project.id) {
        movedList = w.moveList(dragged, to: project.id) || movedList
      }
    }
    if movedList { return true }
    let allDropped = w.droppedTasks(from: values, includeTrashed: true)
    let trashed = allDropped.filter(\.trashed)
    let closed = allDropped.filter { !$0.trashed && ($0.completed != nil || $0.canceled != nil) }
    var changed = false
    if !trashed.isEmpty {
      changed = w.restoreFromTrash(trashed, destination: project.id) || changed
    }
    if !closed.isEmpty {
      w.bulkReopen(closed)
      changed = true
    }
    let tasks = allDropped.compactMap { w.item($0.id) }.filter { !$0.trashed }
    if !tasks.isEmpty {
      var spec = TaskMoveSpec()
      spec.project = .set(project.id)
      return w.commitTaskDrop(tasks, spec: spec, actionLabel: "project", toastDestination: project.name) || changed
    }
    let events = w.droppedCalendarEvents(from: values)
    if !events.isEmpty {
      return w.createTasks(from: events, projectID: project.id)
    }
    return changed
  }
}

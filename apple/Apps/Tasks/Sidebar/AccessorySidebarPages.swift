import AppKit
import Combine

enum AccessorySidebarProbe {
  @MainActor static func record(_ key: String, _ view: NSView) {
    #if HARU_BENCH
    guard let content = view.window?.contentView else { return }
    SidebarLayoutProbe.frames[key] = view.convert(view.bounds, to: content)
    #else
    _ = key
    _ = view
    #endif
  }
}

@MainActor final class AccessorySidebarScrollBinder {
  private(set) var position: TaskViewportPosition
  private(set) weak var scroll: NSScrollView?
  private var observer: Any?
  private var restoring = false
  private var pendingRestore = false
  private var retryScheduled = false
  private var attempts = 0

  init(position: TaskViewportPosition) {
    self.position = position
  }

  deinit {
    if let observer { NotificationCenter.default.removeObserver(observer) }
  }

  func attach(_ scroll: NSScrollView?) {
    if let observer { NotificationCenter.default.removeObserver(observer); self.observer = nil }
    self.scroll = scroll
    guard let scroll else { pendingRestore = false; return }
    scroll.contentView.postsBoundsChangedNotifications = true
    observer = NotificationCenter.default.addObserver(
      forName: NSView.boundsDidChangeNotification,
      object: scroll.contentView,
      queue: .main
    ) { [weak self, weak scroll] _ in
      MainActor.assumeIsolated {
        guard let self, let scroll, !self.restoring, !scroll.contentView.inLiveResize else { return }
        self.pendingRestore = false
        self.position.offset = scroll.contentView.bounds.origin
      }
    }
    pendingRestore = position.offset != .zero
    attempts = 0
    restore(force: true)
  }

  func setPosition(_ next: TaskViewportPosition, restore: Bool) {
    position = next
    guard restore else { return }
    pendingRestore = position.offset != .zero
    attempts = 0
    self.restore(force: true)
  }

  func restoreIfNeeded() {
    guard pendingRestore else { return }
    restore(force: false)
  }

  private func restore(force: Bool) {
    guard let scroll else { pendingRestore = false; restoring = false; return }
    let origin = position.offset
    if origin == .zero { pendingRestore = false; restoring = false; return }
    let clip = scroll.contentView
    let documentSize = scroll.documentView?.frame.size ?? .zero
    let viewport = clip.bounds.size
    if !force, documentSize.height <= 1 || viewport.height <= 1 {
      restoring = false
      return
    }
    let maxY = max(0, documentSize.height - viewport.height)
    if !force, origin.y > maxY + 1 {
      retry()
      return
    }
    restoring = true
    clip.scroll(to: origin)
    scroll.reflectScrolledClipView(clip)
    let current = clip.bounds.origin
    if abs(current.y - origin.y) <= 1 && abs(current.x - origin.x) <= 1 {
      pendingRestore = false
      restoring = false
      attempts = 0
    } else {
      restoring = false
      retry()
    }
  }

  private func retry() {
    guard pendingRestore, attempts < 4, !retryScheduled else { return }
    retryScheduled = true
    attempts += 1
    DispatchQueue.main.async { [weak self] in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.retryScheduled = false
        self.restoreIfNeeded()
      }
    }
  }
}

private extension NSView {
  func firstDescendant<T: NSView>(of type: T.Type) -> T? {
    if let match = self as? T { return match }
    for subview in subviews {
      if let match = subview.firstDescendant(of: type) { return match }
    }
    return nil
  }
}

final class AccessorySidebarEmptyView: DesktopSurface {
  private typealias Metrics = HaruMetrics.AccessorySidebar
  private let header = NSView()
  private let headerLabel = NSTextField(labelWithString: String(localized: "Properties"))
  private let message = NSTextField(wrappingLabelWithString: String(localized: "Select a task to see its properties."))

  init() {
    super.init()
    headerLabel.font = .systemFont(ofSize: 13, weight: .semibold)
    headerLabel.textColor = HaruColors.textPrimary
    headerLabel.setAccessibilityRole(.staticText)
    header.addSubview(headerLabel)

    message.font = HaruTypography.input
    message.textColor = HaruColors.textSecondary
    message.maximumNumberOfLines = 0
    message.lineBreakMode = .byWordWrapping

    addSubview(header)
    addSubview(message)
  }
  required init?(coder: NSCoder) { nil }

  override func layout() {
    super.layout()
    let pad = Metrics.horizontalPadding
    let width = max(0, bounds.width - pad * 2)
    header.frame = CGRect(x: pad, y: Metrics.contentTopPadding, width: width, height: Metrics.headerHeight)
    let lh = ceil(headerLabel.intrinsicContentSize.height)
    headerLabel.frame = CGRect(x: 0, y: floor((Metrics.headerHeight - lh) / 2), width: width, height: lh)
    message.preferredMaxLayoutWidth = width
    let mh = ceil(message.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
    message.frame = CGRect(x: pad, y: header.frame.maxY + 6, width: width, height: mh)
    AccessorySidebarProbe.record("properties", header)
  }
}

final class AccessorySidebarMultiSelectionView: DesktopSurface {
  private typealias Metrics = HaruMetrics.AccessorySidebar
  private let countLabel = NSTextField(labelWithString: "")
  private let captionLabel = NSTextField(wrappingLabelWithString: String(localized: "Use the selection bar to edit selected tasks."))
  private let doneButton: HaruButton

  init(onDone: @escaping () -> Void) {
    doneButton = HaruButton(
      String(localized: "Done"),
      variant: .secondary,
      scale: .compact,
      action: onDone)
    super.init()
    countLabel.font = .systemFont(ofSize: 13, weight: .semibold)
    countLabel.textColor = HaruColors.textPrimary
    countLabel.alignment = .center
    captionLabel.font = .systemFont(ofSize: 11)
    captionLabel.textColor = HaruColors.textSecondary
    captionLabel.alignment = .center
    captionLabel.maximumNumberOfLines = 0
    captionLabel.lineBreakMode = .byWordWrapping
    countLabel.translatesAutoresizingMaskIntoConstraints = false
    captionLabel.translatesAutoresizingMaskIntoConstraints = false
    doneButton.setAccessibilityLabel(String(localized: "Done"))
    let stack = NSStackView(views: [countLabel, captionLabel, doneButton])
    stack.orientation = .vertical
    stack.alignment = .centerX
    stack.spacing = 10
    stack.setCustomSpacing(12, after: captionLabel)
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.horizontalPadding),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.horizontalPadding),
      stack.topAnchor.constraint(equalTo: topAnchor, constant: Metrics.contentTopPadding),
      captionLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
    ])
  }
  required init?(coder: NSCoder) { nil }

  func update(count: Int) {
    countLabel.stringValue = String(localized: "\(count) tasks selected")
  }
}

final class AccessorySidebarTaskEditor: DesktopSurface, RetainedSurface {
  private typealias Metrics = HaruMetrics.AccessorySidebar
  private(set) var taskID: UUID
  private let w: TaskList
  private let session: SidebarSession
  private let identifierField = NSTextField(labelWithString: "")
  private let titleField = NSTextField(wrappingLabelWithString: "")
  let inspector: TaskPropertiesInspector
  private var binder: AccessorySidebarScrollBinder?

  init(w: TaskList, session: SidebarSession, row: Todo) {
    self.w = w
    self.session = session
    taskID = row.id
    inspector = TaskPropertiesInspector(w: w, row: row)
    super.init()
    identifierField.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    identifierField.textColor = HaruColors.textSecondary
    identifierField.lineBreakMode = .byTruncatingTail
    identifierField.setAccessibilityRole(.staticText)
    titleField.font = .systemFont(ofSize: 13, weight: .semibold)
    titleField.textColor = HaruColors.textPrimary
    titleField.maximumNumberOfLines = 2
    titleField.lineBreakMode = .byTruncatingTail
    titleField.setAccessibilityRole(.staticText)
    addSubview(identifierField)
    addSubview(titleField)
    addSubview(inspector.view)
    refresh(row: row)
    attachViewportIfNeeded()
  }
  required init?(coder: NSCoder) { nil }

  func refresh(row: Todo) {
    if taskID != row.id {
      taskID = row.id
      inspector.update(row: row)
    }
    let identifier = w.catalog.identifier(for: row) ?? ""
    if identifierField.stringValue != identifier { identifierField.stringValue = identifier }
    identifierField.isHidden = identifier.isEmpty
    if titleField.stringValue != row.name {
      titleField.stringValue = row.name
      titleField.toolTip = nil
      titleField.setAccessibilityHelp(row.name)
    }
    needsLayout = true
  }

  func dismissPresentations() {
    inspector.dismissPresentations()
  }

  func activate() { inspector.activate() }
  func deactivate() { inspector.deactivate() }

  private func attachViewportIfNeeded() {
    guard binder == nil else { return }
    guard let scroll = inspector.view.firstDescendant(of: NSScrollView.self) else { return }
    let binder = AccessorySidebarScrollBinder(position: session.propertiesPosition)
    binder.attach(scroll)
    self.binder = binder
  }

  override func layout() {
    super.layout()
    let pad = Metrics.horizontalPadding
    let width = max(0, bounds.width - pad * 2)
    var y = Metrics.contentTopPadding
    if !identifierField.isHidden {
      let height = ceil(identifierField.intrinsicContentSize.height)
      identifierField.frame = CGRect(x: pad, y: y, width: width, height: height)
      y += height + 4
    } else {
      identifierField.frame = .zero
    }
    let font = titleField.font ?? NSFont.systemFont(ofSize: 13, weight: .semibold)
    let measured = (titleField.stringValue as NSString).boundingRect(
      with: CGSize(width: max(1, width), height: .greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin, .usesFontLeading],
      attributes: [.font: font])
    let lineHeight = ceil(font.ascender - font.descender + font.leading)
    let height = min(max(ceil(measured.height), ceil(titleField.intrinsicContentSize.height)), lineHeight * 2)
    titleField.frame = CGRect(x: pad, y: y, width: width, height: max(lineHeight, height))
    y += titleField.frame.height
    inspector.view.frame = CGRect(x: 0, y: y, width: bounds.width, height: max(0, bounds.height - y))
    attachViewportIfNeeded()
    binder?.restoreIfNeeded()
  }
}

final class AccessorySidebarHabitHost: DesktopSurface, RetainedSurface {
  let habitID: String
  private let controller: HabitInspector
  private var binder: AccessorySidebarScrollBinder?
  private let session: SidebarSession

  init(w: TaskList, session: SidebarSession, habit: CollectionRecord) {
    self.session = session
    habitID = habit.id
    controller = HabitInspector(w: w, record: habit)
    super.init()
    addSubview(controller.view)
    attachViewportIfNeeded()
  }
  required init?(coder: NSCoder) { nil }

  private func attachViewportIfNeeded() {
    guard binder == nil, let scroll = controller.view.firstDescendant(of: NSScrollView.self) else { return }
    let binder = AccessorySidebarScrollBinder(position: session.propertiesPosition)
    binder.attach(scroll)
    self.binder = binder
  }

  func activate() { controller.activate() }
  func deactivate() { controller.deactivate() }

  override func layout() {
    super.layout()
    controller.view.frame = bounds
    attachViewportIfNeeded()
    binder?.restoreIfNeeded()
  }
}

final class AccessorySidebarSchedulePage: DesktopSurface, RetainedSurface {
  private let w: TaskList
  private let session: SidebarSession
  private let panel: CalendarPanel
  private var binder: AccessorySidebarScrollBinder
  private var calendarSubscription: AnyCancellable?
  private var lastDay: Date
  private var active = true

  init(w: TaskList, session: SidebarSession) {
    self.w = w
    self.session = session
    let date = session.calendar.date
    lastDay = Calendar.current.startOfDay(for: date)
    panel = CalendarPanel(w: w, calendar: session.calendar, embedded: true, accessory: true)
    binder = AccessorySidebarScrollBinder(position: session.schedulePosition(on: date))
    super.init()
    addSubview(panel)
    attachViewport()
    installCalendarSubscription()
  }
  required init?(coder: NSCoder) { nil }

  func activate() {
    guard !active else { return }
    active = true
    installCalendarSubscription()
    panel.activate()
    calendarChanged()
    needsLayout = true
  }

  func deactivate() {
    guard active else { return }
    active = false
    calendarSubscription?.cancel()
    calendarSubscription = nil
    panel.deactivate()
  }

  private func installCalendarSubscription() {
    calendarSubscription?.cancel()
    calendarSubscription = session.calendar.objectWillChange
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in
        guard let self, self.active else { return }
        self.calendarChanged()
      }
  }

  private func attachViewport() {
    guard binder.scroll == nil, let scroll = firstDescendant(of: NSScrollView.self) else { return }
    binder.attach(scroll)
  }

  private func calendarChanged() {
    let day = Calendar.current.startOfDay(for: session.calendar.date)
    guard day != lastDay else { return }
    lastDay = day
    binder.setPosition(session.schedulePosition(on: session.calendar.date), restore: true)
  }

  override func layout() {
    super.layout()
    if panel.frame != bounds {
      panel.frame = bounds
      panel.needsLayout = true
    }
    attachViewport()
    binder.restoreIfNeeded()
  }
}

final class AccessorySidebarPropertiesPage: DesktopSurface, RetainedSurface {
  private let w: TaskList
  private let session: SidebarSession
  private var taskEditor: AccessorySidebarTaskEditor?
  private var projectHost: AccessorySidebarProjectHost?
  private var habitHost: AccessorySidebarHabitHost?
  private let emptyView = AccessorySidebarEmptyView()
  private let multiView: AccessorySidebarMultiSelectionView
  private weak var displayedTarget: NSView?
  private weak var displayedKeptHidden: NSView?
  private var lastSingleTaskID: UUID?
  private var restricted = false
  private var active = true

  init(w: TaskList, session: SidebarSession) {
    self.w = w
    self.session = session
    multiView = AccessorySidebarMultiSelectionView { [weak w] in w?.endSelection() }
    super.init()
    emptyView.isHidden = true
    multiView.isHidden = true
    addSubview(emptyView)
    addSubview(multiView)
  }
   required init?(coder: NSCoder) { nil }

  func activate() {
    guard !active else { return }
    active = true
    updateRetainedActivation()
  }

  func deactivate() {
    guard active else { return }
    active = false
    updateRetainedActivation()
  }

  private func updateRetainedActivation() {
    let visible = active ? displayedTarget : nil
    for view in [taskEditor, projectHost, habitHost].compactMap({ $0 }) {
      guard let retained = view as? RetainedSurface else { continue }
      if view === visible { retained.activate() } else { retained.deactivate() }
    }
  }

  func refresh(projectOverride: String?, restricted: Bool) {
    self.restricted = restricted
    let explicitProject = projectOverride.flatMap {
      !restricted && w.catalog.activeGroup($0) != nil ? $0 : nil
    }
    let selection = explicitProject.map(TaskList.ContextualSelection.project) ?? w.contextualSelection
    switch selection {
    case .task(let id):
      guard let row = w.item(id) else {
        releaseTaskEditor()
        releaseProjectHost()
        releaseHabitHost()
        display(emptyView)
        return
      }
      releaseProjectHost()
      releaseHabitHost()
      lastSingleTaskID = id
      display(taskEditor(for: row))
    case .tasks(let ids):
      releaseProjectHost()
      releaseHabitHost()
      var keep: AccessorySidebarTaskEditor?
      if w.selecting, let last = lastSingleTaskID, ids.contains(last),
        let editor = taskEditor, editor.taskID == last
      {
        keep = editor
      } else {
        lastSingleTaskID = nil
        releaseTaskEditor()
      }
      multiView.update(count: ids.count)
      display(multiView, keptHidden: keep)
    case .habit(let id):
      lastSingleTaskID = nil
      releaseTaskEditor()
      releaseProjectHost()
      guard let habit = w.selectedHabit, habit.id == id else {
        releaseHabitHost()
        display(emptyView)
        return
      }
      display(habitHost(for: habit))
    case .project(let id):
      lastSingleTaskID = nil
      releaseTaskEditor()
      releaseHabitHost()
      guard let project = w.catalog.activeGroup(id) ?? w.catalog.records.first(where: { $0.id == id }) else {
        releaseProjectHost()
        display(emptyView)
        return
      }
      display(projectHost(for: project, follow: explicitProject != nil))
    case .none:
      lastSingleTaskID = nil
      releaseTaskEditor()
      releaseProjectHost()
      releaseHabitHost()
      display(emptyView)
    }
  }

  private func taskEditor(for row: Todo) -> AccessorySidebarTaskEditor {
    if let taskEditor {
      taskEditor.refresh(row: row)
      return taskEditor
    }
    let editor = AccessorySidebarTaskEditor(w: w, session: session, row: row)
    taskEditor = editor
    addSubview(editor)
    return editor
  }

  private func projectHost(for project: CollectionRecord, follow: Bool) -> AccessorySidebarProjectHost {
    if let projectHost, projectHost.projectID == project.id {
      projectHost.refresh(follow: follow)
      return projectHost
    }
    releaseProjectHost()
    let host = AccessorySidebarProjectHost(w: w, session: session, project: project, followSelection: follow)
    projectHost = host
    addSubview(host)
    return host
  }

  private func habitHost(for habit: CollectionRecord) -> AccessorySidebarHabitHost {
    if let habitHost, habitHost.habitID == habit.id { return habitHost }
    releaseHabitHost()
    let host = AccessorySidebarHabitHost(w: w, session: session, habit: habit)
    habitHost = host
    addSubview(host)
    return host
  }

  private func releaseTaskEditor() {
    taskEditor?.deactivate()
    taskEditor?.removeFromSuperview()
    taskEditor = nil
  }

  private func releaseProjectHost() {
    projectHost?.deactivate()
    projectHost?.removeFromSuperview()
    projectHost = nil
  }

  private func releaseHabitHost() {
    habitHost?.deactivate()
    habitHost?.removeFromSuperview()
    habitHost = nil
  }

  private func display(_ target: NSView, keptHidden: NSView? = nil) {
    if target.superview !== self { addSubview(target) }
    if displayedTarget === target, displayedKeptHidden === keptHidden { return }
    displayedTarget = target
    displayedKeptHidden = keptHidden
    let candidates: [NSView?] = [taskEditor, projectHost, habitHost, emptyView, multiView]
    for view in candidates.compactMap({ $0 }) {
      let visible = view === target
      view.isHidden = !visible
      view.setAccessibilityHidden(!visible)
    }
    if let keptHidden {
      keptHidden.isHidden = true
      keptHidden.setAccessibilityHidden(true)
    }
    updateRetainedActivation()
    needsLayout = true
    layoutSubtreeIfNeeded()
  }

  func dismissPresentations() {
    taskEditor?.dismissPresentations()
    projectHost?.dismissPresentations()
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    restricted ? nil : super.hitTest(point)
  }

  override func layout() {
    super.layout()
    let views: [NSView?] = [taskEditor, projectHost, habitHost, emptyView, multiView]
    for view in views.compactMap({ $0 }) where view.frame != bounds {
      view.frame = bounds
      view.needsLayout = true
      view.layoutSubtreeIfNeeded()
    }
  }
}

import AppKit
import Combine

enum ProjectRequest {
  case appearance, child, move, delete
  static let notification = Notification.Name("HaruTasksProjectRequest")
}

final class TaskFiltersController: NSViewController {
  private let choices: TaskFilterOptions
  private var w: TaskList { choices.w }
  private let close: () -> Void
  private var category: String?
  private let search = BoardSearchField()
  private let root = BoardPanelSurface()
  private let conditions = NSScrollView()
  private let results = NSScrollView()
  private let header = NSTextField(labelWithString: "")
  private let summary = NSTextField(labelWithString: "")
  private lazy var back = BoardButton("", symbol: "chevron.left") { [weak self] in self?.goBack() }
  private lazy var clear = BoardButton("Clear all") { [weak self] in
    self?.w.clearFilterCriteria()
    self?.open(nil)
  }
  private lazy var advanced = BoardButton("Advanced…") { [weak self] in self?.editAdvanced() }
  private let rowHeight = HaruMetrics.Menu.rowHeight
  private var buttons: [BoardMenuItem] = []
  private var index = 0
  private var observation: AnyCancellable?

  init(_ w: TaskList, close: @escaping () -> Void) {
    choices = TaskFilterOptions(w: w)
    self.close = close
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError() }

  override func loadView() {
    view = root
    root.wantsLayer = true
    root.setFrameSize(CGSize(width: HaruMetrics.Menu.width, height: HaruMetrics.Menu.listHeight + 56))
    header.font = .boldSystemFont(ofSize: 13)
    summary.font = .systemFont(ofSize: 11)
    summary.textColor = .secondaryLabelColor
    summary.alignment = .right
    back.setAccessibilityLabel("Back")
    for scroll in [conditions, results] {
      scroll.hasVerticalScroller = true
      scroll.scrollerStyle = .overlay
      scroll.autohidesScrollers = true
      scroll.drawsBackground = false
    }
    for control in [back, clear, header, conditions, search, results, advanced, summary] as [NSView] {
      root.addSubview(control)
    }
    root.onKeyDown = { [weak self] event in
      guard let self else { return false }
      switch event.keyCode {
      case 125, 126:
        if !self.buttons.isEmpty {
          self.highlight((self.index + self.buttons.count + (event.keyCode == 125 ? 1 : -1)) % self.buttons.count)
        }
      default: return false
      }
      return true
    }
    search.onCancel = { [weak self] in self?.goBack() }
    search.onKey = root.onKeyDown
    search.onSubmit = { [weak self] in
      guard let self, self.buttons.indices.contains(self.index) else { return }
      self.buttons[self.index].click()
    }
    search.onChange = { [weak self] _ in self?.index = 0; self?.reload() }
    observation = w.$filter.dropFirst().receive(on: RunLoop.main).sink { [weak self] _ in self?.reload() }
    reload()
  }

  override func viewDidAppear() {
    super.viewDidAppear()
    search.focus()
  }

  override func cancelOperation(_ sender: Any?) { goBack() }

  private func goBack() {
    if category == nil { close() } else { open(nil) }
  }

  private func editAdvanced() {
    close()
    w.editingSearch = CollectionRecord(kind: .search, filter: w.filter.criteriaOnly, name: "")
  }

  private func open(_ field: String?) {
    category = field
    search.field.stringValue = ""
    index = 0
    reload()
    search.focus()
  }

  private func edit(_ field: String) {
    if ["blocked", "blocking", "waiting", "available"].contains(field) { open("dependencies") }
    else if choices.categories.contains(where: { $0.id == field }) { open(field) }
    else { editAdvanced() }
  }

  private func choose(_ option: TaskFilterOptions.Option) {
    if let rule = option.rule {
      w.toggleFilterValue(rule)
      close()
    } else if ["starred", "filesOnly"].contains(option.id) {
      w.replaceCondition(option.id)
      close()
    } else {
      open(option.id)
    }
  }

  private func highlight(_ selected: Int, scroll: Bool = true) {
    if buttons.indices.contains(index) { buttons[index].keyboardHighlighted = false }
    index = selected
    guard buttons.indices.contains(index) else { return }
    buttons[index].keyboardHighlighted = true
    if scroll { buttons[index].scrollToVisible(buttons[index].bounds) }
  }

  private func reload() {
    let width = root.bounds.width - 16
    let top = category == nil
    let active = w.filterConditions
    let visible = top ? active : []
    back.isHidden = top
    back.frame = CGRect(x: 8, y: 7, width: 24, height: rowHeight)
    header.stringValue = choices.categories.first { $0.id == category }?.title ?? "Filters"
    header.frame = CGRect(x: top ? 14 : 36, y: 13, width: width - 100, height: 20)
    clear.frame = CGRect(x: width - 54, y: 7, width: 60, height: rowHeight)
    clear.isEnabled = w.hasActiveFilter
    conditions.isHidden = visible.isEmpty
    conditions.frame = CGRect(x: 8, y: 10 + rowHeight, width: width, height: CGFloat(min(3, visible.count)) * rowHeight)
    let list = BoardFlipped(frame: CGRect(x: 0, y: 0, width: width, height: CGFloat(visible.count) * rowHeight))
    for (i, condition) in visible.enumerated() {
      let edit = BoardButton(condition.label) { [weak self] in self?.edit(condition.id) }
      let remove = BoardButton("", symbol: "xmark") { [weak self] in self?.w.replaceCondition(condition.id) }
      remove.setAccessibilityLabel("Remove " + condition.label)
      edit.frame = CGRect(x: 6, y: CGFloat(i) * rowHeight, width: width - 34, height: rowHeight)
      remove.frame = CGRect(x: width - 28, y: edit.frame.minY, width: 28, height: rowHeight)
      list.addSubview(edit)
      list.addSubview(remove)
    }
    conditions.documentView = list
    search.placeholder = top ? "Add filter" : "Search values"
    search.frame = CGRect(x: 8, y: conditions.frame.maxY + 5, width: width, height: HaruMetrics.Menu.searchHeight)
    advanced.isHidden = !top
    advanced.frame = CGRect(x: 14, y: root.bounds.height - rowHeight - 6, width: 80, height: rowHeight)
    summary.isHidden = !top || active.count < 2
    summary.stringValue = "\(active.count) conditions · Match all"
    summary.frame = CGRect(x: 94, y: advanced.frame.minY + 6, width: width - 90, height: 18)
    let y = search.frame.maxY + 5
    results.frame = CGRect(x: 8, y: y, width: width,
      height: (top ? advanced.frame.minY : root.bounds.height) - y - 6)
    let text = search.field.stringValue
    let options = (category.map(choices.values) ?? choices.categories).filter {
      text.isEmpty || $0.title.localizedStandardContains(text)
    }
    let document = BoardFlipped(frame: CGRect(x: 0, y: 0, width: width, height: CGFloat(max(1, options.count)) * rowHeight))
    if options.isEmpty {
      let empty = NSTextField(labelWithString: "No results")
      empty.textColor = .secondaryLabelColor
      empty.frame = document.bounds.insetBy(dx: 10, dy: 4)
      document.addSubview(empty)
    }
    buttons = options.enumerated().map { i, option in
      let glyph = category == "priority" ? TaskPriorityGlyph(priority: Int(option.rule?.value ?? "")) : nil
      let button = BoardMenuItem(option.title, selected: choices.isSelected(option, active), glyph: glyph,
        submenu: top && !["starred", "filesOnly"].contains(option.id)) { [weak self] in self?.choose(option) }
      button.frame = CGRect(x: 0, y: CGFloat(i) * rowHeight, width: width, height: rowHeight)
      button.onHover = { [weak self] in self?.highlight(i, scroll: false) }
      document.addSubview(button)
      return button
    }
    results.documentView = document
    highlight(min(index, max(0, buttons.count - 1)))
  }
}

/// The toolbar is present only for a running or paused session.
final class ActiveFocusController: NSViewController {
  private let w: TaskList
  private let document = BoardFlipped()
  private let timer = NSTextField(labelWithString: "")
  private let phase = NSTextField(labelWithString: "")
  private let subject = BoardButton("") {}
  private let mode = NSTextField(labelWithString: "")
  private lazy var pause = NSButton(title: "Pause", target: self, action: #selector(togglePause))
  private lazy var history = BoardButton("Session history") { [weak self] in
    self?.expanded.toggle()
    self?.updateDetails()
  }
  private var details: [NSView] = []
  private var expanded = false
  private var lastNotice: UUID?
  private var observation: AnyCancellable?

  init(_ w: TaskList) {
    self.w = w
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError() }

  override func loadView() {
    let scroll = NSScrollView(frame: CGRect(x: 0, y: 0, width: 320, height: 410))
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.scrollerStyle = .overlay
    scroll.drawsBackground = false
    scroll.documentView = document
    view = boardPopoverSurface(scroll)
    document.setFrameSize(scroll.frame.size)
    subject.alignment = .center
    subject.frame = CGRect(x: 16, y: 15, width: 288, height: 24)
    subject.click = { [weak self] in self?.openSubject() }
    mode.frame = CGRect(x: 16, y: 42, width: 288, height: 20)
    mode.textColor = .secondaryLabelColor
    timer.font = .monospacedDigitSystemFont(ofSize: 46, weight: .light)
    timer.frame = CGRect(x: 16, y: 64, width: 288, height: 60)
    phase.frame = CGRect(x: 16, y: 126, width: 288, height: 18)
    phase.textColor = .secondaryLabelColor
    for label in [timer, phase, mode] { label.alignment = .center }
    pause.frame = CGRect(x: 48, y: 156, width: 90, height: 32)
    let finish = NSButton(title: "Finish session", target: self, action: #selector(finishSession))
    finish.frame = CGRect(x: 142, y: 156, width: 130, height: 32)
    finish.bezelColor = HaruColors.nativeAccent
    for control in [subject, mode, timer, phase, pause, finish, history] as [NSView] {
      document.addSubview(control)
    }
    observation = NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
      .sink { [weak self] _ in self?.w.refreshNotificationAuthorization() }
    w.refreshNotificationAuthorization()
    updateDetails()
    tick()
  }

  @objc private func togglePause() { w.toggleFocusPause(); tick() }
  @objc private func finishSession() { w.finishFocus() }

  private func openSubject() {
    if let task = w.activeFocusTask {
      w.highlighted = nil
      w.selected = task.id
    } else if let id = w.standaloneFocus?.habitID, let habit = w.catalog.activeGroup(id) {
      w.activePane.openHabit(habit)
    }
  }

  func tick() {
    let task = w.activeFocusTask
    let session = w.standaloneFocus
    guard let start = task?.focusStart ?? session?.start else { return }
    if let task {
      subject.title = "Focusing on " + task.name
      mode.stringValue = ""
    } else {
      subject.title = session?.habitID.flatMap { w.catalog.activeGroup($0)?.name } ?? ""
      mode.stringValue = session?.mode.title ?? ""
    }
    subject.isHidden = subject.title.isEmpty
    subject.setAccessibilityLabel(subject.title)
    let phases = task.flatMap { try? FocusPhase.plan($0) } ?? session?.phases ?? []
    let now = w.focusPausedAt ?? Date()
    let current = phases.first { $0.end > now }
    let end = current?.end ?? phases.last?.end
    let seconds = max(0, Int(end?.timeIntervalSince(now).rounded(.up) ?? now.timeIntervalSince(start)))
    timer.stringValue = String(format: "%02d:%02d", seconds / 60, seconds % 60)
    if let current, phases.count > 1 {
      phase.stringValue = current.work ? "Focus · round \(current.round) of 4" : "Break · round \(current.round)"
    } else { phase.stringValue = "" }
    pause.title = w.focusPausedAt == nil ? "Pause" : "Resume"
    if lastNotice != w.feedback.notice(for: .focus)?.id { updateDetails() }
  }

  private func updateDetails() {
    details.forEach { $0.removeFromSuperview() }
    details.removeAll()
    var y: CGFloat = 204
    func add(_ item: NSView, height: CGFloat) {
      item.frame = CGRect(x: 16, y: y, width: 288, height: height)
      document.addSubview(item)
      details.append(item)
      y += height + 6
    }
    let notice = w.feedback.notice(for: .focus)
    lastNotice = notice?.id
    if let notice {
      let label = NSTextField(wrappingLabelWithString: [notice.title, notice.detail].compactMap { $0 }.joined(separator: "\n"))
      label.font = .systemFont(ofSize: 12)
      label.preferredMaxLayoutWidth = 288
      add(label, height: label.fittingSize.height)
      if let action = notice.action {
        add(BoardButton(action.title) { action.handler() }, height: 24)
      }
    }
    var entries: [(title: String, start: Date, end: Date)] = []
    for task in w.items where !task.trashed {
      for session in task.sessions ?? [] { entries.append((task.name, session.start, session.end)) }
    }
    for record in w.standaloneFocusHistory { entries.append(("Independent session", record.start, record.end)) }
    history.isHidden = entries.isEmpty
    history.imagePosition = .imageLeading
    history.image = NSImage(systemSymbolName: expanded ? "chevron.down" : "chevron.right", accessibilityDescription: nil)
    history.setAccessibilityExpanded(expanded)
    history.frame = CGRect(x: 16, y: y, width: 288, height: 26)
    y += 32
    if expanded {
      for entry in entries.sorted(by: { $0.end > $1.end }).prefix(10) {
        let title = NSTextField(labelWithString: entry.title)
        title.lineBreakMode = .byTruncatingTail
        let duration = NSTextField(labelWithString: "\(max(1, Int(entry.end.timeIntervalSince(entry.start) / 60)))m")
        duration.textColor = .secondaryLabelColor
        duration.setContentCompressionResistancePriority(.required, for: .horizontal)
        add(NSStackView(views: [title, NSView(), duration]), height: 20)
      }
    }
    document.setFrameSize(CGSize(width: 320, height: max(y + 12, 410)))
  }
}

import AppKit
import Combine

final class AccessorySidebarInspectorRow: NSView {
  private let labelField = NSTextField(labelWithString: "")
  private let content: NSView

  init(label: String, content: NSView, labelWidth: CGFloat = 82) {
    self.content = content
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    labelField.stringValue = label
    labelField.font = HaruTypography.propertyLabel
    labelField.textColor = HaruColors.textSecondary
    labelField.lineBreakMode = .byTruncatingTail
    labelField.translatesAutoresizingMaskIntoConstraints = false
    labelField.widthAnchor.constraint(equalToConstant: labelWidth).isActive = true
    content.translatesAutoresizingMaskIntoConstraints = false
    addSubview(labelField)
    addSubview(content)
    NSLayoutConstraint.activate([
      labelField.leadingAnchor.constraint(equalTo: leadingAnchor),
      labelField.centerYAnchor.constraint(equalTo: centerYAnchor),
      content.leadingAnchor.constraint(equalTo: labelField.trailingAnchor, constant: 8),
      content.trailingAnchor.constraint(equalTo: trailingAnchor),
      content.topAnchor.constraint(equalTo: topAnchor),
      content.bottomAnchor.constraint(equalTo: bottomAnchor),
      heightAnchor.constraint(greaterThanOrEqualToConstant: HaruMetrics.compactControlHeight),
    ])
  }
  required init?(coder: NSCoder) { nil }
}

private final class AccessorySidebarSeparator: DesktopSurface {
  convenience init() {
    self.init(HaruColors.borderSubtle)
  }
  override init(_ fill: NSColor) {
    super.init(fill)
    translatesAutoresizingMaskIntoConstraints = false
    heightAnchor.constraint(equalToConstant: 1).isActive = true
  }
  required init?(coder: NSCoder) { nil }
}

final class AccessorySidebarProjectInspector: DesktopSurface, RetainedSurface {
  private typealias Metrics = HaruMetrics.AccessorySidebar
  private let w: TaskList
  private let session: SidebarSession
  private let projectID: String
  private let scroll = NSScrollView()
  private let document = FlippedDocument()
  private let stack = NSStackView()
  private var binder: AccessorySidebarScrollBinder?
  private var subscription: AnyCancellable?
  private var lastRevision: Int?
  private var lastCatalog: UUID?
  private var lastLibrary: UUID?
  private var progressLabel: NSTextField?
  private var editingNote = false
  private var sheet: NSWindow?
  private var active = true
  private var refreshWhenActive = false

  init(w: TaskList, session: SidebarSession, project: CollectionRecord) {
    self.w = w
    self.session = session
    projectID = project.id
    super.init()
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.verticalScrollElasticity = .allowed
    scroll.horizontalScrollElasticity = .none
    document.translatesAutoresizingMaskIntoConstraints = false
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 10
    stack.translatesAutoresizingMaskIntoConstraints = false
    document.addSubview(stack)
    scroll.documentView = document
    addSubview(scroll)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: Metrics.horizontalPadding),
      stack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -Metrics.horizontalPadding),
      stack.topAnchor.constraint(equalTo: document.topAnchor, constant: Metrics.contentTopPadding),
      stack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -16),
      document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
    ])
    binder = AccessorySidebarScrollBinder(position: session.propertiesPosition)
    binder?.attach(scroll)
    lastRevision = project.revision
    lastCatalog = w.catalogRevision
    lastLibrary = w.libraryRevision
    rebuild(project)
    installSubscription()
  }
  required init?(coder: NSCoder) { nil }

  func activate() {
    guard !active else { return }
    active = true
    installSubscription()
    guard refreshWhenActive else { return }
    refreshWhenActive = false
    refresh()
  }

  func deactivate() {
    guard active else { return }
    active = false
    refreshWhenActive = true
    subscription?.cancel()
    subscription = nil
    closeSheet()
  }

  private func installSubscription() {
    subscription?.cancel()
    subscription = w.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
      guard let self else { return }
      if self.active { self.refresh() } else { self.refreshWhenActive = true }
    }
  }

  override func layout() {
    super.layout()
    scroll.frame = bounds
    binder?.restoreIfNeeded()
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if newWindow == nil { closeSheet() }
    super.viewWillMove(toWindow: newWindow)
  }

  func refresh() {
    guard active else {
      refreshWhenActive = true
      return
    }
    guard let latest = currentProject() else { return }
    if lastLibrary != w.libraryRevision {
      lastLibrary = w.libraryRevision
      updateProgress()
    }
    let projectChanged = lastRevision != latest.revision || lastCatalog != w.catalogRevision
    guard projectChanged, !isEditingText else { return }
    lastRevision = latest.revision
    lastCatalog = w.catalogRevision
    rebuild(latest)
  }

  private var isEditingText: Bool {
    guard let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor,
      let delegate = editor.delegate as? NSView else { return false }
    return delegate.isDescendant(of: self)
  }

  private func currentProject() -> CollectionRecord? {
    w.catalog.activeGroup(projectID) ?? w.catalog.records.first(where: { $0.id == projectID })
  }

  private func updateProgress() {
    guard let label = progressLabel else { return }
    let summary = w.listSummary(for: projectID, includeDescendants: true)
    let value = "\(summary.completedCount)/\(summary.totalCount)"
    if label.stringValue != value { label.stringValue = value }
  }

  private func rebuild(_ project: CollectionRecord) {
    let previousOrigin = scroll.contentView.bounds.origin
    for view in stack.arrangedSubviews {
      stack.removeArrangedSubview(view)
      view.removeFromSuperview()
    }
    progressLabel = nil
    let plan = project.planning ?? ProjectPlan()

    let header = makeHeader(project)
    addView(header)
    stack.setCustomSpacing(8, after: header)

    let caption = NSTextField(labelWithString: String(localized: "Properties").uppercased())
    caption.font = .systemFont(ofSize: 11, weight: .semibold)
    caption.textColor = HaruColors.textSecondary
    caption.setAccessibilityRole(.staticText)
    addView(caption)

    var coreRows: [NSView] = []
    let appearance = NativeChoice(
      label: String(localized: "Edit list appearance"),
      title: project.color?.capitalized ?? String(localized: "Default"),
      symbol: project.listIconName,
      tint: project.listTintColor,
      action: { [weak self] in self?.showAppearance() })
    coreRows.append(makeChoiceRow(String(localized: "Icon & color"), choice: appearance))
    let parentName = project.parentID.flatMap { w.catalog.activeGroup($0)?.name } ?? String(localized: "Root")
    let inside = NativeChoice(
      label: String(localized: "Inside"),
      title: parentName,
      placeholder: project.parentID == nil,
      action: { [weak self] in self?.showMove() })
    coreRows.append(makeChoiceRow(String(localized: "Inside"), choice: inside))
    addView(makeRowGroup(coreRows))

    let hasOptionalPlanning = plan.status != nil || plan.health != nil || (plan.priority ?? 0) > 0
      || plan.start != nil || plan.target != nil
      || !plan.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    if hasOptionalPlanning {
      addView(AccessorySidebarSeparator())
      var rows: [NSView] = []
      if let status = plan.status {
        let options = ProjectPlan.statuses.map { value in
          HaruSelectionOption(
            id: value,
            title: value,
            systemImage: status == value ? plan.statusIcon : "circle",
            color: status == value ? plan.statusColor : HaruColors.statusNeutral)
        } + [HaruSelectionOption(id: "__clear__", title: String(localized: "Clear status"))]
        let select = HaruSelect<String>(
          label: String(localized: "Status"),
          selection: status,
          options: options,
          expand: true,
          onSelect: { [weak self] chosen in
            self?.updatePlan { $0.status = chosen == "__clear__" ? nil : chosen }
          })
        rows.append(AccessorySidebarInspectorRow(label: String(localized: "Status"), content: select))
      }
      if let health = plan.health {
        let options = ProjectPlan.healths.map { value in
          let dot: NSColor = value == "At risk" ? HaruColors.statusWaiting
            : value == "Off track" ? HaruColors.statusOverdue : HaruColors.statusDone
          return HaruSelectionOption(id: value, title: value, color: dot)
        } + [HaruSelectionOption(id: "__clear__", title: String(localized: "Clear health"))]
        let select = HaruSelect<String>(
          label: String(localized: "Health"),
          selection: health,
          options: options,
          expand: true,
          onSelect: { [weak self] chosen in
            self?.updatePlan { $0.health = chosen == "__clear__" ? nil : chosen }
          })
        rows.append(AccessorySidebarInspectorRow(label: String(localized: "Health"), content: select))
      }
      if let priority = plan.priority, priority > 0 {
        let options: [HaruSelectionOption<Int>] = [
          .init(id: 3, title: String(localized: "High"), systemImage: "flag.fill", color: HaruColors.priorityHigh),
          .init(id: 2, title: String(localized: "Medium"), systemImage: "flag.fill", color: HaruColors.priorityMedium),
          .init(id: 1, title: String(localized: "Low"), systemImage: "flag.fill", color: HaruColors.priorityLow),
          .init(id: 0, title: String(localized: "Clear priority"), systemImage: "xmark"),
        ]
        let select = HaruSelect<Int>(
          label: String(localized: "Priority"),
          selection: priority,
          options: options,
          expand: true,
          onSelect: { [weak self] chosen in
            self?.updatePlan { $0.priority = chosen == 0 ? nil : chosen }
          })
        rows.append(AccessorySidebarInspectorRow(label: String(localized: "Priority"), content: select))
      }
      if let start = plan.start {
        let picker = HaruDatePicker(
          label: String(localized: "Start date"),
          date: start,
          onClear: { [weak self] in self?.updatePlan { $0.start = nil } },
          onSelect: { [weak self] next in self?.updatePlan { $0.start = next } })
        rows.append(AccessorySidebarInspectorRow(label: String(localized: "Start date"), content: picker))
      }
      if let target = plan.target {
        let picker = HaruDatePicker(
          label: String(localized: "Target date"),
          date: target,
          onClear: { [weak self] in self?.updatePlan { $0.target = nil } },
          onSelect: { [weak self] next in self?.updatePlan { $0.target = next } })
        rows.append(AccessorySidebarInspectorRow(label: String(localized: "Target date"), content: picker))
      }
      if !plan.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || editingNote {
        let field = HaruTextField(
          title: String(localized: "Linked note"),
          text: plan.note,
          placeholder: String(localized: "Note reference"),
          variant: .subtle,
          scale: .compact,
          onChange: { [weak self] value in
            guard let self else { return }
            self.updatePlan { $0.note = value }
          })
        field.onSubmit = { [weak self] in
          guard let self else { return }
          self.editingNote = false
          self.refresh()
        }
        rows.append(AccessorySidebarInspectorRow(label: String(localized: "Linked note"), content: field))
      }
      if !rows.isEmpty {
        addView(makeRowGroup(rows))
      }
    }

    let hasUnset = plan.status == nil || plan.health == nil || (plan.priority ?? 0) == 0
      || plan.start == nil || plan.target == nil
      || plan.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    if hasUnset {
      var items: [NativeChoice.Item] = []
      if plan.status == nil {
        items.append(NativeChoice.Item(
          title: String(localized: "Status"),
          symbol: "circle.dotted",
          perform: { [weak self] in self?.updatePlan { $0.status = ProjectPlan.statuses.first ?? "Planned" } }))
      }
      if plan.health == nil {
        items.append(NativeChoice.Item(
          title: String(localized: "Health"),
          symbol: "heart",
          perform: { [weak self] in self?.updatePlan { $0.health = ProjectPlan.healths.first ?? "On track" } }))
      }
      if (plan.priority ?? 0) == 0 {
        items.append(NativeChoice.Item(
          title: String(localized: "Priority"),
          symbol: "flag",
          perform: { [weak self] in self?.updatePlan { $0.priority = 1 } }))
      }
      if plan.start == nil {
        items.append(NativeChoice.Item(
          title: String(localized: "Start date"),
          symbol: "play",
          perform: { [weak self] in self?.updatePlan { $0.start = Date() } }))
      }
      if plan.target == nil {
        items.append(NativeChoice.Item(
          title: String(localized: "Target date"),
          symbol: "flag.checkered",
          perform: { [weak self] in
            self?.updatePlan {
              $0.target = Calendar.current.date(byAdding: .day, value: 14, to: Date()) ?? Date()
            }
          }))
      }
      if plan.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        items.append(NativeChoice.Item(
          title: String(localized: "Linked note"),
          symbol: "doc.text",
          perform: { [weak self] in
            guard let self else { return }
            self.editingNote = true
            if let latest = self.currentProject() { self.rebuild(latest) }
          }))
      }
      if !items.isEmpty {
        let choice = NativeChoice(
          label: String(localized: "Add property"),
          title: String(localized: "Add property"),
          symbol: "plus",
          placeholder: true,
          items: items)
        let button = choice.makeButton()
        choice.configure(button)
        addView(button)
        button.heightAnchor.constraint(equalToConstant: HaruMetrics.compactControlHeight).isActive = true
      }
    }

    addView(AccessorySidebarSeparator())
    addAction(String(localized: "List settings"), symbol: "gearshape") { [weak self] in
      guard let self, let latest = self.currentProject() else { return }
      self.w.listSettingsTarget = latest
    }
    addAction(String(localized: "Repeat"), symbol: "repeat") { [weak self] in
      guard let self, let latest = self.currentProject() else { return }
      self.w.repeatProject = latest
    }
    addAction(String(localized: "Open overview"), symbol: "doc.text") { [weak self] in
      guard let self else { return }
      self.w.browse(group: self.projectID)
      self.w.openProjectOverview()
    }
    if let created = project.created {
      let label = NSTextField(labelWithString: String(
        localized: "Created \(created.formatted(date: .abbreviated, time: .omitted))"))
      label.font = HaruTypography.supporting
      label.textColor = HaruColors.textSecondary
      label.toolTip = nil
      label.setAccessibilityHelp(created.formatted(date: .long, time: .shortened))
      label.setAccessibilityRole(.staticText)
      addView(label)
    }
    needsLayout = true
    guard previousOrigin != .zero else { return }
    layoutSubtreeIfNeeded()
    scroll.contentView.scroll(to: previousOrigin)
    scroll.reflectScrolledClipView(scroll.contentView)
  }

  private func makeHeader(_ project: CollectionRecord) -> NSView {
    let container = NSStackView()
    container.orientation = .vertical
    container.alignment = .leading
    container.spacing = 4
    container.translatesAutoresizingMaskIntoConstraints = false
    let titleRow = NSStackView()
    titleRow.orientation = .horizontal
    titleRow.alignment = .centerY
    titleRow.spacing = 6
    let icon = NSImageView()
    icon.image = NSImage(systemSymbolName: project.listIconName, accessibilityDescription: nil)
    icon.contentTintColor = project.listTintColor
    let title = NSTextField(labelWithString: project.name)
    title.font = .systemFont(ofSize: 15, weight: .semibold)
    title.textColor = HaruColors.textPrimary
    title.lineBreakMode = .byTruncatingTail
    title.toolTip = nil
    title.setAccessibilityHelp(project.name)
    title.setAccessibilityRole(.staticText)
    title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    titleRow.addArrangedSubview(icon)
    titleRow.addArrangedSubview(title)
    container.addArrangedSubview(titleRow)
    titleRow.widthAnchor.constraint(equalTo: container.widthAnchor).isActive = true

    let summary = w.listSummary(for: projectID, includeDescendants: true)
    let progress = NSTextField(labelWithString: "\(summary.completedCount)/\(summary.totalCount)")
    progress.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
    progress.textColor = HaruColors.textPrimary
    progressLabel = progress
    let progressRow = AccessorySidebarInspectorRow(
      label: String(localized: "Progress"),
      content: progress)
    container.addArrangedSubview(progressRow)
    progressRow.widthAnchor.constraint(equalTo: container.widthAnchor).isActive = true
    return container
  }

  private func makeChoiceRow(_ label: String, choice: NativeChoice) -> NSView {
    let button = choice.makeButton()
    choice.configure(button)
    return AccessorySidebarInspectorRow(label: label, content: button)
  }

  private func makeRowGroup(_ rows: [NSView]) -> NSStackView {
    let group = NSStackView(views: rows)
    group.orientation = .vertical
    group.alignment = .leading
    group.spacing = 2
    group.translatesAutoresizingMaskIntoConstraints = false
    for row in rows {
      row.widthAnchor.constraint(equalTo: group.widthAnchor).isActive = true
    }
    return group
  }

  private func addView(_ view: NSView) {
    view.translatesAutoresizingMaskIntoConstraints = false
    stack.addArrangedSubview(view)
    view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
  }

  private func addAction(_ title: String, symbol: String, action: @escaping () -> Void) {
    let button = BoardButton(title, symbol: symbol, click: action)
    button.font = HaruTypography.controlMedium
    button.contentTintColor = HaruColors.textPrimary
    addView(button)
    button.heightAnchor.constraint(equalToConstant: HaruMetrics.compactControlHeight).isActive = true
  }

  private func updatePlan(_ mutate: (inout ProjectPlan) -> Void) {
    guard var updated = currentProject() else { return }
    var next = updated.planning ?? ProjectPlan()
    mutate(&next)
    updated.planning = next
    _ = w.saveGroup(updated)
  }

  private func showAppearance() {
    guard let project = currentProject() else { return }
    presentSheet(ListAppearanceSheet(w: w, list: project))
  }

  private func showMove() {
    guard let project = currentProject() else { return }
    presentSheet(MoveListSheet(w: w, list: project))
  }

  private func presentSheet(_ controller: NSViewController) {
    guard let window, window.attachedSheet == nil else { return }
    let sheet = NSWindow(contentViewController: controller)
    if controller.preferredContentSize.width > 0 {
      sheet.setContentSize(controller.preferredContentSize)
    }
    self.sheet = sheet
    window.beginSheet(sheet) { [weak self] _ in
      MainActor.assumeIsolated { self?.sheet = nil }
    }
  }

  private func closeSheet() {
    guard let sheet else { return }
    if let parent = sheet.sheetParent { parent.endSheet(sheet) }
    else { sheet.close() }
    self.sheet = nil
  }

  func dismissPresentations() {
    closeSheet()
  }
}

final class AccessorySidebarProjectHost: DesktopSurface, RetainedSurface {
  private typealias Metrics = HaruMetrics.AccessorySidebar
  let projectID: String
  private let w: TaskList
  private let inspector: AccessorySidebarProjectInspector
  private var followButton: BoardButton?
  private var showsFollow = false

  init(w: TaskList, session: SidebarSession, project: CollectionRecord, followSelection: Bool) {
    self.w = w
    projectID = project.id
    inspector = AccessorySidebarProjectInspector(w: w, session: session, project: project)
    super.init()
    addSubview(inspector)
    setFollow(followSelection)
  }
  required init?(coder: NSCoder) { nil }

  func refresh(follow: Bool) {
    setFollow(follow)
    inspector.refresh()
  }

  func dismissPresentations() {
    inspector.dismissPresentations()
  }

  func activate() { inspector.activate() }
  func deactivate() { inspector.deactivate() }

  private func setFollow(_ value: Bool) {
    showsFollow = value
    if value {
      if followButton == nil {
        let button = BoardButton(String(localized: "Follow selection"), symbol: nil) { [weak self] in
          self?.w.accessory.project = nil
        }
        button.isBordered = false
        button.font = .systemFont(ofSize: 13, weight: .regular)
        button.contentTintColor = HaruColors.accent
        button.showsHoverBackground = false
        addSubview(button)
        followButton = button
      }
      followButton?.isHidden = false
    } else {
      followButton?.isHidden = true
    }
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let pad = Metrics.horizontalPadding
    let top = Metrics.contentTopPadding
    var inspectorFrame = bounds
    if showsFollow, let follow = followButton {
      let height = max(18, ceil(follow.intrinsicContentSize.height))
      let width = min(max(0, bounds.width - pad * 2), ceil(follow.intrinsicContentSize.width) + 4)
      follow.frame = CGRect(x: pad, y: top, width: width, height: height)
      let y = top + height + Metrics.rowSpacing
      inspectorFrame = CGRect(x: 0, y: y, width: bounds.width, height: max(0, bounds.height - y))
    } else {
      followButton?.frame = .zero
    }
    inspector.frame = inspectorFrame
  }
}

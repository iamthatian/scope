#if TASKS
import Combine
import Foundation
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

#if os(macOS)
private final class FlippedInspectorContainer: NSView {
  override var isFlipped: Bool { true }
}
#endif

final class TaskPropertiesInspector: TaskFormController, RetainedSurface {
  private let w: TaskList
  private(set) var id: UUID
  private var changes: AnyCancellable?
  private var activeObserver: AnyCancellable?
  private var previous: Todo?
  private var previousLibraryRevision: UUID?
  private var previousCatalogRevision: UUID?
  private struct ReuseKey: Equatable {
    let completed: Bool
    let canceled: Bool
    let status: String?
    let priority: Int?
    let collectionID: String?
    let tagIDs: [String]
    let due: TaskDate?
    let estimate: Int?
    let createdDay: Date?
    let hasActivity: Bool
    let stateSymbol: String
  }
  private var renderedKey: ReuseKey?
  private weak var metadataFooter: TaskMetadataFooterView?
  private var pendingRefresh = false
  private enum ReuseKeyInput {
    case pending
    case computed(ReuseKey?)
  }
  private var active = true
  private var refreshWhenActive = false
  private var exportTask: Task<Void, Never>?
  #if os(macOS)
  private var panel: BoardPanel?
  #endif

  init(w: TaskList, row: Todo) {
    self.w = w
    id = row.id
    super.init(nibName: nil, bundle: nil)
    title = String(localized: "Properties")
    refresh()
    installChanges()
    #if os(macOS)
    activeObserver = NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
      .sink { [weak self] _ in
        guard let self, self.active else { return }
        self.applicationBecameActive()
      }
    #else
    activeObserver = NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
      .sink { [weak self] _ in
        guard let self, self.active else { return }
        self.applicationBecameActive()
      }
    #endif
  }

  required init?(coder: NSCoder) { nil }

  deinit {
    exportTask?.cancel()
  }

  func activate() {
    guard !active else { return }
    active = true
    installChanges()
    guard refreshWhenActive else { return }
    refreshWhenActive = false
    refresh()
  }

  func deactivate() {
    guard active else { return }
    active = false
    refreshWhenActive = true
    changes?.cancel()
    changes = nil
    closePanel()
  }

  private func installChanges() {
    changes?.cancel()
    changes = w.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
      guard let self else { return }
      if self.active { self.refresh() } else { self.refreshWhenActive = true }
    }
  }

  override func loadView() {
    #if os(macOS)
    let root = DesktopSurface(HaruColors.surfaceBase)
    let scroll = NSScrollView()
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    form.spacing = 2
    let container = FlippedInspectorContainer()
    container.translatesAutoresizingMaskIntoConstraints = false
    form.translatesAutoresizingMaskIntoConstraints = false
    container.addSubview(form)
    scroll.documentView = container
    scroll.translatesAutoresizingMaskIntoConstraints = false
    root.addSubview(scroll)
    NSLayoutConstraint.activate([
      scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
      scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
      scroll.topAnchor.constraint(equalTo: root.topAnchor, constant: 0),
      scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
      container.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
      container.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
      container.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
      form.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      form.trailingAnchor.constraint(equalTo: container.trailingAnchor),
      form.topAnchor.constraint(equalTo: container.topAnchor),
      form.bottomAnchor.constraint(equalTo: container.bottomAnchor),
    ])
    preferredContentSize = CGSize(width: 298, height: 480)
    root.frame.size = preferredContentSize
    view = root
    #else
    let root = UIScrollView()
    root.backgroundColor = HaruColors.surfaceBase
    root.keyboardDismissMode = .interactive
    root.alwaysBounceVertical = true
    form.translatesAutoresizingMaskIntoConstraints = false
    root.addSubview(form)
    NSLayoutConstraint.activate([
      form.leadingAnchor.constraint(equalTo: root.contentLayoutGuide.leadingAnchor, constant: 16),
      form.trailingAnchor.constraint(equalTo: root.contentLayoutGuide.trailingAnchor, constant: -16),
      form.topAnchor.constraint(equalTo: root.contentLayoutGuide.topAnchor, constant: 0),
      form.bottomAnchor.constraint(equalTo: root.contentLayoutGuide.bottomAnchor, constant: -16),
      form.widthAnchor.constraint(equalTo: root.frameLayoutGuide.widthAnchor, constant: -32),
    ])
    view = root
    #endif
  }

  #if os(macOS)
  override func viewWillDisappear() {
    super.viewWillDisappear()
    closePanel()
  }
  #endif

  private func applicationBecameActive() {
    guard w.item(id) != nil else { return }
    w.refreshNotificationAuthorization()
    w.recordsChanged()
  }

  func update(row: Todo) {
    guard row.id != id else {
      refresh()
      return
    }
    closePanel()
    exportTask?.cancel()
    exportTask = nil
    id = row.id
    pendingRefresh = false
    #if os(macOS)
      let blocked = panel != nil
    #else
      let blocked = false
    #endif
    let key = reuseKey(for: row)
    if active, !blocked, let key, key == renderedKey,
      previousCatalogRevision == w.catalogRevision, previousLibraryRevision == w.libraryRevision
    {
      previous = row
      metadataFooter?.updateCreated(row.created)
      return
    }
    previous = nil
    previousLibraryRevision = nil
    previousCatalogRevision = nil
    renderedKey = nil
    if active, !blocked {
      refresh(keyInput: .computed(key))
    } else {
      refreshWhenActive = true
    }
  }

  func dismissPresentations() {
    closePanel()
  }

  private func closePanel() {
    #if os(macOS)
    if let panel {
      self.panel = nil
      panel.close()
    }
    #endif
  }

  private func refresh(keyInput: ReuseKeyInput = .pending) {
    guard active else {
      refreshWhenActive = true
      return
    }
    #if os(macOS)
    if panel != nil {
      pendingRefresh = true
      return
    }
    #endif
    guard let row = w.item(id) else { return }
    let libraryRevision = w.libraryRevision
    if previous?.revision == row.revision, previousLibraryRevision == libraryRevision { return }
    previous = row
    previousLibraryRevision = libraryRevision
    previousCatalogRevision = w.catalogRevision
    switch keyInput {
    case .pending: renderedKey = reuseKey(for: row)
    case .computed(let key): renderedKey = key
    }
    metadataFooter = nil
    form.clear()
    build(row: row)
  }

  /// Only plain task rows share an inspector layout. Rows with relationships,
  /// optional properties or workflow state rebuild their dynamic controls.
  private func reuseKey(for row: Todo) -> ReuseKey? {
    guard !row.trashed,
      row.parentID == nil, row.links.isEmpty, row.dependencies == nil,
      row.duplicateOf == nil, row.body.isEmpty, row.comments == nil,
      row.embeds?.isEmpty != false, row.attachments == nil,
      row.recurrence == nil,
      row.reminder == nil, row.alertMinutes?.isEmpty != false,
      row.placeAlert == nil, row.snoozedUntil == nil,
      row.waiting != true, row.someday != true, row.effort == nil,
      row.section?.isEmpty != false, row.milestoneID == nil,
      row.milestone != true, row.githubURL?.isEmpty != false,
      row.isSubscribed, !w.hasWorkflow(for: row), !w.isReadOnly(row.id),
      w.inspectorConnections(for: row).isEmpty,
      w.availability(for: row) == nil,
      w.displayedParentID(of: row) == nil,
      w.project(row)?.milestones.isEmpty != false
    else { return nil }
    return ReuseKey(
      completed: row.completed != nil,
      canceled: row.canceled != nil,
      status: row.status,
      priority: row.priority,
      collectionID: row.collectionID,
      tagIDs: row.tagIDs ?? [],
      due: row.taskDate,
      estimate: row.estimate,
      createdDay: row.created.map { Calendar.current.startOfDay(for: $0) },
      hasActivity: row.activity?.isEmpty == false,
      stateSymbol: w.statePresentation(for: row).symbol)
  }

  private func changeCurrent(_ command: String, _ value: TaskValue? = nil) {
    guard let row = w.item(id) else { return }
    _ = w.change([row], command, value)
  }

  private func updateCurrent(_ update: (inout Todo) -> Void) {
    guard w.item(id) != nil else { return }
    w.update(id, update)
  }

  private func assignCurrent(to destination: String?) {
    guard let row = w.item(id) else { return }
    w.assign(row, to: destination)
  }

  private func openCurrentGitHub() {
    guard let row = w.item(id) else { return }
    openGitHub(row)
  }

  private func openCurrentRepeat() {
    guard let row = w.item(id) else { return }
    openRepeatEditor(for: row)
  }

  private func presentCurrentConnection(_ tool: TaskTool) {
    guard let row = w.item(id) else { return }
    presentConnection(tool, row: row)
  }

  #if os(macOS)
  private func panelClosed() {
    panel = nil
    if pendingRefresh {
      pendingRefresh = false
      refresh()
    }
  }
  #endif

  private func append(_ row: TaskPropertyRowView) {
    form.append(row)
  }

  private func appendNote(_ text: String) {
    form.append(makeTaskInspectorNoteLabel(text))
  }

  private func selfDescribingRow(
    _ label: String,
    valueControl: TaskInspectorView,
    trailing: TaskInspectorView? = nil
  ) -> TaskPropertyRowView {
    #if os(macOS)
    TaskPropertyRowView(
      label: label, icon: nil,
      valueControl: valueControl, trailingAccessory: trailing, labelWidth: 0)
    #else
    TaskPropertyRowView(
      label: label, icon: "",
      valueControl: valueControl, trailingAccessory: trailing, labelWidth: 0)
    #endif
  }

  private func valueRow(
    _ label: String,
    icon: String,
    iconColor: HaruColors.Native = HaruColors.textSecondary,
    valueControl: TaskInspectorView,
    trailing: TaskInspectorView? = nil
  ) -> TaskPropertyRowView {
    TaskPropertyRowView(
      label: label, icon: icon, iconColor: iconColor,
      valueControl: valueControl, trailingAccessory: trailing)
  }

  private func textRow(
    _ label: String,
    icon: String,
    iconColor: HaruColors.Native = HaruColors.textSecondary,
    text: String,
    color: HaruColors.Native = HaruColors.textPrimary,
    trailing: TaskInspectorView? = nil
  ) -> TaskPropertyRowView {
    TaskPropertyRowView(
      label: label, icon: icon, iconColor: iconColor,
      valueText: text, valueColor: color, trailingAccessory: trailing)
  }

  // MARK: - Presentation

  private func presentSheet(
    _ controller: TaskInspectorViewController,
    title: String? = nil,
    prefersLarge: Bool = false
  ) {
    if let title, controller.title?.isEmpty != false { controller.title = title }
    #if os(macOS)
    let host = NSApp.mainWindow?.isVisible == true ? NSApp.mainWindow : (view.window?.sheetParent ?? view.window)
    guard let host else { return }
    host.sheetPresenter.present(controller, key: "inspector.\(controller.title ?? title ?? "sheet")")
    #else
    guard let host = SettingsUI.presenter(for: view), host.presentedViewController == nil else { return }
    if let form = controller as? TaskFormController,
      controller.navigationItem.leftBarButtonItem == nil,
      controller.navigationItem.rightBarButtonItem == nil
    {
      controller.navigationItem.leftBarButtonItem = UIBarButtonItem(
        systemItem: .close,
        primaryAction: UIAction { [weak form] _ in form?.close() })
    }
    let nav = UINavigationController(rootViewController: controller)
    if let sheet = nav.sheetPresentationController {
      sheet.detents = prefersLarge ? [.large()] : [.medium(), .large()]
      sheet.selectedDetentIdentifier = prefersLarge ? .large : nil
    }
    host.present(nav, animated: true)
    #endif
  }

  // MARK: - Form construction

  private func build(row: Todo) {
    let editable = !row.trashed && !w.isReadOnly(row.id)

    if row.trashed {
      append(textRow(
        String(localized: "Trash"), icon: "trash",
        text: String(localized: "In Trash"), color: HaruColors.textSecondary))
      form.button(String(localized: "Restore"), "arrow.uturn.backward", primary: true) { [weak w] in
        w?.trash(row)
      }
    } else if w.isReadOnly(row.id) {
      let detail = w.recoveryStatus(for: row.id) == .libraryReadOnly
        ? String(localized: "This library is temporarily read-only.")
        : String(localized: "This task is temporarily read-only.")
      appendNote(detail)
      form.button(String(localized: "Review…"), "exclamationmark.triangle") { [weak w] in
        w?.openRecovery(focus: row.id)
      }
    }

    appendCoreProperties(row, editable: editable)
    appendOptionalProperties(row, editable: editable)
    appendAvailability(row)
    appendRelationships(row, editable: editable)
    if editable { appendAddProperty(row) }
    appendMetadataFooter(row)
  }

  private func appendCoreProperties(_ row: Todo, editable: Bool) {
    // Status
    let state = w.statePresentation(for: row)
    if w.hasWorkflow(for: row) {
      let stage = w.stage(row)
      let current = row.canceled != nil
        ? String(localized: "Canceled")
        : row.completed != nil ? String(localized: "Done") : stage.name
      let icon = row.canceled != nil ? "xmark.circle" : row.completed != nil ? "checkmark.circle.fill" : stage.symbol
      let tint = state.tint
      if editable {
        var actions = w.availableStages(for: row).map { option in
          TaskInspectorAction(
            option.name, symbol: option.symbol, tint: option.tint,
            selected: option.id == stage.id && row.completed == nil && row.canceled == nil
          ) { [weak w] in
            _ = w?.change([row], "stage", .stage(option))
          }
        }
        if row.canceled != nil {
          actions.append(TaskInspectorAction(
            String(localized: "Reopen"), symbol: "arrow.uturn.backward", tint: Kind.tasks.tint
          ) { [weak w] in _ = w?.change([row], "restore") })
        }
        append(selfDescribingRow(
          String(localized: "Status"),
          valueControl: TaskInspectorButton(
            title: current, label: String(localized: "Status"), symbol: icon, tint: tint, menu: actions)))
      } else {
        append(textRow(String(localized: "Status"), icon: icon, iconColor: tint, text: current))
      }
    } else {
      let current = row.canceled != nil
        ? String(localized: "Canceled")
        : row.completed != nil ? String(localized: "Done") : String(localized: "Todo")
      if editable {
        let control = TaskInspectorButton(
          title: current, label: String(localized: "Status"), symbol: state.symbol, tint: state.tint
        ) { [weak self] in
          guard let self, let latest = self.w.item(self.id) else { return }
          if latest.canceled != nil || latest.completed != nil {
            _ = self.w.change([latest], "restore")
          } else {
            self.w.toggle(latest)
          }
        }
        append(selfDescribingRow(
          String(localized: "Status"),
          valueControl: control))
      } else {
        append(textRow(
          String(localized: "Status"), icon: state.symbol, iconColor: state.tint, text: current))
      }
    }

    // Priority
    let priorityGlyph = TaskPriorityGlyph(priority: row.priority)
    let priorityColor = priorityGlyph == .none ? HaruColors.textSecondary : priorityGlyph.color
    let priorityIcon = row.priority == nil ? "flag" : "flag.fill"
    if editable {
      let actions: [TaskInspectorAction] = [TaskPriorityGlyph.high, .medium, .low, .none].map { glyph in
        TaskInspectorAction(
          glyph.title, selected: priorityGlyph == glyph, glyph: glyph
        ) { [weak self] in
          self?.changeCurrent("priority", glyph.rawValue == 0 ? nil : .number(glyph.rawValue))
        }
      }
      append(selfDescribingRow(
        String(localized: "Priority"),
        valueControl: TaskInspectorButton(
          title: priorityGlyph.title, label: String(localized: "Priority"),
          glyph: priorityGlyph, menu: actions)))
    } else {
      append(textRow(
        String(localized: "Priority"), icon: priorityIcon, iconColor: priorityColor,
        text: priorityGlyph.title))
    }

    // List / Project
    let project = row.collectionID.flatMap { w.propertyRecord($0) }
    let projectIcon = project?.listIconName ?? "tray"
    let projectColor = project?.listTintColor ?? HaruColors.textSecondary
    if editable {
      let picker = HaruReferencePicker(
        label: String(localized: "List"),
        selection: row.collectionID ?? "__inbox__",
        options: w.destinationOptions(),
        placeholder: String(localized: "Inbox"),
        searchPlaceholder: String(localized: "Search projects…"),
        expand: true
      ) { [weak self] chosen in
        self?.assignCurrent(to: chosen == "__inbox__" ? nil : chosen)
      }
      #if os(macOS)
        picker.setAccessibilityLabel(String(localized: "List"))
      #else
        picker.accessibilityLabel = String(localized: "List")
      #endif
      append(selfDescribingRow(String(localized: "List"), valueControl: picker))
    } else {
      append(textRow(
        String(localized: "List"), icon: projectIcon, iconColor: projectColor,
        text: row.collectionID.map { w.catalog.label($0) } ?? String(localized: "Inbox")))
    }

    // Labels
    let tagNames = (row.tagIDs ?? []).map { w.catalog.label($0) }
    let labelsTitle = tagNames.isEmpty ? String(localized: "Add label") : tagNames.joined(separator: ", ")
    if editable {
      #if os(macOS)
      let button = TaskInspectorButton(
        title: labelsTitle,
        label: String(localized: "Labels"),
        symbol: "tag",
        tint: tagNames.isEmpty ? HaruColors.textTertiary : HaruColors.textPrimary
      ) { [weak self] in
        guard let self, let current = self.w.item(self.id) else { return }
        if let anchor = self.form.arrangedSubviews.compactMap({ $0 as? TaskPropertyRowView })
          .first(where: { $0.labelView.stringValue == String(localized: "Labels") })?.valueControl
        {
          self.openLabelsEditor(from: anchor, row: current)
        }
      }
      append(selfDescribingRow(String(localized: "Labels"), valueControl: button))
      #else
      let tagIDs = Set(row.tagIDs ?? [])
      var actions = w.catalog.labels().map { tag in
        TaskInspectorAction(
          w.catalog.label(tag.id),
          symbol: tag.color == nil ? "tag" : "circle.fill",
          tint: TagColor.resolved(tag.color),
          selected: tagIDs.contains(tag.id)
        ) { [weak w] in
          _ = w?.organize([row], tagIDs.contains(tag.id) ? "untag" : "tag", name: tag.id)
        }
      }
      actions.append(TaskInspectorAction(
        String(localized: "Manage labels…"), symbol: "gearshape"
      ) { [weak w] in w?.managingLabels = true })
      append(valueRow(
        String(localized: "Labels"), icon: "tag",
        valueControl: TaskInspectorButton(
          title: labelsTitle, label: String(localized: "Labels"), symbol: "tag", menu: actions)))
      #endif
    } else {
      append(textRow(
        String(localized: "Labels"), icon: "tag",
        text: tagNames.isEmpty ? String(localized: "None") : tagNames.joined(separator: ", ")))
    }

    // Due date
    let dueColor = dueColor(for: row)
    let dateTitle = row.taskDate?.label ?? String(localized: "Set date")
    if editable {
      let control = TaskInspectorButton(
        title: dateTitle, label: String(localized: "Due date"), symbol: "calendar", tint: dueColor
      ) { [weak self] in self?.openDateEditor() }
      append(selfDescribingRow(String(localized: "Due date"), valueControl: control))
    } else {
      append(textRow(
        String(localized: "Due date"), icon: "calendar", iconColor: dueColor, text: dateTitle))
    }

    // Duration / Estimate
    let estimateTitle = row.estimate.map(formatTaskDuration) ?? String(localized: "Set duration")
    if editable {
      var actions = [10, 15, 25, 30, 45, 60, 90, 120].map { minutes in
        TaskInspectorAction(
          formatTaskDuration(minutes), symbol: "clock", selected: row.estimate == minutes
        ) { [weak self] in
          self?.updateCurrent { $0.estimate = minutes }
        }
      }
      if row.estimate != nil {
        actions.append(TaskInspectorAction(String(localized: "Clear duration"), symbol: "xmark") { [weak self] in
          self?.updateCurrent { $0.estimate = nil }
        })
      }
      append(selfDescribingRow(
        String(localized: "Duration"),
        valueControl: TaskInspectorButton(
          title: estimateTitle, label: String(localized: "Duration"), symbol: "clock", menu: actions)))
    } else {
      append(textRow(String(localized: "Duration"), icon: "clock", text: estimateTitle))
    }
  }

  private func appendOptionalProperties(_ row: Todo, editable: Bool) {
    if row.reminder != nil || row.alertMinutes?.isEmpty == false || row.snoozedUntil != nil {
      let title = row.reminder.map(reminderLabel) ?? String(localized: "Set reminder")
      let icon = row.reminder != nil ? "bell.fill" : "bell"
      let iconColor = row.reminder != nil ? Kind.tasks.tint : HaruColors.textSecondary
      if editable {
        append(valueRow(
          String(localized: "Reminder"), icon: icon, iconColor: iconColor,
          valueControl: TaskInspectorButton(
            title: title, label: String(localized: "Reminder")
          ) { [weak self] in self?.openReminderEditor() }))
      } else {
        append(textRow(String(localized: "Reminder"), icon: icon, iconColor: iconColor, text: title))
      }
    }
    if let snoozed = row.snoozedUntil {
      let active = snoozed > Date()
      let title = active
        ? String(localized: "Snoozed until \(snoozed.formatted(date: .omitted, time: .shortened))")
        : String(localized: "Snooze ended")
      let clear = editable
        ? TaskInspectorIconButton(symbol: "xmark", label: String(localized: "Cancel snooze")) { [weak w] in
          w?.update(row.id) { $0.snoozedUntil = nil }
        }
        : nil
      append(textRow(
        String(localized: "Snooze"), icon: "moon.zzz",
        text: title, color: active ? HaruColors.statusWaiting : HaruColors.textSecondary,
        trailing: clear))
    }
    if !row.trashed, row.reminder != nil || row.placeAlert != nil || row.snoozedUntil != nil || !row.isSubscribed {
      let title = row.isSubscribed ? String(localized: "Subscribed") : String(localized: "Subscribe")
      let label = row.isSubscribed
        ? String(localized: "Unsubscribe from task reminders")
        : String(localized: "Subscribe to task reminders")
      let icon = row.isSubscribed ? "bell.fill" : "bell.slash"
      let iconColor = row.isSubscribed ? Kind.tasks.tint : HaruColors.textSecondary
      if editable {
        append(valueRow(
          String(localized: "Notifications"), icon: icon, iconColor: iconColor,
          valueControl: TaskInspectorButton(
            title: title, label: label, symbol: icon, tint: iconColor
          ) { [weak w] in w?.toggleSubscribed([row]) }))
      } else {
        append(textRow(String(localized: "Notifications"), icon: icon, iconColor: iconColor, text: title))
      }
    }
    if row.waiting == true {
      let clear = editable
        ? TaskInspectorIconButton(symbol: "xmark", label: String(localized: "Clear waiting")) { [weak w] in
          w?.update(row.id) { $0.waiting = nil }
        }
        : nil
      append(textRow(
        String(localized: "Waiting"), icon: "hourglass", iconColor: HaruColors.statusWaiting,
        text: String(localized: "Waiting"), color: HaruColors.statusWaiting, trailing: clear))
    }
    if row.someday == true {
      let clear = editable
        ? TaskInspectorIconButton(symbol: "xmark", label: String(localized: "Clear Someday")) { [weak w] in
          w?.update(row.id) { $0.someday = nil }
        }
        : nil
      append(textRow(
        String(localized: "Someday"), icon: "circle.dashed",
        text: String(localized: "Someday"), color: HaruColors.textSecondary, trailing: clear))
    }
    if let effort = row.effort {
      let title = String(localized: "\(effort) pt")
      if editable {
        var actions = effortScale(for: row).map { value in
          TaskInspectorAction(
            String(localized: "\(value) pt"), symbol: "chart.bar", selected: value == effort
          ) { [weak w] in
            w?.update(row.id) { $0.effort = value }
          }
        }
        actions.append(TaskInspectorAction(String(localized: "Clear effort"), symbol: "xmark") { [weak w] in
          w?.update(row.id) { $0.effort = nil }
        })
        append(valueRow(
          String(localized: "Effort"), icon: "chart.bar",
          valueControl: TaskInspectorButton(
            title: title, label: String(localized: "Effort"), symbol: "chart.bar", menu: actions)))
      } else {
        append(textRow(String(localized: "Effort"), icon: "chart.bar", text: title))
      }
    }
    if let section = row.section, !section.isEmpty {
      if editable {
        append(valueRow(
          String(localized: "Section"), icon: "rectangle.split.3x1",
          valueControl: TaskInspectorButton(
            title: section, label: String(localized: "Section")
          ) { [weak self] in self?.openSectionEditor() }))
      } else {
        append(textRow(String(localized: "Section"), icon: "rectangle.split.3x1", text: section))
      }
    }
    if row.milestoneID != nil || row.milestone == true {
      let milestones = w.project(row)?.milestones ?? []
      let title = milestones.first { $0.id == row.milestoneID }?.name ?? String(localized: "Milestone")
      if editable, !milestones.isEmpty {
        var actions = [TaskInspectorAction(
          String(localized: "No milestone"), symbol: "diamond", selected: row.milestoneID == nil
        ) { [weak w] in _ = w?.change([row], "milestone") }]
        actions += milestones.map { milestone in
          TaskInspectorAction(
            milestone.name, symbol: "diamond", selected: row.milestoneID == milestone.id
          ) { [weak w] in _ = w?.change([row], "milestone", .project(milestone.id)) }
        }
        append(valueRow(
          String(localized: "Milestone"), icon: "diamond", iconColor: Kind.tasks.tint,
          valueControl: TaskInspectorButton(
            title: title, label: String(localized: "Milestone"), symbol: "diamond", menu: actions)))
      } else if editable {
        let remove = TaskInspectorIconButton(symbol: "xmark", label: String(localized: "Remove milestone")) { [weak w] in
          w?.update(row.id) {
            $0.milestone = nil
            $0.milestoneID = nil
          }
        }
        append(textRow(
          String(localized: "Milestone"), icon: "diamond", iconColor: Kind.tasks.tint,
          text: title, trailing: remove))
      } else {
        append(textRow(
          String(localized: "Milestone"), icon: "diamond", iconColor: Kind.tasks.tint, text: title))
      }
    }
    if let alert = row.placeAlert {
      let title = placeReminderSummary(alert)
      if editable {
        append(valueRow(
          String(localized: "Location"), icon: "location", iconColor: Kind.tasks.tint,
          valueControl: TaskInspectorButton(
            title: title, label: String(localized: "Location"), symbol: "location"
          ) { [weak self] in self?.openPlaceReminderEditor() }))
      } else {
        append(textRow(
          String(localized: "Location"), icon: "location", iconColor: Kind.tasks.tint, text: title))
      }
    }
    if let github = row.githubURL, !github.isEmpty {
      let title = GitHubReference(github)?.label ?? github
      if editable {
        append(valueRow(
          String(localized: "GitHub"), icon: "link", iconColor: Kind.tasks.tint,
          valueControl: TaskInspectorButton(
            title: title, label: String(localized: "GitHub"), symbol: "link"
          ) { [weak self] in self?.openGitHub(row) }))
      } else {
        append(textRow(String(localized: "GitHub"), icon: "link", iconColor: Kind.tasks.tint, text: title))
      }
    }
  }

  private func appendAvailability(_ row: Todo) {
    let hasReminder = row.reminder != nil || row.alertMinutes?.isEmpty == false || row.placeAlert != nil
    if hasReminder, let notice = w.feedback.notice(for: .reminders) {
      let view = InlineNotice(item: notice)
      view.translatesAutoresizingMaskIntoConstraints = false
      form.append(view)
    }
    guard let detail = w.blockedTooltipDetail(for: row), !detail.isEmpty else { return }
    var hidden = [String]()
    if row.waiting == true { hidden.append(TaskAvailability.waiting.title) }
    if row.someday == true { hidden.append(TaskAvailability.someday.title) }
    let lines = detail.split(separator: "\n").map(String.init).filter { !hidden.contains($0) }
    if !lines.isEmpty { appendNote(lines.joined(separator: "\n")) }
  }

  private func appendRelationships(_ row: Todo, editable: Bool) {
    let connections = w.inspectorConnections(for: row)
    let blockedByIDs = row.dependencies ?? []
    let blocksIDs = (w.plan.reverse?[row.id.uuidString] ?? []).map(\.uuidString)
    let relatedTasks = connections.filter { other in
      other.duplicateOf != row.id.uuidString
        && (row.links.contains { $0.target == other.ref && $0.relation == .related }
          || other.links.contains { $0.target == row.ref && $0.relation == .related })
    }
    let duplicateTasks = connections.filter { $0.duplicateOf == row.id.uuidString }
    let relatedIDs = Set(relatedTasks.map(\.id))
    let duplicateIDs = Set(duplicateTasks.map(\.id))
    let outboundTaskRefs = connections.filter { other in
      !relatedIDs.contains(other.id) && !duplicateIDs.contains(other.id)
        && row.body.contains(other.referenceText)
    }
    let outboundRefIDs = Set(outboundTaskRefs.map(\.id))
    let inboundBacklinks = connections.filter { other in
      !relatedIDs.contains(other.id) && !duplicateIDs.contains(other.id)
        && !outboundRefIDs.contains(other.id)
    }
    let crossDomainLinks = row.links.filter { $0.target.domain != .tasks }
    let parentID = w.displayedParentID(of: row)
    let hasAny = parentID != nil || !blockedByIDs.isEmpty || !blocksIDs.isEmpty
      || !relatedTasks.isEmpty || row.duplicateOf != nil || !duplicateTasks.isEmpty
      || !outboundTaskRefs.isEmpty || !crossDomainLinks.isEmpty || !inboundBacklinks.isEmpty
    guard hasAny else { return }

    func addButton(_ tool: TaskTool, label: String) -> TaskInspectorView? {
      guard editable, !row.trashed else { return nil }
      return TaskInspectorIconButton(symbol: "plus", label: label) { [weak self] in
        self?.presentConnection(tool, row: row)
      }
    }

    func header(_ label: String, icon: String, count: Int? = nil, add: TaskInspectorView? = nil) {
      append(valueRow(
        label, icon: icon,
        valueControl: makeTaskInspectorValueLabel(
          count.flatMap { $0 > 1 ? "\($0)" : nil } ?? "",
          color: HaruColors.textSecondary),
        trailing: add))
    }

    if let parentID {
      header(String(localized: "Parent task"), icon: "arrow.up.to.line")
      append(relationshipTaskRow(
        row: row, key: parentID, editable: editable, badge: nil, isResolved: false,
        onRemove: { [weak w] in _ = w?.change([row], "parent") }))
    }
    if !blockedByIDs.isEmpty {
      header(
        String(localized: "Blocked by"), icon: "hand.raised", count: blockedByIDs.count,
        add: addButton(.require, label: String(localized: "Add blocked by")))
      for id in blockedByIDs {
        let isCycle = w.plan.dependencyConflicts?[row.id.uuidString]?.contains(id) == true
        let blocker = w.item(UUID(uuidString: id))
        let isResolved = blocker?.completed != nil
        let badge = isCycle ? String(localized: "Cycle") : isResolved ? String(localized: "Resolved") : nil
        append(relationshipTaskRow(
          row: row, key: id, editable: editable, badge: badge, isResolved: isResolved,
          onRemove: blocker.map { blocker in
            { [weak w] in _ = w?.change([row], "release", .project(blocker.id.uuidString)) }
          }))
      }
    }
    if !blocksIDs.isEmpty {
      header(
        String(localized: "Blocks"), icon: "exclamationmark.octagon", count: blocksIDs.count,
        add: addButton(.blocks, label: String(localized: "Add blocks")))
      for id in blocksIDs {
        let dependent = w.item(UUID(uuidString: id))
        let isUnblocked = row.completed != nil
        append(relationshipTaskRow(
          row: row, key: id, editable: editable,
          badge: isUnblocked ? String(localized: "Resolved") : nil, isResolved: isUnblocked,
          onRemove: dependent.map { dependent in
            { [weak w] in _ = w?.change([dependent], "release", .project(row.id.uuidString)) }
          }))
      }
    }
    if !relatedTasks.isEmpty {
      header(
        String(localized: "Related to"), icon: "link", count: relatedTasks.count,
        add: addButton(.related, label: String(localized: "Add related")))
      for other in relatedTasks {
        let direct = relatedLink(for: other, row: row)
        append(relationshipTaskRow(
          row: row, key: other.id.uuidString, editable: editable, badge: nil, isResolved: false,
          onRemove: direct.map { link in
            { [weak w] in _ = w?.organize([link.target == row.ref ? other : row], "unlink", name: link.id.uuidString) }
          }))
      }
    }
    if let dupID = row.duplicateOf {
      header(String(localized: "Duplicate of"), icon: "doc.on.doc")
      append(relationshipTaskRow(
        row: row, key: dupID, editable: editable, badge: nil, isResolved: false, onRemove: nil))
    }
    if !duplicateTasks.isEmpty {
      header(String(localized: "Duplicates"), icon: "doc.on.doc", count: duplicateTasks.count)
      for dup in duplicateTasks {
        append(relationshipTaskRow(
          row: row, key: dup.id.uuidString, editable: editable, badge: nil, isResolved: false, onRemove: nil))
      }
    }
    if !outboundTaskRefs.isEmpty || !crossDomainLinks.isEmpty {
      header(
        String(localized: "References"), icon: "arrow.up.right.square",
        count: outboundTaskRefs.count + crossDomainLinks.count)
      for other in outboundTaskRefs {
        append(relationshipTaskRow(
          row: row, key: other.id.uuidString, editable: editable, badge: nil, isResolved: false, onRemove: nil))
      }
      for link in crossDomainLinks {
        append(crossDomainReferenceRow(row: row, link: link, editable: editable))
      }
    }
    if !inboundBacklinks.isEmpty {
      header(
        String(localized: "Referenced by"), icon: "arrow.down.left.square",
        count: inboundBacklinks.count)
      for other in inboundBacklinks {
        append(relationshipTaskRow(
          row: row, key: other.id.uuidString, editable: editable, badge: nil, isResolved: false, onRemove: nil))
      }
    }
  }

  private func relationshipTaskRow(
    row: Todo,
    key: String,
    editable: Bool,
    badge: String?,
    isResolved: Bool,
    onRemove: (() -> Void)?
  ) -> TaskPropertyRowView {
    let task = w.item(UUID(uuidString: key))
    let name = task?.name ?? String(localized: "Unavailable")
    let title = badge.map { "\(name) · \($0)" } ?? name
    let icon: String
    let tint: HaruColors.Native
    if let task {
      if task.completed != nil {
        icon = "checkmark.circle.fill"
        tint = Kind.tasks.tint
      } else {
        let stage = w.stage(task)
        icon = stage.symbol
        tint = stage.tint
      }
    } else {
      icon = "questionmark.circle"
      tint = HaruColors.textSecondary
    }
    let open: TaskInspectorView
    if let task {
      open = TaskInspectorButton(
        title: title, label: title, symbol: nil,
        tint: isResolved ? HaruColors.textSecondary : HaruColors.textPrimary
      ) { [weak self] in self?.navigate(to: task) }
    } else {
      open = makeTaskInspectorValueLabel(title, color: isResolved ? HaruColors.textSecondary : HaruColors.textPrimary)
    }
    let remove: TaskInspectorView? = {
      guard editable, !row.trashed, let onRemove else { return nil }
      return TaskInspectorIconButton(
        symbol: "xmark", label: String(localized: "Remove \(name)"), action: onRemove)
    }()
    return TaskPropertyRowView(
      label: "", icon: icon, iconColor: tint,
      valueControl: open, trailingAccessory: remove, labelWidth: 0)
  }

  private func crossDomainReferenceRow(
    row: Todo, link: EntityLink, editable: Bool
  ) -> TaskPropertyRowView {
    let kind = link.target.domain
    let icon = kind == .notes ? "doc.text" : kind == .journal ? "book.closed" : "arrow.up.right"
    let title = "Haru " + kind.rawValue
    let open = TaskInspectorButton(title: title, label: title, symbol: nil, tint: kind.tint) { [weak self, weak w] in
      guard let self else { return }
      #if os(macOS)
      w?.follow(link.target)
      #else
      if let w {
        #if os(iOS)
        self.close()
        #endif
        UIApplication.shared.open(kind.entityURL(link.target.id))
        _ = w
      }
      #endif
    }
    let remove: TaskInspectorView? = {
      guard editable, !row.trashed else { return nil }
      return TaskInspectorIconButton(symbol: "xmark", label: String(localized: "Remove reference")) { [weak w] in
        _ = w?.organize([row], "unlink", name: link.id.uuidString)
      }
    }()
    return TaskPropertyRowView(
      label: "", icon: icon, iconColor: kind.tint,
      valueControl: open, trailingAccessory: remove, labelWidth: 0)
  }

  private func appendAddProperty(_ row: Todo) {
    var actions: [TaskInspectorAction] = []
    if row.reminder == nil {
      actions.append(TaskInspectorAction(String(localized: "Reminder"), symbol: "bell") { [weak self] in
        self?.openReminderEditor()
      })
    }
    if row.recurrence == nil {
      actions.append(TaskInspectorAction(String(localized: "Repeat"), symbol: "repeat") { [weak self] in
        self?.openCurrentRepeat()
      })
    }
    if row.someday != true {
      actions.append(TaskInspectorAction(String(localized: "Someday"), symbol: "circle.dashed") { [weak self] in
        self?.updateCurrent { $0.someday = true }
      })
    }
    if row.waiting != true {
      actions.append(TaskInspectorAction(
        String(localized: "Waiting"), symbol: "hourglass", help: String(localized: "Mark task as waiting")
      ) { [weak self] in
        self?.updateCurrent { $0.waiting = true }
      })
    }
    if row.effort == nil {
      let effortChoices = effortScale(for: row).map { value in
        TaskInspectorAction(String(localized: "\(value) pt"), symbol: "chart.bar") { [weak self] in
          self?.updateCurrent { $0.effort = value }
        }
      }
      actions.append(TaskInspectorAction(
        String(localized: "Effort"), symbol: "chart.bar", children: effortChoices))
    }
    if let milestones = w.project(row)?.milestones, !milestones.isEmpty, row.milestoneID == nil {
      let choices = milestones.map { milestone in
        TaskInspectorAction(milestone.name, symbol: "diamond") { [weak w] in
          _ = w?.change([row], "milestone", .project(milestone.id))
        }
      }
      actions.append(TaskInspectorAction(
        String(localized: "Milestone"), symbol: "diamond", children: choices))
    }
    if row.section == nil || row.section?.isEmpty == true {
      actions.append(TaskInspectorAction(String(localized: "Section…"), symbol: "rectangle.split.3x1") { [weak self] in
        self?.openSectionEditor()
      })
    }
    if row.githubURL == nil || row.githubURL?.isEmpty == true {
      actions.append(TaskInspectorAction(String(localized: "GitHub link…"), symbol: "link") { [weak self] in
        self?.openCurrentGitHub()
      })
    }
    if row.placeAlert == nil {
      actions.append(TaskInspectorAction(String(localized: "Place reminder"), symbol: "location") { [weak self] in
        self?.openPlaceReminderEditor()
      })
    }
    var relationships: [TaskInspectorAction] = [
      TaskInspectorAction(String(localized: "Blocked by"), symbol: "hand.raised") { [weak self] in
        self?.presentCurrentConnection(.require)
      },
      TaskInspectorAction(String(localized: "Blocks"), symbol: "exclamationmark.octagon") { [weak self] in
        self?.presentCurrentConnection(.blocks)
      },
      TaskInspectorAction(String(localized: "Related to"), symbol: "link") { [weak self] in
        self?.presentCurrentConnection(.related)
      },
    ]
    if w.displayedParentID(of: row) == nil {
      relationships.append(TaskInspectorAction(String(localized: "Parent task"), symbol: "arrow.up.to.line") { [weak self] in
        self?.presentCurrentConnection(.parent)
      })
    }
    if row.duplicateOf == nil, row.completed == nil, row.canceled == nil {
      relationships.append(TaskInspectorAction(String(localized: "Duplicate of"), symbol: "doc.on.doc") { [weak self] in
        self?.presentCurrentConnection(.merge)
      })
    }
    actions.append(TaskInspectorAction(
      String(localized: "Relationships"), symbol: "link", children: relationships))
    guard !actions.isEmpty else { return }
    append(TaskPropertyRowView(
      label: "", icon: "plus", iconColor: HaruColors.textSecondary,
      valueControl: TaskInspectorButton(
        title: String(localized: "Add property"), label: String(localized: "Add property"), menu: actions),
      labelWidth: 0))
  }

  private func appendMetadataFooter(_ row: Todo) {
    var accessories = [TaskInspectorIconButton]()
    if row.created != nil || row.activity?.isEmpty == false {
      accessories.append(TaskInspectorIconButton(
        symbol: "clock.arrow.circlepath", label: String(localized: "Task activity")
      ) { [weak self, weak w] in
        guard let self, let w, let current = w.item(self.id) else { return }
        self.presentSheet(TaskActivityPopover(w: w, row: current), title: String(localized: "Activity"))
      })
    }
    if !row.trashed {
      accessories.append(TaskInspectorIconButton(
        symbol: "ellipsis", label: String(localized: "More actions"),
        menu: [
          TaskInspectorAction(String(localized: "Version history"), symbol: "clock.arrow.circlepath") { [weak self] in
            self?.openVersionHistory()
          },
          TaskInspectorAction(String(localized: "Export Markdown…"), symbol: "doc.text") { [weak self] in
            self?.exportMarkdown()
          },
          TaskInspectorAction(String(localized: "Export PDF…"), symbol: "doc.richtext") { [weak self] in
            self?.exportPDF()
          },
        ]))
    }
    guard row.created != nil || !accessories.isEmpty else { return }
    if let last = form.arrangedSubviews.last {
      form.setCustomSpacing(HaruMetrics.TaskDetail.metadataSpacing, after: last)
    }
    let footer = TaskMetadataFooterView(created: row.created, accessories: accessories)
    metadataFooter = footer
    form.append(footer)
  }

  // MARK: - Editors and actions

  #if os(macOS)
  private func openLabelsEditor(from anchor: NSView, row: Todo) {
    panel?.close()
    let next = BoardCommands(w: w, row: row).editor(.labels)
    next.closed = { [weak self] in self?.panelClosed() }
    panel = next
    next.show(from: anchor, rect: anchor.bounds)
  }
  #endif

  private func openReminderEditor() {
    presentSheet(
      TaskReminderEditorController(w: w, rowID: id),
      title: String(localized: "Reminder"))
  }

  private func openDateEditor() {
    presentSheet(
      TaskDateEditorController(w: w, rowID: id),
      title: String(localized: "Due date"))
  }

  private func openSectionEditor() {
    presentSheet(
      TaskSectionEditorController(w: w, rowID: id),
      title: String(localized: "Section"))
  }

  private func openPlaceReminderEditor() {
    guard let current = w.item(id), !current.trashed else { return }
    presentSheet(
      PlaceReminderController(w: w, row: current),
      title: String(localized: "Place reminder"),
      prefersLarge: true)
  }

  private func openRepeatEditor(for row: Todo) {
    guard let current = w.item(row.id), !current.trashed else { return }
    presentSheet(RepeatEditor(w: w, task: current), title: String(localized: "Repeat"))
  }

  private func openGitHub(_ row: Todo) {
    guard let current = w.item(row.id), !current.trashed else { return }
    let chooser = TaskChooser(
      w: w, panel: TaskPanel(tool: .github, rows: [current]), tool: .github)
    presentSheet(chooser, title: String(localized: "GitHub link"))
  }

  private func presentConnection(_ tool: TaskTool, row: Todo) {
    guard let current = w.item(row.id), !current.trashed, !w.isReadOnly(row.id) else { return }
    let picker = TaskConnectionPicker(w: w, rows: [current], tool: tool, close: {})
    picker.closeAction = nil
    presentSheet(picker, title: tool.title)
  }

  private func openVersionHistory() {
    guard let current = w.item(id) else { return }
    presentSheet(
      VersionHistory(library: w, row: current),
      title: String(localized: "Version history"),
      prefersLarge: true)
  }

  private func navigate(to task: Todo) {
    #if os(iOS)
    close()
    #endif
    w.jump(task)
  }

  private func exportMarkdown() {
    guard let row = w.item(id), !row.trashed else { return }
    exportTask?.cancel()
    exportTask = Task { @MainActor [weak w] in
      guard let w, !Privacy.shared.locked, !Task.isCancelled else { return }
      do {
        let url = try await w.exportMarkdown([row], named: row.name)
        guard !Task.isCancelled else { return }
        if url != nil {
          w.feedback.post(.documentExported(title: String(localized: "\(Kind.tasks.rawValue) exported")))
        }
      } catch {
        guard !Task.isCancelled else { return }
        w.error = error.localizedDescription
      }
    }
  }

  private func exportPDF() {
    guard let row = w.item(id), !row.trashed else { return }
    do {
      let document = try PrintDocument(PrintDocument.pages(for: [row]))
      let base = row.name.trimmingCharacters(in: .whitespacesAndNewlines)
      let filename = (base.isEmpty ? String(localized: "Task") : base) + ".pdf"
      #if os(macOS)
        let source = view
      #else
        guard let source = view else { return }
      #endif
      SettingsUI.exportData(from: source, data: document.data, filename: filename, type: .pdf) { [weak w] result in
        switch result {
        case .success:
          w?.feedback.post(.documentExported(title: filename))
        case .failure(let error):
          w?.error = error.localizedDescription
        }
      }
    } catch {
      w.error = error.localizedDescription
    }
  }

  // MARK: - Formatting

  private func dueColor(for row: Todo) -> HaruColors.Native {
    guard let due = row.date else { return HaruColors.textSecondary }
    if row.completed == nil, row.canceled == nil, row.taskDate?.overdue() == true {
      return HaruColors.statusOverdue
    }
    if row.completed == nil, row.canceled == nil, Calendar.current.isDateInToday(due) {
      return Kind.tasks.tint
    }
    return HaruColors.textPrimary
  }

  private func reminderLabel(_ date: Date) -> String {
    let calendar = Calendar.current
    if calendar.isDateInToday(date) {
      return String(localized: "Today, \(date.formatted(date: .omitted, time: .shortened))")
    }
    if calendar.isDateInTomorrow(date) {
      return String(localized: "Tomorrow, \(date.formatted(date: .omitted, time: .shortened))")
    }
    return date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
  }

  private func repeatLabel(_ rule: RepeatRule?) -> String {
    guard let rule else { return String(localized: "Never") }
    let n = max(1, rule.interval)
    switch rule.unit {
    case "day": return n == 1 ? String(localized: "Daily") : String(localized: "Every \(n) days")
    case "week": return n == 1 ? String(localized: "Weekly") : String(localized: "Every \(n) weeks")
    case "weekdays": return String(localized: "Selected days")
    case "month": return n == 1 ? String(localized: "Monthly") : String(localized: "Every \(n) months")
    case "lastWeekday": return String(localized: "Monthly")
    case "year": return n == 1 ? String(localized: "Yearly") : String(localized: "Every \(n) years")
    default: return String(localized: "Repeating")
    }
  }

  private func effortScale(for row: Todo) -> [Int] {
    let base = w.effectiveScale(for: row) == "Fibonacci" ? [1, 2, 3, 5, 8, 13] : [1, 2, 3, 4, 5]
    return Array(Set(base + [row.effort].compactMap { $0 })).sorted()
  }

  private func relatedLink(for other: Todo, row: Todo) -> EntityLink? {
    if let link = row.links.first(where: { $0.target == other.ref && $0.relation == .related }) {
      return link
    }
    return other.links.first(where: { $0.target == row.ref && $0.relation == .related })
  }
}

// MARK: - Reminder editor

final class TaskReminderEditorController: TaskFormController {
  private let w: TaskList
  private let id: UUID
  private var changes: AnyCancellable?
  private var previousRevision: Int?
  private var previousReminder: Date?
  private var initialized = false
  private var draftDate = Date().addingTimeInterval(3600)

  init(w: TaskList, rowID: UUID) {
    self.w = w
    id = rowID
    super.init(nibName: nil, bundle: nil)
    title = String(localized: "Reminder")
    preferredContentSize = CGSize(width: 360, height: 460)
    refresh(force: true)
    changes = w.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.refresh() }
  }

  required init?(coder: NSCoder) { nil }

  private func refresh(force: Bool = false) {
    guard let row = w.item(id) else {
      if isViewLoaded { close() }
      return
    }
    if !force, previousRevision == row.revision { return }
    previousRevision = row.revision
    if !initialized || previousReminder != row.reminder {
      draftDate = row.reminder ?? Date().addingTimeInterval(3600)
      previousReminder = row.reminder
      initialized = true
    }
    form.clear()
    build(row)
  }

  private func build(_ row: Todo) {
    let editable = !row.trashed && !w.isReadOnly(row.id)
    form.label(String(localized: "Reminder"), heading: true)
    if row.reminder != nil {
      form.date(draftDate, label: String(localized: "Reminder")) { [weak self] next in self?.draftDate = next }
      if editable {
        form.button(String(localized: "Save reminder"), "bell.fill", primary: true) { [weak self] in
          self?.applyDraftDate()
        }
      }
    } else if editable {
      form.button(String(localized: "In 1 hour"), "clock") { [weak self] in
        self?.setReminder(Date().addingTimeInterval(3600), closeAfter: true)
      }
      form.button(String(localized: "Tomorrow at 9:00 AM"), "sunrise") { [weak self] in
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date()
        let morning = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow) ?? tomorrow
        self?.setReminder(morning, closeAfter: true)
      }
      form.date(draftDate, label: String(localized: "Reminder")) { [weak self] next in self?.draftDate = next }
      form.button(String(localized: "Save reminder"), "bell.fill", primary: true) { [weak self] in
        self?.applyDraftDate()
      }
    }

    if editable {
      let alertButton = TaskInspectorButton(
        title: alertSummary(row.alertMinutes ?? []),
        label: String(localized: "Early alerts"),
        symbol: "bell.badge",
        menu: alertActions(row)
      )
      form.append(TaskPropertyRowView(
        label: String(localized: "Early alerts"), icon: "bell.badge",
        valueControl: alertButton))
    }

    if let snoozed = row.snoozedUntil, snoozed > Date(), editable {
      form.button(
        String(localized: "Cancel snooze (\(snoozed.formatted(date: .omitted, time: .shortened)))"),
        "xmark.circle"
      ) { [weak self] in self?.cancelSnooze() }
    }
    if row.reminder != nil || row.snoozedUntil != nil, editable {
      form.button(String(localized: "Snooze 10 min"), "clock") { [weak self] in self?.snooze(minutes: 10) }
      form.button(String(localized: "Snooze 1 hour"), "clock") { [weak self] in self?.snooze(minutes: 60) }
    }

    if editable {
      let title = row.isSubscribed
        ? String(localized: "Unsubscribe from task reminders")
        : String(localized: "Subscribe to task reminders")
      let button = TaskInspectorButton(
        title: title, label: title,
        symbol: row.isSubscribed ? "bell.fill" : "bell.slash"
      ) { [weak self] in self?.toggleSubscription() }
      form.append(button)
    }

    if let notice = w.feedback.notice(for: .reminders) {
      let view = InlineNotice(item: notice)
      view.translatesAutoresizingMaskIntoConstraints = false
      form.append(view)
    }

    if editable, row.reminder != nil || row.alertMinutes?.isEmpty == false || row.snoozedUntil != nil {
      let clear = TaskInspectorButton(
        title: String(localized: "Clear reminder"),
        label: String(localized: "Clear reminder"),
        symbol: "trash", destructive: true
      ) { [weak self] in self?.clearReminder() }
      form.append(clear)
    }

    form.button(String(localized: "Cancel")) { [weak self] in self?.close() }
  }

  private func applyDraftDate() {
    guard let row = w.item(id), !row.trashed, !w.isReadOnly(id) else { return }
    w.update(id) { $0.reminder = draftDate }
    close()
  }

  private func setReminder(_ date: Date, closeAfter: Bool) {
    guard let row = w.item(id), !row.trashed, !w.isReadOnly(id) else { return }
    let defaultEarlyAlert = UserDefaults.standard.integer(forKey: "taskDefaultEarlyAlert")
    w.update(id) {
      $0.reminder = date
      if defaultEarlyAlert > 0, $0.alertMinutes == nil { $0.alertMinutes = [defaultEarlyAlert] }
    }
    _ = row
    if closeAfter { close() }
  }

  private func clearReminder() {
    guard let row = w.item(id), !row.trashed, !w.isReadOnly(id) else { return }
    w.update(id) {
      $0.reminder = nil
      $0.alertMinutes = nil
      $0.snoozedUntil = nil
    }
    close()
  }

  private func snooze(minutes: Int) {
    guard let row = w.item(id), !row.trashed, !w.isReadOnly(id) else { return }
    _ = w.change([row], "snooze", .number(minutes))
  }

  private func cancelSnooze() {
    guard let row = w.item(id), !row.trashed, !w.isReadOnly(id) else { return }
    w.update(id) { $0.snoozedUntil = nil }
  }

  private func toggleSubscription() {
    guard let row = w.item(id), !row.trashed, !w.isReadOnly(id) else { return }
    w.toggleSubscribed([row])
  }

  private func alertActions(_ row: Todo) -> [TaskInspectorAction] {
    let selected = Set(row.alertMinutes ?? [])
    let minutes = [5, 10, 15, 30, 60, 120, 1440, 2880]
    var actions = minutes.map { value in
      TaskInspectorAction(
        alertTitle(value), symbol: "bell", selected: selected.contains(value)
      ) { [weak self] in self?.toggleAlert(value) }
    }
    if !selected.isEmpty {
      actions.append(TaskInspectorAction(String(localized: "Clear early alerts"), symbol: "xmark") { [weak self] in
        self?.clearAlerts()
      })
    }
    return actions
  }

  private func alertTitle(_ minutes: Int) -> String {
    if minutes >= 1440 {
      return minutes == 1440 ? String(localized: "1 day before") : String(localized: "2 days before")
    }
    return String(localized: "\(minutes) min before")
  }

  private func alertSummary(_ values: [Int]) -> String {
    guard !values.isEmpty else { return String(localized: "None") }
    return values.sorted().map(alertTitle).joined(separator: ", ")
  }

  private func toggleAlert(_ minutes: Int) {
    guard let row = w.item(id), !row.trashed, !w.isReadOnly(id) else { return }
    w.update(id) {
      var values = Set($0.alertMinutes ?? [])
      if values.contains(minutes) { values.remove(minutes) } else { values.insert(minutes) }
      $0.alertMinutes = values.isEmpty ? nil : values.sorted()
    }
    _ = row
  }

  private func clearAlerts() {
    guard let row = w.item(id), !row.trashed, !w.isReadOnly(id) else { return }
    w.update(id) { $0.alertMinutes = nil }
  }
}

// MARK: - Date editor

final class TaskDateEditorController: TaskFormController {
  private let w: TaskList
  private let id: UUID

  init(w: TaskList, rowID: UUID) {
    self.w = w
    id = rowID
    super.init(nibName: nil, bundle: nil)
    title = String(localized: "Due date")
    preferredContentSize = CGSize(width: 340, height: 420)
  }

  required init?(coder: NSCoder) { nil }

  override func loadView() {
    super.loadView()
    guard let row = w.item(id) else { return }
    let editor = TaskDateEditor(row.taskDate) { [weak self] next in
      self?.apply(next)
    }
    form.append(editor)
  }

  private func apply(_ value: TaskDate?) {
    guard let row = w.item(id), !row.trashed, !w.isReadOnly(id) else {
      close()
      return
    }
    if w.change([row], "schedule", value.map(TaskValue.taskDate)) { close() }
  }
}

// MARK: - Section editor

final class TaskSectionEditorController: TaskFormController {
  private let w: TaskList
  private let id: UUID
  private var draft = ""

  init(w: TaskList, rowID: UUID) {
    self.w = w
    id = rowID
    super.init(nibName: nil, bundle: nil)
    title = String(localized: "Section")
    preferredContentSize = CGSize(width: 320, height: 240)
  }

  required init?(coder: NSCoder) { nil }

  override func loadView() {
    super.loadView()
    guard let row = w.item(id) else { return }
    draft = row.section ?? ""
    form.label(String(localized: "Section"), heading: true)
    form.text(String(localized: "Section name"), value: draft) { [weak self] value in
      self?.draft = value
    }
    form.button(String(localized: "Save"), primary: true) { [weak self] in self?.commit() }
    if row.section != nil {
      form.button(String(localized: "Clear"), "xmark") { [weak self] in
        guard let self else { return }
        self.w.update(self.id) { $0.section = nil }
        self.close()
      }
    }
    form.button(String(localized: "Cancel")) { [weak self] in self?.close() }
  }

  private func commit() {
    guard let row = w.item(id), !row.trashed, !w.isReadOnly(id) else { return }
    let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    w.update(id) { $0.section = trimmed.isEmpty ? nil : trimmed }
    close()
  }
}

// MARK: - Project linked note editor

final class ProjectLinkedNoteEditor: TaskFormController {
  private var draft: String
  private let apply: (String) -> Void

  init(note: String, apply: @escaping (String) -> Void) {
    draft = note
    self.apply = apply
    super.init(nibName: nil, bundle: nil)
    title = String(localized: "Linked note")
    preferredContentSize = CGSize(width: 340, height: 240)
  }

  required init?(coder: NSCoder) { nil }

  override func loadView() {
    super.loadView()
    form.label(String(localized: "Linked note"), heading: true)
    form.text(String(localized: "Note reference"), value: draft) { [weak self] value in
      self?.draft = value
    }
    form.button(String(localized: "Save"), primary: true) { [weak self] in
      guard let self else { return }
      self.apply(self.draft.trimmingCharacters(in: .whitespacesAndNewlines))
      self.close()
    }
    form.button(String(localized: "Clear")) { [weak self] in
      guard let self else { return }
      self.apply("")
      self.close()
    }
    form.button(String(localized: "Cancel")) { [weak self] in self?.close() }
  }
}

// MARK: - Project properties inspector

final class ProjectPropertiesInspector: TaskFormController {
  private let w: TaskList
  private let projectID: String
  private var changes: AnyCancellable?
  private var previousRevision: Int?

  init(w: TaskList, project: CollectionRecord) {
    self.w = w
    projectID = project.id
    super.init(nibName: nil, bundle: nil)
    title = String(localized: "Properties")
    refresh(force: true)
    changes = w.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.refresh() }
  }

  required init?(coder: NSCoder) { nil }

  override func loadView() {
    #if os(macOS)
    let root = DesktopSurface(HaruColors.surfaceBase)
    let scroll = NSScrollView()
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.documentView = form
    scroll.translatesAutoresizingMaskIntoConstraints = false
    form.translatesAutoresizingMaskIntoConstraints = false
    root.addSubview(scroll)
    NSLayoutConstraint.activate([
      scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
      scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
      scroll.topAnchor.constraint(equalTo: root.topAnchor, constant: 0),
      scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
      form.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
      form.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
      form.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
    ])
    preferredContentSize = CGSize(width: 298, height: 360)
    root.frame.size = preferredContentSize
    view = root
    #else
    let root = UIScrollView()
    root.backgroundColor = HaruColors.surfaceBase
    root.keyboardDismissMode = .interactive
    root.alwaysBounceVertical = true
    form.translatesAutoresizingMaskIntoConstraints = false
    root.addSubview(form)
    NSLayoutConstraint.activate([
      form.leadingAnchor.constraint(equalTo: root.contentLayoutGuide.leadingAnchor, constant: 16),
      form.trailingAnchor.constraint(equalTo: root.contentLayoutGuide.trailingAnchor, constant: -16),
      form.topAnchor.constraint(equalTo: root.contentLayoutGuide.topAnchor, constant: 0),
      form.bottomAnchor.constraint(equalTo: root.contentLayoutGuide.bottomAnchor, constant: -16),
      form.widthAnchor.constraint(equalTo: root.frameLayoutGuide.widthAnchor, constant: -32),
    ])
    view = root
    #endif
  }

  private func refresh(force: Bool = false) {
    guard let project = w.catalog.activeGroup(projectID) else { return }
    if !force, previousRevision == project.revision { return }
    previousRevision = project.revision
    form.clear()
    build(project)
  }

  private func build(_ project: CollectionRecord) {
    let plan = project.planning ?? ProjectPlan()
    let editable = project.trashed != true && project.archived != true && project.removed != true

    // Icon & color
    let colorName = ListAppearancePalette.colorName(for: project.color)
    let appearanceButton = TaskInspectorButton(
      title: colorName, label: String(localized: "Edit list appearance"),
      symbol: project.listIconName, tint: project.listTintColor
    ) { [weak self] in self?.openAppearance(project) }
    if editable {
      form.append(TaskPropertyRowView(
        label: String(localized: "Icon & color"), icon: project.listIconName,
        iconColor: project.listTintColor, valueControl: appearanceButton))
    } else {
      form.append(TaskPropertyRowView(
        label: String(localized: "Icon & color"), icon: project.listIconName,
        iconColor: project.listTintColor, valueText: colorName))
    }

    // Inside / parent
    let parentName = project.parentID.flatMap { w.catalog.activeGroup($0)?.name } ?? String(localized: "Root")
    if editable {
      let move = TaskInspectorButton(
        title: parentName, label: String(localized: "Inside"), symbol: "tray"
      ) { [weak self] in self?.openMove(project) }
      form.append(TaskPropertyRowView(
        label: String(localized: "Inside"),
        icon: project.parentID == nil ? "tray" : "folder", valueControl: move))
    } else {
      form.append(TaskPropertyRowView(
        label: String(localized: "Inside"),
        icon: project.parentID == nil ? "tray" : "folder", valueText: parentName))
    }

    if editable, let status = plan.status {
      var actions = ProjectPlan.statuses.map { value in
        var option = plan
        option.status = value
        return TaskInspectorAction(
          value, symbol: option.statusIcon, tint: value == status ? option.statusColor : HaruColors.textSecondary,
          selected: value == status
        ) { [weak self] in self?.updatePlan { $0.status = value } }
      }
      actions.append(TaskInspectorAction(String(localized: "Clear status"), symbol: "xmark") { [weak self] in
        self?.updatePlan { $0.status = nil }
      })
      form.append(TaskPropertyRowView(
        label: String(localized: "Status"), icon: plan.statusIcon, iconColor: plan.statusColor,
        valueControl: TaskInspectorButton(
          title: status, label: String(localized: "Status"), symbol: plan.statusIcon,
          tint: plan.statusColor, menu: actions)))
    } else if let status = plan.status {
      form.append(TaskPropertyRowView(
        label: String(localized: "Status"), icon: plan.statusIcon, iconColor: plan.statusColor,
        valueText: status))
    }

    if editable, let health = plan.health {
      var actions = ProjectPlan.healths.map { value in
        var option = plan
        option.health = value
        return TaskInspectorAction(
          value, symbol: "heart", tint: value == health ? option.healthColor : HaruColors.textSecondary,
          selected: value == health
        ) { [weak self] in self?.updatePlan { $0.health = value } }
      }
      actions.append(TaskInspectorAction(String(localized: "Clear health"), symbol: "xmark") { [weak self] in
        self?.updatePlan { $0.health = nil }
      })
      form.append(TaskPropertyRowView(
        label: String(localized: "Health"), icon: "heart", iconColor: plan.healthColor,
        valueControl: TaskInspectorButton(
          title: health, label: String(localized: "Health"), symbol: "heart",
          tint: plan.healthColor, menu: actions)))
    } else if let health = plan.health {
      form.append(TaskPropertyRowView(
        label: String(localized: "Health"), icon: "heart", iconColor: plan.healthColor, valueText: health))
    }

    if editable, let priority = plan.priority, priority > 0 {
      let actions = [3, 2, 1, 0].map { value in
        TaskInspectorAction(
          value == 0 ? String(localized: "Clear priority") : ProjectPlan.priorityNames[value],
          symbol: "flag", selected: priority == value
        ) { [weak self] in self?.updatePlan { $0.priority = value == 0 ? nil : value } }
      }
      form.append(TaskPropertyRowView(
        label: String(localized: "Priority"), icon: "flag", iconColor: plan.priorityColor,
        valueControl: TaskInspectorButton(
          title: plan.priorityLabel, label: String(localized: "Priority"), symbol: "flag",
          tint: plan.priorityColor, menu: actions)))
    } else if let priority = plan.priority, priority > 0 {
      form.append(TaskPropertyRowView(
        label: String(localized: "Priority"), icon: "flag", iconColor: plan.priorityColor,
        valueText: plan.priorityLabel))
    }

    if editable, let start = plan.start {
      let picker = HaruDatePicker(
        label: String(localized: "Start date"), date: start,
        placeholder: String(localized: "Set date"),
        onClear: { [weak self] in self?.updatePlan { $0.start = nil } },
        onSelect: { [weak self] next in self?.updatePlan { $0.start = next } }
      )
      form.append(TaskPropertyRowView(
        label: String(localized: "Start date"), icon: "play", valueControl: picker))
    } else if let start = plan.start {
      form.append(TaskPropertyRowView(
        label: String(localized: "Start date"), icon: "play",
        valueText: start.formatted(date: .abbreviated, time: .omitted)))
    }

    if editable, let target = plan.target {
      let picker = HaruDatePicker(
        label: String(localized: "Target date"), date: target,
        placeholder: String(localized: "Set date"),
        onClear: { [weak self] in self?.updatePlan { $0.target = nil } },
        onSelect: { [weak self] next in self?.updatePlan { $0.target = next } }
      )
      form.append(TaskPropertyRowView(
        label: String(localized: "Target date"), icon: "flag.checkered", valueControl: picker))
    } else if let target = plan.target {
      form.append(TaskPropertyRowView(
        label: String(localized: "Target date"), icon: "flag.checkered",
        valueText: target.formatted(date: .abbreviated, time: .omitted)))
    }

    let note = plan.note.trimmingCharacters(in: .whitespacesAndNewlines)
    if editable, !note.isEmpty {
      let control = TaskInspectorButton(
        title: note, label: String(localized: "Linked note"), symbol: "doc.text"
      ) { [weak self] in self?.openNoteEditor(note) }
      form.append(TaskPropertyRowView(
        label: String(localized: "Linked note"), icon: "doc.text", valueControl: control))
    } else if !note.isEmpty {
      form.append(TaskPropertyRowView(
        label: String(localized: "Linked note"), icon: "doc.text", valueText: note))
    }

    if editable {
      var actions = [TaskInspectorAction]()
      if plan.status == nil {
        let statusChoices = ProjectPlan.statuses.map { value in
          var option = plan
          option.status = value
          return TaskInspectorAction(value, symbol: option.statusIcon, tint: option.statusColor) { [weak self] in
            self?.updatePlan { $0.status = value }
          }
        }
        actions.append(TaskInspectorAction(
          String(localized: "Status"), symbol: "circle.dotted", children: statusChoices))
      }
      if plan.health == nil {
        let healthChoices = ProjectPlan.healths.map { value in
          var option = plan
          option.health = value
          return TaskInspectorAction(value, symbol: "heart", tint: option.healthColor) { [weak self] in
            self?.updatePlan { $0.health = value }
          }
        }
        actions.append(TaskInspectorAction(
          String(localized: "Health"), symbol: "heart", children: healthChoices))
      }
      if (plan.priority ?? 0) == 0 {
        let priorityChoices = (1...3).map { value in
          TaskInspectorAction(ProjectPlan.priorityNames[value], symbol: "flag") { [weak self] in
            self?.updatePlan { $0.priority = value }
          }
        }
        actions.append(TaskInspectorAction(
          String(localized: "Priority"), symbol: "flag", children: priorityChoices))
      }
      if plan.start == nil {
        actions.append(TaskInspectorAction(
          String(localized: "Start date"), symbol: "play"
        ) { [weak self] in self?.updatePlan { $0.start = Date() } })
      }
      if plan.target == nil {
        actions.append(TaskInspectorAction(
          String(localized: "Target date"), symbol: "flag.checkered"
        ) { [weak self] in
          self?.updatePlan {
            $0.target = Calendar.current.date(byAdding: .day, value: 14, to: Date()) ?? Date()
          }
        })
      }
      if note.isEmpty {
        actions.append(TaskInspectorAction(
          String(localized: "Linked note"), symbol: "doc.text"
        ) { [weak self] in self?.openNoteEditor("") })
      }
      if !actions.isEmpty {
        form.append(TaskPropertyRowView(
          label: "", icon: "plus", valueControl: TaskInspectorButton(
            title: String(localized: "Add property"), label: String(localized: "Add property"), menu: actions),
          labelWidth: 0))
      }
    }

    if project.created != nil {
      if let last = form.arrangedSubviews.last {
        form.setCustomSpacing(HaruMetrics.TaskDetail.metadataSpacing, after: last)
      }
      form.append(TaskMetadataFooterView(created: project.created, accessories: []))
    }
  }

  private func updatePlan(_ mutate: (inout ProjectPlan) -> Void) {
    guard var record = w.catalog.activeGroup(projectID) else { return }
    var plan = record.planning ?? ProjectPlan()
    mutate(&plan)
    record.planning = plan
    _ = w.saveGroup(record)
  }

  private func openAppearance(_ project: CollectionRecord) {
    let controller = ListAppearanceSheet(w: w, list: project)
    controller.title = String(localized: "List appearance")
    presentSheet(controller)
  }

  private func openMove(_ project: CollectionRecord) {
    let controller = MoveListSheet(w: w, list: project)
    controller.title = String(localized: "Move list")
    presentSheet(controller)
  }

  private func openNoteEditor(_ note: String) {
    let controller = ProjectLinkedNoteEditor(note: note) { [weak self] value in
      self?.updatePlan { $0.note = value }
    }
    presentSheet(controller, title: String(localized: "Linked note"))
  }

  private func presentSheet(_ controller: TaskInspectorViewController, title: String? = nil) {
    if let title, controller.title?.isEmpty != false { controller.title = title }
    #if os(macOS)
    let host = NSApp.mainWindow?.isVisible == true ? NSApp.mainWindow : (view.window?.sheetParent ?? view.window)
    guard let host else { return }
    host.sheetPresenter.present(controller, key: "project-inspector.\(controller.title ?? title ?? "sheet")")
    #else
    guard let host = SettingsUI.presenter(for: view), host.presentedViewController == nil else { return }
    let nav = UINavigationController(rootViewController: controller)
    nav.sheetPresentationController?.detents = [.medium(), .large()]
    host.present(nav, animated: true)
    #endif
  }
}

// MARK: - Task focus

final class TaskFocusView: TaskFormController {
  private let w: TaskList
  private let target: UUID?
  private var changes: AnyCancellable?
  private var activeObserver: AnyCancellable?
  private var timer: Timer?
  private var clock: TaskFocusClockView?
  private var clockUpdate: (() -> Void)?
  private var lastState = ""
  private var length: Int
  private var modeRaw: String
  private var showHistory = false

  private struct HistoryEntry {
    let id: String
    let title: String
    let start: Date
    let end: Date
  }

  init(w: TaskList, target: UUID? = nil) {
    self.w = w
    self.target = target
    let defaults = UserDefaults.standard
    let storedLength = defaults.object(forKey: "taskFocusLength") as? Int ?? 25
    length = max(1, min(120, storedLength))
    modeRaw = defaults.string(forKey: "taskFocusMode") ?? TaskList.FocusTimerMode.pomodoro.rawValue
    super.init(nibName: nil, bundle: nil)
    title = String(localized: "Focus")
    refresh(force: true)
    changes = w.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.refresh() }
    #if os(macOS)
    activeObserver = NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
      .sink { [weak self] _ in
        self?.w.refreshNotificationAuthorization()
        self?.refresh(force: true)
      }
    #else
    activeObserver = NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
      .sink { [weak self] _ in
        self?.w.refreshNotificationAuthorization()
        self?.refresh(force: true)
      }
    #endif
    w.refreshNotificationAuthorization()
  }

  required init?(coder: NSCoder) { nil }

  private var mode: TaskList.FocusTimerMode {
    TaskList.FocusTimerMode(rawValue: modeRaw) ?? .pomodoro
  }

  private var effectiveTarget: UUID? {
    target ?? w.requestedFocusTask ?? w.prospectiveFocusTarget
  }

  private var canStart: Bool {
    guard !w.hasActiveFocus else { return false }
    if let id = effectiveTarget { return w.canRequestFocus(for: id) }
    return true
  }

  private var idleTimerText: String {
    if mode == .stopwatch { return "00:00" }
    return String(format: "%02d:00", length)
  }

  private func stateKey() -> String {
    let active = w.activeFocusTask
    return [
      active?.id.uuidString ?? "",
      String(active?.focusStart?.timeIntervalSinceReferenceDate ?? 0),
      String(active?.focusPausedAt?.timeIntervalSinceReferenceDate ?? 0),
      w.standaloneFocus.map { "\($0.start.timeIntervalSinceReferenceDate)-\($0.pausedAt?.timeIntervalSinceReferenceDate ?? 0)-\($0.habitID ?? "")" } ?? "",
      w.feedback.notice(for: .focus)?.id.uuidString ?? "",
      target?.uuidString ?? "",
      w.requestedFocusTask?.uuidString ?? "",
      w.prospectiveFocusTarget?.uuidString ?? "",
      String(describing: w.contextualSelection),
      modeRaw,
      String(length),
      showHistory ? "1" : "0",
    ].joined(separator: "|")
  }

  private func refresh(force: Bool = false) {
    let key = stateKey()
    if !force, key == lastState { return }
    lastState = key
    rebuild()
  }

  private func rebuild() {
    form.clear()
    clock = nil
    clockUpdate = nil
    if let active = w.activeFocusTask, let start = active.focusStart {
      buildActiveTask(active, start: start)
    } else if let session = w.standaloneFocus {
      buildActiveStandalone(session)
    } else {
      buildIdle()
    }
    if let notice = w.feedback.notice(for: .focus) {
      let view = InlineNotice(item: notice)
      view.translatesAutoresizingMaskIntoConstraints = false
      form.append(view)
    }
    buildHistory()
    scheduleTimer()
  }

  private func buildActiveTask(_ active: Todo, start: Date) {
    form.label(String(localized: "Focusing on \(active.name)"), heading: true)
    if w.contextualSelection != .task(active.id) {
      form.button(String(localized: "Open task"), "arrow.up.right.square") { [weak self, weak w] in
        guard let self, let w else { return }
        w.highlighted = nil
        w.selected = active.id
        self.close()
      }
    }
    let phases = (try? FocusPhase.plan(active)) ?? []
    appendClock(start: start, phases: phases)
    form.button(w.focusPausedAt == nil ? String(localized: "Pause") : String(localized: "Resume"), "pause.fill") {
      [weak w] in w?.toggleFocusPause()
    }
    form.button(String(localized: "Finish session"), "stop.fill", primary: true) { [weak w] in
      w?.finishFocus()
    }
    form.button(String(localized: "Cancel")) { [weak self, weak w] in
      w?.focusRequest = nil
      self?.close()
    }
  }

  private func buildActiveStandalone(_ session: TaskList.StandaloneFocusSession) {
    let name = session.habitID.flatMap { w.catalog.activeGroup($0)?.name } ?? String(localized: "Focus session")
    form.label(name, heading: true)
    form.label(session.mode.title)
    appendClock(start: session.start, phases: session.phases)
    form.button(w.focusPausedAt == nil ? String(localized: "Pause") : String(localized: "Resume"), "pause.fill") {
      [weak w] in w?.toggleFocusPause()
    }
    form.button(String(localized: "Finish session"), "stop.fill", primary: true) { [weak w] in
      w?.finishFocus()
    }
    form.button(String(localized: "Cancel")) { [weak self, weak w] in
      w?.focusRequest = nil
      self?.close()
    }
  }

  private func buildIdle() {
    let id = effectiveTarget
    let task = id.flatMap { w.item($0) }
    form.label(task?.name ?? String(localized: "Focus"), heading: true)
    let modes = TaskList.FocusTimerMode.allCases
    form.choice(
      String(localized: "Timer mode"),
      modes.map(\.title),
      index: modes.firstIndex(of: mode) ?? 0
    ) { [weak self] index in
      guard let self, modes.indices.contains(index) else { return }
      self.modeRaw = modes[index].rawValue
      UserDefaults.standard.set(self.modeRaw, forKey: "taskFocusMode")
      self.rebuild()
    }

    let clockView = TaskFocusClockView()
    clockView.update(time: idleTimerText, caption: nil)
    clock = clockView
    form.append(clockView)

    if mode != .stopwatch {
      form.text(String(localized: "Minutes"), value: String(length)) { [weak self] raw in
        guard let self else { return }
        let clamped = max(1, min(120, Int(raw) ?? self.length))
        self.length = clamped
        UserDefaults.standard.set(clamped, forKey: "taskFocusLength")
        self.clock?.update(time: self.idleTimerText, caption: nil)
      }
      var presets = [15, 25, 45, 60]
      if !presets.contains(length) { presets.append(length); presets.sort() }
      form.choice(
        String(localized: "Focus duration"),
        presets.map { String(localized: "\($0) min") },
        index: presets.firstIndex(of: length) ?? 0
      ) { [weak self] index in
        guard let self, presets.indices.contains(index) else { return }
        self.length = presets[index]
        UserDefaults.standard.set(self.length, forKey: "taskFocusLength")
        self.clock?.update(time: self.idleTimerText, caption: nil)
      }
      if mode == .countdown, let suggestion = task?.suggestedCountdown {
        form.button(String(localized: "Use \(formatTaskDuration(suggestion))"), "timer") { [weak self] in
          guard let self else { return }
          self.length = max(1, min(120, suggestion))
          UserDefaults.standard.set(self.length, forKey: "taskFocusLength")
          self.rebuild()
        }
      }
    }

    if let name = task?.name {
      form.label(name)
    }

    form.button(String(localized: "Start focus"), "play.fill", primary: true) { [weak self] in
      guard let self, self.canStart else { return }
      if self.w.startFocus(mode: self.mode, minutes: self.length, target: self.effectiveTarget) {
        self.w.focusRequest = nil
        if self.w.review == .focus { self.w.review = nil }
        self.close()
      }
    }
    setLastControlEnabled(canStart)
    form.button(String(localized: "Cancel")) { [weak self, weak w] in
      w?.focusRequest = nil
      self?.close()
    }
  }

  private func appendClock(start: Date, phases: [FocusPhase]) {
    let view = TaskFocusClockView()
    clock = view
    let update: () -> Void = { [weak self, weak view] in
      guard let self, let view else { return }
      let (time, caption) = self.clockText(start: start, phases: phases)
      view.update(time: time, caption: caption)
    }
    clockUpdate = update
    update()
    form.append(view)
  }

  private func clockText(start: Date, phases: [FocusPhase]) -> (String, String?) {
    let now = w.focusPausedAt ?? Date()
    let current = phases.first { $0.end > now }
    let end = current?.end ?? phases.last?.end
    let seconds: Int
    if let end {
      seconds = max(0, Int(end.timeIntervalSince(now).rounded(.up)))
    } else {
      seconds = max(0, Int(now.timeIntervalSince(start)))
    }
    let time = String(format: "%02d:%02d", seconds / 60, seconds % 60)
    var caption: String?
    if let current, phases.count > 1 {
      caption = current.work
        ? String(localized: "Focus · round \(current.round) of 4")
        : String(localized: "Break · round \(current.round)")
    }
    return (time, caption)
  }

  private func recentSessions() -> [HistoryEntry] {
    let taskEntries: [HistoryEntry] = w.items
      .filter { !$0.trashed && (target == nil || $0.id == target) }
      .flatMap { task in
        (task.sessions ?? []).enumerated().map { index, session in
          HistoryEntry(
            id: "task-\(task.id.uuidString)-\(index)-\(session.end.timeIntervalSinceReferenceDate)",
            title: task.name, start: session.start, end: session.end)
        }
      }
    let standalone: [HistoryEntry] = w.standaloneFocusHistory.map { record in
      HistoryEntry(
        id: "standalone-\(record.id.uuidString)",
        title: String(localized: "Independent session"), start: record.start, end: record.end)
    }
    let all = target == nil ? taskEntries + standalone : taskEntries
    return all.sorted { $0.end > $1.end }
  }

  private func buildHistory() {
    let recent = recentSessions()
    guard !recent.isEmpty else { return }
    form.button(
      String(localized: "Session history"),
      showHistory ? "chevron.down" : "chevron.right"
    ) { [weak self] in
      guard let self else { return }
      self.showHistory.toggle()
      self.refresh(force: true)
    }
    guard showHistory else { return }
    for item in recent.prefix(10) {
      let minutes = max(1, Int(item.end.timeIntervalSince(item.start) / 60))
      form.label(String(localized: "\(item.title) · \(minutes)m"))
    }
  }

  private func setLastControlEnabled(_ enabled: Bool) {
    guard let last = form.arrangedSubviews.last else { return }
    #if os(macOS)
    (last as? NSButton)?.isEnabled = enabled
    #else
    (last as? UIButton)?.isEnabled = enabled
    #endif
  }

  private func updateClock() {
    clockUpdate?()
  }

  private func scheduleTimer() {
    timer?.invalidate()
    timer = nil
    guard w.hasActiveFocus, w.focusPausedAt == nil else { return }
    let next = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.updateClock() }
    }
    RunLoop.main.add(next, forMode: .common)
    timer = next
    updateClock()
  }

  deinit {
    timer?.invalidate()
  }

  #if os(macOS)
  override func viewWillAppear() {
    super.viewWillAppear()
    w.refreshNotificationAuthorization()
    refresh(force: true)
    scheduleTimer()
  }

  override func viewWillDisappear() {
    super.viewWillDisappear()
    timer?.invalidate()
    timer = nil
  }

  #else
  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    w.refreshNotificationAuthorization()
    refresh(force: true)
    scheduleTimer()
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    timer?.invalidate()
    timer = nil
  }
  #endif
}
#endif

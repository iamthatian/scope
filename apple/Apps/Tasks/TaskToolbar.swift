import AppKit
import SwiftUI

enum ProjectRequest {
  case appearance, child, move, delete, description
  static let notification = Notification.Name("HaruTasksProjectRequest")
}

// LeadingGroup has two 28-point buttons and an optional 56-point history group.
// Choose once from the window width so the controls stay put throughout a toggle.
struct TaskHeaderLayout {
  let compact: Bool

  init(windowWidth: CGFloat, split: Bool) {
    compact = (split ? windowWidth / 2 : windowWidth) < 650
  }

  var controlsEnd: CGFloat {
    WindowChrome.trafficLightClearance + (compact ? 58 : 116)
  }

  func padding(at paneOrigin: CGFloat) -> CGFloat {
    max(0, controlsEnd + 8 - paneOrigin - 16)
  }
}

final class TaskToolbar: WindowDragArea, NSPopoverDelegate {
  private let w: TaskList
  private let owner: TaskList
  private var buttons = [String: BoardButton]()
  private var headerButtons = [String: HeaderPillButton]()
  private var separators = [NSImageView]()
  private var panel: BoardPanel?
  private var popup: NSPopover?
  private var clock: Timer?
  private var viewSearchField: HaruAppKitCollectionSearchField?
  private var lastViewSearchFocusNonce = -1
  override var isFlipped: Bool { true }
  private var header: TaskHeaderLayout {
    TaskHeaderLayout(windowWidth: superview?.bounds.width ?? bounds.width, split: owner.secondPane != nil)
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    // TaskWindowContent checks the native toolbar before its SwiftUI overlay.
    if owner === w && point.x < header.controlsEnd { return nil }
    guard let hit = super.hitTest(point) else { return nil }
    return separators.contains(where: { $0 === hit }) ? self : hit
  }

  init(w: TaskList, owner: TaskList) {
    self.w = w
    self.owner = owner
    super.init(frame: .zero)
    wantsLayer = true
  }
  required init?(coder: NSCoder) { fatalError() }
  override func viewWillMove(toWindow next: NSWindow?) {
    if next == nil { clock?.invalidate(); clock = nil; popup?.close(); panel?.close() }
    super.viewWillMove(toWindow: next)
  }

  private var used = Set<String>()
  private var usedHeaders = Set<String>()
  private var usedSeparators = 0

  @discardableResult private func headerButton(
    _ id: String,
    label: String,
    title: String,
    x: CGFloat,
    width: CGFloat,
    font: NSFont,
    leadingSymbol: String? = nil,
    showsChevron: Bool = false,
    interactive: Bool = true,
    textColor: NSColor = .labelColor,
    iconColor: NSColor? = nil,
    chevronColor: NSColor = .secondaryLabelColor,
    toolTip: String? = nil,
    action: @escaping (TaskToolbar, HeaderPillButton) -> Void
  ) -> HeaderPillButton {
    let b = headerButtons[id] ?? HeaderPillButton()
    if headerButtons[id] == nil {
      addSubview(b)
      headerButtons[id] = b
    }
    usedHeaders.insert(id)
    b.click = { [weak self, weak b] in if let self, let b { action(self, b) } }
    if b.isHidden { b.isHidden = false }
    let area = CGRect(x: x, y: 9, width: max(1, width), height: HeaderPillButton.height)
    if b.frame != area { b.frame = area }
    if b.title != title { b.title = title; b.needsDisplay = true }
    if b.font != font { b.font = font; b.needsDisplay = true }
    b.leadingSymbol = leadingSymbol
    b.showsChevron = showsChevron
    b.isInteractive = interactive
    b.textColor = textColor
    b.iconColor = iconColor
    b.chevronColor = chevronColor
    b.haruTip = toolTip.map { HaruTooltipContent(title: $0) }
    if b.accessibilityLabel() != label { b.setAccessibilityLabel(label) }
    return b
  }

  private func placeSeparator(at x: CGFloat) -> CGFloat {
    let img: NSImageView
    if usedSeparators < separators.count {
      img = separators[usedSeparators]
    } else {
      img = NSImageView()
      img.imageScaling = .scaleNone
      let cfg = NSImage.SymbolConfiguration(pointSize: 9.5, weight: .semibold)
      img.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)?
        .withSymbolConfiguration(cfg)
      img.contentTintColor = .tertiaryLabelColor
      addSubview(img)
      separators.append(img)
    }
    usedSeparators += 1
    img.isHidden = false
    let size = img.image?.size ?? CGSize(width: 6, height: 10)
    let area = CGRect(x: x + 2, y: round(22 - size.height / 2), width: 10, height: size.height)
    if img.frame != area { img.frame = area }
    return x + 14
  }
  @discardableResult private func button(_ id: String, _ label: String, _ image: String?, _ title: String,
    _ x: CGFloat, _ width: CGFloat, active: Bool = false, pill: Bool = false,
    action: @escaping (TaskToolbar, BoardButton) -> Void) -> BoardButton {
    let b = buttons[id] ?? BoardButton("", click: {})
    if buttons[id] == nil {
      addSubview(b)
      buttons[id] = b
      b.alignment = .center
      b.font = .systemFont(ofSize: 12.5, weight: .medium)
      b.wantsLayer = true
      b.layer?.cornerRadius = 7
    }
    used.insert(id)
    b.click = { [weak self, weak b] in if let self, let b { action(self, b) } }
    if b.isHidden { b.isHidden = false }
    let area = CGRect(x: x, y: pill ? 10 : 9, width: max(1, width), height: pill ? 24 : 26)
    if b.frame != area { b.frame = area }
    let tip: HaruTooltipContent? = switch id {
    case "details": .command(.toggleInspector, titleOverride: label)
    case "filter": .init(title: String(localized: "Filter tasks"), shortcut: .init("F"), commandID: .filter)
    case "display": .command(.display, titleOverride: String(localized: "Choose grouping and visible properties"))
    case "focus": .init(title: owner.hasActiveFocus ? "Manage focus session" : "Start a focus session")
    default: title == label ? nil : .init(title: label)
    }
    if b.haruTip != tip { b.haruTip = tip }
    if b.accessibilityLabel() != label { b.setAccessibilityLabel(label) }
    if b.title != title { b.title = title }
    if b.identifier?.rawValue != (image ?? "") {
      b.identifier = .init(image ?? "")
      b.image = image.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
      b.imagePosition = image == nil ? .noImage : title.isEmpty ? .imageOnly : .imageLeading
    }
    let color = active ? boardColor(Kind.tasks.tint) : NSColor.secondaryLabelColor
    if b.contentTintColor != color { b.contentTintColor = color }
    let fill = pill && active ? color.withAlphaComponent(0.12).cgColor : nil
    if b.layer?.backgroundColor != fill { b.layer?.backgroundColor = fill }
    return b
  }

  func update() {
    used.removeAll(keepingCapacity: true)
    usedHeaders.removeAll(keepingCapacity: true)
    usedSeparators = 0
    var right = bounds.width - 14
    func take(_ width: CGFloat) -> CGFloat { right -= width + 2; return right + 2 }
    button("details", w.rightSidebarVisible ? "Hide details" : "Show details", "sidebar.right", "", take(26), 26,
      active: w.rightSidebarVisible) { bar, _ in bar.w.rightSidebarVisible.toggle() }
    if w.secondPane == nil {
      let width: CGFloat = owner.hasActiveFocus ? 84 : 28
      button("focus", "Focus", owner.focusPausedAt == nil ? "timer" : "pause.circle",
        focusTime(), take(width), width, active: owner.hasActiveFocus) { bar, b in bar.focus(b) }
      button("split", owner.secondPane == nil
        ? (w.paneLayout == .calendar ? "Split view" : "Split with Calendar") : "Close right pane",
        "rectangle.split.2x1", "",
        take(26), 26, active: owner.secondPane != nil) { bar, _ in bar.owner.toggleSplit() }
      if owner.hasActiveFocus && clock == nil {
        clock = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
          MainActor.assumeIsolated {
            guard let self else { timer.invalidate(); return }
            self.buttons["focus"]?.title = self.focusTime()
          }
        }
      } else if !owner.hasActiveFocus { clock?.invalidate(); clock = nil }
      if owner.focusPresented && popup == nil, let b = buttons["focus"] { focus(b) }
    }
    if w.viewSearchActive {
      let field = viewSearchField ?? HaruAppKitCollectionSearchField()
      if viewSearchField == nil {
        field.accentColor = boardColor(Kind.tasks.tint)
        field.onQueryChanged = { [weak w = self.w] text in
          w?.viewSearchQuery = text
        }
        field.onCommand = { [weak w = self.w] action in
          w?.handleViewSearchCommand(action) ?? false
        }
        field.onClose = { [weak w = self.w] in
          w?.closeViewSearch()
        }
        addSubview(field)
        viewSearchField = field
      }
      field.isHidden = false
      let fieldWidth: CGFloat = min(210, max(140, bounds.width * 0.34))
      let fx = take(fieldWidth)
      let area = CGRect(x: fx, y: 8, width: fieldWidth, height: 28)
      if field.frame != area { field.frame = area }
      field.update(query: w.viewSearchQuery, matchCount: w.viewSearchMatchCount)
      if lastViewSearchFocusNonce != w.viewSearchFocusNonce {
        lastViewSearchFocusNonce = w.viewSearchFocusNonce
        DispatchQueue.main.async { [weak field] in
          field?.focusAndSelectAll()
        }
      }
    } else if let field = viewSearchField, !field.isHidden {
      field.isHidden = true
      if let responder = window?.firstResponder as? NSView, responder.isDescendant(of: field) {
        window?.makeFirstResponder(nil)
      }
    }
    let hideSecondaryTools = w.viewSearchActive && bounds.width < 760
    if w.isHistory {
      if !hideSecondaryTools {
        button("review", "Weekly review", "chart.bar.doc.horizontal", "Review", take(88), 88, active: false, pill: true) { bar, _ in
          bar.w.show(.review)
        }
        for (scope, title, width) in [
          (Scope.sessionHistory, "Sessions", CGFloat(92)),
          (.habitHistory, "Habits", CGFloat(82)),
          (.canceled, "Canceled", CGFloat(92)),
          (.done, "Completed", CGFloat(100)),
        ] {
          button(title, title, scope.icon, title, take(width), width, active: w.scope == scope, pill: true) { bar, _ in
            bar.w.browse(scope)
          }
        }
      }
    } else if !hideSecondaryTools {
      if w.layout != .matrix {
        let active = w.layout == .board ? (w.boardGrouping != "Status" || w.boardLanes != "None" ||
          w.boardProperties != .defaultBoard || w.boardHidden || !w.hiddenBoardColumnIDs.isEmpty) :
          (w.filter.grouping != nil || w.filter.sort != nil || (w.currentListHasChildren && !w.includeSublists) ||
          (w.scope == .all && w.group.isEmpty && !w.nestSubtasksInList) ||
          w.listProperties != .defaultList)
        button("display", "Display", "slider.horizontal.3", "", take(34), 34, active: active, pill: true) { bar, b in
          if bar.w.layout == .board, let desktop = bar.w.taskWindow {
            desktop.toggleSettings(bar.w, at: b.convert(b.bounds, to: desktop))
          } else { bar.showPopover(TaskListDisplay(w: bar.w), from: b) }
        }
      }
      let filters = w.filterConditions
      let filterWidth: CGFloat = filters.isEmpty ? 42 : 64
      button("filter", "Filter", "line.3.horizontal.decrease.circle", filters.isEmpty ? "" : String(filters.count),
        take(filterWidth), filterWidth, active: !filters.isEmpty, pill: true) { bar, b in bar.filters(b) }
      let compact = bounds.width < 650
      let layoutFont = NSFont.systemFont(ofSize: 12.5, weight: .medium)
      let layoutTitle = compact ? "" : w.layout.rawValue
      let width = HeaderPillButton.measureWidth(
        title: layoutTitle,
        font: layoutFont,
        leadingSymbol: w.layout.icon,
        leadingConfig: .init(pointSize: 12.5, weight: .medium),
        showsChevron: true
      )
      headerButton(
        "layout",
        label: "Layout",
        title: layoutTitle,
        x: take(width),
        width: width,
        font: layoutFont,
        leadingSymbol: w.layout.icon,
        showsChevron: true,
        textColor: .secondaryLabelColor,
        iconColor: .secondaryLabelColor,
        chevronColor: .secondaryLabelColor,
        toolTip: "Change task layout"
      ) { bar, b in bar.layouts(b) }
      if w.attentionDrilldown != nil {
        button("clear", "Clear filter", "xmark.circle", "", take(32), 32) { bar, _ in bar.w.attentionDrilldown = nil }
      }
    }
    var x: CGFloat = 16 + (owner === w ? header.padding(at: frame.minX) : 0)
    let project = (w.isHistory || w.attentionDrilldown != nil) ? nil : w.currentProject
    let title = w.attentionDrilldown?.rawValue ?? (w.isHistory ? "History"
      : (w.namedView == "calendar" && w.paneLayout == .calendar) ? "Calendar"
      : project?.name ?? (w.group.isEmpty ? w.scope.label : w.catalog.label(w.group)))
    let headerFont = NSFont.systemFont(ofSize: 13, weight: .medium)
    let crumbFont = NSFont.systemFont(ofSize: 13, weight: .regular)
    let hasProjectMenu = project != nil && project?.revision != 0
    let naturalTitleWidth = HeaderPillButton.measureWidth(
      title: title, font: headerFont, showsChevron: hasProjectMenu
    )
    let ancestors = project.map { w.catalog.listAncestors(of: $0.id) } ?? []
    let maxCrumbWidth: CGFloat = 116 + HeaderPillButton.horizontalPadding * 2
    let ellipsisWidth = HeaderPillButton.measureWidth(
      title: "", font: crumbFont, leadingSymbol: "ellipsis",
      leadingConfig: .init(pointSize: 12, weight: .medium)
    )
    let sepWidth: CGFloat = 14
    let available = max(0, right - x - 6)

    func trailWidth(_ shownCount: Int) -> CGFloat {
      guard !ancestors.isEmpty else { return 0 }
      var total: CGFloat = 0
      if shownCount < ancestors.count { total += ellipsisWidth + sepWidth }
      for ancestor in ancestors.suffix(shownCount) {
        total += min(maxCrumbWidth, HeaderPillButton.measureWidth(title: ancestor.name, font: crumbFont)) + sepWidth
      }
      return total
    }

    let shownCount: Int
    if ancestors.isEmpty {
      shownCount = 0
    } else if trailWidth(ancestors.count) + naturalTitleWidth <= available {
      shownCount = ancestors.count
    } else if ancestors.count > 1 && trailWidth(1) + naturalTitleWidth <= available {
      shownCount = 1
    } else if trailWidth(ancestors.count) + min(naturalTitleWidth, 120) <= available {
      shownCount = ancestors.count
    } else if ancestors.count > 1 && trailWidth(1) + min(naturalTitleWidth, 120) <= available {
      shownCount = 1
    } else {
      shownCount = 0
    }

    if !ancestors.isEmpty {
      if shownCount < ancestors.count {
        let hidden = Array(ancestors.dropLast(shownCount))
        headerButton(
          "ancestors",
          label: "Show ancestors",
          title: "",
          x: x,
          width: ellipsisWidth,
          font: crumbFont,
          leadingSymbol: "ellipsis",
          textColor: .secondaryLabelColor,
          iconColor: .secondaryLabelColor,
          toolTip: "Parent lists"
        ) { bar, b in
          bar.menu(hidden.map { list in BoardAction(list.name) { [weak w = bar.w] in w?.browse(group: list.id) } }, b)
        }
        x += ellipsisWidth
        x = placeSeparator(at: x)
      }
      for ancestor in ancestors.suffix(shownCount) {
        let crumbW = min(maxCrumbWidth, HeaderPillButton.measureWidth(title: ancestor.name, font: crumbFont))
        let id = "crumb.\(ancestor.id)"
        headerButton(
          id,
          label: ancestor.name,
          title: ancestor.name,
          x: x,
          width: crumbW,
          font: crumbFont,
          textColor: .secondaryLabelColor,
          toolTip: "Open \(ancestor.name)"
        ) { bar, _ in
          bar.w.browse(group: ancestor.id)
        }
        x += crumbW
        x = placeSeparator(at: x)
      }
    }

    let titleWidth = min(max(1, right - x - 4), naturalTitleWidth)
    headerButton(
      "title",
      label: title,
      title: title,
      x: x,
      width: titleWidth,
      font: headerFont,
      showsChevron: hasProjectMenu,
      interactive: hasProjectMenu,
      textColor: .labelColor,
      chevronColor: .secondaryLabelColor,
      toolTip: hasProjectMenu ? "List actions" : nil
    ) { bar, b in bar.projectMenu(b) }
    x += titleWidth + 6
    if w.scope == .today && w.group.isEmpty && w.attentionDrilldown == nil && !w.isHistory && w.layout != .calendar {
      let p = w.todayProgress
      if p.total > 0 && right - x > 32 {
        let workload = TaskWorkload(w.matchingRows + w.todayCompletedTasks.filter { $0.completed != nil }, day: .now)
        let count = "\(p.completed)/\(p.total)"
        let progressText = right - x > 140 && workload.estimated > 0
          ? count + " · " + formatTaskDuration(workload.estimated) : count
        let summary = [
          "Estimated work " + formatTaskDuration(workload.estimated),
          "Ongoing estimates " + formatTaskDuration(workload.ongoing),
          "Time reserved " + formatTaskDuration(workload.reserved),
          "Tracked " + formatTaskDuration(workload.tracked),
          "Without estimates \(workload.unestimated)"
        ].joined(separator: "\n")
        let progressFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        let progressWidth = min(right - x, HeaderPillButton.measureWidth(title: progressText, font: progressFont))
        headerButton(
          "todayProgress",
          label: "\(p.completed) of \(p.total) tasks completed today",
          title: progressText,
          x: x,
          width: progressWidth,
          font: progressFont,
          interactive: false,
          textColor: .secondaryLabelColor,
          toolTip: summary
        ) { _, _ in }
        x += progressWidth + 6
      }
    }
    if right - x > 25 && !w.savedViews.isEmpty {
      let viewsFont = NSFont.systemFont(ofSize: 12.5, weight: .regular)
      let viewsTitle = (w.selectedView?.name ?? "Default") + (w.viewModified ? " •" : "")
      let viewsWidth = min(160, right - x, HeaderPillButton.measureWidth(title: viewsTitle, font: viewsFont, showsChevron: true))
      headerButton(
        "views",
        label: "Views",
        title: viewsTitle,
        x: x,
        width: viewsWidth,
        font: viewsFont,
        showsChevron: true,
        textColor: .secondaryLabelColor,
        chevronColor: .secondaryLabelColor,
        toolTip: "Switch or save a view"
      ) { bar, b in bar.views(b) }
    }
    for (id, b) in buttons where !used.contains(id) { b.isHidden = true }
    for (id, b) in headerButtons where !usedHeaders.contains(id) { b.isHidden = true }
    if usedSeparators < separators.count {
      for i in usedSeparators..<separators.count { separators[i].isHidden = true }
    }
  }

  func handleKey(_ event: NSEvent) -> Bool {
    let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
    let key = event.charactersIgnoringModifiers?.lowercased()
    if key == "i" && flags == [.command, .control] { w.rightSidebarVisible.toggle(); return true }
    guard key == "f", !w.isHistory, flags.isEmpty || flags == .shift, let b = buttons["filter"] else { return false }
    w.pendingChord = nil
    if flags == .shift { w.clearFilterCriteria() } else { filters(b) }
    return true
  }

  private func menu(_ actions: [BoardAction], _ b: NSView, search: String? = nil) {
    panel?.close()
    panel = BoardPanel(actions: actions, width: HaruMetrics.Menu.width, search: search)
    panel?.show(from: b, rect: b.bounds)
  }
  private func showPopover<V: View>(_ content: V, from b: NSView) {
    popup?.close()
    let root = content
      .background(HaruColors.surfacePopover)
      .environment(\.haruAccent, Kind.tasks.tint)
      .haruPresentationScope()
      .haruTooltipHost()
    let controller = NSHostingController(rootView: root)
    controller.sizingOptions = [.preferredContentSize]
    let pop = NSPopover()
    popup = pop
    pop.contentViewController = controller
    pop.behavior = .transient
    pop.animates = false
    pop.delegate = self
    pop.contentSize = controller.view.fittingSize
    pop.show(relativeTo: b.bounds, of: b, preferredEdge: .maxY)
  }
  private func show(_ view: NSView, from b: NSView) {
    popup?.close()
    let controller = NSViewController()
    let surface = boardPopoverSurface(view)
    controller.view = surface
    let pop = NSPopover()
    popup = pop
    pop.contentViewController = controller
    pop.behavior = .transient
    pop.delegate = self
    pop.contentSize = surface.frame.size
    pop.show(relativeTo: b.bounds, of: b, preferredEdge: .maxY)
  }
  func popoverDidClose(_ notification: Notification) {
    if notification.object as? NSPopover === popup {
      popup = nil
      if owner.focusPresented { owner.focusPresented = false }
    }
  }
  private func layouts(_ b: NSView) {
    var options: [TaskLayout] = [.list, .board, .calendar, .timeline, .matrix, .graph]
    if !w.supportsTimeline { options.removeAll { $0 == .timeline } }
    if w.currentProject != nil { options.append(.overview) }
    menu(options.map { layout in BoardAction(layout.rawValue, layout.icon, selected: w.layout == layout) { [weak w] in
      w?.layout = layout
    } }, b)
  }
  private func request(_ request: ProjectRequest) {
    NotificationCenter.default.post(name: ProjectRequest.notification, object: w, userInfo: ["request": request])
  }
  private func projectMenu(_ b: NSView) {
    guard let list = w.currentProject else { return }
    var actions = [
      BoardAction("Open in Split View", "rectangle.split.2x1") { [w] in w.openInSplit { $0.browse(group: list.id) } },
      BoardAction("Rename", "pencil") { [weak self] in self?.name("Rename", list.name) { [w = self?.w] in w?.renameProject(list, to: $0) } },
      BoardAction("New task", "plus.circle") { [w] in w.openComposer() },
      BoardAction("Create sublist", "folder.badge.plus", enabled: w.catalog.canCreateChildList(under: list.id)) { [weak self] in self?.request(.child) },
      BoardAction("Icon & color", "paintpalette") { [weak self] in self?.request(.appearance) },
      BoardAction("Move to…", "arrow.right.circle") { [weak self] in self?.request(.move) },
      BoardAction("List settings", "gearshape") { [w] in w.listSettingsTarget = list },
      BoardAction("Move to Trash", "trash") { [weak self] in self?.request(.delete) },
      BoardAction("Open overview", "doc.text") { [w] in w.layout = .overview }
    ]
    if (list.planning?.summary ?? "").isEmpty {
      actions.append(BoardAction("Add description", "text.alignleft") { [weak self] in self?.request(.description) })
    }
    menu(actions, b)
  }
  private func name(_ title: String, _ value: String = "", save: @escaping (String) -> Void) {
    guard let window else { return }
    let prompt = NSAlert()
    prompt.messageText = title
    let field = NSTextField(string: value)
    field.focusRingType = .none
    field.frame.size = CGSize(width: 240, height: 24)
    prompt.accessoryView = field
    prompt.addButton(withTitle: "Save")
    prompt.addButton(withTitle: "Cancel")
    prompt.window.initialFirstResponder = field
    prompt.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { save(field.stringValue) } }
  }
  private func views(_ b: NSView) {
    let w = w
    var actions = [BoardAction("Default") { w.selectView(nil) }]
    if let selected = w.selectedView, w.viewModified {
      actions += [BoardAction("Update " + selected.name) { w.saveView(named: selected.name, updating: selected) },
        BoardAction("Revert changes") { w.selectView(selected) }]
    }
    let records = w.savedViews
    for (i, record) in records.enumerated() {
      actions.append(BoardAction(record.name, selected: w.selectedViewID == record.id) { w.selectView(record) })
      var edit = [BoardAction("Rename") { [weak self] in self?.name("Rename", record.name) { w.renameView(record, to: $0) } },
        BoardAction("Duplicate") { w.duplicateView(record) }, BoardAction("Delete") { _ = w.deleteView(record) }]
      for j in [i - 1, i + 1] where records.indices.contains(j) {
        edit.append(BoardAction(j < i ? "Move up" : "Move down") { _ = w.moveView(record.id, to: records[j].id) })
      }
      actions.append(BoardAction("Manage " + record.name, "ellipsis", children: edit))
    }
    actions.append(saveView())
    menu(actions, b)
  }
  private func saveView() -> BoardAction {
    BoardAction(w.selectedView == nil ? "New view…" : "Save as new view…") { [weak self] in
      self?.name("Save view") { [w = self?.w] in w?.saveView(named: $0) }
    }
  }
    private struct Option: Identifiable {
      let id: String
      let title: String
      var rule: TaskRule?
    }

    private var categories: [Option] {
      [
        Option(id: "status", title: "Status"), Option(id: "priority", title: "Priority"),
        Option(id: "tag", title: "Label"), Option(id: "collectionID", title: "List"),
        Option(id: "date", title: "Due date"),
        Option(id: "recurring", title: "Recurrence"), Option(id: "dependencies", title: "Dependencies"),
        Option(id: "starred", title: "Pinned"), Option(id: "filesOnly", title: "With attachments")
      ]
    }

    private func values(_ field: String) -> [Option] {
      func choice(_ title: String, _ value: String = "", op: String = "is", exclude: Bool = false) -> Option {
        Option(id: "\(op):\(value):\(exclude)", title: title,
               rule: TaskRule(field: field, op: op, value: value, exclude: exclude))
      }
      switch field {
      case "status":
        var seen = Set<String>()
        return (Stage.standard + w.catalog.groups(.project).flatMap { $0.planning?.stages ?? [] })
          .filter { seen.insert($0.id).inserted }.map { choice($0.name, $0.id) }
      case "priority":
        return [choice("High", "3"), choice("Medium", "2"), choice("Low", "1"), choice("None", op: "empty")]
      case "date":
        return [choice("Overdue", "0", op: "before"), choice("Today", "0"), choice("Tomorrow", "1"),
                choice("This week", "6", op: "through"), choice("No due date", op: "empty")]
      case "recurring":
        return [choice("Recurring"), choice("Non-recurring", exclude: true)]
      case "dependencies":
        return ["blocked", "blocking", "waiting", "available"].map {
          let rule = TaskRule(field: $0)
          return Option(id: $0, title: w.ruleConditionLabel(rule), rule: rule)
        }
      default:
        return w.catalog.groups(field == "tag" ? .tag : .project).map { choice(w.catalog.label($0.id), $0.id) }
      }
    }

  private func filters(_ b: BoardButton) {
    let w = w
    var actions = [BoardAction("Reset", enabled: w.hasActiveFilter) { w.clearFilterCriteria() }]
    for condition in w.filterConditions {
      actions.append(BoardAction(condition.label, "xmark.circle") { w.replaceCondition(condition.id) })
    }
    for category in categories {
      let children = values(category.id).compactMap { option -> BoardAction? in
        guard let rule = option.rule else { return nil }
        return BoardAction(option.title) { w.toggleFilterValue(rule) }
      }
      actions.append(BoardAction(category.title, children: children) {
        if ["starred", "filesOnly"].contains(category.id) { w.replaceCondition(category.id) }
      })
    }
    if w.canSaveView { actions.append(saveView()) }
    actions.append(BoardAction("Advanced filter…") {
      w.editingSearch = CollectionRecord(kind: .search, filter: w.filter.criteriaOnly, name: "")
    })
    menu(actions, b, search: "Search filters")
  }
  private func focusTime() -> String {
    let task = owner.activeFocusTask
    guard let start = task?.focusStart ?? owner.standaloneFocus?.start else { return "" }
    let phases = task.flatMap { try? FocusPhase.plan($0) } ?? owner.standaloneFocus?.phases ?? []
    let now = owner.focusPausedAt ?? Date()
    let end = phases.first { $0.end > now }?.end ?? phases.last?.end
    let seconds = max(0, Int(end?.timeIntervalSince(now).rounded(.up) ?? now.timeIntervalSince(start)))
    return String(format: "%02d:%02d", seconds / 60, seconds % 60)
  }
  private func focus(_ b: NSView) {
    let view = FocusPanel(owner)
    show(view, from: b)
    owner.focusPresented = true
  }
}

private final class HeaderPillButton: NSButton {
  static let height: CGFloat = 26
  static let horizontalPadding: CGFloat = 6
  static let cornerRadius: CGFloat = 6
  static let chevronGap: CGFloat = 4
  static let iconGap: CGFloat = 5
  static let chevronConfig = NSImage.SymbolConfiguration(pointSize: 9.5, weight: .semibold)
  static let chevronSize: CGSize = {
    NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
      .withSymbolConfiguration(chevronConfig)?.size ?? CGSize(width: 9, height: 6)
  }()

  var click: () -> Void = {}
  var leadingSymbol: String? { didSet { if oldValue != leadingSymbol { needsDisplay = true } } }
  var showsChevron = false { didSet { if oldValue != showsChevron { needsDisplay = true } } }
  var isInteractive = true { didSet { if oldValue != isInteractive { needsDisplay = true } } }
  var textColor: NSColor = .labelColor { didSet { if oldValue != textColor { needsDisplay = true } } }
  var chevronColor: NSColor = .secondaryLabelColor { didSet { if oldValue != chevronColor { needsDisplay = true } } }
  var iconColor: NSColor? { didSet { if oldValue != iconColor { needsDisplay = true } } }
  var haruTip: HaruTooltipContent? {
    didSet {
      if inside {
        if let haruTip { _ = haruRequestTooltip(id: tipID, content: haruTip, in: bounds) }
        else { haruExitTooltip(id: tipID) }
      }
    }
  }
  private let tipID = UUID()
  private var tracking: NSTrackingArea?
  private var inside = false

  override var isFlipped: Bool { true }

  init(_ title: String = "", click: @escaping () -> Void = {}) {
    self.click = click
    super.init(frame: .zero)
    self.title = title
    isBordered = false
    setButtonType(.momentaryChange)
    font = .systemFont(ofSize: 13, weight: .medium)
    lineBreakMode = .byTruncatingTail
    target = self
    action = #selector(activate)
    wantsLayer = true
  }
  required init?(coder: NSCoder) { fatalError() }

  @objc private func activate() {
    guard isInteractive else { return }
    click()
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    guard isInteractive, !isHidden else { return nil }
    return super.hitTest(point)
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let region = NSTrackingArea(
      rect: bounds,
      options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
      owner: self, userInfo: nil
    )
    tracking = region
    addTrackingArea(region)
  }

  override func mouseEntered(with event: NSEvent) {
    inside = true
    if isInteractive { needsDisplay = true }
    if let haruTip { _ = haruRequestTooltip(id: tipID, content: haruTip, in: bounds) }
  }

  override func mouseExited(with event: NSEvent) {
    inside = false
    needsDisplay = true
    haruExitTooltip(id: tipID)
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if window != nil, newWindow == nil {
      inside = false
      haruInvalidateTooltip(id: tipID)
    }
    super.viewWillMove(toWindow: newWindow)
  }

  static func measureWidth(
    title: String,
    font: NSFont,
    leadingSymbol: String? = nil,
    leadingConfig: NSImage.SymbolConfiguration? = nil,
    showsChevron: Bool = false
  ) -> CGFloat {
    var width = horizontalPadding * 2
    if let leadingSymbol,
       let raw = NSImage(systemSymbolName: leadingSymbol, accessibilityDescription: nil) {
      let img = leadingConfig.flatMap { raw.withSymbolConfiguration($0) } ?? raw
      width += ceil(img.size.width)
      if !title.isEmpty { width += iconGap }
    }
    if !title.isEmpty {
      width += ceil((title as NSString).size(withAttributes: [.font: font]).width)
    }
    if showsChevron {
      if !title.isEmpty || leadingSymbol != nil { width += chevronGap }
      width += ceil(chevronSize.width)
    }
    return ceil(width)
  }

  override func draw(_ dirtyRect: NSRect) {
    if isInteractive && (inside || window?.firstResponder === self) {
      NSColor.labelColor.withAlphaComponent(0.06).setFill()
      NSBezierPath(roundedRect: bounds, xRadius: Self.cornerRadius, yRadius: Self.cornerRadius).fill()
    }
    let font = self.font ?? .systemFont(ofSize: 13, weight: .medium)
    let isRTL = userInterfaceLayoutDirection == .rightToLeft
    let drawSymbol: (CGFloat, String, NSImage.SymbolConfiguration, NSColor) -> Void = { x, name, config, color in
      let colored = config.applying(.init(paletteColors: [color])).applying(.preferringMonochrome())
      guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(colored) else { return }
      let sz = img.size
      let y = round((self.bounds.height - sz.height) / 2)
      img.draw(in: NSRect(x: x, y: y, width: sz.width, height: sz.height))
    }
    let leadingConfig = NSImage.SymbolConfiguration(pointSize: leadingSymbol == "ellipsis" ? 12 : 12.5, weight: .medium)
    let leadingW: CGFloat = leadingSymbol.flatMap {
      NSImage(systemSymbolName: $0, accessibilityDescription: nil)?
        .withSymbolConfiguration(leadingConfig)?.size.width
    }.map { ceil($0) } ?? 0
    let chevronW = showsChevron ? ceil(Self.chevronSize.width) : 0
    let hasTitle = !title.isEmpty

    var used = Self.horizontalPadding * 2
    if leadingSymbol != nil { used += leadingW + (hasTitle ? Self.iconGap : 0) }
    if showsChevron { used += chevronW + (hasTitle || leadingSymbol != nil ? Self.chevronGap : 0) }
    let availableTitle = max(0, bounds.width - used)
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byTruncatingTail
    paragraph.alignment = .left
    let attrs: [NSAttributedString.Key: Any] = [
      .font: font,
      .foregroundColor: textColor,
      .paragraphStyle: paragraph
    ]
    let measuredSize = hasTitle ? (title as NSString).size(withAttributes: [.font: font]) : .zero
    let titleW = hasTitle ? min(availableTitle, ceil(measuredSize.width)) : 0
    let titleH = ceil(measuredSize.height)

    if isRTL {
      var rx = bounds.width - Self.horizontalPadding
      if let symbol = leadingSymbol {
        rx -= leadingW
        drawSymbol(rx, symbol, leadingConfig, iconColor ?? textColor)
        if hasTitle { rx -= Self.iconGap }
      }
      if hasTitle {
        rx -= titleW
        let rect = NSRect(x: rx, y: round((bounds.height - titleH) / 2), width: titleW, height: titleH)
        (title as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs)
        if showsChevron { rx -= Self.chevronGap }
      }
      if showsChevron {
        rx -= chevronW
        drawSymbol(rx, "chevron.down", Self.chevronConfig, chevronColor)
      }
    } else {
      var x = Self.horizontalPadding
      if let symbol = leadingSymbol {
        drawSymbol(x, symbol, leadingConfig, iconColor ?? textColor)
        x += leadingW + (hasTitle ? Self.iconGap : 0)
      }
      if hasTitle {
        let rect = NSRect(x: x, y: round((bounds.height - titleH) / 2), width: titleW, height: titleH)
        (title as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs)
        x += titleW + (showsChevron ? Self.chevronGap : 0)
      }
      if showsChevron {
        drawSymbol(x, "chevron.down", Self.chevronConfig, chevronColor)
      }
    }
  }
}

final class ListSettings: NSView {
  private let w: TaskList
  private let sorts = ["", "priority", "date", "effort", "duration", "modified"]
  private let groups = ["", "Tag", "Status", "Priority", "Project", "Section", "Milestone"]
  override var isFlipped: Bool { true }
  init(_ w: TaskList) {
    self.w = w
    super.init(frame: .zero)
    var y: CGFloat = 12
    func label(_ name: String) {
      let field = NSTextField(labelWithString: name)
      field.frame = CGRect(x: 12, y: y + 4, width: 180, height: 20)
      field.textColor = .secondaryLabelColor
      field.font = .systemFont(ofSize: 12)
      addSubview(field)
    }
    func choice(_ tag: Int, _ title: String, _ options: [String], _ current: Int) {
      label(title)
      let menu = HaruBoardPopup(frame: CGRect(x: 90, y: y + 1, width: 208, height: 26))
      menu.options = options
      menu.selection = max(0, min(options.count - 1, current))
      menu.tip = title
      menu.onChange = { [weak self] index in self?.selectOption(tag, index) }
      addSubview(menu)
      y += 34
    }
    if w.currentListHasChildren { choice(0, "Scope", ["Include sublists", "This list only"], w.includeSublists ? 0 : 1) }
    if w.scope == .all && w.group.isEmpty { choice(3, "Subtasks", ["Nested", "Flat"], w.nestSubtasksInList ? 0 : 1) }
    choice(1, "Sort by", ["Default", "Priority", "Due date", "Effort", "Estimate", "Modified"],
      sorts.firstIndex(of: w.filter.sort ?? "") ?? 0)
    choice(2, "Group by", ["Default"] + groups.dropFirst().map { Kind.tasks.groupingDisplayName($0) },
      groups.firstIndex(of: w.filter.grouping ?? "") ?? 0)
    choice(4, "Status text", TaskStatusLabelMode.allCases.map(\.title),
      TaskStatusLabelMode.allCases.firstIndex(of: w.statusLabelMode) ?? 0)
    let separator = NSBox(frame: CGRect(x: 12, y: y, width: 286, height: 1))
    separator.boxType = .separator
    addSubview(separator)
    y += 10
    func toggle(_ tag: Int, _ name: String, _ on: Bool) {
      label(name)
      let control = NSSwitch(frame: CGRect(x: 263, y: y, width: 35, height: 20))
      control.controlSize = .mini
      control.tag = tag
      control.setAccessibilityLabel(name)
      control.target = self
      control.action = #selector(change)
      control.state = on ? .on : .off
      addSubview(control)
      y += 28
    }
    let habits = w.supportsHabitRows && !w.catalog.groups(.habit).isEmpty
    if habits { toggle(0, "Show habits", w.showHabits) }
    if !w.group.isEmpty || w.scope == .today || (habits && w.showHabits) { toggle(1, "Show completed", w.showCompletedInList) }
    label("List properties")
    y += 25
    for (i, key) in TaskPropertyKey.displayKeys.enumerated() {
      let button = NSButton(checkboxWithTitle: key.title, target: self, action: #selector(property))
      button.tag = i
      button.font = .systemFont(ofSize: 12)
      button.frame = CGRect(x: CGFloat(12 + i % 2 * 146), y: y + CGFloat(i / 2 * 22), width: 142, height: 19)
      button.state = w.listProperties.contains(key) ? .on : .off
      addSubview(button)
    }
    frame.size = CGSize(width: 310, height: y + 166)
  }
  required init?(coder: NSCoder) { fatalError() }
  private func selectOption(_ tag: Int, _ i: Int) {
    switch tag {
    case 0: w.includeSublists = i == 0
    case 1: w.setSort(i == 0 ? nil : sorts[i])
    case 3: w.nestSubtasksInList = i == 0
    case 4:
      if TaskStatusLabelMode.allCases.indices.contains(i) {
        w.statusLabelMode = TaskStatusLabelMode.allCases[i]
      }
    default: w.setGrouping(i == 0 ? nil : groups[i])
    }
  }
  @objc private func change(_ sender: NSSwitch) {
    if sender.tag == 0 { w.showHabits = sender.state == .on }
    else { w.showCompletedInList = sender.state == .on }
  }
  @objc private func property(_ sender: NSButton) {
    let key = TaskPropertyKey.displayKeys[sender.tag]
    if sender.state == .on { w.listProperties.insert(key) } else { w.listProperties.remove(key) }
  }
}

private final class FocusPanel: NSView {
  private let w: TaskList
  private let mode = HaruBoardPopup(frame: .zero)
  private let minutes = NSTextField()
  private let display = NSTextField(labelWithString: "")
  private var timer: Timer?
  private var history: BoardPanel?
  override var isFlipped: Bool { true }
  init(_ w: TaskList) {
    self.w = w
    super.init(frame: CGRect(x: 0, y: 0, width: 320, height: 410))
    mode.options = TaskList.FocusTimerMode.allCases.map(\.title)
    let defaults = UserDefaults.standard
    mode.selection = TaskList.FocusTimerMode.allCases.firstIndex { $0.rawValue == defaults.string(forKey: "taskFocusMode") } ?? 0
    mode.frame = CGRect(x: 60, y: 25, width: 200, height: 26)
    mode.tip = "Timer mode"
    mode.onChange = { [weak self] _ in self?.modeChanged() }
    minutes.integerValue = max(1, defaults.object(forKey: "taskFocusLength") as? Int ?? 25)
    suggestCountdown()
    minutes.frame = CGRect(x: 130, y: 170, width: 60, height: 25)
    minutes.setAccessibilityLabel("Minutes")
    minutes.target = self
    minutes.action = #selector(tick)
    display.frame = CGRect(x: 10, y: 76, width: 300, height: 65)
    display.font = .monospacedDigitSystemFont(ofSize: 46, weight: .light)
    display.alignment = .center
    rebuild()
    w.refreshNotificationAuthorization()
  }
  required init?(coder: NSCoder) { fatalError() }
  private var selected: TaskList.FocusTimerMode {
    let modes = TaskList.FocusTimerMode.allCases
    return modes[max(0, min(modes.count - 1, mode.selection))]
  }
  private func rebuild() {
    subviews = [display]
    func button(_ name: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ run: @escaping () -> Void) {
      let b = BoardButton(name, click: run)
      b.frame = CGRect(x: x, y: y, width: width, height: 30)
      b.alignment = .center
      addSubview(b)
    }
    if !w.hasActiveFocus {
      addSubview(mode)
      if selected != .stopwatch {
        addSubview(minutes)
        for (i, n) in [15, 25, 45, 60].enumerated() {
          button("\(n)m", CGFloat(i * 65 + 30), 205, 64) { [weak self] in self?.minutes.integerValue = n; self?.tick() }
        }
      }
      let label = NSTextField(labelWithString: w.prospectiveFocusTarget.flatMap { w.item($0) }?.name ?? w.prospectiveHabit?.name ?? "")
      label.frame = CGRect(x: 15, y: 252, width: 290, height: 22)
      label.alignment = .center
      addSubview(label)
      button("Start", 50, 290, 220) { [weak self] in
        guard let self else { return }
        let n = min(120, max(1, self.minutes.integerValue))
        UserDefaults.standard.set(n, forKey: "taskFocusLength")
        UserDefaults.standard.set(self.selected.rawValue, forKey: "taskFocusMode")
        if self.w.startFocus(mode: self.selected, minutes: n) { self.rebuild() }
      }
    } else {
      if let task = w.activeFocusTask {
        button(task.name, 10, 28, 300) { [weak w] in w?.selected = task.id }
      } else if let id = w.standaloneFocus?.habitID, let habit = w.catalog.activeGroup(id) {
        button(habit.name, 10, 28, 300) { [weak w] in w?.activePane.openHabit(habit) }
      }
      button(w.focusPausedAt == nil ? "Pause" : "Resume", 50, 200, 220) { [weak self] in
        self?.w.toggleFocusPause(); self?.rebuild()
      }
      button("Finish session", 50, 250, 220) { [weak self] in self?.w.finishFocus(); self?.rebuild() }
    }
    button("History", 50, 350, 220) { [weak self] in self?.showHistory() }
    tick()
  }
  private func showHistory() {
    var entries = [(Date, String)]()
    for task in w.items where !task.trashed {
      for session in task.sessions ?? [] { entries.append((session.end, task.name)) }
    }
    for session in w.standaloneFocusHistory { entries.append((session.end, "Focus")) }
    let actions = entries.sorted { $0.0 > $1.0 }.map { BoardAction($0.1 + " · " + $0.0.formatted()) }
    history = BoardPanel(actions: actions, width: 310)
    history?.show(from: self, rect: bounds)
  }
  override func viewDidMoveToWindow() {
    timer?.invalidate()
    if window != nil {
      timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
        MainActor.assumeIsolated { if let self { self.tick() } else { timer.invalidate() } }
      }
    }
  }
  private func suggestCountdown() {
    if selected == .countdown, let id = w.prospectiveFocusTarget, let suggestion = w.item(id)?.suggestedCountdown {
      minutes.integerValue = suggestion
    }
  }
  @objc private func modeChanged() {
    suggestCountdown()
    UserDefaults.standard.set(selected.rawValue, forKey: "taskFocusMode")
    rebuild()
  }
  @objc private func tick() {
    let task = w.activeFocusTask
    let now = w.focusPausedAt ?? Date()
    let phases = task.flatMap { try? FocusPhase.plan($0) } ?? w.standaloneFocus?.phases ?? []
    let end = phases.first { $0.end > now }?.end ?? phases.last?.end
    let start = task?.focusStart ?? w.standaloneFocus?.start
    let idle = selected == .stopwatch ? 0 : min(120, max(1, minutes.integerValue)) * 60
    let seconds = start.map { max(0, Int(end?.timeIntervalSince(now).rounded(.up) ?? now.timeIntervalSince($0))) } ?? idle
    display.stringValue = String(format: "%02d:%02d", seconds / 60, seconds % 60)
  }
}

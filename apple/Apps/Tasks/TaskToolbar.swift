import AppKit
import Combine

enum ProjectRequest {
  case appearance, child, move, delete
  static let notification = Notification.Name("HaruTasksProjectRequest")
}

// LeadingGroup has two 28-point buttons and an optional 56-point history group.
// Choose once from the window width so the controls stay put throughout a toggle.
struct TaskHeaderLayout {
  let compact: Bool

  init(windowWidth: CGFloat) {
    compact = windowWidth < 650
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
  private var filterBadge: FilterCountBadge?
  private var lastLeadingWindowX: CGFloat?
  private var lastPaneOrigin: CGFloat?
  private var panel: BoardPanel?
  private var popup: NSPopover?
  private var clock: Timer?
  private var viewSearchField: HaruAppKitCollectionSearchField?
  private var lastViewSearchFocusNonce = -1
  override var isFlipped: Bool { true }
  private var header: TaskHeaderLayout {
    TaskHeaderLayout(windowWidth: superview?.bounds.width ?? bounds.width)
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    // TaskWindowContent checks the native toolbar before the window overlay.
    if owner === w && point.x < header.controlsEnd { return nil }
    guard let hit = super.hitTest(point) else { return nil }
    return separators.contains(where: { $0 === hit }) ? self : hit
  }

  init(w: TaskList, owner: TaskList) {
    self.w = w
    self.owner = owner
    super.init(frame: .zero)
    wantsLayer = true
    clipsToBounds = false
    layer?.masksToBounds = false
  }
  required init?(coder: NSCoder) { fatalError() }
  override func viewWillMove(toWindow next: NSWindow?) {
    if next == nil {
      clock?.invalidate()
      clock = nil
      lastLeadingWindowX = nil
      lastPaneOrigin = nil
      dismissConfiguration(.windowClosed)
    }
    super.viewWillMove(toWindow: next)
  }

  override func viewDidHide() {
    super.viewDidHide()
    clock?.invalidate()
    clock = nil
    lastLeadingWindowX = nil
    lastPaneOrigin = nil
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
        img = TaskBreadcrumbSeparator(frame: .zero)
        img.wantsLayer = true
        addSubview(img)
        separators.append(img)
      }
      usedSeparators += 1
      img.isHidden = false
      let area = CGRect(x: x + 2, y: 17, width: TaskBreadcrumbStyle.separatorWidth, height: 10)
      if img.frame != area { img.frame = area }
      return x + TaskBreadcrumbStyle.separatorStep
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
    let isIconOnly = title.isEmpty && image != nil
    let height: CGFloat = isIconOnly ? 26 : (pill ? 24 : 26)
    let y: CGFloat = isIconOnly ? 9 : (pill ? 10 : 9)
    let area = CGRect(x: x, y: y, width: max(1, width), height: height)
    if b.frame != area { b.frame = area }
    let tip: HaruTooltipContent? = switch id {
    case "details": .command(.toggleInspector, titleOverride: label)
    case "filter": .init(title: String(localized: "Filter tasks"), shortcut: .init("F"), commandID: .filter)
    case "display": .command(.display, titleOverride: String(localized: "Choose layout and display options"))
    case "focus": .init(title: "Manage focus session")
    default: title == label ? nil : .init(title: label)
    }
    if b.haruTip != tip { b.haruTip = tip }
    if b.accessibilityLabel() != label { b.setAccessibilityLabel(label) }
    if b.title != title { b.title = title }
    if b.identifier?.rawValue != (image ?? "") {
      b.identifier = .init(image ?? "")
      b.image = image.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
    }
    let position: NSControl.ImagePosition = image == nil ? .noImage : title.isEmpty ? .imageOnly : .imageLeading
    if b.imagePosition != position { b.imagePosition = position }
    styleButton(b, active: active, pill: pill)
    return b
  }

  private func updateFilterBadge(on button: BoardButton, count: Int) {
    if count <= 0 {
      filterBadge?.isHidden = true
      return
    }
    let badge = filterBadge ?? FilterCountBadge()
    if badge.superview !== button {
      button.addSubview(badge)
      filterBadge = badge
    }
    badge.count = count
    let size = badge.preferredSize()
    let area = CGRect(x: button.bounds.width - size.width, y: 0, width: size.width, height: size.height)
    if badge.frame != area { badge.frame = area }
  }

  private func styleButton(_ b: BoardButton, active: Bool, pill: Bool) {
    let color = active ? HaruColors.nativeAccent : NSColor.secondaryLabelColor
    if b.contentTintColor != color { b.contentTintColor = color }
    let fill = pill && active ? color.withAlphaComponent(0.12).cgColor : nil
    if b.layer?.backgroundColor != fill { b.layer?.backgroundColor = fill }
  }

  func update() {
    used.removeAll(keepingCapacity: true)
    usedHeaders.removeAll(keepingCapacity: true)
    usedSeparators = 0
    var right = bounds.width - 14
    let iconSize: CGFloat = 28
    let toolGap: CGFloat = 4
    func take(_ width: CGFloat) -> CGFloat { right -= width + toolGap; return right + toolGap }
    if owner.secondPane != nil {
      button("closePane", "Close pane", "xmark", "", take(iconSize), iconSize) { bar, _ in bar.owner.closePane(bar.w) }
    } else {
      button("details", w.accessoryVisible ? "Hide contextual sidebar" : "Show contextual sidebar", "sidebar.right", "", take(iconSize), iconSize,
      active: w.accessoryVisible) { bar, _ in bar.w.accessoryVisible.toggle() }
    }
    if w === owner && owner.hasActiveFocus {
      let b = button("focus", "Manage focus session", owner.focusPausedAt == nil ? "timer" : "pause.circle",
        focusTime(), take(84), 84, active: true) { bar, _ in bar.owner.requestFocus() }
      if clock == nil {
        clock = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
          MainActor.assumeIsolated {
            guard let self else { timer.invalidate(); return }
            self.buttons["focus"]?.title = self.focusTime()
            (self.popup?.contentViewController as? ActiveFocusController)?.tick()
          }
        }
      }
      if owner.focusRequest == .manageActiveSession && configurationAnchor !== b {
        showPopover(ActiveFocusController(owner), from: b)
      }
    } else {
      clock?.invalidate()
      clock = nil
      if popup?.contentViewController is ActiveFocusController { popup?.close() }
    }
    if w.viewSearchActive {
      let field = viewSearchField ?? HaruAppKitCollectionSearchField()
      if viewSearchField == nil {
        field.accentColor = HaruColors.nativeAccent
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
      button("display", "Display", "slider.horizontal.3", "", take(iconSize), iconSize,
        active: displayPresented, pill: true) { bar, b in
        bar.popup?.close()
        bar.panel?.close()
        bar.display.toggle(from: b)
      }
      let filters = w.filterConditions
      let filterLabel = filters.isEmpty ? "Filter" : "Filter (\(filters.count) active)"
      let filterButton = button("filter", filterLabel, "line.3.horizontal.decrease", "",
        take(iconSize), iconSize, active: !filters.isEmpty, pill: false) { bar, b in bar.filters(b) }
      updateFilterBadge(on: filterButton, count: filters.count)
      if w.attentionDrilldown != nil {
        button("clear", "Clear filter", "xmark.circle", "", take(iconSize), iconSize) { bar, _ in bar.w.attentionDrilldown = nil }
      }
    }
    let leadingOrigin: CGFloat = 16 + (owner === w ? header.padding(at: frame.minX) : 0)
    var x = leadingOrigin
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
    let maxCrumbWidth: CGFloat = TaskBreadcrumbStyle.maxTextWidth
      + TaskBreadcrumbStyle.horizontalPadding * 2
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
    for (id, b) in buttons where !used.contains(id) {
      if configurationAnchor === b { popup?.close() }
      if display.anchor === b { display.dismiss(.anchorUnavailable) }
      b.isHidden = true
    }
    for (id, b) in headerButtons where !usedHeaders.contains(id) { b.isHidden = true }
    display.update()
    if usedSeparators < separators.count {
      for i in usedSeparators..<separators.count { separators[i].isHidden = true }
    }
    let currentWindowX = frame.minX + leadingOrigin
    if let previousWindowX = lastLeadingWindowX, let previousOrigin = lastPaneOrigin,
      abs(previousOrigin - frame.minX) > 1, abs(previousWindowX - currentWindowX) > 0.5,
      window?.isVisible == true, !inLiveResize,
      NSApp.currentEvent?.type != .leftMouseDragged,
      !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      let delta = previousWindowX - currentWindowX
      for id in usedHeaders {
        headerButtons[id]?.layer?.slideFromPreviousOrigin(delta)
      }
      for i in 0..<usedSeparators {
        separators[i].layer?.slideFromPreviousOrigin(delta)
      }
    }
    lastLeadingWindowX = currentWindowX
    lastPaneOrigin = frame.minX
  }

  func handleKey(_ event: NSEvent) -> Bool {
    let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
    let key = event.charactersIgnoringModifiers?.lowercased()
    if key == "i" && flags == [.command, .control] { w.accessoryVisible.toggle(); return true }
    guard key == "f", !w.isHistory, flags.isEmpty || flags == .shift, let b = buttons["filter"],
      !b.isHidden, w.paletteMode == nil, !w.composer.isPresented, !w.inlineSubtaskComposer.isPresented
    else { return false }
    w.pendingChord = nil
    if flags == .shift { w.clearFilterCriteria() } else { filters(b) }
    return true
  }

  private func menu(_ actions: [BoardAction], _ b: NSView, search: String? = nil) {
    display.dismiss(.competingPresentation)
    panel?.close()
    panel = BoardPanel(actions: actions, width: HaruMetrics.Menu.width, search: search)
    panel?.show(from: b, rect: b.bounds)
  }
  private weak var configurationAnchor: NSView?
  private(set) lazy var display = TaskDisplayPresenter(model: w) { [weak self] in self?.refreshDisplayButton() }
  private var displayPresented: Bool { display.isPresented }

  private func refreshDisplayButton() {
    if let button = buttons["display"] {
      styleButton(button, active: displayPresented, pill: true)
    }
  }

  func dismissConfiguration(_ reason: TaskDisplayPresenter.DismissReason = .competingPresentation) {
    display.dismiss(reason)
    panel?.close()
    if configurationAnchor != nil { popup?.close() }
  }
  private func showPopover(_ controller: NSViewController, from b: NSView) {
    display.dismiss(.competingPresentation)
    haruDismissTooltips()
    let toggleOff = configurationAnchor === b && popup?.isShown == true
    popup?.close()
    if toggleOff { return }
    window?.presentations.closeAll()
    configurationAnchor = b
    let pop = NSPopover()
    popup = pop
    pop.contentViewController = controller
    pop.behavior = .transient
    pop.animates = false
    pop.delegate = self
    pop.contentSize = controller.view.frame.size
    pop.show(relativeTo: b.bounds, of: b, preferredEdge: .maxY)
    refreshDisplayButton()
  }
  func popoverDidClose(_ notification: Notification) {
    if notification.object as? NSPopover === popup {
      if let anchor = configurationAnchor, anchor === buttons["focus"], owner.focusRequest == .manageActiveSession {
        owner.focusRequest = nil
      }
      configurationAnchor = nil
      popup?.contentViewController = nil
      popup = nil
      refreshDisplayButton()
    }
  }
  private func request(_ request: ProjectRequest) {
    NotificationCenter.default.post(name: ProjectRequest.notification, object: w, userInfo: ["request": request])
  }

  private func projectMenu(_ b: NSView) {
    guard let list = w.currentProject else { return }
    var actions = [
      BoardAction("Rename", "pencil") { [weak self] in self?.name("Rename", list.name) { [w = self?.w] in w?.renameProject(list, to: $0) } },
      BoardAction("New task", "plus.circle") { [w] in w.openComposer() },
      BoardAction("Create sublist", "folder.badge.plus", enabled: w.catalog.canCreateChildList(under: list.id)) { [weak self] in self?.request(.child) },
      BoardAction("Icon & color", "paintpalette") { [weak self] in self?.request(.appearance) },
      BoardAction("Move to…", "arrow.right.circle") { [weak self] in self?.request(.move) },
      BoardAction("List settings", "gearshape") { [w] in w.listSettingsTarget = list },
      BoardAction("Move to Trash", "trash") { [weak self] in self?.request(.delete) },
    ]
    if w.canOpenBeside {
      actions.insert(BoardAction("Open beside", "rectangle.split.2x1") { [w] in w.openBeside(.collection(.all, group: list.id)) }, at: 0)
      actions.insert(BoardAction("Project properties", "info.circle") { [w] in w.inspectProject(list.id) }, at: 0)
    }
    if w.hasProjectOverview {
      actions.append(BoardAction("Open overview", "doc.text") { [w] in w.openProjectOverview() })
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
  private func filters(_ b: BoardButton) {
    showPopover(TaskFiltersController(w) { [weak self] in self?.popup?.close() }, from: b)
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
}

private final class FilterCountBadge: NSView {
  var count = 0 {
    didSet {
      isHidden = count <= 0
      if oldValue != count { needsDisplay = true }
    }
  }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }

  func preferredSize() -> CGSize {
    let text = "\(count)" as NSString
    let font = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .bold)
    let textWidth = ceil(text.size(withAttributes: [.font: font]).width)
    let height: CGFloat = 13
    return CGSize(width: max(height, textWidth + 6), height: height)
  }

  override func draw(_ dirtyRect: NSRect) {
    guard count > 0 else { return }
    effectiveAppearance.performAsCurrentDrawingAppearance {
      let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
      let fill = contrast ? HaruColors.primaryAction : HaruColors.nativeAccent
      let ink = (!contrast && isDark) ? HaruColors.canvasInk : HaruColors.onPrimaryAction
      fill.setFill()
      NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
      let text = "\(count)" as NSString
      let font = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .bold)
      let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink]
      let size = text.size(withAttributes: attrs)
      let rect = CGRect(
        x: round((bounds.width - size.width) / 2),
        y: round((bounds.height - size.height) / 2),
        width: ceil(size.width),
        height: ceil(size.height)
      )
      text.draw(in: rect, withAttributes: attrs)
    }
  }
}

final class HeaderPillButton: NSButton {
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
      edit.haruTip = HaruTooltipContent(title: condition.label)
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
    subject.haruTip = HaruTooltipContent(title: subject.title)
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

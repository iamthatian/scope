import AppKit
import Combine

/// One persistent navigation surface per workspace pane. The same view stays
/// mounted across collection, detail and utility pages; breadcrumbs and
/// contextual actions change in place instead of exchanging header instances.
final class PaneNavigationBar: WindowDragArea {
  private let w: TaskList
  private let owner: TaskList
  private(set) var state: PaneChromeState?
  var leadingInset: CGFloat = 16
  override var isFlipped: Bool { true }

  private struct TrailingEntry {
    let view: NSView
    let width: CGFloat?  // nil = responsive search field width
    let height: CGFloat
    let gap: CGFloat
    let hideWhenNarrow: Bool
  }

  private var trailingEntries: [TrailingEntry] = []

  // Collection + shared action controls.
  private var buttons = [String: BoardButton]()
  private var detailButtons = [String: DesktopButton]()
  private var filterBadge: FilterCountBadge?
  private var viewSearchField: HaruAppKitCollectionSearchField?
  private var lastViewSearchFocusNonce = -1
  private var clock: Timer?

  // Persistent breadcrumb/title surface shared by every page.
  private let breadcrumbBar: TaskBreadcrumbBar
  private var titleObservation: AnyCancellable?

  /// Shared window-chrome axis owned by `TaskWindowContent`. Every header
  /// control derives its vertical center from this geometry.
  var chromeGeometry: WindowChromeGeometry = .fallback {
    didSet { if oldValue != chromeGeometry { needsLayout = true } }
  }

  // Presentation.
  private var panel: BoardPanel?
  private var popup: NSPopover?
  private let popoverHandle = WindowPopoverHandle(peerID: "paneNavigationBar.popover")
  private weak var configurationAnchor: NSView?
  private(set) lazy var display = TaskDisplayPresenter(model: w) { [weak self] in self?.refreshDisplayButton() }
  private var displayPresented: Bool { display.isPresented }

  init(w: TaskList, owner: TaskList) {
    self.w = w
    self.owner = owner
    self.breadcrumbBar = TaskBreadcrumbBar(w: w)
    super.init(frame: .zero)
    wantsLayer = true
    clipsToBounds = false
    layer?.masksToBounds = false
    addSubview(breadcrumbBar)
    breadcrumbBar.onShowAncestors = { [weak self] anchor, crumbs in
      self?.showAncestors(crumbs, from: anchor)
    }
    breadcrumbBar.onTaskMenu = { [weak self] id, anchor in
      self?.showTaskMenu(taskID: id, from: anchor)
    }
    breadcrumbBar.onTitleClick = { [weak self] anchor in
      self?.projectMenu(anchor)
    }
    titleObservation = w.titleUpdates.sink { [weak self] id in
      MainActor.assumeIsolated { self?.titleDidChange(id) }
    }
  }
  required init?(coder: NSCoder) { fatalError() }

  override func viewWillMove(toWindow next: NSWindow?) {
    if next == nil {
      clock?.invalidate()
      clock = nil
      dismissConfiguration(.windowClosed)
    }
    super.viewWillMove(toWindow: next)
  }

  override func viewDidHide() {
    super.viewDidHide()
    clock?.invalidate()
    clock = nil
  }

  private func titleDidChange(_ id: UUID) {
    guard let task = w.item(id) else { return }
    breadcrumbBar.updateLiveTaskTitle(task.name, identifier: w.catalog.identifier(for: task))
  }

  // MARK: - Control reuse

  @discardableResult private func button(
    _ id: String,
    _ label: String,
    _ image: String?,
    _ title: String,
    active: Bool = false,
    pill: Bool = false,
    action: @escaping (PaneNavigationBar, BoardButton) -> Void
  ) -> BoardButton {
    let b = buttons[id] ?? BoardButton("", click: {})
    if buttons[id] == nil {
      addSubview(b)
      buttons[id] = b
      b.alignment = .center
      b.font = .systemFont(ofSize: 12.5, weight: .medium)
      b.wantsLayer = true
      b.layer?.cornerRadius = 7
    }
    b.isHidden = false
    b.click = { [weak self, weak b] in if let self, let b { action(self, b) } }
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

  private func detailButton(
    _ id: String,
    symbol: String,
    label: String,
    tint: NSColor? = nil,
    action: @escaping (PaneNavigationBar) -> Void
  ) -> DesktopButton {
    let resolvedTint = tint ?? HaruColors.textSecondary
    let b = detailButtons[id] ?? DesktopButton(symbol, label: label, tint: resolvedTint) {}
    if detailButtons[id] == nil {
      addSubview(b)
      detailButtons[id] = b
    }
    b.isHidden = false
    b.configure(symbol, label: label, tint: resolvedTint)
    b.run = { [weak self] in if let self { action(self) } }
    return b
  }

  private func styleButton(_ b: BoardButton, active: Bool, pill: Bool) {
    let color = active ? HaruColors.nativeAccent : NSColor.secondaryLabelColor
    if b.contentTintColor != color { b.contentTintColor = color }
    let fill = pill && active ? color.withAlphaComponent(0.12).cgColor : nil
    if b.layer?.backgroundColor != fill { b.layer?.backgroundColor = fill }
  }

  private func refreshDisplayButton() {
    if let button = buttons["display"] {
      styleButton(button, active: displayPresented, pill: true)
    }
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
    badge.isHidden = false
    badge.count = count
    let size = badge.preferredSize()
    let area = CGRect(x: button.bounds.width - size.width, y: 0, width: size.width, height: size.height)
    if badge.frame != area { badge.frame = area }
  }

  // MARK: - State application

  /// Rebuilds the bar for a semantic chrome state. Cached controls keep their
  /// identity across transitions; only their configuration changes.
  func apply(_ next: PaneChromeState) {
    state = next
    let caps = next.capabilities
    let route = next.route
    let w = self.w
    let owner = self.owner
    var usedButtons = Set<String>()
    var usedDetail = Set<String>()
    trailingEntries.removeAll(keepingCapacity: true)

    func addTrailing(
      _ view: NSView, width: CGFloat?, height: CGFloat, gap: CGFloat,
      hideWhenNarrow: Bool = false
    ) {
      trailingEntries.append(
        TrailingEntry(
          view: view, width: width, height: height, gap: gap, hideWhenNarrow: hideWhenNarrow))
    }

    func addFocusControl() {
      if caps.showsFocus {
        let focus = button(
          "focus", "Manage focus session", owner.focusPausedAt == nil ? "timer" : "pause.circle",
          focusTime(), active: true
        ) { bar, _ in bar.owner.requestFocus() }
        usedButtons.insert("focus")
        addTrailing(focus, width: 84, height: 26, gap: 4)
        if clock == nil {
          clock = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
              guard let self else { timer.invalidate(); return }
              self.buttons["focus"]?.title = self.focusTime()
              (self.popup?.contentViewController as? ActiveFocusController)?.tick()
            }
          }
        }
        if next.focusRequest == .manageActiveSession, configurationAnchor !== focus {
          showPopover(ActiveFocusController(owner), from: focus)
        }
      } else {
        clock?.invalidate()
        clock = nil
        if popup?.contentViewController is ActiveFocusController { closePopover() }
      }
    }

    // Trailing actions are ordered right-to-left; the first entry is flush with
    // the trailing edge.
    if caps.showsTaskNavigation, let taskID = next.route.taskID {
      let close = detailButton("detail.close", symbol: "xmark", label: "Close task") { bar in
        bar.w.navigate(.returnToCollection)
      }
      addTrailing(close, width: 28, height: 28, gap: 2)
      let nextButton = detailButton("detail.next", symbol: "chevron.down", label: "Next task") { bar in
        bar.w.navigate(1)
      }
      addTrailing(nextButton, width: 28, height: 28, gap: 2)
      let previous = detailButton("detail.previous", symbol: "chevron.up", label: "Previous task") { bar in
        bar.w.navigate(-1)
      }
      addTrailing(previous, width: 28, height: 28, gap: 2)
      usedDetail = ["detail.close", "detail.next", "detail.previous"]
      _ = taskID
      addFocusControl()
    } else {
      if next.hasSecondPane {
        let closePane = button("closePane", "Close pane", "xmark", "") { bar, _ in
          bar.owner.closePane(bar.w)
        }
        usedButtons.insert("closePane")
        addTrailing(closePane, width: 28, height: 26, gap: 4)
      } else {
        let details = button(
          "details",
          next.accessoryVisible ? "Hide contextual sidebar" : "Show contextual sidebar",
          "sidebar.right", "", active: next.accessoryVisible
        ) { bar, _ in bar.w.accessoryVisible.toggle() }
        usedButtons.insert("details")
        addTrailing(details, width: 28, height: 26, gap: 4)
      }
      addFocusControl()
      if caps.showsViewSearch {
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
        field.update(query: next.viewSearchQuery, matchCount: next.viewSearchMatchCount)
        if lastViewSearchFocusNonce != next.viewSearchFocusNonce {
          lastViewSearchFocusNonce = next.viewSearchFocusNonce
          DispatchQueue.main.async { [weak field] in
            field?.focusAndSelectAll()
          }
        }
        addTrailing(field, width: nil, height: 28, gap: 4)
      } else if let field = viewSearchField, !field.isHidden {
        field.isHidden = true
        if let responder = window?.firstResponder as? NSView, responder.isDescendant(of: field) {
          window?.makeFirstResponder(nil)
        }
      }
      if caps.showsDisplayAndFilter {
        let display = button(
          "display", "Display", "slider.horizontal.3", "", active: false, pill: true
        ) { bar, b in
          bar.closePopover()
          bar.panel?.close()
          bar.panel = nil
          bar.display.toggle(from: b)
        }
        usedButtons.insert("display")
        addTrailing(display, width: 28, height: 26, gap: 4, hideWhenNarrow: true)
        let filters = w.filterConditions
        let filterLabel = filters.isEmpty ? "Filter" : "Filter (\(filters.count) active)"
        let filterButton = button(
          "filter", filterLabel, "line.3.horizontal.decrease", "", active: !filters.isEmpty
        ) { bar, b in bar.filters(b) }
        usedButtons.insert("filter")
        updateFilterBadge(on: filterButton, count: filters.count)
        addTrailing(filterButton, width: 28, height: 26, gap: 4, hideWhenNarrow: true)
        if caps.showsAttentionClear {
          let clear = button("clear", "Clear filter", "xmark.circle", "") { bar, _ in
            bar.w.attentionDrilldown = nil
          }
          usedButtons.insert("clear")
          addTrailing(clear, width: 28, height: 26, gap: 4, hideWhenNarrow: true)
        }
      }
      if caps.showsHistoryScopes {
        let hideWhenNarrow = caps.showsCollectionControls
        let review = button(
          "review", "Weekly review", "chart.bar.doc.horizontal", "Review", active: false, pill: true
        ) { bar, _ in bar.w.show(.review) }
        usedButtons.insert("review")
        addTrailing(review, width: 88, height: 24, gap: 4, hideWhenNarrow: hideWhenNarrow)
        for (scope, title, width) in [
          (Scope.sessionHistory, "Sessions", CGFloat(92)),
          (.habitHistory, "Habits", CGFloat(82)),
          (.canceled, "Canceled", CGFloat(92)),
          (.done, "Completed", CGFloat(100)),
        ] {
          let scopeButton = button(
            title, title, scope.icon, title, active: w.scope == scope, pill: true
          ) { bar, _ in bar.w.browse(scope) }
          usedButtons.insert(title)
          addTrailing(
            scopeButton, width: width, height: 24, gap: 4, hideWhenNarrow: hideWhenNarrow)
        }
      }
      if caps.showsHabitBack {
        let back = detailButton("habitBack", symbol: "chevron.left", label: "Habits") { bar in
          bar.w.navigate(.returnToCollection)
        }
        addTrailing(back, width: 28, height: 28, gap: 2)
        usedDetail.insert("habitBack")
      }
    }

    // Leading content: persistent breadcrumb bar owns crumbs, overflow, title
    // and Today progress so collection and detail pages share one renderer.
    let crumbs = w.pageBreadcrumbs(for: route)
    let barTitle: TaskBreadcrumbBarTitle
    switch next.title {
    case .task(let id, let text, let identifier):
      barTitle = .task(id: id, title: text, identifier: identifier)
    case .label(let text, let interactive, let showsChevron):
      barTitle = .label(text, interactive: interactive, showsChevron: showsChevron)
    }
    let barProgress = next.todayProgress.map {
      TaskBreadcrumbBarProgress(
        completed: $0.completed, total: $0.total, estimated: $0.estimated, summary: $0.summary)
    }
    breadcrumbBar.apply(crumbs: crumbs, title: barTitle, progress: barProgress)

    // Hide controls not used by the active page.
    for (id, b) in buttons where !usedButtons.contains(id) {
      if configurationAnchor === b { closePopover() }
      if display.anchor === b { display.dismiss(.anchorUnavailable) }
      b.isHidden = true
    }
    for (id, b) in detailButtons where !usedDetail.contains(id) { b.isHidden = true }
    display.update()
    needsLayout = true
  }

  /// Recomputes the bar from current model state. Kept for callers that put the
  /// bar outside a pane lifecycle (benchmarks exercising toolbar behavior).
  func update() {
    apply(w.paneChromeState(for: w.resolvedPageRoute))
    layout()
  }

  func dismissConfiguration(_ reason: TaskDisplayPresenter.DismissReason = .competingPresentation) {
    display.dismiss(reason)
    panel?.close()
    panel = nil
    if configurationAnchor != nil || popup != nil { closePopover() }
  }

  // MARK: - Geometry

  override func layout() {
    super.layout()
    guard bounds.width > 0 else { return }
    let rightEdge = bounds.width - 14
    let hideSecondary = state?.capabilities.showsCollectionControls == true
      && w.viewSearchActive && bounds.width < 760
    let centerY = chromeGeometry.centerY(in: self)
    let scale = chromeGeometry.backingScale
    var right = rightEdge
    for entry in trailingEntries {
      let hidden = entry.hideWhenNarrow && hideSecondary
      entry.view.isHidden = hidden
      guard !hidden else { continue }
      let width = entry.width ?? min(210, max(140, bounds.width * 0.34))
      right -= width + entry.gap
      entry.view.frame = HeaderPlacement.frame(
        x: right + entry.gap, centerY: centerY, width: width, height: entry.height, scale: scale)
    }
    let barFrame = CGRect(
      x: leadingInset, y: 0, width: max(0, right - leadingInset - 8), height: bounds.height)
    if breadcrumbBar.frame != barFrame {
      breadcrumbBar.frame = barFrame
      breadcrumbBar.needsLayout = true
    }
    let barCenter = chromeGeometry.centerY(in: breadcrumbBar)
    if breadcrumbBar.controlCenterY != barCenter { breadcrumbBar.controlCenterY = barCenter }
    if breadcrumbBar.pixelScale != scale { breadcrumbBar.pixelScale = scale }
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    needsDisplay = true
  }

  // MARK: - Commands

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

  private func showAncestors(_ crumbs: [TaskCrumb], from anchor: NSView) {
    guard !crumbs.isEmpty else { return }
    let actions = crumbs.map { crumb in
      BoardAction(crumb.title) { [weak w] in
        if let w { crumb.open(in: w) }
      }
    }
    panel?.close()
    let next = BoardPanel(actions: actions, width: HaruMetrics.Menu.width, search: nil)
    panel = next
    next.show(from: anchor, rect: anchor.bounds)
  }

  private func showTaskMenu(taskID: UUID, from anchor: NSView) {
    guard let current = w.item(taskID) else { return }
    let commands = BoardCommands(w: w, row: current)
    let menu = TaskMenuItem.menu(commands.menu(up: nil, down: nil)) { [weak self] key in
      guard let self else { return }
      self.panel = commands.editor(key)
      self.panel?.show(from: anchor, rect: anchor.bounds)
    }
    menu.popUp(
      positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.height), in: anchor)
  }

  private func filters(_ b: BoardButton) {
    showPopover(TaskFiltersController(w) { [weak self] in self?.closePopover() }, from: b)
  }

  // MARK: - Presentation

  private func showPopover(_ controller: NSViewController, from anchor: NSView) {
    display.dismiss(.competingPresentation)
    panel?.close()
    panel = nil
    haruDismissTooltips()
    let toggleOff = configurationAnchor === anchor && popup?.isShown == true
    if toggleOff {
      closePopover()
      return
    }
    guard popoverHandle.begin(in: window, onDismiss: { [weak self] in
      self?.configurationDismissed()
    }) else { return }
    configurationAnchor = anchor
    let pop = NSPopover()
    popup = pop
    pop.contentViewController = controller
    pop.behavior = .transient
    pop.animates = false
    pop.contentSize = controller.view.frame.size
    popoverHandle.attach(pop)
    pop.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
    refreshDisplayButton()
  }

  private func closePopover() {
    popoverHandle.close()
    configurationDismissed()
  }

  private func configurationDismissed() {
    if let anchor = configurationAnchor, anchor === buttons["focus"],
      owner.focusRequest == .manageActiveSession
    {
      owner.focusRequest = nil
    }
    configurationAnchor = nil
    popup?.contentViewController = nil
    popup = nil
    refreshDisplayButton()
  }

  private func request(_ request: ProjectRequest) {
    NotificationCenter.default.post(name: ProjectRequest.notification, object: w, userInfo: ["request": request])
  }

  private func projectMenu(_ b: NSView) {
    guard let list = w.currentProject else { return }
    var actions = [
      BoardAction("Rename", "pencil") { [weak self] in
        self?.name("Rename", list.name) { [w = self?.w] in w?.renameProject(list, to: $0) }
      },
      BoardAction("New task", "plus.circle") { [w] in w.openComposer() },
      BoardAction("Create sublist", "folder.badge.plus", enabled: w.catalog.canCreateChildList(under: list.id)) {
        [weak self] in self?.request(.child)
      },
      BoardAction("Icon & color", "paintpalette") { [weak self] in self?.request(.appearance) },
      BoardAction("Move to…", "arrow.right.circle") { [weak self] in self?.request(.move) },
      BoardAction("List settings", "gearshape") { [w] in w.listSettingsTarget = list },
      BoardAction("Move to Trash", "trash") { [weak self] in self?.request(.delete) },
    ]
    if w.canOpenBeside {
      actions.insert(
        BoardAction("Open beside", "rectangle.split.2x1") { [w] in
          w.openBeside(.collection(.all, group: list.id))
        }, at: 0)
      actions.insert(
        BoardAction("Project properties", "info.circle") { [w] in w.inspectProject(list.id) }, at: 0)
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

final class FilterCountBadge: NSView {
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
  static let chevronGap: CGFloat = HeaderGlyph.leadingGap
  static let iconGap: CGFloat = 5
  static let chevronConfig = HeaderGlyph.chevronConfig
  static let chevronSize = HeaderGlyph.chevronSize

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
      let raw = NSImage(systemSymbolName: leadingSymbol, accessibilityDescription: nil)
    {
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
    let centerY = bounds.midY
    let drawSymbol: (CGFloat, String, NSImage.SymbolConfiguration, NSColor) -> Void = { x, name, config, color in
      HeaderGlyph.draw(name, configuration: config, color: color, x: x, centerY: centerY)
    }
    let leadingConfig = leadingSymbol.map { HeaderGlyph.configuration(for: $0) }
    let leadingW: CGFloat = leadingSymbol.flatMap { symbol in
      leadingConfig.flatMap {
        HeaderGlyph.image(symbol, configuration: $0, color: iconColor ?? textColor)?.size.width
      }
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
      .paragraphStyle: paragraph,
    ]
    let measuredSize = hasTitle ? (title as NSString).size(withAttributes: [.font: font]) : .zero
    let titleW = hasTitle ? min(availableTitle, ceil(measuredSize.width)) : 0
    let baseline = HeaderTextMetrics.baseline(in: bounds, referenceFont: font)

    if isRTL {
      var rx = bounds.width - Self.horizontalPadding
      if let symbol = leadingSymbol, let config = leadingConfig {
        rx -= leadingW
        drawSymbol(rx, symbol, config, iconColor ?? textColor)
        if hasTitle { rx -= Self.iconGap }
      }
      if hasTitle {
        rx -= titleW
        let rect = HeaderTextMetrics.rect(font: font, x: rx, width: titleW, baseline: baseline)
        (title as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs)
        if showsChevron { rx -= Self.chevronGap }
      }
      if showsChevron {
        rx -= chevronW
        drawSymbol(rx, "chevron.down", Self.chevronConfig, chevronColor)
      }
    } else {
      var x = Self.horizontalPadding
      if let symbol = leadingSymbol, let config = leadingConfig {
        drawSymbol(x, symbol, config, iconColor ?? textColor)
        x += leadingW + (hasTitle ? Self.iconGap : 0)
      }
      if hasTitle {
        let rect = HeaderTextMetrics.rect(font: font, x: x, width: titleW, baseline: baseline)
        (title as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs)
        x += titleW + (showsChevron ? Self.chevronGap : 0)
      }
      if showsChevron {
        drawSymbol(x, "chevron.down", Self.chevronConfig, chevronColor)
      }
    }
  }
}

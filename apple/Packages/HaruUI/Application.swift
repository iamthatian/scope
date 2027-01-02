import AppKit
import Combine

#if !HARU_LIVE_TEST && !HARU_BENCH
  @main
#endif
enum Application {
  @MainActor static func main() {
    #if HARU_APP_GROUPS && !HARU_LIVE_TEST
      if LibraryCheck.handleCommand() { return }
    #endif
    let app = NSApplication.shared
    let delegate = Delegate()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    withExtendedLifetime(delegate) { app.run() }
  }
}

@MainActor final class Delegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
  let syncStatus = DesktopSyncStatus()
  @MainActor let workspace = AppModel()
  private lazy var cloud = CloudSync(domain: Product.kind) { [weak self] problem in
    guard let self else { return }
    if let problem {
      self.syncStatus.problem = problem
      self.workspace.error = "iCloud: " + problem
    } else {
      self.syncStatus.problem = nil
      if self.workspace.error?.hasPrefix("iCloud:") == true { self.workspace.error = nil }
      #if TASKS
        self.workspace.refreshFromSync()
      #else
        self.workspace.reload()
        self.workspace.refresh()
      #endif
    }
  }

  var cloudEnabled: Bool {
    CloudSync.provisioned(Product.kind) && UserDefaults.standard.bool(forKey: "HaruCloudSync")
  }

  func enableOrSync(confirmed: Bool = false) {
    guard CloudSync.provisioned(Product.kind) else {
      workspace.error =
        "Local build. This app needs an Apple signing profile with its iCloud container."
      return
    }
    if !cloudEnabled && !confirmed {
      let alert = NSAlert()
      alert.messageText = "Enable iCloud sync for Haru " + Product.kind.rawValue + "?"
      alert.informativeText =
        "This library, including Trash, will sync with the current iCloud account. The other Haru apps have their own settings."
      alert.addButton(withTitle: "Enable Sync")
      alert.addButton(withTitle: "Cancel")
      guard alert.runModal() == .alertFirstButtonReturn else { return }

    }
    guard !syncStatus.busy else { return }
    syncStatus.busy = true
    NSApp.registerForRemoteNotifications()
    workspace.feedback.post(.statusChanged(.syncing))
    Task {
      defer { syncStatus.busy = false }
      if await cloud.syncNow() {
        syncStatus.lastSync = Date()
        if !(await cloud.hasQuarantine) {
          syncStatus.problem = nil
          if workspace.error?.hasPrefix("iCloud:") == true { workspace.error = nil }
          workspace.feedback.post(.statusChanged(.synced))
        }
      } else if syncStatus.problem == nil, workspace.feedback.status == .syncing {
        workspace.feedback.post(.statusChanged(.idle))
      }
      if await cloud.isBound { UserDefaults.standard.set(true, forKey: "HaruCloudSync") }
    }
  }

  func applicationDidBecomeActive(_ notification: Notification) {
    workspace.refresh()
    guard cloudEnabled else { return }
    Task { await cloud.wake() }
  }

  private var capturePanel: NSPanel?
  func presentCapture() {
    NSApp.activate(ignoringOtherApps:true)
    guard !Privacy.shared.locked else {
      NSApp.windows.first(where:{$0.canBecomeMain})?.makeKeyAndOrderFront(nil)
      return
    }
    if workspace.exchanging {return}
    if let capturePanel {capturePanel.makeKeyAndOrderFront(nil);return}
    let panel=NSPanel(contentRect:NSRect(x:0,y:0,width:510,height:450),styleMask:[.titled,.fullSizeContentView],backing:.buffered,defer:false)
    panel.titleVisibility = .hidden
    panel.titlebarAppearsTransparent = true
    panel.isFloatingPanel=true
    panel.isMovableByWindowBackground=true
    panel.hidesOnDeactivate=false
    panel.collectionBehavior=[.moveToActiveSpace,.fullScreenAuxiliary]
    panel.isReleasedWhenClosed=false
    panel.contentViewController = CaptureComposer(w: workspace, open: { _ in }, close: { [weak self] in
      self?.capturePanel?.close()
      self?.capturePanel=nil
    })
    installHaruTooltips(in: panel)
    capturePanel=panel
    panel.center()
    panel.makeKeyAndOrderFront(nil)
  }

  func quickCapture(_ enabled: Bool) {
    let ok = QuickCapture.shared.configure(enabled) { [weak self] in
      self?.presentCapture()
    }
    if !ok { workspace.error = "Global shortcut unavailable. Check for a conflicting shortcut." }
    UserDefaults.standard.set(enabled && ok, forKey: "GlobalCapture")
  }
  @objc func captureSelection(_ pasteboard:NSPasteboard,userData:String?,error:AutoreleasingUnsafeMutablePointer<NSString?>) {
    guard let text=pasteboard.string(forType:.string),!text.isEmpty,!Privacy.shared.locked else {
      error.pointee="Unlock Haru and select text first."
      return
    }
    do {
      let queue=CaptureQueue(kind:Product.kind,name:"editing")
      _=try queue.save(CaptureDraft(body:text,destination:Product.kind))
      presentCapture()
    } catch let failure {error.pointee=failure.localizedDescription as NSString}
  }

  // Keep native placement, focus and dismissal while styling the popover frame.
  @objc private func stylePopover(_ notification: Notification) {
    guard let popover = notification.object as? NSPopover else { return }
    popover.animates = false
    guard let window = popover.contentViewController?.view.window,
      let content = window.contentView, let frame = content.superview
    else { return }

    // Animate the composited surface once, without moving its hit targets
    // or delaying first responder changes and keyboard navigation.
    frame.wantsLayer = true
    if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let layer = frame.layer {
      let fade = CABasicAnimation(keyPath: "opacity")
      fade.fromValue = 0
      fade.toValue = 1
      fade.duration = 0.10
      let scale = CABasicAnimation(keyPath: "transform.scale")
      scale.fromValue = 0.982
      scale.toValue = 1
      scale.duration = 0.15
      let reveal = CAAnimationGroup()
      reveal.animations = [fade, scale]
      reveal.duration = scale.duration
      reveal.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
      layer.add(reveal, forKey: "haru.menu.open")
    }

    let rect = content.convert(content.safeAreaRect, to: frame)
    guard !rect.isEmpty, rect != frame.bounds else { return }
    guard let layer = frame.layer, layer.mask == nil else { return }
    let mask = CALayer()
    mask.frame = rect
    mask.backgroundColor = HaruColors.canvasInk.cgColor
    mask.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
    layer.mask = mask
    // The system shadow follows the original arrow even after clipping.
    window.hasShadow = false
    let radius: CGFloat = if #available(macOS 26.0, *) { 20 } else { 12 }
    let outline = CALayer()
    outline.frame = rect
    outline.autoresizingMask = mask.autoresizingMask
    outline.cornerRadius = radius
    mask.cornerRadius = radius
    mask.cornerCurve = .continuous
    outline.cornerCurve = .continuous
    outline.borderWidth = 1 / window.backingScaleFactor
    window.effectiveAppearance.performAsCurrentDrawingAppearance {
      outline.borderColor = NSColor.labelColor.withAlphaComponent(0.18).cgColor
    }
    outline.zPosition = 1
    layer.addSublayer(outline)
  }

  private var mainWindow: NSWindowController?
  private var settings: NSWindow?
  private var subscriptions = Set<AnyCancellable>()
  private var captureIcon: NSStatusItem?
  private let statusPanel = NSPopover()
  #if TASKS
    private var focusIcon: NSStatusItem?
    private var clock: AnyCancellable?
  #elseif NOTES
    private var documents = [UUID: NSWindow]()
  #endif
  private let preferences = UserDefaults.standard

  private func makeWindow(_ size: CGSize, title: String, content: NSView) -> NSWindow {
    let window = HaruPointerWindow(contentRect: CGRect(origin: .zero, size: size),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered, defer: false)
    window.title = title
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.titlebarSeparatorStyle = .none
    window.isReleasedWhenClosed = false
    window.contentView = content
    window.delegate = self
    window.center()
    return window
  }

  private func showWorkspace() {
    if mainWindow == nil {
      #if TASKS
        let controller = TaskWindowController(content: taskDesktop(workspace), width: Product.width)
        controller.window?.delegate = self
        mainWindow = controller
      #else
        let window = makeWindow(CGSize(width: Product.width, height: 730),
          title: "Haru " + Product.kind.rawValue, content: Root(w: workspace))
        window.contentMinSize = CGSize(width: 710, height: 530)
        window.setFrameAutosaveName(window.title)
        mainWindow = NSWindowController(window: window)
      #endif
    }
    mainWindow?.showWindow(nil)
  }

  func showSettings() {
    guard !Privacy.shared.locked else { showWorkspace(); return }
    if settings == nil {
      let controller = LibrarySettings(library: workspace, status: syncStatus, sync: { [weak self] in self?.enableOrSync() })
      let window = makeWindow(CGSize(width: 820, height: 520), title: "Settings", content: controller.view)
      window.contentViewController = controller
      window.contentMinSize = CGSize(width: 820, height: 520)
      window.standardWindowButton(.miniaturizeButton)?.isHidden = true
      window.standardWindowButton(.zoomButton)?.isHidden = true
      installHaruTooltips(in: window)
      settings = window
    }
    settings?.makeKeyAndOrderFront(nil)
  }

  #if NOTES
  func showNote(_ id: UUID) {
    if documents[id] == nil {
      let window = makeWindow(CGSize(width: 660, height: 720), title: workspace.item(id)?.name ?? "Note",
        content: NoteWindow(w: workspace, id: id))
      window.contentMinSize = CGSize(width: 480, height: 400)
      window.titleVisibility = .visible
      window.styleMask.remove(.fullSizeContentView)
      documents[id] = window
    }
    documents[id]?.makeKeyAndOrderFront(nil)
  }
  #endif

  func windowWillClose(_ notification: Notification) {
    guard let window = notification.object as? NSWindow else { return }
    if window === mainWindow?.window {
      (window.contentView as? Root)?.savePlaces()
      window.contentView = nil
      mainWindow = nil
    }
    if window === settings { settings = nil }
    #if NOTES
      documents = documents.filter { $0.value !== window }
    #endif
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    showWorkspace()
    return true
  }

  func application(_ application: NSApplication, open urls: [URL]) {
    showWorkspace()
    for url in urls {
      if url.host == "capture", url.scheme == workspace.kind.scheme { workspace.exchanging = true }
      else { workspace.receive(url) }
    }
  }

  func applicationWillResignActive(_ notification: Notification) {
    if !Privacy.shared.authenticating { Privacy.shared.lock() }
  }

  private func didChangeSettings() {
    applyHaruAppearance(preferences.string(forKey: "HaruAppearance") ?? "system")
    let bar = NSStatusBar.system
    if preferences.bool(forKey: "ShowCaptureMenu") {
      if captureIcon == nil {
        let icon = bar.statusItem(withLength: NSStatusItem.squareLength)
        let symbol = Product.kind == .tasks ? "checkmark.circle" : Product.kind == .journal ? "book.closed" : "square.and.pencil"
        icon.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Haru " + Product.kind.rawValue)
        icon.button?.target = self
        icon.button?.action = #selector(captureMenu(_:))
        captureIcon = icon
      }
    } else if let captureIcon {
      bar.removeStatusItem(captureIcon)
      self.captureIcon = nil
    }
  }

  @objc private func captureMenu(_ button: NSStatusBarButton) {
    if statusPanel.isShown { statusPanel.close(); return }
    let menu = DesktopActionMenu { [weak self] in self?.statusPanel.close() }
    menu.add("Capture in Haru " + Product.kind.rawValue, "square.and.pencil") { [weak self] in self?.presentCapture() }
    menu.add("Hide menu bar icon", "menubar.arrow.up.rectangle") { [weak self] in
      self?.preferences.set(false, forKey: "ShowCaptureMenu")
    }
    statusPanel.contentViewController = menu
    _ = menu.view
    statusPanel.contentSize = menu.preferredContentSize
    statusPanel.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
  }

  #if TASKS
  private func refreshFocusIcon() {
    guard workspace.hasActiveFocus else {
      if let focusIcon { NSStatusBar.system.removeStatusItem(focusIcon) }
      focusIcon = nil
      clock = nil
      return
    }
    if focusIcon == nil {
      let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
      item.button?.target = self
      item.button?.action = #selector(focusMenu(_:))
      item.button?.imagePosition = .imageLeading
      item.button?.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
      focusIcon = item
      clock = Timer.publish(every: 1, on: .main, in: .common).autoconnect().sink { [weak self] _ in self?.tick() }
    }
    tick()
  }

  private func tick() {
    guard let button = focusIcon?.button else { return }
    let paused = workspace.focusPausedAt
    let start: Date
    let phases: [FocusPhase]
    if let task = workspace.activeFocusTask, let date = task.focusStart {
      start = date
      phases = (try? FocusPhase.plan(task)) ?? []
    } else if let session = workspace.standaloneFocus {
      start = session.start
      phases = session.phases
    } else { return }
    let now = paused ?? Date()
    let deadline = phases.first { $0.end > now }?.end ?? phases.last?.end
    let seconds = max(0, Int(deadline?.timeIntervalSince(now).rounded(.up) ?? now.timeIntervalSince(start)))
    button.title = String(format: " %02d:%02d", seconds / 60, seconds % 60)
    button.image = NSImage(systemSymbolName: paused == nil ? "timer" : "pause.circle", accessibilityDescription: "Focus")
    button.contentTintColor = Kind.tasks.tint
  }

  @objc private func focusMenu(_ button: NSStatusBarButton) {
    if statusPanel.isShown { statusPanel.close(); return }
    statusPanel.contentViewController = TaskFocusView(w: workspace)
    statusPanel.contentSize = CGSize(width: 320, height: 410)
    statusPanel.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
  }
  #endif

  func applicationDidFinishLaunching(_ notification: Notification) {
    didChangeSettings()
    configureMenus()
    statusPanel.behavior = .transient
    NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
      .receive(on: DispatchQueue.main).sink { [weak self] _ in self?.didChangeSettings() }.store(in: &subscriptions)
    Privacy.shared.$locked.sink { [weak self] locked in
      guard locked, let self else { return }
      self.capturePanel?.close()
      self.capturePanel = nil
      self.settings?.close()
      self.statusPanel.close()
    }.store(in: &subscriptions)
    showWorkspace()
    #if TASKS
      refreshFocusIcon()
      workspace.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
        self?.refreshFocusIcon()
      }.store(in: &subscriptions)
    #endif
    #if GRAPH_PROFILE && TASKS
      GraphAppProfile.shared.start(workspace)
    #endif
    NotificationCenter.default.addObserver(
      self, selector: #selector(stylePopover(_:)), name: NSPopover.willShowNotification, object: nil
    )
    NSApp.servicesProvider = self
    if UserDefaults.standard.bool(forKey: "GlobalCapture") { quickCapture(true) }
    #if TASKS && !HARU_LIVE_TEST
      UNUserNotificationCenter.current().delegate = self
    #endif
    var token: Int32 = 0
    notify_register_dispatch(Kind.tasks.scheme + ".changed", &token, .main) { [weak self] _ in
      DispatchQueue.main.async {
        #if TASKS
          self?.workspace.refreshFromSync()
        #else
          self?.workspace.refresh()
        #endif
      }
    }
    if cloudEnabled {
      NSApp.registerForRemoteNotifications()
      Task { await cloud.start() }
    }
    var ownerToken: Int32 = 0
    notify_register_dispatch(Product.kind.scheme + ".changed", &ownerToken, .main) {
      [weak self] _ in
      DispatchQueue.main.async {
        guard let self, self.cloudEnabled else { return }
        Task { await self.cloud.wake() }
      }
    }
    NSApp.setActivationPolicy(.regular)
    NSApp.activate(ignoringOtherApps: true)
  }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    #if TASKS
      !workspace.hasActiveFocus
    #else
      true
    #endif
  }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    workspace.retry()
    guard workspace.hasDrafts else { return .terminateNow }
    let alert = NSAlert()
    alert.messageText = "Some edits could not be saved."
    alert.addButton(withTitle: "Keep editing")
    alert.addButton(withTitle: "Quit and discard unsaved changes")
    return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
  }
}

#if TASKS && !HARU_LIVE_TEST
  import UserNotifications
  extension Delegate: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
      _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions { [.banner, .list, .sound] }
    nonisolated func userNotificationCenter(
      _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
      guard let value = ReminderResponse(response) else { return }
      await MainActor.run { value.apply(self.workspace) }
    }
  }
#endif

final class DesktopSyncStatus: ObservableObject {
  @Published var busy = false
  @Published var lastSync: Date?
  @Published var problem: String?
}

private final class DesktopCommand: NSMenuItem, NSMenuItemValidation {
  var run: (() -> Void)?
  var available: (() -> Bool)?
  var caption: (() -> String)?
  var checked: (() -> Bool)?
  @objc func performCommand() {
    if validateMenuItem(self) { run?() }
  }
  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    if let caption { title = caption() }
    if let checked { state = checked() ? .on : .off }
    return available?() ?? true
  }
}

private extension NSMenu {
  func branch(_ title: String) -> NSMenu {
    let menu = NSMenu(title: title)
    addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = menu
    return menu
  }

  @discardableResult func command(_ title: String, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command,
    available: (() -> Bool)? = nil, perform: @escaping () -> Void
  ) -> DesktopCommand {
    let item = DesktopCommand(title: title, action: #selector(DesktopCommand.performCommand), keyEquivalent: key)
    item.keyEquivalentModifierMask = modifiers
    item.target = item
    item.available = available
    item.run = perform
    addItem(item)
    return item
  }
}

extension Delegate: NSMenuDelegate {
  private var commandWorkspace: AppModel {
    #if TASKS
      workspace.activePane
    #else
      workspace
    #endif
  }

  private var canRunWorkspaceCommand: Bool {
    guard !Privacy.shared.locked, let window = mainWindow?.window, window.isVisible,
      window.attachedSheet == nil, NSApp.modalWindow == nil, !window.interaction.blocked,
      NSApp.keyWindow?.interaction.blocked != true else { return false }
    return true
  }

  private func configureMenus() {
    let appName = "Haru " + Product.kind.rawValue
    let main = NSMenu()
    let app = main.branch(appName)
    app.addItem(withTitle: "About " + appName, action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
    app.addItem(.separator())
    app.command("Settings…", ",", available: { !Privacy.shared.locked }) { [weak self] in self?.showSettings() }
    app.addItem(.separator())
    NSApp.servicesMenu = app.branch("Services")
    app.addItem(.separator())
    app.addItem(withTitle: "Hide " + appName, action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
    app.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
      .keyEquivalentModifierMask = [.option, .command]
    app.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
    app.addItem(.separator())
    app.addItem(withTitle: "Quit " + appName, action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

    let file = main.branch("File")
    let allowed = { [weak self] in self?.canRunWorkspaceCommand == true }
    let w = workspace
    file.command("New " + Product.kind.singular.capitalized, "n", available: allowed) { [weak self] in self?.commandWorkspace.create() }
    file.command("Sync Now", available: allowed) { [weak self] in self?.enableOrSync() }
      .caption = { [weak self] in self?.cloudEnabled == true ? "Sync Now" : "Enable iCloud Sync…" }
    file.command("Quick capture…", "n", [.command, .shift], available: allowed) { w.exchanging = true }
    file.command("Import and export…", available: allowed) { w.transferring = true }
    if w.kind != .journal { file.command("Browse attachments…", available: allowed) { w.filesVisible = true } }
    let manage = file.branch("Manage")
    manage.command(w.kind.primary.label + "s…", available: allowed) { w.managing = w.kind.primary }
    manage.command(w.kind.tagPluralTitle + "…", available: allowed) { w.managing = .tag }
    manage.command("Templates…", available: allowed) { w.managing = .template }
    #if TASKS
    file.command("History", available: allowed) { w.activePane.browse(.done) }
    file.command("Trash", available: allowed) { w.activePane.browse(.trash) }
    file.addItem(.separator())
    file.command("Start focus", available: { allowed() && w.activePane.canOpenFocus }) { w.activePane.requestFocus() }
      .caption = { w.hasActiveFocus ? "Manage focus session" : "Start focus" }
    file.command("Review…", available: allowed) { w.show(.review) }
    file.addItem(.separator())
    file.command("Manage Projects…", available: allowed) { w.managing = .project }
    file.command("Manage Labels…", available: allowed) { w.managing = .tag }
    file.command("Import & Export…", available: allowed) { w.transferring = true }
    file.command("Import TickTick…", available: allowed) { w.show(.migrate) }
    #elseif JOURNAL
    file.command("New Entry Today", available: allowed) { w.create(today: true) }
    file.command("Trash", available: allowed) { w.browse(.trash) }
    file.command("Lock Journal", available: { allowed() && Privacy.shared.enabled }) { Privacy.shared.lock() }
    #endif
    file.addItem(.separator())
    let defaults = preferences
    file.command("Quick Capture in menu bar", available: allowed) {
      defaults.set(!defaults.bool(forKey: "ShowCaptureMenu"), forKey: "ShowCaptureMenu")
    }.checked = { defaults.bool(forKey: "ShowCaptureMenu") }
    file.command("Global capture (⌃⌥⌘" + String(Product.kind.rawValue.prefix(1)) + ")", available: allowed) { [weak self] in
      self?.quickCapture(!defaults.bool(forKey: "GlobalCapture"))
    }.checked = { defaults.bool(forKey: "GlobalCapture") }
    file.command("Import Haru JSON…", available: allowed) { w.chooseArchive() }
    file.command("Export " + Product.kind.rawValue + "…", "e", [.command, .shift], available: allowed) { w.export() }
    file.addItem(.separator())
    file.command("Library Recovery…", available: allowed) { w.openRecovery() }
      .caption = { w.recoveryCount > 0 ? "Library Recovery (\(w.recoveryCount))…" : "Library Recovery…" }
    file.addItem(.separator())
    file.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")

    let edit = main.branch("Edit")
    let unlocked = { !Privacy.shared.locked }
    edit.command("Undo", "z", available: unlocked) { [weak self] in self?.undo(redo: false) }
    edit.command("Redo", "z", [.command, .shift], available: unlocked) { [weak self] in self?.undo(redo: true) }
    edit.addItem(.separator())
    edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    edit.addItem(withTitle: "Paste and Match Style", action: #selector(NSTextView.pasteAsPlainText(_:)), keyEquivalent: "v")
      .keyEquivalentModifierMask = [.command, .option, .shift]
    edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    edit.addItem(.separator())
    let copying = { allowed() && !HaruClipboard.isEditingTextInput }
    let selected = { [weak self] () -> [Row] in
      guard let pane = self?.commandWorkspace else { return [] }
      if !pane.selection.isEmpty { return pane.items.filter { pane.selection.contains($0.id) } }
      #if TASKS
      return pane.item(pane.selected ?? pane.highlighted).map { [$0] } ?? []
      #else
      return pane.item(pane.selected).map { [$0] } ?? []
      #endif
    }
    #if TASKS
    edit.command("Copy Selected Tasks", available: copying) { w.activePane.copyTasks(selected()) }
    edit.command("Paste as Tasks", "v", [.command, .shift], available: copying) { _ = w.activePane.pasteTasks() }
    edit.command("Duplicate", "d", available: copying) {
      let rows = selected()
      if rows.count == 1, let first = rows.first { w.activePane.duplicate(first) }
      else if !rows.isEmpty { w.activePane.duplicateSelected(rows) }
    }
    #else
    #if NOTES
    edit.command("Copy Selected Notes", available: copying) { w.copyNotes(selected()) }
    edit.command("Paste as Note", "v", [.command, .shift], available: copying) { _ = w.pasteNotes() }
    #else
    edit.command("Copy Selected Entry", available: copying) { w.copyEntries(selected()) }
    edit.command("Copy Entry Privately", available: copying) { w.copyEntries(selected(), privateCopy: true) }
    edit.command("Paste into Timeline", "v", [.command, .shift], available: copying) { _ = w.pasteIntoTimeline() }
    #endif
    edit.command("Duplicate", "d", available: copying) { if let row = w.item(w.selected) { w.duplicate(row) } }
    #endif
    edit.addItem(.separator())
    func add(_ title: String, _ key: String = "", _ flags: NSEvent.ModifierFlags = .command,
      enabled: @escaping (AppModel) -> Bool = { _ in true }, action: @escaping (AppModel) -> Void
    ) -> DesktopCommand {
      edit.command(title, key, flags, available: { [weak self] in
        guard let self else { return false }
        return allowed() && enabled(self.commandWorkspace)
      }) { [weak self] in if let self { action(self.commandWorkspace) } }
    }
    _ = add("Back", "[") { $0.travel(back: true, in: $0.visible) }
    _ = add("Forward", "]") { $0.travel(back: false, in: $0.visible) }
    add("Undo Change", "z", [.command, .option], enabled: { $0.actionName != nil && !$0.hasDrafts }) { $0.reverseChange() }
      .caption = { [weak self] in "Undo " + (self?.commandWorkspace.actionName?.capitalized ?? "Change") }
    add("Redo Change", "z", [.command, .option, .shift], enabled: { $0.redoName != nil && !$0.hasDrafts }) { $0.reverseChange(redo: true) }
      .caption = { [weak self] in "Redo " + (self?.commandWorkspace.redoName?.capitalized ?? "Change") }
    let down = String(UnicodeScalar(NSDownArrowFunctionKey)!)
    let up = String(UnicodeScalar(NSUpArrowFunctionKey)!)
    #if TASKS
    _ = add("Task shortcuts…") { $0.present(.shortcuts) }
    add("Select Tasks") { pane in
      if pane.selecting { pane.endSelection() } else { pane.enterSelectionMode() }
    }.caption = { w.activePane.selecting ? "Done Selecting" : "Select Tasks" }
    _ = add("Next task", down, [.command, .option], enabled: { $0.taskNavigation.canGoNext }) { $0.navigate(1) }
    _ = add("Previous task", up, [.command, .option], enabled: { $0.taskNavigation.canGoPrevious }) { $0.navigate(-1) }
    _ = add("Toggle selected task", "\r", enabled: { !$0.composer.isPresented && $0.paletteMode == nil && !$0.viewSearchActive }) {
      if let row = $0.item($0.selected ?? $0.highlighted) { $0.toggle(row) }
    }
    #else
    _ = add("Next item", down, [.command, .option]) { $0.step(1, in: $0.visible) }
    _ = add("Previous item", up, [.command, .option]) { $0.step(-1, in: $0.visible) }
    #endif
    edit.addItem(.separator())
    _ = add("Commands…", "k") { $0.openPalette(.command) }
    _ = add("Search " + Product.kind.rawValue + "…", "f", [.command, .shift]) { $0.openPalette(.search) }
    _ = add("Find…", "f") { if !HaruSearchRouter.shared.openFind(showReplace: false) { $0.openViewSearch() } }
    _ = add("Find and Replace…", "f", [.command, .option]) { _ in _ = HaruSearchRouter.shared.openFind(showReplace: true) }
    _ = add("Find Next", "g") { _ in _ = HaruSearchRouter.shared.stepMatch(backward: false) }
    _ = add("Find Previous", "g", [.command, .shift]) { _ in _ = HaruSearchRouter.shared.stepMatch(backward: true) }
    _ = add("Use Selection for Find", "e") { _ in _ = HaruSearchRouter.shared.useSelectionForFind() }
    main.addItem(WritingCommands.makeMenuItem())
    let view = main.branch("View")
    #if TASKS
    let visible = { defaults.object(forKey: "TaskSidebarVisible") as? Bool ?? true }
    view.command("Hide Sidebar", "s", [.command, .control], available: allowed) {
      defaults.set(!visible(), forKey: "TaskSidebarVisible")
    }.caption = { visible() ? "Hide Sidebar" : "Show Sidebar" }
    view.command("Show Contextual Sidebar", "i", [.command, .control], available: {
      allowed() && w.canOpenBeside && !w.showsTaskDetail
    }) { w.accessoryVisible.toggle() }.caption = { w.accessoryVisible ? "Hide Contextual Sidebar" : "Show Contextual Sidebar" }
    view.branch("Open View Beside").delegate = self
    view.command("Close Split", available: { allowed() && w.secondPane != nil }) { w.closePane(w.activePane) }
    #elseif NOTES
    view.command("Hide Sidebar", "s", [.command, .control], available: allowed) { w.hiddenIndex.toggle() }
      .caption = { w.hiddenIndex ? "Show Sidebar" : "Hide Sidebar" }
    view.command("Split Editor", available: {
      allowed() && (w.splitID != nil || (w.item(w.selected)?.revision ?? 0) > 0 && w.scope != .trash)
    }) { w.toggleSplit() }.caption = { w.splitID == nil ? "Split Editor" : "Close Split" }
    view.command("Use Full Width", available: { allowed() && w.splitID == nil }) { w.wide.toggle() }
      .caption = { w.wide ? "Use Reading Width" : "Use Full Width" }
    #endif
    view.addItem(withTitle: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
      .keyEquivalentModifierMask = [.control, .command]
    let window = main.branch("Window")
    window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
    window.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
    window.command(appName) { [weak self] in self?.showWorkspace() }
    NSApp.windowsMenu = window
    NSApp.mainMenu = main
  }

  #if TASKS
  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()
    let w = workspace
    guard canRunWorkspaceCommand && w.canOpenBeside else { return }
    for scope in [Scope.inbox, .today, .upcoming, .all, .habits] {
      menu.command(scope.label) { w.openBeside(.collection(scope)) }
    }
    for saved in w.savedViews { menu.command(saved.name) { w.openBeside(.view(.saved(saved.id))) } }
    for list in w.catalog.groups(.project) { menu.command(list.name) { w.openBeside(.collection(.all, group: list.id)) } }
  }
  #endif
  private func undo(redo: Bool) {
    // Keep typing on the active editor’s undo stack, including field editors.
    let window = NSApp.keyWindow
    if let target = window?.firstResponder as? TableHistoryResponder {
      target.performTableHistory(redo: redo)
      return
    }
    let manager = window?.firstResponder?.undoManager ?? window?.undoManager
    let typing = window?.firstResponder is NSTextView
    let library = workspace
    let action = redo ? library.redoName : library.actionName
    if !canRunWorkspaceCommand && !typing { return }
    if !typing && window?.sheetParent == nil && action != nil && !library.hasDrafts {
      library.reverseChange(redo: redo)
    } else if let manager, redo ? manager.canRedo : manager.canUndo {
      if redo { manager.redo() } else { manager.undo() }
    } else if window?.firstResponder is ListTextView && action != nil && !library.hasDrafts {
      workspace.reverseChange(redo: redo)
    }
  }
}

#if TASKS
@MainActor func taskDesktop(_ w: TaskList) -> TaskWindowContent {
  TaskWindowContent(w, chrome: Root(w: w))
}
#endif

final class Root: NSView {
  private let w: AppModel
  private var product: Product?
  private var subscriptions = Set<AnyCancellable>()
  private var lastSelection: UUID?
  private var lastNotifiedHealth: Library<Row>.LibraryHealth = .healthy
  private var resumed = false
  private var scheduled = false
  private let placesKey = "HaruLibraryPlaces.v1"
  private var gate: PrivacyGate?
  private let paletteHost = NativeModalHost()
  private var paletteMode: PaletteMode?
  private weak var paletteOwner: AppModel?
  private var statusIndicator: StatusIndicator?
  private var observingFeedback = false
  #if TASKS
    private weak var observedPane: AppModel?
    private var paneSubscription: AnyCancellable?
  #endif
  private var current: AppModel {
    #if TASKS
      w.activePane
    #else
      w
    #endif
  }
  private var placeKey: String {
    #if TASKS
      w.viewPlaceKey
    #else
      w.viewKey
    #endif
  }

  init(w: AppModel) {
    self.w = w
    lastSelection = w.selected
    super.init(frame: .zero)
    w.objectWillChange.sink { [weak self] _ in self?.schedule() }.store(in: &subscriptions)
    let notifications = NotificationCenter.default
    notifications.publisher(for: NSApplication.didResignActiveNotification).sink { [weak self] _ in
      self?.savePlaces()
    }.store(in: &subscriptions)
    for event in [NSApplication.didBecomeActiveNotification, .NSCalendarDayChanged] {
      notifications.publisher(for: event).sink { [weak self] _ in self?.backup() }.store(in: &subscriptions)
    }
    notifications.publisher(for: OpenCaptureIntent.opened).receive(on: DispatchQueue.main)
      .sink { [weak self] _ in self?.consumeCapture() }.store(in: &subscriptions)
    Timer.publish(every: 10, on: .main, in: .common).autoconnect().sink { [weak self] _ in
      if self?.window != nil, !Privacy.shared.locked { self?.w.refresh() }
    }.store(in: &subscriptions)
    Privacy.shared.$locked.removeDuplicates().sink { [weak self] locked in
      if locked { self?.lock() }
      self?.schedule()
    }.store(in: &subscriptions)
  }
  required init?(coder: NSCoder) { nil }

  override func layout() {
    super.layout()
    positionStatusIndicator()
  }

  override func viewWillMove(toWindow next: NSWindow?) {
    if window != nil && next !== window {
      savePlaces()
      removePalette(animated: false)
    }
    super.viewWillMove(toWindow: next)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard let window else { return }
    w.refresh()
    refresh()
    DispatchQueue.main.async { [weak self, weak window] in
      guard let self, let window, window === self.window else { return }
      installHaruTooltips(in: window)
      installHaruFeedback(self.w.feedback, in: window) { [weak self] in
        guard let w = self?.current else { return 0 }
        return w.selecting && !w.selection.isEmpty ? 68 : 0
      }
      self.consumeCapture()
      self.refresh()
    }
  }

  private func lock() {
    removePalette(animated: false)
    window?.existingSheetPresenter?.dismissAll()
    window?.makeFirstResponder(nil)
    product?.isHidden = true
    statusIndicator?.isHidden = true
    if gate == nil {
      let view = PrivacyGate()
      view.frame = bounds
      view.autoresizingMask = [.width, .height]
      addSubview(view)
      gate = view
    }
  }

  private func consumeCapture() {
    guard !Privacy.shared.locked, UserDefaults.standard.bool(forKey: OpenCaptureIntent.flag) else { return }
    UserDefaults.standard.removeObject(forKey: OpenCaptureIntent.flag)
    w.exchanging = true
  }

  func savePlaces() {
    if resumed, w.ready { UserDefaults.standard.set(w.scenePlaces(placeKey), forKey: placesKey) }
  }

  private func schedule() {
    guard !scheduled else { return }
    scheduled = true
    DispatchQueue.main.async { [weak self] in
      self?.scheduled = false
      self?.refresh()
    }
  }

  private func refresh() {
    guard let window else { return }
    guard !Privacy.shared.locked else { lock(); return }
    if let gate {
      gate.removeFromSuperview()
      self.gate = nil
      consumeCapture()
    }
    if w.ready && !resumed {
      resumed = true
      w.resumePlaces(UserDefaults.standard.data(forKey: placesKey), key: placeKey, rows: w.visible)
      backup()
    }
    if product == nil {
      let product = Product(w: w)
      product.frame = bounds
      product.autoresizingMask = [.width, .height]
      addSubview(product, positioned: .below, relativeTo: nil)
      self.product = product
    }
    product?.isHidden = !w.ready
    if lastSelection != w.selected {
      lastSelection = w.selected
      #if TASKS
        w.refreshAfterSelection()
      #else
        w.refresh()
      #endif
    }
    #if TASKS
      if observedPane !== w.secondPane {
        observedPane = w.secondPane
        paneSubscription = observedPane?.objectWillChange.sink { [weak self] _ in self?.schedule() }
      }
    #endif
    #if TASKS
      // Product observes TaskList changes directly and applies scoped
      // WorkspaceInvalidation masks. Root only owns window-level presentation.
    #else
      product?.refresh()
    #endif
    notifyIfNeeded()
    refreshSheet(window)
    refreshPalette(window)
    updateStatusIndicator()
  }

  private func updateStatusIndicator() {
    guard window != nil else { return }
    let feedback = w.feedback
    if !observingFeedback {
      observingFeedback = true
      withObservationTracking {
        _ = feedback.status
        _ = feedback.synchronizationStatus
      } onChange: { [weak self] in
        DispatchQueue.main.async {
          guard let self else { return }
          self.observingFeedback = false
          self.updateStatusIndicator()
        }
      }
    }
    let indicator = statusIndicator ?? {
      let view = StatusIndicator(status: .idle)
      addSubview(view, positioned: .above, relativeTo: nil)
      statusIndicator = view
      return view
    }()
    if let item = feedback.synchronizationStatus {
      indicator.update(item: item)
    } else {
      indicator.update(status: feedback.status)
    }
    if Privacy.shared.locked { indicator.isHidden = true }
    positionStatusIndicator()
  }

  private func positionStatusIndicator() {
    guard let indicator = statusIndicator, window != nil else { return }
    let fitting = indicator.fittingSize
    let width = max(1, fitting.width)
    let height = max(1, fitting.height > 0 ? fitting.height : 22)
    indicator.frame = CGRect(
      x: max(12, bounds.width - width - 14),
      y: bounds.height - height - 50,
      width: width,
      height: height)
  }

  private func refreshSheet(_ window: NSWindow) {
    var id: String?
    var build: (() -> NSViewController)?
    var clear: (() -> Void)?
    let w = self.w
    if w.showingRecoverySheet {
      id = "recovery"
      build = { LibraryRecoveryView(library: w, initialEntityID: w.recoveryFocusID) }
      clear = { w.showingRecoverySheet = false }
    } else if let kind = w.managing {
      id = "collection.\(kind)"
      build = { CollectionEditor(domain: w.kind, kind: kind, catalog: w.catalog, error: w.error, save: w.saveGroup) }
      clear = { if w.managing == kind { w.managing = nil } }
    } else if w.exchanging {
      id = "capture"
      build = {
        CaptureComposer(w: w, open: { row in w.receive(w.kind.entityURL(row.id)) }, close: { w.exchanging = false })
      }
      clear = { w.exchanging = false }
    } else if w.transferring {
      id = "transfer"
      build = {
        TextExchange(w: w, rows: w.visible.filter { !$0.trashed && (!w.selecting || w.selection.contains($0.id)) },
          open: { row in if let url = URL(string: row.ref.address) { w.receive(url) } })
      }
      clear = { w.transferring = false }
    } else if w.filesVisible {
      id = "attachments"
      build = { AttachmentBrowser(library: w, open: { row in w.receive(w.kind.entityURL(row.id)) }) }
      clear = { w.filesVisible = false }
    } else if let saved = w.editingSearch {
      id = "search." + saved.id
      build = { SearchFilters(library: w, record: saved) }
      clear = { if w.editingSearch?.id == saved.id { w.editingSearch = nil } }
    }
    #if NOTES
    if id == nil, let target = w.openBoardTarget {
      id = "board." + target.id.uuidString
      build = { NoteBoard(w: w, id: target.id) }
      clear = { if w.openBoardTarget?.id == target.id { w.openBoardTarget = nil } }
    }
    if id == nil, let target = w.openGraphTarget {
      id = "graph." + target.uuidString
      build = { GraphSheet(w: w, focus: target, projection: .backlinks) }
      clear = { if w.openGraphTarget == target { w.openGraphTarget = nil } }
    }
    #endif
    let presenter = window.sheetPresenter
    if presenter.presented != nil, presenter.presentedKey?.hasPrefix("root.") == true {
      presenter.dismiss(ifKeyNotEqualTo: id.map { "root.\($0)" })
      return
    }
    guard let build, let id, !presenter.isPresenting else { return }
    let controller = build()
    presenter.present(controller, key: "root.\(id)") { [weak self] in
      clear?()
      self?.schedule()
    }
  }

  private func refreshPalette(_ window: NSWindow) {
    let pane = current
    if paletteOwner !== pane || paletteMode != pane.paletteMode { removePalette(animated: true) }
    guard !paletteHost.isPresented, let mode = pane.paletteMode else { return }
    let close: () -> Void = { [weak pane] in pane?.paletteMode = nil }
    #if TASKS
      let commands = TasksCommandProvider(w: pane)
      let search = TasksSearchProvider(w: pane)
    #elseif NOTES
      let commands = NotesCommandProvider(w: pane)
      let search = NotesSearchProvider(w: pane)
    #else
      let commands = JournalCommandProvider(w: pane)
      let search = JournalSearchProvider(w: pane)
    #endif
    let controller = PaletteView(mode: mode, commandProvider: commands, searchProvider: search, close: close)
    paletteMode = mode
    paletteOwner = pane
    paletteHost.present(
      controller,
      in: window,
      configuration: mode == .command ? .commandPalette : .searchPalette,
      onEscape: close,
      onOutsideClick: close)
  }

  private func removePalette(animated: Bool = true) {
    guard paletteHost.isPresented || paletteOwner != nil || paletteMode != nil else { return }
    paletteMode = nil
    paletteOwner = nil
    paletteHost.dismiss(animated: animated)
  }

  private func backup() {
    guard NSApp.isActive, w.ready, !w.recoveryOnly, !w.restoredCopy, !w.hasDrafts else { return }
    w.backups.automatic()
  }
  private func notifyIfNeeded() {
    let library = w
    guard library.ready else { return }
    let health = library.libraryHealth
    guard health != lastNotifiedHealth else { return }
    lastNotifiedHealth = health
    switch health {
    case .healthy:
      break
    case .isolatedItems(let count):
      let noun = count == 1 ? "document needs" : "documents need"
      library.feedback.warning(
        "\(count) \(noun) attention",
        description: "The rest of your library is available. Review in Settings → Data → Library Recovery.",
        action: FeedbackAction(id: "recovery.review", title: "Review…") { [weak library] in
          library?.openRecovery()
        },
        lifetime: .undoable,
        dedupeKey: "recovery.isolated.\(count)"
      )
    case .readOnlyUpgrade:
      library.feedback.warning(
        "Library is temporarily read-only",
        description: "Haru couldn’t complete the library update. Review recovery options to continue.",
        action: FeedbackAction(id: "recovery.review", title: "Review…") { [weak library] in
          library?.openRecovery()
        },
        lifetime: .persistent,
        dedupeKey: "recovery.readonly"
      )
    case .restoredCopy:
      library.feedback.info(
        "Viewing restored local backup",
        description: "Your original library is unchanged. Switch back in Library Recovery.",
        action: FeedbackAction(id: "recovery.review", title: "Options…") { [weak library] in
          library?.openRecovery()
        },
        dedupeKey: "recovery.restored"
      )
    }
  }
}

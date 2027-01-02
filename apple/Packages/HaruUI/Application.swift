import SwiftUI

#if TASKS
  private struct FocusMenuScene: Scene {
    @ObservedObject var w: TaskList
    let appearance: String

    var body: some Scene {
      MenuBarExtra(isInserted: .constant(w.hasActiveFocus)) {
        PrivacyGate {
          TaskFocusView(w: w).frame(width: 320, height: 410)
            .haruDomainTheme(.tasks).haruTheme(appearance).haruTooltipHost()
        }
      } label: {
        FocusLabel(w: w)
      }
      .menuBarExtraStyle(.window)
    }
  }
#endif

@MainActor final class Delegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
  let syncStatus = DesktopSyncStatus()
  @MainActor let workspace = AppModel()
  private lazy var cloud = CloudSync(domain: Product.kind) { [weak self] problem in
    guard let self else { return }
    if let problem {
      self.syncStatus.problem = problem
      self.workspace.error = "iCloud: " + problem
    } else {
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
    Task {
      defer { syncStatus.busy = false }
      if await cloud.syncNow() {
        syncStatus.lastSync = Date()
        if !(await cloud.hasQuarantine) { syncStatus.problem = nil }
      }
      if await cloud.isBound { UserDefaults.standard.set(true, forKey: "HaruCloudSync") }
    }
  }

  func applicationDidBecomeActive(_ notification: Notification) {
    #if TASKS
      workspace.refresh()
    #endif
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
    panel.contentView=NSHostingView(rootView:CaptureComposer(w:workspace,open:{_ in},close:{[weak self] in
      self?.capturePanel?.close()
      self?.capturePanel=nil
    }).haruTooltipHost())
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

  // SwiftUI and the editor both present NSPopovers. Keep AppKit's placement,
  // focus and dismissal, clipping only the chrome outside the content area.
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

    // SwiftUI extends into the arrow region. Plain AppKit content is already inset.
    let rect = content.convert(content.safeAreaRect, to: frame)
    guard !rect.isEmpty, rect != frame.bounds else { return }
    guard let layer = frame.layer, layer.mask == nil else { return }
    let mask = CALayer()
    mask.frame = rect
    mask.backgroundColor = NSColor(HaruColors.canvasInk).cgColor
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

  #if TASKS
    private var mainWindow: TaskWindowController?
    private func showTasks() {
      if mainWindow == nil {
        let controller = TaskWindowController(content: taskDesktop(workspace), width: Product.width)
        mainWindow = controller
        controller.window?.delegate = self
      }
      mainWindow?.showWindow(nil)
    }

    func windowWillClose(_ notification: Notification) {
      guard let window = notification.object as? TaskWindow, window === mainWindow?.window else { return }
      // Detach native rows and SwiftUI anchors even if a focus session keeps
      // the process alive. Reopening builds a fresh desktop for the same model.
      window.contentView = nil
      mainWindow = nil
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
      showTasks()
      return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
      showTasks()
      for url in urls {
        if url.host == "capture", url.scheme == workspace.kind.scheme { workspace.exchanging = true }
        else { workspace.receive(url) }
      }
    }
  #endif

  private lazy var formatMenu = WritingCommands.makeMenuItem()

  func applicationWillUpdate(_ notification: Notification) {
    // Scene changes can replace the main menu while the app is running.
    guard let menu = NSApp.mainMenu, formatMenu.menu !== menu else { return }
    formatMenu.menu?.removeItem(formatMenu)
    let index = menu.indexOfItem(withTitle: "Edit")
    menu.insertItem(formatMenu, at: index < 0 ? menu.numberOfItems : index + 1)
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    applyHaruAppearance(UserDefaults.standard.string(forKey: "HaruAppearance") ?? "system")
    #if TASKS
      showTasks()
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

#if HARU_APP_GROUPS && !HARU_LIVE_TEST
  @main enum SignedHaru {
    @MainActor static func main() {
      if !LibraryCheck.handleCommand() { Application.main() }
    }
  }
#endif

#if !HARU_LIVE_TEST && !HARU_APP_GROUPS && !HARU_BENCH
  @main
#endif
struct Application: App {
  @StateObject private var commands = WorkspaceCommandAvailability()
  @AppStorage("HaruAppearance") private var appearance = "system"
  @AppStorage("HaruCloudSync") private var cloudEnabled = false
  @AppStorage("ShowCaptureMenu") private var showCaptureMenu = false
  @AppStorage("GlobalCapture") private var globalCapture = false
  @ObservedObject private var privacy = Privacy.shared
  @NSApplicationDelegateAdaptor(Delegate.self) var delegate
  private var canRunWorkspaceCommand: Bool {
    #if TASKS
      delegate.workspace.taskWindow?.window?.interaction.blocked == false
    #else
      commands.enabled
    #endif
  }
  private var commandWorkspace: AppModel {
    #if TASKS
      delegate.workspace.activePane
    #else
      delegate.workspace
    #endif
  }
  private var settingsScene: some Scene {
    Settings {
      PrivacyGate {
        LibrarySettings(library: delegate.workspace) {
          DesktopSyncRow(status: delegate.syncStatus, enabled: cloudEnabled, action: { delegate.enableOrSync(confirmed: true) })
        }
      }
      .frame(width: 820)
      .frame(minHeight: 520, idealHeight: 520, maxHeight: .infinity)
      .background(SettingsWindowChrome())
      .ignoresSafeArea(.container, edges: .top)
      .haruTheme(appearance)
      .haruTooltipHost()
    }
  }
  @SceneBuilder private var primaryScene: some Scene {
    #if TASKS
      settingsScene
    #else
    Window("Haru " + Product.kind.rawValue, id: "main") {
      PrivacyGate { Root(w: delegate.workspace) }.haruTheme(appearance)
    }.windowStyle(.hiddenTitleBar).defaultSize(width: Product.width, height: 730)
    #endif
  }
  var body: some Scene {
    primaryScene.commands {
      WorkspaceCommands(availability: commands) { commandsEnabled in
        CommandGroup(replacing: .newItem) {
          if !privacy.locked && commandsEnabled {
            Button("New " + Product.kind.singular.capitalized) {
              #if TASKS
                guard canRunWorkspaceCommand else { return }
                delegate.workspace.activePane.create()
              #else
                delegate.workspace.create()
              #endif
            }
              .keyboardShortcut("n")
            Button(delegate.cloudEnabled ? "Sync Now" : "Enable iCloud Sync…") {
              delegate.enableOrSync()
            }
            LibraryActions(library: delegate.workspace)
            #if TASKS
              Button("History", systemImage: "checkmark.circle") { delegate.workspace.activePane.browse(.done) }
              Button("Trash", systemImage: "trash") { delegate.workspace.activePane.browse(.trash) }
              Divider()
              TaskFocusCommand(w: delegate.workspace)
              Button("Review…", systemImage: "chart.bar") { delegate.workspace.show(.review) }
              Divider()
              Button("Manage Projects…", systemImage: "folder") { delegate.workspace.managing = .project }
              Button("Manage Labels…", systemImage: "number") { delegate.workspace.managing = .tag }
              Button("Import & Export…", systemImage: "arrow.up.arrow.down") {
                delegate.workspace.transferring = true
              }
              Button("Import TickTick…", systemImage: "tray.and.arrow.down") {
                delegate.workspace.show(.migrate)
              }
              Divider()
            #endif
            #if JOURNAL
              Button("New Entry Today") { delegate.workspace.create(today: true) }
              Button("Trash", systemImage: "trash") { delegate.workspace.browse(.trash) }
              if privacy.enabled { Button("Lock Journal", systemImage: "lock") { privacy.lock() } }
            #endif
            Toggle("Quick Capture in menu bar",isOn:$showCaptureMenu)
            Toggle(
              "Global capture (⌃⌥⌘" + String(Product.kind.rawValue.prefix(1)) + ")",
              isOn: Binding(get: { globalCapture }, set: { delegate.quickCapture($0) }))
            Button("Import Haru JSON…") { delegate.workspace.chooseArchive() }
            Button("Export " + Product.kind.rawValue + "…") { delegate.workspace.export() }
              .keyboardShortcut("e", modifiers: [.command, .shift])
            Divider()
            Button(
              delegate.workspace.recoveryCount > 0
                ? "Library Recovery (\(delegate.workspace.recoveryCount))…"
                : "Library Recovery…"
            ) {
              delegate.workspace.openRecovery()
            }
          }
        }
        #if TASKS
          CommandGroup(after: .sidebar) {
            if !privacy.locked && commandsEnabled { TaskWorkspaceCommands(w: delegate.workspace) }
          }
        #endif
        #if NOTES
          CommandGroup(after: .sidebar) {
            if commandsEnabled { NoteViewCommands(w: delegate.workspace) }
          }
        #endif
        CommandGroup(replacing: .undoRedo) {
          if !privacy.locked {
            Button("Undo") { undo(redo: false) }.keyboardShortcut("z")
            Button("Redo") { undo(redo: true) }.keyboardShortcut(
              "z", modifiers: [.command, .shift])
          }
        }
        ClipboardCommands(workspace: delegate.workspace, locked: privacy.locked || !commandsEnabled)
        CommandGroup(after: .textEditing) {
          if !privacy.locked && commandsEnabled {
            Button("Back") { commandWorkspace.travel(back: true, in: commandWorkspace.visible) }
              .keyboardShortcut("[")
            Button("Forward") {
              commandWorkspace.travel(back: false, in: commandWorkspace.visible)
            }
            .keyboardShortcut("]")
            ChangeCommands(library: commandWorkspace)
            #if !TASKS
              Button("Next item") { commandWorkspace.step(1, in: commandWorkspace.visible) }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option])
              Button("Previous item") {
                commandWorkspace.step(-1, in: commandWorkspace.visible)
              }
              .keyboardShortcut(.upArrow, modifiers: [.command, .option])
            #endif
            #if TASKS
              Button("Task shortcuts…") { commandWorkspace.present(.shortcuts) }
              Button(commandWorkspace.selecting ? "Done Selecting" : "Select Tasks") {
                if commandWorkspace.selecting {
                  commandWorkspace.endSelection()
                } else {
                  commandWorkspace.enterSelectionMode()
                }
              }
              Button("Next task") { commandWorkspace.navigate(1) }.keyboardShortcut(
                .downArrow, modifiers: [.command, .option])
                .disabled(!commandWorkspace.taskNavigation.canGoNext)
              Button("Previous task") { commandWorkspace.navigate(-1) }.keyboardShortcut(
                .upArrow, modifiers: [.command, .option])
                .disabled(!commandWorkspace.taskNavigation.canGoPrevious)
              Button("Toggle selected task") {
                guard !commandWorkspace.composer.isPresented,
                  commandWorkspace.paletteMode == nil
                else { return }
                guard !commandWorkspace.viewSearchActive else { return }
                if let row = commandWorkspace.item(commandWorkspace.selected ?? commandWorkspace.highlighted) {
                  commandWorkspace.toggle(row)
                }
              }.keyboardShortcut(.return, modifiers: .command)
            #endif
            Divider()
            Button("Commands…") {
              guard canRunWorkspaceCommand else { return }
              commandWorkspace.openPalette(.command)
            }
              .keyboardShortcut("k")
            Button("Search " + Product.kind.rawValue + "…") {
              guard canRunWorkspaceCommand else { return }
              commandWorkspace.openPalette(.search)
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])
            Button("Find…") {
              if !HaruSearchRouter.shared.openFind(showReplace: false) {
                commandWorkspace.openViewSearch()
              }
            }
            .keyboardShortcut("f")
            Button("Find and Replace…") {
              _ = HaruSearchRouter.shared.openFind(showReplace: true)
            }
            .keyboardShortcut("f", modifiers: [.command, .option])
            Button("Find Next") {
              _ = HaruSearchRouter.shared.stepMatch(backward: false)
            }
            .keyboardShortcut("g")
            Button("Find Previous") {
              _ = HaruSearchRouter.shared.stepMatch(backward: true)
            }
            .keyboardShortcut("g", modifiers: [.command, .shift])
            Button("Use Selection for Find") {
              _ = HaruSearchRouter.shared.useSelectionForFind()
            }
            .keyboardShortcut("e")
          }
        }
      }
    }
    #if TASKS
      FocusMenuScene(w: delegate.workspace, appearance: appearance)
    #endif
    MenuBarExtra("Haru " + Product.kind.rawValue, systemImage:Product.kind == .tasks ? "checkmark.circle" : Product.kind == .journal ? "book.closed" : "square.and.pencil", isInserted:$showCaptureMenu) {
      CaptureMenuActions(showCaptureMenu: $showCaptureMenu) { delegate.presentCapture() }
        .haruDomainTheme(Product.kind)
        .haruTheme(appearance)
        .haruTooltipHost()
    }
    .menuBarExtraStyle(.window)
    #if !TASKS
      settingsScene
    #endif
    #if NOTES
      WindowGroup("Note", for: UUID.self) { id in
        NoteWindow(w: delegate.workspace, id: id.wrappedValue).haruTheme(appearance)
          .haruTooltipHost()
      }.defaultSize(width: 660, height: 720)
    #endif
  }
  private func undo(redo: Bool) {
    // Keep typing on the active editor’s undo stack, including field editors.
    let window = NSApp.keyWindow
    if let target = window?.firstResponder as? TableHistoryResponder {
      target.performTableHistory(redo: redo)
      return
    }
    let manager = window?.firstResponder?.undoManager ?? window?.undoManager
    let typing = window?.firstResponder is NSTextView
    let library = delegate.workspace
    let action = redo ? library.redoName : library.actionName
    if !canRunWorkspaceCommand && !typing { return }
    if !typing && window?.sheetParent == nil && action != nil && !library.hasDrafts {
      library.reverseChange(redo: redo)
    } else if let manager, redo ? manager.canRedo : manager.canUndo {
      if redo { manager.redo() } else { manager.undo() }
    } else if window?.firstResponder is ListTextView && action != nil && !library.hasDrafts {
      delegate.workspace.reverseChange(redo: redo)
    }
  }
}

#if TASKS
private struct TaskChrome: View {
  let w: TaskList
  @AppStorage("HaruAppearance") private var appearance = "system"
  var body: some View {
    PrivacyGate { Root(w: w) }
      .coordinateSpace(name: "taskWorkspace")
      .ignoresSafeArea(.container, edges: .top)
      .haruTheme(appearance)
  }
}

@MainActor func taskDesktop(_ w: TaskList) -> TaskWindowContent {
  let chrome = NSHostingView(rootView: TaskChrome(w: w))
  chrome.sizingOptions = []
  return TaskWindowContent(w, chrome: chrome)
}
#endif

struct Root: View {
  @ObservedObject var w: AppModel
  private var paletteWorkspace: AppModel {
    #if TASKS
    w.activePane
    #else
    w
    #endif
  }
  var body: some View {
    Product(w: w)
      .modifier(LibraryPlaces(w: w))
      .disabled(!w.ready)
      .frame(minWidth: 710, minHeight: 530)
      #if !TASKS
      .background(Paper().ignoresSafeArea())
      #endif
      .tint(w.kind.tint)
      .environment(w.feedback)
      .haruFeedbackHost(w.feedback, bottomOffset: (w.selecting && !w.selection.isEmpty) ? 68 : 0)
      .haruTooltipHost()
      .dailyBackups(w)
      .sheet(item: $w.managing) { kind in
        CollectionEditor(domain: w.kind, kind: kind, catalog: w.catalog, error: w.error, save: w.saveGroup).haruTooltipHost()
      }
      .captureShortcuts(w)
    .sheet(isPresented: $w.exchanging) {
        CaptureComposer(w: w) { row in
          w.receive(w.kind.entityURL(row.id))
        }.haruTooltipHost()
      }
      .sheet(isPresented: $w.transferring) {
        TextExchange(
          w: w, 
          rows: w.visible.filter { !$0.trashed && (!w.selecting || w.selection.contains($0.id)) }
        ) { row in
          if let url = URL(string: row.ref.address) { w.receive(url) }
        }.haruTooltipHost()
      }
      .sheet(isPresented: $w.filesVisible) {
        AttachmentBrowser(library: w) { row in
          w.receive(w.kind.entityURL(row.id))
        }.haruTooltipHost()
      }
      .sheet(item: $w.editingSearch) { saved in
        SearchFilters(library: w, record: saved).haruTooltipHost()
      }
      .onOpenURL { url in if url.host == "capture", url.scheme == w.kind.scheme { w.exchanging = true } else { w.receive(url) } }
      .onAppear { w.refresh() }
      .onChange(of: w.selected) {
        #if TASKS
          w.refreshAfterSelection()
        #else
          w.refresh()
        #endif
      }
      .onReceive(
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
      ) { _ in w.refresh() }
      .onReceive(Timer.publish(every: 10, on: .main, in: .common).autoconnect()) { _ in w.refresh()
      }
      #if TASKS
        .taskComposerHost(w.activePane)
      #endif
      .paletteHost(
        mode: Binding(get: { paletteWorkspace.paletteMode }, set: { paletteWorkspace.paletteMode = $0 }),
        commandProvider: {
          #if NOTES
            NotesCommandProvider(w: w)
          #elseif TASKS
            TasksCommandProvider(w: w.activePane)
          #else
            JournalCommandProvider(w: w)
          #endif
        },
        searchProvider: {
          #if NOTES
            NotesSearchProvider(w: w)
          #elseif TASKS
            TasksSearchProvider(w: w.activePane)
          #else
            JournalSearchProvider(w: w)
          #endif
        }
      )
  }
}

struct ItemActions: View {
  @ObservedObject var w: AppModel
  let row: Row
  var body: some View {
    if row.trashed {
      HaruButton("Restore") { w.trash(row) }
    } else {
      #if !JOURNAL
        Button {
          w.update(row.id) { $0.pinned.toggle() }
        } label: {
          Image(systemName: row.pinned ? "pin.fill" : "pin")
        }.haruTooltip(row.pinned ? "Unpin" : "Pin to top").accessibilityLabel(row.pinned ? "Unpin" : "Pin")
      #endif
      Button {
        w.trash(row)
      } label: {
        Image(systemName: "trash")
      }.haruTooltip(String(localized: "Move to Trash")).accessibilityLabel("Move " + row.name + " to Trash")
    }
  }
}

struct Organize: View {
  @ObservedObject var w: AppModel
  let row: Row
  var body: some View {
    OrganizationMenu(
      kind: w.kind, catalog: w.catalog,
      collection: Binding(get: { w.item(row.id)?.collectionID }, set: { w.assign(row, to: $0) }),
      tags: Binding(get: { w.item(row.id)?.tagIDs }, set: { w.setTags($0, for: row.id) }), managing: $w.managing
    )
    .disabled(row.trashed)
  }
}

private struct ClipboardCommands: Commands {
  let workspace: AppModel
  let locked: Bool

  var body: some Commands {
    CommandGroup(after: .pasteboard) {
      if !locked {
        Button("Paste and Match Style") {
          NSApp.sendAction(#selector(NSTextView.pasteAsPlainText(_:)), to: nil, from: nil)
        }
        .keyboardShortcut("v", modifiers: [.option, .shift, .command])
        Divider()
        #if TASKS
          Button("Copy Selected Tasks") {
            guard !HaruClipboard.isEditingTextInput else { return }
            let rows = workspace.selection.isEmpty
              ? (workspace.item(workspace.selected ?? workspace.highlighted).map { [$0] } ?? [])
              : workspace.items.filter { workspace.selection.contains($0.id) }
            workspace.copyTasks(rows)
          }
          Button("Paste as Tasks") {
            guard !HaruClipboard.isEditingTextInput else { return }
            _ = workspace.pasteTasks()
          }
          .keyboardShortcut("v", modifiers: [.command, .shift])
          Button("Duplicate") {
            guard !HaruClipboard.isEditingTextInput else { return }
            let rows = workspace.selection.isEmpty
              ? (workspace.item(workspace.selected ?? workspace.highlighted).map { [$0] } ?? [])
              : workspace.items.filter { workspace.selection.contains($0.id) }
            if rows.count == 1, let first = rows.first {
              workspace.duplicate(first)
            } else if !rows.isEmpty {
              workspace.duplicateSelected(rows)
            }
          }
          .keyboardShortcut("d", modifiers: .command)
        #elseif NOTES
          Button("Copy Selected Notes") {
            guard !HaruClipboard.isEditingTextInput else { return }
            let rows = workspace.selection.isEmpty
              ? (workspace.item(workspace.selected).map { [$0] } ?? [])
              : workspace.items.filter { workspace.selection.contains($0.id) }
            workspace.copyNotes(rows)
          }
          Button("Paste as Note") {
            guard !HaruClipboard.isEditingTextInput else { return }
            _ = workspace.pasteNotes()
          }
          .keyboardShortcut("v", modifiers: [.command, .shift])
          Button("Duplicate") {
            guard !HaruClipboard.isEditingTextInput else { return }
            if let row = workspace.item(workspace.selected) {
              workspace.duplicate(row)
            }
          }
          .keyboardShortcut("d", modifiers: .command)
        #elseif JOURNAL
          Button("Copy Selected Entry") {
            guard !HaruClipboard.isEditingTextInput else { return }
            let rows = workspace.selection.isEmpty
              ? (workspace.item(workspace.selected).map { [$0] } ?? [])
              : workspace.items.filter { workspace.selection.contains($0.id) }
            workspace.copyEntries(rows)
          }
          Button("Copy Entry Privately") {
            guard !HaruClipboard.isEditingTextInput else { return }
            let rows = workspace.selection.isEmpty
              ? (workspace.item(workspace.selected).map { [$0] } ?? [])
              : workspace.items.filter { workspace.selection.contains($0.id) }
            workspace.copyEntries(rows, privateCopy: true)
          }
          Button("Paste into Timeline") {
            guard !HaruClipboard.isEditingTextInput else { return }
            _ = workspace.pasteIntoTimeline()
          }
          .keyboardShortcut("v", modifiers: [.command, .shift])
          Button("Duplicate") {
            guard !HaruClipboard.isEditingTextInput else { return }
            if let row = workspace.item(workspace.selected) {
              workspace.duplicate(row)
            }
          }
          .keyboardShortcut("d", modifiers: .command)
        #endif
      }
    }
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

private struct DesktopSyncRow: View {
  @ObservedObject var status: DesktopSyncStatus
  let enabled: Bool
  let action: () -> Void

  @SwiftUI.State private var confirm = false

  var body: some View {
    SyncStatusRow(enabled: enabled, available: CloudSync.provisioned(Product.kind),
                  busy: status.busy, lastSync: status.lastSync, problem: status.problem) {
      if enabled { action() } else { confirm = true }
    }
    .haruConfirmation(
      "Enable iCloud sync for Haru \(Product.kind.rawValue)?", isPresented: $confirm,
      message: "This library, including Trash, will sync with the current iCloud account. The other Haru apps have their own settings.",
      confirm: "Enable Sync", action: action)
  }
}

private struct CaptureMenuActions: View {
  @Binding var showCaptureMenu: Bool
  let capture: () -> Void
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    HaruActionList(close: { dismiss() }) {
      Button("Capture in Haru " + Product.kind.rawValue, systemImage: "square.and.pencil", action: capture)
      Button("Hide menu bar icon", systemImage: "menubar.arrow.up.rectangle") {
        showCaptureMenu = false
      }
    }
  }
}

/// SwiftUI's Settings scene keeps its system title even with hiddenTitleBar.
private struct SettingsWindowChrome: NSViewRepresentable {
  final class Anchor: NSView {
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      DispatchQueue.main.async { [weak self] in
        guard let window = self?.window else { return }
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.styleMask.insert(.fullSizeContentView)
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
      }
    }
  }

  func makeNSView(context: Context) -> Anchor { Anchor() }
  func updateNSView(_ view: Anchor, context: Context) {}
}

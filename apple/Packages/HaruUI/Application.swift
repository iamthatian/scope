import SwiftUI

@MainActor final class Delegate: NSObject, NSApplicationDelegate {
  @MainActor let workspace = AppModel()
  private lazy var cloud = CloudSync(domain: Product.kind) { [weak self] problem in
    guard let self else { return }
    if let problem {
      self.workspace.error = "iCloud: " + problem
    } else {
      self.workspace.reload()
      self.workspace.refresh()
    }
  }

  var cloudEnabled: Bool {
    CloudSync.provisioned(Product.kind) && UserDefaults.standard.bool(forKey: "HaruCloudSync")
  }

  func enableOrSync() {
    guard CloudSync.provisioned(Product.kind) else {
      workspace.error =
        "Local build. This app needs an Apple signing profile with its iCloud container."
      return
    }
    if !cloudEnabled {
      let alert = NSAlert()
      alert.messageText = "Enable iCloud sync for Haru " + Product.kind.rawValue + "?"
      alert.informativeText =
        "This library, including Trash, will sync with the current iCloud account. The other Haru apps have their own settings."
      alert.addButton(withTitle: "Enable Sync")
      alert.addButton(withTitle: "Cancel")
      guard alert.runModal() == .alertFirstButtonReturn else { return }

    }
    NSApp.registerForRemoteNotifications()
    Task {
      await cloud.start()
      guard await cloud.isBound else { return }
      UserDefaults.standard.set(true, forKey: "HaruCloudSync")
      await cloud.syncNow()
    }
  }

  func applicationDidBecomeActive(_ notification: Notification) {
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
    }))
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

  func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.servicesProvider = self
    if UserDefaults.standard.bool(forKey: "GlobalCapture") { quickCapture(true) }
    #if TASKS && !HARU_LIVE_TEST
      UNUserNotificationCenter.current().delegate = self
    #endif
    var token: Int32 = 0
    notify_register_dispatch(Kind.tasks.scheme + ".changed", &token, .main) { [weak self] _ in
      DispatchQueue.main.async { self?.workspace.refresh() }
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
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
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

#if !HARU_LIVE_TEST && !HARU_APP_GROUPS && !HARU_BENCH
  @main
#endif
struct Application: App {
  @AppStorage("HaruAppearance") private var appearance = "system"
  @AppStorage("HaruCloudSync") private var cloudEnabled = false
  @AppStorage("ShowCaptureMenu") private var showCaptureMenu = false
  @AppStorage("GlobalCapture") private var globalCapture = false
  @ObservedObject private var privacy = Privacy.shared
  @NSApplicationDelegateAdaptor(Delegate.self) var delegate
  var body: some Scene {
    Window("Haru " + Product.kind.rawValue, id: "main") {
      PrivacyGate { Root(w: delegate.workspace) }.haruTheme(appearance)
    }.windowStyle(.hiddenTitleBar).defaultSize(width: Product.width, height: 730)
      .commands {
        CommandGroup(replacing: .newItem) {
          if !privacy.locked {
            Button("New " + Product.kind.singular.capitalized) { delegate.workspace.create() }
              .keyboardShortcut("n")
            Button(delegate.cloudEnabled ? "Sync Now" : "Enable iCloud Sync…") {
              delegate.enableOrSync()
            }
            LibraryActions(library: delegate.workspace)
            #if JOURNAL
              Button("New Entry Today") { delegate.workspace.create(today: true) }
              if privacy.enabled { Button("Lock Journal", systemImage: "lock") { privacy.lock() } }
            #endif
            Toggle("Quick Capture in menu bar",isOn:$showCaptureMenu)
            Toggle(
              "Global capture (⌃⌥⌘" + String(Product.kind.rawValue.prefix(1)) + ")",
              isOn: Binding(get: { globalCapture }, set: { delegate.quickCapture($0) }))
            Button("Import Haru JSON…") { delegate.workspace.chooseArchive() }
            Button("Export " + Product.kind.rawValue + "…") { delegate.workspace.export() }
              .keyboardShortcut("e", modifiers: [.command, .shift])
          }
        }
        #if NOTES
          CommandGroup(after: .sidebar) {
            NoteViewCommands(w: delegate.workspace)
          }
        #endif
        CommandGroup(replacing: .undoRedo) {
          if !privacy.locked {
            Button("Undo") { undo(redo: false) }.keyboardShortcut("z")
            Button("Redo") { undo(redo: true) }.keyboardShortcut(
              "z", modifiers: [.command, .shift])
          }
        }
        CommandGroup(after: .textEditing) {
          if !privacy.locked {
            Button("Back") { delegate.workspace.travel(back: true, in: delegate.workspace.visible) }
              .keyboardShortcut("[")
            Button("Forward") {
              delegate.workspace.travel(back: false, in: delegate.workspace.visible)
            }
            .keyboardShortcut("]")
            ChangeCommands(library: delegate.workspace)
            #if !TASKS
              Button("Next item") { delegate.workspace.step(1, in: delegate.workspace.visible) }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option])
              Button("Previous item") {
                delegate.workspace.step(-1, in: delegate.workspace.visible)
              }
              .keyboardShortcut(.upArrow, modifiers: [.command, .option])
            #endif
            #if TASKS
              Button("Task commands…"){delegate.workspace.present(.commands)}.keyboardShortcut("k")
            Button("Task shortcuts…"){delegate.workspace.present(.shortcuts)}
            Button("Next task") { delegate.workspace.navigate(1) }.keyboardShortcut(
                .downArrow, modifiers: [.command, .option])
              Button("Previous task") { delegate.workspace.navigate(-1) }.keyboardShortcut(
                .upArrow, modifiers: [.command, .option])
              Button("Toggle selected task") {
                if let row = delegate.workspace.item(delegate.workspace.selected) {
                  delegate.workspace.toggle(row)
                }
              }.keyboardShortcut(.return, modifiers: .command)
            #endif
            Button("Find and Replace in Text…") {
              guard let editor = NSApp.keyWindow?.firstResponder as? ListTextView else { return }
              editor.showReplace()
            }.keyboardShortcut("f", modifiers: [.command, .option])
            Button("Search " + Product.kind.rawValue) { delegate.workspace.searchRequest += 1 }
              .keyboardShortcut("f")
          }
        }
      }
    MenuBarExtra("Haru " + Product.kind.rawValue, systemImage:Product.kind == .tasks ? "checkmark.circle" : Product.kind == .journal ? "book.closed" : "square.and.pencil", isInserted:$showCaptureMenu) {
      Button("Capture in Haru " + Product.kind.rawValue) {delegate.presentCapture()}
      Button("Hide menu bar icon") {showCaptureMenu=false}
    }
    Settings {
      PrivacyGate {
        LibrarySettings(library: delegate.workspace) {
          VStack(alignment: .leading, spacing: 8) {
            Button(cloudEnabled ? "Sync now" : "Enable iCloud sync…") { delegate.enableOrSync() }
            if cloudEnabled {
              Text("This library stays linked to the Apple Account it first synced with. If you change Apple Accounts, sync pauses. Switch back to the original account and choose Sync now to resume.")
                .font(.caption)
                .foregroundStyle(.secondary)
            } else {
              Text("Each Haru app syncs its own library with the Apple Account currently signed in on this device.")
                .font(.caption)
                .foregroundStyle(.secondary)
            }
          }
        }
      }.frame(width: 480, height: 540).haruTheme(appearance)
    }
    #if NOTES
      WindowGroup("Note", for: UUID.self) { id in
        NoteWindow(w: delegate.workspace, id: id.wrappedValue).haruTheme(appearance)
      }.defaultSize(width: 660, height: 720)
    #endif
  }
  private func undo(redo: Bool) {
    // Keep typing on the active editor’s undo stack, including field editors.
    let window = NSApp.keyWindow
    let manager = window?.firstResponder?.undoManager ?? window?.undoManager
    let typing = window?.firstResponder is NSTextView
    let library = delegate.workspace
    let action = redo ? library.redoName : library.actionName
    if !typing && window?.sheetParent == nil && action != nil && !library.hasDrafts {
      library.reverseChange(redo: redo)
    } else if let manager, redo ? manager.canRedo : manager.canUndo {
      if redo { manager.redo() } else { manager.undo() }
    } else if window?.firstResponder is ListTextView && action != nil && !library.hasDrafts {
      delegate.workspace.reverseChange(redo: redo)
    }
  }
}

struct Root: View {
  @ObservedObject var w: AppModel
  var body: some View {
    VStack(spacing: 0) {
      if let error = w.error {
        HStack {
          Text(error).foregroundStyle(.red)
          if w.hasDrafts {
            Button("Retry") { w.retry() }
          } else if w.ready {
            Button("Dismiss") { w.error = nil }
          }
        }.padding()
      }
      Product(w: w).disabled(!w.ready)
    }.frame(minWidth: 710, minHeight: 530)
      .background(Paper().ignoresSafeArea())
      .tint(w.kind.tint)
      .dailyBackups(w)
      .sheet(item: $w.managing) { kind in
        CollectionEditor(kind: kind, catalog: w.catalog, error: w.error, save: w.saveGroup)
      }
      .captureShortcuts(w)
    .sheet(isPresented: $w.exchanging) {
        CaptureComposer(w: w) { row in
          if let url = URL(
            string: w.kind.scheme + "://" + w.kind.singular + "/" + row.id.uuidString)
          {
            w.receive(url)
          }
        }
      }
      .sheet(isPresented: $w.transferring) {
        TextExchange(
          w: w, 
          rows: w.visible.filter { !$0.trashed && (!w.selecting || w.selection.contains($0.id)) }
        ) { row in
          if let url = URL(string: row.ref.address) { w.receive(url) }
        }
      }
      .sheet(isPresented: $w.filesVisible) {
        AttachmentBrowser(library: w) { row in
          if let url = URL(
            string: w.kind.scheme + "://" + w.kind.singular + "/" + row.id.uuidString)
          {
            w.receive(url)
          }
        }
      }
      .sheet(item: $w.editingSearch) { saved in
        SearchFilters(library: w, record: saved)
      }
      .onOpenURL { url in if url.host == "capture", url.scheme == w.kind.scheme { w.exchanging = true } else { w.receive(url) } }
      .onAppear { w.refresh() }
      .onChange(of: w.selected) { w.refresh() }
      .onReceive(
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
      ) { _ in w.refresh() }
      .onReceive(Timer.publish(every: 10, on: .main, in: .common).autoconnect()) { _ in w.refresh()
      }
  }
}

struct Search: View {
  @ObservedObject var w: AppModel
  @FocusState private var focus: Bool
  var body: some View {
    HStack {
      Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 0) {
      TextField("Search " + w.kind.rawValue.lowercased(), text: $w.searchText).textFieldStyle(.plain)
        .focused($focus)
        .foregroundStyle(.primary)
      if focus { SearchSuggestions(library: w) }
      }
      Menu {
        SearchActions(w: w)
        Divider()
        Picker("Tag", selection: $w.tagFilter) {
          Text("All tags").tag(nil as String?)
          ForEach(w.catalog.groups(.tag)) { group in
            Text(w.catalog.label(group.id)).tag(Optional(group.id))
          }
        }
      } label: {
        Image(
          systemName: w.filter.advanced || w.tagFilter != nil
            ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
      }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("Search filters").help(
          w.tagFilter.map { w.catalog.label($0) } ?? "Search filters")
      if w.filter != SearchFilter() {
        Button {
          w.filter = SearchFilter()
        } label: {
          Image(systemName: "xmark.circle.fill")
        }.buttonStyle(.plain).accessibilityLabel("Clear search and filters")
      }
    }.padding(8).background(.quaternary.opacity(0.48), in: .rect(cornerRadius: 9))
      .onChange(of: w.searchRequest, initial: true) { if w.searchRequest > 0 { focus = true } }
      .onChange(of: focus) { w.searchActive = focus }
      .onChange(of: w.visitNumber) { focus = w.searchActive }
      .onChange(of: w.filter) {
        if let page = w.blankPage, w.selected == page.id, w.query.isEmpty,
          !w.filter.advanced, w.matchesTag(page)
        {
          return
        }
        if !w.visible.contains(where: { $0.id == w.selected }) {
          w.selected = w.kind == .tasks ? nil : w.visible.first?.id
        }
      }
  }
}
struct ItemActions: View {
  @ObservedObject var w: AppModel
  let row: Row
  var body: some View {
    if row.trashed {
      Button("Restore") { w.trash(row) }
    } else {
      #if !JOURNAL
        Button {
          w.binding(row, \.pinned).wrappedValue.toggle()
        } label: {
          Image(systemName: row.pinned ? "pin.fill" : "pin")
        }.help(row.pinned ? "Unpin" : "Pin to top").accessibilityLabel(row.pinned ? "Unpin" : "Pin")
      #endif
      Button {
        w.trash(row)
      } label: {
        Image(systemName: "trash")
      }.help("Move to Trash").accessibilityLabel("Move " + row.name + " to Trash")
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
      tags: w.tags(for: row), managing: $w.managing
    )
    .disabled(row.trashed)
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

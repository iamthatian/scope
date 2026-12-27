import SwiftUI

struct LibrarySettings<Record: Entity, Sync: View>: View {
  @ObservedObject var library: Library<Record>
  @ViewBuilder let sync: () -> Sync
  @AppStorage("HaruAppearance") private var appearance = "system"
  @AppStorage("HaruArtwork") private var artwork = true
  @AppStorage("HaruEditorScale") private var scale = 1.0
  @AppStorage("HaruShowSyntax") private var syntax = false
  private func refreshContext() {
    #if JOURNAL
      (library as? Diary)?.refreshTasks(force: true)
    #endif
  }
  var body: some View {
    Form {
      Section("Appearance") {
        Picker("Theme", selection: $appearance) {
          Text("System").tag("system")
          Text("Light").tag("light")
          Text("Dark").tag("dark")
        }
        Toggle("Show illustrations", isOn: $artwork)
      }
      Section("Editing") {
        Picker("Writing size", selection: $scale) {
          Text("Standard").tag(1.0)
          Text("Large").tag(1.15)
          Text("Extra large").tag(1.35)
        }
        Toggle("Always show Markdown markers", isOn: $syntax)
        #if JOURNAL
          Toggle("Show completed tasks for the day", isOn: $library.dailyContext)
            .onChange(of: library.dailyContext) {
              library.previews = []
              refreshContext()
            }
        #endif
      }
      Section("iCloud") { sync(); SyncSecurityControls(kind: library.kind) }
      #if JOURNAL
        JournalLockSettings()
      #endif
      ProtectionControls(library:library)
      BackupControls(state: library.backups, library: library)
    }.formStyle(.grouped)
  }
}

struct LibraryActions<Record: Entity>: View {
  @ObservedObject var library: Library<Record>
  var body: some View {
    Button("Quick capture…", systemImage: "square.and.pencil") { library.exchanging = true }
      .keyboardShortcut("n", modifiers: [.command, .shift])
    Button("Import and export…", systemImage: "arrow.up.arrow.down") { library.transferring = true }
    Button("Browse attachments…", systemImage: "paperclip") { library.filesVisible = true }
    Menu("Manage") {
      Button(library.kind.primary.label + "s…") { library.managing = library.kind.primary }
      if library.kind == .tasks { Button("Areas…") { library.managing = .area } }
      Button("Tags…") { library.managing = .tag }
      Button("Templates…") { library.managing = .template }
    }
  }
}

extension View {
  func haruTheme(_ appearance: String) -> some View {
    preferredColorScheme(appearance == "dark" ? .dark : appearance == "light" ? .light : nil)
  }
}

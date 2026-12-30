import SwiftUI

struct LibrarySettings<Record: Entity, Sync: View>: View {
  @ObservedObject var library: Library<Record>
  @ViewBuilder let sync: () -> Sync
  @AppStorage(Storage.autoCompleteParentKey) private var autoCompleteParent = false
  @AppStorage("HaruAppearance") private var appearance = "system"
  @AppStorage("HaruEditorScale") private var scale = 1.0
  @AppStorage("HaruTrashRetentionDays") private var trashRetentionDays = 0
  #if JOURNAL
    @AppStorage(MapProviderAdapter.preferenceKey) private var preferredMapProvider =
      ExternalMapProvider.appleMaps.rawValue
  #endif
  #if os(macOS)
    @SwiftUI.State private var selected = Category.general
  #else
    @SwiftUI.State private var selected: Category?
  #endif

  private enum Category: CaseIterable {
    case general, tags, data
    #if JOURNAL
      case privacy
    #endif

    var icon: String {
      switch self {
      case .general: "gearshape"
      case .tags: "tag"
      case .data: "icloud"
      #if JOURNAL
        case .privacy: "lock"
      #endif
      }
    }
  }

  private func title(_ page: Category) -> String {
    switch page {
    case .general: String(localized: "General")
    case .tags: library.kind.tagPluralTitle
    case .data: String(localized: "Sync & Data")
    #if JOURNAL
      case .privacy: String(localized: "Privacy")
    #endif
    }
  }

  var body: some View {
    Group {
      #if os(macOS)
        HStack(spacing: 0) {
          VStack(spacing: 3) {
            Text("Settings")
              .font(.system(size: 17, weight: .semibold))
              .accessibilityAddTraits(.isHeader)
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(.leading, HaruMetrics.inputHorizontalPadding)
              .padding(.bottom, 10)
            ForEach(Category.allCases, id: \.self) { page in
              HaruSidebarButton(
                kind: library.kind, title: title(page), icon: page.icon, selected: selected == page
              ) {
                selected = page
              }
            }
            Spacer()
          }
          .padding(.horizontal, 10).padding(.top, 38)
          .frame(width: 192)
          .background(Paper(sidebar: true))
          HaruColors.borderSubtle.frame(width: 1)
          destination(selected).id(selected)
        }
      #else
        ScrollView {
          VStack(spacing: HaruMetrics.inputVerticalPadding) {
            ForEach(Category.allCases, id: \.self) { page in
              HaruButton.navigation(verbatim: title(page), icon: page.icon) { selected = page }
            }
          }.padding()
        }
        .background(Paper())
        .navigationDestination(item: $selected) { page in destination(page) }
      #endif
    }
    .haruTooltipHost()
    .haruPresentationScope()
    .haruDomainTheme(library.kind)
    .tint(library.kind.tint)
  }

  @ViewBuilder private func destination(_ page: Category) -> some View {
    SettingsPage(title: title(page)) {
      switch page {
      case .general: generalSections
      case .tags: TagSettingsView(library: library)
      case .data: DataSettings(library: library, sync: sync)
      #if JOURNAL
        case .privacy: JournalLockSettings()
      #endif
      }
    }
  }

  @ViewBuilder private var generalSections: some View {
    VStack(alignment: .leading, spacing: HaruMetrics.Settings.rowSpacing) {
      SettingsRow(title: "Theme") {
        HaruSegmentedControl(
          segments: [
            .init("system", title: "System", systemImage: "circle.lefthalf.filled"),
            .init("light", title: "Light", systemImage: "sun.max"),
            .init("dark", title: "Dark", systemImage: "moon"),
          ], selection: $appearance
        )
        .accessibilityElement(children: .contain).accessibilityLabel("Theme")
      }
      HaruDivider()
      SettingsRow(title: "Text size") {
        HaruSegmentedControl(
          segments: [
            .init(1.0, title: "Default"), .init(1.15, title: "Large"),
            .init(1.35, title: "Extra large"),
          ], selection: $scale
        )
        .accessibilityElement(children: .contain).accessibilityLabel("Text size")
      }
      if library.kind == .tasks {
        HaruDivider()
        VStack(alignment: .leading, spacing: HaruMetrics.Settings.sectionContentSpacing) {
          HaruSwitch(title: "Auto-complete parent", isOn: $autoCompleteParent)
          Text("Complete the parent task when you finish its last subtask.")
            .font(HaruTypography.supporting)
            .foregroundStyle(HaruColors.textSecondary)
        }
      }
      HaruDivider()
      VStack(alignment: .leading, spacing: HaruMetrics.Settings.sectionContentSpacing) {
        SettingsRow(title: "Automatically empty Trash") {
          HaruSelect(
            label: "Automatically empty Trash",
            selection: trashRetentionDays,
            options: [
              HaruSelectionOption(id: 0, title: "Never"),
              HaruSelectionOption(id: 30, title: "After 30 days"),
              HaruSelectionOption(id: 60, title: "After 60 days"),
              HaruSelectionOption(id: 90, title: "After 90 days"),
            ],
            variant: .form,
            scale: .regular,
            popoverID: "settings-trash-retention"
          ) { trashRetentionDays = $0 }
        }
        Text(
          trashRetentionDays == 0
            ? "Deleted items are kept indefinitely."
            : "Items in Trash are permanently deleted after \(trashRetentionDays) days."
        )
        .font(HaruTypography.supporting)
        .foregroundStyle(HaruColors.textSecondary)
      }
    }
    .padding(.vertical, HaruMetrics.Settings.cardPadding)
    .background {
      RoundedRectangle(cornerRadius: HaruMetrics.popoverCornerRadius)
        .fill(HaruColors.surfaceInput)
        .padding(.horizontal, -HaruMetrics.Settings.cardPadding)
    }
    #if JOURNAL
      SettingsSection(title: "Maps") {
        SettingsRow(title: "Preferred external maps app") {
          HaruSelect(
            label: "Preferred external maps app",
            selection: preferredMapProvider,
            options: ExternalMapProvider.allCases.map { provider in
              HaruSelectionOption(
                id: provider.rawValue, title: provider.displayName, systemImage: "map")
            },
            variant: .form,
            scale: .regular,
            popoverID: "settings-maps-app"
          ) { preferredMapProvider = $0 }
        }
        Text(
          "Choose which maps app opens when viewing an entry location externally (including Naver Map and KakaoMap in Korea)."
        )
        .font(HaruTypography.supporting)
        .foregroundStyle(HaruColors.textSecondary)
      }
    #endif
  }

}

struct LibraryActions<Record: Entity>: View {
  @ObservedObject var library: Library<Record>
  var body: some View {
    HaruButton("Quick capture…", systemImage: "square.and.pencil") { library.exchanging = true }
      .keyboardShortcut("n", modifiers: [.command, .shift])
    HaruButton("Import and export…", systemImage: "arrow.up.arrow.down") {
      library.transferring = true
    }
    if library.kind != .journal {
      HaruButton("Browse attachments…", systemImage: "paperclip") { library.filesVisible = true }
    }
    #if os(macOS)
      Menu("Manage") { managementActions }
    #else
      HaruActionGroup("Manage") { managementActions }
    #endif
  }

  @ViewBuilder private var managementActions: some View {
    HaruButton(verbatim: library.kind.primary.label + "s…") {
      library.managing = library.kind.primary
    }
    HaruButton(verbatim: library.kind.tagPluralTitle + "…") { library.managing = .tag }
    HaruButton("Templates…") { library.managing = .template }
  }
}

#if os(macOS)
  @MainActor func applyHaruAppearance(_ value: String) {
    let next: NSAppearance? = switch value {
    case "dark": NSAppearance(named: .darkAqua)
    case "light": NSAppearance(named: .aqua)
    default: nil
    }
    if NSApp.appearance?.name != next?.name {
      NSApp.appearance = next
    }
  }
#endif

extension View {
  func haruTheme(_ appearance: String) -> some View {
    #if os(macOS)
      onAppear { applyHaruAppearance(appearance) }
        .onChange(of: appearance) { _, next in applyHaruAppearance(next) }
        .haruKeyboardFocus()
    #else
      preferredColorScheme(appearance == "dark" ? .dark : appearance == "light" ? .light : nil)
    #endif
  }
}

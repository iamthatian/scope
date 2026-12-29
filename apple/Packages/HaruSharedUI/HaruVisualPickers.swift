import SwiftUI

// MARK: - HaruColorSwatch & HaruColorPicker

/// Semantic palette color entry stored by stable string identifier rather than SwiftUI `Color`.
struct HaruColorSwatch: Identifiable, Hashable {
  let id: String
  let title: String
  let color: Color

  static let defaultPalette: [HaruColorSwatch] = [
    "gray", "red", "orange", "yellow", "green", "mint", "teal", "blue", "indigo", "purple", "pink",
  ].compactMap { id in
    guard let color = HaruColors.namedColor(id) else { return nil }
    return HaruColorSwatch(id: id, title: id.capitalized, color: color)
  }

  static func resolve(_ id: String?, in palette: [HaruColorSwatch] = defaultPalette) -> HaruColorSwatch? {
    guard let id else { return nil }
    return palette.first { $0.id == id }
  }
}

/// Curated palette selector with optional native `ColorPicker` escape hatch.
struct HaruColorPicker: View {
  let label: String
  let selectedID: String?
  var palette: [HaruColorSwatch] = HaruColorSwatch.defaultPalette
  var placeholder: String = "Default"
  var variant: HaruInputVariant = .inline
  var scale: HaruControlScale = .compact
  var allowCustomColor: Bool = false
  var popoverID: String? = nil
  var onClear: (() -> Void)? = nil
  let onSelect: (String) -> Void
  var onSelectCustomColor: ((Color) -> Void)? = nil

  @SwiftUI.State private var isPresented = false
  @SwiftUI.State private var customColor: Color = .accentColor
  @SwiftUI.State private var fallbackID = UUID().uuidString

  private var selectedSwatch: HaruColorSwatch? {
    HaruColorSwatch.resolve(selectedID, in: palette)
  }

  var body: some View {
    Button {
      isPresented.toggle()
    } label: {
      HaruSelectionTrigger(
        accessibilityTitle: label,
        valueTitle: selectedSwatch?.title ?? placeholder,
        isPlaceholder: selectedSwatch == nil,
        dotColor: selectedSwatch?.color ?? HaruColors.textTertiary,
        variant: variant,
        scale: scale,
        isActive: isPresented
      )
    }
    .buttonStyle(.plain)
    .haruTooltip(label, description: selectedSwatch?.title)
    .haruAnchoredPopover(
      id: popoverID ?? fallbackID,
      isPresented: $isPresented
    ) {
      VStack(alignment: .leading, spacing: 10) {
        let cols = Array(repeating: GridItem(.fixed(28), spacing: 8), count: 6)
        LazyVGrid(columns: cols, spacing: 8) {
          ForEach(palette) { swatch in
            let selected = swatch.id == selectedID
            Button {
              onSelect(swatch.id)
              isPresented = false
            } label: {
              ZStack {
                Circle()
                  .fill(swatch.color)
                  .frame(width: 22, height: 22)
                if selected {
                  Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(HaruColors.onPrimaryAction)
                }
              }
              .frame(width: 28, height: 28)
              .overlay {
                if selected {
                  Circle()
                    .strokeBorder(swatch.color.opacity(0.6), lineWidth: 2)
                }
              }
            }
            .buttonStyle(.plain)
            .haruTooltip(swatch.title)
            .accessibilityLabel(swatch.title)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
          }
        }

        if allowCustomColor {
          Divider().overlay(HaruColors.borderSubtle)
          ColorPicker("Custom color…", selection: $customColor, supportsOpacity: false)
            .font(HaruTypography.compactControl)
            .onChange(of: customColor) { _, newColor in
              onSelectCustomColor?(newColor)
            }
        }

        if let onClear, selectedID != nil {
          Divider().overlay(HaruColors.borderSubtle)
          HaruButton("Reset color") {
            onClear()
            isPresented = false
          }
          .buttonStyle(.haru(.ghost, scale: .compact))
        }
      }
      .padding(HaruMetrics.popoverPadding + 6)
      .frame(width: 232)
    }
  }
}

// MARK: - HaruIconRegistry & HaruIconPicker

/// Curated semantic icon entry mapped to an SF Symbol on Apple platforms.
struct HaruIconOption: Identifiable, Hashable, Sendable {
  let id: String
  let title: String
  let systemImage: String
  let category: String
  let keywords: [String]
}

/// Curated icon registry (never enumerates private system symbol libraries).
enum HaruIconRegistry {
  static let all: [HaruIconOption] = [
    // Work & Planning
    .init(id: "folder", title: "Folder", systemImage: "folder", category: "Work", keywords: ["project", "group"]),
    .init(id: "tray", title: "Inbox", systemImage: "tray", category: "Work", keywords: ["capture", "tasks"]),
    .init(id: "checklist", title: "Checklist", systemImage: "checklist", category: "Work", keywords: ["todo", "list"]),
    .init(id: "hammer", title: "Build", systemImage: "hammer", category: "Work", keywords: ["dev", "engineering", "tools"]),
    .init(id: "terminal", title: "Code", systemImage: "terminal", category: "Work", keywords: ["programming", "cli"]),
    .init(id: "sparkles", title: "Ideas", systemImage: "sparkles", category: "Work", keywords: ["design", "creative"]),
    .init(id: "flag", title: "Milestone", systemImage: "flag", category: "Work", keywords: ["goal", "priority"]),
    .init(id: "calendar", title: "Schedule", systemImage: "calendar", category: "Work", keywords: ["date", "plan"]),
    // Knowledge & Writing
    .init(id: "book", title: "Book", systemImage: "book.closed", category: "Notes", keywords: ["journal", "reading", "notebook"]),
    .init(id: "doc", title: "Document", systemImage: "doc.text", category: "Notes", keywords: ["note", "writing", "page"]),
    .init(id: "bookmark", title: "Bookmark", systemImage: "bookmark", category: "Notes", keywords: ["save", "reference"]),
    .init(id: "lightbulb", title: "Insight", systemImage: "lightbulb", category: "Notes", keywords: ["idea", "research"]),
    // Life & Personal
    .init(id: "house", title: "Home", systemImage: "house", category: "Personal", keywords: ["housekeeping", "family"]),
    .init(id: "heart", title: "Health", systemImage: "heart", category: "Personal", keywords: ["wellness", "fitness"]),
    .init(id: "leaf", title: "Nature", systemImage: "leaf", category: "Personal", keywords: ["calm", "walk", "garden"]),
    .init(id: "airplane", title: "Travel", systemImage: "airplane", category: "Personal", keywords: ["trip", "flight"]),
    .init(id: "camera", title: "Photography", systemImage: "camera", category: "Personal", keywords: ["film", "photos"]),
    .init(id: "music", title: "Music", systemImage: "music.note", category: "Personal", keywords: ["audio", "songs"]),
  ]

  static func resolve(_ id: String?) -> HaruIconOption? {
    guard let id else { return nil }
    return all.first { $0.id == id || $0.systemImage == id }
  }

  static func search(_ query: String, in icons: [HaruIconOption] = all) -> [HaruIconOption] {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return icons }
    return icons.filter { icon in
      icon.title.localizedStandardContains(trimmed)
        || icon.category.localizedStandardContains(trimmed)
        || icon.keywords.contains { $0.localizedStandardContains(trimmed) }
    }
  }
}

/// Searchable icon grid picker with optional recents and remove action.
struct HaruIconPicker: View {
  let label: String
  let selectedID: String?
  var icons: [HaruIconOption] = HaruIconRegistry.all
  var recentIDs: [String] = []
  var placeholder: String = "Choose icon"
  var variant: HaruInputVariant = .inline
  var scale: HaruControlScale = .compact
  var popoverID: String? = nil
  var onRemove: (() -> Void)? = nil
  let onSelect: (String) -> Void

  @SwiftUI.State private var isPresented = false
  @SwiftUI.State private var query = ""
  @SwiftUI.State private var fallbackID = UUID().uuidString
  @Environment(\.haruAccent) private var accent

  private var selectedIcon: HaruIconOption? {
    HaruIconRegistry.resolve(selectedID)
  }

  private var filteredIcons: [HaruIconOption] {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty && !recentIDs.isEmpty {
      let recentSet = Set(recentIDs)
      let recents = recentIDs.compactMap { id in icons.first(where: { $0.id == id }) }
      let rest = icons.filter { !recentSet.contains($0.id) }
      return recents + rest
    }
    return HaruIconRegistry.search(trimmed, in: icons)
  }

  var body: some View {
    Button {
      query = ""
      isPresented.toggle()
    } label: {
      HaruSelectionTrigger(
        accessibilityTitle: label,
        valueTitle: selectedIcon?.title ?? placeholder,
        isPlaceholder: selectedIcon == nil,
        systemImage: selectedIcon?.systemImage ?? "app.dashed",
        iconColor: selectedIcon == nil ? HaruColors.textTertiary : accent,
        variant: variant,
        scale: scale,
        isActive: isPresented
      )
    }
    .buttonStyle(.plain)
    .haruTooltip(label, description: selectedIcon?.title)
    .haruAnchoredPopover(
      id: popoverID ?? fallbackID,
      isPresented: $isPresented
    ) {
      VStack(alignment: .leading, spacing: 8) {
        HaruSearchField(
          text: $query,
          placeholder: "Search icons…",
          variant: .subtle,
          scale: .compact,
          autoFocus: true,
          onEscape: { isPresented = false }
        )

        if filteredIcons.isEmpty {
          Text("No matching icons")
            .font(HaruTypography.supporting)
            .foregroundStyle(HaruColors.textTertiary)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 14)
        } else {
          ScrollView {
            let cols = Array(repeating: GridItem(.flexible(), spacing: 6), count: 6)
            LazyVGrid(columns: cols, spacing: 6) {
              ForEach(filteredIcons) { icon in
                let selected = icon.id == selectedID || icon.systemImage == selectedID
                Button {
                  onSelect(icon.id)
                  isPresented = false
                } label: {
                  Image(systemName: icon.systemImage)
                    .font(.system(size: HaruMetrics.iconSize + 2, weight: .medium))
                    .foregroundStyle(selected ? accent : HaruColors.textPrimary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 32)
                    .background(
                      selected ? accent.opacity(0.14) : HaruColors.surfaceInput,
                      in: RoundedRectangle(cornerRadius: HaruMetrics.cornerRadius, style: .continuous)
                    )
                }
                .buttonStyle(.plain)
                .haruTooltip(icon.title)
                .accessibilityLabel(icon.title)
                .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
              }
            }
          }
          .frame(maxHeight: 200)
          .fixedSize(horizontal: false, vertical: true)
        }

        if let onRemove, selectedID != nil {
          Divider().overlay(HaruColors.borderSubtle)
          HaruButton("Remove icon") {
            onRemove()
            isPresented = false
          }
          .buttonStyle(.haru(.ghost, scale: .compact))
        }
      }
      .padding(HaruMetrics.popoverPadding + 4)
      .frame(width: 264)
    }
  }
}

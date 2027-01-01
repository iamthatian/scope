import SwiftUI

enum TagColor: String, CaseIterable, Identifiable {
  case red, coral, terracotta, orange, peach, gold
  case yellow, olive, lime, sage, green, forest
  case mint, teal, cyan, sky, blue, indigo
  case lavender, purple, mauve, pink, brown, gray

  static let quick: [Self] = [.gray, .red, .orange, .yellow, .green, .teal, .blue, .purple, .pink]

  var id: String { rawValue }
  var paletteColor: HaruPaletteColor {
    HaruPaletteColor(rawValue: rawValue) ?? .gray
  }
  var label: String { paletteColor.localizedName }
  var swiftUIColor: Color { paletteColor.color }
  var subtleBackground: Color { paletteColor.subtleBackground }

  static func resolved(_ name: String?) -> Color? {
    guard let name, !name.isEmpty else { return nil }
    return HaruPaletteColor(rawValue: name.lowercased())?.color
  }
}

enum LabelAppearance {
  static func opacity(dark: Bool, active: Bool = false) -> CGFloat {
    (dark ? 0.22 : 0.16) + (active ? 0.08 : 0)
  }

  // Darken bright palette colors on light paper and lift them on dark paper.
  static func ink(_ color: Color, dark: Bool, contrast: Bool) -> Color {
    if contrast { return .primary }
    var environment = EnvironmentValues()
    environment.colorScheme = dark ? .dark : .light
    let rgb = color.resolve(in: environment)
    let lightness = 0.2126 * rgb.red + 0.7152 * rgb.green + 0.0722 * rgb.blue
    let scale = dark ? min(1, 0.28 / max(0.001, 1 - lightness)) : min(1, 0.37 / max(0.001, lightness))
    func channel(_ value: Float) -> Double {
      Double(dark ? 1 - (1 - value) * scale : value * scale)
    }
    return Color(.sRGB, red: channel(rgb.red), green: channel(rgb.green), blue: channel(rgb.blue))
  }
}

struct TagDot: View {
  let color: String?
  var size: CGFloat = 6
  var body: some View {
    if let resolved = TagColor.resolved(color) {
      Circle()
        .fill(resolved)
        .frame(width: size, height: size)
    }
  }
}

struct TagCapsule: View {
  let name: String
  var color: String? = nil
  var active: Bool = false
  var tint: Color = .accentColor

  @Environment(\.colorScheme) private var scheme
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    let base = TagColor.resolved(color) ?? (active ? tint : Color.secondary)
    let dark = scheme == .dark
    Text(name)
      .font(.system(size: 11.5, weight: active ? .medium : .regular))
      .lineLimit(1)
      .foregroundStyle(LabelAppearance.ink(base, dark: dark, contrast: contrast == .increased))
      .padding(.horizontal, 6).padding(.vertical, 2)
      .background(base.opacity(LabelAppearance.opacity(dark: dark, active: active)), in: .rect(cornerRadius: 5))
  }
}

#if TASKS
struct TaskLabelManagement: View {
  @ObservedObject var library: TaskList
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      SettingsPage(title: String(localized: "Labels")) {
        TagSettingsView(library: library)
      }
      #if os(iOS)
      .navigationTitle("Labels")
      #endif
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }
        }
      }
    }
    #if os(macOS)
    .frame(width: 530, height: 500)
    #endif
    .haruTooltipHost()
  }
}

struct TagPickerPopover: View {
  @ObservedObject var library: TaskList
  private let selection: () -> Set<String>
  let onToggle: (CollectionRecord) -> Bool
  @SwiftUI.State private var search = ""
  @SwiftUI.State private var highlighted: String?
  @SwiftUI.State private var creating: String?
  @SwiftUI.State private var failure: String?
  @SwiftUI.State private var managing = false

  init(library: TaskList, selectedIDs: Set<String>, onToggle: @escaping (CollectionRecord) -> Bool) {
    self.library = library
    self.selection = { selectedIDs }
    self.onToggle = onToggle
  }

  init(library: TaskList, rows: [Todo]) {
    self.library = library
    self.selection = {
      let current = rows.compactMap { library.item($0.id) }
      return current.dropFirst().reduce(Set(current.first?.tagIDs ?? [])) {
        $0.intersection($1.tagIDs ?? [])
      }
    }
    self.onToggle = { tag in
      let targets = rows.compactMap { library.item($0.id) }
      guard !targets.isEmpty else { return false }
      let applied = targets.allSatisfy { $0.tagIDs?.contains(tag.id) == true }
      return library.organize(targets, applied ? "untag" : "tag", name: tag.id)
    }
  }

  private var trimmed: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

  private func assign(_ name: String, _ color: TagColor) {
    let request = LabelCreationRequest(name: name, colorID: color.rawValue)
    guard let tag = library.createTag(request), selection().contains(tag.id) || onToggle(tag) else {
      failure = library.error ?? String(localized: "Couldn’t assign this label.")
      return
    }
    creating = nil
    failure = nil
    search = ""
  }

  var body: some View {
    VStack(alignment: .leading, spacing: HaruMetrics.Menu.searchGap) {
      if let creating {
        Button {
          self.creating = nil
          failure = nil
        } label: {
          Label("Create “\(creating)”", systemImage: "chevron.left").lineLimit(1)
        }
        .buttonStyle(.haru(.ghost, scale: .compact, expand: true))
        .keyboardShortcut(.cancelAction)
        Text("Choose color").font(HaruTypography.sectionCaption).foregroundStyle(.secondary)
          .padding(.horizontal, HaruMetrics.Menu.rowInset)
        ForEach(TagColor.quick) { color in
          HaruSelectionRow(
            option: HaruSelectionOption(id: color.id, title: color.label, color: color.swiftUIColor),
            isSelected: false, isHighlighted: highlighted == color.id,
            onSelect: { assign(creating, color) },
            onHoverChanged: { hovering in highlighted = hovering ? color.id : nil })
        }
      } else {
        let catalog = library.catalog
        let selectedIDs = selection()
        let matches = catalog.labels().filter {
          trimmed.isEmpty || $0.name.localizedCaseInsensitiveContains(trimmed)
            || catalog.label($0.id).localizedCaseInsensitiveContains(trimmed)
        }
        let exact = matches.first { $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame }
        let canCreate = !trimmed.isEmpty && exact == nil
        PopoverField(text: $search, placeholder: "Search or create label…", search: true, inline: true,
          move: { delta in
            let current = matches.firstIndex { $0.id == highlighted } ?? (delta > 0 ? -1 : matches.count)
            if !matches.isEmpty { highlighted = matches[min(matches.count - 1, max(0, current + delta))].id }
          },
          submit: {
            if let tag = matches.first(where: { $0.id == highlighted }) ?? exact { _ = onToggle(tag) }
            else if canCreate { creating = trimmed }
            else if let first = matches.first { _ = onToggle(first) }
          })
          .padding(.horizontal, HaruMetrics.Menu.rowInset)
          .frame(height: HaruMetrics.Menu.searchHeight)
          .onChange(of: search) { highlighted = nil; failure = nil }
        if !matches.isEmpty {
          ScrollViewReader { reader in
            ScrollView {
              LazyVStack(alignment: .leading, spacing: HaruMetrics.Menu.rowSpacing) {
                ForEach(matches) { tag in
                  HaruSelectionRow(
                    option: HaruSelectionOption(id: tag.id, title: catalog.label(tag.id),
                      systemImage: tag.color == nil ? "tag" : nil, color: TagColor.resolved(tag.color)),
                    isSelected: selectedIDs.contains(tag.id), isHighlighted: highlighted == tag.id,
                    multiSelect: true, onSelect: { _ = onToggle(tag) },
                    onHoverChanged: { hovering in
                      if hovering { highlighted = tag.id }
                      else if highlighted == tag.id { highlighted = nil }
                    })
                }
              }
            }
            .frame(maxHeight: HaruMetrics.Menu.listHeight)
            .fixedSize(horizontal: false, vertical: true)
            .onChange(of: highlighted) { if let highlighted { reader.scrollTo(highlighted) } }
          }
        }
        if canCreate {
          Button { creating = trimmed } label: {
            Label("Create “\(trimmed)”", systemImage: "plus").lineLimit(1)
          }
          .buttonStyle(.haru(.ghost, scale: .compact, expand: true))
        }
        Divider()
        Button("Manage labels…") { managing = true }
          .buttonStyle(.haru(.ghost, scale: .compact, expand: true))
      }
      if let failure { Text(failure).font(.caption).foregroundStyle(HaruColors.validationError) }
    }
    .padding(HaruMetrics.Menu.padding)
    .frame(width: HaruMetrics.Menu.width)
    .sheet(isPresented: $managing) { TaskLabelManagement(library: library) }
  }
}
#endif

struct CollectionEditor: View {
  let domain: Kind
  let kind: GroupKind
  let catalog: Catalog
  let error: String?
  let save: (CollectionRecord) -> Bool
  @Environment(\.dismiss) private var dismiss
  @SwiftUI.State private var newName = ""
  @SwiftUI.State private var newParentID: String?
  @SwiftUI.State private var newColor: String?
  @SwiftUI.State private var editingID: String?
  @SwiftUI.State private var editingDraft = CollectionRecord(kind: .project, name: "")
  @FocusState private var addingFocused: Bool

  private var existing: [CollectionRecord] {
    catalog.groups(kind, includeArchived: true)
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text(domain.groupPluralLabel(kind)).font(.title3.bold())
        Spacer()
        HaruButton("Done") { dismiss() }
          .keyboardShortcut(.cancelAction)
          .buttonStyle(.bordered)
      }
      .padding(.horizontal, 18)
      .padding(.vertical, 14)

      Divider()

      // Fast, one-step creation bar (no nested NavigationStack or Binding($optional) crash)
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 8) {
          TextField("New \(domain.groupLabel(kind).lowercased()) name…", text: $newName)
            .textFieldStyle(.roundedBorder)
            .focused($addingFocused)
            .onSubmit(createQuick)
          HaruButton("Add", systemImage: "plus", action: createQuick)
            .buttonStyle(.borderedProminent)
            .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        if kind == .tag {
          HaruColorPicker(label: "Color", selectedID: newColor,
            palette: TagColor.allCases.map { HaruColorSwatch(id: $0.id, title: $0.label, color: $0.swiftUIColor) },
            onClear: { newColor = nil }, onSelect: { newColor = $0 })
        }
        if let parent = kind.parentKind, !catalog.groups(parent).isEmpty {
          let parentName = domain.groupLabel(parent).lowercased()
          HStack(spacing: 8) {
            Text("In " + parentName).font(.caption).foregroundStyle(.secondary)
            let parentOptions: [HaruSelectionOption<String?>] =
              [HaruSelectionOption(id: nil, title: "None")]
              + catalog.groups(parent).map { group in
                HaruSelectionOption(id: Optional(group.id), title: catalog.label(group.id))
              }
            HaruSelect(
              label: "Parent " + parentName,
              selection: newParentID,
              options: parentOptions,
              variant: .subtle,
              scale: .compact,
              searchable: parentOptions.count > 6,
              popoverID: "org-new-parent-\(parentName)"
            ) { newParentID = $0 }
          }
        }
        if let error, !error.isEmpty {
          Text(error).font(.caption).foregroundStyle(HaruColors.validationError)
        }
      }
      .padding(.horizontal, 18)
      .padding(.vertical, 12)
      .background(.quaternary.opacity(0.35))

      Divider()

      if existing.isEmpty {
        ContentUnavailableView(
          "No \(domain.groupPluralLabel(kind).lowercased()) yet",
          systemImage: kind == .tag ? "number" : "folder",
          description: Text("Type a name above and press Return to create one.")
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 6) {
            ForEach(existing) { group in
              VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                  Image(systemName: kind == .tag ? "number" : "folder")
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                  VStack(alignment: .leading, spacing: 2) {
                    Text(catalog.label(group.id))
                      .font(.body.weight(editingID == group.id ? .semibold : .regular))
                    if group.retired == true {
                      Text("Inactive").font(.caption).foregroundStyle(.secondary)
                    }
                  }
                  Spacer()
                  HaruButton(editingID == group.id ? "Close" : "Edit") {
                    withAnimation(.snappy(duration: 0.18)) {
                      if editingID == group.id {
                        editingID = nil
                      } else {
                        editingDraft = group
                        editingID = group.id
                      }
                    }
                  }
                  .buttonStyle(.borderless)
                  .font(.callout)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
                .onTapGesture {
                  withAnimation(.snappy(duration: 0.18)) {
                    if editingID == group.id {
                      editingID = nil
                    } else {
                      editingDraft = group
                      editingID = group.id
                    }
                  }
                }

                if editingID == group.id {
                  Divider().padding(.horizontal, 12)
                  GroupForm(
                    domain: domain,
                    catalog: catalog,
                    error: error,
                    cancel: { withAnimation(.snappy(duration: 0.18)) { editingID = nil } },
                    save: { edited in
                      if save(edited) {
                        withAnimation(.snappy(duration: 0.18)) { editingID = nil }
                      }
                    },
                    draft: $editingDraft
                  )
                }
              }
              .background(.background, in: .rect(cornerRadius: 10))
              .overlay(
                RoundedRectangle(cornerRadius: 10)
                  .stroke(
                    editingID == group.id ? HaruColors.accent.opacity(0.45) : HaruColors.primaryTone(opacity: 0.08),
                    lineWidth: 1)
              )
            }
          }
          .padding(14)
        }
      }
    }
    #if os(macOS)
      .frame(width: 440, height: 460)
    #endif
    .onAppear {
      addingFocused = true
    }
  }

  private func createQuick() {
    let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    var record = CollectionRecord(kind: kind, name: trimmed)
    record.parentID = newParentID
    if kind == .tag { record.color = newColor }
    if save(record) {
      newColor = nil
      newName = ""
      addingFocused = true
    }
  }
}

private struct GroupForm: View {
  let domain: Kind
  let catalog: Catalog
  let error: String?
  let cancel: () -> Void
  let save: (CollectionRecord) -> Void
  @Binding var draft: CollectionRecord

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      TextField("Name", text: $draft.name).textFieldStyle(.roundedBorder)
      if let parent = draft.kind.parentKind {
        let excluded = catalog.descendants(of: draft.id, kind: parent).union([draft.id])
        let parentOptions: [HaruSelectionOption<String?>] =
          [HaruSelectionOption(id: nil, title: "None")]
          + catalog.groups(parent)
            .filter { !excluded.contains($0.id) }
            .map { group in
              HaruSelectionOption(id: Optional(group.id), title: catalog.label(group.id))
            }
        HaruPropertyRow(label: "Parent " + domain.groupLabel(parent).lowercased(), labelWidth: 96) {
          HaruSelect(
            label: "Parent " + domain.groupLabel(parent).lowercased(),
            selection: draft.parentID,
            options: parentOptions,
            variant: .subtle,
            scale: .compact,
            searchable: parentOptions.count > 6,
            popoverID: "org-edit-parent-\(draft.id)"
          ) { draft.parentID = $0 }
        }
      }
      if draft.kind == .tag {
        VStack(alignment: .leading, spacing: 6) {
          HStack {
            Text("Color").font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button {
              draft.color = nil
            } label: {
              Text("Default color")
                .font(.caption)
                .foregroundStyle(draft.color == nil ? .primary : .secondary)
            }
            .buttonStyle(.plain)
            .haruTooltip(String(localized: "No color"))
          }
          LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 8), spacing: 7) {
            ForEach(TagColor.allCases) { option in
              Button {
                draft.color = option.rawValue
              } label: {
                Circle()
                  .fill(option.swiftUIColor)
                  .frame(width: 18, height: 18)
                  .overlay {
                    if draft.color == option.rawValue {
                      Image(systemName: "checkmark").font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(HaruColors.onPrimaryAction)
                    }
                  }
              }
              .buttonStyle(.plain)
              .haruTooltip(option.label)
              .accessibilityLabel(option.label)
            }
          }
        }
      }
      #if TASKS
        if draft.kind == .tag {
          Toggle(
            "Allow only one child label per task",
            isOn: Binding(
              get: { draft.exclusiveChildren == true }, set: { draft.exclusiveChildren = $0 }))
          if draft.revision > 0 {
            if draft.retired == true {
              HaruButton("Restore label") { draft.retired = nil }
            }
            if !catalog.records.contains(where: { $0.parentID == draft.id }) {
              let mergeOptions: [HaruSelectionOption<String?>] =
                [HaruSelectionOption(id: nil, title: "Keep separate")]
                + catalog.groups(.tag)
                  .filter { $0.id != draft.id }
                  .map { group in
                    HaruSelectionOption(id: Optional(group.id), title: catalog.label(group.id))
                  }
              HaruPropertyRow(label: "Merge into", labelWidth: 96) {
                HaruSelect(
                  label: "Merge into",
                  selection: draft.mergedInto,
                  options: mergeOptions,
                  variant: .subtle,
                  scale: .compact,
                  searchable: mergeOptions.count > 6,
                  popoverID: "org-edit-merge-\(draft.id)"
                ) { draft.mergedInto = $0 }
              }
              if draft.mergedInto != nil {
                Text(
                  "Saving will replace this label on all tasks and in saved searches. This cannot be undone."
                ).foregroundStyle(.secondary).font(.caption)
              }
            }
          }
        }
      #endif
      if draft.kind == .template {
        TextEditor(text: $draft.body).font(.body).frame(minHeight: 100, maxHeight: 160)
          .overlay(RoundedRectangle(cornerRadius: 6).stroke(HaruColors.secondaryTone(opacity: 0.25)))
      }
      if let error { Text(error).font(.caption).foregroundStyle(HaruColors.validationError) }
      HStack {
        HaruButton("Cancel", action: cancel).buttonStyle(.bordered)
        Spacer()
        HaruButton(draft.mergedInto == nil ? "Save changes" : "Merge \(domain.tagPlural)") {
          var next = draft
          next.name = next.name.trimmingCharacters(in: .whitespacesAndNewlines)
          save(next)
        }
        .buttonStyle(.borderedProminent)
        .disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }
    .padding(.horizontal, 12)
    .padding(.bottom, 12)
  }
}

struct OrganizationMenu: View {
  let kind: Kind
  let catalog: Catalog
  @Binding var collection: String?
  @Binding var tags: [String]?
  @Binding var managing: GroupKind?
  @SwiftUI.State private var open = false
  @SwiftUI.State private var popoverID = UUID().uuidString

  private var tagList: [CollectionRecord] { catalog.groups(.tag) }
  private var primaryList: [CollectionRecord] { catalog.groups(kind.primary) }

  private var summaryLabel: String {
    var parts = [String]()
    if let collection { parts.append(catalog.label(collection)) }
    if let tags, !tags.isEmpty {
      parts.append(tags.map { catalog.label($0) }.joined(separator: ", "))
    }
    return parts.isEmpty ? "Organize" : parts.joined(separator: " · ")
  }

  var body: some View {
    Button {
      open.toggle()
    } label: {
      HStack(spacing: 5) {
        Image(systemName: collection == nil ? "folder" : "folder.fill")
        Text(summaryLabel).lineLimit(1)
        Image(systemName: "chevron.down").font(.caption2).foregroundStyle(.secondary)
      }
      .font(.callout)
      .padding(.horizontal, 9)
      .padding(.vertical, 5)
      .background(
        (collection != nil || (tags?.isEmpty == false))
          ? kind.tint.opacity(0.12) : HaruColors.primaryTone(opacity: 0.055),
        in: Capsule()
      )
      .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .haruTooltip(summaryLabel)
    .haruAnchoredPopover(id: "organize-\(kind.rawValue)-\(popoverID)", isPresented: $open, edge: .bottom) {
      VStack(alignment: .leading, spacing: 14) {
        // Primary destination (Project / Folder / Journal)
        VStack(alignment: .leading, spacing: 6) {
          HStack {
            Text(kind.primary.label).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Spacer()
            HaruButton("Manage…") {
              open = false
              managing = kind.primary
            }
            .buttonStyle(.plain).font(.caption).foregroundStyle(kind.tint)
          }
          ScrollView {
            VStack(alignment: .leading, spacing: 2) {
              destinationRow(title: "Unfiled", id: nil)
              ForEach(primaryList) { group in
                destinationRow(title: catalog.label(group.id), id: group.id)
              }
            }
          }
          .frame(maxHeight: 150)
          .fixedSize(horizontal: false, vertical: true)
        }

        Divider()

        // Tags / Labels (multi-select chips — stays open while toggling multiple!)
        VStack(alignment: .leading, spacing: 8) {
          HStack {
            Text(kind.tagPluralTitle).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Spacer()
            HaruButton("Manage…") {
              open = false
              managing = .tag
            }
            .buttonStyle(.plain).font(.caption).foregroundStyle(kind.tint)
          }
          if tagList.isEmpty {
            Text("No \(kind.tagPlural) yet").font(.caption).foregroundStyle(.secondary)
          } else {
            LazyVGrid(
              columns: [GridItem(.adaptive(minimum: 82), spacing: 6)],
              alignment: .leading,
              spacing: 6
            ) {
              ForEach(tagList) { tag in
                let active = tags?.contains(tag.id) == true
                Button {
                  var values = (tags ?? []).filter { $0 != tag.id }
                  if !active { values.append(tag.id) }
                  tags = values.isEmpty ? nil : values.sorted()
                } label: {
                  HStack(spacing: 4) {
                    Image(systemName: active ? "checkmark" : "number").font(.caption2)
                    Text(catalog.label(tag.id)).lineLimit(1)
                  }
                  .font(.caption.weight(active ? .semibold : .regular))
                  .padding(.horizontal, 9)
                  .padding(.vertical, 5)
                  .frame(maxWidth: .infinity)
                  .foregroundStyle(active ? HaruColors.onPrimaryAction : Color.primary)
                  .background(
                    active ? kind.stamp : HaruColors.primaryTone(opacity: 0.06),
                    in: Capsule()
                  )
                }
                .buttonStyle(.plain)
                .haruTooltip(tag.name)
              }
            }
          }
        }
      }
      .padding(14)
      .frame(width: 280)
    }
  }

  private func destinationRow(title: String, id: String?) -> some View {
    let active = collection == id
    return Button {
      collection = id
    } label: {
      HStack(spacing: 8) {
        Image(systemName: id == nil ? "tray" : "folder")
          .font(.callout)
          .foregroundStyle(active ? kind.tint : .secondary)
          .frame(width: 16)
        Text(title).lineLimit(1)
        Spacer()
        if active {
          Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(kind.tint)
        }
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 6)
      .background(active ? kind.tint.opacity(0.12) : Color.clear, in: .rect(cornerRadius: 7))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain).haruTooltip(title)
  }
}

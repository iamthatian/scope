import SwiftUI

enum TagColor: String, CaseIterable, Identifiable {
  case red, coral, terracotta, orange, peach, gold
  case yellow, olive, lime, sage, green, forest
  case mint, teal, cyan, sky, blue, indigo
  case lavender, purple, mauve, pink, brown, gray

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

  var body: some View {
    HStack(spacing: 4) {
      TagDot(color: color, size: 5.5)
      Text(name)
        .font(.system(size: 11.5, weight: active ? .medium : .regular))
        .lineLimit(1)
    }
    .foregroundStyle(active ? tint : .secondary)
    .padding(.horizontal, 7)
    .padding(.vertical, 2)
    .background(
      active ? tint.opacity(0.11) : HaruColors.primaryTone(opacity: 0.05),
      in: Capsule()
    )
    .overlay(
      Capsule().stroke(
        active ? tint.opacity(0.28) : HaruColors.primaryTone(opacity: 0.08),
        lineWidth: 0.5
      )
    )
  }
}

struct TagPickerPopover: View {
  let catalog: Catalog
  let selectedIDs: Set<String>
  let tint: Color
  var domain: Kind = .tasks
  let onToggle: (CollectionRecord) -> Void
  var onCreate: ((String) -> Void)? = nil
  @SwiftUI.State private var search = ""
  @FocusState private var searchFocused: Bool

  private var trimmedSearch: String {
    search.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private var matchingTags: [CollectionRecord] {
    let all = catalog.groups(.tag)
    guard !trimmedSearch.isEmpty else { return all }
    return all.filter {
      $0.name.localizedCaseInsensitiveContains(trimmedSearch)
        || catalog.label($0.id).localizedCaseInsensitiveContains(trimmedSearch)
    }
  }

  private var canCreate: Bool {
    guard onCreate != nil, !trimmedSearch.isEmpty else { return false }
    return !catalog.groups(.tag).contains {
      $0.name.localizedCaseInsensitiveCompare(trimmedSearch) == .orderedSame
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HaruSearchField(
        text: $search,
        placeholder: "Search or create \(domain.tagSingular)…",
        variant: .subtle,
        scale: .compact,
        autoFocus: true,
        onSubmit: {
          if canCreate, let onCreate {
            let name = trimmedSearch
            search = ""
            onCreate(name)
          } else if let first = matchingTags.first {
            onToggle(first)
          }
        }
      )

      if matchingTags.isEmpty && !canCreate {
        Text("No \(domain.tagPlural) yet")
          .font(.caption)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .center)
          .padding(.vertical, 12)
      } else {
        ScrollView {
          VStack(alignment: .leading, spacing: 2) {
            ForEach(matchingTags) { tag in
              let active = selectedIDs.contains(tag.id)
              Button {
                onToggle(tag)
              } label: {
                HStack(spacing: 8) {
                  if tag.color != nil {
                    TagDot(color: tag.color, size: 7)
                  } else {
                    Circle()
                      .strokeBorder(HaruColors.secondaryTone(opacity: 0.45), lineWidth: 1)
                      .frame(width: 7, height: 7)
                  }
                  Text(catalog.label(tag.id))
                    .font(.callout)
                    .lineLimit(1)
                  Spacer()
                  if active {
                    Image(systemName: "checkmark")
                      .font(.caption.weight(.semibold))
                      .foregroundStyle(tint)
                  }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(active ? tint.opacity(0.1) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              .haruTooltip(tag.name)
            }
          }
        }
        .frame(height: min(220, CGFloat(matchingTags.count) * 30))
        if canCreate, let onCreate {
          if !matchingTags.isEmpty { Divider() }
          Button {
            let name = trimmedSearch
            search = ""
            onCreate(name)
          } label: {
            HStack(spacing: 6) {
              Image(systemName: "plus.circle.fill")
                .font(.callout)
                .foregroundStyle(tint)
              Text("Create \"\(trimmedSearch)\"")
                .font(.callout.weight(.medium))
                .foregroundStyle(tint)
                .lineLimit(1)
              Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .haruTooltip(String(localized: "Create tag"))
        }

      }
    }
    .padding(10)
    .frame(width: 240)
    .fixedSize(horizontal: false, vertical: true)
    .onAppear { searchFocused = true }
  }
}

struct CollectionEditor: View {
  let domain: Kind
  let kind: GroupKind
  let catalog: Catalog
  let error: String?
  let save: (CollectionRecord) -> Bool
  @Environment(\.dismiss) private var dismiss
  @SwiftUI.State private var newName = ""
  @SwiftUI.State private var newParentID: String?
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
    if save(record) {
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

struct ScheduleFields: View {
  @Binding var start: Date?
  @Binding var planned: Date?
  @Binding var deadline: Date?
  @Binding var duration: Int?
  @Binding var priority: Int?
  @Binding var reminder: Date?
  @Binding var alertMinutes: [Int]?
  @Binding var snoozedUntil: Date?
  @AppStorage("taskDefaultPriority") private var defaultPriority = 0
  @AppStorage("taskDefaultDuration") private var defaultDuration = 0
  @AppStorage("taskDefaultEarlyAlert") private var defaultEarlyAlert = 0
  @AppStorage("taskSnoozeMinutes") private var snoozeMinutes = 10

  private var tomorrow: Date {
    Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date()
  }
  private var nextWeek: Date {
    Calendar.current.date(byAdding: .day, value: 7, to: Date()) ?? Date()
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      // Quick planned-date presets
      VStack(alignment: .leading, spacing: 6) {
        Text("Quick plan").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        HStack(spacing: 6) {
          quickChip("Today", icon: "sun.max") { planned = Date() }
          quickChip("Tomorrow", icon: "sunrise") { planned = tomorrow }
          quickChip("+1 Week", icon: "calendar") { planned = nextWeek }
          if planned != nil {
            quickChip("Clear", icon: "xmark") { planned = nil }
          }
        }
      }

      Divider()

      VStack(alignment: .leading, spacing: 8) {
        date("Start", $start)
        date("Planned", $planned)
        date("Deadline", $deadline)
      }

      Divider()

      VStack(alignment: .leading, spacing: 8) {
        HStack {
          Text("Reminder").foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
          HaruDatePicker(
            label: "Reminder",
            date: reminder,
            placeholder: "Set reminder",
            includeTime: true,
            variant: .subtle,
            scale: .compact,
            popoverID: "org-template-reminder",
            onClear: {
              reminder = nil
              alertMinutes = nil
            },
            onSelect: { next in
              if reminder == nil {
                alertMinutes = defaultEarlyAlert > 0 ? [defaultEarlyAlert] : nil
              }
              reminder = next
            }
          )
          Spacer()
        }
        if reminder != nil {
          HaruPropertyRow(label: "Early alerts", labelWidth: 76) {
            let alertOptions: [HaruSelectionOption<Int>] = [5, 10, 15, 30, 60, 120, 1440, 2880].map { minutes in
              HaruSelectionOption(
                id: minutes,
                title: minutes >= 1440
                  ? (minutes == 1440 ? "1 day before" : "2 days before") : "\(minutes) min before"
              )
            }
            HaruMultiSelect(
              label: "Early alerts",
              selectedIDs: Set(alertMinutes ?? []),
              options: alertOptions,
              placeholder: "None",
              variant: .subtle,
              scale: .compact,
              searchable: false,
              popoverID: "org-early-alerts",
              allowNesting: true,
              onToggle: { minutes in
                var values = Set(alertMinutes ?? [])
                if values.contains(minutes) { values.remove(minutes) } else { values.insert(minutes) }
                alertMinutes = values.isEmpty ? nil : values.sorted()
              },
              onClear: { alertMinutes = nil }
            )
          }
        }
        if let until = snoozedUntil, until > Date() {
          HaruButton(verbatim: "Cancel snooze until " + until.formatted()) { snoozedUntil = nil }
            .buttonStyle(.bordered).controlSize(.small)
        }
      }

      Divider()

      HStack {
        Text("Estimate").foregroundStyle(.secondary)
        Spacer()
        TextField(
          "Min",
          value: Binding<Int?>(
            get: { duration },
            set: { value in
              if let value {
                if value > 0 && value <= Int32.max { duration = value }
              } else {
                duration = nil
              }
            }), format: .number
        )
        .textFieldStyle(.roundedBorder)
        .frame(width: 72)
        Text("min").foregroundStyle(.secondary)
        if duration != nil {
          HaruButton("Clear", systemImage: "xmark.circle.fill") { duration = nil }
            .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
        }
      }

      HaruSegmentedControl(
        segments: [.init(nil, title: "None"), .init(1, title: "Low"), .init(2, title: "Medium"), .init(3, title: "High")],
        selection: $priority,
        expand: true
      )
      .accessibilityElement(children: .contain)
      .accessibilityLabel("Priority")

      Divider()

      HaruActionPopover {
        Text("Defaults on this device").font(.headline)
        defaultSetting("New task priority", $defaultPriority, [0, 1, 2, 3]) {
          ["None", "Low", "Medium", "High"][$0]
        }
        defaultSetting("New task estimate", $defaultDuration, [0, 5, 15, 30, 45, 60, 90, 120]) {
          $0 == 0 ? "None" : "\($0) min"
        }
        defaultSetting("New reminder early alert", $defaultEarlyAlert, [0, 5, 10, 15, 30]) {
          $0 == 0 ? "None" : "\($0) min before"
        }
        defaultSetting("Snooze", $snoozeMinutes, [5, 10, 15, 30, 60, 120]) { "\($0) min" }
      } label: {
        Label("Defaults on this device", systemImage: "chevron.down")
      }
      .haruTooltip(String(localized: "Defaults on this device"))
      .font(.caption)
      .foregroundStyle(.secondary)
    }
    .padding(16)
    .frame(width: 330)
  }

  private func defaultSetting(
    _ label: String, _ value: Binding<Int>, _ values: [Int], title: (Int) -> String
  ) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(label).font(.caption)
      HaruSelect(
        label: label, selection: value.wrappedValue,
        options: values.map { .init(id: $0, title: title($0)) },
        expand: true, allowNesting: true
      ) { value.wrappedValue = $0 }
    }
  }

  private func quickChip(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Label(title, systemImage: icon)
        .font(.caption.weight(.medium))
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(HaruColors.primaryTone(opacity: 0.06), in: Capsule())
    }
    .buttonStyle(.plain)
    .haruTooltip(title)
  }

  func date(_ title: String, _ value: Binding<Date?>) -> some View {
    HStack {
      Text(title).foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
      HaruDatePicker(
        label: title,
        date: value.wrappedValue,
        placeholder: "Set " + title.lowercased(),
        variant: .subtle,
        scale: .compact,
        popoverID: "org-date-\(title.lowercased())",
        onClear: { value.wrappedValue = nil },
        onSelect: { value.wrappedValue = $0 }
      )
      Spacer()
    }
  }
}

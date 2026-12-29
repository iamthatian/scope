import SwiftUI

struct TagSettingsView<Record: Entity>: View {
  @ObservedObject var library: Library<Record>
  @SwiftUI.State private var search = ""
  @SwiftUI.State private var editing: CollectionRecord?
  @SwiftUI.State private var merging: CollectionRecord?
  @SwiftUI.State private var deleting: CollectionRecord?

  private var tags: [CollectionRecord] {
    let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
    return library.catalog.groups(.tag, includeArchived: library.kind == .tasks).filter {
      query.isEmpty || library.catalog.label($0.id).localizedCaseInsensitiveContains(query)
    }
  }

  private var countTitle: String {
    switch library.kind {
    case .tasks: "Tasks"
    case .notes: "Notes"
    case .journal: "Entries"
    }
  }

  var body: some View {
    let displayed = tags
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text(
          library.kind == .tasks
            ? "Organize tasks across your lists." : "Group related items with tags."
        )
        .foregroundStyle(HaruColors.textSecondary)
        Spacer()
        HaruButton("New \(library.kind.tagSingular)", systemImage: "plus") {
          editing = CollectionRecord(kind: .tag, name: "")
        }.buttonStyle(.haru(.primary, scale: .compact)).fixedSize()
      }
      HaruSearchField(text: $search, placeholder: "Search \(library.kind.tagPlural)…")
      if let error = library.error { Text(error).foregroundStyle(HaruColors.destructive) }
      LazyVStack(spacing: 0) {
        HStack {
          Text("Name")
          Spacer()
          Text(countTitle)
        }
        .font(HaruTypography.sectionCaption).foregroundStyle(HaruColors.textSecondary)
        .padding(.horizontal, 8).padding(.bottom, 8)
        HaruDivider()
        if displayed.isEmpty {
          Text(
            search.isEmpty
              ? "No \(library.kind.tagPlural) to show" : "No matching \(library.kind.tagPlural)"
          )
          .foregroundStyle(HaruColors.textSecondary).padding()
        }
        ForEach(displayed) { tag in
          row(tag)
        }
        HaruDivider()
      }
      HStack {
        Text(
          "\(displayed.count) \(displayed.count == 1 ? library.kind.tagSingular : library.kind.tagPlural)"
        )
        .foregroundStyle(HaruColors.textSecondary)
        Spacer()
      }
    }
    .sheet(item: $editing) { tag in
      TagEditor(library: library, draft: tag).haruTooltipHost()
    }
    .sheet(item: $merging) { tag in
      TagEditor(library: library, draft: tag, merge: true).haruTooltipHost()
    }
    .haruConfirmation(
      "Delete “\(deleting?.name ?? "")”?",
      isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
      message:
        "This removes the \(library.kind.tagSingular) from all items and saved views. The items themselves are kept.",
      confirm: "Delete \(library.kind.tagTitle)", destructive: true
    ) { [deleting] in
      guard var next = deleting else { return }
      next.removed = true
      library.saveGroup(next)
    }
  }

  private func row(_ tag: CollectionRecord) -> some View {
    let count = library.tagUsageCount(for: tag.id)
    return HaruButton.row(tooltip: tag.name, action: { editing = tag }) {
      HStack(spacing: 10) {
        Circle().fill(TagColor.resolved(tag.color) ?? HaruColors.secondaryTone(opacity: 0.35))
          .frame(width: 8, height: 8).accessibilityHidden(true)
        Text(library.catalog.label(tag.id))
        if tag.retired == true {
          Text("Inactive").font(HaruTypography.supporting).foregroundStyle(HaruColors.textSecondary)
        }
        Spacer()
        Text("\(count)").monospacedDigit().foregroundStyle(HaruColors.textSecondary)
          .accessibilityLabel("\(count) \(countTitle)")
      }
    }
    .haruContextMenu {
      HaruButton("Edit…") { editing = tag }
      #if TASKS
        if !library.catalog.records.contains(where: { $0.parentID == tag.id && $0.removed != true }
        ),
          library.catalog.groups(.tag).contains(where: { $0.id != tag.id })
        {
          HaruButton("Merge into…") { merging = tag }
        }
        if tag.retired == true {
          HaruButton("Restore label") {
            var next = tag
            next.retired = nil
            library.saveGroup(next)
          }
        }
      #endif
      HaruButton("Delete…", role: .destructive) { deleting = tag }
    }
  }
}

private struct TagEditor<Record: Entity>: View {
  @ObservedObject var library: Library<Record>
  @SwiftUI.State var draft: CollectionRecord
  var merge = false
  @Environment(\.dismiss) private var dismiss
  @SwiftUI.State private var failure: String?

  private var title: String {
    if merge { return "Merge “\(draft.name)”" }
    return (draft.revision == 0 ? "New " : "Edit ") + library.kind.tagSingular
  }

  var body: some View {
    #if os(iOS)
      ScrollView { editor }
    #else
      editor
    #endif
  }

  private var editor: some View {
    VStack(alignment: .leading, spacing: 18) {
      Text(title).font(HaruTypography.inlineTitle).accessibilityAddTraits(.isHeader)
      if merge {
        destination
        Text("This replaces the label on all tasks and saved views. This cannot be undone.")
          .foregroundStyle(HaruColors.textSecondary)
      } else {
        HaruTextField(title: "Name", text: $draft.name, placeholder: "Name", variant: .form)
        SettingsRow(title: "Color") {
          HaruColorPicker(
            label: "Color", selectedID: draft.color,
            palette: TagColor.allCases.map {
              HaruColorSwatch(id: $0.rawValue, title: $0.label, color: $0.swiftUIColor)
            }, onClear: { draft.color = nil }, onSelect: { draft.color = $0 })
        }
        destination
        #if TASKS
          HaruActionGroup(String(localized: "Group settings"), systemImage: "tag") {
            HaruSwitch(
              title: "Allow only one child label per task",
              isOn: Binding(
                get: { draft.exclusiveChildren == true }, set: { draft.exclusiveChildren = $0 }
              )
            )
          }
        #endif
      }
      if let failure { Text(failure).foregroundStyle(HaruColors.destructive) }
      HStack {
        Spacer()
        HaruButton("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
          .buttonStyle(.haru(.secondary, scale: .compact))
        HaruButton(merge ? "Merge" : "Done", role: merge ? .destructive : nil, action: save)
          .keyboardShortcut(.defaultAction)
          .buttonStyle(.haru(merge ? .destructive : .primary, scale: .compact))
          .disabled(
            merge
              ? draft.mergedInto == nil
              : draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }
    .padding(24)
    #if os(macOS)
      .frame(width: 430)
    #endif
    .background(Paper())
  }

  private var destination: some View {
    let excluded = library.catalog.descendants(of: draft.id, kind: .tag).union([draft.id])
    let options: [HaruSelectionOption<String?>] =
      [HaruSelectionOption(id: nil, title: merge ? "Choose label" : "None")]
      + library.catalog.groups(.tag).filter { !excluded.contains($0.id) }.map {
        HaruSelectionOption(id: Optional($0.id), title: library.catalog.label($0.id))
      }
    let label = merge ? "Merge into" : "Parent \(library.kind.tagSingular)"
    return SettingsRow(title: LocalizedStringKey(label)) {
      HaruSelect(
        label: label, selection: merge ? draft.mergedInto : draft.parentID,
        options: options, variant: .subtle, scale: .compact, searchable: options.count > 6,
        popoverID: "tag-destination-\(draft.id)"
      ) { id in
        if merge { draft.mergedInto = id } else { draft.parentID = id }
      }
    }
  }

  private func save() {
    var next = draft
    next.name = next.name.trimmingCharacters(in: .whitespacesAndNewlines)
    if next.revision == 0
      && library.catalog.groups(.tag).contains(where: {
        $0.name.localizedCaseInsensitiveCompare(next.name) == .orderedSame
      })
    {
      failure = "That name is already in use."
      return
    }
    if library.saveGroup(next) {
      dismiss()
    } else {
      failure = library.error ?? "Couldn’t save changes."
    }
  }
}

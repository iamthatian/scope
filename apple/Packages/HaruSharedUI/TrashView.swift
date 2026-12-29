import SwiftUI

/// Transient bottom banner shown immediately after moving an item or collection to Trash.
struct TrashToast<Record: Entity>: View {
  @ObservedObject var library: Library<Record>

  var body: some View {
    if let message = library.trashNotice {
      HStack(spacing: 10) {
        Image(systemName: "trash")
          .font(.callout)
          .foregroundStyle(.secondary)
        Text(message)
          .font(.callout.weight(.medium))
          .foregroundStyle(.primary)
          .lineLimit(1)
        if library.actionName == "trash" && !library.redoing {
          HaruButton("Undo") {
            library.undoTrashNotice()
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
        }
        Button {
          library.dismissTrashNotice()
        } label: {
          Image(systemName: "xmark")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(width: 20, height: 20)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .haruTooltip(String(localized: "Dismiss"))
        .accessibilityLabel("Dismiss")
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 9)
      .background(.regularMaterial, in: .rect(cornerRadius: 11))
      .overlay(
        RoundedRectangle(cornerRadius: 11)
          .stroke(HaruColors.primaryTone(opacity: 0.1), lineWidth: 0.75)
      )
      .shadow(color: HaruColors.blackOverlay(opacity: 0.12), radius: 10, y: 4)
      .transition(.move(edge: .bottom).combined(with: .opacity))
    }
  }
}

private enum TrashEntry<Record: Entity>: Identifiable {
  case container(CollectionRecord, itemCount: Int)
  case item(Record)

  var id: String {
    switch self {
    case .container(let record, _): "c:" + record.id
    case .item(let row): "i:" + row.id.uuidString
    }
  }

  var deletedAt: Date {
    switch self {
    case .container(let record, _): record.deletedAt ?? .distantPast
    case .item(let row): row.deletedAt ?? row.modified
    }
  }

  var title: String {
    switch self {
    case .container(let record, _): record.name
    case .item(let row): row.name
    }
  }
}

/// Tasks hosts the Trash actions alongside its window-wide focus timer.
struct TrashSelectionBarKey: PreferenceKey {
  static var defaultValue: AnyView? { nil }
  static func reduce(value: inout AnyView?, nextValue: () -> AnyView?) {
    value = nextValue() ?? value
  }
}

/// Shared Trash recovery collection view used across Tasks, Notes, and Journal.
struct HaruTrashView<Record: Entity>: View {
  @ObservedObject var library: Library<Record>
  var usesWindowDock = false
  var contentInset: CGFloat = 0
  var onInspectItem: ((Record) -> Void)? = nil

  @SwiftUI.State private var searchQuery = ""
  @SwiftUI.State private var selectedEntryIDs = Set<String>()
  @SwiftUI.State private var confirmingEmpty = false
  @SwiftUI.State private var pendingPurge: [TrashEntry<Record>] = []
  @SwiftUI.State private var pendingRecoveryRows: [Record] = []

  private var calendar: Calendar { Calendar.current }

  private var allEntries: [TrashEntry<Record>] {
    var list: [TrashEntry<Record>] = library.trashedContainers.map { container in
      .container(container, itemCount: library.trashedItemCount(in: container))
    }
    list.append(contentsOf: library.standaloneTrashedItems.map { .item($0) })
    return list.sorted { $0.deletedAt > $1.deletedAt }
  }

  private func filterEntries(_ allEntries: [TrashEntry<Record>]) -> [TrashEntry<Record>] {
    let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return allEntries }
    return allEntries.filter { entry in
      switch entry {
      case .container(let record, _):
        return record.name.localizedCaseInsensitiveContains(trimmed)
      case .item(let row):
        if row.name.localizedCaseInsensitiveContains(trimmed)
          || row.body.localizedCaseInsensitiveContains(trimmed)
        {
          return true
        }
        if let loc = library.originalLocationName(for: row),
          loc.localizedCaseInsensitiveContains(trimmed)
        {
          return true
        }
        return false
      }
    }
  }

  private func groupedDays(_ filteredEntries: [TrashEntry<Record>]) -> [(day: Date, title: String, entries: [TrashEntry<Record>])] {
    let calendar = self.calendar
    let grouped = Dictionary(grouping: filteredEntries) { entry in
      calendar.startOfDay(for: entry.deletedAt)
    }
    return grouped.keys.sorted(by: >).map { day in
      let entries = grouped[day] ?? []
      return (day, dayTitle(for: day), entries)
    }
  }

  private var selectedEntries: [TrashEntry<Record>] {
    let visible = filterEntries(allEntries)
    return visible.filter { selectedEntryIDs.contains($0.id) }
  }


  private var itemNounSingular: String { library.kind.singular }
  private var itemNounPlural: String {
    library.kind == .journal ? "entries" : "\(library.kind.singular)s"
  }

  private var rootRecoveryLabel: String {
    switch library.kind {
    case .tasks: "Inbox"
    case .notes: "All Notes"
    case .journal: "All Journals"
    }
  }

  private func dayTitle(for day: Date) -> String {
    if calendar.isDateInToday(day) { return "Today" }
    if calendar.isDateInYesterday(day) { return "Yesterday" }
    let sameYear = calendar.component(.year, from: day) == calendar.component(.year, from: Date())
    if sameYear {
      return day.formatted(.dateTime.month(.abbreviated).day())
    }
    return day.formatted(.dateTime.month(.abbreviated).day().year())
  }

  private func containerSubtitle(_ record: CollectionRecord, count: Int) -> String {
    let noun = count == 1 ? itemNounSingular : itemNounPlural
    if record.kind == .habit { return String(localized: "Habit") }
    return "\(record.kind.label) · \(count) \(noun)"
  }

  private func requestRestore(_ entries: [TrashEntry<Record>]) {
    var containers: [CollectionRecord] = []
    var rows: [Record] = []
    for entry in entries {
      switch entry {
      case .container(let record, _): containers.append(record)
      case .item(let row): rows.append(row)
      }
    }
    for container in containers {
      _ = library.restoreCollection(container)
    }
    if !rows.isEmpty {
      if library.needsRecoveryLocation(for: rows) {
        pendingRecoveryRows = rows
      } else {
        _ = library.restoreFromTrash(rows)
      }
    }
    for entry in entries {
      selectedEntryIDs.remove(entry.id)
    }
  }

  private func executePurge(_ entries: [TrashEntry<Record>]) {
    var containers: [CollectionRecord] = []
    var rows: [Record] = []
    for entry in entries {
      switch entry {
      case .container(let record, _): containers.append(record)
      case .item(let row): rows.append(row)
      }
    }
    for container in containers {
      _ = library.purgeCollection(container)
    }
    if !rows.isEmpty {
      _ = library.purgeFromTrash(rows)
    }
    for entry in entries {
      selectedEntryIDs.remove(entry.id)
    }
  }

  private func toggleSelection(_ entry: TrashEntry<Record>) {
    if !selectedEntryIDs.insert(entry.id).inserted {
      selectedEntryIDs.remove(entry.id)
    }
  }

  var body: some View {
    let allEntries = self.allEntries
    let filteredEntries = filterEntries(allEntries)
    let totalDisplayCount = allEntries.count
    let selectedEntries = selectedEntryIDs.isEmpty ? [] : filteredEntries.filter { selectedEntryIDs.contains($0.id) }
    VStack(alignment: .leading, spacing: 0) {
      // Keep recovery controls without repeating the window's Trash title.
      if totalDisplayCount > 0 {
        VStack(alignment: .leading, spacing: 8) {
          HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(totalDisplayCount == 1 ? "1 item" : "\(totalDisplayCount) items")
              .font(.system(size: 13).monospacedDigit())
              .foregroundStyle(.secondary)
            Spacer()
            HaruButton("Empty Trash…") {
              confirmingEmpty = true
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
          }

          Text("Deleted items can be restored to their original location.")
            .font(.system(size: 13))
            .foregroundStyle(.secondary)

          HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
              .font(.system(size: 12.5))
              .foregroundStyle(.secondary)
            TextField("Search Trash", text: $searchQuery)
              .textFieldStyle(.plain)
              .font(.system(size: 13.5))
            if !searchQuery.isEmpty {
              Button {
                searchQuery = ""
              } label: {
                Image(systemName: "xmark.circle.fill")
                  .font(.caption)
                  .foregroundStyle(.secondary)
              }
              .haruTooltip("Clear search")
              .buttonStyle(.plain)
              .accessibilityLabel("Clear search")
            }
          }
          .padding(.horizontal, 10)
          .padding(.vertical, 7)
          .background(HaruColors.primaryTone(opacity: 0.04), in: RoundedRectangle(cornerRadius: 8))
          .overlay(
            RoundedRectangle(cornerRadius: 8)
              .stroke(HaruColors.primaryTone(opacity: 0.07), lineWidth: 0.75)
          )
          .padding(.top, 4)
        }
        .padding(.horizontal, 24)
        .padding(.top, 16)
        .padding(.bottom, 12)
        .padding(.trailing, contentInset)
        .frame(maxWidth: .infinity, alignment: .leading)
      }

      // Body
      if allEntries.isEmpty {
        VStack(spacing: 6) {
          Text("Trash is empty")
            .font(.title3.weight(.semibold))
            .foregroundStyle(.primary)
          Text("Deleted items will appear here until they are permanently removed.")
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 28).padding(.trailing, contentInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if filteredEntries.isEmpty {
        VStack(spacing: 8) {
          Text("No matching items in Trash")
            .font(.headline)
            .foregroundStyle(.secondary)
          HaruButton("Clear search") { searchQuery = "" }
            .buttonStyle(.plain)
            .font(.callout.weight(.medium))
            .foregroundStyle(library.kind.tint)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.trailing, contentInset)
      } else {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(groupedDays(filteredEntries), id: \.day) { section in
              HStack(spacing: 7) {
                Text(section.title)
                  .font(.system(size: 12.5, weight: .semibold))
                  .foregroundStyle(HaruColors.primaryTone(opacity: 0.82))
                Text("\(section.entries.count)")
                  .font(.system(size: 11.5).monospacedDigit())
                  .foregroundStyle(.tertiary)
                Spacer()
              }
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(.horizontal, 24)
              .padding(.vertical, 6)
              .background(HaruColors.primaryTone(opacity: 0.03))
              .overlay(alignment: .top) {
                Rectangle().fill(HaruColors.primaryTone(opacity: 0.06)).frame(height: 0.5)
              }
              .overlay(alignment: .bottom) {
                Rectangle().fill(HaruColors.primaryTone(opacity: 0.06)).frame(height: 0.5)
              }
              .accessibilityAddTraits(.isHeader)

              ForEach(section.entries) { entry in
                trashRow(entry)
              }
            }
          }
          .padding(.bottom, 20)
          .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .contentMargins(.trailing, contentInset, for: .scrollContent)
        .floatingSelectionBarInset(!usesWindowDock && !selectedEntries.isEmpty)
        .floatingPaneInset(false, selectionActive: usesWindowDock && !selectedEntries.isEmpty)
        .background {
          Color.clear
            .contentShape(Rectangle())
            .onTapGesture {
              if !selectedEntryIDs.isEmpty { selectedEntryIDs.removeAll() }
            }
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .overlay(alignment: .bottom) {
      if !selectedEntries.isEmpty {
        let count = selectedEntries.count
        let allSelected = count >= filteredEntries.count && !filteredEntries.isEmpty
        let bar = FloatingSelectionBar(
          count: count,
          totalCount: filteredEntries.count,
          tint: library.kind.tint,
          embeddedInDock: usesWindowDock,
          onSelectAll: {
            if allSelected {
              selectedEntryIDs.removeAll()
            } else {
              selectedEntryIDs = Set(filteredEntries.map(\.id))
            }
          },
          onClear: { selectedEntryIDs.removeAll() }
        ) {
          Button {
            requestRestore(selectedEntries)
          } label: {
            FloatingActionButtonLabel(
              title: "Restore",
              systemImage: "arrow.uturn.backward",
              tint: library.kind.tint
            )
          }
          .haruTooltip(String(localized: "Restore selected items to their original location"))
        } overflowActions: {
          HaruButton(allSelected ? "Deselect all" : "Select all", systemImage: "checkmark.square") {
            if allSelected {
              selectedEntryIDs.removeAll()
            } else {
              selectedEntryIDs = Set(filteredEntries.map(\.id))
            }
          }
          Divider()
          HaruButton("Delete Permanently…", systemImage: "trash", role: .destructive) {
            pendingPurge = selectedEntries
          }
        }
        .animation(.snappy(duration: 0.22), value: selectedEntries.count)
        if usesWindowDock {
          Color.clear.frame(width: 0, height: 0)
            .preference(key: TrashSelectionBarKey.self, value: AnyView(bar))
        } else {
          bar
        }
      }
    }
    .confirmationDialog(
      "Empty Trash?",
      isPresented: $confirmingEmpty,
      titleVisibility: .visible
    ) {
      let affected = library.totalTrashAffectedCount
      Button(
        "Permanently Delete \(affected) \(affected == 1 ? "Item" : "Items")",
        role: .destructive
      ) {
        _ = library.emptyTrash()
        selectedEntryIDs.removeAll()
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      let affected = library.totalTrashAffectedCount
      Text(
        "This will permanently remove \(affected) \(affected == 1 ? "item" : "items") from Trash. This cannot be undone."
      )
    }
    .confirmationDialog(
      pendingPurge.count == 1
        ? "Permanently delete “\(pendingPurge[0].title)”?"
        : "Permanently delete \(pendingPurge.count) items?",
      isPresented: Binding(
        get: { !pendingPurge.isEmpty },
        set: { if !$0 { pendingPurge = [] } }
      ),
      titleVisibility: .visible
    ) {
      Button("Delete Permanently", role: .destructive) {
        executePurge(pendingPurge)
        pendingPurge = []
      }
      Button("Cancel", role: .cancel) { pendingPurge = [] }
    } message: {
      Text("This cannot be undone.")
    }
    .confirmationDialog(
      "Original location no longer exists",
      isPresented: Binding(
        get: { !pendingRecoveryRows.isEmpty },
        set: { if !$0 { pendingRecoveryRows = [] } }
      ),
      titleVisibility: .visible
    ) {
      Button("Restore to \(rootRecoveryLabel)") {
        _ = library.restoreFromTrash(pendingRecoveryRows, destination: "")
        pendingRecoveryRows = []
      }
      ForEach(library.catalog.groups(library.kind.primary)) { group in
        Button("Restore to \(group.name)") {
          _ = library.restoreFromTrash(pendingRecoveryRows, destination: group.id)
          pendingRecoveryRows = []
        }
      }
      Button("Cancel", role: .cancel) { pendingRecoveryRows = [] }
    } message: {
      Text("Choose where to restore \(pendingRecoveryRows.count == 1 ? "this item" : "these items").")
    }
    .onKeyPress(.escape) {
      if !selectedEntryIDs.isEmpty {
        selectedEntryIDs.removeAll()
        return .handled
      }
      return .ignored
    }
  }

  @ViewBuilder
  private func trashRow(_ entry: TrashEntry<Record>) -> some View {
    HaruHoverRow(id: entry.id) { hovering in
      trashRow(entry, hovering: hovering)
    }
  }

  private func trashRow(_ entry: TrashEntry<Record>, hovering: Bool) -> some View {
    let selected = selectedEntryIDs.contains(entry.id)
    let showCheckbox = !selectedEntryIDs.isEmpty || hovering

    return HStack(spacing: 10) {
      Button {
        toggleSelection(entry)
      } label: {
        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
          .font(.system(size: 15))
          .foregroundStyle(selected ? library.kind.tint : HaruColors.secondaryTone(opacity: 0.6))
          .frame(width: 20, height: 20)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .haruTooltip(selected ? "Deselect" : "Select")
      .opacity(showCheckbox ? 1 : 0)
      .allowsHitTesting(showCheckbox)
      .accessibilityLabel(selected ? "Deselect \(entry.title)" : "Select \(entry.title)")

      switch entry {
      case .container(let record, let count):
        Image(systemName: "folder")
          .font(.system(size: 14, weight: .medium))
          .foregroundStyle(.secondary)
          .frame(width: 18)
        Text(record.name)
          .font(.system(size: 14, weight: .medium))
          .foregroundStyle(.primary)
          .lineLimit(1)
        Text(containerSubtitle(record, count: count))
          .font(.system(size: 12))
          .foregroundStyle(.secondary)
          .lineLimit(1)
      case .item(let row):
        Text(row.name)
          .font(.system(size: 14))
          .foregroundStyle(.primary)
          .lineLimit(1)
      }

      Spacer(minLength: 12)

      HStack(spacing: 8) {
        if case .item(let row) = entry, let location = library.originalLocationName(for: row) {
          HStack(spacing: 4) {
            Image(systemName: "folder")
              .font(.system(size: 10))
              .foregroundStyle(.secondary)
            Text(location)
              .font(.system(size: 11.5, weight: .medium))
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
          .padding(.horizontal, 7)
          .padding(.vertical, 2.5)
          .background(HaruColors.primaryTone(opacity: 0.035), in: Capsule())
          .overlay(Capsule().stroke(HaruColors.primaryTone(opacity: 0.09), lineWidth: 0.75))
        }

        if entry.deletedAt != .distantPast {
          Text(entry.deletedAt.formatted(date: .omitted, time: .shortened))
            .font(.system(size: 11.5).monospacedDigit())
            .foregroundStyle(.tertiary)
        }

        HaruButton("Restore") {
          requestRestore([entry])
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .opacity(hovering || selected ? 1 : 0)
        .allowsHitTesting(hovering || selected)
      }
      .fixedSize(horizontal: true, vertical: false)
    }
    .padding(.horizontal, 24)
    .padding(.vertical, 8)
    .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
    .background(
      selected
        ? library.kind.tint.opacity(0.11)
        : (hovering ? HaruColors.primaryTone(opacity: 0.028) : Color.clear)
    )
    .overlay(alignment: .bottom) {
      Rectangle()
        .fill(HaruColors.primaryTone(opacity: 0.055))
        .frame(height: 0.5)
        .padding(.leading, 24)
    }
    .contentShape(Rectangle())
    .draggable(dragPayload(for: entry))
    .onTapGesture {
      #if os(macOS)
        let mods = NSEvent.modifierFlags
        if mods.contains(.command) || mods.contains(.shift) || !selectedEntryIDs.isEmpty {
          toggleSelection(entry)
          return
        }
      #endif
      if case .item(let row) = entry, let onInspectItem {
        onInspectItem(row)
      } else {
        toggleSelection(entry)
      }
    }
    .haruContextMenu {
      let targets = selected && selectedEntries.count > 1 ? selectedEntries : [entry]
      HaruButton("Restore", systemImage: "arrow.uturn.backward") {
        requestRestore(targets)
      }
      Divider()
      HaruButton("Delete Permanently…", systemImage: "trash", role: .destructive) {
        pendingPurge = targets
      }
    }
  }

  private func dragPayload(for entry: TrashEntry<Record>) -> String {
    switch entry {
    case .item(let row):
      return row.referenceText
    case .container:
      return ""
    }
  }
}

import SwiftUI

private final class SearchDraft: ObservableObject {
  @Published var record: CollectionRecord
  @Published var criteria: SearchFilter
  init(record: CollectionRecord) {
    self.record = record
    self.criteria = record.filter ?? SearchFilter()
  }
}

struct SearchFilters<Record: Entity>: View {
  @ObservedObject var library: Library<Record>
  @SwiftUI.State private var saving = false
  @StateObject private var draft: SearchDraft
  @Environment(\.dismiss) private var dismiss
  init(library: Library<Record>, record: CollectionRecord) {
    self.library = library
    _draft = StateObject(wrappedValue: SearchDraft(record: record))
    #if !TASKS
    _saving = SwiftUI.State(initialValue: record.revision == 0 && !record.name.isEmpty)
    #endif
  }
  var body: some View {
    NavigationStack {
      TaskViewport {
        VStack(alignment: .leading, spacing: 14) {
          HaruSearchField(
            text: $draft.criteria.text,
            placeholder: "Contains…",
            variant: .subtle,
            scale: .regular
          )
          NativePanel("Title only", isOn: $draft.criteria.titleOnly)
          picker(library.kind.primary, $draft.criteria.collection)
          picker(.tag, $draft.criteria.tag)
          NativePanel(
            "Include nested groups and \(library.kind.tagPlural)",
            isOn: Binding(
              get: { draft.criteria.descendants == true }, set: { draft.criteria.descendants = $0 })
          )
          NativePanel("Has attachments", isOn: $draft.criteria.filesOnly)
          if library.kind != .journal {
            NativePanel("Pinned only", isOn: $draft.criteria.starred)
          }

          Text(
            "Use quotes for an exact phrase, ㅅㅇ for 서울, or a trailing ~ for a typo, like meetign~.")
          .font(.caption).foregroundStyle(.secondary)
          Divider()
          Text(library.kind == .journal ? "Entry date" : "Last modified").font(.headline)
          date("From", $draft.criteria.start, exclusive: false)
          date("Through", $draft.criteria.end, exclusive: true)
          #if TASKS
          TaskCriteria(criteria: $draft.criteria, catalog: library.catalog)
          #else
          if draft.record.revision == 0 {
            NativePanel(library.kind == .tasks ? "Save as filter" : "Save as a view", isOn: $saving)
          }
          if saving || draft.record.revision > 0 {
            PopoverField(text: $draft.record.name, placeholder: "View name", autoFocus: false, submit: {})
            if draft.record.revision > 0 {
              HaruButton(
                library.kind == .tasks ? "Delete filter" : "Delete saved search",
                role: .destructive
              ) {
                var removed = draft.record
                removed.removed = true
                if library.saveGroup(removed) { dismiss() }
              }
              .buttonStyle(.haru(.destructive, scale: .compact))
            }
          }
          #endif
          if invalid {
            HaruFieldMessage(
              validation: .error(
                draft.criteria.rule?.valid == false
                  ? "Finish each condition or remove it."
                  : "Choose an end date on or after the start date."
              )
            )
          }
          if let message = library.error {
            HaruFieldMessage(validation: .error(message))
          }
        }
        .padding(16)
      }
      .environment(\.nativeInspectorControls, true)
      .haruDomainTheme(library.kind)
      .haruPresentationScope()
      .navigationTitle("Filters")
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { HaruButton("Cancel") { dismiss() } }
          ToolbarItem(placement: .automatic) {
            HaruButton("Reset") { draft.criteria = SearchFilter() }.disabled(
              draft.criteria == SearchFilter())
          }
          ToolbarItem(placement: .confirmationAction) {
            HaruButton(saving || draft.record.revision > 0 ? "Save" : "Apply") {
              if saving || draft.record.revision > 0 {
                draft.record.filter =
                  library.kind == .tasks ? draft.criteria.criteriaOnly : draft.criteria
                guard library.saveGroup(draft.record) else { return }
              }
              apply()
            }.disabled(
              invalid
                || ((saving || draft.record.revision > 0)
                  && draft.record.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            )
          }
        }
    }
    #if os(macOS)
      .frame(width: library.kind == .tasks ? 520 : 400, height: library.kind == .tasks ? 630 : 520)
    #endif
  }
  var invalid: Bool {
    #if TASKS
      if let rule = draft.criteria.rule, !rule.valid { return true }
    #endif
    if let start = draft.criteria.start, let end = draft.criteria.end { return end <= start }
    return false
  }
  func apply() {
    #if TASKS
      if let tasks = library as? TaskList {
        tasks.applySavedFilter(draft.criteria)
        dismiss()
        return
      }
    #endif
    library.filter = draft.criteria
    dismiss()
  }
  func picker(_ kind: GroupKind, _ binding: Binding<String?>) -> some View {
    let label = library.kind.groupLabel(kind)
    let options: [HaruSelectionOption<String>] =
      [HaruSelectionOption(id: "__any__", title: "Any")]
      + library.catalog.groups(kind).map { item in
        HaruSelectionOption(id: item.id, title: library.catalog.label(item.id))
      }
    return HaruPropertyRow(label: label, labelWidth: 96) {
      HaruReferencePicker(
        label: label,
        selection: binding.wrappedValue ?? "__any__",
        options: options,
        placeholder: "Any",
        variant: .subtle,
        scale: .compact,
        popoverID: "filter-\(kind.rawValue)",
        onClear: { binding.wrappedValue = nil }
      ) { chosen in
        binding.wrappedValue = chosen == "__any__" ? nil : chosen
      }
    }
  }
  func date(_ label: String, _ choice: Binding<Date?>, exclusive: Bool) -> some View {
    let calendar = Calendar.current
    func choose(_ day: Date) {
      guard let interval = calendar.dateInterval(of: .day, for: day) else { return }
      choice.wrappedValue = exclusive ? interval.end : interval.start
    }
    let displayDate = choice.wrappedValue.map { exclusive ? $0.addingTimeInterval(-1) : $0 }
    return HaruPropertyRow(label: label, labelWidth: 96) {
      HaruDatePicker(
        label: label,
        date: displayDate,
        placeholder: "Any date",
        variant: .subtle,
        scale: .compact,
        popoverID: "filter-date-\(label)",
        onClear: { choice.wrappedValue = nil },
        onSelect: choose
      )
    }
  }
}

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
  @StateObject private var draft: SearchDraft
  @Environment(\.dismiss) private var dismiss
  init(library: Library<Record>, record: CollectionRecord) {
    self.library = library
    _draft = StateObject(wrappedValue: SearchDraft(record: record))
  }
  var body: some View {
    NavigationStack {
      Form {
        #if TASKS
          TaskCriteria(criteria: $draft.criteria, catalog: library.catalog)
        #endif
        Section {
          TextField("Contains", text: $draft.criteria.text)
          if library.kind != .journal { Toggle("Title only", isOn: $draft.criteria.titleOnly) }
          picker(library.kind.primary, $draft.criteria.collection)
          picker(.tag, $draft.criteria.tag)
          Toggle(
            "Include nested groups and tags",
            isOn: Binding(
              get: { draft.criteria.descendants == true }, set: { draft.criteria.descendants = $0 })
          )
          Toggle("Has attachments", isOn: $draft.criteria.filesOnly)
          Toggle(
            library.kind == .journal ? "Favorites only" : "Pinned only",
            isOn: $draft.criteria.starred)
        } footer: {
          Text("Use quotes for an exact phrase, ㅅㅇ for 서울, or a trailing ~ for a typo, like meetign~.")
        }
        Section(library.kind == .journal ? "Entry date" : "Last modified") {
          date("From", $draft.criteria.start, exclusive: false)
          date("Through", $draft.criteria.end, exclusive: true)
        }
        Section {
          TextField("Saved search name", text: $draft.record.name)
          Button("Save and apply") {
            draft.record.filter = draft.criteria
            if library.saveGroup(draft.record) { apply() }
          }.disabled(
            draft.record.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || invalid)
          if draft.record.revision > 0 {
            Button("Delete saved search", role: .destructive) {
              var removed = draft.record
              removed.removed = true
              if library.saveGroup(removed) { dismiss() }
            }
          }
          if invalid {
            Text(
              draft.criteria.rule?.valid == false
                ? "Finish each condition or remove it."
                : "Choose an end date on or after the start date."
            ).foregroundStyle(.red)
          }
          if let message = library.error { Text(message).foregroundStyle(.red) }
        }
      }.formStyle(.grouped)
        .navigationTitle("Search filters")
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
          ToolbarItem(placement: .confirmationAction) {
            Button("Apply") { apply() }.disabled(invalid)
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
    library.filter = draft.criteria
    dismiss()
    #if TASKS
      if draft.criteria.layout == "Board", let tasks = library as? TaskList {
        DispatchQueue.main.async { tasks.review = .board }
      }
    #endif
  }
  func picker(_ kind: GroupKind, _ binding: Binding<String?>) -> some View {
    Picker(kind.label, selection: binding) {
      Text("Any").tag(nil as String?)
      ForEach(library.catalog.groups(kind)) { item in
        Text(library.catalog.label(item.id)).tag(Optional(item.id))
      }
    }
  }
  func date(_ label: String, _ choice: Binding<Date?>, exclusive: Bool) -> some View {
    let calendar = Calendar.current
    func choose(_ day: Date) {
      guard let interval = calendar.dateInterval(of: .day, for: day) else { return }
      choice.wrappedValue = exclusive ? interval.end : interval.start
    }
    return HStack {
      if let value = choice.wrappedValue {
        DatePicker(
          label,
          selection: Binding(
            get: { exclusive ? value.addingTimeInterval(-1) : value }, set: choose),
          displayedComponents: .date)
        Button("Clear") { choice.wrappedValue = nil }
      } else {
        Button(label + "…") { choose(Date()) }
      }
    }
  }
}

import SwiftUI

private final class CollectionDraft: ObservableObject {
  @Published var value: CollectionRecord?
}
struct CollectionEditor: View {
  let kind: GroupKind
  let catalog: Catalog
  let error: String?
  let save: (CollectionRecord) -> Bool
  @Environment(\.dismiss) private var dismiss
  @StateObject private var editor = CollectionDraft()
  var body: some View {
    NavigationStack {
      List {
        ForEach(catalog.groups(kind, includeArchived: true)) { group in
          Button(catalog.label(group.id) + (group.retired == true ? " · Archived" : "")) {
            editor.value = group
          }
        }
        Button("New " + kind.label, systemImage: "plus") {
          editor.value = CollectionRecord(kind: kind, name: "")
        }
      }
      .navigationTitle(kind.label + "s")
      .toolbar { Button("Done") { dismiss() } }
      if let draft = Binding($editor.value) {
        GroupForm(
          catalog: catalog, error: error,
          save: { edited in
            if save(edited) { editor.value = nil }
          }, draft: draft)
      }
    }
    #if os(macOS)
      .frame(width: 410, height: 430)
    #endif
    .onAppear {
      if catalog.groups(kind).isEmpty { editor.value = CollectionRecord(kind: kind, name: "") }
    }
  }
}

private struct GroupForm: View {
  let catalog: Catalog
  let error: String?
  let save: (CollectionRecord) -> Void
  @Binding var draft: CollectionRecord
  var body: some View {
    VStack(alignment: .leading) {
      TextField("Name", text: $draft.name).textFieldStyle(.roundedBorder)
      if let parent = draft.kind.parentKind {
        Picker("Parent " + parent.rawValue, selection: $draft.parentID) {
          Text("None").tag(nil as String?)
          ForEach(catalog.groups(parent).filter { $0.id != draft.id }) { group in
            Text(catalog.label(group.id)).tag(Optional(group.id))
          }
        }
      }
      #if TASKS
        if draft.kind == .tag {
          Toggle(
            "Allow only one child tag per task",
            isOn: Binding(
              get: { draft.exclusiveChildren == true }, set: { draft.exclusiveChildren = $0 }))
          if draft.revision > 0 {
            Toggle(
              "Archive tag",
              isOn: Binding(get: { draft.retired == true }, set: { draft.retired = $0 }))
            if !catalog.records.contains(where: { $0.parentID == draft.id }) {
              Picker("Merge into", selection: $draft.mergedInto) {
                Text("Keep separate").tag(nil as String?)
                ForEach(catalog.groups(.tag).filter { $0.id != draft.id }) { group in
                  Text(catalog.label(group.id)).tag(Optional(group.id))
                }
              }
              if draft.mergedInto != nil {
                Text(
                  "Saving will replace this tag on all tasks and in saved searches. This cannot be undone."
                ).foregroundStyle(.secondary).font(.caption)
              }
            }
          }
        }
      #endif
      if draft.kind == .template {
        TextEditor(text: $draft.body).font(.body).frame(minHeight: 110, maxHeight: 170)
          .overlay(RoundedRectangle(cornerRadius: 5).stroke(.secondary.opacity(0.3)))
      }
      if let error { Text(error).foregroundStyle(.red) }
      Button(draft.mergedInto == nil ? "Save" : "Merge tags") {
        draft.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        save(draft)
      }.disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .keyboardShortcut(.defaultAction)
    }.padding()
  }
}

struct OrganizationMenu: View {
  let kind: Kind
  let catalog: Catalog
  @Binding var collection: String?
  @Binding var tags: [String]?
  @Binding var managing: GroupKind?
  var body: some View {
    Menu {
      Picker(kind.primary.label, selection: $collection) {
        Text("Unfiled").tag(nil as String?)
        ForEach(catalog.groups(kind.primary)) { group in
          Text(catalog.label(group.id)).tag(Optional(group.id))
        }
      }
      Button("Manage " + kind.primary.label + "s…") { managing = kind.primary }
      if kind == .tasks { Button("Manage Areas…") { managing = .area } }
      Divider()
      ForEach(catalog.groups(.tag)) { tag in
        Toggle(
          catalog.label(tag.id),
          isOn: Binding(
            get: { tags?.contains(tag.id) == true },
            set: { enabled in
              var values = (tags ?? []).filter { $0 != tag.id }
              if enabled { values.append(tag.id) }
              tags = values.isEmpty ? nil : values.sorted()
            }))
      }
      Button("Manage Tags…") { managing = .tag }
    } label: {
      Label(collection == nil ? "Organize" : catalog.label(collection), systemImage: "folder")
      if let tags, !tags.isEmpty {
        Text(" · " + tags.map { catalog.label($0) }.joined(separator: ", "))
      }
    }.lineLimit(1)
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
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      date("Start", $start)
      date("Planned", $planned)
      date("Deadline", $deadline)
      HStack {
        if let at = reminder {
          DatePicker(
            "Remind me", selection: Binding(get: { reminder ?? at }, set: { reminder = $0 }))
          Button("Clear") { reminder = nil; alertMinutes = nil }
        } else {
          Button("Set reminder") {
            reminder = Date().addingTimeInterval(3600)
            alertMinutes = defaultEarlyAlert > 0 ? [defaultEarlyAlert] : nil
          }
        }
      }
      HStack {
        if reminder != nil {
          Menu("Early alerts") {
            ForEach([5, 10, 15, 30, 60, 120, 1440, 2880], id: \.self) { minutes in
              Toggle(minutes >= 1440 ? (minutes == 1440 ? "1 day before" : "2 days before") : "\(minutes) min before",
                isOn: Binding(get: { alertMinutes?.contains(minutes) == true }, set: { enabled in
                  var values = Set(alertMinutes ?? [])
                  if enabled { values.insert(minutes) } else { values.remove(minutes) }
                  alertMinutes = values.isEmpty ? nil : values.sorted()
                }))
            }
          }
          if let alertMinutes {
            Text(alertMinutes.map { "\($0)m" }.joined(separator: ", ") + " before").font(.caption)
          }
        }
      }
      if let until = snoozedUntil, until > Date() {
        Button("Cancel snooze until " + until.formatted()) { snoozedUntil = nil }
      }
      HStack {
        Text("Minutes")
        TextField(
          "Estimate",
          value: Binding<Int?>(
            get: { duration },
            set: { value in
              if let value {
                if value > 0 && value <= Int32.max { duration = value }
              } else {
                duration = nil
              }
            }), format: .number
        ).textFieldStyle(.roundedBorder)
        if duration != nil { Button("Clear") { duration = nil } }
      }
      Picker("Priority", selection: $priority) {
        Text("None").tag(nil as Int?)
        Text("Low").tag(Optional(1))
        Text("Medium").tag(Optional(2))
        Text("High").tag(Optional(3))
      }
      Menu("Defaults on this device") {
        Picker("New task priority", selection: $defaultPriority) {
          Text("None").tag(0)
          Text("Low").tag(1)
          Text("Medium").tag(2)
          Text("High").tag(3)
        }
        Picker("New task estimate", selection: $defaultDuration) {
          Text("None").tag(0)
          ForEach([5, 15, 30, 45, 60, 90, 120], id: \.self) { Text("\($0) min").tag($0) }
        }
        Picker("New reminder early alert", selection: $defaultEarlyAlert) {
          Text("None").tag(0)
          ForEach([5, 10, 15, 30], id: \.self) { Text("\($0) min before").tag($0) }
        }
        Picker("Snooze", selection: $snoozeMinutes) {
          ForEach([5, 10, 15, 30, 60, 120], id: \.self) { Text("\($0) min").tag($0) }
        }
      }
    }.padding().frame(idealWidth: 310)
  }
  func date(_ title: String, _ value: Binding<Date?>) -> some View {
    HStack {
      if let current = value.wrappedValue {
        DatePicker(
          title,
          selection: Binding(
            get: { value.wrappedValue ?? current }, set: { value.wrappedValue = $0 }),
          displayedComponents: .date)
        Button("Clear") { value.wrappedValue = nil }
      } else {
        Button("Set " + title) { value.wrappedValue = Date() }
      }
    }
  }
}

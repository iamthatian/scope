import SwiftUI
import UIKit

struct PhoneDetail: View {
  @AppStorage("HaruArtwork") private var artwork = true
  @ObservedObject var w: AppModel
  let id: UUID
  let open: (UUID) -> Void
  @Environment(\.dismiss) private var dismiss
  @Environment(\.dynamicTypeSize) private var typeSize
  @ViewState private var taskTitle = ""
  @ViewState private var scheduling = false
  var body: some View {
    if let row = w.item(id) {
      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          #if JOURNAL
            VStack(alignment: .leading, spacing: 6) {
              if artwork { HaruLandscape().frame(maxHeight: 112) }
              Text(row.date, format: .dateTime.weekday(.wide).month(.wide).day())
                .font(.system(.title, design: .serif, weight: .bold))
            }
            DisclosureGroup("Entry details") {
              DatePicker("Change entry date", selection: w.binding(row, \.date))
                .onChange(of: row.date) {
                  w.day = row.date
                  w.refreshTasks(force: true)
                }
              Button("Mood, activities and place") { w.reflection = row }.disabled(
                row.revision == 0
              )
              .sheet(item: $w.reflection) { item in ReflectionEditor(w: w, row: item) }
              Toggle(
                "Favorite",
                isOn: Binding(
                  get: { row.favorite == true },
                  set: { w.binding(row, \.favorite).wrappedValue = $0 }
                ))
            }
          #else
            #if TASKS
              TitleSuggestions(w: w, row: row)
            #endif
            HStack {
              #if TASKS
                Button {
                  w.toggle(row)
                } label: {
                  Image(systemName: row.completed == nil ? "circle" : "checkmark.circle.fill")
                }.accessibilityLabel("Toggle completed")
              #endif
              TextField(
                w.kind == .notes ? "Add title" : "Task", text: w.binding(row, \.title),
                axis: .vertical
              )
              .font(
                w.kind == .notes && row.title.isEmpty
                  ? .body : .system(.title, design: .serif, weight: .bold))
              Button {
                w.binding(row, \.pinned).wrappedValue = !row.pinned
              } label: {
                Image(systemName: row.pinned ? "pin.fill" : "pin")
              }.accessibilityLabel(row.pinned ? "Unpin" : "Pin")
            }
          #endif
          #if TASKS
            TaskSummary(row: row, scope: w.scope)
          TaskConnections(w:w,row:row){open($0.id)}
          #endif
          MobileWriting(library: w, row: row)
          if row.revision > 0 {
            OrganizationMenu(
              kind: w.kind, catalog: w.catalog,
              collection: Binding(
                get: { w.item(id)?.collectionID }, set: { w.assign(row, to: $0) }),
              tags: w.tags(for: row), managing: $w.managing)
          }
          #if TASKS
            (typeSize.isAccessibilitySize
              ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())) {
                Menu("Actions") {
                  TaskOptions(w: w, row: row)
                  Button("Duplicate") { w.duplicate(row) }
                }
                TaskProperties(w: w, row: row)
                if let start = row.focusStart { Text(start, style: .timer) }
              }
            DisclosureGroup("Schedule", isExpanded: $scheduling) {
              ScheduleFields(
                start: w.binding(row, \.start), planned: w.binding(row, \.planned),
                deadline: w.binding(row, \.date), duration: w.binding(row, \.duration),
                priority: w.binding(row, \.priority), reminder: w.binding(row, \.reminder),
                  alertMinutes: w.binding(row, \.alertMinutes),
                  snoozedUntil: w.binding(row, \.snoozedUntil))
              PlaceReminderButton(w: w, row: row)

            }.onChange(of: w.scheduleID, initial: true) {
              if w.scheduleID == id {
                scheduling = true
                w.scheduleID = nil
              }
            }
            .sheet(item: $w.repeatTask) { task in RepeatEditor(w: w, task: task) }
          #endif

          #if JOURNAL
            Button("Review this day", systemImage: "calendar") {
              w.day = row.date
              w.reviewing = true
            }
          #endif
          #if NOTES
            Button("Note details") { w.inspecting = row }
              .sheet(item: $w.inspecting) { note in NoteInspector(w: w, row: note) }
          #endif
          #if !TASKS
            ForEach(w.previews) { task in
              Button {
                w.togglePreview(task, from: row)
              } label: {
                Label(
                  task.title,
                  systemImage: task.completed != nil ? "checkmark.circle.fill" : "circle")
              }.disabled(!w.tasksAvailable || task.canceled || task.historical || task.trashed)
            }
            if w.tasksAvailable && row.revision > 0 {
              TextField("Create linked task", text: $taskTitle).onSubmit {
                if !taskTitle.isEmpty {
                  w.linkTask(taskTitle, from: row)
                  taskTitle = ""
                }
              }
            }
          #endif
        }.padding().disabled(row.trashed)
      }
      .background(Paper().ignoresSafeArea())
      .navigationBarTitleDisplayMode(.inline)
      #if TASKS
      .taskPanels(w)

      #endif
      .onAppear {
        #if JOURNAL
          if w.history && !w.onThisDay && !row.trashed { w.day = row.date }
        #endif
        w.selected = id
        w.refresh()
      }
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          References(library: w, row: row)
        }
        ToolbarItem(placement: .topBarTrailing) {
          Menu {
            PhoneNavigation(w: w, open: open)
            #if TASKS
              Button(row.completed == nil ? "Complete" : "Reopen") { w.toggle(row) }
                .keyboardShortcut(.return, modifiers: .command).disabled(row.trashed)
            #endif
            if row.revision > 0 {
              Button(
                row.trashed ? "Restore" : "Move to Trash", role: row.trashed ? nil : .destructive
              ) {
                w.trash(row)
                if w.item(row.id)?.trashed != row.trashed { dismiss() }
              }
              .keyboardShortcut(.delete, modifiers: .command)
            }
            Button("Settings", systemImage: "gearshape") { w.preferences = true }
          } label: {
            Label("Item actions", systemImage: "ellipsis.circle")
          }
        }
        ToolbarItemGroup(placement: .keyboard) {
          Spacer()
          Button("Done") {
            UIApplication.shared.sendAction(
              #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
          }
        }
      }
    } else {
      ContentUnavailableView("Unavailable", systemImage: "doc")
    }
  }
}

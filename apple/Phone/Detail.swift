import SwiftUI
import UIKit

struct PhoneDetail: View {
  @ObservedObject var w: AppModel
  let id: UUID
  let open: (UUID) -> Void
  @Environment(\.dismiss) private var dismiss
  @Environment(\.dynamicTypeSize) private var typeSize
  @FocusState private var editingTitle: Bool
  @ViewState private var showingProperties = false

  private func document(_ row: Row) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        #if JOURNAL
          VStack(alignment: .leading, spacing: 10) {
            TextField(
              row.date.formatted(date: .long, time: .omitted),
              text: Binding(
                get: { w.item(id)?.title ?? "" },
                set: { newValue in
                  let trimmed = newValue.trimmingCharacters(in: .newlines)
                  w.binding(row, \.title).wrappedValue = trimmed.isEmpty ? nil : trimmed
                }),
              axis: .vertical
            )
            .font(.system(.title, weight: .bold))
            .focused($editingTitle)

            HaruDatePicker(
              label: "Entry date and time",
              date: row.date,
              includeTime: true,
              variant: .inline,
              scale: .compact,
              popoverID: "phone-journal-date-\(row.id)"
            ) { date in
              w.binding(row, \.date).wrappedValue = date
              w.day = date
            }

            if row.revision > 0 || !row.body.isEmpty || row.hasCustomTitle {
              EntryMetadataBar(w: w, row: row)
            }
          }
        #else
          #if TASKS
            if let identifier = w.catalog.identifier(for: row) {
              Button { w.copyIdentifier(row) } label: {
                Text(verbatim: identifier).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
              }
              .buttonStyle(.plain)
              .haruTooltip("Copy identifier")
            }
            if editingTitle { TitleSuggestions(w: w, row: row) }
          #endif
          HStack {
            #if TASKS
              Button {
                w.toggle(row)
              } label: {
                Image(systemName: row.completed == nil ? "circle" : "checkmark.circle.fill").font(
                  .title2
                ).frame(minWidth: 44, minHeight: 44)
              }
              .haruTooltip(row.completed == nil ? "Complete" : "Reopen").accessibilityLabel("Toggle completed")
            #endif
            TextField(
              w.kind == .notes ? "Add title" : "Task", text: w.binding(row, \.title),
              axis: .vertical
            )
            .font(w.kind == .tasks ? .title2.bold() : .title.bold())
            .focused($editingTitle)
            Button {
              w.binding(row, \.pinned).wrappedValue = !row.pinned
            } label: {
              Image(systemName: row.pinned ? "pin.fill" : "pin").frame(
                minWidth: 44, minHeight: 44)
            }
            .haruTooltip(row.pinned ? "Unpin" : "Pin").accessibilityLabel(row.pinned ? "Unpin" : "Pin")
          }
        #endif
        MobileWriting(library: w, row: row)
        Divider()
        #if TASKS
          TaskSubtasksSection(w: w, row: row) { open($0.id) }
          Divider()
          TaskActivitySection(w: w, row: row)
        #else
          DisclosureGroup("Organize and link") {
            VStack(alignment: .leading, spacing: 16) {
              if row.revision > 0 {
                OrganizationMenu(
                  kind: w.kind, catalog: w.catalog,
                  collection: Binding(
                    get: { w.item(id)?.collectionID }, set: { w.assign(row, to: $0) }),
                  tags: w.tags(for: row), managing: $w.managing)
              }
            }.padding(.vertical, 12)
          }.foregroundStyle(.secondary)
        #endif
      }.padding(.horizontal, 20).padding(.vertical, 12).disabled(row.trashed)
    }
  }

  var body: some View {
    if let row = w.item(id) {
      Group {
        #if NOTES
          if row.revision > 0 && !row.trashed && w.showsBoard(id) {
            NoteBoard(w: w, id: id, embedded: true).id(id)
          } else {
            document(row)
          }
        #else
          document(row)
        #endif
      }
      .background(Paper().ignoresSafeArea())
      .haruDomainTheme(w.kind)
      .haruPresentationScope()
      #if TASKS
        .overlay(alignment: .bottom) {
          if w.scope != .trash && w.selecting && !w.selection.isEmpty {
            BatchBar(w: w)
              .animation(.snappy(duration: 0.22), value: w.selecting)
          }
        }
      #endif
      .navigationBarTitleDisplayMode(.inline)
      .toolbar(.hidden, for: .tabBar)
      #if TASKS
        .taskPanels(w)
        .onChange(of: w.scheduleID, initial: true) {
          if w.scheduleID == id {
            showingProperties = true
            w.scheduleID = nil
          }
        }
        .sheet(isPresented: $showingProperties) {
          NavigationStack {
            TaskPropertiesInspector(w: w, row: row)
              .navigationTitle("Properties")
              .navigationBarTitleDisplayMode(.inline)
              .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                  HaruButton("Done") { showingProperties = false }
                }
              }
          }
          .presentationDetents([.medium, .large])
          .sheet(item: $w.repeatTask) { task in RepeatEditor(w: w, task: task).haruTooltipHost() }.haruTooltipHost()
        }
        .sheet(item: $w.repeatTask) { task in RepeatEditor(w: w, task: task).haruTooltipHost() }
      #endif
      .onAppear {
        #if JOURNAL
          if w.history && !row.trashed { w.day = row.date }
        #endif
        w.selected = id
        w.refresh()
      }
      #if NOTES
        .sheet(item: $w.inspecting) { note in NoteInspector(w: w, row: note).haruTooltipHost() }
      #endif
      .toolbar {
        #if TASKS
          if !row.trashed {
            ToolbarItem(placement: .topBarTrailing) {
              HaruButton("Properties", systemImage: "slider.horizontal.3") {
                showingProperties = true
              }
            }
          }
        #endif
        #if NOTES
          if row.revision > 0 && !row.trashed {
            ToolbarItem(placement: .principal) {
              HaruButton(w.showsBoard(id) ? "Note" : "Whiteboard") { w.toggleBoard(id) }.font(.subheadline.weight(.medium))
            }
            ToolbarItem(placement: .topBarTrailing) {
              HaruButton("Note details", systemImage: "info.circle") { w.inspecting = row }
            }
          }
        #endif
        ToolbarItem(placement: .topBarTrailing) {
          References(library: w, row: row)
        }
        ToolbarItem(placement: .topBarTrailing) {
          HaruActionPopover {
            PhoneNavigation(w: w, open: open)
            #if TASKS
              HaruButton(row.completed == nil ? "Complete" : "Reopen") { w.toggle(row) }
                .keyboardShortcut(.return, modifiers: .command).disabled(row.trashed)
              TaskOptions(w: w, row: row)
              HaruButton("Copy link", systemImage: "link") { w.copyLinks([row]) }
              TaskIdentifierActions(w: w, row: row)
              if row.revision > 0 && !row.trashed {
                HaruButton("View connections", systemImage: "arrow.triangle.branch") {
                  w.showGraph(row.id)
                  dismiss()
                }
              }
              HaruButton("Duplicate") { w.duplicate(row) }
            #endif
            if row.revision > 0 {
              HaruButton(
                row.trashed ? "Restore" : "Move to Trash", role: row.trashed ? nil : .destructive
              ) {
                w.trash(row)
                if w.item(row.id)?.trashed != row.trashed { dismiss() }
              }
              .keyboardShortcut(.delete, modifiers: .command)
            }
            HaruButton("Settings", systemImage: "gearshape") { w.preferences = true }
          } label: {
            Label("Item actions", systemImage: "ellipsis.circle")
          }
          .haruTooltip(String(localized: "Item actions"))
        }
        ToolbarItemGroup(placement: .keyboard) {
          Spacer()
          HaruButton("Done") {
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

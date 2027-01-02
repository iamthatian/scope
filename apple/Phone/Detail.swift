import SwiftUI
import UIKit

struct PhoneDetail: View {
  @ObservedObject var w: AppModel
  let id: UUID
  var closePane: (() -> Void)? = nil
  let open: (UUID) -> Void
  @Environment(\.dismiss) private var dismiss
  @Environment(\.dynamicTypeSize) private var typeSize
  #if TASKS || NOTES
  @ViewState private var editingTitle = false
  #endif
  #if TASKS
  @StateObject private var titleCompletion = TaskCompletionController()
  @ViewState private var titleDraft = TaskTitleDraft()
  #endif
  @ViewState private var showingProperties = false

  private func closeDetail() {
    if let closePane { closePane() } else { dismiss() }
  }

  private func document(_ row: Row) -> some View {
    TaskViewport { documentBody(row) }.id(row.id).environment(\.nativeInspectorControls, true)
  }

  @ViewBuilder
  private func documentBody(_ row: Row) -> some View {
      let readOnly = row.trashed || w.isReadOnly(row.id)
      VStack(alignment: .leading, spacing: 14) {
        DocumentRecoveryNotice(library: w, id: row.id)
        VStack(alignment: .leading, spacing: 18) {
        #if JOURNAL
          VStack(alignment: .leading, spacing: 10) {
            EntryTitleField(w: w, row: row).id(row.id)

            HaruDatePicker(
              label: "Entry date and time",
              date: row.date,
              includeTime: true,
              variant: .inline,
              scale: .compact,
              popoverID: "phone-journal-date-\(row.id)"
            ) { date in
              w.update(row.id) { $0.date = date }
              w.day = date
            }

            if row.revision > 0 || !row.body.isEmpty || row.hasCustomTitle {
              EntryMetadataBar(w: w, row: row).id(row.id)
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
          #endif
          HStack {
            #if TASKS
              TaskStateControl(w: w, row: row, size: 22, hitTarget: 44)
              TaskTitleField(text: titleDraft.binding(for: row, in: w), editing: $editingTitle,
                completion: titleCompletion, onEditingEnded: { titleDraft.flush(for: row.id, in: w) })
                .onAppear {
                  w.prepareTitleEditing()
                  TaskSearchWarmup.start()
                  titleCompletion.configureTitle(for: row.id, in: w)
                  titleCompletion.prepare()
                }
                .onChange(of: row.id) { oldID, newID in
                  titleDraft.flush(for: oldID, in: w)
                  titleCompletion.configureTitle(for: newID, in: w)
                }
                .onDisappear { titleDraft.flush(for: row.id, in: w) }
            #else
              TaskTitleField(
                text: .init(
                  get: { (w.item(row.id) ?? row).title },
                  set: { title in w.update(row.id) { $0.title = title } }),
                editing: $editingTitle,
                placeholder: "Add title", accessibilityTitle: "Add title", style: .title1)
            #endif
            NativeChoice(label: row.pinned ? "Unpin" : "Pin", title: "",
              symbol: row.pinned ? "pin.fill" : "pin", action: {
                w.update(row.id) { $0.pinned = !row.pinned }
              }).frame(width: 44)
            .haruTooltip(row.pinned ? "Unpin" : "Pin").accessibilityLabel(row.pinned ? "Unpin" : "Pin")
          }
        #endif
        MobileWriting(library: w, row: row)
        Divider()
        #if TASKS
          TaskSubtasksSection(w: w, row: row) { open($0.id) }
          TaskCommentsSection(w: w, row: row)
        #else
          DisclosureGroup("Organize and link") {
            VStack(alignment: .leading, spacing: 16) {
              if row.revision > 0 {
                OrganizationMenu(
                  kind: w.kind, catalog: w.catalog,
                  collection: Binding(
                    get: { w.item(id)?.collectionID }, set: { w.assign(row, to: $0) }),
                  tags: Binding(get: { w.item(row.id)?.tagIDs }, set: { w.setTags($0, for: row.id) }), managing: $w.managing)
              }
            }.padding(.vertical, 12)
          }.foregroundStyle(.secondary)
        #endif
        }.disabled(readOnly)
      }.padding(.horizontal, 20).padding(.vertical, 12)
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
      .toolbar(closePane == nil ? .hidden : .automatic, for: .tabBar)
      #if TASKS
        .taskPanels(w)
        .onChange(of: w.scheduleID, initial: true) {
          if w.scheduleID == id {
            showingProperties = true
            w.scheduleID = nil
          }
        }
        .sheet(isPresented: $showingProperties) {
          PhoneProperties(content: TaskPropertiesInspector(w: w, row: row)) { showingProperties = false }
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
        if let closePane {
          ToolbarItem(placement: .topBarLeading) {
            Button(action: closePane) { Label("Back", systemImage: "chevron.backward") }
              .keyboardShortcut(.cancelAction)
          }
        }
        #if TASKS
          if w.hasActiveFocus {
            ToolbarItem(placement: .topBarTrailing) {
              Button { w.requestFocus() } label: { FocusLabel(w: w) }
                .accessibilityLabel("Manage focus session")
            }
          }
          if row.trashed {
            ToolbarItem(placement: .topBarTrailing) {
              TaskMetadataFooter(w: w, row: row)
            }
          } else {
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
                .keyboardShortcut(.return, modifiers: .command).disabled(row.trashed || w.isReadOnly(row.id))
              TaskOptions(w: w, row: row).disabled(row.trashed || w.isReadOnly(row.id))
              HaruButton("Copy link", systemImage: "link") { w.copyLinks([row]) }
              TaskIdentifierActions(w: w, row: row)
              if row.revision > 0 && !row.trashed {
                HaruButton("View connections", systemImage: "arrow.triangle.branch") {
                  w.showGraph(row.id)
                  closeDetail()
                }
              }
              HaruButton("Duplicate") { w.duplicate(row) }.disabled(row.trashed || w.isReadOnly(row.id))
            #endif
            if row.revision > 0 {
              HaruButton(
                row.trashed ? "Restore" : "Move to Trash", role: row.trashed ? nil : .destructive
              ) {
                w.trash(row)
                if w.item(row.id)?.trashed != row.trashed { closeDetail() }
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

#if TASKS
private struct PhoneProperties<Content: View>: UIViewControllerRepresentable {
  let content: Content
  let done: () -> Void

  func makeUIViewController(context: Context) -> UINavigationController {
    let host = UIHostingController(rootView: AnyView(content.environment(\.self, context.environment)))
    host.navigationItem.title = String(localized: "Properties")
    host.navigationItem.largeTitleDisplayMode = .never
    host.navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done,
      primaryAction: UIAction { [done] _ in done() })
    return UINavigationController(rootViewController: host)
  }

  func updateUIViewController(_ navigation: UINavigationController, context: Context) {
    let host = navigation.viewControllers.first as? UIHostingController<AnyView>
    host?.rootView = AnyView(content.environment(\.self, context.environment))
  }
}
#endif

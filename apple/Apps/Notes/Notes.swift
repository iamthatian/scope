import SwiftUI

struct Product: View {
  @Environment(\.openWindow) private var openWindow
  @AppStorage("HaruArtwork") private var artwork = true
  private typealias PaneState<Value> = SwiftUI.State<Value>
  @PaneState private var activePane: UUID?
  static let kind = Kind.notes
  static let width: CGFloat = 1060
  @ObservedObject var w: AppModel
  var body: some View {
    HStack(spacing: 0) {
      if !w.hiddenIndex {
        VStack(alignment: .leading, spacing: 12) {
          HStack {
            HaruSignature(kind: .notes)
            Spacer()
            Menu {
              Button("All notes") { w.browse() }
              ForEach(w.groups, id: \.self) { folder in
                Button(w.catalog.label(folder)) { w.browse(group: folder) }
              }
              Divider()
              Button("Archive") { w.browse(.archive) }
              Button("Manage folders…") { w.managing = .folder }
            } label: {
              HStack {
                Text(
                  w.scope == .trash
                    ? "Trash"
                    : w.scope == .archive
                      ? "Archive" : w.group.isEmpty ? "All" : w.catalog.label(w.group)
                ).lineLimit(1)
                  .font(.headline)
                Image(systemName: "chevron.down").font(.caption)
              }
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize(
              horizontal: false, vertical: true)
            if w.scope == .all && !w.selecting {
              Button {
                w.create()
              } label: {
                Image(systemName: "square.and.pencil").font(.title2)
              }.buttonStyle(.plain).help("New note (⌘N)").accessibilityLabel("New note")
            }
          }
          let rows = w.visible
          let firstUnpinned = rows.first(where: { !$0.pinned })?.id
          ScrollViewReader { proxy in
            ScrollView {
              LazyVStack(alignment: .leading, spacing: 4, pinnedViews: [.sectionHeaders]) {
                if artwork && w.query.isEmpty && !w.selecting && w.scope == .all {
                  HaruLandscape().frame(height: 90)
                }
                Section {
                  ForEach(rows) { row in
                    if row.id == rows.first?.id && row.pinned {
                      SectionCaption(name: "Pinned")
                    }
                    if row.id == firstUnpinned && rows.first?.pinned == true {
                      SectionCaption(name: "Notes")
                    }
                    Button {
                      w.choose(row.id, in: w.visible)
                    } label: {
                      VStack(alignment: .leading, spacing: 6) {
                        HStack {
                          if w.selecting {
                            Image(
                              systemName: w.selection.contains(row.id)
                                ? "checkmark.square.fill" : "square")
                          }
                          if row.pinned {
                            Image(systemName: "pin.fill").foregroundStyle(Kind.notes.tint)
                          }
                          Text(row.name).draggable(row.referenceText).font(
                            .system(size: 15, weight: .semibold)
                          ).lineLimit(1)
                        }
                        if let excerpt = w.excerpt(row.id) {
                          excerpt.lineLimit(2).multilineTextAlignment(.leading).foregroundStyle(.secondary)
                        } else if let preview = row.listPreview(matching: w.query) {
                          Text(preview).lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .foregroundStyle(.secondary)
                        }
                        HStack {
                          Text(row.modified, format: .dateTime.month().day())
                          if row.collectionID != nil {
                            Label(w.catalog.label(row.collectionID), systemImage: "folder")
                              .lineLimit(
                                1)
                          }
                        }.font(.caption).foregroundStyle(.secondary)
                      }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(
                        Kind.notes.tint.opacity(
                          (w.selecting ? w.selection.contains(row.id) : w.selected == row.id)
                            ? 0.16 : 0), in: .rect(cornerRadius: 10)
                      ).contentShape(Rectangle())
                    }.buttonStyle(.plain).id(row.id).referenceTarget(w, row).contextMenu {
                      Button("Move up") { w.move(row, -1) }
                      Button("Move down") { w.move(row, 1) }
                    }
                  }
                  SearchContinuation(library: w)
                } header: {
                  VStack(alignment: .leading, spacing: 12) {
                    Search(w: w)
                    if !rows.isEmpty || w.selecting {
                      HStack {
                        if !w.selecting {
                          Picker("Sort", selection: $w.sort) {
                            Text("Recently edited").tag("recent")
                            Text("Oldest first").tag("oldest")
                            Text("Title").tag("title")
                            Text("Manual").tag("manual")
                          }.labelsHidden()
                        }
                        if w.scope != .trash { SelectionTools(library: w, rows: rows) }
                      }
                    }
                  }.padding(.vertical, 8).background(Paper(sidebar: true))
                }
              }
            }.modifier(ListViewport(w: w, proxy: proxy))
          }
          if w.scope != .trash || !rows.isEmpty || w.filter != SearchFilter() {
            Button {
              w.browse(w.scope == .trash ? .all : .trash)
            } label: {
              Label(
                w.scope == .trash ? "All notes" : "Trash",
                systemImage: w.scope == .trash ? "arrow.left" : "trash")
            }.buttonStyle(.plain).foregroundStyle(.secondary)
          }
        }.padding(18).frame(width: 310).background(Paper(sidebar: true))
        Divider()
      }
      VStack(spacing: 0) {
        HStack(spacing: 16) {
          Button("Toggle sidebar", systemImage: "sidebar.left") { w.hiddenIndex.toggle() }
            .labelStyle(.iconOnly).help("Toggle sidebar")

          if let row = w.item(w.selected), w.splitID == nil {
            if row.revision > 0 && !row.trashed { Organize(w: w, row: row) }
            Spacer()
            if row.revision > 0 {
              Text(row.modified, format: .dateTime.month().day().hour().minute()).font(.callout)
              if !row.trashed {
                Button("Split editor", systemImage: "rectangle.split.2x1") { w.toggleSplit() }
                  .labelStyle(.iconOnly).help("Open another note alongside this one")
              }
              actions(row)
            }
          } else {
            Spacer()
            if w.splitID != nil {
              Button("Close split", systemImage: "rectangle.split.2x1") {
                w.toggleSplit()
              }.keyboardShortcut(.cancelAction)
            }
          }
        }.buttonStyle(.plain).foregroundStyle(.secondary).padding(.horizontal, 24).padding(.top, 20)
        if let left = w.item(w.splitID), !left.trashed {
          HSplitView {
            pane(left, secondary: true)
            if let right = w.item(w.selected), right.id != left.id {
              pane(right, secondary: false)
            } else {
              SplitPicker(w: w, excluding: left.id).frame(minWidth: 300)
            }
          }.padding(.top, 12)
        } else if let row = w.item(w.selected) {
          Manuscript(w: w, row: row).id(row.id).frame(maxWidth: w.wide ? .infinity : 680)
            .padding(.horizontal, 44).padding(.top, 28).padding(.bottom, 24)
        } else {
          ContentUnavailableView {
            Label(
              w.emptyTitle,
              systemImage: w.scope == .trash
                ? "trash" : w.scope == .archive ? "archivebox" : "square.and.pencil")
          } actions: {
            if w.filter != SearchFilter() {
              Button("Clear filters") { w.filter = SearchFilter() }
            } else if w.scope != .all {
              Button("Back to all notes") { w.browse() }
            } else {
              Button("New note   ⌘N") { w.create() }
            }
          }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }.frame(maxWidth: .infinity).background(Paper())
    }.sheet(item: $w.inspecting) { NoteInspector(w: w, row: $0) }.onChange(of: w.searchRequest) {
      w.hiddenIndex = false
    }.onChange(of: w.splitID) { activePane = nil }.onChange(of: w.selected) {
      activePane = w.selected
    }
  }
  private func pane(_ row: Note, secondary: Bool) -> some View {
    VStack(spacing: 14) {
      HStack {
        if row.revision > 0 {
          Organize(w: w, row: row)
          Spacer()
          actions(row)
        }
      }.foregroundStyle(.secondary)
      Manuscript(w: w, row: row, secondary: secondary, onFocus: { activePane = row.id }).id(row.id)
    }.padding(16).frame(minWidth: 310)
      .overlay(alignment: .top) {
        Rectangle().fill(Kind.notes.tint).frame(height: 2)
          .opacity((activePane ?? w.selected) == row.id ? 1 : 0)
      }
  }

  private func actions(_ row: Note) -> some View {
    Menu {
      Text(row.name)
      Button("Open in new window", systemImage: "macwindow.badge.plus") {
        openWindow(value: row.id)
      }
      if row.trashed {
        Button("Restore", systemImage: "arrow.uturn.left") { w.trash(row) }
      } else {
        Button("Properties and related notes", systemImage: "info.circle") { w.inspecting = row }
        Button(row.pinned ? "Unpin" : "Pin", systemImage: "pin") {
          w.binding(row, \.pinned).wrappedValue.toggle()
        }
        Divider()
        Button(row.archived == true ? "Unarchive" : "Archive", systemImage: "archivebox") {
          w.archive(row)
        }
        Button("Move “\(row.name)” to Trash", role: .destructive) { w.trash(row) }
      }
    } label: {
      Label("Actions for " + row.name, systemImage: "ellipsis.circle").labelStyle(.iconOnly)
    }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help(
      "Actions for " + row.name)
  }
}

extension Notebook {
  func toggleSplit() {
    if let splitID {
      if selected == nil { selected = splitID }
      self.splitID = nil
    } else if let row = item(selected), row.revision > 0, !row.trashed {
      splitID = row.id
    }
  }
}

struct NoteViewCommands: View {
  @ObservedObject var w: Notebook
  var body: some View {
    Button(w.hiddenIndex ? "Show Sidebar" : "Hide Sidebar") { w.hiddenIndex.toggle() }
      .keyboardShortcut("s", modifiers: [.command, .control])
    Button(w.splitID == nil ? "Split Editor" : "Close Split") { w.toggleSplit() }
      .disabled(w.splitID == nil && ((w.item(w.selected)?.revision ?? 0) == 0 || w.scope == .trash))
    Button(w.wide ? "Use Reading Width" : "Use Full Width") { w.wide.toggle() }
      .disabled(w.splitID != nil)
  }
}

private struct SplitPicker: View {
  @ObservedObject var w: Notebook
  let excluding: UUID
  private typealias PickerState<Value> = SwiftUI.State<Value>
  @PickerState private var query = ""
  @FocusState private var searching: Bool
  var body: some View {
    let choices = w.visible.filter {
      $0.id != excluding && !$0.trashed
        && (query.isEmpty || $0.name.localizedStandardContains(query)
          || $0.body.localizedStandardContains(query))
    }
    VStack(alignment: .leading, spacing: 16) {
      Text("Choose another note").font(.title2.bold())
      TextField("Find a note", text: $query).textFieldStyle(.roundedBorder).focused($searching)
        .onSubmit { if let first = choices.first { w.selected = first.id } }
      if choices.isEmpty {
        Text("No other notes in this view").foregroundStyle(.secondary)
        Button("Create note") { w.create() }
      }
      ScrollView {
        LazyVStack(alignment: .leading) {
          ForEach(choices) { note in
            Button {
              w.selected = note.id
            } label: {
              Label(note.name, systemImage: "doc.text").lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 7)
                .contentShape(Rectangle())
            }.buttonStyle(.plain)
          }
        }
      }
    }.padding(22).onAppear { searching = true }
  }
}

struct NoteWindow: View {
  @ObservedObject var w: AppModel
  let id: UUID?
  var body: some View {
    VStack {
      if let error = w.error { Text(error).foregroundStyle(.red) }
      if let row = w.item(id) {
        Manuscript(w: w, row: row, secondary: true).id(row.id).navigationTitle(row.name)
      } else {
        Text("This note is unavailable.")
      }
    }.padding(24).frame(minWidth: 480, minHeight: 400)
  }
}

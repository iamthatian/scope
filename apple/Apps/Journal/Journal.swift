import SwiftUI

struct Product: View {
  private typealias DayPickerState<Value> = SwiftUI.State<Value>
  static let kind = Kind.journal
  static let width: CGFloat = 850
  @ObservedObject var w: AppModel
  @DayPickerState private var pickingDay = false
  @DayPickerState private var editingDate = false
  @AppStorage("HaruArtwork") private var artwork = true
  @AppStorage("JournalWeekVisible") private var showWeek = false
  let calendar = Calendar.current
  var days: [Date] {
    let start = calendar.dateInterval(of: .weekOfYear, for: w.day)?.start ?? w.day
    return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
  }
  func shift(_ n: Int) {
    if let date = calendar.date(byAdding: .day, value: n, to: w.day) { w.jump(date) }
  }
  @ViewBuilder private var entryDetails: some View {
    HStack(spacing: 15) {
      if let row = w.item(w.selected), row.revision > 0 {
        Button {
          editingDate.toggle()
        } label: {
          Label(row.date.formatted(date: .omitted, time: .shortened), systemImage: "clock")
        }.accessibilityLabel("Change entry date and time").accessibilityValue(row.date.formatted())
          .help("Change entry date and time").popover(isPresented: $editingDate) {
            DatePicker(
              "Change entry date",
              selection: Binding(
                get: { row.date },
                set: { date in
                  w.binding(row, \.date).wrappedValue = date
                  w.day = date
                  w.refreshTasks(force: true)
                })
            ).padding()
          }.disabled(row.trashed)
      }
      if let row = w.item(w.selected), row.revision > 0 {
        Button {
          w.binding(row, \.favorite).wrappedValue = row.favorite != true
          if !w.visible.contains(where: { $0.id == row.id }) { w.selected = w.visible.first?.id }
        } label: {
          Image(systemName: row.favorite == true ? "star.fill" : "star")
        }
        .buttonStyle(.plain).disabled(row.trashed).help("Favorite").accessibilityLabel(
          row.favorite == true ? "Remove from favorites" : "Add to favorites")
        Button("Reflection", systemImage: "face.smiling") { w.reflection = row }.labelStyle(
          .iconOnly
        ).disabled(row.trashed).help("Mood, activities and place")
        Menu {
          Organize(w: w, row: row)
          Button("Move to Trash", systemImage: "trash", role: .destructive) { w.trash(row) }
        } label: {
          Label("Entry actions", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
      }
    }.buttonStyle(.plain).foregroundStyle(.secondary)
  }
  var body: some View {
    HStack(spacing: 0) {
      if w.history {
        VStack(alignment: .leading, spacing: 14) {
          Text(w.scope == .trash ? "Trash" : "Entries").font(.title.bold())
          Search(w: w)
          if w.scope != .trash {
            Toggle("Favorites", isOn: $w.favoritesOnly).onChange(of: w.favoritesOnly) {
              if !w.visible.contains(where: { $0.id == w.selected }) {
                w.selected = w.visible.first?.id
              }
            }
            Toggle("On This Day", isOn: $w.onThisDay).onChange(of: w.onThisDay) {
              if !w.visible.contains(where: { $0.id == w.selected }) {
                w.selected = w.visible.first?.id
              }
            }
            HStack {
              if !w.selecting {
                Text(w.visible.count == 1 ? "1 entry" : "\(w.visible.count) entries")
                  .foregroundStyle(.secondary)
              }
              SelectionTools(library: w, rows: w.visible)
            }
          }
          ScrollViewReader { proxy in
            ScrollView {
              LazyVStack(alignment: .leading, spacing: 6) {
                ForEach(w.visible) { entry in
                  Button {
                    w.choose(entry.id, in: w.visible)
                  } label: {
                    VStack(alignment: .leading, spacing: 5) {
                      if w.selecting {
                        Image(
                          systemName: w.selection.contains(entry.id)
                            ? "checkmark.square.fill" : "square")
                      }
                      Text(entry.date, format: .dateTime.month().day().year()).draggable(
                        entry.referenceText
                      ).font(
                        .headline)
                      (w.excerpt(entry.id) ?? Text(entry.body.isEmpty ? entry.name : entry.body.passage(matching: w.query)))
                        .foregroundStyle(.secondary)
                        .lineLimit(2).multilineTextAlignment(.leading)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(10).background(
                      Kind.journal.tint.opacity(
                        (w.selecting ? w.selection.contains(entry.id) : w.selected == entry.id)
                          ? 0.16 : 0),
                      in: .rect(cornerRadius: 8))
                  }.buttonStyle(.plain).id(entry.id).referenceTarget(w, entry)
                }
                SearchContinuation(library: w)
              }
            }.modifier(ListViewport(w: w, proxy: proxy))
          }
          if w.scope != .trash || !w.visible.isEmpty {
            Button(w.scope == .trash ? "All entries" : "Trash") {
              w.browse(w.scope == .trash ? .all : .trash)
            }
          }
        }.padding(16).frame(width: 226).background(Paper(sidebar: true))
      }
      VStack(alignment: .leading, spacing: 12) {
        HStack(spacing: 14) {
          Button {
            if w.history {
              w.jump(w.displayedDay)
            } else {
              w.history = true
              w.browse()
            }
          } label: {
            Label("Entries", systemImage: "sidebar.left")
          }
          Menu {
            Picker(
              "Journal",
              selection: Binding(
                get: { w.journalID },
                set: {
                  w.journalID = $0
                  w.browse()
                })
            ) {
              Text("All journals").tag(nil as String?)
              ForEach(w.catalog.groups(.journal)) { group in
                Text(group.name).tag(Optional(group.id))
              }
            }
            Button("Review and statistics…") { w.reviewing = true }
            Button("Manage Journals…") { w.managing = .journal }
          } label: {
            Text(w.journalID == nil ? "All journals" : w.catalog.label(w.journalID))
          }
          .fixedSize()
          Spacer()
          if w.scope != .trash {
            if !w.history {
              Button(
                showWeek ? "Hide week" : "Show week", systemImage: "calendar.day.timeline.left"
              ) {
                showWeek.toggle()
              }.labelStyle(.iconOnly).help(showWeek ? "Hide week" : "Show week")
            }
            if !w.history
              && (w.visible.count > 1 || (!w.visible.isEmpty && w.selected == w.blankPage?.id))
            {
              Menu(
                w.visible.count == 1
                  ? "1 entry on this day" : "\(w.visible.count) entries on this day"
              ) {
                ForEach(w.visible) { entry in
                  Button(
                    String(entry.body.prefix(36)).isEmpty
                      ? entry.name : String(entry.body.prefix(36))
                  ) { w.selected = entry.id }
                }
              }.fixedSize()
            }
            if !calendar.isDateInToday(w.displayedDay) || w.history {
              Button("Today") { w.jump(Date()) }
            }
            Button {
              w.create()
            } label: {
              Image(systemName: "square.and.pencil")
            }.help("New entry on " + w.displayedDay.formatted(date: .long, time: .omitted))
              .accessibilityLabel(
                "New entry on " + w.displayedDay.formatted(date: .long, time: .omitted))
          }
        }.foregroundStyle(.secondary).buttonStyle(.plain)
        if w.scope != .trash {
          let date = w.displayedDay
          HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 12) {
              Button {
                pickingDay.toggle()
              } label: {
                VStack(alignment: .leading, spacing: 5) {
                  HStack {
                    Text(date, format: .dateTime.weekday(.wide))
                    Text("·")
                    Text(date, format: .dateTime.year())
                  }.foregroundStyle(Kind.journal.tint)
                  HStack {
                    Text(date, format: .dateTime.month(.wide).day())
                      .font(.system(size: 32, weight: .bold, design: .serif))
                    Image(systemName: "chevron.down").font(.caption).foregroundStyle(.secondary)
                  }
                }
              }.buttonStyle(.plain).help("Go to date")
                .accessibilityHint("Opens the calendar")
                .popover(isPresented: $pickingDay) {
                  DatePicker(
                    "Go to date",
                    selection: Binding(
                      get: { w.displayedDay },
                      set: {
                        w.jump($0)
                        pickingDay = false
                      }), displayedComponents: .date
                  ).datePickerStyle(.graphical).padding()
                }
              entryDetails
            }
            Spacer(minLength: 0)
            if artwork {
              HaruLandscape().frame(maxWidth: 350).frame(height: 116).layoutPriority(-1)
            }
          }
        }
        if !w.history && showWeek {
          HStack {
            Button {
              shift(-7)
            } label: {
              Image(systemName: "chevron.left")
            }.accessibilityLabel("Previous week").help("Previous week")
            ForEach(days, id: \.self) { date in
              let active = calendar.isDate(date, inSameDayAs: w.day)
              let written = w.items.contains {
                !$0.trashed && w.matchesTag($0)
                  && (w.journalID == nil || w.journalID == $0.collectionID)
                  && calendar.isDate($0.date, inSameDayAs: date)
              }
              Button {
                w.jump(date)
              } label: {
                VStack(spacing: 6) {
                  Text(date, format: .dateTime.weekday(.abbreviated)).font(.caption)
                    .foregroundStyle(.secondary)
                  Text(date, format: .dateTime.day()).font(
                    .system(size: 18, weight: .medium, design: .rounded)
                  ).frame(width: 36, height: 36).foregroundStyle(active ? Color.white : .primary)
                    .background(active ? Kind.journal.stamp : .clear, in: Circle())
                  Circle().fill(written ? Kind.journal.tint : .clear).frame(width: 4, height: 4)
                }.frame(maxWidth: .infinity).contentShape(Rectangle())
              }
            }
            Button {
              shift(7)
            } label: {
              Image(systemName: "chevron.right")
            }.accessibilityLabel("Next week").help("Next week")
          }.buttonStyle(.plain).padding(8).background(
            Kind.journal.tint.opacity(0.055), in: .rect(cornerRadius: 14))
        }
        if w.scope == .trash, let row = w.item(w.selected) { ItemActions(w: w, row: row) }
        if let row = w.item(w.selected) {
          Manuscript(w: w, row: row).id(row.id)
        } else if w.scope == .trash {
          ContentUnavailableView {
            Label(w.query.isEmpty ? "Trash is empty" : "No matching entries", systemImage: "trash")
          } actions: {
            Button("Back to entries") { w.browse() }
          }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if w.history || w.filter != SearchFilter() {
          ContentUnavailableView {
            Label(
              w.favoritesOnly
                ? "No favorite entries"
                : w.onThisDay ? "No earlier entries on this day" : "No matching entries",
              systemImage: "book")
          } actions: {
            Button("Show all entries") {
              w.favoritesOnly = false
              w.onThisDay = false
              w.journalID = nil
              w.filter = SearchFilter()
              w.history = true
              w.browse()
            }
          }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
          Button("Write an entry") { w.resumeDay() }
        }
      }.padding(.vertical, 18).padding(.horizontal, 36).frame(maxWidth: 800).frame(
        maxWidth: .infinity)
    }.onAppear { if w.selected == nil { w.resumeDay() } }
      .sheet(item: $w.reflection) { row in ReflectionEditor(w: w, row: row) }
      .sheet(isPresented: $w.reviewing) { JournalReview(w: w) }
      .background(Paper()).onChange(of: w.searchRequest) {
        w.history = true
        w.browse()
      }
  }
}

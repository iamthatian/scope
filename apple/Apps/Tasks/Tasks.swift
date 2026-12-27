import SwiftUI

extension Scope {
  var icon: String {
    switch self {
    case .all: "square.stack"
    case .inbox: "tray.fill"
    case .today: "sun.max.fill"
    case .upcoming: "calendar"
    case .anytime: "square.stack.3d.up"
    case .waiting: "hourglass"
    case .someday: "moon"
    case .canceled: "xmark.circle"
    case .done: "checkmark.circle.fill"
    case .trash: "trash"
    }
  }
  var label: String { self == .all ? "All tasks" : rawValue }
  var color: Color {
    switch self {
    case .all, .inbox: Kind.notes.tint
    case .today: Kind.journal.tint
    case .upcoming: Kind.notes.tint
    case .anytime: Kind.tasks.tint
    case .done: Kind.tasks.tint
    case .trash, .waiting, .someday, .canceled: .secondary
    }
  }
}
struct Product: View {
  static let kind = Kind.tasks
  static let width: CGFloat = 940
  @ObservedObject var w: AppModel
  @StateObject private var calendar = AppleCalendar()
  @AppStorage("HaruArtwork") private var artwork = true
  @FocusState var adding: Bool
  @FocusState var listFocused: Bool
  var tasks: [Todo] { w.items.filter { !$0.trashed } }
  var completed: Int {
    tasks.filter { $0.completed.map(Calendar.current.isDateInToday) == true }.count
  }
  var body: some View {
    HStack(spacing: 0) {
      ScrollView {
        VStack(alignment: .leading, spacing: 5) {
          HaruSignature(kind: .tasks).padding(.leading, 6).padding(.vertical, 10)
          Search(w: w).padding(.bottom, 10)
          ForEach(Scope.allCases.dropLast(), id: \.self) { s in
            if s == .all { SectionCaption(name: "Plan") }
            if s == .waiting { SectionCaption(name: "Later") }
            if s == .canceled { SectionCaption(name: "History") }
            nav(s.label, s.icon, s.color, w.scope == s && w.group.isEmpty && w.area == nil) {
              w.browse(s)
            }
          }
          ForEach(w.catalog.groups(.search).filter { $0.filter?.favorite == true }) { saved in
            nav(saved.name, "star", Kind.tasks.tint, w.filter == saved.filter) {
              if let f = saved.filter { w.applyView(f) }
            }
          }
          if !w.catalog.groups(.area).isEmpty {
            Menu(w.area == nil ? "Areas" : w.catalog.label(w.area)) {
              ForEach(w.catalog.groups(.area)) { area in
                Button(area.name) {
                  w.browse()
                  w.area = area.id
                }
              }
            }
          }
          if !w.groups.isEmpty {
            Text("Projects").font(.callout.bold()).foregroundStyle(.secondary).padding(.top, 26)
              .padding(.leading, 9)
            VStack(spacing: 5) {
              ForEach(w.groups, id: \.self) { project in
                nav(w.catalog.label(project), "square.stack", .secondary, w.group == project) {
                  w.browse(group: project)
                }
              }
            }
          }
          Divider().padding(.vertical, 8)
          Menu("Views") {
            ForEach(ReviewView.allCases) { mode in Button(mode.rawValue) { w.review = mode } }
          }.menuStyle(.borderlessButton).fixedSize()
          nav("Trash", "trash", .secondary, w.scope == .trash) { w.browse(.trash) }
        }.padding(16)
      }.frame(width: 224).background(Paper(sidebar: true))
      Divider()
      VStack(alignment: .leading, spacing: 14) {
        HStack {
          VStack(alignment: .leading, spacing: 9) {
            if w.scope == .today {
              Text(Date(), format: .dateTime.weekday(.wide).month(.wide).day()).foregroundStyle(
                .secondary)
            }
            Text(
              w.area.map { w.catalog.label($0) }
                ?? (w.group.isEmpty ? w.scope.label : w.catalog.label(w.group))
            ).font(.system(size: 32, weight: .bold, design: .serif))
              .lineLimit(1)
          }
          Spacer(minLength: 0)
          if artwork { HaruLandscape().frame(maxWidth: 285).frame(height: 94).layoutPriority(-1) }
        }
        HStack(spacing: 16) {
          Text("\(w.visible.count) " + (w.visible.count == 1 ? "task" : "tasks")).font(.headline)
          Spacer()
          Button {
            if calendar.visible { calendar.disconnect() }
            calendar.visible.toggle()
          } label: {
            Image(systemName: "calendar")
          }.help("Apple Calendar").accessibilityLabel("Apple Calendar")
          if w.scope != .trash && !w.selecting {
            Button("Select") {
              w.selecting = true
              w.selected = nil
            }.keyboardShortcut("m", modifiers: [.command, .shift])
          }
          if let group = w.currentProject {
            ProjectOptions(w: w, group: group)
          }
          if let progress = w.plan.progress[w.group], progress.count == 2 {
            Text("\(progress[0]) of \(progress[1]) done").foregroundStyle(.secondary)
          } else if completed > 0 {
            Label("\(completed) done today", systemImage: "checkmark.circle.fill").foregroundStyle(
              Kind.tasks.tint)
          }
        }.buttonStyle(.plain).foregroundStyle(Kind.tasks.tint)
        if w.selecting {
          BatchBar(w: w)
        } else if w.canCapture {
          CaptureSuggestions(w: w)
          HStack(spacing: 12) {
            Image(systemName: "plus").foregroundStyle(Kind.tasks.tint).bold()
            QuickTaskField(w: w).lineLimit(1...3)
              .textFieldStyle(.plain).focused($adding)
              .onSubmit(add)
              .onKeyPress(.return) {
                add()
                return .handled
              }
              .onChange(of: w.capture) {
                if w.capture.contains(where: { $0.isNewline }) && !w.proposing {
                  let titles = (try? TaskAccess.titles(w.capture)) ?? []
                  if titles.count > 1 {
                    w.proposed = titles
                    w.proposing = true
                  }
                }
              }
              .confirmationDialog("Create separate tasks?", isPresented: $w.proposing) {
                Button("Create \(w.proposed.count) tasks") { w.captureRows(w.proposed) }
                Button("Create one task") { w.captureRows([w.capture]) }
                Button("Cancel", role: .cancel) {}
              }
            NewFromTemplate(w: w)
            if w.scope == .upcoming { CaptureDate(w: w) }
            Button(action: add) { Image(systemName: "return") }.accessibilityLabel("Add task")
              .buttonStyle(.plain).disabled(
                w.capture.trimmingCharacters(in: .whitespaces).isEmpty)
          }.font(.system(size: 16)).padding(14).background(
            Kind.tasks.tint.opacity(0.075), in: .rect(cornerRadius: 12))
        }
        if let previous = w.lastToggle, w.actionName == "toggle", !w.redoing {
          HStack {
            Text(previous.completed == nil ? "Completed" : "Reopened").foregroundStyle(.secondary)
            Text(previous.name).lineLimit(1)
            Spacer()
            Button("Undo") { w.undoToggle() }
            Button {
              w.lastToggle = nil
            } label: {
              Image(systemName: "xmark")
            }.buttonStyle(.plain)
          }.font(.callout)
        }
        if w.visible.isEmpty && !w.hasMoreSearch && !w.searchLoading {
          VStack(spacing: 13) {
            Image(systemName: w.query.isEmpty ? w.scope.icon : "magnifyingglass").font(
              .system(size: 38, weight: .light)
            ).foregroundStyle(w.scope.color)
            Text(w.emptyTitle).font(.title3.weight(.medium)).foregroundStyle(.secondary)
          }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
          ScrollViewReader { proxy in
            ScrollView {
              LazyVStack(spacing: 0) {
                ForEach(w.sections) { section in
                  if let label = section.label {
                    Text(label).font(.headline).frame(maxWidth: .infinity, alignment: .leading)
                      .padding(.top, 12)
                  }
                  if let day = section.day {
                    Text(day, format: .dateTime.weekday(.wide).month().day())
                      .font(.headline).frame(maxWidth: .infinity, alignment: .leading)
                      .padding(.top, 14).accessibilityAddTraits(.isHeader)
                  }
                  ForEach(section.rows) { task in
                    TaskLine(w: w, row: task).id(task.id).referenceTarget(w, task)
                    Divider()
                  }
                }
                SearchContinuation(library: w)
              }
            }.modifier(ListViewport(w: w, proxy: proxy))
              .focusable().focused($listFocused).focusEffectDisabled()
              .onKeyPress(phases: [.down, .repeat]) { key in
                guard listFocused, !adding, !w.searchActive,
                  !(NSApp.keyWindow?.firstResponder is NSTextView)
                else { return .ignored }
                return w.handleKey(key)
              }
              .onChange(of: w.highlighted) {
                if let id = w.highlighted { proxy.scrollTo(id, anchor: .center) }
              }
              .onChange(of: w.selected) {
                if w.selected == nil && !adding && !w.searchActive { listFocused = true }
              }
          }
        }
      }.frame(maxWidth: 740, maxHeight: .infinity, alignment: .topLeading).padding(.horizontal, 42)
        .padding(.vertical, 20).frame(maxWidth: .infinity).background(Paper())
      if calendar.visible {
        Divider()
        CalendarPanel(w: w, calendar: calendar).frame(width: 294)
      }
    }.frame(minWidth: calendar.visible ? 980 : 710).sheet(item: $w.repeatTask) {
      RepeatEditor(w: w, task: $0)
    }
    .taskPanels(w)
    .sheet(item: $w.review) { TaskReview(w: w, mode: $0) }
    .sheet(item: $w.repeatProject) { group in RepeatEditor(w: w, group: group) }
    .onChange(of: w.captureRequest) {
      if w.scope == .trash || w.scope == .done || w.scope == .canceled { w.browse() }
      DispatchQueue.main.async { adding = true }
    }
  }
  func add() {
    let title = w.capture.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !title.isEmpty else { return }
    w.create(title)
  }
  func nav(
    _ title: String, _ icon: String, _ color: Color, _ active: Bool, _ action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      HStack(spacing: 12) {
        Image(systemName: icon).foregroundStyle(color).frame(width: 19)
        Text(title).lineLimit(1)
        Spacer()
      }.font(.system(size: 14, weight: active ? .semibold : .regular)).padding(9).background(
        Kind.tasks.tint.opacity(active ? 0.17 : 0), in: .rect(cornerRadius: 8)
      ).contentShape(Rectangle())
    }.buttonStyle(.plain)
  }
}
struct TaskLine: View {
  @ObservedObject var w: AppModel
  let row: Row
  var scheduling: Binding<Bool> {
    Binding(get: { w.scheduleID == row.id }, set: { w.scheduleID = $0 ? row.id : nil })
  }
  var expanded: Bool { !w.selecting && w.selected == row.id }
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 10) {
        if w.selecting {
          Button {
            w.choose(row.id, in: w.visible)
          } label: {
            Image(systemName: w.selection.contains(row.id) ? "checkmark.square.fill" : "square")
          }.accessibilityLabel("Select task")
        } else if !row.trashed && row.canceled == nil {
          Button {
            w.toggle(row)
          } label: {
            Image(systemName: row.completed == nil ? "circle" : "checkmark.circle.fill").font(
              .system(size: 19)
            ).foregroundStyle(Kind.tasks.tint)
          }.accessibilityLabel((row.completed == nil ? "Complete " : "Reopen ") + row.name).help(
            row.completed == nil ? "Complete" : "Reopen")
        }
        if !w.selecting { TaskProgress(w: w, row: row) }
        if expanded && !row.trashed {
          VStack(alignment: .leading, spacing: 2) {
          TextField("Task", text: w.binding(row, \.title), axis: .vertical)
            .textFieldStyle(.plain).font(.system(size: 16, weight: .semibold))
            .onSubmit { w.selected = nil }
          TitleSuggestions(w: w, row: row)
          }
          Button("Collapse task", systemImage: "chevron.up") { w.selected = nil }
            .labelStyle(.iconOnly).help("Collapse task")
        } else {
          Button {
            if w.selecting || !NSEvent.modifierFlags.intersection([.shift, .command]).isEmpty {
              w.choose(row.id, in: w.visible)
            } else {
              w.selected = expanded ? nil : row.id
            }
          } label: {
            HStack(alignment: .top) {
              VStack(alignment: .leading, spacing: 4) {
                Text(row.name).draggable(row.referenceText).font(.system(size: 16))
                  .strikethrough(row.completed != nil).fixedSize(horizontal: false, vertical: true)
                TaskSummary(
                  row: row, scope: w.scope, sectionDate: w.headingDay(for: row))
                if let id = row.collectionID, w.group != id {
                  Text(w.catalog.label(id)).font(.callout).foregroundStyle(.secondary)
                }
              }
              Spacer(minLength: 6)
              if let start = row.focusStart {
                Text(start, style: .timer).monospacedDigit().foregroundStyle(Kind.tasks.tint)
              } else if w.plan.blocked.contains(row.id) {
                Image(systemName: "hourglass").accessibilityLabel("Waiting")
              } else if row.pinned {
                Image(systemName: "pin.fill").foregroundStyle(Kind.journal.tint).accessibilityLabel(
                  "Pinned")
              } else if row.reminder != nil {
                Image(systemName: "bell").accessibilityLabel("Reminder")
              } else if row.recurrence != nil {
                Image(systemName: "repeat").accessibilityLabel("Repeating")
              }
            }.contentShape(Rectangle())
          }
        }
        if row.trashed { Button("Restore") { w.trash(row) }.foregroundStyle(Kind.tasks.tint) }
      }.buttonStyle(.plain)
      if let excerpt = w.excerpt(row.id) {
        excerpt.lineLimit(2).foregroundStyle(.secondary).padding(.leading, 30)
      } else if !w.filter.titleOnly && Writing.occurrence(w.query, in: row.body) != nil {
        Text(row.body.passage(matching: w.query)).lineLimit(2).foregroundStyle(.secondary).padding(
          .leading, 30)
      }
      if expanded {
        VStack(alignment: .leading, spacing: 12) {
          TaskSummary(row: row, scope: w.scope)
          TaskConnections(w: w, row: row) { w.jump($0) }
          let metadata = [
            row.section, row.status == nil ? nil : w.stage(row).name,
            row.duration.map { "\($0) min" },
            row.milestone == true ? "Milestone" : nil, row.recurrence != nil ? "Repeating" : nil,
            row.reminder != nil ? "Reminder" : nil,
          ].compactMap { $0 }.filter { !$0.isEmpty }
          if !metadata.isEmpty {
            Text(metadata.joined(separator: " · ")).foregroundStyle(.secondary)
          }
          TaskDetails(w: w, row: row, text: w.binding(row, \.body), query: w.query)
          ImageStrip(library: w, row: row)
          HStack(spacing: 12) {
            Organize(w: w, row: row)
            Button("Schedule", systemImage: "calendar") { w.scheduleID = row.id }
              .popover(isPresented: scheduling) {
                ScheduleFields(
                  start: w.binding(row, \.start), planned: w.binding(row, \.planned),
                  deadline: w.binding(row, \.date), duration: w.binding(row, \.duration),
                  priority: w.binding(row, \.priority), reminder: w.binding(row, \.reminder),
                  alertMinutes: w.binding(row, \.alertMinutes),
                  snoozedUntil: w.binding(row, \.snoozedUntil))
              }
            TaskProperties(w: w, row: row)
            Menu("More") {
              Button(row.pinned ? "Unpin" : "Pin") {
                w.binding(row, \.pinned).wrappedValue.toggle()
              }
              TaskOptions(w: w, row: row)
              Button("Duplicate") { w.duplicate(row) }
              Divider()
              Button("Move to Trash", role: .destructive) { w.trash(row) }
            }
            Spacer()
          }.buttonStyle(.plain).labelStyle(.titleOnly).foregroundStyle(Kind.tasks.tint)
          ForEach(row.links.filter { $0.target.domain != .tasks }) { link in
            let kind = link.target.domain
            Button {
              w.follow(link.target)
            } label: {
              Label("Open in Haru " + kind.rawValue, systemImage: "arrow.up.right")
            }.buttonStyle(.link).disabled(kind.application == nil)
          }
        }.textFieldStyle(.plain).disabled(row.trashed).padding(.leading, 30)
      }
    }.padding(.leading, CGFloat(min(w.plan.depth[row.id.uuidString] ?? 0, 6)) * 16).padding(
      .vertical, 15
    ).padding(.horizontal, 8).background(
      Kind.tasks.tint.opacity(
        w.selecting && w.selection.contains(row.id)
          ? 0.16 : expanded || w.highlighted == row.id ? 0.065 : 0),
      in: .rect(cornerRadius: 10))
  }
}

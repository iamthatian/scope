#if TASKS
  import SwiftUI

  private final class RuleDraft: ObservableObject {
    @Published var rule: RepeatRule
    init(_ existing: RepeatRule?, _ proposed: Date?) {
      let date = existing?.cursor ?? proposed ?? Date()
      rule = existing ?? RepeatRule(anchor: date, cursor: date)
      rule.anchor = date
    }
  }
  struct RepeatEditor: View {
    @ObservedObject var w: TaskList
    let repeating: Bool
    let project: Bool
    let apply: (RepeatRule?) -> Bool
    @StateObject private var draft: RuleDraft
    @Environment(\.dismiss) private var dismiss
    init(w: TaskList, task: Todo) {
      self.w = w
      project = false
      repeating = task.recurrence != nil
      apply = { rule in w.change([task], "repeat", rule.map(TaskValue.rule)) }
      _draft = StateObject(wrappedValue: RuleDraft(task.recurrence, task.planned ?? task.date))
    }
    init(w: TaskList, group: CollectionRecord) {
      self.w = w
      project = true
      repeating = group.recurrence != nil
      apply = { rule in
        var updated = group
        updated.recurrence = rule
        return w.saveGroup(updated)
      }
      _draft = StateObject(wrappedValue: RuleDraft(group.recurrence, nil))
    }
    var body: some View {
      NavigationStack {
        Form {
          HaruPropertyRow(label: "First occurrence", labelWidth: 120) {
            HaruDatePicker(
              label: "First occurrence",
              date: draft.rule.anchor,
              includeTime: true,
              variant: .subtle,
              scale: .compact,
              popoverID: "repeat-anchor"
            ) { draft.rule.anchor = $0 }
          }
          HaruPropertyRow(label: "Repeat", labelWidth: 120) {
            let unitOptions: [HaruSelectionOption<String>] = [
              .init(id: "day", title: "Days"),
              .init(id: "week", title: "Weeks"),
              .init(id: "weekdays", title: "Selected weekdays"),
              .init(id: "month", title: "Months"),
              .init(
                id: "lastWeekday",
                title: "Last " + draft.rule.anchor.formatted(.dateTime.weekday(.wide)) + " of the month"
              ),
              .init(id: "year", title: "Years"),
            ]
            HaruSelect(
              label: "Repeat",
              selection: draft.rule.unit,
              options: unitOptions,
              variant: .subtle,
              scale: .compact,
              popoverID: "repeat-unit",
              popoverWidth: 260
            ) { draft.rule.unit = $0 }
          }
          if draft.rule.unit == "year", let calendar = draft.rule.calendar {
            LabeledContent("Calendar", value: calendar)
          }
          if draft.rule.unit == "weekdays" {
            HStack(spacing: 4) {
              ForEach(0..<7, id: \.self) { i in
                let bit = 1 << i
                let active = draft.rule.days & bit != 0
                HaruButton(verbatim: Calendar.current.shortWeekdaySymbols[(i + 1) % 7]) {
                  draft.rule.days ^= bit
                }
                .buttonStyle(.haru(.toggle(isOn: active), scale: .compact))
              }
            }
          } else {
            HaruPropertyRow(label: "Interval", labelWidth: 120) {
              HaruNumberField(
                title: "Interval",
                value: Double(draft.rule.interval),
                range: 1...999,
                showSteppers: true,
                variant: .subtle,
                scale: .compact
              ) { draft.rule.interval = Int($0) }
                .labelsHidden()
                .frame(maxWidth: 160)
            }
          }
          Toggle("Count from completion", isOn: $draft.rule.after)
          Toggle("Reset checklist", isOn: $draft.rule.reset)
          if let count = draft.rule.limit {
            HaruPropertyRow(label: "Occurrences", labelWidth: 120) {
              HaruNumberField(
                title: "Occurrences",
                value: Double(count),
                range: 1...99999,
                showSteppers: true,
                variant: .subtle,
                scale: .compact
              ) { draft.rule.limit = Int($0) }
                .labelsHidden()
                .frame(maxWidth: 160)
            }
            HaruButton("Remove count limit") { draft.rule.limit = nil }
              .buttonStyle(.haru(.ghost, scale: .compact))
          } else {
            HaruButton("Limit occurrences") { draft.rule.limit = 5 }
              .buttonStyle(.haru(.ghost, scale: .compact))
          }
          if let end = draft.rule.until {
            HaruPropertyRow(label: "Through", labelWidth: 120) {
              HaruDatePicker(
                label: "Through",
                date: end.addingTimeInterval(-1),
                variant: .subtle,
                scale: .compact,
                popoverID: "repeat-until",
                onClear: { draft.rule.until = nil }
              ) { draft.rule.until = Calendar.current.dateInterval(of: .day, for: $0)?.end }
            }
          } else {
            HaruButton("Set end date") {
              draft.rule.until =
                Calendar.current.dateInterval(of: .day, for: draft.rule.anchor)?.end
            }
            .buttonStyle(.haru(.ghost, scale: .compact))
          }
          Text(draft.rule.zone)
            .font(HaruTypography.supporting)
            .foregroundStyle(HaruColors.textSecondary)
          if repeating {
            HaruButton("Stop repeating", role: .destructive) {
              if apply(nil) { dismiss() }
            }
            .buttonStyle(.haru(.destructive, scale: .compact))
          }
          if let error = w.error {
            HaruFieldMessage(validation: .error(error))
          }
        }
        .formStyle(.grouped)
        .haruDomainTheme(.tasks)
        .haruPresentationScope()
        .navigationTitle(project ? "Repeat project" : "Repeat task")
          .toolbar {
            ToolbarItem(placement: .cancellationAction) { HaruButton("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
              HaruButton("Save") {
                var rule = draft.rule
                if rule.unit != "year" { rule.calendar = nil }
                if rule.unit == "weekdays" { rule.interval = 1 }
                rule.index = 0
                rule.cursor = rule.anchor
                if apply(rule) { dismiss() }
              }.disabled(
                draft.rule.days == 0 || (draft.rule.until.map { $0 <= draft.rule.anchor } ?? false))
            }
          }
      }
      #if os(macOS)
        .frame(width: 460, height: 500)
      #endif
    }
  }

  struct NewFromTemplate: View {
    @ObservedObject var w: TaskList
    var body: some View {
      if !w.templates.isEmpty {
        HaruActionPopover {
          ForEach(w.templates) { t in
            HaruButton(verbatim: t.name, systemImage: t.projectTemplate == true ? "folder" : "checklist") {
              w.template(t.id, revision: t.revision, saving: false)
            }
          }
          Divider()
          HaruActionGroup("Remove template") {
            ForEach(w.templates) { t in
              HaruButton(verbatim: t.name, role: .destructive) {
                var next = t
                next.removed = true
                w.saveGroup(next)
              }
            }
          }
        } label: {
          Label("New from template", systemImage: "doc.on.doc")
        }.labelStyle(.iconOnly).fixedSize().haruTooltip(String(localized: "New from template"))
      }
    }
  }
  struct BatchBar: View {
    @ObservedObject var w: TaskList
    var embeddedInDock: Bool = false
    @SwiftUI.State private var showTagPicker = false
    @SwiftUI.State private var showSchedulePicker = false
    var body: some View {
      if w.selecting {
        let visible = w.visible
        let visibleIDs = Set(visible.map(\.id))
        let rows = w.selectedTasks()
        let hiddenCount = rows.filter { !visibleIDs.contains($0.id) }.count
        if !rows.isEmpty {
          bar(rows, total: visible.count, hiddenCount: hiddenCount)
        }
      }
    }

    private func bar(_ rows: [Todo], total: Int, hiddenCount: Int) -> some View {
      let visibleCount = rows.count - hiddenCount
      let allSelected = total > 0 && visibleCount == total
      let allCompleted = rows.allSatisfy { $0.completed != nil }
      let hasClosed = rows.contains { $0.completed != nil || $0.canceled != nil }
      let canSelectSubtree = w.hasUnselectedDescendants(in: rows)
      return FloatingSelectionBar(
        count: rows.count,
        hiddenCount: hiddenCount,
        totalCount: total,
        tint: Kind.tasks.tint,
        embeddedInDock: embeddedInDock,
        onSelectAll: {
          if allSelected { w.endSelection() } else { w.selectAll(w.visible) }
        },
        onClear: { w.endSelection() }
      ) {
        if allCompleted {
          Button {
            w.bulkReopen(rows)
          } label: {
            FloatingActionButtonLabel(
              title: "Reopen", systemImage: "arrow.uturn.backward.circle", tint: Kind.tasks.tint)
          }
          .haruTooltip(String(localized: "Reopen selected tasks"))
        } else {
          Button {
            w.bulkComplete(rows)
          } label: {
            FloatingActionButtonLabel(
              title: "Complete", systemImage: "checkmark.circle", tint: Kind.tasks.tint)
          }
          .haruTooltip(String(localized: "Complete selected tasks"))
        }
        if canSelectSubtree {
          Button {
            w.selectSubtree(of: rows)
          } label: {
            FloatingActionButtonLabel(title: "Select subtree", systemImage: "checklist")
          }
          .haruTooltip(String(localized: "Select parent and all descendants"))
        }
        Button {
          showSchedulePicker.toggle()
        } label: {
          FloatingActionButtonLabel(title: "Schedule", systemImage: "calendar")
        }
        .fixedSize()
        .haruTooltip(String(localized: "Schedule selected tasks"))
        .haruAnchoredPopover(id: "batch-schedule", isPresented: $showSchedulePicker, edge: .top) {
          HaruDatePickerContent(
            selectedDate: rows.count == 1 ? rows[0].planned : nil,
            onClear: {
              _ = w.change(rows, "schedule")
              showSchedulePicker = false
            },
            onDismiss: { showSchedulePicker = false },
            onSelect: { date in
              _ = w.change(rows, "schedule", .date(date))
              showSchedulePicker = false
            }
          )
        }
        HaruActionPopover {
          HaruButton("Inbox", systemImage: "tray") { w.change(rows, "project") }
          ForEach(w.catalog.groups(.project)) { group in
            HaruButton(verbatim: group.name, systemImage: "folder") {
              w.change(rows, "project", .project(group.id))
            }
          }
        } label: {
          FloatingActionButtonLabel(title: "Move", systemImage: "folder")
        }
        .fixedSize()
        .haruTooltip(String(localized: "Move selected tasks to a project"))
        HaruActionPopover {
          HaruButton("High") { w.change(rows, "priority", .number(3)) }
          HaruButton("Medium") { w.change(rows, "priority", .number(2)) }
          HaruButton("Low") { w.change(rows, "priority", .number(1)) }
          Divider()
          HaruButton("No priority") { w.change(rows, "priority") }
        } label: {
          FloatingActionButtonLabel(title: "Priority", systemImage: "flag")
        }
        .fixedSize()
        .haruTooltip(String(localized: "Set priority"))
        Button {
          showTagPicker.toggle()
        } label: {
          FloatingActionButtonLabel(title: "Labels", systemImage: "tag")
        }
        .haruTooltip(String(localized: "Add or remove labels"))
        .haruAnchoredPopover(id: "task-planning-tags", isPresented: $showTagPicker, edge: .top) {
          let sharedTagIDs = Set(
            w.catalog.groups(.tag).map(\.id).filter { id in
              !rows.isEmpty && rows.allSatisfy { $0.tagIDs?.contains(id) == true }
            }
          )
          TagPickerPopover(
            catalog: w.catalog,
            selectedIDs: sharedTagIDs,
            tint: Kind.tasks.tint,
            onToggle: { tag in
              let applied = sharedTagIDs.contains(tag.id)
              w.organize(rows, applied ? "untag" : "tag", name: tag.id)
            },
            onCreate: { name in
              if let created = w.createTag(named: name) {
                w.organize(rows, "tag", name: created.id)
              }
            }
          )
        }
      } overflowActions: {
        Text("Workflow stage").font(.caption)
        ForEach(w.availableStages(for: rows)) { stage in
          HaruButton(verbatim: stage.name, systemImage: stage.symbol) {
            w.change(rows, "stage", .stage(stage))
          }
        }
        HaruButton("Deadline…", systemImage: "calendar.badge.exclamationmark") {
          w.present(.deadline, rows)
        }
        HaruButton("Add dependency…", systemImage: "arrow.triangle.branch") {
          w.present(.require, rows)
        }
        Divider()
        HaruButton(allSelected ? "Deselect all" : "Select all", systemImage: "checkmark.square") {
          if allSelected { w.endSelection() } else { w.selectAll(w.visible) }
        }
        if canSelectSubtree {
          HaruButton("Select subtree", systemImage: "checklist") {
            w.selectSubtree(of: rows)
          }
        }
        HaruButton("Invert selection", systemImage: "arrow.triangle.2.circlepath") {
          w.invertSelection(w.visible)
        }
        if hasClosed {
          HaruButton("Reopen", systemImage: "arrow.uturn.backward") { w.bulkReopen(rows) }
        }
        Divider()
        HaruButton("Duplicate", systemImage: "plus.square.on.square") { w.duplicateSelected(rows) }
        HaruButton("Copy task links", systemImage: "link") { w.copyLinks(rows) }
        HaruButton(hiddenCount > 0 ? "Cancel \(rows.count) tasks (\(hiddenCount) hidden)" : "Cancel tasks", systemImage: "xmark.circle") {
          w.change(rows, "cancel")
        }
        Divider()
        HaruButton(hiddenCount > 0 ? "Delete \(rows.count) tasks (\(hiddenCount) hidden)" : "Delete", systemImage: "trash", role: .destructive) {
          w.change(rows, "trash")
        }
      }
    }
  }
#endif
#if TASKS
  struct TaskOptions: View {
    @ObservedObject var w: TaskList
    let row: Todo
    var body: some View {
      if row.canceled != nil {
        HaruButton("Reopen", systemImage: "arrow.uturn.backward") { w.change([row], "restore") }
      } else if row.completed == nil {
        Divider()
        if row.focusStart != nil {
          HaruButton("Stop focus timer", systemImage: "stop.circle") { w.change([row], "stop") }
        } else {
          HaruButton("Start focus timer", systemImage: "timer") { w.change([row], "focus") }
          HaruActionGroup("Start Pomodoro", systemImage: "clock.badge.checkmark") {
            ForEach([15, 25, 50], id: \.self) { minutes in
              HaruButton("\(minutes) min × 4") {
                if w.change([row], "focus", .number(minutes)) { w.show(.focus) }
              }
            }
          }
        }
        Divider()
        HaruButton("Repeat…", systemImage: "repeat") { w.repeatTask = row }
        if row.recurrence != nil {
          HaruButton("Skip occurrence", systemImage: "forward.end") { w.change([row], "skip") }
        }
        Divider()
        HaruButton("Add subtask…", systemImage: "checklist") { w.present(.child, [row]) }
        HaruButton("Link dependency…", systemImage: "arrow.triangle.branch") { w.present(.require, [row]) }
        HaruActionGroup("Convert to", systemImage: "arrow.triangle.swap") {
          HaruButton("Convert checklist to subtasks…", systemImage: "list.bullet.indent") {
            w.present(.checklist, [row])
          }
          HaruButton("Convert to project…", systemImage: "folder.badge.plus") {
            w.present(.promote, [row])
          }
          HaruButton("Merge into another task…", systemImage: "arrow.triangle.merge") {
            w.present(.merge, [row])
          }
        }
        HaruButton("Save as template", systemImage: "doc.on.doc") {
          w.template(row.id.uuidString, revision: row.revision, saving: true)
        }
        HaruButton("Change parent…", systemImage: "arrow.up.to.line") { w.present(.parent, [row]) }
        if row.parentID != nil {
          HaruButton("Remove parent", systemImage: "minus.circle") { w.change([row], "parent") }
        }
        HaruButton("GitHub link…", systemImage: "link") { w.present(.github, [row]) }
        if w.scope == .today || !w.group.isEmpty {
          Divider()
          HaruButton("Move up", systemImage: "arrow.up") { w.move(row, -1) }
          HaruButton("Move down", systemImage: "arrow.down") { w.move(row, 1) }
        }
        Divider()
        HaruButton("Cancel task", systemImage: "xmark.circle") { w.change([row], "cancel") }
      }
      if let sessions = row.sessions, !sessions.isEmpty {
        HaruActionGroup("Work sessions") {
          ForEach(sessions.indices.reversed(), id: \.self) { i in
            let session = sessions[i]
            Text(
              session.start.formatted() + " · "
                + Duration.seconds(session.end.timeIntervalSince(session.start)).formatted(
                  .time(pattern: .hourMinuteSecond)))
          }
        }
      }
      if let history = row.history, !history.isEmpty {
        HaruActionGroup("Occurrence history") {
          ForEach(history.indices.reversed(), id: \.self) { i in
            let event = history[i]
            Text(
              event.scheduled.formatted(date: .abbreviated, time: .omitted)
                + (event.skipped ? " • Skipped " : " • Done ") + event.at.formatted())
          }
        }
      }
    }
  }
#endif

#if TASKS
  struct ProjectActionMenu: View {
    @ObservedObject var w: TaskList
    let group: CollectionRecord
    var onNewTask: ((CollectionRecord) -> Void)? = nil
    var onNewChildList: ((CollectionRecord) -> Void)? = nil
    var onRename: ((CollectionRecord) -> Void)? = nil
    var onAppearance: ((CollectionRecord) -> Void)? = nil
    var onMove: ((CollectionRecord) -> Void)? = nil
    var onDelete: ((CollectionRecord) -> Void)? = nil

    private var canAddChild: Bool {
      w.catalog.canCreateChildList(under: group.id)
    }

    var body: some View {
      #if os(macOS)
      HaruButton("Open in Split View", systemImage: "rectangle.split.2x1") {
        w.openInSplit { $0.browse(group: group.id) }
      }
      #endif
      if let onRename {
        HaruButton("Rename", systemImage: "pencil") {
          onRename(group)
        }
      }
      if let onNewTask {
        HaruButton("New task", systemImage: "plus.circle") {
          onNewTask(group)
        }
      }
      if let onNewChildList {
        HaruButton("Create sublist", systemImage: "folder.badge.plus") {
          onNewChildList(group)
        }
        .disabled(!canAddChild)
      }
      if onNewTask != nil || onNewChildList != nil {
        Divider()
      }
      if let onAppearance {
        HaruButton("Icon & color", systemImage: "paintpalette") {
          onAppearance(group)
        }
      }
      if let onMove {
        HaruButton("Move to…", systemImage: "arrow.right.circle") {
          onMove(group)
        }
      }
      HaruButton("List settings", systemImage: "gearshape") {
        w.listSettingsTarget = group
      }
      Divider()
      HaruButton("Move to Trash", systemImage: "trash", role: .destructive) {
        if let onDelete {
          onDelete(group)
        } else {
          _ = w.deleteProject(group)
        }
      }
    }
  }

  struct ProjectEllipsisButton: View {
    @ObservedObject var w: TaskList
    let group: CollectionRecord
    var onNewTask: ((CollectionRecord) -> Void)? = nil
    var onNewChildList: ((CollectionRecord) -> Void)? = nil
    var onRename: ((CollectionRecord) -> Void)? = nil
    var onAppearance: ((CollectionRecord) -> Void)? = nil
    var onMove: ((CollectionRecord) -> Void)? = nil
    var onDelete: ((CollectionRecord) -> Void)? = nil

    var body: some View {
      HaruActionPopover {
        ProjectActionMenu(
          w: w,
          group: group,
          onNewTask: onNewTask,
          onNewChildList: onNewChildList,
          onRename: onRename,
          onAppearance: onAppearance,
          onMove: onMove,
          onDelete: onDelete
        )
      } label: {
        Image(systemName: "ellipsis")
          .font(.system(size: 14, weight: .medium))
          .foregroundStyle(.secondary)
          .frame(width: 28, height: 28)
          .contentShape(Rectangle())
      }
      .fixedSize()
      .haruTooltip(String(localized: "List actions"))
      .accessibilityLabel("List actions")
      .disabled(group.revision == 0)
    }
  }

  struct TaskIdentifierActions: View {
    @ObservedObject var w: TaskList
    let row: Todo

    var body: some View {
      if w.catalog.identifier(for: row) != nil {
        HaruButton("Copy identifier", systemImage: "number") { w.copyIdentifier(row) }
        HaruButton("Copy identifier with title", systemImage: "textformat") {
          w.copyIdentifier(row, withTitle: true)
        }
      }
    }
  }

  struct TaskContextMenu: View {
    @ObservedObject var w: TaskList
    let row: Todo
    let targets: [Todo]
    var isSelected: Bool = false
    var onOpen: (() -> Void)? = nil
    var onRename: (() -> Void)? = nil
    var onToggleSelection: (() -> Void)? = nil
    var onMoveUp: (() -> Void)? = nil
    var onMoveDown: (() -> Void)? = nil
    @Environment(\.openURL) private var openURL

    private var isSingle: Bool { targets.count == 1 }
    private var isClosed: Bool { row.completed != nil || row.canceled != nil }
    private var isCanceled: Bool { row.canceled != nil }
    private var allPinned: Bool { !targets.isEmpty && targets.allSatisfy(\.pinned) }
    private var allSubscribed: Bool { !targets.isEmpty && targets.allSatisfy(\.isSubscribed) }
    private var hasReminder: Bool { targets.contains { $0.reminder != nil } }

    private var tomorrow: Date? {
      Calendar.current.date(byAdding: .day, value: 1, to: Date())
    }
    private var nextWeek: Date? {
      Calendar.current.date(byAdding: .day, value: 7, to: Date())
    }
    private var tomorrowMorning: Date? {
      guard let next = tomorrow else { return nil }
      return Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: next)
    }
    private var nextMondayMorning: Date? {
      let cal = Calendar.current
      let components = DateComponents(hour: 9, minute: 0, second: 0, weekday: 2)
      return cal.nextDate(after: Date(), matching: components, matchingPolicy: .nextTime)
    }

    var body: some View {
      if row.trashed {
        HaruButton("Restore", systemImage: "arrow.uturn.backward") { w.trash(row) }
      } else {
        if isSingle {
          if row.recurrence != nil && !isClosed {
            HaruButton("Track as habit", systemImage: "repeat.circle") { w.trackHabit(row) }
          }
          HaruButton("Add connection…", systemImage: "link") { w.present(.related, [row]) }
        }
        // Core properties
        HaruActionGroup("Status", systemImage: "circle.dashed") {
          let currentStage = isSingle ? w.stage(row).id : nil
          ForEach(w.availableStages(for: targets)) { option in
            Button {
              w.change(targets, "stage", .stage(option))
            } label: {
              if option.id == currentStage {
                Label(option.name, systemImage: "checkmark")
              } else {
                Label(option.name, systemImage: option.symbol)
              }
            }
            .haruTooltip(option.name)
          }
        }
        HaruActionGroup("Priority", systemImage: "flag") {
          HaruButton("High") { w.change(targets, "priority", .number(3)) }
          HaruButton("Medium") { w.change(targets, "priority", .number(2)) }
          HaruButton("Low") { w.change(targets, "priority", .number(1)) }
          Divider()
          HaruButton("None") { w.change(targets, "priority") }
        }
        HaruActionGroup("Schedule", systemImage: "calendar") {
          HaruButton("Today", systemImage: "sun.max") { w.change(targets, "schedule", .date(Date())) }
          if let tomorrow {
            HaruButton("Tomorrow", systemImage: "sunrise") {
              w.change(targets, "schedule", .date(tomorrow))
            }
          }
          if let nextWeek {
            HaruButton("Next week", systemImage: "calendar") {
              w.change(targets, "schedule", .date(nextWeek))
            }
          }
          HaruButton("Choose date…") { w.present(.schedule, targets) }
          Divider()
          HaruButton("Clear date") { w.change(targets, "schedule") }
        }
        HaruActionGroup("Due date", systemImage: "calendar.badge.exclamationmark") {
          HaruButton("Today", systemImage: "sun.max") { w.change(targets, "deadline", .date(Date())) }
          if let tomorrow {
            HaruButton("Tomorrow", systemImage: "sunrise") {
              w.change(targets, "deadline", .date(tomorrow))
            }
          }
          if let nextWeek {
            HaruButton("Next week", systemImage: "calendar") {
              w.change(targets, "deadline", .date(nextWeek))
            }
          }
          HaruButton("Choose date…") { w.present(.deadline, targets) }
          Divider()
          HaruButton("Clear due date") { w.change(targets, "deadline") }
        }
        HaruActionGroup("Labels", systemImage: "tag") {
          let tags = w.catalog.groups(.tag)
          if tags.isEmpty {
            Text("No labels yet")
          } else {
            ForEach(tags) { tag in
              let applied = targets.allSatisfy { $0.tagIDs?.contains(tag.id) == true }
              Button {
                w.organize(targets, applied ? "untag" : "tag", name: tag.id)
              } label: {
                if applied {
                  Label(w.catalog.label(tag.id), systemImage: "checkmark")
                } else {
                  Text(w.catalog.label(tag.id))
                }
              }
              .haruTooltip(w.catalog.label(tag.id))
            }
            Divider()
          }
          HaruButton("Choose labels…") { w.present(.tag, targets) }
        }
        HaruActionGroup("Project", systemImage: "folder") {
          HaruButton("Inbox") { w.change(targets, "project") }
          ForEach(w.catalog.groups(.project)) { group in
            HaruButton(verbatim: group.name) { w.change(targets, "project", .project(group.id)) }
          }
        }
        if isSingle {
          HaruActionGroup("More properties", systemImage: "ellipsis.circle") {
            HaruButton("Add pull request…", systemImage: "arrow.triangle.merge") {
              w.present(.github, [row])
            }
            let notes = w.linkedNotes(for: row)
            if notes.isEmpty {
              HaruButton("Add document", systemImage: "doc.badge.plus") {
                w.openNewDocumentInNotes(for: row)
              }
            } else {
              HaruActionGroup("Document", systemImage: "doc.text") {
                HaruButton("New document in Notes", systemImage: "doc.badge.plus") {
                  w.openNewDocumentInNotes(for: row)
                }
                Divider()
                ForEach(notes, id: \.id) { noteRef in
                  HaruButton(
                    "Open note \(noteRef.id.uuidString.prefix(8))",
                    systemImage: "arrow.up.right"
                  ) {
                    w.openNoteInNotes(noteRef)
                  }
                }
              }
            }
            Divider()
            HaruButton("Rename…", systemImage: "pencil") {
              if let onRename { onRename() } else { w.present(.rename, [row]) }
            }
          }
        }

        Divider()

        // Relationships
        if isSingle {
          HaruActionGroup("Create related", systemImage: "plus.square.on.square") {
            HaruButton("Issue…", systemImage: "doc.badge.plus") {
              w.present(.createRelated, [row])
            }
            HaruButton("Sub-issue…", systemImage: "list.bullet.indent") {
              w.present(.child, [row])
            }
            HaruButton("Parent issue…", systemImage: "arrow.up.to.line") {
              w.present(.createParent, [row])
            }
            HaruButton("Blocked issue…", systemImage: "minus.circle") {
              w.present(.createBlocked, [row])
            }
            HaruButton("Blocking issue…", systemImage: "exclamationmark.octagon") {
              w.present(.createBlocking, [row])
            }
          }
        }
        HaruActionGroup("Mark as", systemImage: "flag.fill") {
          if isSingle {
            HaruButton("Parent of…", systemImage: "arrow.down.to.line") {
              w.present(.parentOf, [row])
            }
          }
          HaruButton("Sub-issue of…", systemImage: "arrow.up.to.line") {
            w.present(.parent, targets)
          }
          if isSingle && row.parentID != nil {
            HaruButton("Remove parent", systemImage: "minus.circle") {
              w.change([row], "parent")
            }
          }
          Divider()
          HaruButton("Related to…", systemImage: "link") {
            w.present(.related, targets)
          }
          HaruButton("Blocked by…", systemImage: "minus.circle") {
            w.present(.require, targets)
          }
          if isSingle {
            HaruButton("Blocking…", systemImage: "exclamationmark.octagon") {
              w.present(.blocks, [row])
            }
            HaruButton("Duplicate of…", systemImage: "doc.on.doc") {
              w.present(.merge, [row])
            }
          }
        }

        Divider()

        // Copy, Convert, Duplicate, Open
        HaruActionGroup("Copy", systemImage: "doc.on.doc") {
          if isSingle { TaskIdentifierActions(w: w, row: row) }
          HaruButton("Copy link", systemImage: "link") { w.copyLinks(targets) }
          HaruButton("Copy title", systemImage: "textformat") { w.copyTitles(targets) }
          HaruButton("Copy as Markdown", systemImage: "text.badge.checkmark") {
            w.copyMarkdown(targets)
          }
          HaruButton("Copy ID", systemImage: "number") { w.copyIDs(targets) }
        }
        if isSingle {
          HaruActionGroup("Convert to", systemImage: "arrow.triangle.2.circlepath") {
            HaruButton("Project…", systemImage: "folder.badge.plus") {
              w.present(.promote, [row])
            }
            HaruButton("Template…", systemImage: "doc.on.doc") {
              w.template(row.id.uuidString, revision: row.revision, saving: true)
            }
            HaruButton("Recurring task…", systemImage: "repeat") {
              w.repeatTask = row
            }
          }
        }
        HaruButton("Make a copy…", systemImage: "plus.square.on.square") {
          if isSingle { w.duplicate(row) } else { w.duplicateSelected(targets) }
        }
        if isSingle {
          HaruActionGroup("Open", systemImage: "arrow.up.right.square") {
            HaruButton("Open", systemImage: "arrow.up.right.square") {
              if let onOpen { onOpen() } else { w.selected = row.id }
            }
            #if os(macOS)
            HaruButton("Open in Split View", systemImage: "rectangle.split.2x1") {
              w.openInSplit { pane in
                pane.browse(group: row.collectionID ?? "")
                pane.selected = row.id
              }
            }
            #endif
            HaruButton("Quick preview", systemImage: "eye") {
              w.present(.preview, [row])
            }
            HaruButton("Connections", systemImage: "arrow.triangle.branch") {
              w.present(.graph, [row])
            }
            HaruButton("Activity", systemImage: "clock.arrow.circlepath") {
              w.present(.history, [row])
            }
            let notes = w.linkedNotes(for: row)
            if !notes.isEmpty {
              Divider()
              ForEach(notes, id: \.id) { noteRef in
                HaruButton(
                  "Open note in Notes",
                  systemImage: "note.text"
                ) {
                  w.openNoteInNotes(noteRef)
                }
              }
            }
            if let ref = GitHubReference(row.githubURL ?? "") {
              Divider()
              HaruButton("Open on GitHub", systemImage: "globe") {
                openURL(ref.url)
              }
            }
          }
        }

        Divider()

        // Favorite, Subscribe, Remind me, Complete / Select / Cancel
        HaruButton(
          allPinned ? "Remove favorite" : "Favorite",
          systemImage: allPinned ? "star.slash" : "star"
        ) {
          w.togglePinned(targets)
        }
        HaruButton(
          allSubscribed ? "Unsubscribe" : "Subscribe",
          systemImage: allSubscribed ? "bell.slash" : "bell"
        ) {
          w.toggleSubscribed(targets)
        }
        HaruActionGroup("Remind me", systemImage: "bell") {
          HaruButton("In 1 hour") {
            w.setReminder(targets, to: Date().addingTimeInterval(3600))
          }
          HaruButton("In 3 hours") {
            w.setReminder(targets, to: Date().addingTimeInterval(3 * 3600))
          }
          if let tomorrowMorning {
            HaruButton("Tomorrow at 9:00 AM") {
              w.setReminder(targets, to: tomorrowMorning)
            }
          }
          if let nextMondayMorning {
            HaruButton("Next week (Mon 9:00 AM)") {
              w.setReminder(targets, to: nextMondayMorning)
            }
          }
          HaruButton("Choose date & time…") { w.present(.reminder, targets) }
          if hasReminder {
            Divider()
            HaruButton("Snooze 10 min") { w.change(targets, "snooze", .number(10)) }
            HaruButton("Snooze 1 hour") { w.change(targets, "snooze", .number(60)) }
            HaruButton("Clear reminder") { w.setReminder(targets, to: nil) }
          }
        }

        Divider()

        HaruButton(
          isClosed ? "Reopen" : "Complete",
          systemImage: isClosed ? "arrow.uturn.backward.circle" : "checkmark.circle"
        ) {
          if targets.count > 1 {
            if isClosed { w.bulkReopen(targets) } else { w.bulkComplete(targets) }
          } else {
            w.toggle(row)
          }
        }
        if let onToggleSelection {
          HaruButton(isSelected ? "Deselect" : "Select", systemImage: "checkmark.square") {
            onToggleSelection()
          }
        }
        if onMoveUp != nil || onMoveDown != nil {
          if let onMoveUp {
            HaruButton("Move up", systemImage: "arrow.up", action: onMoveUp)
          }
          if let onMoveDown {
            HaruButton("Move down", systemImage: "arrow.down", action: onMoveDown)
          }
        }
        if !isCanceled {
          HaruButton("Cancel task", systemImage: "xmark.circle") { w.change(targets, "cancel") }
        }

        Divider()

        HaruButton("Delete", systemImage: "trash", role: .destructive) {
          w.change(targets, "trash")
        }
      }
    }
  }
#endif

#if TASKS
  import EventKit
  import SwiftUI
  private typealias CalendarPanelState<T> = SwiftUI.State<T>

  struct CalendarDayIndex {
    private(set) var tasks = [Date: [Todo]]()
    private(set) var events = [Date: [AppleCalendar.Appointment]]()
    private(set) var monthCounts = [Date: Int]()

    init(tasks: [Todo], events: [AppleCalendar.Appointment], days: [Date], year: Bool,
         calendar: Calendar = .current) {
      guard let first = days.first, let last = days.last,
        let end = calendar.dateInterval(of: .day, for: last)?.end else { return }
      for task in tasks where !task.trashed && task.completed == nil && task.canceled == nil {
        var previousDay: Date?
        var previousMonth: Date?
        for case let date? in [task.planned, task.date] {
          if year, let month = calendar.dateInterval(of: .month, for: date)?.start, month != previousMonth {
            monthCounts[month, default: 0] += 1
            previousMonth = month
          }
          guard date >= first, date < end else { continue }
          let day = calendar.startOfDay(for: date)
          if day != previousDay { self.tasks[day, default: []].append(task) }
          previousDay = day
        }
      }
      // Bound multi-day events to the visible interval. Include zero-length events
      // on their start day, but never spill a midnight end into the next day.
      for event in events where event.start < end {
        var day = max(first, calendar.startOfDay(for: event.start))
        while day < end && (event.end > day || event.start >= day) {
          self.events[day, default: []].append(event)
          guard let next = calendar.dateInterval(of: .day, for: day)?.end, next > day else { break }
          day = next
        }
      }
    }
  }

  struct CalendarPanel: View {
    @ObservedObject var w: TaskList
    @ObservedObject var calendar: AppleCalendar
    var embedded = false
    var body: some View {
      let tasks = embedded || w.hasActiveFilter ? w.matchingRows : w.items
      let ids = embedded || w.hasActiveFilter ? Set(tasks.map(\.id)) : nil
      let events = calendar.events.filter { event in
        guard let ids, let task = event.task else { return true }
        return ids.contains(task)
      }
      CalendarPanelContent(w: w, calendar: calendar, embedded: embedded, tasks: tasks,
        index: CalendarDayIndex(tasks: tasks, events: events, days: calendar.days, year: calendar.span == .year))
    }
  }

  private struct CalendarPanelContent: View {
    @ObservedObject var w: TaskList
    @ObservedObject var calendar: AppleCalendar
    @Environment(\.taskInspectorInset) private var inspectorInset
    let embedded: Bool
    let tasks: [Todo]
    let index: CalendarDayIndex
    @CalendarPanelState private var wide = false
    @CalendarPanelState private var taskBlocksOnly = false
    @CalendarPanelState private var initialized = false
    @CalendarPanelState private var showingDatePicker = false
    @CalendarPanelState private var showingFilterPopover = false
    @CalendarPanelState private var unscheduledExpanded = false
    @CalendarPanelState private var resizingEventID: String?
    @CalendarPanelState private var targetedDay: Date?
    @CalendarPanelState private var scheduling: (day: Date, rows: [Todo])?
    @CalendarPanelState private var unscheduledDropTargeted = false
    @CalendarPanelState private var timelineMode = false
    @CalendarPanelState private var liveResizeMinutes: [String: Int] = [:]
    private var dragCoordinator: DragSessionCoordinator { .shared }
    private var dragScope: DropPresentationID {
      DropPresentationID(paneID: ObjectIdentifier(w), surface: "calendar")
    }
    @CalendarPanelState private var timePreview: DropProposal = .none
    @CalendarPanelState private var timedTaskID: UUID?
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(iOS)
      private let touchSize: CGFloat = 44
    #else
      private let touchSize: CGFloat = 28
    #endif

    private var isViewingToday: Bool {
      let cal = Calendar.current
      switch calendar.span {
      case .day: return cal.isDateInToday(calendar.date)
      case .week: return cal.isDate(calendar.date, equalTo: Date(), toGranularity: .weekOfYear)
      case .month: return cal.isDate(calendar.date, equalTo: Date(), toGranularity: .month)
      case .year: return cal.isDate(calendar.date, equalTo: Date(), toGranularity: .year)
      }
    }

    private var headerDateLabel: String {
      switch calendar.span {
      case .day:
        return calendar.date.formatted(.dateTime.month(.wide).day())
      case .week:
        if let first = calendar.days.first, let last = calendar.days.last {
          let cal = Calendar.current
          if cal.component(.month, from: first) == cal.component(.month, from: last) {
            return "\(first.formatted(.dateTime.month(.abbreviated).day())) – \(last.formatted(.dateTime.day()))"
          }
          return "\(first.formatted(.dateTime.month(.abbreviated).day())) – \(last.formatted(.dateTime.month(.abbreviated).day()))"
        }
        return calendar.date.formatted(.dateTime.month(.abbreviated).day())
      case .month:
        return calendar.date.formatted(.dateTime.month(.wide).year())
      case .year:
        return calendar.date.formatted(.dateTime.year())
      }
    }

    private var unscheduledTasks: [Todo] {
      let scheduled = Set(calendar.events.compactMap(\.task))
      return w.visible.filter { row in
        row.planned == nil && row.completed == nil && row.canceled == nil && !row.trashed
          && !scheduled.contains(row.id)
      }
    }

    private var pendingReviews: [AppleCalendar.Review] {
      calendar.reviews.filter { $0.decision.status != "current" }
    }

    private var selectedTask: Todo? {
      guard case .task(let id) = w.contextualSelection else { return nil }
      return w.item(id)
    }

    private var selectedProject: CollectionRecord? {
      guard case .project(let id) = w.contextualSelection else { return nil }
      return w.catalog.records.first { $0.id == id }
    }

    private func isSelectedTaskDay(_ day: Date) -> Bool {
      guard let task = selectedTask else { return false }
      let cal = Calendar.current
      return [task.planned, task.date].compactMap { $0 }.contains { cal.isDate($0, inSameDayAs: day) }
    }

    private func isSelectedTaskMonth(_ monthStart: Date) -> Bool {
      guard let task = selectedTask else { return false }
      let cal = Calendar.current
      return [task.planned, task.date].compactMap { $0 }.contains {
        cal.isDate($0, equalTo: monthStart, toGranularity: .month)
      }
    }

    /// Returns the selected task's primary scheduled date if it lies outside the currently visible range.
    private var selectedTaskOutOfRangeDate: Date? {
      guard let task = selectedTask else { return nil }
      let dates = [task.planned, task.date].compactMap { $0 }
      guard let primary = dates.first else { return nil }
      guard let interval = calendar.interval else { return nil }
      if dates.contains(where: { interval.contains($0) }) { return nil }
      return primary
    }

    @ViewBuilder
    private var contextualScheduleStrip: some View {
      if let task = selectedTask, !task.trashed {
        let cal = Calendar.current
        let plannedOnViewed = task.planned.map { cal.isDate($0, inSameDayAs: calendar.date) } == true
        VStack(alignment: .leading, spacing: 6) {
            if let reveal = selectedTaskOutOfRangeDate {
              Button {
                withAnimation(.snappy(duration: 0.16)) { calendar.date = reveal }
              } label: {
                Text("Reveal \(reveal.formatted(.dateTime.month(.abbreviated).day()))")
                  .font(.system(size: 11, weight: .medium))
                  .foregroundStyle(Kind.tasks.tint)
              }
              .buttonStyle(.plain)
              .haruTooltip(String(localized: "Jump calendar to this task's scheduled date"))
            }

          HStack(spacing: 8) {
            if let planned = task.planned {
              Text("Planned \(planned.formatted(.dateTime.month(.abbreviated).day()))")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            }
            if let due = task.date {
              Text("Due \(due.formatted(.dateTime.month(.abbreviated).day()))")
                .font(.system(size: 11))
                .foregroundStyle(
                  due < cal.startOfDay(for: Date()) && task.completed == nil
                    ? HaruColors.statusOverdue : .secondary)
            }
            if task.planned == nil && task.date == nil {
              Text("Unscheduled")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 4)
            if !plannedOnViewed && task.completed == nil && task.canceled == nil {
              HaruButton("Plan \(calendar.date.formatted(.dateTime.month(.abbreviated).day()))") {
                _ = w.change([task], "schedule", .date(calendar.date))
              }
              .buttonStyle(.plain)
              .font(.system(size: 11, weight: .medium))
              .foregroundStyle(Kind.tasks.tint)
            }
            if calendar.connected && task.completed == nil && task.canceled == nil {
              Button {
                calendar.prepare(task, day: task.planned ?? calendar.date)
              } label: {
                Image(systemName: "calendar.badge.plus")
                  .font(.system(size: 11.5))
                  .foregroundStyle(Kind.tasks.tint)
              }
              .buttonStyle(.plain)
              .haruTooltip(String(localized: "Block time for \(task.name)"))
              .accessibilityLabel("Block time for \(task.name)")
            }
          }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(task.name)
      } else if let project = selectedProject {
        let projectScheduledCount = tasks.filter {
          !$0.trashed && $0.completed == nil && $0.canceled == nil
            && $0.collectionID == project.id && ($0.planned != nil || $0.date != nil)
        }.count
        HStack(spacing: 6) {
          Image(systemName: "folder")
            .font(.system(size: 10.5))
            .foregroundStyle(.secondary)
          Text(project.name)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)
          Spacer(minLength: 4)
          Text("\(projectScheduledCount) scheduled")
            .font(.system(size: 11).monospacedDigit())
            .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 4)
      }
    }

    @ViewBuilder private var calendarControls: some View {
      if embedded {
        HStack(spacing: 8) {
          dateButton
          scalePicker
          dateArrows
          todayButton
          Spacer(minLength: 4)
          filterButton
        }
      } else {
        VStack(alignment: .leading, spacing: 6) {
          HStack(spacing: 6) {
            dateButton
            Spacer(minLength: 4)
            todayButton
            dateArrows
          }
          HStack(spacing: 6) {
            scalePicker
            Spacer(minLength: 4)
            filterButton
          }
        }
      }
    }

    private var dateButton: some View {
      Button {
        showingDatePicker.toggle()
      } label: {
        Text(headerDateLabel)
          .font(.system(size: 14, weight: .semibold))
          .foregroundStyle(.primary)
          .lineLimit(1)
      }
      .buttonStyle(.plain)
      .haruTooltip(String(localized: "Jump to date"))
      .haruAnchoredPopover(id: "calendar-panel-date", isPresented: $showingDatePicker, edge: .bottom) {
        HaruDatePickerContent(
          selectedDate: calendar.date,
          configuration: .calendarNavigation,
          onDismiss: { showingDatePicker = false },
          onSelect: { picked in
            calendar.date = picked
          }
        )
      }
    }

    private var scalePicker: some View {
      HaruSelect(
        label: "Calendar scale",
        selection: calendar.span,
        options: AppleCalendar.Span.allCases.map { span in
          HaruSelectionOption(id: span, title: span.rawValue)
        },
        variant: .subtle,
        scale: .compact,
        popoverID: "calendar-panel-scale",
        popoverWidth: 150
      ) { span in
        withAnimation(.snappy(duration: 0.16)) { calendar.span = span }
      }
      .fixedSize()
      .haruTooltip(String(localized: "Calendar scale"))
    }

    private var dateArrows: some View {
      HStack(spacing: 2) {
        Button {
          shift(-1)
        } label: {
          Image(systemName: "chevron.left")
            .font(.system(size: 11, weight: .semibold))
            .frame(width: 22, height: 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .haruTooltip(String(localized: "Previous"))
        .foregroundStyle(.secondary)
        .accessibilityLabel("Previous")

        Button {
          shift(1)
        } label: {
          Image(systemName: "chevron.right")
            .font(.system(size: 11, weight: .semibold))
            .frame(width: 22, height: 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .haruTooltip(String(localized: "Next"))
        .foregroundStyle(.secondary)
        .accessibilityLabel("Next")
      }
    }

    @ViewBuilder private var todayButton: some View {
      if !isViewingToday {
        HaruButton("Today") {
          withAnimation(.snappy(duration: 0.16)) { calendar.date = Date() }
        }
        .buttonStyle(.plain)
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(Kind.tasks.tint)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Kind.tasks.tint.opacity(0.11), in: Capsule())
      }
    }

    private var filterButton: some View {
      // Calendar filter & Apple Calendar source popover
      Button {
        showingFilterPopover.toggle()
      } label: {
        Image(
          systemName: taskBlocksOnly
            ? "line.3.horizontal.decrease.circle.fill"
            : "line.3.horizontal.decrease.circle"
        )
        .font(.system(size: 12.5))
        .foregroundStyle(
          (taskBlocksOnly || showingFilterPopover) ? Kind.tasks.tint : .secondary
        )
        .frame(width: 24, height: 24)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .fixedSize()
      .haruTooltip(String(localized: "Calendar filter & sources"))
      .haruAnchoredPopover(
        id: "calendar-panel-filter",
        isPresented: $showingFilterPopover
      ) {
        VStack(alignment: .leading, spacing: 10) {
          if calendar.connected {
            Toggle("Only show task blocks", isOn: $taskBlocksOnly)
              .font(HaruTypography.compactControl)
              .toggleStyle(.switch)
              .controlSize(.mini)

            Divider().overlay(HaruColors.borderSubtle)

            VStack(alignment: .leading, spacing: 4) {
              Text("Apple Calendar")
                .font(HaruTypography.sectionCaption)
                .foregroundStyle(HaruColors.textTertiary)
              Label("Connected", systemImage: "checkmark.circle.fill")
                .font(HaruTypography.supporting)
                .foregroundStyle(Kind.tasks.tint)
                .padding(.vertical, 2)
              Button {
                calendar.refresh()
                showingFilterPopover = false
              } label: {
                Label("Refresh events", systemImage: "arrow.clockwise")
                  .frame(maxWidth: .infinity, alignment: .leading)
              }
              .buttonStyle(.haru(.ghost, scale: .compact, expand: true))
              .haruTooltip(String(localized: "Refresh events"))

              Button(role: .destructive) {
                calendar.disconnect()
                showingFilterPopover = false
              } label: {
                Label("Disconnect Apple Calendar", systemImage: "xmark.circle")
                  .frame(maxWidth: .infinity, alignment: .leading)
              }
              .buttonStyle(.haru(.destructive, scale: .compact, expand: true))
              .haruTooltip(String(localized: "Disconnect Apple Calendar"))
            }
          } else {
            Button {
              showingFilterPopover = false
              Task { await calendar.connect() }
            } label: {
              Label("Connect Apple Calendar…", systemImage: "calendar.badge.plus")
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.haru(.primary, scale: .compact, expand: true))
            .haruTooltip(String(localized: "Connect Apple Calendar…"))
          }
        }
        .padding(12)
        .frame(width: 224)
      }
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 10) {
        if !embedded {
          HStack {
            Text("Calendar").font(.title3.bold())
            Spacer()
          }
        }

        calendarControls
          .padding(.trailing, embedded ? 12 : 0)
          .anchorPreference(key: TaskControlsBottom.self, value: .bottom) { $0 }

        // Only surface warnings when something requires attention
        if let error = calendar.error {
          HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
              .font(.caption)
              .foregroundStyle(HaruColors.statusWaiting)
            Text(error)
              .font(.caption)
              .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Button {
              calendar.error = nil
            } label: {
              Image(systemName: "xmark")
                .font(.caption2)
                .foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
            .haruTooltip(String(localized: "Dismiss"))
          }
          .padding(8)
          .background(HaruColors.statusWaiting.opacity(0.09), in: .rect(cornerRadius: 8))
          .padding(.trailing, inspectorInset + (embedded ? 12 : 0))
        }

        if !embedded { contextualScheduleStrip }

        ScrollView {
          LazyVStack(alignment: .leading, spacing: 12) {
            if !pendingReviews.isEmpty {
              CalendarChanges(w: w, calendar: calendar)
            }

            switch calendar.span {
            case .day:
              dayView(Calendar.current.startOfDay(for: calendar.date), showDayHeading: true)
            case .week:
              #if os(macOS)
                if wide {
                  expandedSidebarWeekGrid
                } else {
                  ForEach(calendar.days, id: \.self) { day in
                    dayView(day, showDayHeading: true)
                  }
                }
              #else
                ForEach(calendar.days, id: \.self) { day in
                  dayView(day, showDayHeading: true)
                }
              #endif
            case .month:
              #if os(macOS)
                if wide {
                  expandedSidebarMonthGrid
                  Divider().opacity(0.4)
                  dayView(Calendar.current.startOfDay(for: calendar.date), showDayHeading: true)
                } else {
                  calendarGrid
                  Divider().opacity(0.4)
                  dayView(Calendar.current.startOfDay(for: calendar.date), showDayHeading: true)
                }
              #else
                calendarGrid
                Divider().opacity(0.4)
                dayView(Calendar.current.startOfDay(for: calendar.date), showDayHeading: true)
              #endif
            case .year:
              yearOverviewGrid
            }

            // Collapsible Unscheduled tasks section with count (also a drop target to unschedule)
            let unscheduled = unscheduledTasks
            Divider().opacity(0.4)
            unscheduledSection(unscheduled)
          }
          .padding(.bottom, 12)
          .padding(.trailing, inspectorInset + (embedded ? 12 : 0))
        }
        .scrollIndicators(.automatic)
      }
      .padding(.leading, 12)
      .padding(.trailing, embedded ? 0 : 12)
      .onGeometryChange(for: Bool.self) { $0.size.width - inspectorInset >= 540 } action: { wide = $0 }
      .padding(.top, embedded ? 8 : 12)
      .padding(.bottom, 8)
      // Week cells own their hover state. Matrix and list proposals must
      // not rebuild the calendar while a task crosses between views.
      .onReceive(dragCoordinator.$proposal) { _ in
        let proposal = dragCoordinator.proposal(for: dragScope)
        if case .timeBlockPreview = proposal { timePreview = proposal }
        else if timePreview != .none { timePreview = .none }
      }
      .onReceive(dragCoordinator.$activeTaskIDs) { ids in
        if calendar.span == .day && timelineMode && timedTaskID != ids.first { timedTaskID = ids.first }
      }
      .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in
        calendar.refresh()
      }
      .onAppear {
        if !calendar.connected { try? calendar.connectAuthorized() }
        if !initialized && !calendar.connected { calendar.span = .day }
        initialized = true
      }
      .onChange(of: w.items) { if calendar.connected { calendar.reviewLinks() } }
      .onChange(of: phase) { if phase == .active { calendar.refresh() } }
      .sheet(item: $calendar.draft) { draft in BlockEditor(calendar: calendar, draft: draft).haruTooltipHost() }
    }

    private func unscheduledSection(_ tasks: [Todo]) -> some View {
      VStack(alignment: .leading, spacing: 6) {
        Button {
          withAnimation(.snappy(duration: 0.16)) { unscheduledExpanded.toggle() }
        } label: {
          HStack(spacing: 6) {
            Image(systemName: unscheduledExpanded ? "chevron.down" : "chevron.right")
              .font(.system(size: 9.5, weight: .semibold))
              .foregroundStyle(.tertiary)
              .frame(width: 12)
            Text("Unscheduled tasks")
              .font(.system(size: 12, weight: .semibold))
              .foregroundStyle(unscheduledDropTargeted ? Kind.tasks.tint : .secondary)
            Spacer()
            Text("\(tasks.count)")
              .font(.system(size: 11, weight: .medium).monospacedDigit())
              .foregroundStyle(.secondary)
              .padding(.horizontal, 6)
              .padding(.vertical, 1.5)
              .background(HaruColors.primaryTone(opacity: 0.06), in: Capsule())
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .haruTooltip(unscheduledExpanded ? "Hide unscheduled tasks" : "Show unscheduled tasks")

        if unscheduledExpanded {
          if tasks.isEmpty && !unscheduledDropTargeted {
            Text("Drop a scheduled task here to unschedule it")
              .font(.system(size: 11.5))
              .foregroundStyle(.tertiary)
              .padding(.horizontal, 4)
              .padding(.vertical, 2)
          } else {
            VStack(alignment: .leading, spacing: 3) {
              if unscheduledDropTargeted {
                DropInsertionGapView(
                  indentLevel: 0,
                  leadingBase: 0,
                  height: dragCoordinator.draggedItemHeight ?? 28
                )
              }
              ForEach(tasks.prefix(16)) { row in
                let suppressed = dragCoordinator.isSourceSuppressed(row.id, in: dragScope)
                SourceSizedDragSource(
                  payload: { row.referenceText },
                  onBegin: { size in
                    dragCoordinator.beginTaskDrag(ids: [row.id], itemHeight: size.height,
                      itemWidth: size.width, sourceKind: .other, sourceScope: dragScope)
                  },
                  onEnd: { dragCoordinator.endDrag(committed: $0) },
                  preview: { size in
                    CalendarUnscheduledTaskPreview(name: row.name,
                      showsBlockButton: calendar.connected, measured: size)
                  }
                ) {
                  HStack(spacing: 6) {
                    Circle()
                      .stroke(HaruColors.secondaryTone(opacity: 0.5), lineWidth: 1.2)
                      .frame(width: 10, height: 10)
                    Text(row.name)
                      .font(.system(size: 12))
                      .lineLimit(1)
                    Spacer(minLength: 4)
                    if calendar.connected {
                      Button {
                        calendar.prepare(row, day: calendar.date)
                      } label: {
                        Image(systemName: "calendar.badge.plus")
                          .font(.system(size: 11))
                          .foregroundStyle(.secondary)
                      }
                      .buttonStyle(.plain)
                      .haruTooltip(String(localized: "Schedule time block"))
                    }
                  }
                  .padding(.horizontal, 8)
                  .padding(.vertical, 5)
                  .background(HaruColors.primaryTone(opacity: 0.035), in: .rect(cornerRadius: 6))
                  .contentShape(Rectangle())
                }
                .frame(height: suppressed ? 0 : nil)
                .clipped()
                .opacity(suppressed ? 0 : 1)
              }
            }
            .animation(reduceMotion ? nil : DragDropTuning.displacementSpring, value: unscheduledDropTargeted)
          }
        }
      }
      .padding(6)
      .background(
        unscheduledDropTargeted ? Kind.tasks.tint.opacity(0.1) : Color.clear,
        in: .rect(cornerRadius: 8)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 8)
          .stroke(unscheduledDropTargeted ? Kind.tasks.tint.opacity(0.5) : Color.clear, lineWidth: 1.2)
      )
      .haruStringDrop { values, _ in
        let dropped = w.droppedTasks(from: values)
        let scheduled = dropped.filter { $0.planned != nil }
        guard !scheduled.isEmpty else { return false }
        var spec = TaskMoveSpec()
        spec.schedule = .clear
        return w.commitTaskDrop(scheduled, spec: spec, actionLabel: "schedule")
      } isTargeted: { targeted in
        unscheduledDropTargeted = targeted
      }
    }

    private var yearOverviewGrid: some View {
      let cal = Calendar.current
      return LazyVGrid(
        columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3),
        spacing: 8
      ) {
        ForEach(calendar.months, id: \.self) { monthStart in
          let isCurrentMonth = cal.isDate(monthStart, equalTo: Date(), toGranularity: .month)
          let isSelectedMonth = cal.isDate(monthStart, equalTo: calendar.date, toGranularity: .month)
          let hasSelectedTask = isSelectedTaskMonth(monthStart)
          let taskCount = index.monthCounts[monthStart, default: 0]
          Button {
            withAnimation(.snappy(duration: 0.16)) {
              calendar.date = monthStart
              calendar.span = .month
            }
          } label: {
            VStack(alignment: .leading, spacing: 4) {
              Text(monthStart, format: .dateTime.month(.abbreviated))
                .font(.system(size: 12, weight: isSelectedMonth || isCurrentMonth || hasSelectedTask ? .semibold : .medium))
                .foregroundStyle(isCurrentMonth || hasSelectedTask ? Kind.tasks.tint : .primary)
              Text(taskCount == 0 ? "—" : "\(taskCount) \(taskCount == 1 ? "task" : "tasks")")
                .font(.system(size: 10.5).monospacedDigit())
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(
              isSelectedMonth || hasSelectedTask ? Kind.tasks.tint.opacity(0.12) : HaruColors.primaryTone(opacity: 0.04),
              in: .rect(cornerRadius: 8)
            )
            .overlay(
              RoundedRectangle(cornerRadius: 8)
                .stroke(
                  hasSelectedTask
                    ? Kind.tasks.tint.opacity(0.65)
                    : isCurrentMonth ? Kind.tasks.tint.opacity(0.35) : Color.clear,
                  lineWidth: hasSelectedTask ? 1.5 : 1)
            )
          }
          .buttonStyle(.plain)
          .haruTooltip(monthStart.formatted(.dateTime.month(.wide).year()))
        }
      }
    }

    var calendarGrid: some View {
      let cal = Calendar.current
      let leading =
        (cal.component(.weekday, from: calendar.interval?.start ?? calendar.date) - cal.firstWeekday
          + 7) % 7
      return LazyVGrid(
        columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 3
      ) {
        ForEach(0..<7, id: \.self) { index in
          Text(cal.veryShortStandaloneWeekdaySymbols[(index + cal.firstWeekday - 1) % 7])
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(.tertiary)
        }
        ForEach((-leading)..<0, id: \.self) { _ in Color.clear.frame(height: 1) }
        ForEach(calendar.days, id: \.self) { day in
          let selected = cal.isDate(day, inSameDayAs: calendar.date)
          let isToday = cal.isDateInToday(day)
          let matchesTask = isSelectedTaskDay(day)
          let busy = !planned(day).isEmpty || index.events[day] != nil
          let isTargeted = targetedDay.map { cal.isDate($0, inSameDayAs: day) } == true
          Button {
            calendar.date = day
          } label: {
            VStack(spacing: 2) {
              Text(day, format: .dateTime.day())
                .font(.system(size: 12, weight: selected || isToday || matchesTask ? .semibold : .regular))
              Circle().fill(selected ? HaruColors.onPrimaryAction : Kind.tasks.tint)
                .frame(width: matchesTask ? 4.5 : 3.5, height: matchesTask ? 4.5 : 3.5)
                .opacity(busy || matchesTask ? 1 : 0)
            }
            .frame(maxWidth: .infinity, minHeight: touchSize)
            .foregroundStyle(selected ? HaruColors.onPrimaryAction : (isToday || matchesTask) ? Kind.tasks.tint : Color.primary)
            .background(
              isTargeted
                ? Kind.tasks.tint.opacity(0.22)
                : selected
                  ? Kind.tasks.stamp
                  : matchesTask
                    ? Kind.tasks.tint.opacity(0.16)
                    : isToday ? Kind.tasks.tint.opacity(0.11) : .clear,
              in: .rect(cornerRadius: 7)
            )
            .overlay(
              RoundedRectangle(cornerRadius: 7)
                .stroke(
                  isTargeted
                    ? Kind.tasks.tint
                    : matchesTask && !selected
                      ? Kind.tasks.tint.opacity(0.7)
                      : isToday && !selected ? Kind.tasks.tint.opacity(0.4) : .clear,
                  lineWidth: isTargeted || matchesTask ? 1.5 : 1)
            )
            .contentShape(Rectangle())
          }.buttonStyle(.plain)
          .haruTooltip(day.formatted(date: .complete, time: .omitted))
            .accessibilityLabel(day.formatted(date: .complete, time: .omitted))
            .accessibilityValue(busy ? "Has events" : "No events")
            .accessibilityAddTraits(cal.isDate(day, inSameDayAs: calendar.date) ? .isSelected : [])
            .haruStringDrop { values, _ in
              scheduleDroppedTasks(values, on: day)
            } isTargeted: { targeted in
              if targeted {
                targetedDay = day
              } else if targetedDay.map({ cal.isDate($0, inSameDayAs: day) }) == true {
                targetedDay = nil
              }
            }
        }
      }
    }

    func shift(_ n: Int) {
      if let next = Calendar.current.date(
        byAdding: calendar.span.component, value: n, to: calendar.date)
      {
        calendar.date = next
      }
    }

    private func planned(_ day: Date, targeted: Bool? = nil) -> [Todo] {
      var rows = index.tasks[day] ?? []
      let additions: [Todo]
      if let scheduling, scheduling.day == day {
        additions = scheduling.rows
      } else if targeted ?? (day == targetedDay), !dragCoordinator.activeTaskIDs.isEmpty {
        additions = dragCoordinator.activeTaskIDs.compactMap { w.item($0) }
      } else { return rows }
      let existing = Set(rows.map(\.id))
      rows.append(contentsOf: additions.filter { !existing.contains($0.id) })
      return rows
    }

    private func eventColor(_ event: AppleCalendar.Appointment) -> Color {
      if event.task != nil { return Kind.tasks.tint }
      if let cg = event.calendarColor { return Color(cgColor: cg) }
      return .secondary
    }

    private func eventTimeLabel(_ event: AppleCalendar.Appointment) -> String {
      if event.allDay { return "All day" }
      return "\(event.start.formatted(date: .omitted, time: .shortened)) – \(event.end.formatted(date: .omitted, time: .shortened))"
    }

    private func eventDurationMinutes(_ event: AppleCalendar.Appointment) -> Int? {
      event.allDay ? nil : max(5, Int(event.end.timeIntervalSince(event.start) / 60))
    }

    private func eventDragPayload(_ event: AppleCalendar.Appointment) -> String {
      if let taskID = event.task, let task = w.item(taskID) {
        return task.referenceText
      }
      let minutes = eventDurationMinutes(event)
      return CalendarEventDropPayload(title: event.title, start: event.start, duration: minutes).encoded
    }

    private func scheduleDroppedTasks(_ values: [String], on day: Date) -> Bool {
      if let result = w.dropHabit(values, on: day, timed: false) { return result }
      let dropped = w.droppedTasks(from: values)
      guard !dropped.isEmpty else { return false }
      var spec = TaskMoveSpec()
      spec.schedule = .set(day)
      let label = Calendar.current.isDateInToday(day)
        ? "Today"
        : day.formatted(date: .abbreviated, time: .omitted)
      let ok = w.commitTaskDrop(dropped, spec: spec, actionLabel: "schedule",
        toastDestination: label, finish: { _ in scheduling = nil })
      if ok { scheduling = (day, dropped) }
      dragCoordinator.endDrag(committed: ok)
      return ok
    }

    private func dayEvents(on day: Date) -> [AppleCalendar.Appointment] {
      let events = index.events[day] ?? []
      return taskBlocksOnly ? events.filter { $0.task != nil } : events
    }

    #if os(macOS)
      // Local targeting avoids invalidating all seven columns on each crossing.
      private struct WeekDropDay<Content: View>: View {
        @CalendarPanelState private var targeted = false
        let drop: ([String]) -> Bool
        @ViewBuilder let content: (Bool) -> Content

        var body: some View {
          // Split the six-point gutter between adjacent dates. A drag
          // should never lose its destination while crossing the week.
          content(targeted)
            .padding(.horizontal, 3)
            .contentShape(Rectangle())
            .haruStringDrop { values, _ in drop(values) } isTargeted: { targeted = $0 }
        }
      }

      private var expandedSidebarWeekGrid: some View {
        let cal = Calendar.current
        return HStack(alignment: .top, spacing: 0) {
          ForEach(calendar.days, id: \.self) { day in
            WeekDropDay(drop: { scheduleDroppedTasks($0, on: day) }) { isTargeted in
              let isToday = cal.isDateInToday(day)
              let events = dayEvents(on: day)
              let tasks = planned(day, targeted: isTargeted)
              LazyVStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 4) {
                  VStack(alignment: .leading, spacing: 1) {
                    Text(day, format: .dateTime.weekday(.abbreviated))
                      .font(.system(size: 10.5, weight: .semibold))
                      .foregroundStyle(isToday ? Kind.tasks.tint : .secondary)
                    Text(day, format: .dateTime.day())
                      .font(.system(size: 15, weight: isToday ? .bold : .medium).monospacedDigit())
                      .foregroundStyle(isToday ? Kind.tasks.tint : .primary)
                  }
                  Spacer(minLength: 2)
                  Button {
                    w.openCalendarComposer(date: day)
                  } label: {
                    Image(systemName: "plus")
                      .font(.system(size: 10, weight: .medium))
                      .foregroundStyle(.tertiary)
                      .frame(width: 18, height: 18)
                      .contentShape(Rectangle())
                  }
                  .buttonStyle(.plain)
                  .haruTooltip(String(localized: "Add task on \(day.formatted(date: .abbreviated, time: .omitted))"))
                }
                Divider().opacity(0.4)
                ForEach(events) { event in
                  let accent = eventColor(event)
                  SourceSizedDragSource(
                    payload: { eventDragPayload(event) },
                    onBegin: { _ in
                      let mins = max(15, Int(event.end.timeIntervalSince(event.start) / 60))
                      dragCoordinator.beginEventDrag(payload: event.identifier,
                        durationMinutes: mins, sourceScope: dragScope)
                    },
                    onEnd: { ok in
                      if dragCoordinator.activeEventPayload == event.identifier {
                        dragCoordinator.endDrag(committed: ok)
                      }
                    },
                    preview: { size in
                      CalendarEventChipPreview(
                        title: event.title,
                        startText: event.start.formatted(date: .omitted, time: .shortened),
                        showsTime: !event.allDay,
                        accent: accent,
                        measured: size)
                    }
                  ) {
                    HStack(spacing: 4) {
                      RoundedRectangle(cornerRadius: 1.5).fill(accent).frame(width: 2)
                      VStack(alignment: .leading, spacing: 1) {
                        if !event.allDay {
                          Text(event.start.formatted(date: .omitted, time: .shortened))
                            .font(.system(size: 9.5).monospacedDigit())
                            .foregroundStyle(.secondary)
                        }
                        Text(event.title)
                          .font(.system(size: 11, weight: .medium))
                          .lineLimit(2)
                      }
                    }
                    .padding(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(accent.opacity(0.1), in: .rect(cornerRadius: 5))
                    .contentShape(Rectangle())
                  }
                }
                ForEach(tasks) { task in
                  let suppressed = dragCoordinator.isSourceSuppressed(task.id, in: dragScope)
                  SourceSizedDragSource(
                    payload: { task.referenceText },
                    onBegin: { size in
                      dragCoordinator.beginTaskDrag(ids: [task.id], itemHeight: size.height,
                        itemWidth: size.width, sourceKind: .other, sourceScope: dragScope)
                    },
                    onEnd: { dragCoordinator.endDrag(committed: $0) },
                    preview: { size in
                      CalendarTaskChipPreview(name: task.name, measured: size)
                    }
                  ) {
                    HStack(spacing: 4) {
                      TaskStateControl(w: w, row: task, size: 11, hitTarget: 16)
                      Button { w.jump(task) } label: {
                        Text(task.name)
                          .font(.system(size: 11))
                          .foregroundStyle(.primary)
                          .lineLimit(1)
                          .truncationMode(.tail)
                          .frame(maxWidth: .infinity, alignment: .leading)
                      }.buttonStyle(.plain)
                      .haruTooltip(task.name)
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 3)
                    .background(HaruColors.primaryTone(opacity: 0.035), in: .rect(cornerRadius: 5))
                    .contentShape(Rectangle())
                  }
                  .frame(height: suppressed ? 0 : nil)
                  .clipped()
                  .opacity(suppressed ? 0 : 1)
                }
                if isTargeted {
                  DropInsertionGapView(
                    indentLevel: 0,
                    leadingBase: 0,
                    height: min(32, dragCoordinator.draggedItemHeight ?? 24)
                  )
                }
                Spacer(minLength: 16)
              }
              .animation(reduceMotion ? nil : DragDropTuning.displacementSpring, value: isTargeted)
              .padding(7)
              .frame(maxWidth: .infinity, minHeight: 280, alignment: .topLeading)
              .background(
                isTargeted && dragCoordinator.localPayload == nil
                  ? AnyShapeStyle(Kind.tasks.tint.opacity(0.12))
                  : isToday
                    ? AnyShapeStyle(Kind.tasks.tint.opacity(0.045))
                    : AnyShapeStyle(HaruColors.primaryTone(opacity: 0.025)),
                in: .rect(cornerRadius: 8)
              )
              .overlay(
                RoundedRectangle(cornerRadius: 8)
                  .stroke(
                    isTargeted
                      ? Kind.tasks.tint
                      : isToday ? Kind.tasks.tint.opacity(0.32) : HaruColors.primaryTone(opacity: 0.06),
                    lineWidth: isTargeted ? 1.5 : 1)
              )
            }
          }
        }.padding(.horizontal, -3)
      }

      private var expandedSidebarMonthGrid: some View {
        let cal = Calendar.current
        let leading =
          (cal.component(.weekday, from: calendar.interval?.start ?? calendar.date) - cal.firstWeekday
            + 7) % 7
        return LazyVGrid(
          columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7),
          spacing: 4
        ) {
          ForEach(0..<7, id: \.self) { index in
            Text(cal.shortStandaloneWeekdaySymbols[(index + cal.firstWeekday - 1) % 7])
              .font(.system(size: 10.5, weight: .semibold))
              .foregroundStyle(.secondary)
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(.leading, 4)
          }
          ForEach((-leading)..<0, id: \.self) { _ in Color.clear.frame(height: 1) }
          ForEach(calendar.days, id: \.self) { day in
            let isToday = cal.isDateInToday(day)
            let isSelected = cal.isDate(day, inSameDayAs: calendar.date)
            let isTargeted = targetedDay.map { cal.isDate($0, inSameDayAs: day) } == true
            let events = dayEvents(on: day)
            let tasks = planned(day)
            let totalCount = events.count + tasks.count
            let overflowCount = max(0, totalCount - 3)
            VStack(alignment: .leading, spacing: 3) {
              Text(day, format: .dateTime.day())
                .font(.system(size: 11.5, weight: isToday || isSelected ? .bold : .medium).monospacedDigit())
                .foregroundStyle(isToday ? Kind.tasks.tint : .primary)
              ForEach(events.prefix(2)) { event in
                let accent = eventColor(event)
                SourceSizedDragSource(
                  payload: { eventDragPayload(event) },
                  onBegin: { _ in
                    let mins = max(15, Int(event.end.timeIntervalSince(event.start) / 60))
                    dragCoordinator.beginEventDrag(payload: event.identifier,
                      durationMinutes: mins, sourceScope: dragScope)
                  },
                  onEnd: { ok in
                    if dragCoordinator.activeEventPayload == event.identifier {
                      dragCoordinator.endDrag(committed: ok)
                    }
                  },
                  preview: { size in
                    CalendarEventLinePreview(title: event.title, accent: accent, measured: size)
                  }
                ) {
                  Text(event.title)
                    .font(.system(size: 10))
                    .lineLimit(1)
                    .padding(.horizontal, 3.5)
                    .padding(.vertical, 1.5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(accent.opacity(0.13), in: .rect(cornerRadius: 3.5))
                }
              }
              ForEach(tasks.prefix(max(0, 3 - min(2, events.count)))) { task in
                SourceSizedDragSource(
                  payload: { task.referenceText },
                  onBegin: { size in
                    dragCoordinator.beginTaskDrag(ids: [task.id], itemHeight: size.height,
                      itemWidth: size.width, sourceKind: .other, sourceScope: dragScope)
                  },
                  onEnd: { dragCoordinator.endDrag(committed: $0) },
                  preview: { size in
                    CalendarTaskLinePreview(name: task.name, measured: size)
                  }
                ) {
                  Text(task.name)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
              }
              if overflowCount > 0 {
                Text("+\(overflowCount)")
                  .font(.system(size: 9.5))
                  .foregroundStyle(.tertiary)
              }
              Spacer(minLength: 0)
            }
            .padding(5)
            .frame(maxWidth: .infinity, minHeight: 74, alignment: .topLeading)
            .background(
              isTargeted
                ? AnyShapeStyle(Kind.tasks.tint.opacity(0.14))
                : isSelected
                  ? AnyShapeStyle(Kind.tasks.tint.opacity(0.08))
                  : isToday
                    ? AnyShapeStyle(Kind.tasks.tint.opacity(0.04))
                    : AnyShapeStyle(HaruColors.primaryTone(opacity: 0.025)),
              in: .rect(cornerRadius: 7)
            )
            .overlay(
              RoundedRectangle(cornerRadius: 7)
                .stroke(
                  isTargeted
                    ? Kind.tasks.tint
                    : isSelected
                      ? Kind.tasks.tint.opacity(0.5)
                      : isToday ? Kind.tasks.tint.opacity(0.3) : HaruColors.primaryTone(opacity: 0.06),
                  lineWidth: isTargeted ? 1.5 : 1)
            )
            .contentShape(Rectangle())
            .onTapGesture {
              calendar.date = day
            }
            .haruStringDrop { values, _ in
              scheduleDroppedTasks(values, on: day)
            } isTargeted: { targeted in
              if targeted {
                targetedDay = day
              } else if targetedDay.map({ cal.isDate($0, inSameDayAs: day) }) == true {
                targetedDay = nil
              }
            }
          }
        }
      }
    #endif

    func dayView(_ day: Date, showDayHeading: Bool) -> some View {
      let cal = Calendar.current
      let tasks = planned(day)
      let selectedID = selectedTask?.id
      let habits = w.habitRows(on: day, agenda: true)
      let events = dayEvents(on: day)
      let isToday = cal.isDateInToday(day)
      let isTargeted = targetedDay.map { cal.isDate($0, inSameDayAs: day) } == true

      return VStack(alignment: .leading, spacing: 6) {
        if showDayHeading || calendar.span == .day {
          HStack(spacing: 6) {
            if showDayHeading {
              Text(
                calendar.span == .day
                  ? day.formatted(.dateTime.weekday(.wide))
                  : day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
              )
              .font(.system(size: 12, weight: .semibold))
              .foregroundStyle(isToday ? Kind.tasks.tint : .secondary)
            }
            Spacer()
            if calendar.span == .day && (calendar.connected || !habits.isEmpty) {
              Button {
                withAnimation(.snappy(duration: 0.16)) { timelineMode.toggle() }
              } label: {
                Image(systemName: timelineMode ? "list.bullet" : "clock")
                  .font(.system(size: 11, weight: .medium))
                  .foregroundStyle(timelineMode ? Kind.tasks.tint : .secondary)
                  .frame(width: 22, height: 20)
                  .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              .haruTooltip(timelineMode ? "Switch to compact agenda" : "Switch to hourly timeline")
              .accessibilityLabel(timelineMode ? "Compact agenda view" : "Hourly timeline view")
            }
            Button {
              w.openCalendarComposer(date: day)
            } label: {
              Image(systemName: "plus")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .haruTooltip(String(localized: "Add task on this day"))
            .accessibilityLabel("Add task on \(day.formatted(date: .abbreviated, time: .omitted))")
          }
        }

        if calendar.span == .day && timelineMode && (calendar.connected || !habits.isEmpty) {
          HabitRows(w: w, rows: habits.filter { $0.plannedTime == nil }, agenda: true)
          dayTimelineView(day, events: events, tasks: tasks, habits: habits.filter { $0.plannedTime != nil })
        } else {
        HabitRows(w: w, rows: habits, agenda: true)
        // Compact agenda entries for Apple Calendar events (draggable to task list)
        ForEach(events) { event in
          let accent = eventColor(event)
          VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 8) {
              // Compact time column
              VStack(alignment: .trailing, spacing: 1) {
                if event.allDay {
                  Text("All day")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                } else {
                  Text(event.start.formatted(date: .omitted, time: .shortened))
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                  Text(event.end.formatted(date: .omitted, time: .shortened))
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.tertiary)
                }
              }
              .frame(width: 52, alignment: .trailing)

              // Subtle calendar color bar
              RoundedRectangle(cornerRadius: 1.5)
                .fill(accent.opacity(0.8))
                .frame(width: 2.5)
                .padding(.vertical, 1)

              // Entry title & subtle metadata
              VStack(alignment: .leading, spacing: 2) {
                if let id = event.task, let task = w.item(id) {
                  Button {
                    w.receive(Kind.tasks.entityURL(task.id, canonical: true))
                  } label: {
                    Text(event.title)
                      .font(.system(size: 12.5, weight: .medium))
                      .foregroundStyle(.primary)
                      .multilineTextAlignment(.leading)
                      .lineLimit(2)
                  }
                  .buttonStyle(.plain)
                  .haruTooltip(event.title)
                } else {
                  Text(event.title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                }
                Text(event.calendar)
                  .font(.system(size: 10.5))
                  .foregroundStyle(.tertiary)
                  .lineLimit(1)
              }
              Spacer(minLength: 0)

              if let id = event.task, let task = w.item(id), !event.allDay {
                HaruActionPopover {
                  HaruButton("Adjust duration…") {
                    resizingEventID = resizingEventID == event.id ? nil : event.id
                  }
                  if !calendar.reviews.contains(where: { $0.id == event.identifier }) {
                    HaruButton("Track edits on this device") {
                      calendar.adopt(event, task: task)
                    }
                  }
                } label: {
                  Image(systemName: "ellipsis")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
                }
                .haruTooltip(String(localized: "Event options"))
                .accessibilityLabel("Event options")
                .fixedSize()
              }
            }

            if resizingEventID == event.id, let id = event.task, let task = w.item(id), !event.allDay {
              BlockLength(calendar: calendar, event: event, task: task)
                .id(event.end)
                .padding(.leading, 62)
            }
          }
          .padding(.vertical, 4)
          .padding(.horizontal, 4)
          .background(
            event.task != nil && event.task == selectedTask?.id
              ? Kind.tasks.tint.opacity(0.14) : accent.opacity(0.055),
            in: .rect(cornerRadius: 6)
          )
          .overlay(
            RoundedRectangle(cornerRadius: 6)
              .stroke(
                event.task != nil && event.task == selectedTask?.id
                  ? Kind.tasks.tint.opacity(0.55) : Color.clear,
                lineWidth: 1)
          )
          .contentShape(Rectangle())
          .sourceDragSource(
            payload: { eventDragPayload(event) },
            onBegin: { _ in dragCoordinator.beginEventDrag(payload: event.identifier) },
            onEnd: { ok in
              if dragCoordinator.activeEventPayload == event.identifier {
                dragCoordinator.endDrag(committed: ok)
              }
            },
            preview: { size in
              CalendarAgendaEventPreview(
                title: event.title,
                calendarName: event.calendar,
                startText: event.start.formatted(date: .omitted, time: .shortened),
                endText: event.end.formatted(date: .omitted, time: .shortened),
                allDay: event.allDay,
                accent: accent,
                selected: event.task != nil && event.task == selectedTask?.id,
                measured: size)
            }
          )
        }

        // Planned / untimed tasks section (targeted drop zone for date scheduling — keeps deadline separate)
        LazyVStack(alignment: .leading, spacing: 4) {
          ForEach(tasks) { task in
            dayTaskRow(task, on: day, selectedID: selectedID)
          }

          if isTargeted {
            DropInsertionGapView(
              indentLevel: 0,
              leadingBase: 0,
              height: dragCoordinator.draggedItemHeight ?? 30
            )
          } else if tasks.isEmpty && events.isEmpty && habits.isEmpty {
            Text("No events or planned tasks")
              .font(.system(size: 11.5))
              .foregroundStyle(.tertiary)
              .padding(.horizontal, 4)
              .padding(.vertical, 2)
          }
        }
        .animation(reduceMotion ? nil : DragDropTuning.displacementSpring, value: isTargeted)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .haruStringDrop { values, _ in
          scheduleDroppedTasks(values, on: day)
        } isTargeted: { targeted in
          withAnimation(reduceMotion ? nil : DragDropTuning.displacementSpring) {
            if targeted {
              targetedDay = day
            } else if targetedDay.map({ cal.isDate($0, inSameDayAs: day) }) == true {
              targetedDay = nil
            }
          }
        }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Proportional hourly timeline for direct timeboxing, 15-minute snapping, conflict indication,
    /// and edge-drag resizing.
    private func dayTimelineView(
      _ day: Date,
      events: [AppleCalendar.Appointment],
      tasks: [Todo], habits: [HabitProgress]
    ) -> some View {
      let cal = Calendar.current
      let startHour = min(6, (habits.compactMap(\.plannedMinute).min() ?? 360) / 60)
      let endHour = min(24, max(22, habits.map { (($0.plannedMinute ?? 0) + ($0.record.habit?.duration ?? 30) + 59) / 60 }.max() ?? 22))
      let hourHeight: CGFloat = 52
      let totalHours = endHour - startHour
      let gridHeight = CGFloat(totalHours) * hourHeight
      let selectedID = selectedTask?.id
      let timedEvents = events.filter { !$0.allDay }
      let allDayEvents = events.filter(\.allDay)

      func dateForY(_ y: CGFloat) -> Date {
        let clampedY = max(0, min(gridHeight - 13, y))
        let rawMinutes = Int((clampedY / hourHeight) * 60)
        let snap = DragDropTuning.calendarSnapMinutes
        let snapped = (rawMinutes / snap) * snap
        let totalMinutes = startHour * 60 + snapped
        let dayStart = cal.startOfDay(for: day)
        return cal.date(bySettingHour: totalMinutes / 60, minute: totalMinutes % 60, second: 0, of: dayStart) ?? dayStart
      }

      func yForDate(_ date: Date) -> CGFloat {
        let comps = cal.dateComponents([.hour, .minute], from: date)
        let minutes = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
        let offsetMinutes = minutes - startHour * 60
        return CGFloat(offsetMinutes) / 60.0 * hourHeight
      }

      let activeDraggedTask: Todo? = timedTaskID.flatMap { w.item($0) }
      let previewMinutes = max(15,
        dragCoordinator.activeEventDurationMinutes ?? activeDraggedTask?.duration ?? 30)

      return VStack(alignment: .leading, spacing: 6) {
        if !allDayEvents.isEmpty || !tasks.isEmpty {
          LazyVStack(alignment: .leading, spacing: 4) {
            ForEach(allDayEvents) { event in
              let accent = eventColor(event)
              Text(event.title)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(accent.opacity(0.14), in: .rect(cornerRadius: 5))
            }
            ForEach(tasks) { task in
              dayTaskRow(task, on: day, selectedID: selectedID)
            }
          }
          .padding(.bottom, 4)
        }

        ZStack(alignment: .topLeading) {
          // Hour lines & labels
          VStack(spacing: 0) {
            ForEach(startHour..<endHour, id: \.self) { hour in
              HStack(alignment: .top, spacing: 6) {
                Text(String(format: "%02d:00", hour))
                  .font(.system(size: 10, weight: .medium).monospacedDigit())
                  .foregroundStyle(.tertiary)
                  .frame(width: 34, alignment: .trailing)
                  .offset(y: -5)
                Rectangle()
                  .fill(HaruColors.primaryTone(opacity: 0.07))
                  .frame(height: 0.5)
              }
              .frame(height: hourHeight, alignment: .top)
            }
          }

          // Existing timed events
          ForEach(timedEvents) { event in
            let accent = eventColor(event)
            let topY = max(0, yForDate(event.start))
            let baseMinutes = max(15, Int(event.end.timeIntervalSince(event.start) / 60))
            let displayMinutes = liveResizeMinutes[event.id] ?? baseMinutes
            let blockHeight = max(22, CGFloat(displayMinutes) / 60.0 * hourHeight)

            ZStack(alignment: .bottom) {
              HStack(alignment: .top, spacing: 6) {
                RoundedRectangle(cornerRadius: 1.5)
                  .fill(accent)
                  .frame(width: 3)
                VStack(alignment: .leading, spacing: 1) {
                  Text(event.title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                  if blockHeight >= 34 {
                    Text("\(event.start.formatted(date: .omitted, time: .shortened)) · \(displayMinutes)m")
                      .font(.system(size: 10).monospacedDigit())
                      .foregroundStyle(.secondary)
                  }
                }
                Spacer(minLength: 2)
              }
              .padding(.horizontal, 6)
              .padding(.vertical, 4)
              .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
              .background(accent.opacity(0.14), in: .rect(cornerRadius: 6))
              .overlay(
                RoundedRectangle(cornerRadius: 6)
                  .stroke(accent.opacity(0.4), lineWidth: 0.8)
              )
              .sourceDragSource(
                payload: { eventDragPayload(event) },
                onBegin: { _ in
                  dragCoordinator.beginEventDrag(payload: event.identifier,
                    durationMinutes: displayMinutes, sourceScope: dragScope)
                },
                onEnd: { ok in
                  if dragCoordinator.activeEventPayload == event.identifier {
                    dragCoordinator.endDrag(committed: ok)
                  }
                },
                preview: { size in
                  CalendarTimeBlockPreview(
                    title: event.title,
                    timeMinutes: "\(event.start.formatted(date: .omitted, time: .shortened)) · \(displayMinutes)m",
                    accent: accent,
                    measured: size)
                }
              )

              // Direct-manipulation bottom edge resize handle for Haru task blocks
              if let taskID = event.task, let task = w.item(taskID) {
                Rectangle()
                  .fill(Color.clear)
                  .frame(height: 8)
                  .contentShape(Rectangle())
                  .gesture(
                    DragGesture(minimumDistance: 2)
                      .onChanged { value in
                        let deltaMinutes = Int((value.translation.height / hourHeight) * 60)
                        let snap = DragDropTuning.calendarSnapMinutes
                        let snapped = max(15, ((baseMinutes + deltaMinutes) / snap) * snap)
                        liveResizeMinutes[event.id] = snapped
                      }
                      .onEnded { _ in
                        if let finalMinutes = liveResizeMinutes.removeValue(forKey: event.id),
                          finalMinutes != baseMinutes
                        {
                          calendar.resize(event, task: task, minutes: finalMinutes)
                        }
                      }
                  )
              }
            }
            .frame(height: blockHeight)
            .padding(.leading, 42)
            .padding(.trailing, 4)
            .offset(y: topY)
          }

          ForEach(habits) { habit in
            if let time = habit.plannedTime {
              let durationMinutes = max(15, habit.record.habit?.duration ?? 30)
              let height = max(30, CGFloat(durationMinutes) * hourHeight / 60)
              HStack(spacing: 6) {
                HabitCell(w: w, progress: habit)
                Button(habit.record.name) { w.openHabit(habit.record) }.buttonStyle(.plain).lineLimit(1)
                Spacer()
                Text(time, style: .time).font(.caption)
              }
              .padding(.horizontal, 6).frame(height: height)
              .background(Kind.tasks.tint.opacity(0.12), in: .rect(cornerRadius: 6))
              .padding(.leading, 42).padding(.trailing, 4)
              .offset(y: max(0, yForDate(time)))
              .sourceDragSource(
                payload: { "haru-habit|" + habit.record.id + "|" + HabitGoal.dayKey(day) },
                onBegin: { _ in
                  dragCoordinator.beginHabitDrag(
                    id: UUID(uuidString: habit.record.id) ?? UUID(),
                    durationMinutes: durationMinutes,
                    sourceScope: dragScope
                  )
                },
                onEnd: { dragCoordinator.endDrag(committed: $0) },
                preview: { size in
                  CalendarTimeBlockPreview(
                    title: habit.record.name,
                    timeMinutes: "\(time.formatted(date: .omitted, time: .shortened)) · \(durationMinutes)m",
                    accent: Kind.tasks.tint,
                    measured: size)
                }
              )
            }
          }

          // Provisional time block preview while hovering a dragged task/event
          if case .timeBlockPreview(let previewDay, let start, let durationMinutes, let hasConflict) =
            timePreview,
            cal.isDate(previewDay, inSameDayAs: day)
          {
            let topY = max(0, yForDate(start))
            let blockHeight = max(26, CGFloat(durationMinutes) / 60.0 * hourHeight)
            let end = start.addingTimeInterval(TimeInterval(durationMinutes * 60))
            let tint: Color = hasConflict ? HaruColors.statusWaiting : Kind.tasks.tint

            HStack(alignment: .top, spacing: 6) {
              RoundedRectangle(cornerRadius: 1.5)
                .fill(tint)
                .frame(width: 3)
              VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                  Image(systemName: "circle")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(tint)
                  Text(activeDraggedTask?.name ?? "Time block")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                }
                Text(
                  "\(start.formatted(date: .omitted, time: .shortened)) – \(end.formatted(date: .omitted, time: .shortened))"
                    + (hasConflict ? " · Conflict" : "")
                )
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundStyle(hasConflict ? HaruColors.statusWaiting : tint)
              }
              Spacer(minLength: 2)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: blockHeight, maxHeight: blockHeight, alignment: .topLeading)
            .background(tint.opacity(0.15), in: .rect(cornerRadius: 6))
            .overlay(
              RoundedRectangle(cornerRadius: 6)
                .stroke(tint.opacity(0.75), style: StrokeStyle(lineWidth: 1.2, dash: [4, 2]))
            )
            .padding(.leading, 42)
            .padding(.trailing, 4)
            .offset(y: topY)
            .allowsHitTesting(false)
          }
        }
        .frame(height: gridHeight)
        .contentShape(Rectangle())
        .onDrop(
          of: [.plainText, .utf8PlainText, .text, .url],
          delegate: SpatialStringDropDelegate(
            onEntered: { loc in
              let start = dateForY(loc.y)
              let end = start.addingTimeInterval(TimeInterval(previewMinutes * 60))
              let movingID = dragCoordinator.activeEventPayload
              let conflict = timedEvents.contains {
                $0.identifier != movingID && $0.start < end && $0.end > start
              }
              dragCoordinator.updateProposal(
                .timeBlockPreview(day: day, start: start, durationMinutes: previewMinutes, hasConflict: conflict),
                from: dragScope
              )
            },
            onUpdated: { loc in
              let start = dateForY(loc.y)
              let end = start.addingTimeInterval(TimeInterval(previewMinutes * 60))
              let movingID = dragCoordinator.activeEventPayload
              let conflict = timedEvents.contains {
                $0.identifier != movingID && $0.start < end && $0.end > start
              }
              dragCoordinator.updateProposal(
                .timeBlockPreview(day: day, start: start, durationMinutes: previewMinutes, hasConflict: conflict),
                from: dragScope
              )
              return .move
            },
            onExited: {
              dragCoordinator.clearProposalIfMatching(from: dragScope) { proposal in
                if case .timeBlockPreview(let d, _, _, _) = proposal {
                  return cal.isDate(d, inSameDayAs: day)
                }
                return false
              }
            },
            onPerform: { values, loc in
              let start = dateForY(loc.y)
              let local = dragCoordinator.localPayload != nil
              if local { dragCoordinator.beginSettlement() }
              let ok: Bool
              if let result = w.dropHabit(values, on: start, timed: true) {
                ok = result
              } else if let eventID = dragCoordinator.activeEventPayload {
                ok = calendar.moveEvent(identifier: eventID, to: start)
              } else {
                let dropped = w.droppedTasks(from: values)
                if dropped.isEmpty {
                  ok = false
                } else {
                  var cursor = start
                  var anySucceeded = false
                  for task in dropped {
                    let minutes = max(15, task.duration ?? 30)
                    if calendar.createTimeBlock(for: task, start: cursor, minutes: minutes) {
                      anySucceeded = true
                      cursor = cursor.addingTimeInterval(TimeInterval(minutes * 60))
                    }
                  }
                  ok = anySucceeded
                }
              }
              if !local {
                dragCoordinator.endDrag(committed: ok)
              }
              return ok
            }
          )
        )
      }
    }

    private func dayTaskRow(_ task: Todo, on day: Date, selectedID: UUID?) -> some View {
      let isCurrentTask = task.id == selectedID
      let isDueOnDay = task.date.map { Calendar.current.isDate($0, inSameDayAs: day) } == true
      let suppressed = dragCoordinator.isSourceSuppressed(task.id, in: dragScope)

      return HStack(spacing: 8) {
        TaskStateControl(w: w, row: task, size: 13, hitTarget: 20)
        AgendaTitle(name: task.name, current: isCurrentTask, due: isDueOnDay) { w.jump(task) }
          .haruTooltip(task.name)
        Spacer(minLength: 4)
        if calendar.connected {
          TaskRowSymbol(name: "calendar.badge.plus", label: String(localized: "Block time"), size: 11,
            tint: isCurrentTask ? Kind.tasks.tint : HaruColors.secondaryTone(opacity: 0.6)) {
              calendar.prepare(task, day: day)
            }
            .haruTooltip(String(localized: "Block time"))
        }
      }
      .padding(.vertical, 4)
      .padding(.horizontal, 6)
      .background {
        if isCurrentTask {
          RoundedRectangle(cornerRadius: 6)
            .fill(Kind.tasks.tint.opacity(0.11))
            .stroke(Kind.tasks.tint.opacity(0.45), lineWidth: 1)
        }
      }
      .contentShape(Rectangle())
      .sourceDragSource(
        payload: { task.referenceText },
        onBegin: { size in
          dragCoordinator.beginTaskDrag(ids: [task.id], itemHeight: size.height,
            itemWidth: size.width, sourceKind: .other, sourceScope: dragScope)
        },
        onEnd: { dragCoordinator.endDrag(committed: $0) },
        preview: { size in
          CalendarAgendaTaskPreview(
            name: task.name,
            current: isCurrentTask,
            due: isDueOnDay,
            showsBlockButton: calendar.connected,
            measured: size)
        }
      )
      .frame(height: suppressed ? 0 : nil)
      .clipped()
      .opacity(suppressed ? 0 : 1)
    }
  }

  private struct CalendarChanges: View {
    @ObservedObject var w: TaskList
    @ObservedObject var calendar: AppleCalendar
    var body: some View {
      let changes = calendar.reviews.filter { $0.decision.status != "current" }
      VStack(alignment: .leading, spacing: 10) {
        if !changes.isEmpty {
          Text("Review changes").font(.subheadline.weight(.semibold))
          ForEach(changes) { review in
            CalendarChange(w: w, calendar: calendar, review: review)
            Divider()
          }
        }
        DisclosureGroup("Tracked blocks (\(calendar.reviews.count))") {
          ForEach(calendar.reviews) { review in
            HStack {
              Text(w.item(review.link.id)?.name ?? "Unavailable task").lineLimit(2)
              Spacer()
              HaruButton("Unlink") { calendar.unlink(review) }
            }
            if let fields = review.event { Text(fields.start.formatted()).font(.caption) }
          }
          Text("Unlinking stops tracking edits and keeps both items.").font(.caption)
        }
        .font(.caption)
      }
      .padding(10)
      .background(HaruColors.statusWaiting.opacity(0.07), in: .rect(cornerRadius: 8))
    }
  }

  private struct CalendarChange: View {
    @ObservedObject var w: TaskList
    @ObservedObject var calendar: AppleCalendar
    let review: AppleCalendar.Review
    private func summary(_ fields: TaskAccess.CalendarFields) -> String {
      "\(fields.title) · \(fields.start.formatted()) · \(fields.minutes) min"
    }
    var body: some View {
      VStack(alignment: .leading, spacing: 6) {
        Text(w.item(review.link.id)?.name ?? "Unavailable task").font(.subheadline.bold())
        if let row = w.item(review.link.id), let fields = review.event,
          review.decision.status != "inactive"
        {
          if review.decision.status == "conflict" {
            Label(
              "Both changed. Choose which version to keep.", systemImage: "exclamationmark.triangle"
            )
          }
          if let proposed = review.decision.proposed, review.writable,
            review.decision.status != "event"
          {
            Text("From Tasks · " + summary(proposed))
            HaruButton("Update calendar event") {
              calendar.resolve(review, task: row, useCalendar: false) { _ in nil }
            }.disabled(w.hasDrafts)
          }
          if review.decision.status != "task" {
            Text("From Calendar · " + summary(fields))
            HaruButton("Use event title, time and duration") {
              calendar.resolve(review, task: row, useCalendar: true) { event in
                guard w.change([row], "importBlock", .block(event)) else { return nil }
                return w.item(row.id)
              }
            }.disabled(w.hasDrafts)
          } else if !review.writable || review.decision.proposed == nil {
            Text("This block can’t be updated. Unlink it to keep the event unchanged.")
          }
        } else {
          Text(
            review.decision.status == "inactive"
              ? "Task closed or occurrence ended. The event is unchanged."
              : "Event removed, unavailable or no longer a supported time block. The task is unchanged."
          )
          HaruButton("Unlink block") { calendar.unlink(review) }
        }
      }.font(.callout)
    }
  }

  private struct BlockLength: View {
    @ObservedObject var calendar: AppleCalendar
    let event: AppleCalendar.Appointment
    let task: Todo
    @CalendarPanelState private var proposed: Int?
    var minutes: Int { Int(event.end.timeIntervalSince(event.start) / 60) }
    var body: some View {
      VStack(alignment: .leading, spacing: 4) {
        HStack {
          HaruNumberField(
            title: "Duration", value: Double(proposed ?? minutes), range: 1...1440,
            step: 5, unit: "min", showSteppers: true
          ) { proposed = Int($0) }
          if let proposed {
            HaruButton("Apply") {
              calendar.resize(event, task: task, minutes: proposed)
              self.proposed = nil
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            HaruButton("Cancel") { self.proposed = nil }
              .buttonStyle(.bordered)
              .controlSize(.small)
          }
        }
      }
      .padding(.top, 2)
    }
  }

  private struct BlockEditor: View {
    @ObservedObject var calendar: AppleCalendar
    let draft: AppleCalendar.Draft
    var body: some View {
      NavigationStack {
        if let binding = Binding($calendar.draft) {
          Form {
            Text(draft.task.name)
              .font(.headline)
              .lineLimit(1)
              .truncationMode(.tail)
            HaruPropertyRow(label: "Calendar", labelWidth: 84) {
              HaruSelect(
                label: "Calendar",
                selection: binding.destination.wrappedValue,
                options: calendar.calendars.map { item in
                  HaruSelectionOption(
                    id: item.calendarIdentifier,
                    title: item.title,
                    subtitle: item.source.title,
                    systemImage: "calendar"
                  )
                },
                variant: .subtle,
                scale: .compact,
                searchable: calendar.calendars.count > 6,
                popoverID: "calendar-event-destination",
                expand: true
              ) { binding.destination.wrappedValue = $0 }
            }
            HaruPropertyRow(label: "Start", labelWidth: 84) {
              HaruDatePicker(
                label: "Start",
                date: binding.start.wrappedValue,
                includeTime: true,
                variant: .subtle,
                scale: .compact,
                popoverID: "calendar-event-start"
              ) { binding.start.wrappedValue = $0 }
            }
            HaruNumberField(
              title: "Duration", value: Double(binding.minutes.wrappedValue),
              range: 1...1440, unit: "min", showSteppers: true
            ) { binding.minutes.wrappedValue = Int($0) }
            Text(
              "The event shares the task title and link. Review later edits here before applying them to either app."
            ).font(.caption).foregroundStyle(.secondary)
            if let error = calendar.error { Text(error).foregroundStyle(HaruColors.validationError) }
          }.formStyle(.grouped)
            .toolbar {
              ToolbarItem(placement: .cancellationAction) {
                HaruButton("Cancel") {
                  calendar.draft = nil
                  calendar.error = nil
                }
              }
              ToolbarItem(placement: .confirmationAction) {
                HaruButton("Add event") { calendar.save(binding.wrappedValue) }
              }
            }
        }
      }
      #if os(macOS)
        .frame(minWidth: 420, minHeight: 390)
      #endif
    }
  }
#endif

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
        guard let date = task.taskDate else { continue }
        var day = max(first, calendar.startOfDay(for: date.start))
        var previousMonth: Date?
        while day < end && day <= date.last {
          if year, let month = calendar.dateInterval(of: .month, for: day)?.start, month != previousMonth {
            monthCounts[month, default: 0] += 1
            previousMonth = month
          }
          self.tasks[day, default: []].append(task)
          guard let next = calendar.dateInterval(of: .day, for: day)?.end, next > day else { break }
          day = next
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
    static let hourHeight: CGFloat = 52
    @ObservedObject var w: TaskList
    @ObservedObject var calendar: AppleCalendar
    var embedded = false
    var accessory = false
    var body: some View {
      let tasks = accessory ? w.items.filter { !$0.trashed && $0.canceled == nil && $0.completed == nil } : (embedded || w.hasActiveFilter ? w.matchingRows : w.items)
      let ids = !accessory && (embedded || w.hasActiveFilter) ? Set(tasks.map(\.id)) : nil
      let events = calendar.events.filter { event in
        guard let ids, let task = event.task else { return true }
        return ids.contains(task)
      }
      CalendarPanelContent(w: w, calendar: calendar, embedded: embedded, accessory: accessory, tasks: tasks,
        index: CalendarDayIndex(tasks: tasks, events: events, days: calendar.days, year: calendar.span == .year))
    }
  }

  private struct CalendarPanelContent: View {
    private typealias Metrics = HaruMetrics.AccessorySidebar
    @ObservedObject var w: TaskList
    @ObservedObject var calendar: AppleCalendar
    @Environment(\.taskInspectorInset) private var inspectorInset
    let embedded: Bool
    let accessory: Bool
    let tasks: [Todo]
    let index: CalendarDayIndex
    @CalendarPanelState private var allDayHeight: CGFloat = 28
    @CalendarPanelState private var wide = false
    @CalendarPanelState private var taskBlocksOnly = false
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
      DropPresentationID(paneID: ObjectIdentifier(w), surface: accessory ? "sidebar-schedule" : "calendar")
    }
    @CalendarPanelState private var timePreview: DropProposal = .none
    @CalendarPanelState private var taskResize: (id: UUID, date: TaskDate)?
    @CalendarPanelState private var timedTaskIDs: [UUID] = []
    @CalendarPanelState private var liftedIDs = Set<UUID>()
    @CalendarPanelState private var trayOrder: [UUID] = []
    @CalendarPanelState private var returning: [Todo] = []
    @CalendarPanelState private var hourColumns = HourColumns.History()
    @CalendarPanelState private var movingEvent: String?
    @CalendarPanelState private var movingHabit: UUID?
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
      if accessory { return calendar.date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()) }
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
      let base = w.visible.filter { row in
        row.scheduledStart == nil && row.completed == nil && row.canceled == nil && !row.trashed
      }
      let hovering = unscheduledDropTargeted
        ? timedTaskIDs.compactMap { w.item($0) }.filter { $0.scheduledStart != nil } : []
      let pinned = trayOrder.compactMap { id in base.first { $0.id == id } }
      // The drag session can end a frame before the write reloads the model.
      var seen = Set(scheduling?.rows.map(\.id) ?? [])
      return (hovering + returning + pinned + base).filter { seen.insert($0.id).inserted }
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
      return cal.dateInterval(of: .day, for: day).map { task.taskDate?.intersects($0) == true } ?? false
    }

    private func isSelectedTaskMonth(_ monthStart: Date) -> Bool {
      guard let task = selectedTask else { return false }
      let cal = Calendar.current
      return cal.dateInterval(of: .month, for: monthStart).map { task.taskDate?.intersects($0) == true } ?? false
    }

    /// Returns the selected task's primary scheduled date if it lies outside the currently visible range.
    private var selectedTaskOutOfRangeDate: Date? {
      guard let task = selectedTask else { return nil }
      let dates = [task.scheduledStart, task.date].compactMap { $0 }
      guard let primary = dates.first else { return nil }
      guard let interval = calendar.interval else { return nil }
      if task.taskDate?.intersects(interval) == true { return nil }
      return primary
    }

    private func availableSlot(for task: Todo) -> TaskDate? {
      let cal = Calendar.current
      guard let day = cal.dateInterval(of: .day, for: calendar.date),
        let morning = cal.date(bySettingHour: 9, minute: 0, second: 0, of: day.start)
      else { return nil }
      let snap = Double(DragDropTuning.calendarSnapMinutes) * 60
      let next = Date(timeIntervalSinceReferenceDate: ceil(Date.now.timeIntervalSinceReferenceDate / snap) * snap)
      let start = max(morning, next)
      guard start < day.end else { return nil }
      var busy = w.items.compactMap { row -> DateInterval? in
        guard !row.trashed, row.canceled == nil, row.completed == nil,
          let date = row.taskDate, date.kind == .timeRange, date.intersects(day) else { return nil }
        return DateInterval(start: date.start, end: date.due)
      }
      for event in calendar.events where event.end > event.start {
        busy.append(DateInterval(start: event.start, end: event.end))
      }
      return TaskDate.firstSlot(in: DateInterval(start: start, end: day.end),
        busy: busy, minutes: task.estimate ?? 30)
    }

    @ViewBuilder
    private var contextualScheduleStrip: some View {
      if let task = selectedTask, !task.trashed {
        let cal = Calendar.current
        let plannedOnViewed = task.scheduledStart.map { cal.isDate($0, inSameDayAs: calendar.date) } == true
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
            if let date = task.taskDate {
              Text(date.label).font(.caption).foregroundStyle(date.overdue() ? HaruColors.statusOverdue : .secondary)
            } else {
              Text("Unscheduled")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 4)
            if task.taskDate == nil, task.completed == nil, task.canceled == nil,
              let slot = availableSlot(for: task) {
              HaruButton("Book \(slot.start.formatted(date: .omitted, time: .shortened))") {
                w.change([task], "schedule", .taskDate(slot))
              }
              .buttonStyle(.plain).font(.caption)
              .haruTooltip(slot.label)
            }
            if !plannedOnViewed && task.completed == nil && task.canceled == nil {
              HaruButton("Due \(calendar.date.formatted(.dateTime.month(.abbreviated).day()))") {
                _ = w.change([task], "schedule", .taskDate(task.taskDate?.onDay(calendar.date) ?? TaskDate(calendar.date)))
              }
              .buttonStyle(.plain)
              .font(.system(size: 11, weight: .medium))
              .foregroundStyle(Kind.tasks.tint)
            }
            if calendar.connected && task.completed == nil && task.canceled == nil {
              Button {
                calendar.prepare(task, day: task.scheduledStart ?? calendar.date)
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
            && $0.collectionID == project.id && ($0.scheduledStart != nil || $0.date != nil)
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
      Group {
        if accessory {
          Button { showingDatePicker.toggle() } label: {
            Text(headerDateLabel).font(.callout.weight(.semibold)).lineLimit(1)
              .minimumScaleFactor(0.85).frame(height: Metrics.controlSize)
              .contentShape(Rectangle())
          }.buttonStyle(.plain)
        } else {
          NativeChoice(label: "Jump to date", title: headerDateLabel, action: { showingDatePicker.toggle() })
        }
      }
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
      .environment(\.nativeInspectorControls, true)
      .haruTooltip(String(localized: "Calendar scale"))
    }

    private var dateArrows: some View {
      HStack(spacing: 2) {
        NativeChoice(label: "Previous", title: "", symbol: "chevron.left", action: { shift(-1) })
          .haruTooltip(String(localized: "Previous"))
        NativeChoice(label: "Next", title: "", symbol: "chevron.right", action: { shift(1) })
          .haruTooltip(String(localized: "Next"))
      }
    }

    private func accessoryArrow(_ offset: Int, label: LocalizedStringResource, symbol: String) -> some View {
      Button { shift(offset) } label: {
        Image(systemName: symbol).font(.system(size: 12, weight: .medium))
          .frame(width: Metrics.controlSize, height: Metrics.controlSize)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(String(localized: label))
      .haruTooltip(String(localized: label))
    }

    @ViewBuilder private var todayButton: some View {
      if accessory {
        let current = Calendar.current.isDateInToday(calendar.date)
        Button {
          withAnimation(reduceMotion ? nil : .snappy(duration: 0.16)) { calendar.date = Date() }
        } label: {
          Text("Today").font(.system(size: 12, weight: .medium)).lineLimit(1)
            .padding(.horizontal, 10)
            .frame(height: Metrics.controlSize)
            .background(HaruColors.primaryTone(opacity: current ? 0.04 : 0.07), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain).fixedSize().disabled(current)
        #if HARU_BENCH
        .sidebarFrame("today")
        #endif
      } else if !isViewingToday {
        NativeChoice(label: "Today", title: "Today", action: {
          withAnimation(.snappy(duration: 0.16)) { calendar.date = Date() }
        }).background(Kind.tasks.tint.opacity(0.11), in: Capsule())
      }
    }

    private var filterButton: some View {
      NativeChoice(label: "Calendar filter & sources", title: "",
        symbol: taskBlocksOnly ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle",
        tint: (taskBlocksOnly || showingFilterPopover) ? Kind.tasks.tint : .secondary,
        action: { showingFilterPopover.toggle() })
      .haruTooltip(String(localized: "Calendar filter & sources"))
      .haruAnchoredPopover(
        id: "calendar-panel-filter",
        isPresented: $showingFilterPopover
      ) {
        VStack(alignment: .leading, spacing: 10) {
          if calendar.connected {
            NativePanel("Only show task blocks", isOn: $taskBlocksOnly)
            Divider().overlay(HaruColors.borderSubtle)

            VStack(alignment: .leading, spacing: 4) {
              Text("Apple Calendar")
                .font(HaruTypography.sectionCaption)
                .foregroundStyle(HaruColors.textTertiary)
              Label("Connected", systemImage: "checkmark.circle.fill")
                .font(HaruTypography.supporting)
                .foregroundStyle(Kind.tasks.tint)
                .padding(.vertical, 2)
              NativeChoice(label: "Refresh events", title: "Refresh events", symbol: "arrow.clockwise",
                expand: true, action: { calendar.refresh(); showingFilterPopover = false })
              NativeChoice(label: "Disconnect Apple Calendar", title: "Disconnect Apple Calendar",
                symbol: "xmark.circle", tint: .red, expand: true, wraps: true,
                action: { calendar.disconnect(); showingFilterPopover = false })
            }
          } else {
            NativeChoice(label: "Connect Apple Calendar…", title: "Connect Apple Calendar…",
              symbol: "calendar.badge.plus", expand: true, wraps: true, action: {
                showingFilterPopover = false
                Task { await calendar.connect() }
              })
            .haruTooltip(String(localized: "Connect Apple Calendar…"))
          }
        }
        .padding(12)
        .frame(width: 224)
      }
    }

    var body: some View {
      VStack(alignment: .leading, spacing: accessory ? Metrics.sectionSpacing : 10) {
        if !embedded {
          HStack {
            Text("Calendar").font(.title3.bold())
            Spacer()
          }
        }

        if accessory {
          HStack(spacing: Metrics.rowSpacing) {
            dateButton
            Spacer(minLength: 0)
            todayButton
            HStack(spacing: 0) {
              accessoryArrow(-1, label: "Previous", symbol: "chevron.backward")
              accessoryArrow(1, label: "Next", symbol: "chevron.forward")
            }
          }.frame(height: Metrics.headerHeight)
          #if HARU_BENCH
          .sidebarFrame("schedule")
          #endif
          weekStrip
        } else {
        calendarControls
          .padding(.trailing, embedded ? 12 : 0)

        }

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
            NativeChoice(label: "Dismiss", title: "", symbol: "xmark", action: { calendar.error = nil })
            .haruTooltip(String(localized: "Dismiss"))
          }
          .padding(8)
          .background(HaruColors.statusWaiting.opacity(0.09), in: .rect(cornerRadius: 8))
          .padding(.trailing, inspectorInset + (embedded ? 12 : 0))
        }

        if !embedded { contextualScheduleStrip }

        if accessory {
          let day = Calendar.current.startOfDay(for: calendar.date)
          dayTimelineView(day, events: dayEvents(on: day), tasks: planned(day),
            habits: w.habitRows(on: day, agenda: true))
            // Both the all-day strip and hourly grid must be descendants of
            // the same receiver so a drag can cross between them.
            .calendarDragSurface()
        } else {
          calendarViewport
        }
      }
      .padding(.leading, accessory ? Metrics.horizontalPadding : 12)
      .padding(.trailing, accessory ? Metrics.horizontalPadding : (embedded ? 0 : 12))
      .onGeometryChange(for: Bool.self) { $0.size.width - inspectorInset >= 540 } action: { wide = $0 }
      .padding(.top, accessory ? Metrics.contentTopPadding : (embedded ? 8 : 12))
      .padding(.bottom, 8)
      // Week cells own their hover state. Matrix and list proposals must
      // not rebuild the calendar while a task crosses between views.
      // @Published emits before assignment. Revision fires after both the
      // scoped proposal and its payload have settled, including cancellation.
      .onReceive(dragCoordinator.$stateRevision) { _ in
        // Other panes still need the payload for hover and release. Only
        // the source pane should collapse rows before a destination is hit.
        liftedIDs = dragCoordinator.suppressedSourceTaskIDs(in: dragScope)
        timedTaskIDs = dragCoordinator.activeTaskIDs
        movingEvent = dragCoordinator.activeEventPayload
        movingHabit = dragCoordinator.activeHabitID
        let next = dragCoordinator.proposal(for: dragScope)
        if case .timeBlockPreview = next { timePreview = next }
        else { timePreview = .none }
      }
      .onAppear {
        #if os(macOS)
        if !accessory, let raw: String = w.views.read("calendar.span"), let span = AppleCalendar.Span(rawValue: raw) {
          calendar.span = span
        }
        #endif
        try? calendar.connectAuthorized()
      }
      .onChange(of: calendar.span) {
        #if os(macOS)
        if !accessory { w.views.write(calendar.span.rawValue, to: "calendar.span", afterUpdate: true) }
        #endif
      }
      .onDisappear { calendar.suspend() }
      .onChange(of: w.items) { if calendar.connected { calendar.reviewLinks() } }
      .onChange(of: phase) { if phase == .active { calendar.refresh() } }
      .sheet(item: $calendar.draft) { draft in BlockEditor(calendar: calendar, draft: draft).haruTooltipHost() }
    }

    private var calendarViewport: some View {
      TaskViewport {
        VStack(alignment: .leading, spacing: 12) {
          if !pendingReviews.isEmpty {
            CalendarChanges(w: w, calendar: calendar)
          }

          switch calendar.span {
          case .day:
            dayView(Calendar.current.startOfDay(for: calendar.date), showDayHeading: true)
          case .week:
            #if os(macOS)
              if wide {
                weekRanges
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

          #if os(iOS)
          // Collapsible Unscheduled tasks section with count (also a drop target to unschedule)
          let unscheduled = unscheduledTasks
          Divider().opacity(0.4)
          unscheduledSection(unscheduled)
          #endif
        }
        .padding(.bottom, 12)
        .padding(.trailing, inspectorInset + (embedded ? 12 : 0))
      }
      .calendarDragSurface()
    }

    private var weekStrip: some View {
      let cal = Calendar.current
      let first = cal.dateInterval(of: .weekOfYear, for: calendar.date)?.start ?? calendar.date
      return HStack(spacing: 0) {
        ForEach(0..<7, id: \.self) { index in
          let day = cal.date(byAdding: .day, value: index, to: first) ?? first
          let selected = cal.isDate(day, inSameDayAs: calendar.date)
          let today = cal.isDateInToday(day)
          Button { calendar.date = day } label: {
            VStack(spacing: Metrics.rowSpacing) {
              Text(day, format: .dateTime.weekday(.narrow)).font(.caption).foregroundStyle(.secondary)
              Text(day, format: .dateTime.day()).font(.callout.monospacedDigit())
                .frame(width: 25, height: 25)
                .background(Kind.tasks.tint.opacity(selected ? 0.16 : 0), in: Circle())
                .overlay { if today { Circle().strokeBorder(Kind.tasks.tint, lineWidth: 1.5) } }
            }.frame(maxWidth: .infinity)
          }.buttonStyle(.plain).accessibilityLabel(day.formatted(date: .complete, time: .omitted))
            .accessibilityValue(today ? Text("Today") : Text(""))
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
      }
    }

    #if os(iOS)
    private func unscheduledSection(_ tasks: [Todo]) -> some View {
      VStack(alignment: .leading, spacing: 6) {
        NativeChoice(label: "Unscheduled tasks", title: "Unscheduled tasks · \(tasks.count)",
          symbol: unscheduledExpanded ? "chevron.down" : "chevron.right",
          tint: unscheduledDropTargeted ? Kind.tasks.tint : .secondary, expand: true, action: {
            withAnimation(.snappy(duration: 0.16)) { unscheduledExpanded.toggle() }
          })
        .haruTooltip(unscheduledExpanded ? "Hide unscheduled tasks" : "Show unscheduled tasks")

        if unscheduledExpanded {
          if tasks.isEmpty && !unscheduledDropTargeted {
            Text("Drop a scheduled task here to unschedule it")
              .font(.system(size: 11.5))
              .foregroundStyle(.tertiary)
              .padding(.horizontal, 4)
              .padding(.vertical, 2)
          } else {
            VStack(alignment: .leading, spacing: 0) {
              ForEach(tasks) { row in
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
                  CalendarLine(style: .tray, name: row.name,
                    block: calendar.connected ? { calendar.prepare(row, day: calendar.date) } : nil)
                  .background(HaruColors.primaryTone(opacity: 0.035), in: .rect(cornerRadius: 6))
                  .contentShape(Rectangle())
                }
                .calendarLanding(unscheduledDropTargeted && timedTaskIDs.contains(row.id), id: row.id, moving: liftedIDs.contains(row.id), spacing: 3)
              }
            }
            .coordinateSpace(name: "calendarRows")
          }
        }
      }
      .padding(6)
      // Keep the tray reachable at the original pointer position as the
      // last agenda row collapses. The scroll viewport still clips hits.
      .calendarStringDrop(bottomInset: 44) { values, _ in
        let dropped = w.droppedTasks(from: values, expandSelection: dragCoordinator.localPayload != nil)
        let scheduled = dropped.filter { $0.scheduledStart != nil }
        guard !scheduled.isEmpty else { return false }
        var spec = TaskMoveSpec()
        spec.schedule = .clear
        let ids = scheduled.map(\.id)
        let ok = w.commitTaskDrop(scheduled, spec: spec, actionLabel: "schedule") { success in
          if success { trayOrder = ids + trayOrder.filter { !ids.contains($0) } }
          returning.removeAll { ids.contains($0.id) }
        }
        if ok { returning.append(contentsOf: scheduled) }
        return ok
      } isTargeted: { targeted in
        unscheduledDropTargeted = targeted
      }
    }

    #endif
    private var yearOverviewGrid: some View {
      let cal = Calendar.current
      return TaskCalendarGrid(dates: calendar.months, columns: 3, columnSpacing: 6, rowSpacing: 8) { monthStart in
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

    var calendarGrid: some View {
      let cal = Calendar.current
      let leading =
        (cal.component(.weekday, from: calendar.interval?.start ?? calendar.date) - cal.firstWeekday
          + 7) % 7
      return TaskCalendarGrid(dates: calendar.days, columns: 7, columnSpacing: 2, rowSpacing: 3,
        leading: leading, weekday: { index in
          AnyView(
            Text(cal.veryShortStandaloneWeekdaySymbols[(index + cal.firstWeekday - 1) % 7])
              .font(.system(size: 10.5, weight: .medium))
              .foregroundStyle(.tertiary)
          )
        }) { day in
        let selected = cal.isDate(day, inSameDayAs: calendar.date)
        let isToday = cal.isDateInToday(day)
        let matchesTask = isSelectedTaskDay(day)
        let busy = !planned(day).isEmpty || index.events[day] != nil
        let isTargeted = targetedDay.map { cal.isDate($0, inSameDayAs: day) } == true
        let title = day.formatted(date: .complete, time: .omitted)
        let item = CalendarButtons.Item(title: day.formatted(.dateTime.day()), label: title,
          value: busy ? "Has events" : "No events", selected: selected, current: isToday,
          focused: isTargeted || (matchesTask && !selected), interior: isTargeted || matchesTask,
          dots: busy || matchesTask ? 1 : 0, action: { calendar.date = day })
        CalendarButtons(columns: 1, height: touchSize, gap: 0, items: [item])
          .frame(maxWidth: .infinity, minHeight: touchSize, maxHeight: touchSize)
          .haruTooltip(title)
          .background { if isTargeted { Landing() } }
          .calendarStringDrop { values, _ in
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

    func shift(_ n: Int) {
      if let next = Calendar.current.date(
        byAdding: calendar.span.component, value: n, to: calendar.date)
      {
        calendar.date = next
      }
    }

    private func planned(_ day: Date, targeted: Bool? = nil) -> [Todo] {
      var rows = index.tasks[day] ?? []
      // Keep the vacated slot closed until the new index takes over.
      rows.removeAll { row in
        returning.contains { $0.id == row.id } ||
          (scheduling?.day != day && scheduling?.rows.contains { $0.id == row.id } == true)
      }
      let additions: [Todo]
      if let scheduling, scheduling.day == day {
        additions = scheduling.rows
      } else if targeted ?? (day == targetedDay), !dragCoordinator.activeTaskIDs.isEmpty {
        additions = dragCoordinator.activeTaskIDs.compactMap { w.item($0) }
      } else { return rows }
      let existing = Set(rows.map(\.id))
      // Match CalendarDayIndex while the schedule write is pending.
      let wanted = existing.union(additions.map(\.id))
      return tasks.filter { wanted.contains($0.id) }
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
      let dropped = w.droppedTasks(from: values, expandSelection: dragCoordinator.localPayload != nil)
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
            .calendarStringDrop { values, _ in drop(values) } isTargeted: { targeted = $0 }
        }
      }

      private var weekRanges: some View {
        let days = calendar.days
        let rows = days.flatMap { index.tasks[$0] ?? [] }
        var seen = Set<UUID>()
        let ranges = rows.filter { $0.taskDate?.kind == .dayRange && seen.insert($0.id).inserted }
        return VStack(spacing: 3) {
          ForEach(ranges) { task in
            let covered = days.indices.filter { i in index.tasks[days[i]]?.contains { $0.id == task.id } == true }
            if let first = covered.first, let last = covered.last {
              GeometryReader { proxy in
                let unit = proxy.size.width / CGFloat(days.count)
                dayTaskRow(task, on: days[first], selectedID: selectedTask?.id)
                  .frame(width: unit * CGFloat(last - first + 1), height: 28)
                  .background(Kind.tasks.tint.opacity(0.14), in: .rect(cornerRadius: 5))
                  .offset(x: unit * CGFloat(first))
              }.frame(height: 28)
            }
          }
        }
      }

      private var expandedSidebarWeekGrid: some View {
        let cal = Calendar.current
        return HStack(alignment: .top, spacing: 0) {
          ForEach(calendar.days, id: \.self) { day in
            WeekDropDay(drop: { scheduleDroppedTasks($0, on: day) }) { isTargeted in
              let isToday = cal.isDateInToday(day)
              let events = dayEvents(on: day)
              let tasks = planned(day, targeted: isTargeted).filter { $0.taskDate?.kind != .dayRange }
              LazyVStack(alignment: .leading, spacing: 0) {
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
                  NativeChoice(label: "Add task on \(day.formatted(date: .abbreviated, time: .omitted))",
                    title: "", symbol: "plus", action: { w.openCalendarComposer(date: day) })
                  .haruTooltip(String(localized: "Add task on \(day.formatted(date: .abbreviated, time: .omitted))"))
                }
                .padding(.bottom, 5)
                Divider().opacity(0.4).padding(.bottom, 5)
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
                  .padding(.bottom, 5)
                }
                ForEach(tasks) { task in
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
                    CalendarLine(style: .week, name: task.name,
                      status: ScheduleStatus(w: w, task: task).choice,
                      statusEnabled: !task.trashed && !Privacy.shared.locked,
                      hint: w.statePresentation(for: task).accessibilityHint, open: { w.jump(task) })
                    .background(HaruColors.primaryTone(opacity: 0.035), in: .rect(cornerRadius: 5))
                    .contentShape(Rectangle())
                  }
                  .haruContextMenu { Button("Due date") { w.present(.schedule, [task]) } }
                  .calendarLanding(isTargeted && dragCoordinator.activeTaskIDs.contains(task.id), id: task.id, moving: liftedIDs.contains(task.id), spacing: 5)
                }

                Spacer(minLength: 16)
              }
              .coordinateSpace(name: "calendarRows")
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
        return TaskCalendarGrid(dates: calendar.days, columns: 7, columnSpacing: 4, rowSpacing: 4,
          leading: leading, weekday: { index in
            AnyView(
              Text(cal.shortStandaloneWeekdaySymbols[(index + cal.firstWeekday - 1) % 7])
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 4)
            )
          }) { day in
          let isToday = cal.isDateInToday(day)
          let isSelected = cal.isDate(day, inSameDayAs: calendar.date)
          let isTargeted = targetedDay.map { cal.isDate($0, inSameDayAs: day) } == true
          let events = dayEvents(on: day)
          let tasks = planned(day)
          let totalCount = events.count + tasks.count
          let overflowCount = max(0, totalCount - 3)
          VStack(alignment: .leading, spacing: 0) {
            Text(day, format: .dateTime.day())
              .font(.system(size: 11.5, weight: isToday || isSelected ? .bold : .medium).monospacedDigit())
              .foregroundStyle(isToday ? Kind.tasks.tint : .primary)
              .padding(.bottom, 3)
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
              .padding(.bottom, 3)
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
                CalendarLine(style: .month, name: task.name)
              }
              .calendarLanding(isTargeted && dragCoordinator.activeTaskIDs.contains(task.id), id: task.id, moving: liftedIDs.contains(task.id), spacing: 3)
            }
            if overflowCount > 0 {
              Text("+\(overflowCount)")
                .font(.system(size: 9.5))
                .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
          }
          .coordinateSpace(name: "calendarRows")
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
          .calendarStringDrop { values, _ in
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
    #endif

    private func eventOptions(_ event: AppleCalendar.Appointment, task: Todo) -> [NativeChoice.Item] {
      var options = [NativeChoice.Item(title: String(localized: "Adjust duration…")) {
        resizingEventID = resizingEventID == event.id ? nil : event.id
      }]
      if !calendar.reviews.contains(where: { $0.id == event.identifier }) {
        options.append(.init(title: String(localized: "Track edits on this device")) {
          calendar.adopt(event, task: task)
        })
      }
      return options
    }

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
            if calendar.span == .day {
              NativeChoice(label: timelineMode ? "Compact agenda view" : "Hourly timeline view",
                title: "", symbol: timelineMode ? "list.bullet" : "clock",
                tint: timelineMode ? Kind.tasks.tint : .secondary, action: {
                  withAnimation(.snappy(duration: 0.16)) { timelineMode.toggle() }
                })
              .haruTooltip(timelineMode ? "Switch to compact agenda" : "Switch to hourly timeline")
              .accessibilityLabel(timelineMode ? "Compact agenda view" : "Hourly timeline view")
            }
            NativeChoice(label: "Add task on \(day.formatted(date: .abbreviated, time: .omitted))",
              title: "", symbol: "plus", action: { w.openCalendarComposer(date: day) })
            .haruTooltip(String(localized: "Add task on this day"))
            .accessibilityLabel("Add task on \(day.formatted(date: .abbreviated, time: .omitted))")
          }
        }

        if calendar.span == .day && timelineMode {
          HabitRows(w: w, rows: habits.filter { $0.plannedTime == nil }, agenda: true)
          dayTimelineView(day, events: events, tasks: tasks, habits: habits.filter { $0.plannedTime != nil })
        } else {
        HabitRows(w: w, rows: habits, agenda: true)
        // Compact agenda entries for Apple Calendar events (draggable to task list)
        ForEach(events) { event in
          let accent = eventColor(event)
          VStack(alignment: .leading, spacing: 4) {
            let linked = event.task.flatMap { w.item($0) }
            HStack(spacing: 4) {
              NativeAgendaEvent(event: event, accent: accent, open: linked.map { task in
                { w.receive(Kind.tasks.entityURL(task.id, canonical: true)) }
              })
              .haruTooltip(event.title)
              if let task = linked, !event.allDay {
                NativeChoice(label: String(localized: "Event options"), title: "", symbol: "ellipsis",
                  items: eventOptions(event, task: task))
                  .fixedSize()
                  .haruTooltip(String(localized: "Event options"))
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
            onBegin: { _ in
              dragCoordinator.beginEventDrag(payload: event.identifier)
            },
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
        LazyVStack(alignment: .leading, spacing: 0) {
          ForEach(tasks) { task in
            dayTaskRow(task, on: day, selectedID: selectedID)
              .calendarLanding(isTargeted && dragCoordinator.activeTaskIDs.contains(task.id), id: task.id, moving: liftedIDs.contains(task.id), spacing: 4)
          }

          if tasks.isEmpty && events.isEmpty && habits.isEmpty {
            Text("No events or scheduled tasks")
              .font(.system(size: 11.5))
              .foregroundStyle(.tertiary)
              .padding(.horizontal, 4)
              .padding(.vertical, 2)
          }
        }
        .coordinateSpace(name: "calendarRows")
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .calendarStringDrop { values, _ in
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

    private func resizeHandle(_ task: Todo, leading: Bool, hourHeight: CGFloat) -> some View {
      func adjusted(_ offset: CGFloat) -> TaskDate? {
        guard let original = task.taskDate, original.kind == .timeRange else { return nil }
        let step = Double(DragDropTuning.calendarSnapMinutes)
        let seconds = (Double(offset / hourHeight) * 60 / step).rounded() * step * 60
        let start = leading ? original.start.addingTimeInterval(seconds) : original.start
        let end = leading ? original.due : original.due.addingTimeInterval(seconds)
        return start < end ? TaskDate(start, end: end, timed: true) : nil
      }
      return Capsule().fill(Kind.tasks.tint.opacity(0.6)).frame(width: 24, height: 3)
        .frame(width: 44, height: 10).contentShape(Rectangle())
        .overlay {
          ScheduleTracking(mode: .vertical) { drag, ended in
            let next = adjusted(drag.dy)
            taskResize = ended ? nil : next.map { (task.id, $0) }
            if ended, !drag.cancelled, let next, next != task.taskDate {
              w.change([task], "schedule", .taskDate(next))
            }
          }
        }
    }

    /// Proportional hourly timeline for direct timeboxing, 15-minute snapping, conflict indication,
    /// and edge-drag resizing.
    private func dayTimelineView(
      _ day: Date,
      events: [AppleCalendar.Appointment],
      tasks: [Todo], habits: [HabitProgress]
    ) -> some View {
      let cal = Calendar.current
      let startHour = 0, endHour = 24
      let hourHeight = CalendarPanel.hourHeight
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

      let dayStart = cal.startOfDay(for: day)
      let dayEnd = cal.dateInterval(of: .day, for: day)!.end
      func taskHeight(_ start: Date, _ end: Date) -> CGFloat {
        let top = yForDate(max(dayStart, start))
        let bottom = end >= dayEnd ? gridHeight : yForDate(end)
        return max(26, bottom - top)
      }
      let dragged = timedTaskIDs.compactMap { w.item($0) }
      // Position the existing rows from the proposal. Keep the model untouched until release.
      let snapStart: Date? = {
        guard case .timeBlockPreview(let target, let start, _, _) = timePreview,
          cal.isDate(target, inSameDayAs: day) else { return nil }
        return start
      }()
      let projected = snapStart.map { TaskDate.hourlyDrops(dragged, at: $0) } ?? []
      let datesByID = Dictionary(uniqueKeysWithValues: zip(dragged.map(\.id), projected))
      let timed = tasks.filter { $0.taskDate?.timed == true }
      let incoming = dragged.filter { row in
        guard let date = datesByID[row.id], date.start < dayEnd else { return false }
        return !timed.contains { $0.id == row.id }
      }
      let previewMinutes = dragCoordinator.activeEventDurationMinutes
        ?? (dragged.isEmpty ? 30 : dragged.reduce(0) { $0 + ($1.hourlyDrop(at: day).reservedMinutes ?? 0) })

      func updatePreview(_ loc: CGPoint) {
        // The first drag update may arrive before the source publishes a new layout.
        let minutes = dragCoordinator.activeEventDurationMinutes ?? previewMinutes
        let start = dateForY(loc.y)
        let end = start.addingTimeInterval(TimeInterval(minutes * 60))
        DragCard.shared.inHours = true
        let movingID = dragCoordinator.activeEventPayload
        let conflict = tasks.contains { row in
          guard !timedTaskIDs.contains(row.id), let date = row.taskDate, date.kind == .timeRange else { return false }
          return date.start < end && date.due > start
        } || timedEvents.contains {
          $0.identifier != movingID && $0.start < end && $0.end > start
        }
        dragCoordinator.updateProposal(
          .timeBlockPreview(day: day, start: start, durationMinutes: minutes, hasConflict: conflict),
          from: dragScope
        )
      }

      return VStack(alignment: .leading, spacing: accessory ? Metrics.rowSpacing : 6) {
        if accessory {
          HStack {
            Text("All-day").font(.callout).foregroundStyle(.secondary)
              .frame(maxWidth: .infinity, minHeight: Metrics.controlSize, alignment: .leading)
              .background(Kind.tasks.tint.opacity(targetedDay == day ? 0.12 : 0))
              .contentShape(Rectangle())
              .background { if targetedDay == day { Landing() } }
              .calendarStringDrop { values, _ in scheduleDroppedTasks(values, on: day) }
                isTargeted: { targetedDay = $0 ? day : nil }
            Button { w.openCalendarComposer(date: day) } label: {
              Label("Add task on this day", systemImage: "plus")
                .frame(width: Metrics.controlSize, height: Metrics.controlSize)
                .contentShape(Rectangle())
            }.labelStyle(.iconOnly).buttonStyle(.plain).haruTooltip("Add task on this day")
          }
        }
        let due = tasks.filter { $0.taskDate?.timed != true }
        if !allDayEvents.isEmpty || !due.isEmpty || (accessory && habits.contains { $0.plannedTime == nil }) {
          allDayContent {
            if accessory { HabitRows(w: w, rows: habits.filter { $0.plannedTime == nil }, agenda: true) }
            ForEach(allDayEvents) { event in
              let accent = eventColor(event)
              Text(event.title)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(accent.opacity(0.14), in: .rect(cornerRadius: 5))
                .overlay(alignment: .leading) {
                  if accessory { Capsule().fill(accent).frame(width: 3).padding(.vertical, 3) }
                }
            }
            if accessory {
              ForEach(due) { task in
                dayTaskRow(task, on: day, selectedID: selectedID)
                  // Preserve the grid origin while dragging from all-day to a time.
                  .opacity(liftedIDs.contains(task.id) ? 0 : 1)
                  .allowsHitTesting(!liftedIDs.contains(task.id))
                  .accessibilityHidden(liftedIDs.contains(task.id))
              }
            } else if !due.isEmpty {
              DueRows(tasks: due) { task in
                AnyView(dayTaskRow(task, on: day, selectedID: selectedID, dueOnly: true))
              }
            }
          }
          .padding(.bottom, accessory ? 0 : 4)
        }

        hourlyContent {
          HourColumns(history: hourColumns) {
            ScheduleDrawing.hours(startHour..<endHour, pitch: hourHeight)
              .frame(maxWidth: .infinity).frame(height: gridHeight).allowsHitTesting(false)

            // Existing timed events
            ForEach(timed + incoming) { task in
              let projectedDate = datesByID[task.id]
              if let date = projectedDate ?? (taskResize?.id == task.id ? taskResize?.date : task.taskDate) {
                let top = yForDate(max(date.start, dayStart))
                let height = taskHeight(date.start, date.due)
                dayTaskRow(task, on: day, selectedID: selectedID)
                  .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .topLeading)
                  .padding(.leading, accessory ? 8 : 0)
                  .background(Kind.tasks.tint.opacity(accessory && date.kind == .instant ? 0 : 0.12), in: RoundedRectangle(cornerRadius: 5))
                  .overlay(alignment: .leading) {
                    if date.kind == .instant {
                      Circle().fill(Kind.tasks.tint).frame(width: 6, height: 6)
                    } else if accessory {
                      Capsule().fill(Kind.tasks.tint).frame(width: 3).padding(.vertical, 4)
                    }
                  }
                  .overlay(alignment: .top) {
                    if date.kind == .timeRange && date.start >= dayStart {
                      resizeHandle(task, leading: true, hourHeight: hourHeight)
                    }
                  }
                  .overlay(alignment: .bottom) {
                    if date.kind == .timeRange && date.due <= dayEnd {
                      resizeHandle(task, leading: false, hourHeight: hourHeight)
                    }
                  }
                  .overlay(alignment: .trailing) {
                    if projectedDate != nil {
                      Text(date.start, style: .time).font(.caption.monospacedDigit()).padding(.trailing, 40)
                    }
                  }
                  .background { if projectedDate != nil { Landing() } }
                  .hourPosition(top, height, key: 0, id: "task:" + task.id.uuidString,
                    hidden: liftedIDs.contains(task.id) && snapStart == nil)
              }
            }
            ForEach(timedEvents) { event in
              let accent = eventColor(event)
              let proposed = movingEvent == event.identifier ? snapStart : nil
              let displayedStart = proposed ?? event.start
              let topY = max(0, yForDate(displayedStart))
              let baseMinutes = max(15, Int(event.end.timeIntervalSince(event.start) / 60))
              let displayMinutes = liveResizeMinutes[event.id] ?? baseMinutes
              let blockHeight = max(22, CGFloat(displayMinutes) / 60.0 * hourHeight)

              ZStack(alignment: .bottom) {
                let stamp = accessory
                  ? accessoryTimeRange(displayedStart, minutes: displayMinutes)
                  : "\(displayedStart.formatted(date: .omitted, time: .shortened)) · \(displayMinutes)m"
                ScheduleDrawing.event(event.title, detail: stamp, tint: accent, outlined: !accessory)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(event.title)
                .accessibilityValue(stamp)
                .contentShape(Rectangle())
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
                      timeMinutes: accessory ? stamp : "\(event.start.formatted(date: .omitted, time: .shortened)) · \(displayMinutes)m",
                      accent: accent,
                      measured: size)
                  }
                )

                // Direct-manipulation bottom edge resize handle for Haru task blocks
                if let taskID = event.task, let task = w.item(taskID) {
                  ScheduleTracking(mode: .vertical) { value, ended in
                    let delta = Int((value.dy / hourHeight) * 60)
                    let snap = DragDropTuning.calendarSnapMinutes
                    let minutes = max(15, ((baseMinutes + delta) / snap) * snap)
                    liveResizeMinutes[event.id] = ended ? nil : minutes
                    if ended, !value.cancelled, minutes != baseMinutes {
                      calendar.resize(event, task: task, minutes: minutes)
                    }
                  }
                  .frame(height: 8)
                }
              }
              .frame(height: blockHeight)
              .background { if proposed != nil { Landing() } }
              .hourPosition(topY, blockHeight, key: 1, id: "event:" + event.identifier)
            }

            ForEach(habits) { habit in
              if let originalTime = habit.plannedTime {
                // String record IDs need not parse as UUIDs. Two missing UUIDs never identify a drag.
                let habitPayload = "haru-habit|" + habit.record.id + "|" + HabitGoal.dayKey(day)
                let proposed = movingHabit != nil && dragCoordinator.localPayload == habitPayload ? snapStart : nil
                let time = proposed ?? originalTime
                let durationMinutes = max(15, habit.record.habit?.duration ?? 30)
                let height = max(30, CGFloat(durationMinutes) * hourHeight / 60)
                TimedHabitLine(w: w, progress: habit, time: time)
                  .frame(height: height)
                .background(Kind.tasks.tint.opacity(0.12), in: .rect(cornerRadius: 6))
                .sourceDragSource(
                  payload: { habitPayload },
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
                .background { if proposed != nil { Landing() } }
                .hourPosition(max(0, yForDate(time)), height, key: 2, id: habitPayload)
              }
            }

          }
          .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: snapStart)
          .frame(height: gridHeight)
          .contentShape(Rectangle())
          .calendarHourlyDrop(
            of: [.plainText, .utf8PlainText, .text, .url],
            delegate: SpatialStringDropDelegate(
              onEntered: updatePreview,
              onUpdated: { loc in
                updatePreview(loc)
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
                  let dropped = w.droppedTasks(from: values, expandSelection: dragCoordinator.localPayload != nil)
                  if dropped.isEmpty {
                    ok = false
                  } else {
                    let dates = TaskDate.hourlyDrops(dropped, at: start)
                    var changes = [String: TaskDate]()
                    for (task, date) in zip(dropped, dates) { changes[task.id.uuidString] = date }
                    ok = w.change(dropped, "schedule", .taskDates(changes), fromDrop: true)
                  }
                }
                dragCoordinator.clearProposalIfMatching(from: dragScope) { _ in true }
                timePreview = .none
                timedTaskIDs = []
                if !local { dragCoordinator.endDrag(committed: ok) }
                return ok
              }
            )
          )
        }
        .padding(.top, accessory ? Metrics.sectionSpacing - Metrics.rowSpacing : 0)
      }
    }

    private func accessoryTimeRange(_ start: Date, minutes: Int) -> String {
      let format = Date.VerbatimFormatStyle(
        format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
        timeZone: .current, calendar: .current)
      let end = start.addingTimeInterval(Double(minutes) * 60)
      return "\(start.formatted(format))–\(end.formatted(format))"
    }

    @ViewBuilder private func allDayContent<Rows: View>(@ViewBuilder rows: () -> Rows) -> some View {
      if accessory {
        let content = VStack(alignment: .leading, spacing: Metrics.rowSpacing, content: rows)
        ScrollView {
          content
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { allDayHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(Metrics.allDayLimit, allDayHeight))
        #if HARU_BENCH
        .sidebarFrame("allDay")
        #endif
      } else {
        LazyVStack(alignment: .leading, spacing: 4, content: rows)
      }
    }

    @ViewBuilder private func hourlyContent<Grid: View>(@ViewBuilder grid: () -> Grid) -> some View {
      if accessory {
        let content = grid()
        TaskViewport { content.padding(.bottom, 12) }
      } else {
        grid()
      }
    }

    private func dayTaskRow(_ task: Todo, on day: Date, selectedID: UUID?, dueOnly: Bool = false) -> some View {
      let isCurrentTask = task.id == selectedID
      let isDueOnDay = task.date.map { Calendar.current.isDate($0, inSameDayAs: day) } == true

      return CalendarLine(style: .agenda, name: task.name, current: isCurrentTask, due: isDueOnDay,
        status: ScheduleStatus(w: w, task: task).choice,
        statusEnabled: !task.trashed && !Privacy.shared.locked,
        hint: w.statePresentation(for: task).accessibilityHint, open: { w.jump(task) },
        block: calendar.connected ? { calendar.prepare(task, day: day) } : nil)
      .background {
        if isCurrentTask {
          RoundedRectangle(cornerRadius: 6)
            .fill(Kind.tasks.tint.opacity(0.11))
            .stroke(Kind.tasks.tint.opacity(accessory ? 0 : 0.45), lineWidth: 1)
        }
      }
      .contentShape(Rectangle())
      .sourceDragSource(
        payload: { dueOnly ? "haru-due|" + task.id.uuidString : task.referenceText },
        onBegin: { size in
          if dueOnly { Regions.shared.dueID = task.id; return }
          dragCoordinator.beginTaskDrag(ids: [task.id], itemHeight: size.height,
            itemWidth: size.width, sourceKind: .other, sourceScope: dragScope)
        },
        onEnd: { ok in
          if dueOnly { Regions.shared.dueID = nil; Regions.shared.leave() }
          else { dragCoordinator.endDrag(committed: ok) }
        },
        preview: { size in
          CalendarAgendaTaskPreview(
            name: task.name,
            current: isCurrentTask,
            due: isDueOnDay,
            showsBlockButton: calendar.connected,
            measured: size)
        }
      )
      .calendarDateAction(task, in: w)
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

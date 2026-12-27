#if TASKS
  import EventKit
  import SwiftUI
  private typealias CalendarPanelState<T> = SwiftUI.State<T>

  struct CalendarPanel: View {
    @ObservedObject var w: TaskList
    @ObservedObject var calendar: AppleCalendar
    @CalendarPanelState private var taskBlocksOnly = false
    @Environment(\.scenePhase) private var phase
    #if os(iOS)
      private let touchSize: CGFloat = 44
    #else
      private let touchSize: CGFloat = 30
    #endif
    var body: some View {
      VStack(alignment: .leading, spacing: 12) {
        HStack {
          Text("Apple Calendar").font(.headline)
          Spacer()
          Button {
            calendar.disconnect()
            calendar.visible = false
          } label: {
            Image(systemName: "xmark").frame(minWidth: touchSize, minHeight: touchSize)
              .contentShape(Rectangle())
          }.accessibilityLabel("Close calendar")
        }
        if let error = calendar.error { Text(error).font(.caption).foregroundStyle(.red) }
        if calendar.connected {
          Picker("View", selection: $calendar.span) {
            ForEach(AppleCalendar.Span.allCases, id: \.self) { span in Text(span.rawValue).tag(span)
            }
          }.pickerStyle(.segmented).labelsHidden()
          HStack {
            Button {
              shift(-1)
            } label: {
              Image(systemName: "chevron.left").frame(minWidth: touchSize, minHeight: touchSize)
                .contentShape(Rectangle())
            }.accessibilityLabel("Previous")
            DatePicker("Date", selection: $calendar.date, displayedComponents: .date).labelsHidden()
            Button {
              shift(1)
            } label: {
              Image(systemName: "chevron.right").frame(minWidth: touchSize, minHeight: touchSize)
                .contentShape(Rectangle())
            }.accessibilityLabel("Next")
            Spacer()
            Button("Today") { calendar.date = Date() }
          }
          if calendar.span != .day { calendarGrid }
          Toggle("Only show task blocks", isOn: $taskBlocksOnly)
          DisclosureGroup("Unscheduled tasks") {
            let scheduled = Set(calendar.events.compactMap(\.task))
            let unscheduled = w.visible.filter { row in
              row.planned == nil && row.completed == nil && row.canceled == nil && !row.trashed
                && !scheduled.contains(row.id)
            }
            if unscheduled.isEmpty { Text("No unscheduled tasks in this view").font(.caption) }
            ScrollView(.horizontal) {
              LazyHStack {
                ForEach(unscheduled) { row in
                  Button(row.name) { calendar.prepare(row, day: calendar.date) }
                    .buttonStyle(.bordered).draggable(row.id.uuidString)
                }
              }
            }.frame(height: 46)
          }
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
              if !calendar.reviews.isEmpty {
                CalendarChanges(w: w, calendar: calendar)
              }
              ForEach(
                calendar.span == .month
                  ? [Calendar.current.startOfDay(for: calendar.date)] : calendar.days, id: \.self
              ) { day in dayView(day) }
            }
          }
          Button("Disconnect") { calendar.disconnect() }
        } else {
          Text(
            "Show events beside tasks. Adding a time block copies the task title, time and Haru link to the calendar you choose."
          ).foregroundStyle(.secondary)
          Button("Connect Apple Calendar") { Task { await calendar.connect() } }
          Spacer()
        }
      }.padding().onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in
        calendar.refresh()
      }
      .onChange(of: w.items) { if calendar.connected { calendar.reviewLinks() } }
      .onChange(of: phase) { if phase == .active { calendar.refresh() } }
      .sheet(item: $calendar.draft) { draft in BlockEditor(calendar: calendar, draft: draft) }
    }
    var calendarGrid: some View {
      let cal = Calendar.current
      let leading =
        (cal.component(.weekday, from: calendar.interval?.start ?? calendar.date) - cal.firstWeekday
          + 7) % 7
      return LazyVGrid(
        columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 4
      ) {
        ForEach(0..<7, id: \.self) { index in
          Text(cal.veryShortStandaloneWeekdaySymbols[(index + cal.firstWeekday - 1) % 7])
            .foregroundStyle(.secondary)
        }
        ForEach(0..<leading, id: \.self) { _ in Color.clear.frame(height: 1) }
        ForEach(calendar.days, id: \.self) { day in
          let end = cal.dateInterval(of: .day, for: day)?.end ?? day
          let busy = calendar.events.contains {
            $0.start < end && ($0.end > day || $0.start >= day)
          }
          Button {
            calendar.date = day
          } label: {
            VStack(spacing: 2) {
              Text(day, format: .dateTime.day())
              Circle().fill(busy ? Color.accentColor : .clear).frame(width: 4, height: 4)
            }.frame(maxWidth: .infinity, minHeight: touchSize).contentShape(Rectangle()).background(
              cal.isDate(day, inSameDayAs: calendar.date) ? Color.accentColor.opacity(0.2) : .clear,
              in: Circle())
          }.buttonStyle(.plain)
            .accessibilityLabel(day.formatted(date: .complete, time: .omitted))
            .accessibilityValue(busy ? "Has events" : "No events")
            .accessibilityAddTraits(cal.isDate(day, inSameDayAs: calendar.date) ? .isSelected : [])
            .dropDestination(for: String.self) { values, _ in
              guard let value = values.first, let id = EntityRef.taskID(value),
                let task = w.item(id)
              else { return false }
              calendar.prepare(task, day: day)
              return true
            }
        }
      }.font(.caption)
    }
    func shift(_ n: Int) {
      if let next = Calendar.current.date(
        byAdding: calendar.span.component, value: n, to: calendar.date)
      {
        calendar.date = next
      }
    }
    func dayView(_ day: Date) -> some View {
      let end = Calendar.current.dateInterval(of: .day, for: day)?.end ?? day
      return VStack(alignment: .leading, spacing: 8) {
        Text(day, format: .dateTime.weekday().month().day()).font(.headline)
        ForEach(
          calendar.events.filter {
            (!taskBlocksOnly || $0.task != nil) && $0.start < end
              && ($0.end > day || $0.start >= day)
          }
        ) {
          event in
          VStack(alignment: .leading) {
            if event.allDay {
              Text("All day").font(.caption)
            } else {
              Text(
                event.start.formatted(date: .omitted, time: .shortened) + " – "
                  + event.end.formatted(date: .omitted, time: .shortened)
              ).font(.caption)
            }
            if let id = event.task, let task = w.item(id) {
              Button(event.title) {
                w.receive(URL(string: "haru-tasks://task/" + task.id.uuidString)!)
              }.buttonStyle(.plain).foregroundStyle(.tint)
              if !event.allDay {
                BlockLength(calendar: calendar, event: event, task: task).id(event.end)
              }
              if !calendar.reviews.contains(where: { $0.id == event.identifier }) {
                Button("Track edits on this device") { calendar.adopt(event, task: task) }.font(
                  .caption)
              }
            } else {
              Text(event.title)
            }
            Text(event.calendar).foregroundStyle(.secondary).font(.caption)
          }.padding(8).frame(maxWidth: .infinity, alignment: .leading).background(
            .quaternary, in: .rect(cornerRadius: 8))
        }
        Menu {
          ForEach(w.visible.filter { !$0.trashed && $0.completed == nil && $0.canceled == nil }) {
            task in
            Button(task.name) { calendar.prepare(task, day: day) }
          }
        } label: {
          Label("Block time", systemImage: "calendar.badge.plus")
        }
      }.padding(6).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        .dropDestination(for: String.self) { values, _ in
          guard values.count == 1, let id = EntityRef.taskID(values[0]), let task = w.item(id)
          else { return false }
          calendar.prepare(task, day: day)
          return true
        }
    }
  }

  private struct CalendarChanges: View {
    @ObservedObject var w: TaskList
    @ObservedObject var calendar: AppleCalendar
    var body: some View {
      let changes = calendar.reviews.filter { $0.decision.status != "current" }
      VStack(alignment: .leading, spacing: 10) {
        if !changes.isEmpty {
          Text("Review changes").font(.headline)
          ForEach(changes) { review in
            CalendarChange(w: w, calendar: calendar, review: review)
            Divider()
          }
        }
        DisclosureGroup("Tracked blocks on this device") {
          ForEach(calendar.reviews) { review in
            HStack {
              Text(w.item(review.link.id)?.name ?? "Unavailable task").lineLimit(2)
              Spacer()
              Button("Unlink") { calendar.unlink(review) }
            }
            if let fields = review.event { Text(fields.start.formatted()).font(.caption) }
          }
          Text("Unlinking stops tracking edits and keeps both items.").font(.caption)
        }
      }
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
            Button("Update calendar event") {
              calendar.resolve(review, task: row, useCalendar: false) { _ in nil }
            }.disabled(w.hasDrafts)
          }
          if review.decision.status != "task" {
            Text("From Calendar · " + summary(fields))
            Button("Use event title, time and duration") {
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
          Button("Unlink block") { calendar.unlink(review) }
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
      VStack(alignment: .leading) {
        HStack {
          Stepper(
            "\(proposed ?? minutes) min",
            value: Binding(
              get: { proposed ?? minutes }, set: { proposed = $0 }), in: 1...1440, step: 5)
          if let proposed {
            Button("Apply") {
              calendar.resize(event, task: task, minutes: proposed)
              self.proposed = nil
            }
            Button("Cancel") { self.proposed = nil }
          }
        }
        Capsule().fill(.secondary.opacity(0.5)).frame(width: 44, height: 4)
          .frame(maxWidth: .infinity, minHeight: 26).contentShape(Rectangle())
          .gesture(
            DragGesture(minimumDistance: 6).onChanged { drag in
              proposed = max(
                1, min(1440, minutes + Int((drag.translation.height / 6).rounded()) * 5))
            }
          ).accessibilityHidden(true)
      }
    }
  }

  private struct BlockEditor: View {
    @ObservedObject var calendar: AppleCalendar
    let draft: AppleCalendar.Draft
    var body: some View {
      NavigationStack {
        if let binding = Binding($calendar.draft) {
          Form {
            Text(draft.task.name).font(.headline)
            Picker("Calendar", selection: binding.destination) {
              ForEach(calendar.calendars, id: \.calendarIdentifier) { item in
                Text(item.title + " · " + item.source.title).tag(item.calendarIdentifier)
              }
            }
            DatePicker("Start", selection: binding.start)
            Stepper("\(binding.minutes.wrappedValue) minutes", value: binding.minutes, in: 1...1440)
            Text(
              "The event shares the task title and link. Review later edits here before applying them to either app."
            ).font(.caption).foregroundStyle(.secondary)
            if let error = calendar.error { Text(error).foregroundStyle(.red) }
          }.formStyle(.grouped)
            .toolbar {
              ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") {
                  calendar.draft = nil
                  calendar.error = nil
                }
              }
              ToolbarItem(placement: .confirmationAction) {
                Button("Add event") { calendar.save(binding.wrappedValue) }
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

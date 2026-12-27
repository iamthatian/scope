#if TASKS
  import EventKit
  import SwiftUI

  struct CalendarPanel: View {
    @ObservedObject var w: TaskList
    @ObservedObject var calendar: AppleCalendar
    @Environment(\.scenePhase) private var phase
    var body: some View {
      VStack(alignment: .leading, spacing: 12) {
        HStack {
          Text("Apple Calendar").font(.headline)
          Spacer()
          Button {
            calendar.disconnect()
            calendar.visible = false
          } label: {
            Image(systemName: "xmark")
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
              Image(systemName: "chevron.left")
            }.accessibilityLabel("Previous")
            DatePicker("Date", selection: $calendar.date, displayedComponents: .date).labelsHidden()
            Button {
              shift(1)
            } label: {
              Image(systemName: "chevron.right")
            }.accessibilityLabel("Next")
            Spacer()
            Button("Today") { calendar.date = Date() }
          }
          if calendar.span != .day { calendarGrid }
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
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
            }.frame(width: 30, height: 30).background(
              cal.isDate(day, inSameDayAs: calendar.date) ? Color.accentColor.opacity(0.2) : .clear,
              in: Circle())
          }.buttonStyle(.plain)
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
        ForEach(calendar.events.filter { $0.start < end && ($0.end > day || $0.start >= day) }) {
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
              "The event includes the task title and link. Changes in Apple Calendar won’t change the task."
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
        .frame(width: 420, height: 340)
      #endif
    }
  }
#endif

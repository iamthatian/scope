#if TASKS || JOURNAL
  import SwiftUI
  import EventKit

  @MainActor final class AppleCalendar: ObservableObject {
    enum Span: String, CaseIterable {
      case day = "Day"
      case week = "Week"
      case month = "Month"
      var component: Calendar.Component {
        switch self {
        case .day: .day
        case .week: .weekOfYear
        case .month: .month
        }
      }
    }
    struct Draft: Identifiable {
      let task: Todo
      var id: UUID { task.id }
      var start: Date
      var minutes: Int
      var destination: String
    }
    struct Appointment: Identifiable {
      let id: String
      let title, calendar, identifier: String
      let start, end: Date
      let allDay: Bool
      let task: UUID?
    }
    #if TASKS
      @Published var reviews = [Review]()
    #endif
    private var generation = 0
    private var store: EKEventStore?
    @Published var visible = false
    @Published var connected = false
    @Published var date = Date() { didSet { refresh() } }
    @Published var span = Span.day { didSet { refresh() } }
    @Published var draft: Draft?
    @Published var error: String?
    @Published private(set) var events: [Appointment] = []
    @Published private(set) var calendars: [EKCalendar] = []
    var interval: DateInterval? { Calendar.current.dateInterval(of: span.component, for: date) }
    var days: [Date] {
      guard let interval else { return [] }
      return (0..<32).compactMap {
        Calendar.current.date(byAdding: .day, value: $0, to: interval.start)
      }.filter { $0 < interval.end }
    }
    // Command-line sessions may only reuse permission granted in the app.
    func connectAuthorized() throws {
      guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else {
        throw CocoaError(.fileReadNoPermission)
      }
      store = EKEventStore()
      connected = true
      refresh()
    }
    var defaultDestination: String? { store?.defaultCalendarForNewEvents?.calendarIdentifier }
    func connect() async {
      generation += 1
      let request = generation
      let source = store ?? EKEventStore()
      do {
        let granted = try await source.requestFullAccessToEvents()
        guard generation == request else { return }
        guard granted else {
          error = "Allow full calendar access in Privacy & Security to show events."
          return
        }
        store = source
        connected = true
        error = nil
        refresh()
      } catch { self.error = error.localizedDescription }
    }
    func disconnect() {
      generation += 1
      connected = false
      #if TASKS
        reviews = []
      #endif
      events = []
      calendars = []
      draft = nil
      store = nil
      error = nil
    }
    func refresh() {
      guard let store, let interval else { return }
      guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else {
        disconnect()
        return
      }
      #if TASKS
        reviewLinks()
      #endif
      calendars = store.calendars(for: .event).filter { $0.allowsContentModifications }
      let predicate = store.predicateForEvents(
        withStart: interval.start, end: interval.end, calendars: nil)
      events = store.events(matching: predicate).filter { $0.status != .canceled }.enumerated().map
      { i, event in
        let url = event.url
        let task =
          url?.scheme == "haru-tasks" && url?.host == "task"
          ? UUID(uuidString: url?.lastPathComponent ?? "") : nil
        return Appointment(
          id: "\(event.calendarItemIdentifier)-\(i)", title: event.title ?? "Event",
          calendar: event.calendar.title, identifier: event.eventIdentifier ?? "",
          start: event.startDate, end: event.endDate,
          allDay: event.isAllDay, task: task)
      }.sorted { $0.start < $1.start }
    }
    #if TASKS
      func prepare(_ task: Todo, day: Date) {
        guard let store else {
          visible = true
          error = "Connect Apple Calendar first, then choose the task."
          return
        }
        guard let calendar = store.defaultCalendarForNewEvents ?? calendars.first else {
          error = "No writable calendar is available."
          return
        }
        let morning = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: day) ?? day
        let now = Date()
        let start =
          Calendar.current.isDateInToday(day) && morning < now
          ? Date(
            timeIntervalSinceReferenceDate: (now.timeIntervalSinceReferenceDate / 900).rounded(.up)
              * 900) : morning
        do {
          let proposed = try TaskAccess.calendarBlock(
            task, start: start, minutes: task.duration.map { min($0, 1440) })
          error = nil
          draft = Draft(
            task: task, start: start, minutes: Int(proposed.end.timeIntervalSince(start) / 60),
            destination: calendar.calendarIdentifier)
        } catch { self.error = error.localizedDescription }
      }
      func save(_ draft: Draft) {
        guard let store, EKEventStore.authorizationStatus(for: .event) == .fullAccess,
          let calendar = store.calendar(withIdentifier: draft.destination),
          calendar.allowsContentModifications
        else {
          error = "Choose a writable calendar."
          return
        }
        do {
          let block = try TaskAccess.calendarBlock(
            draft.task, start: draft.start, minutes: draft.minutes)
          let predicate = store.predicateForEvents(
            withStart: block.start, end: block.end, calendars: [calendar])
          guard
            !store.events(matching: predicate).contains(where: {
              $0.url == block.url && abs($0.startDate.timeIntervalSince(block.start)) < 1
            })
          else {
            error = "This task already has a block at that time."
            return
          }
          let event = EKEvent(eventStore: store)
          event.calendar = calendar
          event.title = block.title
          event.startDate = block.start
          event.endDate = block.end
          event.url = block.url
          try store.save(event, span: .thisEvent, commit: true)
          self.draft = nil
          error = nil
          do {
            try remember(event, task: draft.task)
          } catch {
            self.error =
              "Event saved. Link it from the calendar panel to review future edits. "
              + error.localizedDescription
          }
          date = block.start
        } catch { self.error = error.localizedDescription }
      }
    #endif
  }
#endif

#if TASKS
  extension AppleCalendar {
    struct Review: Identifiable {
      let link: TaskAccess.CalendarLink
      let decision: TaskAccess.CalendarDecision
      let event: TaskAccess.CalendarFields?
      let writable: Bool
      var id: String { link.name }
    }
    private func snapshot(_ event: EKEvent, for id: UUID) -> TaskAccess.CalendarFields? {
      guard event.url == URL(string: "haru-tasks://task/" + id.uuidString),
        !event.isAllDay, !event.hasRecurrenceRules, event.status != .canceled,
        let title = event.title, let start = event.startDate, let end = event.endDate,
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      else { return nil }
      let seconds = end.timeIntervalSince(start)
      guard (60...86400).contains(seconds), seconds.truncatingRemainder(dividingBy: 60) == 0 else {
        return nil
      }
      return .init(title: title, start: start, minutes: Int(seconds / 60))
    }
    private func remember(_ event: EKEvent, task: Todo) throws {
      guard let name = event.eventIdentifier, let fields = snapshot(event, for: task.id) else {
        throw CocoaError(.fileReadCorruptFile)
      }
      let req = try TaskAccess.calendarLinks(
        "remember", link: .init(name: name, id: task.id),
        revision: task.revision, event: fields)
      _ = try Storage.perform(req, as: String.self)
    }
    func resize(_ item: Appointment, task: Todo, minutes: Int) {
      guard let store, let id = item.task, id == task.id,
        let event = store.event(withIdentifier: item.identifier),
        event.startDate == item.start, event.endDate == item.end, event.title == item.title,
        event.calendar.allowsContentModifications, snapshot(event, for: id) != nil,
        (1...1440).contains(minutes) else {
          error = "This block changed or cannot be edited. Refresh and try again."
          return
        }
      do {
        let block = try TaskAccess.calendarBlock(task, start: item.start, minutes: minutes)
        event.endDate = block.end
        try store.save(event, span: .thisEvent, commit: true)
        error = nil
        refresh()
      } catch { event.reset(); self.error = error.localizedDescription }
    }
    func adopt(_ item: Appointment, task: Todo) {
      guard let store, EKEventStore.authorizationStatus(for: .event) == .fullAccess,
        let event = store.event(withIdentifier: item.identifier),
        item.start == event.startDate, item.title == event.title
      else {
        error = "Refresh the calendar and try again."
        return
      }
      do {
        try remember(event, task: task)
        error = nil
        reviewLinks()
      } catch { self.error = error.localizedDescription }
    }
    private func review(_ link: TaskAccess.CalendarLink, store: EKEventStore) throws -> Review {
      let event = store.event(withIdentifier: link.name)
      let fields = event.flatMap { snapshot($0, for: link.id) }
      let req = try TaskAccess.calendarLinks("review", link: link, event: fields)
      guard
        let decision = try Storage.perform(req, as: TaskAccess.CalendarDecision.self).rows?.first
      else { throw CocoaError(.fileReadCorruptFile) }
      return Review(
        link: link, decision: decision, event: fields,
        writable: event?.calendar?.allowsContentModifications == true
          && event?.hasAttendees == false)
    }
    func reviewLinks() {
      guard let store, EKEventStore.authorizationStatus(for: .event) == .fullAccess else {
        reviews = []
        return
      }
      do {
        let req = try TaskAccess.calendarLinks("list")
        let links = try Storage.perform(req, as: TaskAccess.CalendarLink.self).rows ?? []
        reviews = try links.map { try review($0, store: store) }
      } catch {
        reviews = []
        self.error = error.localizedDescription
      }
    }
    func unlink(_ review: Review) {
      do {
        _ = try Storage.perform(
          TaskAccess.calendarLinks("unlink", link: review.link), as: String.self)
        error = nil
        reviewLinks()
      } catch { self.error = error.localizedDescription }
    }
    func resolve(
      _ prior: Review, task: Todo, useCalendar: Bool,
      apply: (TaskAccess.CalendarFields) -> Todo?
    ) {
      guard let store, EKEventStore.authorizationStatus(for: .event) == .fullAccess else {
        disconnect()
        return
      }
      defer { refresh() }
      do {
        let current = try review(prior.link, store: store)
        guard prior.decision == current.decision, prior.event == current.event,
          current.decision.revision == task.revision, current.link.id == task.id,
          ["task", "event", "conflict"].contains(current.decision.status),
          let fields = current.event, let event = store.event(withIdentifier: prior.id),
          snapshot(event, for: task.id) == fields
        else {
          error = "This block changed. Review it again."
          return
        }
        error = nil
        if useCalendar {
          guard let updated = apply(fields) else {
            error = "Save your edits and review the task again."
            return
          }
          try remember(event, task: updated)
        } else {
          guard current.writable, let proposed = current.decision.proposed else {
            error = "This event cannot be updated."
            return
          }
          let end = proposed.start.addingTimeInterval(Double(proposed.minutes) * 60)
          let range = store.predicateForEvents(
            withStart: proposed.start, end: end, calendars: [event.calendar])
          guard
            !store.events(matching: range).contains(where: {
              $0.eventIdentifier != prior.id && $0.url == event.url
                && abs($0.startDate.timeIntervalSince(proposed.start)) < 1
            })
          else {
            error = "This task already has a block at that time."
            return
          }
          event.title = proposed.title
          event.startDate = proposed.start
          event.endDate = end
          try store.save(event, span: .thisEvent, commit: true)
          try remember(event, task: task)
          if event.eventIdentifier != prior.id { unlink(prior) }
        }
      } catch { self.error = error.localizedDescription }
    }
  }
#endif

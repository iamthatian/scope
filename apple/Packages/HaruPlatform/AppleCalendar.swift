#if TASKS || JOURNAL
  import Combine
  import CoreGraphics
  import Foundation
  import EventKit

  // Presentations own their dates and results. EventKit authorization and
  // change observation belong to one process-wide connection.
  @MainActor private final class CalendarConnection {
    static let shared = CalendarConnection()
    var store: EKEventStore?
    var generation = 0
    let presentations = NSHashTable<AppleCalendar>.weakObjects()
    private var observer: NSObjectProtocol?
    private init() {
      observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: nil, queue: .main) {
        _ in MainActor.assumeIsolated {
          for calendar in CalendarConnection.shared.presentations.allObjects { calendar.refresh() }
        }
      }
    }
  }

  @MainActor final class AppleCalendar: ObservableObject {
    enum Span: String, CaseIterable {
      case day = "Day"
      case week = "Week"
      case month = "Month"
      case year = "Year"
      var component: Calendar.Component {
        switch self {
        case .day: .day
        case .week: .weekOfYear
        case .month: .month
        case .year: .year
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
      let calendarColor: CGColor?
    }
    #if TASKS
      @Published var reviews = [Review]()
    #endif
    private let connection = CalendarConnection.shared
    private var store: EKEventStore? { connection.store }
    func suspend() {
      connection.presentations.remove(self)
      clearConnection()
    }
    private func activate(_ source: EKEventStore) {
      connection.store = source
      connection.presentations.add(self)
      for calendar in connection.presentations.allObjects {
        calendar.connected = true
        calendar.error = nil
        calendar.refresh()
      }
    }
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
      if span == .year {
        guard let monthInterval = Calendar.current.dateInterval(of: .month, for: date) else { return [] }
        return (0..<32).compactMap {
          Calendar.current.date(byAdding: .day, value: $0, to: monthInterval.start)
        }.filter { $0 < monthInterval.end }
      }
      return (0..<32).compactMap {
        Calendar.current.date(byAdding: .day, value: $0, to: interval.start)
      }.filter { $0 < interval.end }
    }
    var months: [Date] {
      let cal = Calendar.current
      let year = cal.component(.year, from: date)
      return (1...12).compactMap { month in
        cal.date(from: DateComponents(year: year, month: month, day: 1))
      }
    }
    // Command-line sessions may only reuse permission granted in the app.
    func connectAuthorized() throws {
      guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else {
        throw CocoaError(.fileReadNoPermission)
      }
      connection.presentations.add(self)
      if store != nil {
        connected = true
        refresh()
      } else { activate(EKEventStore()) }
    }
    var defaultDestination: String? { store?.defaultCalendarForNewEvents?.calendarIdentifier }
    func connect() async {
      connection.generation += 1
      let request = connection.generation
      let source = store ?? EKEventStore()
      do {
        let granted = try await source.requestFullAccessToEvents()
        guard connection.generation == request else { return }
        guard granted else {
          error = "Allow full calendar access in Privacy & Security to show events."
          return
        }
        activate(source)
      } catch { self.error = error.localizedDescription }
    }
    func disconnect() {
      connection.generation += 1
      connection.store = nil
      for calendar in connection.presentations.allObjects { calendar.clearConnection() }
      clearConnection()
    }
    private func clearConnection() {
      connected = false
      #if TASKS
        reviews = []
      #endif
      events = []
      calendars = []
      draft = nil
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
        let task = url.flatMap { Kind.tasks.entityID($0, canonical: true) }
        return Appointment(
          id: "\(event.calendarItemIdentifier)-\(i)", title: event.title ?? "Event",
          calendar: event.calendar.title, identifier: event.eventIdentifier ?? "",
          start: event.startDate, end: event.endDate,
          allDay: event.isAllDay, task: task, calendarColor: event.calendar.cgColor)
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
        let fallback =
          Calendar.current.isDateInToday(day) && morning < now
          ? Date(
            timeIntervalSinceReferenceDate: (now.timeIntervalSinceReferenceDate / 900).rounded(.up)
              * 900) : morning
        let start = task.taskDate?.kind == .timeRange ? task.scheduledStart ?? fallback : fallback
        do {
          let proposed = try TaskAccess.calendarBlock(
            task, start: start, minutes: (task.taskDate?.reservedMinutes ?? task.estimate).map { min($0, 1440) })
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
      Self.eventFields(event, for: id)
    }
    nonisolated private static func eventFields(_ event: EKEvent, for id: UUID) -> TaskAccess.CalendarFields? {
      guard event.url == Kind.tasks.entityURL(id, canonical: true),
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
      try Self.rememberDrop(event, task: task)
    }
    nonisolated private static func rememberDrop(_ event: EKEvent, task: Todo) throws {
      guard let name = event.eventIdentifier, let fields = eventFields(event, for: task.id) else {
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
    // Each job creates its own store and resolves identifiers there. EventKit
    // objects must never be transferred between stores or actor executors.
    private func commitCalendarDrop(_ preview: Appointment,
      write: @escaping @Sendable (EKEventStore) throws -> Void) {
      let current = connection.generation
      events.removeAll { $0.identifier == preview.identifier }
      events.append(preview)
      events.sort { $0.start < $1.start }
      Task { @MainActor in
        do {
          try await DropWriter.shared.perform {
            guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else {
              throw CocoaError(.fileWriteNoPermission)
            }
            try write(EKEventStore())
          }
          guard current == connection.generation else { return }
          error = nil
        } catch {
          guard current == connection.generation else { return }
          self.error = error.localizedDescription
        }
        refresh()
      }
    }

    @discardableResult
    func createTimeBlock(for task: Todo, start: Date, minutes: Int? = nil) -> Bool {
      guard let store, EKEventStore.authorizationStatus(for: .event) == .fullAccess,
        let calendar = store.defaultCalendarForNewEvents ?? calendars.first,
        calendar.allowsContentModifications
      else {
        error = "Connect a writable Apple Calendar to create time blocks."
        return false
      }
      let duration = max(5, min(1440, minutes ?? task.taskDate?.reservedMinutes ?? task.estimate ?? 30))
      let calendarID = calendar.calendarIdentifier
      let id = UUID().uuidString
      let preview = Appointment(id: id, title: task.title, calendar: calendar.title, identifier: id,
        start: start, end: start.addingTimeInterval(Double(duration * 60)), allDay: false,
        task: task.id, calendarColor: calendar.cgColor)
      commitCalendarDrop(preview) { store in
        guard let target = store.calendar(withIdentifier: calendarID), target.allowsContentModifications
        else { throw CocoaError(.fileWriteNoPermission) }
        let block = try TaskAccess.calendarBlock(task, start: start, minutes: duration)
        let predicate = store.predicateForEvents(withStart: block.start, end: block.end, calendars: [target])
        guard !store.events(matching: predicate).contains(where: {
          $0.url == block.url && abs($0.startDate.timeIntervalSince(block.start)) < 1
        }) else { return }
        let event = EKEvent(eventStore: store)
        event.calendar = target
        event.title = block.title
        event.startDate = block.start
        event.endDate = block.end
        event.url = block.url
        try store.save(event, span: .thisEvent, commit: true)
        try? Self.rememberDrop(event, task: task)
      }
      return true
    }
    @discardableResult
    func moveEvent(identifier: String, to newStart: Date) -> Bool {
      guard let store, EKEventStore.authorizationStatus(for: .event) == .fullAccess,
        let item = events.first(where: { $0.identifier == identifier }),
        let event = store.event(withIdentifier: identifier) else {
        error = "This calendar event is no longer available."
        return false
      }
      guard event.calendar.allowsContentModifications else {
        error = "This calendar is read-only."
        return false
      }
      guard !event.hasRecurrenceRules else {
        error = "Recurring events must be moved in Apple Calendar."
        return false
      }
      let oldStart = item.start, oldEnd = item.end
      let end = newStart.addingTimeInterval(max(300, oldEnd.timeIntervalSince(oldStart)))
      let preview = Appointment(id: item.id, title: item.title, calendar: item.calendar, identifier: identifier,
        start: newStart, end: end, allDay: item.allDay, task: item.task, calendarColor: item.calendarColor)
      commitCalendarDrop(preview) { store in
        guard let event = store.event(withIdentifier: identifier), event.startDate == oldStart,
          event.endDate == oldEnd, !event.hasRecurrenceRules, event.calendar.allowsContentModifications
        else { throw CocoaError(.fileWriteFileExists) }
        event.startDate = newStart
        event.endDate = end
        try store.save(event, span: .thisEvent, commit: true)
      }
      return true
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

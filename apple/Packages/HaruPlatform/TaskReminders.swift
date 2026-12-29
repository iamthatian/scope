#if TASKS
  import Foundation
  import UserNotifications
  #if os(iOS)
    import CoreLocation
  #endif
  struct ReminderResponse: Sendable {
    let action, key: String
    let revision: Int?
    init?(_ response: UNNotificationResponse) {
      let info = response.notification.request.content.userInfo
      guard response.actionIdentifier != UNNotificationDismissActionIdentifier,
        let key = info["task"] as? String
      else { return nil }
      self.key = key
      revision = info["revision"] as? Int
      action = response.actionIdentifier
    }
    @MainActor func apply(_ w: TaskList) { w.handleReminder(action, key: key, revision: revision) }
  }

  @MainActor final class TaskReminders {
    private let prefix: String
    init() { prefix = "haru.task." }
    #if HARU_LIVE_TEST || (os(iOS) && DEBUG && HARU_APP_GROUPS)
      init(fixture: UUID) { prefix = "haru.probe." + fixture.uuidString + "." }
      func settled() async { await pending?.value }
    #endif
    static var snoozeMinutes: Int {
      let minutes = UserDefaults.standard.integer(forKey: "taskSnoozeMinutes")
      return (1...10080).contains(minutes) ? minutes : 10
    }
    private var pending: Task<Void, Never>?
    private struct Plan: Equatable {
      let dates: [UUID: [Date]]
      let habits: [String: [Date]]
      let phases: [UUID: [FocusPhase]]
      let places: [String: PlaceAlert]
      let revisions: [String: Int]
    }
    private var last: Plan?
    func reconcile(
      _ dates: [UUID: [Date]], habits: [String: [Date]] = [:], phases: [UUID: [FocusPhase]] = [:], places: [String: PlaceAlert],
      revisions: [String: Int],
      onAuthorizationDenied: ((Bool) -> Void)? = nil,
      report: @escaping (String) -> Void
    ) {
      guard Bundle.main.bundleIdentifier != nil,
        ProcessInfo.processInfo.environment["HARU_TEST_DIR"] == nil
      else { return }
      var regions = [String: PlaceAlert]()
      #if os(iOS)
        if [.authorizedAlways, .authorizedWhenInUse].contains(
          CLLocationManager().authorizationStatus)
        {
          regions = places
        }
      #endif
      let keys = Set(dates.keys.map(\.uuidString)).union(regions.keys).union(habits.keys)
      let plan = Plan(
        dates: dates, habits: habits, phases: phases, places: regions,
        revisions: revisions.filter { keys.contains($0.key) })
      guard plan != last else { return }
      last = plan
      // Wait for any in-flight system add to finish before taking the next snapshot.
      let previous = pending
      previous?.cancel()
      let prefix = self.prefix
      pending = Task { [weak self] in
        do {
          await previous?.value
          try Task.checkCancellation()
          let center = UNUserNotificationCenter.current()
          let existing = await center.pendingNotificationRequests().filter {
            $0.identifier.hasPrefix(prefix)
          }
          let delivered = await center.deliveredNotifications().filter {
            $0.request.identifier.hasPrefix(prefix)
          }
          try Task.checkCancellation()
          let stale = delivered.filter { notification in
            let info = notification.request.content.userInfo
            guard let key = info["task"] as? String, info["revision"] as? Int == revisions[key]
            else { return true }
            if notification.request.identifier.hasPrefix(prefix + "place.") { return regions[key] == nil }
            guard let times = habits[key] ?? UUID(uuidString: key).flatMap({ dates[$0] }) else { return true }
            return !times.contains { notification.request.identifier == prefix + "\($0.timeIntervalSinceReferenceDate.bitPattern)." + key && $0.timeIntervalSince(notification.date) <= 1 }
          }
          if !stale.isEmpty {
            center.removeDeliveredNotifications(withIdentifiers: stale.map { $0.request.identifier })
          }
          var requests = [UNNotificationRequest]()
          func add(_ key: String, _ suffix: String, _ trigger: UNNotificationTrigger) {
            let content = UNMutableNotificationContent()
            content.title = "Haru Tasks"
            content.body = habits[key] == nil ? "You have a task reminder." : String(localized: "You have a habit reminder.")
            content.sound = .default
            if habits[key] == nil { content.categoryIdentifier = "haru.task" }
            content.userInfo = ["task": key, "revision": revisions[key] ?? -1]
            requests.append(
              UNNotificationRequest(
                identifier: prefix + suffix + key, content: content, trigger: trigger))
          }
          #if os(iOS)
            for key in regions.keys.sorted().prefix(20) {
              guard let p = regions[key] else { continue }
              let region = CLCircularRegion(
                center: .init(latitude: p.latitude, longitude: p.longitude),
                radius: Double(p.radius), identifier: key)
              region.notifyOnEntry = !p.leaving
              region.notifyOnExit = p.leaving
              add(key, "place.", UNLocationNotificationTrigger(region: region, repeats: true))
            }
          #endif
          let placeCount = requests.count
          var calendar = Calendar(identifier: .gregorian)
          calendar.timeZone = TimeZone(secondsFromGMT: 0)!
          let now = Date()
          let timedAlerts = Dictionary(uniqueKeysWithValues: dates.map { ($0.key.uuidString, $0.value) }).merging(habits) { a, _ in a }
          let upcoming = timedAlerts.flatMap { id, times in
            times.filter { $0 > now }.map { (id, $0) }
          }.sorted { ($0.1, $0.0) < ($1.1, $1.0) }
          for (id, date) in upcoming {
            // Schedule an absolute instant, including during DST folds. UN triggers
            // have second precision. Rounding down can make a near-term date past.
            let instant = Date(timeIntervalSince1970: ceil(date.timeIntervalSince1970))
            var components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: instant)
            components.calendar = calendar
            components.timeZone = calendar.timeZone
            add(
              id, "\(date.timeIntervalSinceReferenceDate.bitPattern).",
              UNCalendarNotificationTrigger(dateMatching: components, repeats: false))
          }
          for (id, phase) in phases.flatMap({ id, list in list.map { (id, $0) } }).sorted(by: {
            $0.1.end < $1.1.end
          }) where phase.end > now {
            let content = UNMutableNotificationContent()
            content.title = "Haru Focus"
            content.body =
              phase.work
              ? "Time for a break." : phase.round == 4 ? "Four rounds complete." : "Time to focus."
            content.sound = .default
            content.userInfo = ["task": id.uuidString]
            let components = Calendar.current.dateComponents(in: TimeZone.current, from: phase.end)
            requests.append(
              UNNotificationRequest(
                identifier: prefix + "phase." + id.uuidString + "." + String(phase.round)
                  + String(phase.work), content: content,
                trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false)))
          }
          // Keep region monitoring first, then reserve remaining slots in fire order.
          let timed = requests.dropFirst(placeCount).map { request in
            let date = (request.trigger as? UNCalendarNotificationTrigger)?.nextTriggerDate()
            return (date ?? Date.distantFuture, request)
          }.sorted { $0.0 < $1.0 }
          requests = Array(requests.prefix(placeCount)) + timed.map(\.1)
          let desired = Dictionary(uniqueKeysWithValues: requests.prefix(64).map { ($0.identifier, $0) })
          let unchanged = Set(existing.compactMap { old -> String? in
            guard let new = desired[old.identifier], old.trigger is UNCalendarNotificationTrigger,
              old.trigger?.isEqual(new.trigger) == true,
              old.content.userInfo["revision"] as? Int == new.content.userInfo["revision"] as? Int
            else { return nil }
            return old.identifier
          })
          center.removePendingNotificationRequests(
            withIdentifiers: existing.map(\.identifier).filter { !unchanged.contains($0) })
          guard !requests.isEmpty else { return }
          center.setNotificationCategories([
            UNNotificationCategory(
              identifier: "haru.task",
              actions: [
                UNNotificationAction(
                  identifier: "complete", title: "Complete", options: .authenticationRequired),
                UNNotificationAction(
                  identifier: "snooze", title: "Snooze", options: .authenticationRequired
                ),
                UNNotificationAction(
                  identifier: "reschedule", title: "Reschedule", options: .foreground),
              ], intentIdentifiers: [], options: [])
          ])
          guard try await center.requestAuthorization(options: [.alert, .sound]) else {
            self?.last = nil
            if let onAuthorizationDenied {
              onAuthorizationDenied(true)
            } else {
              report("Allow notifications for Haru Tasks to receive reminders.")
            }
            return
          }
          onAuthorizationDenied?(false)
          for request in requests.prefix(64) where !unchanged.contains(request.identifier) {
            try Task.checkCancellation()
            if let trigger = request.trigger as? UNCalendarNotificationTrigger, trigger.nextTriggerDate() == nil {
              continue
            }
            try await center.add(request)
          }
          if regions.count > 20 || requests.count > 64 {
            report("This device can schedule 64 reminders, including up to 20 places.")
          }
        } catch is CancellationError {} catch {
          guard !Task.isCancelled else { return }
          self?.last = nil
          let isDenied =
            (error as? UNError)?.code == .notificationsNotAllowed
            || error.localizedDescription.localizedCaseInsensitiveContains(
              "notifications are not allowed")
          if isDenied, let onAuthorizationDenied {
            onAuthorizationDenied(true)
          } else {
            report(error.localizedDescription)
          }
        }
      }
    }
  }
#endif

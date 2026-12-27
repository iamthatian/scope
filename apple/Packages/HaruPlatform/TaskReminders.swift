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
    private var pending: Task<Void, Never>?
    private struct Plan: Equatable {
      let dates: [UUID: Date]
      let places: [String: PlaceAlert]
      let revisions: [String: Int]
    }
    private var last: Plan?
    func reconcile(
      _ dates: [UUID: Date], places: [String: PlaceAlert], revisions: [String: Int],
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
      let keys = Set(dates.keys.map(\.uuidString)).union(regions.keys)
      let plan = Plan(
        dates: dates, places: regions, revisions: revisions.filter { keys.contains($0.key) })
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
            guard let id = UUID(uuidString: key), let date = dates[id] else { return true }
            return date.timeIntervalSince(notification.date) > 1
          }
          if !stale.isEmpty {
            center.removeDeliveredNotifications(withIdentifiers: stale.map { $0.request.identifier })
          }
          var requests = [UNNotificationRequest]()
          func add(_ key: String, _ suffix: String, _ trigger: UNNotificationTrigger) {
            let content = UNMutableNotificationContent()
            content.title = "Haru Tasks"
            content.body = "You have a task reminder."
            content.sound = .default
            content.categoryIdentifier = "haru.task"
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
          var calendar = Calendar(identifier: .gregorian)
          calendar.timeZone = TimeZone(secondsFromGMT: 0)!
          let now = Date()
          for (id, date) in dates.filter({ $0.value > now }).sorted(by: { ($0.value, $0.key.uuidString) < ($1.value, $1.key.uuidString) }) {
            // Schedule an absolute instant, including during DST folds. UN triggers
            // have second precision. Rounding down can make a near-term date past.
            let instant = Date(timeIntervalSince1970: ceil(date.timeIntervalSince1970))
            var components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: instant)
            components.calendar = calendar
            components.timeZone = calendar.timeZone
            add(
              id.uuidString, "",
              UNCalendarNotificationTrigger(dateMatching: components, repeats: false))
          }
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
                  identifier: "snooze", title: "Snooze 10 minutes", options: .authenticationRequired
                ),
                UNNotificationAction(
                  identifier: "reschedule", title: "Reschedule", options: .foreground),
              ], intentIdentifiers: [], options: [])
          ])
          guard try await center.requestAuthorization(options: [.alert, .sound]) else {
            self?.last = nil
            report("Allow notifications for Haru Tasks to receive reminders.")
            return
          }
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
          report(error.localizedDescription)
        }
      }
    }
  }
#endif

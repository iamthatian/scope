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
    static var snoozeMinutes: Int {
      let minutes = UserDefaults.standard.integer(forKey: "taskSnoozeMinutes")
      return (1...10080).contains(minutes) ? minutes : 10
    }
    private var pending: Task<Void, Never>?
    private struct Plan: Equatable {
      let dates: [UUID: [Date]]
      let phases: [UUID: [FocusPhase]]
      let places: [String: PlaceAlert]
      let revisions: [String: Int]
    }
    private var last: Plan?
    func reconcile(
      _ dates: [UUID: [Date]], phases: [UUID: [FocusPhase]] = [:], places: [String: PlaceAlert],
      revisions: [String: Int],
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
        dates: dates, phases: phases, places: regions,
        revisions: revisions.filter { keys.contains($0.key) })
      guard plan != last else { return }
      last = plan
      pending?.cancel()
      pending = Task { [weak self] in
        do {
          try await Task.sleep(for: .milliseconds(250))
          let center = UNUserNotificationCenter.current()
          let prefix = "haru.task."
          let existing = await center.pendingNotificationRequests().map(\.identifier).filter {
            $0.hasPrefix(prefix)
          }
          try Task.checkCancellation()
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
          let placeCount = requests.count
          let now = Date()
          let upcoming = dates.flatMap { id, times in
            times.filter { $0 > now }.map { (id, $0) }
          }.sorted { $0.1 < $1.1 }
          for (id, date) in upcoming {
            let components = Calendar.current.dateComponents(in: TimeZone.current, from: date)
            add(
              id.uuidString, "\(date.timeIntervalSinceReferenceDate.bitPattern).",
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
          let ids = Set(requests.prefix(64).map(\.identifier))
          center.removePendingNotificationRequests(
            withIdentifiers: existing.filter { !ids.contains($0) })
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
            report("Allow notifications for Haru Tasks to receive reminders.")
            return
          }
          for request in requests.prefix(64) {
            try Task.checkCancellation()
            try await center.add(request)
          }
          if regions.count > 20 || requests.count > 64 {
            report("This device can schedule 64 reminders, including up to 20 places.")
          }
        } catch is CancellationError {} catch {
          self?.last = nil
          report(error.localizedDescription)
        }
      }
    }
  }
#endif

import Foundation

// Device-local opt-in. Only the civil day crosses the app boundary, never
// the document identifier, title, contents, Journal metadata or Health data.
struct HabitActivitySource {
  static let changed = "dev.ianpark.haru.tasks.activity"
  let defaults: UserDefaults
  static var shared: Self? {
    #if HARU_APP_GROUPS && !HARU_LIVE_TEST
      guard !Kind.isTest, Storage.benchmarkRoot == nil,
        ProcessInfo.processInfo.environment["HARU_TEST_DIR"] == nil,
        ProcessInfo.processInfo.environment["HARU_LIVE_ID"] == nil,
        let defaults = UserDefaults(suiteName: "group.haru.tasks") else { return nil }
      return Self(defaults: defaults)
    #else
      return nil
    #endif
  }

  func setEnabled(_ enabled: Bool, for kind: Kind) {
    let key = "HabitActivityEnabled." + kind.rawValue
    if defaults.bool(forKey: key) != enabled { defaults.set(enabled, forKey: key) }
    if !enabled { defaults.removeObject(forKey: "HabitActivityDays." + kind.rawValue) }
  }

  func days(_ kind: Kind) -> [String] {
    defaults.stringArray(forKey: "HabitActivityDays." + kind.rawValue) ?? []
  }

  func record(_ kind: Kind, now: Date = Date()) {
    guard kind != .tasks, defaults.bool(forKey: "HabitActivityEnabled." + kind.rawValue) else { return }
    var values = days(kind)
    let day = HabitGoal.dayKey(now)
    guard !values.contains(day) else { return }
    values.append(day)
    defaults.set(Array(values.suffix(14)), forKey: "HabitActivityDays." + kind.rawValue)
    notify_post(Self.changed)
  }
}

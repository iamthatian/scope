#if TASKS
import CryptoKit
import Foundation

// The extension sees only opted-in rows. It has no Tasks database or CloudKit capability.
struct HabitWidgetRow: Codable, Equatable, Identifiable {
  let habit: String
  let name: String
  let day: Date
  let dayKey: String
  let revision: Int
  let entryRevision: Int
  let amount: Int
  let total: Int
  let target: Int
  let minutes: Bool
  let binary: Bool
  let weekly: Bool
  let weekStart: Date?
  var id: String { habit + "/" + String(Int(day.timeIntervalSince1970)) }
  var step: Int { minutes ? 5 : 1 }
}

struct HabitWidgetState: Codable, Equatable {
  struct Change: Codable, Equatable {
    let row: HabitWidgetRow
    let amount: Int
  }
  var rows: [HabitWidgetRow] = []
  var pending: [String: Change] = [:]
  var through: Date?
  var zone = TimeZone.current.identifier

  func amount(_ row: HabitWidgetRow) -> Int { pending[row.id]?.amount ?? row.amount }

  func total(_ row: HabitWidgetRow) -> Int {
    row.total + amount(row) - row.amount + pending.values.reduce(0) { sum, change in
      let previous = change.row
      guard row.weekly, previous.habit == row.habit, previous.day < row.day,
        previous.revision == row.revision, previous.weekStart == row.weekStart else { return sum }
      return sum + change.amount - previous.amount
    }
  }

  mutating func tap(id: String, expected: Int, subtract: Bool, now: Date) throws {
    guard zone == TimeZone.current.identifier,
      let row = rows.first(where: { $0.id == id }), Calendar.current.isDate(row.day, inSameDayAs: now),
      amount(row) == expected else { throw CocoaError(.fileWriteFileExists) }
    let next = row.binary ? (expected == 0 ? 1 : 0)
      : max(0, min(99999, expected + (subtract ? -row.step : row.step)))
    pending[id] = next == row.amount ? nil : Change(row: row, amount: next)
  }
}

struct HabitWidgetStore {
  static let group = "group.haru.widget.tasks"
  static let kind = "HaruTasksHabits"
  static let changed = "dev.ianpark.haru.tasks.widget.changed"
  let root: URL
  let key: SymmetricKey

  static func shared() throws -> Self {
    guard let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
    else { throw CocoaError(.fileNoSuchFile) }
    return Self(root: root, key: try ShareInbox.key(group))
  }

  private var file: URL { root.appendingPathComponent("habits-v1.sealed") }
  func read() throws -> HabitWidgetState {
    guard FileManager.default.fileExists(atPath: file.path) else { return HabitWidgetState() }
    let box = try AES.GCM.SealedBox(combined: Data(contentsOf: file))
    let bytes = try AES.GCM.open(box, using: key)
    return try PropertyListDecoder().decode(HabitWidgetState.self, from: bytes)
  }

  // Serialize read-modify-write across the host and widget, including undo taps.
  @discardableResult func update(_ edit: (inout HabitWidgetState) throws -> Void) throws -> Bool {
    let fd = open(root.appendingPathComponent("habits.lock").path, O_CREAT | O_RDWR, 0o600)
    guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
    defer { close(fd) }
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw CocoaError(.fileLocking) }
    var state = try read()
    let before = state
    try edit(&state)
    guard state != before else { return false }
    let data = try PropertyListEncoder().encode(state)
    guard let sealed = try AES.GCM.seal(data, using: key).combined else { throw CocoaError(.fileWriteUnknown) }
    #if os(iOS)
      try sealed.write(to: file, options: [.atomic, .completeFileProtection])
    #else
      try sealed.write(to: file, options: .atomic)
    #endif
    return true
  }
}
#endif

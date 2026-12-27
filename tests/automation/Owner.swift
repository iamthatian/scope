import Foundation

// A disposable executable for the stdio transport test only. It has no app
// entitlements, Keychain integration, real library paths or CloudKit account.
@main struct Owner {
  struct Rows<T: Decodable>: Decodable {
    let rows: [T]
    let groups: [CollectionRecord]
  }
  static func main() throws {
    let executable = URL(fileURLWithPath: CommandLine.arguments[0])
    guard CommandLine.arguments.dropFirst().first == "--haru-automation-v1",
      let kind = Kind(rawValue: String(executable.lastPathComponent.dropFirst(4))),
      let grant = readLine()
    else { exit(1) }
    let db = executable.deletingLastPathComponent().appendingPathComponent("fixture.sqlite").path
    guard db.contains("/haru-contracts-") else { exit(1) }
    let key = Data(repeating: 77, count: 32)
    while let line = readLine() {
      let output = haruAutomation(
        domain: kind.rawValue, path: db, index: nil, key: key,
        grant: grant, command: line)
      let data = Data(output.utf8)
      let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
      if object?["changed"] as? Bool == true {
        let input = try JSONEncoder().encode([
          "domain": kind.rawValue, "path": db, "action": "load",
        ])
        let result = haruProtectedCommand(input: String(decoding: input, as: UTF8.self), key: key)
        let rows = Data(result.utf8)
        switch kind {
        case .notes: _ = try JSONDecoder().decode(Rows<Note>.self, from: rows)
        case .tasks: _ = try JSONDecoder().decode(Rows<Todo>.self, from: rows)
        case .journal: _ = try JSONDecoder().decode(Rows<Entry>.self, from: rows)
        }
      }
      FileHandle.standardOutput.write(data + Data([10]))
    }
  }
}

import Foundation

struct CapturePlan: Decodable {
  let suggestion: Kind
  static func preview(_ text: String) throws -> Self? {
    let input = try JSONEncoder().encode([
      "action": "capturePlan", "locale": Locale.current.identifier, "body": text, "zone": TimeZone.current.identifier,
    ])
    let reply = haruCommand(input: String(decoding: input, as: UTF8.self))
    return try JSONDecoder().decode(Storage.Reply<Self>.self, from: Data(reply.utf8)).rows?.first
  }
}

struct CaptureDraft: Codable, Equatable, Identifiable {
  var id = UUID()
  var body = ""
  var title = ""
  var url = ""
  var files = [String: Data]()
  var destination: Kind?
  var append: UUID?
  var revision: Int?
  var parse = false
  var batch, prepend: Bool?
  var empty: Bool { body.isEmpty && title.isEmpty && url.isEmpty && files.isEmpty }
  var valid: Bool {
    !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !files.isEmpty
  }
  mutating func attach(_ bytes: Data, _ name: String) throws {
    guard !bytes.isEmpty,
      bytes.count + files.values.reduce(0, { $0 + $1.count }) <= 32 * 1024 * 1024
    else { throw CocoaError(.fileWriteOutOfSpace) }
    var key = name
    var i = 1
    while files[key] != nil {
      i += 1
      key = "\(i)-" + name
    }
    files[key] = bytes
  }
  func commit<T: Decodable>(_ kind: Kind, as: T.Type) throws -> T {
    var request = try Storage.Request(kind, "quickAdd")
    request.requestID = id
    request.now = Date()
    request.id = append
    request.revision = revision
    request.batch = batch
    request.prepend = prepend
    request.title = title
    request.url = url
    // A title from Notes remains visible when sent to a titleless destination.
    request.body =
      (kind == .journal || append != nil) && !title.isEmpty ? title + "\n" + body : body
    if !files.isEmpty { request.media = files }
    if kind == .tasks && append == nil && parse && batch != true && title.isEmpty {
      request.parseZone = TimeZone.current.identifier
      request.locale = Locale.current.identifier
    }
    guard let row = try Storage.perform(request, as: T.self).rows?.first else {
      throw CocoaError(.fileWriteUnknown)
    }
    notify_post(kind.scheme + ".changed")
    return row
  }
}

struct CaptureRow: Decodable, Identifiable, Equatable {
  let id: UUID
  let revision: Int
  let preview: String
}
struct CaptureQueue: Equatable {
  let kind: Kind
  let name: String
  var store: String { kind == .tasks && name != "editing" ? "Integration" : kind.rawValue }
  func list() throws -> [CaptureRow] {
    try perform("list").rows ?? []
  }
  func read(_ row: CaptureRow) throws -> CaptureDraft {
    guard let data = try perform("read", row).name else { throw CocoaError(.fileReadCorruptFile) }
    return try JSONDecoder().decode(CaptureDraft.self, from: Data(data.utf8))
  }
  func remove(_ row: CaptureRow) throws { _ = try perform("remove", row) }
  func save(_ draft: CaptureDraft, replacing row: CaptureRow? = nil) throws -> CaptureRow {
    let item = row ?? CaptureRow(id: draft.id, revision: 0, preview: "")
    let data = String(decoding: try JSONEncoder().encode(draft), as: UTF8.self)
    guard let next = try perform("save", item, data).version else {
      throw CocoaError(.fileWriteUnknown)
    }
    return CaptureRow(id: draft.id, revision: next, preview: String(draft.body.prefix(90)))
  }
  private func perform(_ command: String, _ row: CaptureRow? = nil, _ data: String? = nil) throws
    -> Storage.Reply<CaptureRow>
  {
    var request = try Storage.Request(kind, "captureDraft", captureInbox: store == "Integration")
    request.name = name
    request.command = command
    request.id = row?.id
    request.revision = row?.revision
    request.data = data
    return try Storage.perform(request, as: CaptureRow.self)
  }
}

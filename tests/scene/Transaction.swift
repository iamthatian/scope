import Foundation

// Exercise the generated Swift enum and its wire encoding with a private store.
@main struct BoardTransaction {
  static func main() throws {
    let context = HaruContext(domain: "Notes", path: ":memory:", index: nil, now: 10)
    func request(_ operation: HaruOperation) throws -> [String: Any] {
      let reply = try haruExecute(operation: operation, context: context, key: nil)
      return try JSONSerialization.jsonObject(with: reply) as! [String: Any]
    }
    let id = UUID().uuidString
    let data = #"[{"id":"\#(id)","title":"Sketch","body":"본문"}]"#
    _ = try request(.capture(data: data, names: nil, media: nil, id: nil, revision: nil))
    let put = Data(#"{"put":{"a":{"x":1,"y":2,"text":"hello"}},"positions":{},"remove":[]}"#.utf8)
    let create = HaruOperation.editBoard(id: id, revision: 1, changes: put, media: nil)
    _ = try request(create)
    do {
      _ = try request(create)
      fatalError("A stale edit succeeded")
    } catch HaruFailure.Conflict { }
    let move = Data(#"{"positions":{"a":[12,34]},"put":{},"remove":[]}"#.utf8)
    let result = try request(.editBoard(id: id, revision: 2, changes: move, media: nil))
    guard let undo = result["name"] as? String else { fatalError("Missing undo") }
    _ = try request(.reverseSelection(data: undo, names: []))
    let reply = try request(.load(version: nil))
    let rows = reply["rows"] as! [[String: Any]]
    let board = rows[0]["board"] as! [String: [String: Any]]
    precondition(board["a"]?["x"] as? Int == 1 && rows[0]["body"] as? String == "본문")
    print("PASS Swift → Rust board creation, stale edit rejection, move and undo")
  }
}

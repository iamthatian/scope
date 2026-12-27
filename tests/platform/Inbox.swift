import Foundation

@main enum TestInbox {
  static func main() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let queue = ShareInbox(root: root)
    try queue.enqueue("하루\nhttps://example.org")
    try queue.enqueue("하루\nhttps://example.org")
    precondition((try? queue.enqueue("  ")) == nil)
    precondition((try? queue.enqueue(String(repeating: "a", count: 1_048_577))) == nil)
    let urls = try queue.pending()
    precondition(urls.count == 2 && urls[0] != urls[1])
    let body = try String(contentsOf: urls[1], encoding: .utf8)
    precondition(body == "하루\nhttps://example.org")
    try FileManager.default.removeItem(at: urls[0])
    let remaining = try queue.pending()
    precondition(remaining == [urls[1]])
    print("PASS isolated draft queue, bounds and removal")
  }
}

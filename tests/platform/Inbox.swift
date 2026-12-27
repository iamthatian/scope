import CryptoKit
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
    let secured = ShareInbox(root: root, key: SymmetricKey(size: .bits256))
    let content = SharedCapture(
      text: "PRIVATE_DRAFT", source: "https://example.org", files: ["test.png": Data([1, 2, 3])])
    let id = UUID()
    try secured.enqueue(content, id: id)
    try secured.enqueue(content, id: id)
    let encrypted = try secured.pending().filter { $0.pathExtension == "sealed" }
    precondition(encrypted.count == 1)
    let raw = try Data(contentsOf: encrypted[0])
    precondition(raw.range(of: Data(content.text.utf8)) == nil)
    let opened = try secured.read(encrypted[0])
    precondition(opened == content)
    let wrong = ShareInbox(root: root, key: SymmetricKey(size: .bits256))
    precondition((try? wrong.read(encrypted[0])) == nil)
    print("PASS encrypted share retry, attachment, key isolation")
    print("PASS isolated draft queue, bounds and removal")
  }
}

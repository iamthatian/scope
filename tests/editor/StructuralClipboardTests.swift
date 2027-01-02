import AppKit

/// Exercise the shared adapter without touching the system pasteboard.
@MainActor func runStructuralClipboardTests() {
  let body = "A🌱\nCafe\u{301}"
  let all = NSRange(location: 0, length: body.utf16.count)
  for value in ["1", "NOTE", "TIP", "IMPORTANT", "WARNING", "CAUTION"] {
    let runs = [
      RichRun(kind: "quote", start: 0, length: all.length, value: value),
      RichRun(kind: "bold", start: 1, length: 2, value: "1"),
      RichRun(kind: "italic", start: 4, length: 5, value: "1"),
    ]
    let storage = NSTextStorage(attributedString: RichDocument(body: body, runs: runs, embeds: []).attributed())
    let projection = EditorProjection()
    let before = projection.publication(in: storage)
    let version = projection.session.revision
    guard let data = projection.copySlice(in: storage, range: all),
      let envelope = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let slice = envelope["slice"] as? [String: Any],
      let nodes = slice["nodes"] as? [[String: Any]], nodes.count == 1,
      nodes.first?["kind"] as? String == (value == "1" ? "blockquote" : "callout")
    else { preconditionFailure("Failed to export \(value)") }
    precondition(projection.session.revision == version)
    if value == "1" {
      // A foreign quote can carry a heading. Native quote styling would
      // discard its level, so decline before advancing the replica.
      var children = nodes[0]["children"] as! [[String: Any]]
      children[0]["kind"] = "heading"
      children[0]["level"] = 2
      var quote = nodes[0]
      quote["children"] = children
      var foreign = slice
      foreign["nodes"] = [quote]
      var payload = envelope
      payload["slice"] = foreign
      let unsupported = try! JSONSerialization.data(withJSONObject: payload)
      precondition(projection.pasteSlice(unsupported, in: storage, range: all) == nil)
      precondition(projection.session.revision == version)
    }
    guard let patch = projection.pasteSlice(data, in: storage, range: all),
      case .replace(let removed, let inserted)? = patch.identityChange
    else { preconditionFailure("Failed to paste \(value)") }
    precondition(projection.session.revision == version + 1)
    precondition(removed == before.nativeBlocks.blocks.map(\.id))
    precondition(Set(inserted).count == 2 && Set(inserted).isDisjoint(with: removed))
    storage.replaceCharacters(in: patch.range, with: patch.content)
    precondition(storage.string.utf16.elementsEqual(body.utf16))
    precondition(Set(RichDocument.runs(in: storage)) == Set(runs))
    precondition(patch.selection == NSRange(location: all.length, length: 0))
  }

  let storage = NSTextStorage(string: body, attributes: [RichRun.key("quote"): "NOTE#custom"])
  let projection = EditorProjection()
  let version = projection.session.revision
  precondition(projection.copySlice(in: storage, range: all) == nil)
  precondition(projection.copySlice(in: storage, range: NSRange(location: NSNotFound, length: 1)) == nil)
  precondition(projection.session.revision == version)
}

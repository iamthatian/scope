import AppKit

/// Exercise the shared adapter without touching the system pasteboard.
@MainActor func runStructuralClipboardTests() {
  for length in [32_767, 32_768, 32_769] {
    let text = String(repeating: "a", count: length - 4) + "🌱\u{fffc}\u{fffc}"
    let source = NSTextStorage(string: text)
    let range = NSRange(location: 0, length: length)
    let asset = HaruEmbedAttachment(embedID: "asset")
    source.addAttribute(.attachment, value: asset, range: NSRange(location: length - 2, length: 1))
    source.addAttribute(.attachment, value: HaruEmbedAttachment(embedID: "asset"),
      range: NSRange(location: length - 1, length: 1))
    let exporter = EditorProjection()
    precondition(EditorPaste.exportResources(in: source, range: range, describe: { _ in nil }) == nil)
    precondition(exporter.copySlice(in: source, range: range) == nil)
    guard let resources = EditorPaste.exportResources(in: source, range: range, describe: { _ in asset.descriptor }),
      let data = exporter.copySlice(in: source, range: range, authorized: resources)
    else { preconditionFailure("Large media export failed at \(length)") }

    let destination = NSTextStorage(string: String(repeating: "x", count: length))
    let editor = EditorProjection()
    let revision = editor.session.revision
    precondition(editor.pasteSlice(data, in: destination, range: range) == nil)
    precondition(editor.pasteSlice(data, in: destination, range: range, resolve: { _ in asset }) == nil)
    precondition(editor.session.revision == revision)
    guard let replacement = editor.pasteSlice(data, in: destination, range: range,
      resolve: { HaruEmbedAttachment(embedID: $0) }) else { preconditionFailure("Media paste failed at \(length)") }
    destination.replaceCharacters(in: replacement.range, with: replacement.content)
    precondition(destination.string == text && editor.session.revision == revision + 1)
    let first = destination.attribute(.attachment, at: length - 2, effectiveRange: nil) as? HaruEmbedAttachment
    let second = destination.attribute(.attachment, at: length - 1, effectiveRange: nil) as? HaruEmbedAttachment
    precondition(first?.embedID == "asset" && second?.embedID == "asset" && first !== second && first !== asset)
    precondition(replacement.selection == NSRange(location: length, length: 0))
  }

  // The unsupported first block must not force a full snapshot for a word
  // copied within the last paragraph of a large document.
  let prefix = String(repeating: "q", count: 84_000) + "\n"
  let long = NSTextStorage(string: prefix + "hello한🌱")
  long.addAttribute(RichRun.key("quote"), value: "NOTE#custom", range: NSRange(location: 0, length: 84_000))
  let word = NSRange(location: prefix.utf16.count, length: 5)
  long.addAttribute(RichRun.key("bold"), value: "1", range: word)
  let large = EditorProjection()
  let end = NSRange(location: long.length, length: 0)
  guard let fragment = large.copySlice(in: long, range: word),
    let patch = large.pasteSlice(fragment, in: long, range: end)
  else { preconditionFailure("Inline clipboard fit required unrelated document blocks") }
  precondition(patch.range == end && patch.content.string == "hello")
  precondition(RichDocument.runs(in: patch.content) == [RichRun(kind: "bold", start: 0, length: 5, value: "1")])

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

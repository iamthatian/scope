import AppKit
import UniformTypeIdentifiers

// RTF is a compatibility representation. AppKit can request it lazily when
// the destination actually consumes RTF. Retain only an immutable snapshot.
private final class EditorRTFProvider: NSObject, NSPasteboardItemDataProvider {
  let snapshot: NSAttributedString
  init(_ text: NSAttributedString) { snapshot = NSAttributedString(attributedString: text) }
  func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem,
                  provideDataForType type: NSPasteboard.PasteboardType) {
    let range = NSRange(location: 0, length: snapshot.length)
    if type == .rtf, let data = snapshot.rtf(from: range, documentAttributes: [:]) {
      item.setData(data, forType: type)
    }
  }
}

// All reads use an immutable, attachment-free copy. Only the serial queue
// touches the cached export. No TextKit views or live storage cross threads.
private final class PendingEditorExport: @unchecked Sendable {
  private static let queue = DispatchQueue(label: "Haru.clipboard.export", qos: .userInitiated)
  private let snapshot: NSAttributedString
  private let codec: ExtensionRegistry.ExportCodec
  private lazy var result = EditorFragmentExport(text: snapshot.string,
    runs: RichDocument.runs(in: snapshot), placements: [], codec: codec)

  init(_ snapshot: NSAttributedString, codec: @escaping ExtensionRegistry.ExportCodec) {
    self.codec = codec
    self.snapshot = snapshot
    Self.queue.async { [weak self] in _ = self?.result }
  }

  func read() -> EditorFragmentExport { Self.queue.sync { result } }
}

// Large in-process transfers need only the immutable attributed snapshot.
// Prepare v2 off the main thread. Supply individual formats on demand.
@MainActor
final class EditorClipboardProvider: NSObject, NSPasteboardItemDataProvider {
  let snapshot: NSAttributedString
  private let pending: PendingEditorExport?
  var hasObjects: Bool { pending == nil }
  private let codec: ExtensionRegistry.ExportCodec
  private lazy var export = EditorTransfer(snapshot, prepared: pending?.read(), codec: codec)

  init?(snapshot: NSAttributedString, codec: @escaping ExtensionRegistry.ExportCodec = ExtensionRegistry.standardExport) {
    self.codec = codec
    guard snapshot.length >= 32_768 else { return nil }
    let text = snapshot.string as NSString
    var cursor = 0
    // Source-backed objects are self-contained. Media and entity references
    // still need the eager transfer path to capture bytes before a cut.
    while cursor < text.length {
      let match = text.range(of: "\u{fffc}", options: .literal,
        range: NSRange(location: cursor, length: text.length - cursor))
      if match.location == NSNotFound { break }
      guard snapshot.attribute(RichRun.key("payload"), at: match.location, effectiveRange: nil) != nil,
        !(snapshot.attribute(.attachment, at: match.location, effectiveRange: nil) is HaruEmbedAttachment)
      else { return nil }
      cursor = NSMaxRange(match)
    }
    var hidden = false
    snapshot.enumerateAttribute(Formatting.syntax, in: NSRange(location: 0, length: snapshot.length),
                                options: .longestEffectiveRangeNotRequired) { value, _, stop in
      if value != nil { hidden = true; stop.pointee = true }
    }
    guard !hidden else { return nil }
    self.snapshot = NSAttributedString(attributedString: snapshot)
    // Keep any TextKit attachments on the main actor. External consumers
    // pay for serialization once, only when they request a representation.
    pending = cursor == 0 ? PendingEditorExport(self.snapshot, codec: codec) : nil
  }

  func item() -> NSPasteboardItem {
    let item = NSPasteboardItem()
    item.setDataProvider(self, forTypes: [Formatting.nativeFragmentType, Formatting.source,
      Formatting.standardMarkdown, .string, .html, .rtf])
    return item
  }

  func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem,
                  provideDataForType type: NSPasteboard.PasteboardType) {
    if Thread.isMainThread {
      MainActor.assumeIsolated { provide(item, type) }
    } else {
      DispatchQueue.main.sync { provide(item, type) }
    }
  }

  private func provide(_ item: NSPasteboardItem, _ type: NSPasteboard.PasteboardType) {
    switch type {
    case .rtf:
      if let data = snapshot.rtf(from: NSRange(location: 0, length: snapshot.length), documentAttributes: [:]) {
        item.setData(data, forType: type)
      }
    case .string: item.setString(export.plain, forType: type)
    case .html: item.setData(Data(export.html.utf8), forType: type)
    case Formatting.nativeFragmentType:
      if let data = export.native { item.setData(data, forType: type) }
    case Formatting.source, Formatting.standardMarkdown: item.setString(export.markdown, forType: type)
    default: break
    }
  }
}

// Keep Markdown editable. Rich clipboard representations omit the delimiters.
extension Formatting {
  static let nativeFragmentType = NSPasteboard.PasteboardType(HaruClipboardTypes.nativeFragmentID)
  static let source = HaruClipboardTypes.markdown
  static let standardMarkdown = HaruClipboardTypes.standardMarkdown
  static let fragmentType = HaruClipboardTypes.fragment
  static let embedsType = HaruClipboardTypes.embeds
  static let tsvType = HaruClipboardTypes.tsv
  // AppKit requires a UTI even for a custom pasteboard tag.
  private static let vscodeTag = "vscode-editor-data"
  static let vscodeDataType = NSPasteboard.PasteboardType(
    UTType(tag: vscodeTag, tagClass: UTTagClass(rawValue: "com.apple.nspboard-type"),
      conformingTo: nil)?.identifier ?? vscodeTag)

  static func clipboardItem(_ selection: NSAttributedString,
    codec: ExtensionRegistry.ExportCodec = ExtensionRegistry.standardExport) -> NSPasteboardItem {
    let board = NSPasteboardItem()
    let transfer = EditorTransfer(selection, codec: codec)
    if let native = transfer.native { board.setData(native, forType: nativeFragmentType) }
    board.setString(transfer.markdown, forType: source)
    board.setString(transfer.markdown, forType: standardMarkdown)
    board.setString(transfer.plain, forType: .string)
    if let tsv = transfer.tsv { board.setString(tsv, forType: tsvType) }
    let rich = transfer.visible
    let span = NSRange(location: 0, length: rich.length)
    if rich.length >= 32_768, transfer.fragment.embeds.isEmpty,
      !rich.string.contains("\u{fffc}") {
      board.setDataProvider(EditorRTFProvider(rich), forTypes: [.rtf])
    } else if let rtf = rich.rtf(from: span, documentAttributes: [:]) {
      board.setData(rtf, forType: .rtf)
    }
    if !transfer.fragment.embeds.isEmpty {
      let rtfdRich = NSMutableAttributedString(attributedString: selection)
      for payload in transfer.fragment.embeds.reversed() {
        guard let bytes = payload.data else { continue }
        let wrapper = FileWrapper(regularFileWithContents: bytes)
        wrapper.preferredFilename = payload.title.isEmpty ? "Attachment" : payload.title
        let stdAttachment = NSTextAttachment(fileWrapper: wrapper)
        rtfdRich.addAttribute(.attachment, value: stdAttachment, range: NSRange(location: payload.offset, length: 1))
      }
      let rtfdSpan = NSRange(location: 0, length: rtfdRich.length)
      if let rtfd = rtfdRich.rtfd(from: rtfdSpan, documentAttributes: [:]) {
        board.setData(rtfd, forType: .rtfd)
      }
    }
    board.setData(Data(transfer.html.utf8), forType: .html)
    return board
  }

  static func readNativeFragment(_ board: NSPasteboardItem) -> HaruRichClipboardFragment? {
    HaruRichClipboardFragment.decode(board.data(forType: nativeFragmentType))
  }

  static func readEmbeds(_ board: NSPasteboardItem) -> [(Int, String)] {
    guard let data = board.data(forType: embedsType),
      let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
    else { return [] }
    return list.compactMap { entry in
      guard let offset = entry["offset"] as? Int, let id = entry["id"] as? String else { return nil }
      return (offset, id)
    }
  }

  static func read(_ board: NSPasteboardItem, selectedText: String? = nil, insideCodeBlock: Bool = false) -> String? {
    if insideCodeBlock {
      return board.string(forType: .string) ?? board.string(forType: source)
    }

    var markdown = board.string(forType: source) ?? board.string(forType: standardMarkdown)
    // VS Code clipboard carries `vscode-editor-data` JSON with `{"mode": "<lang>"}`.
    if markdown == nil, let vsType = board.types.first(where: { $0 == vscodeDataType || $0.rawValue == vscodeTag }),
      let vsData = board.data(forType: vsType),
      let obj = try? JSONSerialization.jsonObject(with: vsData) as? [String: Any],
      let rawMode = obj["mode"] as? String,
      let code = board.string(forType: .string), !code.isEmpty
    {
      let mode = rawMode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      let lang = mode == "plaintext" ? "" : mode
      var maxTicks = 0, cur = 0
      for ch in code {
        if ch == "`" { cur += 1; if cur > maxTicks { maxTicks = cur } } else { cur = 0 }
      }
      let fence = String(repeating: "`", count: max(3, maxTicks + 1))
      markdown = "\(fence)\(lang)\n\(code)\n\(fence)"
    }

    return EditorTransfer.read(plain: board.string(forType: .string), uri: board.string(forType: .URL),
      selected: selectedText, fragment: board.data(forType: fragmentType), markdown: markdown,
      html: board.data(forType: .html), tsv: board.string(forType: tsvType)) {
        if let data = board.data(forType: .rtf), let rich = NSAttributedString(rtf: data, documentAttributes: nil) {
          return rich
        }
        return board.data(forType: .rtfd).flatMap { NSAttributedString(rtfd: $0, documentAttributes: nil) }
      }
  }
}

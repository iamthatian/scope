import AppKit
import UniformTypeIdentifiers

struct HaruClipboardEmbed: Codable, Equatable {
  let offset: Int
  let embedID: String
  let mediaKey: String
  let title: String
  let kindRaw: String
  let displayFraction: Double
  let data: Data?
}

struct HaruRichClipboardFragment: Codable, Equatable {
  let text: String
  let runs: [RichRun]
  let embeds: [HaruClipboardEmbed]
}

// Keep Markdown editable. Rich clipboard representations omit the delimiters.
extension Formatting {
  static let nativeFragmentType = NSPasteboard.PasteboardType("dev.ianpark.haru.native-fragment.v1")
  static let runsType = NSPasteboard.PasteboardType("dev.ianpark.haru.rich-runs.v1")
  static let source = NSPasteboard.PasteboardType("dev.ianpark.haru.markdown")
  static let standardMarkdown = NSPasteboard.PasteboardType("net.daringfireball.markdown")
  static let fragmentType = NSPasteboard.PasteboardType("dev.ianpark.haru.clipboard-fragment")
  static let embedsType = NSPasteboard.PasteboardType("dev.ianpark.haru.embeds")
  static let tsvType = NSPasteboard.PasteboardType("public.utf8-tab-separated-values-text")
  static let vscodeDataType = NSPasteboard.PasteboardType("vscode-editor-data")

  static func clipboardItem(_ selection: NSAttributedString) -> NSPasteboardItem {
    let board = NSPasteboardItem()
    let all = NSRange(location: 0, length: selection.length)
    let runs = RichDocument.runs(in: selection)

    // 1. Canonical native Scope fragment: text, semantic runs, tables, and portable attachments
    // all share `selection`'s exact UTF-16 coordinate system.
    let maxSingleEmbedBytes = 16 * 1024 * 1024
    let maxTotalEmbedBytes = 32 * 1024 * 1024
    var totalEmbedBytes = 0
    var portableEmbeds: [HaruClipboardEmbed] = []
    var legacyEmbeds: [[String: Any]] = []
    var embedPayloads: [(range: NSRange, title: String, kindRaw: String, data: Data?)] = []

    selection.enumerateAttribute(.attachment, in: all) { value, range, _ in
      if let embed = value as? HaruEmbedAttachment {
        var bytes: Data? = nil
        if embed.kindRaw != "entity",
          let raw = embed.loadData?(),
          raw.count <= maxSingleEmbedBytes,
          totalEmbedBytes + raw.count <= maxTotalEmbedBytes
        {
          bytes = raw
          totalEmbedBytes += raw.count
        }
        portableEmbeds.append(
          HaruClipboardEmbed(
            offset: range.location,
            embedID: embed.embedID,
            mediaKey: embed.mediaKey,
            title: embed.title,
            kindRaw: embed.kindRaw,
            displayFraction: embed.displayFraction,
            data: bytes
          ))
        legacyEmbeds.append(["offset": range.location, "id": embed.embedID])
        embedPayloads.append((range: range, title: embed.title, kindRaw: embed.kindRaw, data: bytes))
      }
    }

    let nativeFragment = HaruRichClipboardFragment(
      text: selection.string,
      runs: runs,
      embeds: portableEmbeds
    )
    if let data = try? JSONEncoder().encode(nativeFragment) {
      board.setData(data, forType: nativeFragmentType)
    }

    // 2. Markdown & plain-text representations generated independently from the canonical selection.
    let markdownExport = NSMutableString(string: selection.string)
    var expandedTable = false
    selection.enumerateAttribute(RichRun.key("payload"), in: all, options: .reverse) { value, range, _ in
      guard let payload = value as? String,
        selection.attribute(RichRun.key("tableHeader"), at: range.location, effectiveRange: nil) != nil,
        let table = HaruTableBlock.fromPayload(payload)
      else { return }
      expandedTable = true
      var replacement = table.toMarkdown()
      let after = NSMaxRange(range)
      if after < markdownExport.length {
        let nextChar = markdownExport.character(at: after)
        if nextChar == 10 {
          if after + 1 < markdownExport.length && markdownExport.character(at: after + 1) != 10 {
            replacement += "\n"
          }
        } else {
          replacement += "\n\n"
        }
      }
      markdownExport.replaceCharacters(in: range, with: replacement)
    }

    // Only write legacy offset-based runs/embeds when coordinates were not shifted by table expansion.
    if !expandedTable {
      if !runs.isEmpty, let data = try? JSONEncoder().encode(runs) {
        board.setData(data, forType: runsType)
      }
      if !legacyEmbeds.isEmpty, let data = try? JSONSerialization.data(withJSONObject: legacyEmbeds) {
        board.setData(data, forType: embedsType)
      }
    }

    let exportedMarkdown = (markdownExport as String)
      .replacingOccurrences(of: "\u{fffc}", with: "")
    let exportedPlain = exportedMarkdown
    board.setString(exportedMarkdown, forType: source)
    board.setString(exportedMarkdown, forType: standardMarkdown)
    board.setString(exportedPlain, forType: .string)
    if let tsv = haruTableToTsv(markdown: exportedMarkdown) {
      board.setString(tsv, forType: tsvType)
    }

    // 3. Rich external representations (RTFD with embedded attachments, RTF, and HTML with portable images).
    let rich = NSMutableAttributedString(attributedString: selection)
    selection.enumerateAttribute(syntax, in: all, options: .reverse) { value, range, _ in
      if value != nil { rich.deleteCharacters(in: range) }
    }
    let span = NSRange(location: 0, length: rich.length)
    if let rtf = rich.rtf(from: span, documentAttributes: [:]) {
      board.setData(rtf, forType: .rtf)
    }
    if !embedPayloads.isEmpty {
      let rtfdRich = NSMutableAttributedString(attributedString: selection)
      for payload in embedPayloads.reversed() {
        guard let bytes = payload.data else { continue }
        let wrapper = FileWrapper(regularFileWithContents: bytes)
        wrapper.preferredFilename = payload.title.isEmpty ? "Attachment" : payload.title
        let stdAttachment = NSTextAttachment(fileWrapper: wrapper)
        rtfdRich.addAttribute(.attachment, value: stdAttachment, range: payload.range)
      }
      let rtfdSpan = NSRange(location: 0, length: rtfdRich.length)
      if let rtfd = rtfdRich.rtfd(from: rtfdSpan, documentAttributes: [:]) {
        board.setData(rtfd, forType: .rtfd)
      }
    }
    board.setData(html(rich), forType: .html)
    return board
  }

  static func readNativeFragment(_ board: NSPasteboardItem) -> HaruRichClipboardFragment? {
    guard let data = board.data(forType: nativeFragmentType) else { return nil }
    return try? JSONDecoder().decode(HaruRichClipboardFragment.self, from: data)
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

    // Smart URL paste over selected ordinary text
    if let selected = selectedText, !selected.isEmpty {
      let candidate = board.string(forType: .URL) ?? board.string(forType: .string)
      if let candidate, let linked = haruSmartLinkPaste(url: candidate, selected: selected) {
        return linked
      }
    }

    // Structured cross-app Haru clipboard fragment (tasks, notes, journal, checklists)
    if let fragData = board.data(forType: fragmentType),
      let fragJSON = String(data: fragData, encoding: .utf8)
    {
      let req: [String: Any] = ["destination": "rich-text", "haruFragment": fragJSON]
      if let reqData = try? JSONSerialization.data(withJSONObject: req),
        let reqStr = String(data: reqData, encoding: .utf8),
        let replyData = haruPlanPaste(requestJson: reqStr).data(using: .utf8),
        let obj = try? JSONSerialization.jsonObject(with: replyData) as? [String: Any],
        let text = obj["text"] as? String, !text.isEmpty
      {
        return text
      }
    }

    if let source = board.string(forType: source) { return source }
    if let md = board.string(forType: standardMarkdown), !md.isEmpty { return md }

    // VS Code clipboard carries `vscode-editor-data` JSON with `{"mode": "<lang>"}`.
    if let vsData = board.data(forType: vscodeDataType),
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
      return "\(fence)\(lang)\n\(code)\n\(fence)"
    }

    // Spreadsheet TSV data (when HTML table isn't preferred or available)
    if let tsv = board.string(forType: tsvType), !tsv.isEmpty {
      let req: [String: Any] = ["destination": "rich-text", "tabularText": tsv]
      if let reqData = try? JSONSerialization.data(withJSONObject: req),
        let reqStr = String(data: reqData, encoding: .utf8),
        let replyData = haruPlanPaste(requestJson: reqStr).data(using: .utf8),
        let obj = try? JSONSerialization.jsonObject(with: replyData) as? [String: Any],
        let text = obj["text"] as? String, !text.isEmpty
      {
        return text
      }
    }

    // 1. Prefer HTML over RTF so pasted web/ChatGPT/Linear/Notion content preserves
    // semantic headings, paragraphs, lists, code blocks, and tables without source CSS/fonts.
    if let html = board.data(forType: .html) {
      if let result = markdown(html: html), !result.isEmpty { return result }
    }

    // 2. Fallback to RTF / RTFD when HTML is unavailable or empty.
    if let data = board.data(forType: .rtf),
      let rich = NSAttributedString(rtf: data, documentAttributes: nil)
    {
      let converted = markdown(rich)
      if !converted.isEmpty { return converted }
    } else if let data = board.data(forType: .rtfd),
      let rich = NSAttributedString(rtfd: data, documentAttributes: nil)
    {
      let converted = markdown(rich)
      if !converted.isEmpty { return converted }
    }

    if let plain = board.string(forType: .string) {
      // Detect tab-separated spreadsheet paste in plain text
      if plain.contains("\t") {
        let req: [String: Any] = ["destination": "rich-text", "plainText": plain]
        if let reqData = try? JSONSerialization.data(withJSONObject: req),
          let reqStr = String(data: reqData, encoding: .utf8),
          let replyData = haruPlanPaste(requestJson: reqStr).data(using: .utf8),
          let obj = try? JSONSerialization.jsonObject(with: replyData) as? [String: Any],
          obj["source_format"] as? String == "tabular-tsv",
          let text = obj["text"] as? String, !text.isEmpty
        {
          return text
        }
      }
      return plain
    }
    return board.string(forType: .URL)
  }
}

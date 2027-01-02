import Foundation
import UniformTypeIdentifiers
#if os(macOS)
  import AppKit
#elseif canImport(UIKit)
  import UIKit
#endif

// MARK: - Centralized Clipboard & Transfer Identifiers

enum HaruClipboardTypes {
  static let sliceID = "dev.ianpark.haru.document-slice.v3"
  static let nativeFragmentID = "dev.ianpark.haru.native-fragment.v2"
  static let fragmentID = "dev.ianpark.haru.clipboard-fragment"
  static let markdownID = "dev.ianpark.haru.markdown"
  static let standardMarkdownID = "net.daringfireball.markdown"
  static let embedsID = "dev.ianpark.haru.embeds"
  static let tsvID = "public.utf8-tab-separated-values-text"
  static let concealedID = "org.nspasteboard.ConcealedType"
  static let maxAttachmentBytes = 32 * 1024 * 1024
  static let maxBatchAttachmentBytes = 64 * 1024 * 1024
  static let maxImagePixels = 40_000_000

  #if os(macOS)
    static let fragment = NSPasteboard.PasteboardType(fragmentID)
    static let markdown = NSPasteboard.PasteboardType(markdownID)
    static let standardMarkdown = NSPasteboard.PasteboardType(standardMarkdownID)
    static let embeds = NSPasteboard.PasteboardType(embedsID)
    static let tsv = NSPasteboard.PasteboardType(tsvID)
    static let concealed = NSPasteboard.PasteboardType(concealedID)
    static let svg = NSPasteboard.PasteboardType(UTType.svg.identifier)
    static let jpeg = NSPasteboard.PasteboardType(UTType.jpeg.identifier)
    static let heic = NSPasteboard.PasteboardType(UTType.heic.identifier)
    static let webp = NSPasteboard.PasteboardType(UTType.webP.identifier)
  #endif
}

// MARK: - Async Paste Safety Context

/// Native ranges are valid only for the exact binding and revision that
/// produced them. Reject intervening edits until semantic remapping is available.
struct HaruPasteContext: Equatable {
  let operationID = UUID()
  let documentID: UUID
  let binding: UUID
  let editorRevision: UInt64
  let documentRevision: UInt64
  let selection: NSRange

  @MainActor init?(projection: EditorProjection, generation: UInt64, selection: NSRange) {
    guard let id = projection.recordID, projection.supportsEditing else { return nil }
    documentID = id
    binding = projection.bindingID
    editorRevision = generation
    documentRevision = projection.session.revision
    self.selection = selection
  }

  @MainActor func consume(_ pending: inout HaruPasteContext?, projection: EditorProjection,
    generation: UInt64, selection current: NSRange, editable: Bool) -> Bool {
    guard pending?.operationID == operationID else { return false }
    pending = nil
    return editable && projection.supportsEditing && projection.recordID == documentID
      && projection.bindingID == binding && projection.session.revision == documentRevision
      && generation == editorRevision && selection == current
  }
}

// MARK: - Versioned Structured Transfer Models (matches Rust clipboard.rs)

struct HaruTransferChecklistItem: Codable, Equatable, Sendable {
  let title: String
  var completed: Bool = false
}

struct HaruTransferTask: Codable, Equatable, Sendable {
  var localId: String = ""
  let title: String
  var description: String?
  var priority: Int64?
  var labels: [String] = []
  var taskDate: TaskDate?
  var dueDate: Double?
  var scheduledDate: Double?
  var estimate: Int64?
  var completed: Bool = false
  var recurrenceRule: String?
  var checklist: [HaruTransferChecklistItem] = []
  var children: [HaruTransferTask] = []
}

struct HaruTransferNote: Codable, Equatable, Sendable {
  var localId: String = ""
  let title: String
  var body: String = ""
  var tags: [String] = []
}

struct HaruTransferJournalEntry: Codable, Equatable, Sendable {
  var localId: String = ""
  let title: String
  var body: String = ""
}

struct HaruClipboardFragment: Codable, Equatable, Sendable {
  var version: Int = 1
  let kind: String
  var sourceApp: String?
  var projectName: String?
  var tasks: [HaruTransferTask] = []
  var notes: [HaruTransferNote] = []
  var journalEntries: [HaruTransferJournalEntry] = []
  var checklist: [HaruTransferChecklistItem] = []
  var markdown: String?
}

enum HaruPasteDestination: String, Codable, Sendable {
  case richText = "rich-text"
  case plainText = "plain-text"
  case codeBlock = "code-block"
  case tableCell = "table-cell"
  case taskTitle = "task-title"
  case taskList = "task-list"
  case checklist = "checklist"
  case noteCollection = "note-collection"
  case journalTimeline = "journal-timeline"
  case attachmentCollection = "attachment-collection"
}

enum HaruPasteMode: String, Codable, Sendable {
  case automatic = "automatic"
  case matchStyle = "match-style"
  case markdown = "markdown"
  case plainText = "plain-text"
  case link = "link"
  case attachment = "attachment"
}

struct HaruPastePlanRequest: Codable, Sendable {
  var destination: HaruPasteDestination?
  var mode: HaruPasteMode = .automatic
  var haruFragment: String?
  var html: String?
  var markdown: String?
  var plainText: String?
  var tabularText: String?
  var uri: String?
  var selectedText: String?
  var attachmentCount: Int = 0
}

struct HaruPlannedTask: Codable, Equatable, Sendable {
  let title: String
  let description: String?
  let priority: Int64?
  let labels: [String]?
  let taskDate: TaskDate?
  let dueDate: Double?
  let scheduledDate: Double?
  let estimate: Int64?
  let completed: Bool?
  let recurrenceRule: String?
  let checklist: [HaruTransferChecklistItem]?
  let children: [HaruPlannedTask]?
}

struct HaruPastePlan: Codable, Equatable, Sendable {
  let action: String
  let text: String?
  let sourceFormat: String?
  let alternatives: [String]?
  let title: String?
  let notes: [HaruTransferNote]?
  let notesText: String?
  let body: String?
  let tasks: [HaruPlannedTask]?
  let totalCount: Int?
  let needsConfirmation: Bool?
  let projectName: String?
  let items: [HaruTransferChecklistItem]?
  let count: Int?

  enum CodingKeys: String, CodingKey {
    case action, text, alternatives, title, body, tasks, items, count
    case sourceFormat = "source_format"
    case totalCount = "total_count"
    case needsConfirmation = "needs_confirmation"
    case projectName = "project_name"
    case notes
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    action = try c.decode(String.self, forKey: .action)
    text = try c.decodeIfPresent(String.self, forKey: .text)
    sourceFormat = try c.decodeIfPresent(String.self, forKey: .sourceFormat)
    alternatives = try c.decodeIfPresent([String].self, forKey: .alternatives)
    title = try c.decodeIfPresent(String.self, forKey: .title)
    body = try c.decodeIfPresent(String.self, forKey: .body)
    tasks = try c.decodeIfPresent([HaruPlannedTask].self, forKey: .tasks)
    totalCount = try c.decodeIfPresent(Int.self, forKey: .totalCount)
    needsConfirmation = try c.decodeIfPresent(Bool.self, forKey: .needsConfirmation)
    projectName = try c.decodeIfPresent(String.self, forKey: .projectName)
    items = try c.decodeIfPresent([HaruTransferChecklistItem].self, forKey: .items)
    count = try c.decodeIfPresent(Int.self, forKey: .count)
    if let arr = try? c.decodeIfPresent([HaruTransferNote].self, forKey: .notes) {
      notes = arr
      notesText = nil
    } else if let str = try? c.decodeIfPresent(String.self, forKey: .notes) {
      notes = nil
      notesText = str
    } else {
      notes = nil
      notesText = nil
    }
  }

  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(action, forKey: .action)
    try c.encodeIfPresent(text, forKey: .text)
    try c.encodeIfPresent(sourceFormat, forKey: .sourceFormat)
    try c.encodeIfPresent(alternatives, forKey: .alternatives)
    try c.encodeIfPresent(title, forKey: .title)
    try c.encodeIfPresent(body, forKey: .body)
    try c.encodeIfPresent(tasks, forKey: .tasks)
    try c.encodeIfPresent(totalCount, forKey: .totalCount)
    try c.encodeIfPresent(needsConfirmation, forKey: .needsConfirmation)
    try c.encodeIfPresent(projectName, forKey: .projectName)
    try c.encodeIfPresent(items, forKey: .items)
    try c.encodeIfPresent(count, forKey: .count)
    if let notes {
      try c.encode(notes, forKey: .notes)
    } else if let notesText {
      try c.encode(notesText, forKey: .notes)
    }
  }
}

// MARK: - Rust-Backed Clipboard Planner

enum HaruClipboardPlanner {
  static func plan(_ request: HaruPastePlanRequest) -> HaruPastePlan? {
    guard let data = try? JSONEncoder().encode(request),
      let json = String(data: data, encoding: .utf8)
    else { return nil }
    let reply = haruPlanPaste(requestJson: json)
    guard let replyData = reply.data(using: .utf8) else { return nil }
    return try? JSONDecoder().decode(HaruPastePlan.self, from: replyData)
  }

  static func tableToTSV(_ markdown: String) -> String? {
    haruTableToTsv(markdown: markdown)
  }

  static func smartLink(url: String, selected: String) -> String? {
    haruSmartLinkPaste(url: url, selected: selected)
  }

  static func safePasteURL(_ value: String) -> String? {
    // The existing bridge exposes Rust's is_safe_url only through smart-link
    // paste. A fixed eligible label tests the URL independently of the rich
    // selection, which may contain brackets and paragraph boundaries.
    guard smartLink(url: value, selected: "label") != nil else { return nil }
    return value.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  static func sanitizeFilename(_ name: String) -> String {
    haruSanitizeFilename(name: name)
  }

  static func validateFragment(_ json: String) -> Bool {
    haruValidateClipboardFragment(fragmentJson: json)
  }
}

// MARK: - Native Platform Clipboard Adapter

@MainActor
enum HaruClipboard {
  #if os(macOS)
    /// Returns true when the key window's first responder is an active native text editor/field.
    /// Prevents list-level clipboard commands from stealing ⌘C / ⌘V from focused text inputs.
    static var isEditingTextInput: Bool {
      guard let responder = NSApp.keyWindow?.firstResponder else { return false }
      return responder is NSTextView || responder is NSTextField
    }
  #endif

  static func writeFragment(
    _ fragment: HaruClipboardFragment,
    plainText: String,
    markdown: String? = nil,
    html: Data? = nil,
    privateCopy: Bool = false
  ) {
    let encoded = (try? JSONEncoder().encode(fragment)).flatMap { String(data: $0, encoding: .utf8) }
    let md = markdown ?? plainText
    let tsv = HaruClipboardPlanner.tableToTSV(md)

    #if os(macOS)
      let item = NSPasteboardItem()
      item.setString(plainText, forType: .string)
      item.setString(md, forType: HaruClipboardTypes.standardMarkdown)
      if let encoded, let data = encoded.data(using: .utf8) {
        item.setData(data, forType: HaruClipboardTypes.fragment)
      }
      if let html {
        item.setData(html, forType: .html)
      }
      if let tsv {
        item.setString(tsv, forType: HaruClipboardTypes.tsv)
      }
      if privateCopy {
        item.setData(Data(), forType: HaruClipboardTypes.concealed)
      }
      let board = NSPasteboard.general
      board.clearContents()
      board.writeObjects([item])
    #elseif canImport(UIKit)
      var payload: [String: Any] = [
        UTType.utf8PlainText.identifier: plainText,
        HaruClipboardTypes.standardMarkdownID: Data(md.utf8),
      ]
      if let encoded {
        payload[HaruClipboardTypes.fragmentID] = Data(encoded.utf8)
      }
      if let html {
        payload[UTType.html.identifier] = html
      }
      if let tsv {
        payload[HaruClipboardTypes.tsvID] = Data(tsv.utf8)
      }
      if privateCopy {
        UIPasteboard.general.setItems(
          [payload],
          options: [
            .localOnly: true,
            .expirationDate: Date().addingTimeInterval(120),
          ]
        )
      } else {
        UIPasteboard.general.items = [payload]
      }
    #endif
  }

  static func readSnapshot(
    destination: HaruPasteDestination,
    mode: HaruPasteMode = .automatic,
    selectedText: String? = nil
  ) -> HaruPastePlanRequest {
    var req = HaruPastePlanRequest(
      destination: destination,
      mode: mode,
      selectedText: selectedText
    )
    #if os(macOS)
      let board = NSPasteboard.general
      if let item = board.pasteboardItems?.first {
        if let fragData = item.data(forType: HaruClipboardTypes.fragment),
          let frag = String(data: fragData, encoding: .utf8)
        {
          req.haruFragment = frag
        }
        if let md = item.string(forType: HaruClipboardTypes.markdown)
          ?? item.string(forType: HaruClipboardTypes.standardMarkdown)
        {
          req.markdown = md
        }
        if let htmlData = item.data(forType: .html),
          let html = String(data: htmlData, encoding: .utf8)
        {
          req.html = html
        }
        if let tsv = item.string(forType: HaruClipboardTypes.tsv) {
          req.tabularText = tsv
        }
        req.plainText = item.string(forType: .string)
        if let urlStr = item.string(forType: .URL) {
          req.uri = urlStr
        }
      }
      let fileURLs =
        (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
          as? [URL]) ?? []
      if !fileURLs.isEmpty {
        req.attachmentCount = fileURLs.count
      } else if board.availableType(from: [
        HaruClipboardTypes.svg, .png, .tiff, .pdf, HaruClipboardTypes.jpeg, HaruClipboardTypes.heic, HaruClipboardTypes.webp,
      ]) != nil {
        req.attachmentCount = 1
      }
    #elseif canImport(UIKit)
      let board = UIPasteboard.general
      if let fragData = board.data(forPasteboardType: HaruClipboardTypes.fragmentID),
        let frag = String(data: fragData, encoding: .utf8)
      {
        req.haruFragment = frag
      }
      if let mdData = board.data(forPasteboardType: HaruClipboardTypes.markdownID)
        ?? board.data(forPasteboardType: HaruClipboardTypes.standardMarkdownID),
        let md = String(data: mdData, encoding: .utf8)
      {
        req.markdown = md
      }
      if let htmlData = board.data(forPasteboardType: UTType.html.identifier),
        let html = String(data: htmlData, encoding: .utf8)
      {
        req.html = html
      }
      if let tsvData = board.data(forPasteboardType: HaruClipboardTypes.tsvID),
        let tsv = String(data: tsvData, encoding: .utf8)
      {
        req.tabularText = tsv
      }
      req.plainText = board.string
      if let url = board.url {
        req.uri = url.absoluteString
      }
      if board.hasImages {
        req.attachmentCount = max(1, board.images?.count ?? 1)
      }
    #endif
    return req
  }

  #if os(macOS)
    static func readFiles(_ urls: [URL]) throws -> [(Data, String)] {
      var remaining = HaruClipboardTypes.maxBatchAttachmentBytes
      return try urls.map { url in
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        let limit = min(remaining, HaruClipboardTypes.maxAttachmentBytes)
        guard values.isRegularFile == true, let size = values.fileSize, size > 0, size <= limit
        else { throw CocoaError(.fileReadTooLarge) }
        let bytes = try Data(contentsOf: url)
        guard !bytes.isEmpty, bytes.count <= limit else { throw CocoaError(.fileReadTooLarge) }
        remaining -= bytes.count
        return (bytes, HaruClipboardPlanner.sanitizeFilename(url.lastPathComponent))
      }
    }

    /// Reads all valid file URLs or image/PDF representations from the macOS pasteboard,
    /// enforcing per-file and batch size limits and filename sanitization.
    static func readMacAttachments(from board: NSPasteboard = .general) -> [(Data, String)] {
      if let urls = board.readObjects(
        forClasses: [NSURL.self],
        options: [.urlReadingFileURLsOnly: true]
      ) as? [URL], !urls.isEmpty {
        return (try? readFiles(urls)) ?? []
      }

      let typedMedia: [(NSPasteboard.PasteboardType, String)] = [
        (HaruClipboardTypes.svg, "Image.svg"),
        (.png, "Image.png"),
        (HaruClipboardTypes.jpeg, "Image.jpg"),
        (HaruClipboardTypes.heic, "Image.heic"),
        (HaruClipboardTypes.webp, "Image.webp"),
        (.pdf, "Document.pdf"),
      ]
      for (type, fallbackName) in typedMedia {
        if let bytes = board.data(forType: type),
          bytes.count <= HaruClipboardTypes.maxAttachmentBytes
        {
          return [(bytes, fallbackName)]
        }
      }
      if board.string(forType: .string) == nil,
        let bytes = board.data(forType: .tiff),
        bytes.count <= HaruClipboardTypes.maxAttachmentBytes
      {
        return [(bytes, "Image.tiff")]
      }
      return []
    }
  #endif

  /// Durably materializes file or image data from `NSItemProvider`s before temporary
  /// system file representations are deleted when the completion handler returns.
  static func loadItemProviderAttachments(
    _ providers: [NSItemProvider],
    maxFileBytes: Int = HaruClipboardTypes.maxAttachmentBytes
  ) async -> [(Data, String)] {
    var results: [(Data, String)] = []
    var totalBytes = 0
    let candidateTypes: [UTType] = [.image, .pdf, .movie, .audio, .data]

    for provider in providers {
      guard let matchedType = candidateTypes.first(where: {
        provider.hasItemConformingToTypeIdentifier($0.identifier)
      }) else { continue }

      let suggestedName = provider.suggestedName
      let loaded: (Data, String)? = await withCheckedContinuation { continuation in
        provider.loadFileRepresentation(forTypeIdentifier: matchedType.identifier) { url, _ in
          guard let url,
            let bytes = try? Data(contentsOf: url, options: .mappedIfSafe),
            bytes.count <= maxFileBytes
          else {
            continuation.resume(returning: nil)
            return
          }
          let suggested = suggestedName ?? url.lastPathComponent
          let ext = url.pathExtension
          let baseName: String
          if !ext.isEmpty && !(suggested as NSString).pathExtension.lowercased().elementsEqual(ext.lowercased()) {
            baseName = "\(suggested).\(ext)"
          } else {
            baseName = suggested
          }
          continuation.resume(returning: (bytes, HaruClipboardPlanner.sanitizeFilename(baseName)))
        }
      }
      if let (data, name) = loaded, totalBytes + data.count <= HaruClipboardTypes.maxBatchAttachmentBytes {
        totalBytes += data.count
        results.append((data, name))
      }
    }
    return results
  }
}

// Capture the selected UTF-16 span once. Only explicit transfer operations load media.
// The semantic representation can be prepared without touching a native
// view. Both synchronous and promised transfers validate through Rust.
struct EditorFragmentExport: Sendable {
  let fragment: HaruRichClipboardFragment
  let data: Data?
  let output: FragmentRepresentations?

  init(text: String, runs: [RichRun], placements: [HaruClipboardEmbed],
       codec: ExtensionRegistry.ExportCodec = ExtensionRegistry.standardExport) {
    fragment = HaruRichClipboardFragment(text: text, runs: runs, embeds: placements)
    data = try? JSONEncoder().encode(fragment)
    output = data.flatMap(codec)
  }
}

@MainActor struct EditorTransfer {
  // A successful v2 export already validated these exact bytes. Keep only
  // one bounded, media-free entry for an immediate internal cut and paste.
  fileprivate static var lastExport: (data: Data, fragment: HaruRichClipboardFragment)?
  let fragment: HaruRichClipboardFragment
  let native: Data?
  let markdown: String
  let plain: String
  let html: String
  let tsv: String?
  let visible: NSAttributedString

  init(_ selection: NSAttributedString, prepared: EditorFragmentExport? = nil,
       codec: ExtensionRegistry.ExportCodec = ExtensionRegistry.standardExport) {
    let all = NSRange(location: 0, length: selection.length)
    let runs = prepared?.fragment.runs ?? RichDocument.runs(in: selection)
    var placements: [HaruClipboardEmbed] = []
    var remaining = 32 * 1024 * 1024
    if prepared == nil {
      selection.enumerateAttribute(.attachment, in: all) { value, range, _ in
        guard let embed = value as? HaruEmbedAttachment else { return }
        var bytes: Data?
        if remaining > 0, embed.kindRaw != "entity", let data = embed.loadData?(),
          data.count <= min(16 * 1024 * 1024, remaining)
        {
          bytes = data
          remaining -= data.count
        }
        placements.append(HaruClipboardEmbed(offset: range.location, embedID: embed.embedID,
          mediaKey: embed.mediaKey, title: embed.title, kindRaw: embed.kindRaw,
          displayFraction: embed.displayFraction, data: bytes))
      }
    }
    let export = prepared ?? EditorFragmentExport(text: selection.string, runs: runs, placements: placements, codec: codec)
    fragment = export.fragment
    let data = export.data
    let output = export.output
    let rich: NSAttributedString
    if prepared != nil {
      // The snapshot provider already excluded hidden syntax and attachments.
      rich = selection
    } else {
      let stripped = NSMutableAttributedString(attributedString: selection)
      selection.enumerateAttribute(Formatting.syntax, in: all, options: .reverse) { value, range, _ in
        if value != nil { stripped.deleteCharacters(in: range) }
      }
      rich = stripped
    }
    // Source selections with hidden delimiters must re-enter through Markdown.
    native = output != nil && (rich.length == selection.length || !placements.isEmpty) ? data : nil
    Self.lastExport = nil
    if let native, selection.length >= 32_768, native.count <= 4 * 1024 * 1024, placements.isEmpty {
      Self.lastExport = (native, fragment)
    }
    visible = rich
    if let output, !runs.isEmpty || !placements.isEmpty || fragment.richBlocks.blocks.contains(where: { $0.kind == .list }) {
      markdown = output.markdown
      plain = output.plain
      html = output.html
      tsv = output.tsv
    } else {
      // Source mode retains literal Markdown and uses TextKit's visible styling.
      markdown = selection.string.replacingOccurrences(of: "\u{fffc}", with: "")
      plain = rich.string.replacingOccurrences(of: "\u{fffc}", with: "")
      html = Formatting.visualHTML(rich).replacingOccurrences(of: "\u{fffc}", with: "")
      tsv = markdown.contains("|") ? haruTableToTsv(markdown: markdown) : nil
    }
  }

  static func read(plain: String?, uri: String?, selected: String?, fragment: Data?,
    markdown: String?, html: Data?, tsv: String?, rtf: () -> NSAttributedString?) -> String?
  {
    if fragment == nil, markdown == nil, let plain, RichDocument.prefersRendererSource(plain) {
      return plain
    }
    let request = HaruPastePlanRequest(destination: .richText,
      haruFragment: fragment.flatMap { String(data: $0, encoding: .utf8) },
      html: html.flatMap { $0.count <= 2 * 1024 * 1024 ? String(data: $0, encoding: .utf8) : nil },
      markdown: markdown, plainText: plain, tabularText: tsv, uri: uri, selectedText: selected)
    let plan = HaruClipboardPlanner.plan(request)
    if let text = plan?.text, plan?.sourceFormat != "plain-text", !text.isEmpty { return text }
    if let rich = rtf(), rich.length > 0 { return Formatting.markdown(rich) }
    return plan?.text ?? plain
  }
}

extension HaruRichClipboardFragment {
  @MainActor static func decode(_ data: Data?) -> Self? {
    if let data, let cached = EditorTransfer.lastExport, data == cached.data {
      EditorTransfer.lastExport = nil
      return cached.fragment
    }
    guard let data, data.count <= HaruClipboardTypes.maxBatchAttachmentBytes,
      let json = String(data: data, encoding: .utf8), haruValidateRichFragment(fragmentJson: json)
    else { return nil }
    return try? JSONDecoder().decode(Self.self, from: data)
  }

  @MainActor func attributed(resolve: (HaruClipboardEmbed) -> HaruEmbedAttachment?) -> NSMutableAttributedString {
    let part = RichDocument(body: text, runs: runs, embeds: [], renderObjects: false).attributed()
    for embed in embeds.reversed() {
      let span = NSRange(location: embed.offset, length: 1)
      if let attachment = resolve(embed), !attachment.isUnavailable {
        part.addAttribute(.attachment, value: attachment, range: span)
      } else {
        part.replaceCharacters(in: span, with: NSAttributedString(string: embed.title))
      }
    }
    return part
  }
}

// Keep board-specific decoding lazy. A paste in code never imports a file or
// evaluates a rich fragment, and a selected label wins over a copied URL's styling.
@MainActor enum EditorPaste {
  case rich(NSAttributedString)
  case text(String)
  case attachments([(Data, String)])
  case handled
  case fallback

  static func canReference(_ id: String) -> Bool {
    guard let ref = EntityRef.fromEmbedID(id) else { return true }
    let target = EntityEmbedStore.shared.snapshot(for: ref)
    return !target.locked && !target.trashed && !target.unavailable
  }

  // Check live access before any promised or immediate representation can
  // read bytes, titles or fallback text. Entity transfer uses its own codec.
  static func exportResources(in storage: NSAttributedString, range: NSRange,
    describe: ((String) -> HaruEmbedDescriptor?)?
  ) -> [String: String]? {
    var resources: [String: String] = [:]
    var denied = false
    storage.enumerateAttribute(.attachment, in: range) { value, _, stop in
      guard let embed = value as? HaruEmbedAttachment else { return }
      guard !embed.isUnavailable, canReference(embed.embedID),
        let current = describe?(embed.embedID), !current.isUnavailable,
        current.embedID == embed.embedID, current.mediaKey == embed.mediaKey || embed.kindRaw == "entity"
      else {
        denied = true
        stop.pointee = true
        return
      }
      if embed.kindRaw != "entity" { resources[embed.embedID] = current.mediaKey }
    }
    return denied ? nil : resources
  }

  static func insideFence(_ text: String, at offset: Int) -> Bool {
    let ns = text as NSString
    let prefix = ns.substring(to: min(offset, ns.length))
    var fence: (Character, Int)?
    for line in prefix.components(separatedBy: "\n") {
      let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
      guard let mark = trimmed.first, mark == "`" || mark == "~" else { continue }
      let count = trimmed.prefix { $0 == mark }.count
      guard count >= 3 else { continue }
      if let (open, length) = fence {
        if open == mark, count >= length, count == trimmed.count { fence = nil }
      } else {
        fence = (mark, count)
      }
    }
    return fence != nil
  }

  static func resolve(_ embed: HaruClipboardEmbed,
    local: ((String) -> HaruEmbedAttachment?)?,
    importEmbed: ((HaruClipboardEmbed) -> HaruEmbedAttachment?)?
  ) -> HaruEmbedAttachment? {
    guard canReference(embed.embedID) else { return nil }
    if let existing = local?(embed.embedID), !existing.isUnavailable,
      existing.embedID == embed.embedID,
      existing.kindRaw == "entity" || existing.mediaKey == embed.mediaKey { return existing }
    return importEmbed?(embed)
  }

  static func richText(_ value: String, extensions: ExtensionRegistry, embeds: [DocumentEmbed],
    local: ((String) -> HaruEmbedAttachment?)?, configure: (HaruEmbedAttachment) -> Void
  ) -> NSAttributedString {
    let document = extensions.paste?(value, embeds)
      ?? RichDocument(body: value, runs: [], embeds: embeds, renderObjects: false)
    let part = document.attributed()
    for embed in document.embeds where embed.offset >= 0 && embed.offset < part.length {
      guard part.mutableString.character(at: embed.offset) == 0xfffc, canReference(embed.id),
        let attachment = local?(embed.id), !attachment.isUnavailable else { continue }
      configure(attachment)
      part.addAttribute(.attachment, value: attachment, range: NSRange(location: embed.offset, length: 1))
    }
    return part
  }

  /// Preserve the destination's semantic runs only. Never transfer a native
  /// attachment, object payload or view styling from a neighboring glyph.
  static func literal(_ value: String, in storage: NSAttributedString, selection: NSRange) -> NSAttributedString {
    let location = selection.location
    guard location >= 0, location <= storage.length else { return NSAttributedString(string: value) }
    if case .code(let language) = RichDocument.insertionContext(in: storage, at: location) {
      return NSAttributedString(string: value, attributes: [RichRun.key("fence"): language])
    }
    let part = NSMutableAttributedString(string: value)
    let run = (value as NSString).rangeOfCharacter(from: .newlines)
    let count = min(run.location, part.length)
    guard count > 0, storage.length > 0 else { return part }
    let text = storage.string as NSString
    let prior = location > 0 && text.character(at: location - 1) != 10
    let sample = prior ? location - 1 : location
    guard sample < storage.length, text.character(at: sample) != 0xfffc,
      storage.attribute(HaruBlockSentinel.attributeKey, at: sample, effectiveRange: nil) == nil else { return part }
    let span = NSRange(location: 0, length: count)
    for kind in ["heading", "quote", "bold", "italic", "strike", "underline", "highlight", "code", "superscript"] {
      let key = RichRun.key(kind)
      guard let mark = storage.attribute(key, at: sample, effectiveRange: nil) as? String else { continue }
      if kind != "heading" && kind != "quote" && prior && location < storage.length &&
        text.character(at: location) != 10 &&
        storage.attribute(key, at: location, effectiveRange: nil) as? String != mark { continue }
      part.addAttribute(key, value: mark, range: span)
    }
    return part
  }

  // A rich label is already document content. Keep its exact UTF-16 text,
  // compatible marks and object instances instead of reparsing it as Markdown.
  private static func linking(_ url: String, in storage: NSAttributedString,
    selection: NSRange) -> EditorPaste
  {
    let part = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: selection))
    let text = part.string as NSString
    let separators = CharacterSet.newlines.union(CharacterSet(charactersIn: "\u{fffc}"))
    var start = 0
    var changed = false
    while start < part.length {
      let rest = NSRange(location: start, length: part.length - start)
      let boundary = text.rangeOfCharacter(from: separators, range: rest).location
      let end = min(boundary, part.length)
      let offset = selection.location + start
      let content = ListProjection.at(offset, in: storage)?.contentStart ?? offset
      let lower = max(offset, content)
      if lower < selection.location + end {
        let range = NSRange(location: lower, length: selection.location + end - lower)
        storage.enumerateAttributes(in: range) { attrs, span, _ in
          guard attrs[.attachment] == nil, attrs[HaruBlockSentinel.attributeKey] == nil,
            attrs[RichRun.key("code")] == nil, attrs[RichRun.key("fence")] == nil,
            attrs[RichRun.key("payload")] == nil, attrs[RichRun.key("url")] as? String != url
          else { return }
          part.addAttribute(RichRun.key("url"), value: url,
            range: NSRange(location: span.location - selection.location, length: span.length))
          changed = true
        }
      }
      start = end + 1
    }
    return changed ? .rich(part) : .handled
  }

  static func route(
    extensions: ExtensionRegistry, storage: NSAttributedString, selection: NSRange, rich: Bool,
    plain: String?, uri: String?, markdown: @autoclosure () -> String?,
    native: @autoclosure () -> Data?,
    resolve: (HaruClipboardEmbed) -> HaruEmbedAttachment?,
    copiedEmbeds: @autoclosure () -> [DocumentEmbed] = [],
    local: ((String) -> HaruEmbedAttachment?)? = nil,
    configure: (HaruEmbedAttachment) -> Void = { _ in },
    attachments: () -> [(Data, String)],
    readText: (String?) -> String?
  ) -> EditorPaste {
    if rich, case .code(let language) = RichDocument.insertionContext(in: storage, at: selection.location) {
      guard let raw = plain ?? markdown() else { return .handled }
      return .rich(NSAttributedString(string: raw, attributes: [RichRun.key("fence"): language]))
    }
    if !rich, insideFence(storage.string, at: selection.location) {
      guard let raw = plain ?? markdown() else { return .handled }
      return .text(raw)
    }
    let selected = selection.length > 0 ? (storage.string as NSString).substring(with: selection) : nil
    if let selected, let url = uri ?? plain {
      if rich {
        // A visible URL remains an ordinary replacement, as in source mode.
        if let target = HaruClipboardPlanner.safePasteURL(url),
          HaruClipboardPlanner.safePasteURL(selected) == nil {
          return linking(target, in: storage, selection: selection)
        }
      } else if let link = HaruClipboardPlanner.smartLink(url: url, selected: selected) {
        return .text(link)
      }
    }
    if rich, let fragment = HaruRichClipboardFragment.decode(native()) {
      guard fragment.embeds.allSatisfy({ canReference($0.embedID) }) else { return .handled }
      return .rich(fragment.attributed(resolve: resolve))
    }
    let files = attachments()
    if !files.isEmpty { return .attachments(files) }
    guard let value = readText(selected) else { return .fallback }
    guard rich else { return .text(value) }
    let part = richText(value, extensions: extensions, embeds: copiedEmbeds(), local: local, configure: configure)
    if part.length > 0, part.string.utf16.elementsEqual(value.utf16), !value.contains("\u{fffc}") {
      var hasRuns = false
      part.enumerateAttributes(in: NSRange(location: 0, length: part.length)) { attributes, _, stop in
        if !attributes.isEmpty { hasRuns = true; stop.pointee = true }
      }
      if !hasRuns { return .rich(literal(value, in: storage, selection: selection)) }
    }
    return .rich(part)
  }
}

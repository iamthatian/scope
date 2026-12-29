import Foundation
import UniformTypeIdentifiers
#if os(macOS)
  import AppKit
#elseif canImport(UIKit)
  import UIKit
#endif

// MARK: - Centralized Clipboard & Transfer Identifiers

enum HaruClipboardTypes {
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
    static let jpeg = NSPasteboard.PasteboardType(UTType.jpeg.identifier)
    static let heic = NSPasteboard.PasteboardType(UTType.heic.identifier)
    static let webp = NSPasteboard.PasteboardType(UTType.webP.identifier)
  #endif
}

// MARK: - Async Paste Safety Context

struct HaruPasteContext: Sendable, Equatable {
  let operationID: UUID
  let documentID: UUID
  let editorRevision: Int64
  let selectionLocation: Int
  let selectionLength: Int

  init(
    operationID: UUID = UUID(),
    documentID: UUID,
    editorRevision: Int64,
    selection: NSRange
  ) {
    self.operationID = operationID
    self.documentID = documentID
    self.editorRevision = editorRevision
    self.selectionLocation = selection.location
    self.selectionLength = selection.length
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
        .png, .tiff, .pdf, HaruClipboardTypes.jpeg, HaruClipboardTypes.heic, HaruClipboardTypes.webp,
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
    /// Reads all valid file URLs or image/PDF representations from the macOS pasteboard,
    /// enforcing per-file and batch size limits and filename sanitization.
    static func readMacAttachments(from board: NSPasteboard = .general) -> [(Data, String)] {
      var results: [(Data, String)] = []
      var totalBytes = 0

      if let urls = board.readObjects(
        forClasses: [NSURL.self],
        options: [.urlReadingFileURLsOnly: true]
      ) as? [URL], !urls.isEmpty {
        for url in urls where url.isFileURL {
          guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
            values.isRegularFile == true
          else { continue }
          if let size = values.fileSize, size > HaruClipboardTypes.maxAttachmentBytes { continue }
          guard let bytes = try? Data(contentsOf: url, options: .mappedIfSafe),
            bytes.count <= HaruClipboardTypes.maxAttachmentBytes,
            totalBytes + bytes.count <= HaruClipboardTypes.maxBatchAttachmentBytes
          else { continue }
          totalBytes += bytes.count
          results.append((bytes, HaruClipboardPlanner.sanitizeFilename(url.lastPathComponent)))
        }
        return results
      }

      let typedMedia: [(NSPasteboard.PasteboardType, String)] = [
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

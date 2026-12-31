import Foundation
#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Unified search match across both flat document text and collapsed structured blocks
/// (tables, equations, diagrams, and media/bookmark attachment titles).
struct BlockSearchMatch: Equatable, Sendable {
  enum Target: Equatable, Sendable {
    case text(NSRange)
    case tableCell(tableOffset: Int, row: Int, column: Int, localRange: NSRange)
    case objectSource(objectOffset: Int, kind: SemanticBlocks.Kind, localRange: NSRange)
    case embedTitle(embedOffset: Int, title: String, localRange: NSRange)
  }

  let target: Target

  /// Highlightable/scrollable UTF-16 range in the host `NSTextStorage`.
  var documentRange: NSRange {
    switch target {
    case .text(let range): return range
    case .tableCell(let offset, _, _, _): return NSRange(location: offset, length: 1)
    case .objectSource(let offset, _, _): return NSRange(location: offset, length: 1)
    case .embedTitle(let offset, _, _): return NSRange(location: offset, length: 1)
    }
  }
}

/// Searches the logical document (stripping any view-only trailing sentinel) AND every
/// collapsed structured object (`HaruTableBlock` cells, `equation` LaTeX source,
/// `diagram` Mermaid/TikZ source, and `HaruEmbedAttachment` titles) in document order.
@MainActor enum BlockSearchIndex {
  struct Options: Equatable, Sendable {
    var caseSensitive: Bool = false
    var wholeWord: Bool = false
    var regularExpression: Bool = false
  }

  static func search(
    query: String,
    in storage: NSAttributedString,
    options: Options = Options()
  ) -> Result<[BlockSearchMatch], Error> {
    guard !query.isEmpty else { return .success([]) }
    let logicalLen = HaruBlockSentinel.logicalLength(of: storage)
    guard logicalLen > 0 else { return .success([]) }

    let regex: NSRegularExpression
    do {
      let pattern: String
      if options.regularExpression {
        pattern = query
      } else {
        let escaped = NSRegularExpression.escapedPattern(for: query)
        pattern = options.wholeWord ? "\\b\(escaped)\\b" : escaped
      }
      var rxOpts: NSRegularExpression.Options = []
      if !options.caseSensitive { rxOpts.insert(.caseInsensitive) }
      regex = try NSRegularExpression(pattern: pattern, options: rxOpts)
    } catch {
      return .failure(error)
    }

    let fullText: String
    if let textStorage = storage as? NSTextStorage {
      fullText = HaruBlockSentinel.logicalString(of: textStorage)
    } else {
      fullText = (storage.string as NSString).substring(with: NSRange(location: 0, length: logicalLen))
    }

    var matches: [BlockSearchMatch] = []

    // 1. Flat document text matches (prose, headings, lists, quotes/callouts, code blocks).
    let textHits = regex.matches(in: fullText, options: [], range: NSRange(location: 0, length: logicalLen))
    for hit in textHits where hit.range.length > 0 {
      matches.append(BlockSearchMatch(target: .text(hit.range)))
    }

    // 2. Collapsed structured objects at `\u{fffc}` offsets (tables, equations, diagrams).
    let payloadKey = RichRun.key("payload")
    storage.enumerateAttribute(payloadKey, in: NSRange(location: 0, length: logicalLen), options: []) { value, span, _ in
      guard let value else { return }
      let offset = span.location
      if let table = HaruTablePayload.table(in: value) {
        // Row 0 = header, rows 1...N = body rows.
        let allRows = [table.header] + table.rows
        for (rowIdx, row) in allRows.enumerated() {
          for (colIdx, cell) in row.cells.enumerated() {
            let cellText = cell.text
            guard !cellText.isEmpty else { continue }
            let cellLen = (cellText as NSString).length
            for hit in regex.matches(in: cellText, options: [], range: NSRange(location: 0, length: cellLen))
              where hit.range.length > 0
            {
              matches.append(BlockSearchMatch(
                target: .tableCell(tableOffset: offset, row: rowIdx, column: colIdx, localRange: hit.range)
              ))
            }
          }
        }
      } else if let raw = value as? String,
        let source = try? JSONDecoder().decode(String.self, from: Data(raw.utf8)),
        !source.isEmpty
      {
        let kind = BlockSchema.kind(at: offset, in: storage, logicalLength: logicalLen)
        let srcLen = (source as NSString).length
        for hit in regex.matches(in: source, options: [], range: NSRange(location: 0, length: srcLen))
          where hit.range.length > 0
        {
          matches.append(BlockSearchMatch(
            target: .objectSource(objectOffset: offset, kind: kind, localRange: hit.range)
          ))
        }
      }
    }

    // 3. Embedded attachment / bookmark titles.
    storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: logicalLen), options: []) { value, span, _ in
      guard let embed = value as? HaruEmbedAttachment, !embed.title.isEmpty else { return }
      let titleLen = (embed.title as NSString).length
      for hit in regex.matches(in: embed.title, options: [], range: NSRange(location: 0, length: titleLen))
        where hit.range.length > 0
      {
        matches.append(BlockSearchMatch(
          target: .embedTitle(embedOffset: span.location, title: embed.title, localRange: hit.range)
        ))
      }
    }

    // Sort all matches stably in document order.
    matches.sort { a, b in
      if a.documentRange.location != b.documentRange.location {
        return a.documentRange.location < b.documentRange.location
      }
      return a.documentRange.length < b.documentRange.length
    }
    return .success(matches)
  }
}

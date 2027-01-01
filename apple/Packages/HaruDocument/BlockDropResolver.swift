import Foundation
#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Canonical visual-block grouping and single-gap drag-and-drop resolution.
///
/// Instead of resolving drop targets against raw `NSString.lineRange` (which causes
/// empty `\n` lines between blocks to produce two competing drop placements and
/// requires manual newline splicing), `BlockDropResolver` groups multi-line containers
/// (`quote`/callout, `fence`/code) into non-splittable visual blocks and collapses
/// empty lines between blocks into a single canonical inter-block gap.
@MainActor enum BlockDropResolver {
  struct VisualBlock: Equatable {
    /// Full UTF-16 range in the logical document (including trailing `\n` if present).
    let range: NSRange
    /// Content range excluding any trailing `\n`.
    let contentRange: NSRange
    let isEmpty: Bool
    let isAtomic: Bool
    let containerKey: String?
  }

  struct DropGap: Equatable {
    /// Canonical insertion offset in the logical document (`0...logicalLength`).
    let insertionOffset: Int
    /// Visual Y coordinate for the horizontal insertion guide.
    let guideY: CGFloat
    /// Gap index in `0...visibleBlocks.count`.
    let gapIndex: Int
  }

  /// Partitions `0..<logicalLength` into canonical visual blocks, grouping contiguous
  /// multi-line `quote` (callout) and `fence` (code) blocks into single units.
  static func visualBlocks(in storage: NSAttributedString, logicalLength: Int) -> [VisualBlock] {
    guard logicalLength > 0 else { return [] }
    let text = (storage as? NSTextStorage)?.mutableString ?? (storage.string as NSString)
    let limit = min(logicalLength, text.length)
    var lines: [VisualBlock] = []
    var cursor = 0
    while cursor < limit {
      let rawLine = text.lineRange(for: NSRange(location: cursor, length: 0))
      let clampedEnd = min(NSMaxRange(rawLine), limit)
      let line = NSRange(location: rawLine.location, length: max(0, clampedEnd - rawLine.location))
      guard line.length > 0 else { break }
      let endsNL = text.character(at: NSMaxRange(line) - 1) == 10
      let contentLen = endsNL ? line.length - 1 : line.length
      let content = NSRange(location: line.location, length: contentLen)
      let isEmpty = contentLen == 0
      let isAtomic: Bool
      let container: String?
      if !isEmpty {
        let hasAttachment = storage.attribute(.attachment, at: line.location, effectiveRange: nil) != nil
          && contentLen == 1
        let hasRule = storage.attribute(RichRun.key("rule"), at: line.location, effectiveRange: nil) != nil
        isAtomic = hasAttachment || hasRule
        if storage.attribute(RichRun.key("fence"), at: line.location, effectiveRange: nil) != nil {
          container = "fence"
        } else if storage.attribute(RichRun.key("quote"), at: line.location, effectiveRange: nil) != nil {
          container = "quote"
        } else {
          container = nil
        }
      } else {
        isAtomic = false
        if storage.attribute(RichRun.key("fence"), at: line.location, effectiveRange: nil) != nil {
          container = "fence"
        } else if storage.attribute(RichRun.key("quote"), at: line.location, effectiveRange: nil) != nil {
          container = "quote"
        } else {
          container = nil
        }
      }
      if let container, let last = lines.last, last.containerKey == container {
        let merged = NSRange(
          location: last.range.location,
          length: NSMaxRange(line) - last.range.location
        )
        let mergedContent = NSRange(
          location: merged.location,
          length: endsNL ? merged.length - 1 : merged.length
        )
        lines[lines.count - 1] = VisualBlock(
          range: merged, contentRange: mergedContent,
          isEmpty: last.isEmpty && isEmpty, isAtomic: false, containerKey: container
        )
      } else {
        lines.append(VisualBlock(
          range: line, contentRange: content,
          isEmpty: isEmpty, isAtomic: isAtomic, containerKey: container
        ))
      }
      cursor = NSMaxRange(line)
    }
    return lines
  }

  /// Resolves a pointer Y coordinate to a single canonical inter-block gap,
  /// deduplicating empty lines between non-empty blocks so each gap has exactly
  /// one placement. Returns `nil` if the drop would be a no-op relative to `sourceBlock`.
  static func resolveDropGap(
    at pointY: CGFloat,
    sourceBlock: NSRange,
    in storage: NSAttributedString,
    logicalLength: Int,
    rectForRange: (NSRange) -> CGRect?
  ) -> DropGap? {
    let all = visualBlocks(in: storage, logicalLength: logicalLength)
    guard !all.isEmpty else { return nil }

    var rects: [(block: VisualBlock, rect: CGRect)] = []
    rects.reserveCapacity(all.count)
    for block in all where !block.isEmpty {
      if let rect = rectForRange(block.contentRange.length > 0 ? block.contentRange : block.range) {
        rects.append((block, rect))
      }
    }
    guard !rects.isEmpty else { return nil }

    // Determine gap index in 0...rects.count by comparing pointY against block midpoints.
    // Empty blocks are not independent anchors: a contiguous run of blank lines
    // resolves to the single canonical gap between its surrounding non-empty blocks.
    var gapIndex = rects.count
    for (idx, item) in rects.enumerated() {
      if pointY < item.rect.midY {
        gapIndex = idx
        break
      }
    }

    // Reject no-op placements immediately before or after the dragged source block.
    if let sourceIndex = rects.firstIndex(where: {
      NSIntersectionRange($0.block.range, sourceBlock).length > 0
    }) {
      if gapIndex == sourceIndex || gapIndex == sourceIndex + 1 {
        return nil
      }
    }

    let insertionOffset: Int
    let guideY: CGFloat
    if gapIndex == 0 {
      insertionOffset = rects[0].block.range.location
      guideY = rects[0].rect.minY
    } else if gapIndex == rects.count {
      insertionOffset = min(logicalLength, NSMaxRange(rects[rects.count - 1].block.range))
      guideY = rects[rects.count - 1].rect.maxY
    } else {
      let prev = rects[gapIndex - 1]
      let next = rects[gapIndex]
      // Canonical insertion offset is the start of the following non-empty block
      // (after any intervening empty spacer lines, collapsing them cleanly).
      insertionOffset = next.block.range.location
      guideY = (prev.rect.maxY + next.rect.minY) * 0.5
    }

    return DropGap(insertionOffset: insertionOffset, guideY: guideY, gapIndex: gapIndex)
  }

  // MARK: - Semantic node resolution

  /// A semantic visible block candidate for structural drag-and-drop.
  struct SemanticBlock: Equatable, Sendable {
    let nodeID: String
    let range: NSRange
    let isEmpty: Bool
  }

  enum SemanticPlacement: Equatable, Sendable {
    case before
    case after
  }

  /// A drop resolved against stable semantic node anchors rather than raw text
  /// offsets. `targetNodeID` + `placement` maps directly to Rust `MoveAnchor`.
  struct SemanticDropGap: Equatable, Sendable {
    let targetNodeID: String
    let placement: SemanticPlacement
    let guideY: CGFloat
    let gapIndex: Int
    let insertionOffset: Int
  }

  /// Resolves a pointer Y coordinate to one canonical semantic drop gap.
  ///
  /// Empty ordinary paragraphs remain valid semantic nodes and typing positions,
  /// but they are never independent drop anchors: consecutive blank lines between
  /// two non-empty blocks resolve to exactly one insertion gap, so only one
  /// insertion indicator is ever shown around blank lines.
  static func resolveSemanticDropGap(
    at pointY: CGFloat,
    sourceNodeID: String?,
    blocks: [SemanticBlock],
    rectForNode: (String) -> CGRect?
  ) -> SemanticDropGap? {
    var anchors: [(block: SemanticBlock, rect: CGRect)] = []
    anchors.reserveCapacity(blocks.count)
    for block in blocks where !block.isEmpty {
      if let rect = rectForNode(block.nodeID) {
        anchors.append((block, rect))
      }
    }
    guard !anchors.isEmpty else { return nil }

    var gapIndex = anchors.count
    for (idx, item) in anchors.enumerated() {
      if pointY < item.rect.midY {
        gapIndex = idx
        break
      }
    }

    if let sourceNodeID, let sourceIndex = anchors.firstIndex(where: { $0.block.nodeID == sourceNodeID }) {
      if gapIndex == sourceIndex || gapIndex == sourceIndex + 1 {
        return nil
      }
    }

    if gapIndex == 0 {
      return SemanticDropGap(
        targetNodeID: anchors[0].block.nodeID,
        placement: .before,
        guideY: anchors[0].rect.minY,
        gapIndex: gapIndex,
        insertionOffset: anchors[0].block.range.location
      )
    }
    if gapIndex == anchors.count {
      let last = anchors[anchors.count - 1]
      return SemanticDropGap(
        targetNodeID: last.block.nodeID,
        placement: .after,
        guideY: last.rect.maxY,
        gapIndex: gapIndex,
        insertionOffset: NSMaxRange(last.block.range)
      )
    }
    let prev = anchors[gapIndex - 1]
    let next = anchors[gapIndex]
    return SemanticDropGap(
      targetNodeID: next.block.nodeID,
      placement: .before,
      guideY: (prev.rect.maxY + next.rect.minY) * 0.5,
      gapIndex: gapIndex,
      insertionOffset: next.block.range.location
    )
  }

  /// Computes per-tick vertical auto-scroll delta (in points, positive = scroll down
  /// toward later document content, negative = scroll up toward earlier content) when
  /// a drag pointer approaches or passes the top/bottom edge of a scroll clip view.
  static func autoScrollDelta(
    pointerYInClip: CGFloat,
    clipHeight: CGFloat,
    isFlipped: Bool,
    edgeZone: CGFloat = 56,
    maxSpeed: CGFloat = 22
  ) -> CGFloat {
    guard clipHeight > 0, edgeZone > 0, maxSpeed > 0 else { return 0 }
    let distFromTop = isFlipped ? pointerYInClip : (clipHeight - pointerYInClip)
    let distFromBottom = isFlipped ? (clipHeight - pointerYInClip) : pointerYInClip
    if distFromTop < edgeZone {
      let t = min(1.35, max(0, (edgeZone - distFromTop) / edgeZone))
      return -(maxSpeed * (0.12 + 0.88 * t * t))
    }
    if distFromBottom < edgeZone {
      let t = min(1.35, max(0, (edgeZone - distFromBottom) / edgeZone))
      return maxSpeed * (0.12 + 0.88 * t * t)
    }
    return 0
  }

  /// Plans an atomic single-transaction `EditorReplacement` that moves a block-level
  /// attachment/line (`sourceBlock`) to `destination` without duplicating newlines
  /// or leaving orphaned empty lines around the moved block.
  static func planMoveBlock(
    sourceBlock: NSRange,
    to destination: Int,
    in storage: NSAttributedString,
    logicalLength: Int,
    newlineAttributes: [NSAttributedString.Key: Any]
  ) -> EditorReplacement? {
    let text = (storage as? NSTextStorage)?.mutableString ?? (storage.string as NSString)
    let limit = min(logicalLength, text.length)
    guard sourceBlock.location >= 0, NSMaxRange(sourceBlock) <= limit,
      destination >= 0, destination <= limit,
      destination < sourceBlock.location || destination > NSMaxRange(sourceBlock)
    else { return nil }

    let sourceEndsNL = sourceBlock.length > 0
      && text.character(at: NSMaxRange(sourceBlock) - 1) == 10
    let contentRange = NSRange(
      location: sourceBlock.location,
      length: sourceEndsNL ? sourceBlock.length - 1 : sourceBlock.length
    )
    guard contentRange.length > 0 else { return nil }

    let media = storage.attributedSubstring(from: contentRange)
    let newline = NSAttributedString(string: "\n", attributes: newlineAttributes)
    // Moving a block to EOF must preserve the document's original trailing-newline
    // convention: documents ending with a newline keep one after the moved block,
    // while documents without a trailing newline stay without one.
    let documentEndsWithNewline = limit > 0 && text.character(at: limit - 1) == 10

    let movingDown = destination > sourceBlock.location
    // If moving down and the source was the last line (no trailing \n), include
    // the preceding \n in the removal so we don't leave a dangling blank line.
    var removal = sourceBlock
    if !sourceEndsNL && sourceBlock.location > 0 && text.character(at: sourceBlock.location - 1) == 10 {
      removal = NSRange(location: sourceBlock.location - 1, length: sourceBlock.length + 1)
    }

    let affectedStart = min(destination, removal.location)
    let affectedEnd = max(NSMaxRange(removal), destination)
    let affected = NSRange(location: affectedStart, length: affectedEnd - affectedStart)
    let edit = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: affected))

    // Remove source from affected slice.
    let localRemoval = NSRange(location: removal.location - affected.location, length: removal.length)
    edit.deleteCharacters(in: localRemoval)

    // Compute insertion offset inside `edit`.
    let insertAt = movingDown ? edit.length : 0
    if movingDown {
      if edit.length > 0 && (edit.string as NSString).character(at: edit.length - 1) != 10 {
        edit.append(newline)
      }
      let mediaStart = edit.length
      edit.append(media)
      // A following block always needs a newline separator; at EOF the separator
      // is retained only when the original document ended with a newline.
      if destination < limit || documentEndsWithNewline {
        edit.append(newline)
      }
      let caret = NSRange(location: affected.location + mediaStart, length: media.length)
      return EditorReplacement(affected, edit, selection: caret)
    } else {
      let insertion = NSMutableAttributedString(attributedString: media)
      if edit.length > 0 {
        insertion.append(newline)
      }
      edit.insert(insertion, at: insertAt)
      let caret = NSRange(location: affected.location, length: media.length)
      return EditorReplacement(affected, edit, selection: caret)
    }
  }

  // MARK: - Native semantic block classification (shared macOS / iOS)

  /// Resolved structural block at a native offset. `blockRange` is the node's
  /// own visible lines; `moveRange` also includes nested descendants (list
  /// subtrees) or the complete heading section through the next heading of
  /// equal or higher rank. Blank/whitespace-only ordinary paragraphs return
  /// `nil` (no handle) while remaining valid typing positions in storage.
  struct StructuralBlock: Equatable, Sendable {
    let kind: SemanticBlocks.Kind
    let blockRange: NSRange
    let moveRange: NSRange
    let moveUnit: BlockSchema.MoveUnit
    let dragSource: BlockSchema.StructuralDragSource
  }

  static func logicalLineRange(at offset: Int, in text: NSString, logicalLength: Int) -> NSRange {
    let clamped = max(0, min(offset, logicalLength))
    if clamped == logicalLength {
      if logicalLength == 0 { return NSRange(location: 0, length: 0) }
      if text.character(at: logicalLength - 1) == 10 {
        return NSRange(location: logicalLength, length: 0)
      }
      let raw = text.lineRange(for: NSRange(location: logicalLength - 1, length: 0))
      return NSRange(location: raw.location, length: min(NSMaxRange(raw), logicalLength) - raw.location)
    }
    let raw = text.lineRange(for: NSRange(location: clamped, length: 0))
    return NSRange(location: raw.location, length: min(NSMaxRange(raw), logicalLength) - raw.location)
  }

  private static func listMarkerInfo(in line: NSRange, text: NSString) -> (indent: Int, isMarker: Bool)? {
    let endsNL = line.length > 0 && NSMaxRange(line) <= text.length
      && text.character(at: NSMaxRange(line) - 1) == 10
    let contentEnd = NSMaxRange(line) - (endsNL ? 1 : 0)
    guard contentEnd > line.location else { return nil }
    var i = line.location
    var spaces = 0
    while i < contentEnd {
      let ch = text.character(at: i)
      if ch == 32 { spaces += 1; i += 1 }
      else if ch == 9 { spaces += 2; i += 1 }
      else { break }
    }
    guard i < contentEnd else { return nil }
    let first = text.character(at: i)
    if first == 0x2022 || first == 0x2610 || first == 0x2611 {
      if i + 1 < contentEnd && text.character(at: i + 1) == 32 {
        return (spaces / 2, true)
      }
    }
    if first >= 48 && first <= 57 {
      var j = i
      while j < contentEnd, text.character(at: j) >= 48, text.character(at: j) <= 57 { j += 1 }
      if j + 1 < contentEnd, text.character(at: j) == 46, text.character(at: j + 1) == 32 {
        return (spaces / 2, true)
      }
    }
    return (spaces / 2, false)
  }

  private static func headingSectionRange(
    startingAt line: NSRange, level: Int, text: NSString, storage: NSAttributedString, logicalLength: Int
  ) -> NSRange {
    var end = NSMaxRange(line)
    var cursor = end
    while cursor < logicalLength {
      let next = logicalLineRange(at: cursor, in: text, logicalLength: logicalLength)
      guard next.length > 0 else { break }
      if next.location < storage.length,
        let nextLevelStr = storage.attribute(RichRun.key("heading"), at: next.location, effectiveRange: nil) as? String,
        let nextLevel = Int(nextLevelStr), nextLevel <= level
      {
        break
      }
      end = NSMaxRange(next)
      cursor = end
    }
    return NSRange(location: line.location, length: end - line.location)
  }

  private static func listSubtreeRange(
    startingAt line: NSRange, indent: Int, text: NSString, logicalLength: Int
  ) -> NSRange {
    var end = NSMaxRange(line)
    var cursor = end
    while cursor < logicalLength {
      let next = logicalLineRange(at: cursor, in: text, logicalLength: logicalLength)
      guard next.length > 0, let info = listMarkerInfo(in: next, text: text) else { break }
      // Only deeper-indented lines belong to this item's subtree (nested list items
      // or indented continuations). Equal/lower indentation starts a sibling item
      // or a following block and must not be swallowed into the list move.
      if info.indent > indent {
        end = NSMaxRange(next)
        cursor = end
        continue
      }
      break
    }
    return NSRange(location: line.location, length: end - line.location)
  }

  /// Enumerates non-overlapping selectable structural units in document order.
  /// Each heading unit spans its complete section; list/container units include
  /// nested descendants. Empty ordinary paragraphs are skipped as drag sources.
  static func structuralUnits(
    in storage: NSAttributedString, logicalLength: Int, isEditable: Bool = true
  ) -> [StructuralBlock] {
    guard logicalLength > 0 else { return [] }
    let text = (storage as? NSTextStorage)?.mutableString ?? (storage.string as NSString)
    var result: [StructuralBlock] = []
    var cursor = 0
    while cursor < logicalLength {
      let line = logicalLineRange(at: cursor, in: text, logicalLength: logicalLength)
      guard line.length > 0 else { break }
      if let block = structuralBlock(
        at: line.location, in: storage, logicalLength: logicalLength, isEditable: isEditable)
      {
        if result.last?.blockRange.location != block.blockRange.location {
          result.append(block)
        }
        cursor = max(cursor + 1, NSMaxRange(block.moveRange))
      } else {
        cursor = max(cursor + 1, NSMaxRange(line))
      }
    }
    return result
  }

  /// Computes a structural move one unit up or down for touch/context-menu
  /// interactions, returning the destination offset accepted by `planMoveBlock`.
  static func adjacentMoveDestination(
    for source: StructuralBlock,
    direction: Int, // -1 = up, +1 = down
    in storage: NSAttributedString,
    logicalLength: Int
  ) -> Int? {
    let units = structuralUnits(in: storage, logicalLength: logicalLength)
    guard let idx = units.firstIndex(where: { $0.blockRange == source.blockRange || NSLocationInRange(source.blockRange.location, $0.moveRange) }) else {
      return nil
    }
    if direction < 0 {
      guard idx > 0 else { return nil }
      return units[idx - 1].blockRange.location
    }
    guard idx + 1 < units.count else { return nil }
    return idx + 2 < units.count ? units[idx + 2].blockRange.location : logicalLength
  }

  /// Classifies the structural block containing `offset` using native semantic
  /// attributes (fence, quote, table, heading, rule, list markers, attachments).
  /// Suppresses handles for empty and whitespace-only ordinary paragraphs.
  static func structuralBlock(
    at offset: Int,
    in storage: NSAttributedString,
    logicalLength: Int,
    isEditable: Bool = true
  ) -> StructuralBlock? {
    guard logicalLength > 0, isEditable else { return nil }
    let text = (storage as? NSTextStorage)?.mutableString ?? (storage.string as NSString)
    let line = logicalLineRange(at: offset, in: text, logicalLength: logicalLength)
    let hasNL = line.length > 0 && NSMaxRange(line) <= text.length
      && text.character(at: NSMaxRange(line) - 1) == 10
    let contentRange = NSRange(location: line.location, length: max(0, line.length - (hasNL ? 1 : 0)))
    let trimmed = contentRange.length > 0
      ? text.substring(with: contentRange).trimmingCharacters(in: .whitespacesAndNewlines)
      : ""
    let attrLoc = line.location < storage.length ? line.location : nil

    func clamp(_ range: NSRange) -> NSRange {
      let loc = min(max(0, range.location), logicalLength)
      let len = min(max(0, range.length), logicalLength - loc)
      return NSRange(location: loc, length: len)
    }
    func attrSpan(_ key: String) -> NSRange {
      var span = line
      if let attrLoc {
        _ = storage.attribute(RichRun.key(key), at: attrLoc, longestEffectiveRange: &span,
          in: NSRange(location: 0, length: storage.length))
      }
      return clamp(span)
    }

    var kind: SemanticBlocks.Kind
    var moveUnit: BlockSchema.MoveUnit
    var blockRange = clamp(line)
    var moveRange = blockRange
    var tag = "node"

    if let attrLoc,
      storage.attribute(RichRun.key("fence"), at: attrLoc, effectiveRange: nil) != nil,
      storage.attribute(RichRun.key("payload"), at: attrLoc, effectiveRange: nil) == nil
    {
      let span = attrSpan("fence")
      kind = .code
      moveUnit = .node
      blockRange = span
      moveRange = span
    } else if let attrLoc,
      storage.attribute(RichRun.key("tableHeader"), at: attrLoc, effectiveRange: nil) != nil
        || storage.attribute(RichRun.key("tableRow"), at: attrLoc, effectiveRange: nil) != nil
        || (storage.attribute(RichRun.key("payload"), at: attrLoc, effectiveRange: nil) != nil
          && text.character(at: attrLoc) == 0xFFFC)
    {
      kind = .table
      moveUnit = .node
    } else if let attrLoc,
      storage.attribute(RichRun.key("quote"), at: attrLoc, effectiveRange: nil) != nil
    {
      let span = attrSpan("quote")
      kind = .quote
      moveUnit = .subtree
      blockRange = span
      moveRange = span
      tag = "subtree"
    } else if let attrLoc,
      let levelStr = storage.attribute(RichRun.key("heading"), at: attrLoc, effectiveRange: nil) as? String,
      let level = Int(levelStr)
    {
      kind = .heading
      moveUnit = .outlineSection
      blockRange = clamp(line)
      moveRange = clamp(headingSectionRange(
        startingAt: line, level: level, text: text, storage: storage, logicalLength: logicalLength))
      tag = "section"
    } else if let attrLoc, trimmed == "\u{fffc}",
      storage.attribute(.attachment, at: attrLoc, effectiveRange: nil) != nil
    {
      kind = .media
      moveUnit = .node
      blockRange = clamp(line)
      moveRange = blockRange
    } else if let attrLoc,
      storage.attribute(RichRun.key("rule"), at: attrLoc, effectiveRange: nil) != nil
    {
      kind = .divider
      moveUnit = .node
    } else if let info = listMarkerInfo(in: line, text: text), info.isMarker {
      kind = .list
      moveUnit = .subtree
      blockRange = clamp(line)
      moveRange = clamp(listSubtreeRange(
        startingAt: line, indent: info.indent, text: text, logicalLength: logicalLength))
      tag = "subtree"
    } else {
      kind = .paragraph
      moveUnit = .node
      guard !trimmed.isEmpty else { return nil }
    }

    guard BlockSchema.isHandleEligible(
      kind: kind, text: trimmed, isEditable: isEditable, hasConflictingInteraction: false),
      moveRange.length > 0
    else { return nil }
    let id = "native-\(tag)-\(blockRange.location)"
    let source: BlockSchema.StructuralDragSource
    switch moveUnit {
    case .outlineSection: source = .section(id)
    case .subtree: source = .subtree(id)
    case .node, .none: source = .node(id)
    }
    return StructuralBlock(
      kind: kind, blockRange: blockRange, moveRange: moveRange, moveUnit: moveUnit, dragSource: source)
  }
}

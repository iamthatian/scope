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
    for block in all {
      if let rect = rectForRange(block.contentRange.length > 0 ? block.contentRange : block.range) {
        rects.append((block, rect))
      }
    }
    guard !rects.isEmpty else { return nil }

    // Determine gap index in 0...rects.count by comparing pointY against block midpoints.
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
      // Canonical insertion offset is the start of the following visual block
      // (after any intervening empty spacer lines, collapsing them cleanly).
      insertionOffset = next.block.range.location
      guideY = (prev.rect.maxY + next.rect.minY) * 0.5
    }

    return DropGap(insertionOffset: insertionOffset, guideY: guideY, gapIndex: gapIndex)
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
      if destination < limit {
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
}

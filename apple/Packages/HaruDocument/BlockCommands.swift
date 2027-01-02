import Foundation
#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Shared structural block-container keyboard commands (macOS AppKit & iOS UIKit).
///
/// Implements ProseMirror/Linear-style container entry/exit semantics (`liftEmptyBlock`,
/// clean callout/code exit on Enter and clean re-entry on Backspace from an adjacent
/// empty paragraph) while operating on logical document coordinates (excluding any
/// view-only trailing-break sentinel).
@MainActor enum BlockCommands {
  /// Handles `Return` inside a `quote` (callout/blockquote) container.
  ///
  /// - When caret is on an **empty trailing line** inside a multi-line callout (including
  ///   at EOF right after `\n`), lifts that empty line out of the callout: removes the
  ///   trailing blank line from the callout box and places the caret on a clean sibling
  ///   plain paragraph below it (zero `quote` leak, zero extra height inside the callout).
  /// - When caret is on the **only line** of an empty callout, unwraps the callout into
  ///   a plain paragraph at the same offset.
  static func calloutReturn(
    in storage: NSAttributedString,
    logicalLength: Int,
    selection: NSRange,
    bodyAttributes: [NSAttributedString.Key: Any]
  ) -> EditorReplacement? {
    guard selection.length == 0, selection.location >= 0, selection.location <= logicalLength else {
      return nil
    }
    let text = (storage as? NSTextStorage)?.mutableString ?? (storage.string as NSString)
    let limit = min(logicalLength, text.length)
    let quoteKey = RichRun.key("quote")

    // Case A: Caret at EOF right after a `\n` whose preceding line is inside a quote.
    // This happens when user typed inside a callout at EOF, pressed Enter once (creating
    // a trailing empty paragraph inside the callout), and now presses Enter a second time.
    if selection.location == limit, limit > 0, text.character(at: limit - 1) == 10 {
      // Check if the trailing newline itself carries `quote` (meaning we're still inside
      // the callout's trailing empty paragraph).
      let prevCharQuote = storage.attribute(quoteKey, at: limit - 1, effectiveRange: nil) != nil
      guard prevCharQuote,
        storage.attribute(RichRun.key("tableHeader"), at: limit - 1, effectiveRange: nil) == nil,
        storage.attribute(RichRun.key("tableRow"), at: limit - 1, effectiveRange: nil) == nil
      else { return nil }
      let sep = NSAttributedString(string: "\n", attributes: bodyAttributes)
      let lineBeforeNL = text.lineRange(for: NSRange(location: limit - 1, length: 0))
      let lineBeforeIsEmpty = lineBeforeNL.length == 1 && text.character(at: lineBeforeNL.location) == 10
      if lineBeforeIsEmpty {
        // Empty trailing line followed by EOF `\n`: collapse to a single plain separator `\n`
        // if preceded by another line, or unwrap if this is the only line in the callout.
        if lineBeforeNL.location > 0 && text.character(at: lineBeforeNL.location - 1) == 10 {
          let replaceRange = NSRange(location: lineBeforeNL.location - 1, length: 2)
          return EditorReplacement(replaceRange, sep, selection: NSRange(location: replaceRange.location + 1, length: 0))
        }
        return EditorReplacement(lineBeforeNL, NSAttributedString(string: "", attributes: bodyAttributes), selection: NSRange(location: lineBeforeNL.location, length: 0))
      }
      // Preceding line is populated (e.g. "Hello\n" with caret on the empty trailing paragraph at EOF).
      // Strip `quote` from the terminating `\n` so the callout ends cleanly on "Hello" and the caret
      // sits on a sibling plain paragraph — matching mid-document double-Return behavior.
      let replaceRange = NSRange(location: limit - 1, length: 1)
      return EditorReplacement(replaceRange, sep, selection: NSRange(location: limit, length: 0))
    }

    guard selection.location < limit else { return nil }
    let rawLine = text.lineRange(for: selection)
    let lineEnd = min(NSMaxRange(rawLine), limit)
    let line = NSRange(location: rawLine.location, length: max(0, lineEnd - rawLine.location))
    guard line.location == selection.location,
      storage.attribute(quoteKey, at: line.location, effectiveRange: nil) != nil,
      storage.attribute(RichRun.key("tableHeader"), at: line.location, effectiveRange: nil) == nil,
      storage.attribute(RichRun.key("tableRow"), at: line.location, effectiveRange: nil) == nil
    else { return nil }

    let endsNL = line.length > 0 && text.character(at: NSMaxRange(line) - 1) == 10
    let contentLen = endsNL ? line.length - 1 : line.length
    guard contentLen == 0 else { return nil }

    // Empty line inside a quote!
    // Check if preceded by another quote line.
    let prevIsQuote = line.location > 0
      && storage.attribute(quoteKey, at: line.location - 1, effectiveRange: nil) != nil
    let nextIsQuote = NSMaxRange(line) < limit
      && storage.attribute(quoteKey, at: NSMaxRange(line), effectiveRange: nil) != nil

    if prevIsQuote && !nextIsQuote {
      // Lift empty trailing line out of the callout: remove the quote attribute from
      // this line (and from the preceding line's terminating `\n` so the callout box
      // stops cleanly on the last content line!).
      let part = NSMutableAttributedString(string: endsNL ? "\n" : "", attributes: bodyAttributes)
      if line.location > 0 && text.character(at: line.location - 1) == 10 {
        let replaceRange = NSRange(location: line.location - 1, length: 1 + line.length)
        let out = NSMutableAttributedString(string: "\n", attributes: bodyAttributes)
        out.append(part)
        return EditorReplacement(
          replaceRange, out,
          selection: NSRange(location: replaceRange.location + 1, length: 0)
        )
      }
      return EditorReplacement(line, part, selection: NSRange(location: line.location, length: 0))
    }

    // Single-line empty callout or middle empty line: unwrap this line to plain paragraph.
    let part = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: line))
    part.removeAttribute(quoteKey, range: NSRange(location: 0, length: part.length))
    part.removeAttribute(RichRun.key("blockId"), range: NSRange(location: 0, length: part.length))
    for (k, v) in bodyAttributes {
      part.addAttribute(k, value: v, range: NSRange(location: 0, length: part.length))
    }
    return EditorReplacement(line, part, selection: selection)
  }

  /// Handles `Backspace` at callout / code-block boundaries.
  ///
  /// - At offset 0 of the first line of a `quote`, unwraps that line to plain paragraph.
  /// - At offset 0 of an **empty paragraph immediately following a `quote` or `fence`**
  ///   (matching Linear Clip 3), deletes the empty paragraph and places the caret cleanly
  ///   at the end of the preceding container's last line without fusing the next block
  ///   into the container.
  /// - At offset 0 of an empty single-line `fence` (code block), converts it to a plain paragraph.
  static func containerBackspace(
    in storage: NSAttributedString,
    logicalLength: Int,
    selection: NSRange,
    bodyAttributes: [NSAttributedString.Key: Any]
  ) -> EditorReplacement? {
    guard selection.length == 0, selection.location >= 0, selection.location <= logicalLength else {
      return nil
    }
    let text = (storage as? NSTextStorage)?.mutableString ?? (storage.string as NSString)
    let limit = min(logicalLength, text.length)
    let quoteKey = RichRun.key("quote")
    let fenceKey = RichRun.key("fence")

    // Case 1: Caret at offset 0 of an empty paragraph immediately following a callout or code block.
    let isAtLineStart: Bool
    let currentLine: NSRange
    let currentLineEmpty: Bool
    if selection.location == limit {
      isAtLineStart = limit > 0 && text.character(at: limit - 1) == 10
      currentLine = NSRange(location: limit, length: 0)
      currentLineEmpty = isAtLineStart
    } else {
      let raw = text.lineRange(for: selection)
      let end = min(NSMaxRange(raw), limit)
      currentLine = NSRange(location: raw.location, length: max(0, end - raw.location))
      isAtLineStart = selection.location == currentLine.location
      let endsNL = currentLine.length > 0 && text.character(at: NSMaxRange(currentLine) - 1) == 10
      currentLineEmpty = (endsNL ? currentLine.length - 1 : currentLine.length) == 0
    }

    // Empty slash headings store their style on the paragraph separator.
    if isAtLineStart, currentLineEmpty, currentLine.length == 1,
      storage.attribute(RichRun.key("heading"), at: selection.location, effectiveRange: nil) != nil {
      return EditorReplacement(currentLine, NSAttributedString(string: "\n", attributes: bodyAttributes),
        selection: selection)
    }

    // H05: Backspace at offset 0 of a heading preceded by a non-heading paragraph joins
    // into one uniform paragraph (stripping the heading block attribute while preserving
    // inline marks such as bold/italic/link so the merged paragraph is never half-heading).
    if isAtLineStart, !currentLineEmpty, selection.location > 0, selection.location < limit,
      storage.attribute(RichRun.key("heading"), at: selection.location, effectiveRange: nil) != nil,
      text.character(at: selection.location - 1) == 10
    {
      let prevNL = selection.location - 1
      let prevLineStart = prevNL > 0
        ? text.lineRange(for: NSRange(location: prevNL - 1, length: 0)).location
        : 0
      let prevHasHeading = prevLineStart < prevNL
        && storage.attribute(RichRun.key("heading"), at: prevLineStart, effectiveRange: nil) != nil
      if !prevHasHeading {
        let joined = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: currentLine))
        let fullJoined = NSRange(location: 0, length: joined.length)
        joined.removeAttribute(RichRun.key("heading"), range: fullJoined)
        if let font = bodyAttributes[.font] {
          joined.addAttribute(.font, value: font, range: fullJoined)
        }
        if let style = bodyAttributes[.paragraphStyle] {
          joined.addAttribute(.paragraphStyle, value: style, range: fullJoined)
        }
        let replaceRange = NSRange(location: prevNL, length: 1 + currentLine.length)
        return EditorReplacement(replaceRange, joined, selection: NSRange(location: prevNL, length: 0))
      }
    }

    if isAtLineStart && currentLineEmpty && selection.location > 0 {
      let currentInQuote = selection.location < limit
        && storage.attribute(quoteKey, at: selection.location, effectiveRange: nil) != nil
      let currentInFence = selection.location < limit
        && storage.attribute(fenceKey, at: selection.location, effectiveRange: nil) != nil

      if !currentInQuote && !currentInFence {
        // Inspect the preceding line (before the `\n` at `selection.location - 1`).
        let prevNL = selection.location - 1
        if text.character(at: prevNL) == 10 {
          let prevLineStart = prevNL > 0
            ? text.lineRange(for: NSRange(location: prevNL - 1, length: 0)).location
            : 0
          let prevInQuote = prevLineStart < prevNL
            && storage.attribute(quoteKey, at: prevLineStart, effectiveRange: nil) != nil
          let prevInFence = prevLineStart < prevNL
            && storage.attribute(fenceKey, at: prevLineStart, effectiveRange: nil) != nil
          if prevInQuote || prevInFence {
            // Delete the empty paragraph cleanly!
            // If currentLine has a trailing `\n` (i.e. followed by another block like LaTeX),
            // delete ONLY `currentLine` (preserving `prevNL` so the following block stays
            // separated from the callout/code block!) and move caret to `prevNL`.
            if currentLine.length > 0 {
              return EditorReplacement(
                currentLine,
                NSAttributedString(string: ""),
                selection: NSRange(location: prevNL, length: 0)
              )
            } else {
              // At EOF: delete the trailing `\n` at `prevNL`, placing caret at end of callout/code.
              return EditorReplacement(
                NSRange(location: prevNL, length: 1),
                NSAttributedString(string: ""),
                selection: NSRange(location: prevNL, length: 0)
              )
            }
          }
        }
      }
    }

    // Case 2: Caret at offset 0 of a quote line -> unwrap quote (only on first line or empty line).
    if isAtLineStart, selection.location < limit,
      storage.attribute(quoteKey, at: selection.location, effectiveRange: nil) != nil,
      storage.attribute(RichRun.key("tableHeader"), at: selection.location, effectiveRange: nil) == nil,
      storage.attribute(RichRun.key("tableRow"), at: selection.location, effectiveRange: nil) == nil
    {
      let part = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: currentLine))
      part.removeAttribute(quoteKey, range: NSRange(location: 0, length: part.length))
      part.removeAttribute(RichRun.key("blockId"), range: NSRange(location: 0, length: part.length))
      for (k, v) in bodyAttributes {
        part.addAttribute(k, value: v, range: NSRange(location: 0, length: part.length))
      }
      return EditorReplacement(currentLine, part, selection: selection)
    }

    // Case 3: Caret at offset 0 of an empty single-line code block -> unwrap to plain paragraph.
    if isAtLineStart, currentLineEmpty, selection.location < limit,
      storage.attribute(fenceKey, at: selection.location, effectiveRange: nil) != nil,
      storage.attribute(RichRun.key("payload"), at: selection.location, effectiveRange: nil) == nil
    {
      let prevInFence = currentLine.location > 0
        && storage.attribute(fenceKey, at: currentLine.location - 1, effectiveRange: nil) != nil
      let nextInFence = NSMaxRange(currentLine) < limit
        && storage.attribute(fenceKey, at: NSMaxRange(currentLine), effectiveRange: nil) != nil
      if !prevInFence && !nextInFence {
        let part = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: currentLine))
        part.removeAttribute(fenceKey, range: NSRange(location: 0, length: part.length))
        part.removeAttribute(RichRun.key("blockId"), range: NSRange(location: 0, length: part.length))
        for (k, v) in bodyAttributes {
          part.addAttribute(k, value: v, range: NSRange(location: 0, length: part.length))
        }
        return EditorReplacement(currentLine, part, selection: selection)
      }
    }

    return nil
  }
}

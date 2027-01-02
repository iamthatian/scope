import Foundation
#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Semantic editing context resolved once per structural keystroke from
/// `ProjectionIndex` (when bound) and `BlockSchema`, rather than inferring
/// block structure from ad-hoc preceding character attributes.
struct EditorInputContext: Equatable, Sendable {
  let selection: NSRange
  let nodeID: String?
  let ancestorIDs: [String]
  let kind: SemanticBlocks.Kind
  let role: BlockSchema.EditingRole
  let returnPolicy: BlockSchema.ReturnPolicy
  let isAtContentStart: Bool
  let isAtContentEnd: Bool

  @MainActor
  static func resolve(
    in storage: NSAttributedString,
    selection: NSRange,
    projection: EditorProjection? = nil
  ) -> EditorInputContext {
    let limit = HaruBlockSentinel.logicalLength(of: storage)
    let clampedLoc = min(max(0, selection.location), limit)
    let probe = clampedLoc < limit ? clampedLoc : max(0, limit - 1)
    let kind = BlockSchema.kind(at: probe, in: storage, logicalLength: limit)
    let spec = BlockSchema.spec(for: kind)

    var nodeID: String?
    var ancestorIDs: [String] = []
    var isStart = clampedLoc == 0
    var isEnd = clampedLoc == limit

    if let index = projection?.session.projection, !index.nodes.isEmpty {
      if let point = index.semanticPoint(forNativeOffset: clampedLoc),
        let node = index.node(forID: point.nodeID)
      {
        nodeID = node.nodeID
        isStart = point.utf16Offset == 0
        isEnd = point.utf16Offset >= node.textLength
        var parent: String? = node.parentID
        while let pid = parent {
          ancestorIDs.append(pid)
          parent = index.node(forID: pid)?.parentID
        }
      }
    } else if limit > 0 {
      let text = (storage as? NSMutableAttributedString)?.mutableString ?? (storage.string as NSString)
      let rawLine = text.lineRange(for: NSRange(location: probe, length: 0))
      let lineEnd = min(NSMaxRange(rawLine), limit)
      let endsNL = lineEnd > rawLine.location && text.character(at: lineEnd - 1) == 10
      let contentEnd = endsNL ? lineEnd - 1 : lineEnd
      isStart = clampedLoc == rawLine.location
      isEnd = clampedLoc >= contentEnd
      if let blockId = storage.attribute(RichRun.key("blockId"), at: probe, effectiveRange: nil) as? String {
        nodeID = blockId
      }
    }

    return EditorInputContext(
      selection: selection,
      nodeID: nodeID,
      ancestorIDs: ancestorIDs,
      kind: kind,
      role: spec.editingRole,
      returnPolicy: spec.returnPolicy,
      isAtContentStart: isStart,
      isAtContentEnd: isEnd
    )
  }
}

/// Shared structural keyboard command router for AppKit and UIKit.
/// Enforces deterministic precedence:
/// 1. Active IME composition -> `.nativeFallback`
/// 2. Suggestions / transient controls -> `.handled`
/// 3. Active embedded editor -> `.handled`
/// 4. Semantic document commands (container, source, list, atomic block) -> `.handled` / `.rejected`
/// 5. Input rules -> `.handled`
/// 6. Native text fallback -> `.nativeFallback`
enum EditorCommandRouter {
  enum KeyCommand: Equatable {
    case `return`
    case lineBreak
    case backspace
    case forwardDelete
  }

  enum Action {
    case replace(EditorReplacement)
    case exitSource(block: NSRange, language: String, trimmedSource: String)
    case selectBlock(NSRange)
  }

  @MainActor
  static func route(
    _ command: KeyCommand,
    in storage: NSTextStorage,
    selection: NSRange,
    isEditable: Bool,
    hasMarkedText: Bool,
    sourceMode: Bool,
    projection: EditorProjection?,
    bodyAttributes: [NSAttributedString.Key: Any],
    codeAttributes: (String) -> [NSAttributedString.Key: Any],
    acceptSuggestion: () -> Bool = { false },
    takeInlineReversal: () -> EditorReplacement? = { nil }
  ) -> (outcome: EditorKeyboard.CommandOutcome, action: Action?) {
    // Priority 1: Active IME composition always stays native.
    guard isEditable, !sourceMode, !hasMarkedText else {
      return (.nativeFallback, nil)
    }

    let logicalLength = HaruBlockSentinel.logicalLength(of: storage)
    let context = EditorInputContext.resolve(in: storage, selection: selection, projection: projection)

    switch command {
    case .return:
      // Priority 2: Suggestions & transient controls.
      if acceptSuggestion() {
        return (.handled, nil)
      }
      // Priority 4: Policy-driven semantic Return command.
      switch context.returnPolicy {
      case .splitContainerOrLiftEmpty:
        if let patch = BlockCommands.calloutReturn(
          in: storage, logicalLength: logicalLength, selection: selection, bodyAttributes: bodyAttributes)
        {
          return (.handled, .replace(patch))
        }
      case .source:
        if let codeAction = EditorKeyboard.codeReturnAction(
          in: storage, selection: selection, allowExit: true,
          attributes: codeAttributes, bodyAttributes: bodyAttributes)
        {
          switch codeAction {
          case .replace(let patch):
            return (.handled, .replace(patch))
          case .exitSource(let block, let language, let trimmedSource):
            return (.handled, .exitSource(block: block, language: language, trimmedSource: trimmedSource))
          }
        }
      case .splitListItemOrLiftEmpty:
        if let projection,
          let patch = ListProjection.returnKey(in: storage, selection: selection, projection: projection)
        {
          return (.handled, .replace(patch))
        }
      case .splitParagraph, .insertAdjacentParagraph, .section:
        break
      }
      return (.nativeFallback, nil)

    case .lineBreak:
      // Shift-Return inside a source block always stays inside the source block.
      if case .source = context.returnPolicy,
        let codeAction = EditorKeyboard.codeReturnAction(
          in: storage, selection: selection, allowExit: false,
          attributes: codeAttributes, bodyAttributes: bodyAttributes)
      {
        if case .replace(let patch) = codeAction {
          return (.handled, .replace(patch))
        }
      }
      return (.nativeFallback, nil)

    case .backspace:
      // Priority 4a: Immediate input-rule reversal (inline marks & block shortcuts like `# `).
      if selection.length == 0, let patch = takeInlineReversal() {
        return (.handled, .replace(patch))
      }
      // Priority 4b: List Backspace (lift/unwrap/join).
      if selection.length == 0, let projection,
        let patch = ListProjection.backspace(in: storage, selection: selection, projection: projection)
      {
        return (.handled, .replace(patch))
      }
      // Priority 4c: Container / Heading / Source Backspace (re-entry, unwrap, H05 uniform join).
      if let patch = BlockCommands.containerBackspace(
        in: storage, logicalLength: logicalLength, selection: selection, bodyAttributes: bodyAttributes)
      {
        return (.handled, .replace(patch))
      }
      // Priority 4d: Atomic block selection / deletion.
      if let deletion = EditorKeyboard.deleteBlock(in: storage, selection: selection, backwards: true) {
        switch deletion {
        case .select(let range): return (.handled, .selectBlock(range))
        case .remove(let patch): return (.handled, .replace(patch))
        }
      }
      return (.nativeFallback, nil)

    case .forwardDelete:
      if let projection,
        let patch = ListProjection.joinForward(in: storage, selection: selection, projection: projection)
      {
        return (.handled, .replace(patch))
      }
      if let deletion = EditorKeyboard.deleteBlock(in: storage, selection: selection, backwards: false) {
        switch deletion {
        case .select(let range): return (.handled, .selectBlock(range))
        case .remove(let patch): return (.handled, .replace(patch))
        }
      }
      return (.nativeFallback, nil)
    }
  }
}

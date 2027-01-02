import Foundation
#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Formal schema metadata for Haru's canonical node kinds, separating semantic
/// editing roles from presentation capabilities (V3 Section 9).
enum BlockSchema {
  /// Defines how a node behaves during continuous native text editing.
  enum EditingRole: Equatable, Sendable {
    /// Ordinary continuous text (paragraphs, headings, list items).
    case textFlow
    /// Multi-line container holding editable child content (callouts, quotes, code).
    case editableContainer
    /// Single selectable non-text object (image, equation, divider).
    case atomicObject
    /// Specialized interactive native view (table, video, audio, diagram, drawing).
    case interactiveObject
  }

  /// Structural movement unit, cleanly separated from `EditingRole`.
  enum MoveUnit: Equatable, Sendable {
    case none
    case node
    case subtree
    case outlineSection
  }

  /// Presentation affordances, explicitly decoupled from semantic identity.
  struct PresentationCapabilities: Equatable, Sendable {
    let contextualControls: Bool
    let sourceEditor: Bool
    let resizable: Bool
    let moveUnit: MoveUnit
    let collapsible: Bool

    var repositionable: Bool { moveUnit != .none }
  }

  /// Typed Return-key editing policy shared across AppKit and UIKit, mirroring
  /// Rust `editor_v3::schema::ReturnPolicy`.
  enum ReturnPolicy: Equatable, Sendable {
    case splitParagraph
    case splitListItemOrLiftEmpty
    case splitContainerOrLiftEmpty
    /// Section title focuses or creates its first body paragraph; an empty
    /// trailing body paragraph exits exactly one section level.
    case section
    case source(exitAfterTrailingBreaks: Int)
    case insertAdjacentParagraph
  }

  struct Spec: Equatable, Sendable {
    let kind: SemanticBlocks.Kind
    let editingRole: EditingRole
    let returnPolicy: ReturnPolicy
    let capabilities: PresentationCapabilities
    /// Single selectable unit (image, video, table, equation, diagram, divider).
    var isAtomic: Bool { editingRole == .atomicObject || editingRole == .interactiveObject }
    /// Multi-line block container whose contiguous lines form one visual unit.
    let isContainer: Bool
    /// Whether inline rich marks (bold/italic/link/etc.) are permitted inside.
    let allowsInlineMarks: Bool
    /// Semantic run attribute key that marks container membership, if any.
    let containerAttributeKey: String?
  }

  static func spec(for kind: SemanticBlocks.Kind) -> Spec {
    switch kind {
    case .section:
      return Spec(
        kind: kind, editingRole: .editableContainer, returnPolicy: .section,
        capabilities: PresentationCapabilities(contextualControls: true, sourceEditor: false, resizable: false, moveUnit: .subtree, collapsible: true),
        isContainer: true, allowsInlineMarks: true, containerAttributeKey: "section")
    case .paragraph:
      return Spec(
        kind: kind, editingRole: .textFlow, returnPolicy: .splitParagraph,
        capabilities: PresentationCapabilities(contextualControls: false, sourceEditor: false, resizable: false, moveUnit: .node, collapsible: false),
        isContainer: false, allowsInlineMarks: true, containerAttributeKey: nil)
    case .heading:
      return Spec(
        kind: kind, editingRole: .textFlow, returnPolicy: .splitParagraph,
        capabilities: PresentationCapabilities(contextualControls: true, sourceEditor: false, resizable: false, moveUnit: .outlineSection, collapsible: true),
        isContainer: false, allowsInlineMarks: true, containerAttributeKey: nil)
    case .quote:
      return Spec(
        kind: kind, editingRole: .editableContainer, returnPolicy: .splitContainerOrLiftEmpty,
        capabilities: PresentationCapabilities(contextualControls: true, sourceEditor: false, resizable: false, moveUnit: .subtree, collapsible: true),
        isContainer: true, allowsInlineMarks: true, containerAttributeKey: "quote")
    case .list:
      return Spec(
        kind: kind, editingRole: .textFlow, returnPolicy: .splitListItemOrLiftEmpty,
        capabilities: PresentationCapabilities(contextualControls: false, sourceEditor: false, resizable: false, moveUnit: .subtree, collapsible: false),
        isContainer: false, allowsInlineMarks: true, containerAttributeKey: nil)
    case .code:
      return Spec(
        kind: kind, editingRole: .editableContainer, returnPolicy: .source(exitAfterTrailingBreaks: 2),
        capabilities: PresentationCapabilities(contextualControls: true, sourceEditor: true, resizable: false, moveUnit: .node, collapsible: true),
        isContainer: true, allowsInlineMarks: false, containerAttributeKey: "fence")
    case .divider:
      return Spec(
        kind: kind, editingRole: .atomicObject, returnPolicy: .insertAdjacentParagraph,
        capabilities: PresentationCapabilities(contextualControls: false, sourceEditor: false, resizable: false, moveUnit: .node, collapsible: false),
        isContainer: false, allowsInlineMarks: false, containerAttributeKey: nil)
    case .table:
      return Spec(
        kind: kind, editingRole: .interactiveObject, returnPolicy: .insertAdjacentParagraph,
        capabilities: PresentationCapabilities(contextualControls: true, sourceEditor: false, resizable: true, moveUnit: .node, collapsible: false),
        isContainer: true, allowsInlineMarks: true, containerAttributeKey: nil)
    case .equation:
      return Spec(
        kind: kind, editingRole: .atomicObject, returnPolicy: .source(exitAfterTrailingBreaks: 2),
        capabilities: PresentationCapabilities(contextualControls: true, sourceEditor: true, resizable: false, moveUnit: .node, collapsible: false),
        isContainer: false, allowsInlineMarks: false, containerAttributeKey: nil)
    case .diagram:
      return Spec(
        kind: kind, editingRole: .interactiveObject, returnPolicy: .source(exitAfterTrailingBreaks: 2),
        capabilities: PresentationCapabilities(contextualControls: true, sourceEditor: true, resizable: false, moveUnit: .node, collapsible: false),
        isContainer: false, allowsInlineMarks: false, containerAttributeKey: nil)
    case .media, .image:
      return Spec(
        kind: kind, editingRole: .atomicObject, returnPolicy: .insertAdjacentParagraph,
        capabilities: PresentationCapabilities(contextualControls: true, sourceEditor: false, resizable: true, moveUnit: .node, collapsible: false),
        isContainer: false, allowsInlineMarks: false, containerAttributeKey: nil)
    }
  }

  /// Generalized source for structural drags. Keeps the native drag lifecycle
  /// (preview, insertion guide, auto-scroll, cancellation, single transaction
  /// commit) independent of the dragged content type.
  enum StructuralDragSource: Equatable, Sendable {
    /// A single logical node/object (paragraph, code block, table, media, equation).
    case node(String)
    /// A node plus all nested descendants (list item, callout, blockquote).
    case subtree(String)
    /// A heading and its complete logical section, including folded descendants.
    case section(String)
  }

  /// Returns whether content of `kind` is meaningful enough to display a contextual
  /// manipulation handle. Empty and whitespace-only ordinary paragraphs suppress handles
  /// while retaining their semantic node identity, height, and caret placement.
  static func hasMeaningfulContent(kind: SemanticBlocks.Kind, text: String) -> Bool {
    switch kind {
    case .paragraph:
      return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    default:
      return true
    }
  }

  /// Evaluates Linear-style contextual hover handle eligibility:
  /// Editable AND supported movement capability AND meaningful content AND no conflicting interaction.
  static func isHandleEligible(
    kind: SemanticBlocks.Kind,
    text: String,
    isEditable: Bool,
    hasConflictingInteraction: Bool = false
  ) -> Bool {
    guard isEditable, !hasConflictingInteraction else { return false }
    guard spec(for: kind).capabilities.moveUnit != .none else { return false }
    return hasMeaningfulContent(kind: kind, text: text)
  }

  /// Classifies the block kind at `offset` in `storage` (bounded by `logicalLength`).
  @MainActor static func kind(
    at offset: Int,
    in storage: NSAttributedString,
    logicalLength: Int
  ) -> SemanticBlocks.Kind {
    guard logicalLength > 0, offset >= 0, offset < logicalLength else { return .paragraph }
    let text = (storage as? NSMutableAttributedString)?.mutableString ?? (storage.string as NSString)
    let rawLine = text.lineRange(for: NSRange(location: offset, length: 0))
    let lineEnd = min(NSMaxRange(rawLine), logicalLength)
    let loc = rawLine.location
    guard loc < lineEnd else { return .paragraph }
    let endsNL = text.character(at: lineEnd - 1) == 10
    let contentLen = endsNL ? (lineEnd - loc - 1) : (lineEnd - loc)

    if contentLen == 1, text.character(at: loc) == 0xFFFC {
      if let payload = storage.attribute(RichRun.key("payload"), at: loc, effectiveRange: nil) {
        if HaruTablePayload.table(in: payload) != nil { return .table }
        if storage.attribute(RichRun.key("math"), at: loc, effectiveRange: nil) != nil { return .equation }
        if let lang = storage.attribute(RichRun.key("fence"), at: loc, effectiveRange: nil) as? String,
          ["math", "mathjax", "tex", "latex"].contains(lang.lowercased()) { return .equation }
        if storage.attribute(RichRun.key("image"), at: loc, effectiveRange: nil) != nil { return .image }
        return .diagram
      }
      if storage.attribute(.attachment, at: loc, effectiveRange: nil) is HaruEmbedAttachment {
        return .media
      }
    }
    if let ref = SectionEditing.lineRef(
      in: storage, line: NSRange(location: loc, length: lineEnd - loc)),
      !ref.id.isEmpty
    {
      return .section
    }
    if storage.attribute(RichRun.key("rule"), at: loc, effectiveRange: nil) != nil { return .divider }
    if storage.attribute(RichRun.key("fence"), at: loc, effectiveRange: nil) != nil,
      storage.attribute(RichRun.key("payload"), at: loc, effectiveRange: nil) == nil { return .code }
    if storage.attribute(RichRun.key("tableHeader"), at: loc, effectiveRange: nil) != nil
      || storage.attribute(RichRun.key("tableRow"), at: loc, effectiveRange: nil) != nil { return .table }
    if storage.attribute(RichRun.key("quote"), at: loc, effectiveRange: nil) != nil { return .quote }
    if storage.attribute(RichRun.key("heading"), at: loc, effectiveRange: nil) != nil { return .heading }

    var i = loc
    let contentEnd = loc + contentLen
    while i < contentEnd, text.character(at: i) == 32 || text.character(at: i) == 9 { i += 1 }
    if i < contentEnd {
      let ch = text.character(at: i)
      if (ch == 0x2022 || ch == 0x2610 || ch == 0x2611), i + 1 < contentEnd, text.character(at: i + 1) == 32 {
        return .list
      }
      if ch >= 48 && ch <= 57 {
        var j = i
        while j < contentEnd && text.character(at: j) >= 48 && text.character(at: j) <= 57 { j += 1 }
        if j < contentEnd && text.character(at: j) == 46 && j + 1 < contentEnd && text.character(at: j + 1) == 32 {
          return .list
        }
      }
    }
    return .paragraph
  }
}

/// Typed document selection model (ProseMirror `TextSelection` / `NodeSelection` / `CellSelection`).
enum BlockSelection: Equatable, Sendable {
  case text(NSRange)
  case node(range: NSRange, kind: SemanticBlocks.Kind)
  case tableCell(tableOffset: Int, row: Int, column: Int, range: NSRange)

  var documentRange: NSRange {
    switch self {
    case .text(let r): return r
    case .node(let r, _): return r
    case .tableCell(let offset, _, _, _): return NSRange(location: offset, length: 1)
    }
  }

  /// Resolves a raw UTF-16 selection range in `storage` into a typed `BlockSelection`.
  @MainActor static func resolve(
    selection: NSRange,
    in storage: NSAttributedString,
    rich: Bool = true
  ) -> BlockSelection {
    let limit = HaruBlockSentinel.logicalLength(of: storage)
    let clamped = HaruBlockSentinel.clampRange(selection, in: storage)
    if clamped.length > 0,
      let atomic = EditorKeyboard.atomicBlock(in: storage, at: clamped.location, rich: rich),
      atomic == clamped
    {
      let kind = BlockSchema.kind(at: atomic.location, in: storage, logicalLength: limit)
      return .node(range: atomic, kind: kind)
    }
    return .text(clamped)
  }
}

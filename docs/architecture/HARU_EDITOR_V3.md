# Haru Editor V3 — Architecture & Concurrency Decision Record

> Authoritative design reference for Haru’s shared native structured rich-text editor (Tasks, Notes, Journal) across macOS (AppKit / TextKit 2) and iOS/iPadOS (UIKit / TextKit 2), backed by Rust + Loro.

See the [native editor behavior audit](EDITOR_BEHAVIOR_AUDIT.md) for recording evidence, comparisons with ProseMirror and Tiptap, and proposed interaction tests.

The [native selection migration](EDITOR_SELECTION.md) covers phases 0–4, including TextKit painting, selection tracking, media controls, mixed formatting and platform acceptance checks.

See the proposed [attachment runtime](EDITOR_ATTACHMENTS.md) and [transaction and extension contracts](EDITOR_REFACTOR_PLAN.md#transaction-and-extension-contracts) for the staged V3 integration.

The [V3 migration gates](EDITOR_REFACTOR_PLAN.md#v3-migration-gates) distinguish current dispatch from target history ownership. See also [structural clipboard and transfer](EDITOR_CLIPBOARD.md).

## Core Product Decision

**Haru is a continuous rich-text document editor with Linear-style contextual hover handles and Org-mode hierarchical section manipulation — not a permanent block-chrome editor.**

- **Internal representation:** Typed hierarchical semantic tree in Rust (`crates/haru-model/src/editor_v3`), schema-validated, deterministically normalized, transactional, with stable `NodeId`s and Loro-backed replication (`crates/haru-replica/src/editor_tree.rs`).
- **External writing experience:** Continuous native `NSTextView` / `UITextView` (TextKit 2) — ordinary paragraphs remain `EditingRole::TextFlow` with native text selection and keyboard navigation, zero permanent block chrome, and zero layout shift.
- **Contextual structural handles:** One reusable hover-only gutter handle appears on nonempty paragraphs (`MoveUnit::Node`), headings (`MoveUnit::OutlineSection`), list items and containers (`MoveUnit::Subtree`), code blocks, tables, equations, diagrams, and media (`MoveUnit::Node`). Empty and whitespace-only ordinary paragraphs retain full semantic node identity, layout height, and caret positions, but suppress independent hover handles.
- **Blank paragraphs and drop positions**. Empty and whitespace-only paragraphs retain their height, caret positions, clipboard behavior and persistence. They have no drag handle. Each measured paragraph provides a drop anchor, with one horizontal guide at the chosen boundary. The native editor maps that boundary to a UTF-16 offset for the move transaction. Outline moves use stable before/after node anchors (`MoveAnchor`) and include folded descendants. Embedded macOS editors move a heading independently of the following paragraphs.
- **Slash commands**. Apply the block style and remove the trigger in one replacement. An empty heading, quote or code block carries its style on the paragraph terminator so layout and the insertion context agree before the first keystroke. On macOS, an empty heading has no placeholder. Backspace restores body style in place.
- **Document organization:** Org-mode / Outline-mode derived heading hierarchy (`OutlineIndex`), heading disclosure folding, visibility cycling (`Folded → Children → Subtree`), whole-section movement (including folded/hidden descendants), structural promotion/demotion, and narrowing.
- **Specialized content:** Embedded objects (`image`, `video`, `audio`, `file`, `equation`, `diagram`, `table`, `drawing`, `bookmark`, `entity_embed`) have content-specific controls and object selection, and share the same generalized `StructuralDragSource` movement lifecycle as prose and heading sections.

## Phase 3 Loro Concurrency Prototype Findings (`crates/haru-replica/src/editor_tree.rs`)

Empirically validated against `loro 1.21.3`:

1. **`LoroTree` + per-node `LoroText` (`v3_doc`):**
   - Concurrent edits to different paragraphs, concurrent edits within the same paragraph, and concurrent node move + text edit converge identically on all peers without content loss.
2. **Concurrent Paragraph Split + Suffix Edit:**
   - Anchoring a Loro `Cursor` on `char_start - 1` with `Side::Right` (the character immediately *before* the split, which is never deleted by the split) plus `split_target` metadata enables **deterministic read-time view normalization** to move concurrent suffix insertions (e.g., `"fast "`) cleanly onto the split successor node without writing conflicting repair ops back to the replica.
3. **Concurrent Heading Section Move + Inner Insertion:**
   - Keeping headings as flat sibling nodes in the physical tree (so changing `H2 → H1` never reparents unrelated nodes) while tagging body nodes with `section_owner = heading_id` allows deterministic read-time normalization to keep concurrently inserted body paragraphs grouped with their moved heading section.
4. **Scoped Local `UndoManager`:**
   - `loro::UndoManager::add_exclude_origin_prefix("field:")` cleanly isolates editor `Cmd+Z` / `Cmd+Shift+Z` from entity properties (`status`, `priority`, etc.) stored in the same `LoroDoc`.

## Module Layout

- **Rust semantic engine (`crates/haru-model/src/editor_v3/`):**
  - `node.rs` — Typed hierarchical V3 nodes, `NodeId`, inline `Mark`, `TableNode`, embedded objects.
  - `schema.rs` — `EditingRole`, `PresentationCapabilities`, `NodeSpec`, content validation, deterministic idempotent normalization.
  - `selection.rs` — `TextPoint`, `Selection` (`Text`, `Object`, `Cells`, `Boundary`, `All`), `PositionMap`.
  - `outline.rs` — Derived `OutlineIndex`, `OutlineSection`, scoped headings, `SectionDestination`, `OutlineCommand` (`MoveUp`, `MoveDown`, `Promote`, `Demote`, `Relocate`, `SelectSection`), structural promotion/demotion preserving sibling ownership and relative descendant depth.
  - `v2.rs` — Lossless V2 (`richBlocks`) → V3 migration & V3 → V2 round-trip preserving all V2 block, object, and attachment identities.
- **Rust CRDT prototype (`crates/haru-replica/src/editor_tree.rs`):**
  - `EditorTreeReplica` over `LoroTree` + `LoroText` + `UndoManager` + `proptest` convergence suite.
- **Rust persistent editing session (`crates/haru-replica/src/editor_session.rs`):**
  - `EditorSession` over a long-lived `LoroDoc` + scoped `UndoManager`: semantic transactions with origin/intent/history policy, selection bookmarks, explicit groups, 500 ms coalescing policy, `field:`/`system:` origin exclusion, selective local undo/redo across remote imports, and randomized undo-all/redo-all property verification.
- **Swift native bridge (`apple/Packages/HaruDocument/`):**
  - `BlockSchema.swift` (V3 `EditingRole` + `PresentationCapabilities`), `BlockSelection`, `BlockSearchIndex`, `BlockViewProjection.swift` (`HaruBlockSentinel`), `BlockDropResolver.swift`, `BlockCommands.swift`, `EditorProjection.swift`, `EditorTransaction.swift`, `EditorHistory.swift` (typed semantic operations, grouping policy, selection bookmarks, native payload ledger ordered by Rust history IDs, `EditorUndoManagerBridge`).
  - `HaruEditor/ListTextView.swift` and `HaruComponents/Editor/MobileWriting.swift` route native edits through `EditorHistory` and the system undo bridge. Native sessions currently exclude editor origins from Loro undo via `use_native_history()`. The persistent session capabilities above describe a separate mode.

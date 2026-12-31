# Haru Editor V3 — Architecture & Concurrency Decision Record

> Authoritative design reference for Haru’s shared native structured rich-text editor (Tasks, Notes, Journal) across macOS (AppKit / TextKit 2) and iOS/iPadOS (UIKit / TextKit 2), backed by Rust + Loro.

## Core Product Decision

**Haru is a continuous rich-text document editor, not a Notion-style block editor.**

- **Internal representation:** Typed hierarchical semantic tree in Rust (`crates/haru-model/src/editor_v3`), schema-validated, deterministically normalized, transactional, with stable `NodeId`s and Loro-backed replication (`crates/haru-replica/src/editor_tree.rs`).
- **External writing experience:** Continuous native `NSTextView` / `UITextView` (TextKit 2) — ordinary paragraphs behave as text (no universal paragraph drag handles, no per-paragraph object cards, no generic block menus on prose).
- **Document organization:** Org-mode / Outline-mode derived heading hierarchy (`OutlineIndex`), heading disclosure folding, visibility cycling (`Folded → Children → Subtree`), whole-section movement, structural promotion/demotion, and narrowing.
- **Specialized content:** Embedded objects (`image`, `video`, `audio`, `file`, `equation`, `diagram`, `table`, `drawing`, `bookmark`, `entity_embed`) have content-specific controls and object selection; only supported embedded objects (`image`, `video`, etc.) are repositionable in the writing surface.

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
- **Swift native bridge (`apple/Packages/HaruDocument/`):**
  - `BlockSchema.swift` (V3 `EditingRole` + `PresentationCapabilities`), `BlockSelection`, `BlockSearchIndex`, `BlockViewProjection.swift` (`HaruBlockSentinel`), `BlockDropResolver.swift`, `BlockCommands.swift`, `EditorProjection.swift`, `EditorTransaction.swift`.

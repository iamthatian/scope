# Editor transactions

AppKit and UIKit edit native attributed storage. `EditorTransactions` records the selection before and after a change, its local generation, the affected range when known, and who owns undo. Local generations are independent of database revisions. Several keystrokes may share one pending database revision.

Editing history is owned by `EditorHistory` (`apple/Packages/HaruDocument/EditorHistory.swift`), not by `NSUndoManager` coalescing. The macOS `ListTextView` and iOS `WritingSession` share the same semantic transaction model: origin (input source), intent (what the edit means), history policy, typed operations, and before/after selection bookmarks.

## Adding an edit

| Operation | Mutation and undo | Publication |
| --- | --- | --- |
| Typing, autocorrection, native text commands | Capture the removed fragment and selection in `shouldChangeText`; record one `TextReplacementOp` at commit. Grouping is decided by `EditorHistory` (same intent, adjacent location, same paragraph, monotonic 500 ms window, no selection boundary). | Adopt the committed change. Keep marked text private until commit. |
| IME composition | Native marked text stays private. Capture the original range on the first marked-text update, then record one committed `.composition` replacement in `unmarkText`. | Adopt only the committed change. |
| Semantic replacement | Prepare one `EditorReplacement` and validate its range. Apply it directly, then record a `TextReplacementOp` containing the removed/inserted fragments and the explicit before/after selection bookmarks. | Set the final selection before notifying the editor. |
| Inline marks or table payloads | Change attributes in place and capture before/after attribute spans (`AttributeChangeOp`). Table edits store `tableID` + immutable `HaruTableBlock` payloads (`TableHistoryChange`); attachment resizes store a display fraction (`AttachmentResizeChange`) once per gesture. | Use the same change notification as a text edit. |
| Undo or redo | `EditorHistory` replays stored semantic operations in order (reverse for undo), restores the recorded before/after selection bookmark, and reveals the selection only when it is outside the viewport. `EditorUndoManagerBridge` routes system undo/redo actions into this single history and swallows native undo registrations so no competing stack exists. | Publish exactly once after the whole event is replayed. |
| External projection | Incremental external changes map stored operations and selection bookmarks through `EditorPositionMap` (`mapThroughExternalEdit`). Replacing or switching documents clears history via `reset(documentID:)`. | Accept the model update without writing it back. |
| Scroll, hover, syntax coloring or media reflow | Change presentation only. | No document publication. |

## History policy and ownership

- **Intent vs origin.** A toolbar button and a keyboard shortcut can both produce `.formatting`; `origin` records where the edit came from and `intent` drives grouping.
- **Grouping.** `.coalesce` merges adjacent `typing`, `composition`, `deleteBackward` and `deleteForward` edits of the same intent within the grouping window. Edits in another paragraph, another intent, or after a selection movement never merge. `.isolate` creates one atomic event; `.appendToCurrent` joins an explicit group (`beginExplicitGroup` / `endExplicitGroup`); `.exclude` applies without creating history.
- **Selection bookmarks.** Every event stores `selectionBefore` and `selectionAfter` (`SelectionBookmark` with anchor/head and affinity), so undo restores the editing context and redo restores the original post-edit selection regardless of where the caret was when undo was invoked.
- **Limits.** Defaults: 500 ms grouping interval, 100 events, 32 MiB per active document. `referencedEmbedIDs` exposes attachments referenced by undo/redo history so attachment garbage collection retains recoverable assets.
- **Rust session.** `crates/haru-replica/src/editor_session.rs` provides the persistent Loro-backed `EditorSession` (`apply`, `undo`, `redo`, `import_remote`) with stable peer identity, `editor:<intent>` origins, excluded `field:` / `system:` prefixes, session-controlled grouping, selection bookmarks mapped across remote edits, and selective undo that never reverts another peer's edits.

The native bridge uses a separate replay contract within the persistent session. Rust owns the ordered IDs. Swift retains the attributed operations, groups and bookmarks. `historyPrepare` reserves the current ID while the responder preflights and applies the event. `historyFinish` moves it only on acceptance. A rejected replay releases the reservation without moving either stack. Do not run the Rust semantic inverse alongside the native inverse. See [migration status](EDITOR_REFACTOR_PLAN.md#implementation-status).

Use UTF-16 coordinates at platform boundaries. `EditorPositionMap` maps positions across one replacement. Apply a batch of disjoint replacements from the end toward the beginning, mapping the selection after each step. Commands that place the caret explicitly supply the final selection. A remote insertion at the caret keeps the caret before the inserted text.

## Publication and derived state

On macOS, `ListTextView.didChangeText` creates the generation. `WritingView.Coordinator.textDidChange` consumes it once. On iPhone, `WritingSession.textViewDidChange` commits and publishes to its configured destination. Commands must not call persistence separately.

`EditorProjection` derives semantic runs and attachment positions from storage. With one known edit it updates the affected range and shifts subsequent offsets. Multiple outstanding changes, such as composition updates, permit a full extraction. Attribute-only semantic changes must call `record` or invalidate the projection. Changes to attachment attributes outside a character replacement must invalidate the embed cache.

## Verification

Run `./scripts/bench-editor.sh --transactions-only` for command, history, selection, composition and publication checks (including the `history.*` acceptance and property round-trip assertions). Run `./scripts/bench-editor.sh --quick --output build/benchmarks/editor-quick.json` for the document corpus and `./scripts/phone-check.sh` for iPhone type checking.

The benchmark reports synchronous work exceeding 8.33 ms at 120 Hz and 16.67 ms at 60 Hz. Scroll samples include clip movement and offscreen drawing. Editing samples time the call through the delegate. These timings exclude display presentation, and a passing sample cannot guarantee frame delivery. Use a display trace on the target hardware to verify presentation under load.

## Shared editing boundaries

Both adapters use `EditorReplacement` for a validated attributed replacement and `EditorHistory` records the reversible semantic operation. `EditorKeyboard` owns the decisions for Tab, block exit and atomic deletion. `EditorPaste` chooses a representation while each platform reads its own pasteboard. In particular, a code source owns Tab even if a suggestion was previously visible. A divider is selected on the first adjacent deletion and removed with its terminator on the next.

`EditorProjection.publication` captures body, embeds, runs and the position map together. Consume that publication once per committed change. The projection folds a replacement inside a pending insertion into the same edit. Use `install` for accepted external snapshots and `syncAttachments` for metadata changes. Native adapters remain responsible for marked text, focus, drawing and restoring the native selection; `EditorHistory` owns grouping, selection bookmarks, limit enforcement and replay.

## Full-window audit

With the release libraries and bindings built, run `./scripts/audit-editor.zsh [document.md]` from the repository root in a visible Mac session with ffmpeg installed. The script builds one optimized benchmark, generates media fixtures, and writes JSON, logs and a Markdown report into a new directory under `build/benchmarks`. It retains failed scenarios. Use a test pasteboard or save any needed clipboard contents before testing.

Compare callback misses, work percentiles, empty frames, height changes and knob reversals independently. The middle scenario alternates Hangul input above an image with downward scrolling. The edit scenario exercises structured editing and upward scrolling from the bottom. Both verify saved content. A timer run measures capacity only. A display-link callback measures scheduling and cannot confirm the compositor presented every frame.

For a separate iOS target, include `tests/editor/PhoneFrames.swift` instead of the app entry point, define `HARU_EDITOR_PROBE`, and enable `CADisableMinimumFrameDurationOnPhone`. The synthetic probe writes `frames.txt` in its own Documents directory. Its late threshold is 1.5 times the requested frame interval. The probe exercises native editing and simultaneous resizing and scrolling, without the full Tasks workspace.

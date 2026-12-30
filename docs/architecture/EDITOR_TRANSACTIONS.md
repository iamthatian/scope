# Editor transactions

AppKit and UIKit edit native attributed storage. `EditorTransactions` records the selection before and after a change, its local generation, the affected range when known, and who owns undo. Local generations are independent of database revisions. Several keystrokes may share one pending database revision.

## Adding an edit

| Operation | Mutation and undo | Publication |
| --- | --- | --- |
| Typing, autocorrection, IME, native text commands | Let the platform apply the change and own coalescing. | Adopt the committed change. Keep marked text private until commit. |
| Semantic replacement | Prepare one `EditorReplacement` and validate its range. Store the replaced fragment and prior selection in the platform undo manager. | Set the final selection before notifying the editor. |
| Inline marks or table payloads | Change attributes in place and capture the old values. Record the affected range explicitly because character observation misses these edits. | Use the same change notification as a text edit. |
| Undo or redo | The platform undo manager replays the group. A semantic inverse registers the opposite operation. | Publish after the group finishes. |
| External projection | Map the selection, invalidate obsolete undo targets and reset derived state when replacing the document. | Accept the model update without writing it back. |
| Scroll, hover, syntax coloring or media reflow | Change presentation only. | No document publication. |

Use UTF-16 coordinates at platform boundaries. `EditorPositionMap` maps positions across one replacement. Apply a batch of disjoint replacements from the end toward the beginning, mapping the selection after each step. Commands that place the caret explicitly supply the final selection. A remote insertion at the caret keeps the caret before the inserted text.

## Publication and derived state

On macOS, `ListTextView.didChangeText` creates the generation. `WritingView.Coordinator.textDidChange` consumes it once. On iPhone, `WritingSession.textViewDidChange` commits and publishes to its configured destination. Commands must not call persistence separately.

`EditorProjection` derives semantic runs and attachment positions from storage. With one known edit it updates the affected range and shifts subsequent offsets. Multiple outstanding changes, such as composition updates, permit a full extraction. Attribute-only semantic changes must call `record` or invalidate the projection. Changes to attachment attributes outside a character replacement must invalidate the embed cache.

## Verification

Run `./scripts/bench-editor.sh --transactions-only` for command, history, selection, composition and publication checks. Run `./scripts/bench-editor.sh --quick --output build/benchmarks/editor-quick.json` for the document corpus and `./scripts/phone-check.sh` for iPhone type checking.

The benchmark reports synchronous work exceeding 8.33 ms at 120 Hz and 16.67 ms at 60 Hz. Scroll samples include clip movement and offscreen drawing. Editing samples time the call through the delegate. These timings exclude display presentation, and a passing sample cannot guarantee frame delivery. Use a display trace on the target hardware to verify presentation under load.

## Shared editing boundaries

Both adapters use `EditorReplacement` for a validated attributed replacement and its inverse. `EditorKeyboard` owns the decisions for Tab, block exit and atomic deletion. `EditorPaste` chooses a representation while each platform reads its own pasteboard. In particular, a code source owns Tab even if a suggestion was previously visible. A divider is selected on the first adjacent deletion and removed with its terminator on the next.

`EditorProjection.publication` captures body, embeds, runs and the position map together. Consume that publication once per committed change. The projection folds a replacement inside a pending insertion into the same edit. Use `install` for accepted external snapshots and `syncAttachments` for metadata changes. Native adapters remain responsible for marked text, focus, drawing and restoring the native selection.

## Full-window audit

With the release libraries and bindings built, run `./scripts/audit-editor.zsh [document.md]` from the repository root in a visible Mac session with ffmpeg installed. The script builds one optimized benchmark, generates media fixtures, and writes JSON, logs and a Markdown report into a new directory under `build/benchmarks`. It retains failed scenarios. Use a test pasteboard or save any needed clipboard contents before testing.

Compare callback misses, work percentiles, empty frames, height changes and knob reversals independently. The middle scenario alternates Hangul input above an image with downward scrolling. The edit scenario exercises structured editing and upward scrolling from the bottom. Both verify saved content. A timer run measures capacity only. A display-link callback measures scheduling and cannot confirm the compositor presented every frame.

For a separate iOS target, include `tests/editor/PhoneFrames.swift` instead of the app entry point, define `HARU_EDITOR_PROBE`, and enable `CADisableMinimumFrameDurationOnPhone`. The synthetic probe writes `frames.txt` in its own Documents directory. Its late threshold is 1.5 times the requested frame interval. The probe exercises native editing and simultaneous resizing and scrolling, without the full Tasks workspace.

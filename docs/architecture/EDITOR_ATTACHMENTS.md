# Native attachment runtime

Proposed work at `c85e72c` for the [master plan](EDITOR_REFACTOR_PLAN.md). The supplied Proton comparison informs native hosting. The ProseMirror and Tiptap comparison informs command and extension boundaries. Keep TextKit 2, Rust V3, Loro and existing specialized renderers. These are source findings and planned tests.

**Implementation update.** [ReplayStep.prepare](../../apple/Packages/HaruDocument/EditorHistory.swift) now checks placement identity, uniqueness and prior attachment state for the entire group before mutation. AppKit table and image replay use the prepared targets. UIKit refuses a table replay when it cannot establish identity. The editor now selects media, entity and table providers per host. Bound table changes and width edits verify host acceptance before appending history. A repeated attachment ID with one shared width cannot be resized independently. See the [current verification record](EDITOR_REFACTOR_PLAN.md#implementation-status). The following analysis describes the original baseline.

## Phase 0 · Protect replay

[Projection reconciliation](../../apple/Packages/HaruDocument/EditorProjection.swift#L427) accepts offset and embed ID pairs. [AppKit table replay](../../apple/Packages/HaruEditor/ListTextView.swift#L716) can return another table at a fallback offset, including after reconstruction. [AppKit resize replay](../../apple/Packages/HaruEditor/ListTextView.swift#L737) takes the first embed ID match and can fall back to any embed at the old offset. [UIKit replay](../../apple/Packages/HaruComponents/Editor/MobileWriting.swift#L1318) takes the first match and its batch branch reports success if any operation succeeds. Verify whether production paths admit duplicate embed IDs and which prior history checks reject stale targets. These helpers alone do not prove a user-visible overwrite.

Reproduce through the history bridge with two placements and a replacement at the same offset. Preflight every operation against the evolving snapshot. Require verified document, occurrence and expected type, even after rebuilding an attachment. Reject missing, ambiguous or stale targets without partial mutation, publication or consuming the undo group. A position hint may accelerate a verified lookup only.

## Phase 1 · Identity and ownership

| Proposed owner | Contract |
| --- | --- |
| HaruDocument · AttachmentReference | Pair document ID with V3 node ID or [inline object ID](../../crates/haru-model/src/editor_v3/node.rs#L69). Keep resource ID and blob key separate. Each native mount gets a transient token. Reuse existing persistent identities. Verify any V2 mapping before enabling mutation. |
| HaruDocument · AttachmentCapabilities and AttachmentCommands | Extend BlockSchema editing roles and presentation capabilities. Resolve the current position through the revision-checked projection on demand. Route selection, move, update, remove, resize and history by occurrence. Copy regenerates occurrence IDs, move preserves them. Resource sharing must preserve independent placement sizes. |
| Per-view EditorContext | Own AttachmentRuntime, AttachmentLayout, AttachmentInteraction, AttachmentLifecycle and EditorFocusCoordinator. Keep framework-independent contracts in HaruDocument. Each platform host retains its runtime. Share document history across windows while isolating focus, selection and mount state. |
| Platform adapters | NativeAttachmentHost and NativeAttachmentViewProvider bridge AppKit and UIKit separately. Keep shared UI adapters in HaruComponents/Attachments, including AttachmentPresentation for derived state. The host owns lifetime and teardown. The [build](../../scripts/build.sh) and [surface harness](../../scripts/check-editor-surfaces.zsh) recurse through package subdirectories. UIKit cannot depend on HaruEditor. |

The [selection coordinator](EDITOR_SELECTION.md#architecture-and-ownership) derives range membership and exact object selection separately. Both draw the same outline. Track focus, hover and active gestures independently. Neither membership nor focus alone opens pointer controls.

**Persisted properties.** [NodeKind::Image](../../crates/haru-model/src/editor_v3/node.rs#L241) already carries attachment, source, caption and alt. Add typed per-occurrence display width and alignment where supported, including a decision for inline objects. Trace legacy values through native metadata and resource storage before migrating. Use versioned defaults and prove V2 import, V3 round-trip, sync and independent edits on two placements. Keep MIME type, intrinsic dimensions and blob key in the resource repository. Preview size, hover, loading and playback are transient.

## Phase 2 · One host contract and one layout path

Thin HaruEmbedAttachment and HaruTableAttachment to TextKit bridges. Turn HaruEmbedDescriptor into an immutable render input. Share host logic across HaruAttachmentViewProvider and HaruTableAttachmentViewProvider. Split InlineAttachmentCard by renderer, retain HaruTableView for the grid and fold AttachmentShell safeguards into the host. Keep a small main-actor NativeNodeRenderer contract for mount, update disposition, measure, interaction update, event handling and unmount. Add optional child-editing and sizing capabilities only where needed.

Pilot an image and a table. Register a renderer by semantic kind and platform. Supply an immutable descriptor, current-position lookup, permitted actions, child editor targets, resource handles and invalidation sink. Prepare a placeholder, mount, apply compatible descriptor changes in place, rebind or replace on incompatibility and explicitly detach old observers. Send selection deltas to the host. Classify events as consumed, delegated or rejected before parent handling. Distinguish view-only changes from content intents. Only the command path can publish a durable change. Preserve native input in child editors.

Extract [provider sizing](../../apple/Packages/HaruComponents/Attachments/InlineAttachment.swift#L246) into renderer policies. Width supports intrinsic, fill, fixed, proportional and constrained sizing. Height supports intrinsic, fixed and aspect ratio. Allow a custom table or token measurer. Supply available line width, indentation, typography, display scale and content revision. Baseline image fractions and aspect, video ratio, audio controls, collapsed and expanded bookmark and PDF sizes, entity padding and table wrapping before migration.

Include reserved size and baseline offset in each result. Measure entity chips against the text baseline, canvas against resizable bounds, equations intrinsically and diagrams within available constraints. Keep document revision for semantic edits, projection generation for native representation, layout generation for geometry, resource revision for asset changes and interaction generation for focus and gestures. Metadata can change resource and layout without creating history. Hover changes only interaction.

Return four editor-local frames to EditorGeometry. TextKit reserves layout space, selection outlines displayed content, hit testing uses interaction bounds and menus or handles use control bounds. Gutter, drag and toolbar consume the same measurement. Blank reserved space must not trigger hover.

Merge [media reflow](../../apple/Packages/HaruEditor/ListTextView.swift#L1455), [table reflow](../../apple/Packages/HaruEditor/ListTextView.swift#L2135) and history replay into the plan's layout finalization. Coalesce content, intrinsic size, container width, typography, user resize and resource resolution changes by occurrence. Resolve current spans, invalidate affected layout, refresh geometry and notify the outer host only on height change. Defer invalidation raised during measurement. Preserve the visible anchor when earlier content grows. Hover and selection only redraw.

**Gestures.** Replace [separate resize callbacks](../../apple/Packages/HaruEditor/ListTextView.swift#L1474) with a captured occurrence, revision and original value. Preview locally, revalidate on release and commit one transaction with one inverse. Cancel or conflict discards preview and restores current committed state. Apply this to table columns, canvas bounds and moves. Caption edits use the same command and history path. Verify typed save and reopen before retiring the compatibility writer.

## Phase 3 · Focus, lifecycle and registration

Distinguish consumed, forward to editor, forward to container and ignored native events. Keep rejected edits terminal. Extend HaruDocumentScrollCoordinator for document scrolling and allow local horizontal table scrolling. Hit-test context menus and hover against actual interactive geometry. Send typing and Bold to the focused editor, Copy and Paste to the active editor or collection and Undo to the document bridge. Resize and drawing capture only their gesture.

Route Escape once in this order — native IME, modal or popover, active resize/drag/canvas gesture, child editor, object or text selection, parent navigation. Verify closing a preview leaves the underlying detail open and cancelling a drag preserves the document.

Native first responder determines the command target within each document view. Register the primary editor, table grid, cell, source editor, caption and canvas text only while eligible. Route formatting, undo, redo, deletion and Escape through the active target and shared ledger. On exit or destruction reconcile focus before dispatch. Preserve continuous prose, callouts and code. Validate these proposed defaults before changing interaction policy.

| Kind | Click and double-click | Boundary Backspace and arrows | Escape and drag |
| --- | --- | --- | --- |
| Image | Select, preview | Select first, navigate boundaries | Clear selection, move placement |
| Entity | Open or select by host policy, open | Atomic deletion, inline flow | Return to text, move inline |
| Table | Select cell, edit cell | Select table first from outside, navigate cells inside | Unwind local editing, move grid or cells by target |
| Canvas | Activate tool, edit drawing | Select first from outside, route to active tool inside | Cancel tool, draw or move by target |

Explicitly register placement, isolation, selectability, draggability, deletion, navigation, focus, commands and permitted interaction modes. Enforce read-only and modal restrictions at dispatch and commit. Migrate media, PDFs, files, bookmarks, entities, drawings, equations and diagrams through the same contracts while retaining specialized decoders and grid rendering.

Model unresolved → prepared → mounted → active, with reversible deactivation, unmount and remount. Prioritize visible work. Reuse HaruMediaPresentationCache, InlineVideoSession, descriptors and [AttachmentShell](../../apple/Packages/HaruComponents/Attachments/InlineAttachment.swift#L123) until provider replacement tests pass. Release subscriptions, focus claims and mount-specific tasks on detach. Retain permitted resource state independently. Check occurrence, resource revision and mount token before delivering asynchronous updates. Deletion cancels pending work. Unrelated edits must not restart playback.

## Phase 4 · Release checks

Run these cases through EditorSurfaces and actual AppKit and UIKit hosts. Use typed snapshots and native geometry assertions. Repeat across Tasks, Notes and Journal where enabled.

1. Select and resize the second of two placements of one asset independently. Drag a range across both without opening controls. Copy creates a third occurrence. Move retains identity.
2. Insert text before a resized object, undo in sequence and verify the intended target. Delete or remotely replace it at the same offset and attempt replay. Repeat with tables, reconstructed providers and an invalid operation late in a batch.
3. Resize the window, change typography and load media above the viewport. Check all four frames, scroll anchor and coalesced reflow. Scroll offscreen and back, verify intended playback and focus, then delete during loading and reject late delivery.
4. Deliver metadata during Korean IME composition. Preserve marked text and commit once. Send Bold and Undo to a focused cell, then Escape back to the document. Compare semantic results on both platforms.
5. Round-trip supported and unknown typed objects across copy, save, sync and reopen without mounted views. Compare IDs, payloads, resource references and fallback. Prove a new built-in renderer using an existing schema can register without core dispatch changes.

Retire unchecked fallbacks first. Remove parallel provider wiring, reflow callbacks, offset-based history and per-kind routing only after each corresponding production case passes. Preserve existing codecs and lossless guards until every migrated kind passes round-trip tests.

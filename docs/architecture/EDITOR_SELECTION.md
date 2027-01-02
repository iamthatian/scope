# Native editor selection

Proposed supplement to the [refactor plan](EDITOR_REFACTOR_PLAN.md) at `c85e72c`. Applies to Tasks, Notes and Journal. This maps the supplied selection guide to the repo. The checklist records requirements, not passing tests.

**Implementation update.** [EditorSelectionCoordinator](../../apple/Packages/HaruEditor/EditorSelectionCoordinator.swift) now snapshots native tracking, focus and endpoint state per view. [SelectionProjection](../../apple/Packages/HaruDocument/SelectionProjection.swift) maps anchor and head independently after a peer command. AppKit preserves the known stationary endpoint during keyboard extension, Shift-click, single-click tracking and replay. A sorted range received without a gesture or bookmark cannot identify direction. See the [current verification record](EDITOR_REFACTOR_PLAN.md#implementation-status). The following analysis describes the original baseline.

## Coverage review

| Guide sections | Prior plan | Remaining work |
| --- | --- | --- |
| 1–5, 19–20 | Continuous native editor, Rust V3, local view state and shared geometry | Specify how one native selection drives independent text, object and toolbar presentations. |
| 6 | Caret measurements and TextKit geometry | Test native construction and isolate selection painting from caret and navigation queries. |
| 7–9 | Direction, affinity, typed bookmarks and command routing | Handle unrepresentable endpoints, stale projections, tracking and reentrant notifications. |
| 10–11 | Visual lines, decorations and discontiguous rectangles | Define what receives fill, paint order, invalidation and performance bounds. |
| 12–13 | Object focus, toolbar positioning and mark eligibility | Separate outline from hover, reconcile occurrences and apply commands to eligible spans only. |
| 14–15 | Individual subsystems and both platforms | Specify ownership transitions, overlay precedence and touch equivalents. |
| 16–18 | General retirement and regression strategy | Add selection-specific removal gates, mixed fixture, measurements and checklist. |

## Architecture and ownership

The guide's four layers have different authority. Each window owns its live selection. Only committed content and its history ledger are shared across views. Keep proposed Swift files at their module roots for the nonrecursive [surface harness](../../scripts/check-editor-surfaces.zsh#L10) and build scripts.

| Layer | Owner and proposed files | Boundary |
| --- | --- | --- |
| Document semantics | Rust V3 validates positions and edits. HaruDocument owns `SelectionProjection.swift` and `SelectionCapabilities.swift` alongside ProjectionIndex, EditorSession and EditorHistory. | The master plan's EditorSelectionResolver is the entry point to these two policies. Projection maps positions and classifies spans. Capabilities determine eligible spans, command availability and mixed state. Neither reads native views or mutates selection. |
| Native editing | HaruEditor owns `NativeTextSystem.swift` and, if the prototype succeeds, `HaruTextLayoutManager.swift`. ListTextView and MobileWriting retain platform input, tracking, accessibility and first-responder responsibilities. | TextKit owns shaping, wrapping and caret geometry. The active native view owns live ranges. Only a native request or a validated edit or restoration can move them. |
| Selection presentation | HaruEditor owns `EditorSelectionCoordinator.swift` and `SelectionGeometry.swift`. Add `SelectionRenderer.swift` only if native segment customization needs a separate painting adapter or fails the prototype. HaruComponents/Attachments owns `AttachmentPresentation.swift` for per-view membership, subscriptions and derived outline and control visibility. MobileWriting uses a UIKit adapter with the same semantic inputs. | The coordinator derives immutable snapshots. Geometry reads laid-out fragments through EditorGeometry. The chosen painting path and SelectionBar consume the same geometry. Painting and placement are read-only. Toolbar actions enter the shared command router. |
| Interaction ownership | HaruComponents/Attachments keeps InlineAttachment, HaruComponents/Editor keeps EditorStyle, and HaruInteraction/Ownership keeps the macOS-only InteractionContext. Table and cell responders own their local gestures. UIKit uses native permissions and touch interactions. | Pointer capture, modal blocking and editability gate actions independently of membership. Hover cannot grant editing permission. No platform view or interaction context enters the shared document model. |

### Semantic endpoints and deletion

[PositionTransform](../../crates/haru-model/src/editor_v3/selection.rs#L139) currently covers text replacement, split and join. Extend mapping to distinguish preserved, relocated and deleted targets through moves, deletion and grid changes. For text retain each node ID, UTF-16 offset and affinity. For boundaries retain node ID and side. Address objects by block or inline occurrence. Cell text requires table ID, cell ID and offset, while rectangles require table ID and both directional cell IDs. Keep All explicit. Native offsets are temporary projection coordinates.

After deletion restore the nearest legal surviving caret according to affinity and validated containment. Never use that caret to retarget a destructive command or pending paste. Test moved rows and columns, deleted anchors, reversed cross-node ranges, repeated inline objects and whole-document selection through the [history migration](EDITOR_REFACTOR_PLAN.md#production-dispatch-and-history-cutover).

### Data flow and lifetime

1. **Input.** After native normalization, derive an immutable `EditorSelectionSnapshot` per view with record, document revision, selection generation, native ranges, known direction and affinity, optional typed selection, occurrence IDs, tracking, composition, focus and capabilities. During tracking or composition mark unsettled capabilities unavailable. A snapshot cannot set the native range. Keep geometry, subscriptions and view references outside it.
2. **Edit and restore.** [EditorSession.adoptSelection](../../apple/Packages/HaruDocument/EditorSession.swift#L52) currently constructs text selections. [BlockSelection](../../apple/Packages/HaruDocument/BlockSchema.swift#L207) currently distinguishes text, node and single-cell context. At a command boundary revalidate the snapshot and map the complete typed intent before dispatch. Never flatten a rectangle, object, boundary or multiple native ranges into one text span. Decline unsupported conversions. Use session selection for semantic handoff and bookmarks for restoration. Apply a mapped result once to the initiating view, then reconcile the actual normalized ranges. Other views map their own endpoints through the change. Never replay the initiating window's selection into them.
3. **Display.** Clamp to logical length, intersect with laid-out fragments, classify spans, query typographic runs and mounted object bounds, convert to editor-local points and clip again. Return text rectangles, break rectangles, occurrence-keyed object rectangles, optional leading and trailing text rectangles and visible bounds. Reject stale results on record, revision, selection, layout or viewport change. Scrolling can replace this result without changing selection.
4. **Attachment lifetime.** [The current single callback](../../apple/Packages/HaruComponents/Attachments/InlineAttachment.swift#L594) reads [mutable attachment state](../../apple/Packages/HaruComponents/Editor/EditorStyle.swift#L123). Restrict writes to the per-view presentation adapter. Views request selection via `onSelect`. Subscribe by view and occurrence, deliver current state on bind and cancel on replacement, unmount or editor teardown. Ignore callbacks from prior bindings. If attachment instances are shared, keep membership in the view adapter. Test two mounts of one file, remount during tracking and independent selection in two windows.

**Architecture acceptance.** Trace one backward mixed selection through drag, scroll, formatting, Undo and remote deletion. Require one settled snapshot per distinct normalized state, no presentation-to-input feedback, no duplicate transaction, no callback to a detached view and no toolbar task surviving a record change. Repeat with a second window, a folded section and a cell editor. Verify UIKit builds without HaruEditor.

## Migration sequence

### Phase 0 · Baseline and isolated prototype

Record the fixture below before changing [EditorOwner construction](../../apple/Packages/HaruEditor/Editor.swift#L649). Prototype a retained `NativeTextSystem` factory with storage, TextKit 2 content storage, a candidate `HaruTextLayoutManager`, container and ListTextView. Check object lifetime, width tracking, insets, fitted and scrolling hosts, theme and typography, attachment providers, undo bridge, IME, accessibility, outer scrolling and viewport layout. Use the proven construction path in hosts, benchmarks and tests. Keep a continuous editor and existing dependencies.

Compare native nonempty rich selection segments with tight typographic segments without tail extension. Verify the actual AppKit composite, including attachments and breaks. Preserve source mode, empty ranges, navigation, hit testing, caret reveal, suggestions and candidate windows. Reject a global segment override if these change. If segment customization fails, prototype a dedicated painter and prove native fill can be suppressed without losing native input. Transparent attributes alone are insufficient evidence. Ship one renderer. The hover correction can proceed independently.

### Phase 1 · Projection and coordination

- Implement `SelectionProjection` as the selection mapping part of the plan's resolver in HaruDocument. Extend [BlockSelection](../../apple/Packages/HaruDocument/BlockSchema.swift#L207) and reuse [Rust selection validation](../../crates/haru-model/src/editor_v3/selection.rs). Map collapsed and extended text, exact objects, cell rectangles, boundaries and logical Select All. A mixed range derives object membership. Clamp prefixes to valid content positions. Never use an image as a text point. If a mixed endpoint cannot be represented exactly, preserve the native range and decline lossy semantic commands pending a mapping extension. Preserve actual anchor and head when available. Neither sorted endpoints nor affinity establishes direction.
- Check record, projected revision, visibility and actual native spans after edits, replacement, folding and sync. Compare [projection rebuilding](../../apple/Packages/HaruDocument/EditorSession.swift#L520) with compatibility storage, especially one-unit versus multi-character dividers. Fall back to native storage for visual presentation on mismatch. Avoid stale semantic writes. Benchmark an ordered interval query in [ProjectionIndex](../../apple/Packages/HaruDocument/ProjectionIndex.swift#L260) targeting O(log N + K) for K hits among N spans, including overlapping parents, zero-length containers and hidden descendants.
- Give each view one main-actor `EditorSelectionCoordinator`. Feed [native range changes](../../apple/Packages/HaruEditor/ListTextView.swift#L1057), [delegate notifications](../../apple/Packages/HaruEditor/Editor.swift#L606), mouse tracking, focus, attachment mounts and document changes into one reconciliation method. Clamp logical bounds and protect prefixes before native application outside composition. Defer reentrant callbacks until native normalization finishes. Read all resulting ranges. Deduplicate by document revision, selection generation and lifecycle state.
- Snapshot ranges, direction where known, affinity, typed interpretation, occurrence membership, focus, tracking and composition. Keep mutable views and rectangles separate. During tracking dismiss floating controls and update visible membership and paint continuously. On settlement sanitize typing attributes, resolve capabilities and perform any coalescing boundary or clipboard preparation once. Selection and hover create no undo record, publication, persisted attributes or Loro/CloudKit state.

### Phase 2 · Geometry and compositing

Build `SelectionGeometry` on the plan's `EditorGeometry`. Intersect each native range with visible fragments and eligible content. Preserve TextKit visual order, bidi runs, actual selected spaces and code indentation. Return individual run rectangles, break indicators, object outlines and a logical toolbar anchor. Use unions only for placement. Cache against document, layout, selection and viewport generations. Scroll, width, font or attachment changes invalidate relevant geometry independently of semantic selection.

| Content | Visual selection |
| --- | --- |
| Body, headings, nested lists, quotes, callouts and code | Follow typographic advances per visual line. Exclude prefixes, checkboxes, quote rules, icons, gutters, card padding, margins and paragraph spacing. |
| Selected newline or empty row | Test a 2–4 pt indicator at the trailing or empty insertion position using actual line metrics. Exclude the EOF sentinel. |
| Inline code, highlights and entities | Preserve decoration and use native run or token bounds. |
| Media, files, drawings, tables and dividers | Outline displayed content. Use a subtle divider indicator. Delegate internal table selection to its owner. Exclude replacement characters from text fill. |

Paint back to front using theme tokens. Start with canvas and persistent decorations, then Find matches and current match, transient text selection, glyphs and content, caret and object outlines, then manipulation controls and menus. Keep native marked text legible and drag destinations independent. Test overlapping highlights in both appearances. Review [divider drawing](../../apple/Packages/HaruEditor/ListTextView.swift#L4778). Never write transient fill to storage.

### Phase 3 · Attachments, commands and integration

**Media.** [Current controls](../../apple/Packages/HaruComponents/Attachments/InlineAttachment.swift#L666) and the [media toolbar](../../apple/Packages/HaruComponents/Attachments/InlineAttachment.swift#L754) accept selection as hover. Give direct and range selection the identical outline. Hover alone shows permitted controls without selecting. Active resize keeps handles visible until completion. Gate pointer location, window eligibility, overlays and capture through [InteractionContext](../../apple/Packages/HaruInteraction/Ownership/InteractionContext.swift). Permit appropriate read-only preview or copy and disable crop and resize. Capture initial dimensions, preview live, commit once or restore on cancellation. Release capture on interruption.

Replace [reset and reapply](../../apple/Packages/HaruEditor/ListTextView.swift#L911) with a membership diff by node or native occurrence. Repeated uses of one file remain independent. Initialize replacement and newly mounted views from current membership even if the logical set is unchanged. Keep [attachment state](../../apple/Packages/HaruComponents/Editor/EditorStyle.swift#L93) as a derived cache only.

**Formatting.** Replace [toolbar geometry](../../apple/Packages/HaruEditor/SelectionBar.swift#L581) and [substring eligibility](../../apple/Packages/HaruEditor/SelectionBar.swift#L701) with shared geometry and `SelectionCapabilities` in the command resolver. Use eligible body, heading and callout runs for mark state and execution. Skip prefixes, separators, code and objects for ordinary marks. Apply mixed edits in one transaction. Disable unsafe conversions. Use contextual code, table and object commands. Hide the floating bar for caret, empty-only and object-only ranges, tracking and composition. On settlement follow one logical text anchor through ancestor scrolling. Hide offscreen and restore on return. Invalidate delayed work on generation, focus or record changes.

**Subsystem boundaries**

- Keep [protectedSelection](../../apple/Packages/HaruDocument/ListProjection.swift#L61) and full structural ranges for copy, cut and delete. A paint mask cannot decide editing scope. Prefer visible ordinary selection and full subtree commands, subject to folded clipboard and deletion compatibility tests.
- Document selection owns a crossed or selected table. Grid interaction owns selected cells and the cell editor owns its text. Clear competing active states on transfer. Escape unwinds local ownership first.
- Keep structural drag geometry independent. Give [drag snapshots](../../apple/Packages/HaruEditor/ListTextView.swift#L1988) a presentation mode excluding transient state. Isolate any temporary native selection change from history, coordinator and toolbar.
- During Korean, Japanese and Chinese composition keep native marked text authoritative. Defer semantic normalization, prefix repair and projection replacement. On commit reconcile once. For external changes map and validate endpoints, restore native selection, refresh membership and discard stale targets. Test deleted targets and independent windows. Restore directional, mixed, object and table bookmarks via EditorHistory, including after resize.
- Share projection and capabilities on UIKit. Preserve native touch handles, contextual actions, accessible manipulation and iPad keyboard and pointer support. Review [mobile selection invalidation](../../apple/Packages/HaruComponents/Editor/MobileWriting.swift) and request layout only for changed metrics.

### Phase 4 · Retirement and evidence

After parity checks remove originalSelectionStyle, conditional transparency, highlightedEmbeds resets, selection-driven hover, deprecated callbacks, duplicate notifications, independent toolbar measurements and raw eligibility, and superseded construction and painting paths. Delegate selectedBlock helpers where needed. Keep native viewport layout, prefix protection, semantic history and existing Rust selection types unless a failing case requires an extension.

## Release evidence

Build one real mixed document with heading, styled and wrapped prose, empty rows, nested ordered and bullet lists, both task states, Swift code with Korean and family emoji, quote, callout, two image occurrences separated by prose, table, divider and final paragraph. Repeat at different widths, appearances and font sizes. Extend EditorSurfaces, NativeCaret, Lists, Benchmark and CaptureVideo plus Rust selection and replica mapping tests. Use the [platform checks](EDITOR_REFACTOR_PLAN.md#retirement-and-rollout).

Assert nonempty visible text rectangles for eligible selected text, zero intersections with image bounds and gutters, unchanged document height, paragraph and attachment bounds and revision. Compare frames as a secondary check. Measure cold layout, repeated dragging, scrolling and Select All on a 1 MB document. Only visible fragments need paint geometry. Clipboard extraction still covers the logical selection.

Proposed 120 Hz targets within an 8.33 ms frame are p95 below 0.5 ms for reconciliation, 1 ms for visible geometry and 1 ms for painting overhead. Require zero unchanged membership callbacks, hover mutations, selection publications and selection-induced full layout passes. Record device, build, fixture and baseline before assessing these targets.

## Guide acceptance checklist

### Text selection geometry

- [ ] Single-line partial selection
- [ ] Multiline selection without full-width fill
- [ ] Soft-wrapped lines
- [ ] Explicit selected line breaks
- [ ] Empty paragraphs and empty list items
- [ ] Korean, Japanese, emoji and combined Unicode characters
- [ ] RTL and bidirectional text
- [ ] Forward and backward selection
- [ ] Trailing sentinel excluded

### Rich document rendering

- [ ] Code card background and border preserved
- [ ] Code line numbers remain visible
- [ ] Callout icon and background preserved
- [ ] List markers excluded from text fill
- [ ] Inline code and persistent highlights remain legible
- [ ] No text highlight surrounding selected images
- [ ] Identical direct and range-selected object outlines
- [ ] Table boundary and internal cell selection

### Interaction lifecycle

- [ ] Attachment controls appear on hover, not selection
- [ ] Hover controls disappear when pointer leaves
- [ ] Resize controls persist during active resize
- [ ] Range dragging updates object selection continuously
- [ ] No formatting toolbar during active text drag
- [ ] Click elsewhere updates selection and controls
- [ ] Modal overlays suppress underlying hover
- [ ] Escape dismisses the correct interaction
- [ ] Focus loss and restoration behave correctly
- [ ] Attachment replacement preserves correct membership

### Editing correctness

- [ ] Copy and cut preserve document structure
- [ ] Mixed-range formatting skips ineligible objects
- [ ] Undo and redo restore the intended selection
- [ ] IME composition remains native and correct
- [ ] Drag snapshots exclude transient selection
- [ ] External edits remap selection safely
- [ ] Multiple windows maintain independent selections
- [ ] Folded content follows explicit selection policy

### Performance and cleanup

- [ ] Selection-only changes do not publish document mutations
- [ ] Selection-only changes do not force document-wide layout
- [ ] No repeated attachment callbacks for unchanged membership
- [ ] No stale toolbar presentation tasks
- [ ] Large mixed documents remain responsive at 120 Hz
- [ ] Light and dark appearance verified
- [ ] All obsolete rendering and selection paths removed

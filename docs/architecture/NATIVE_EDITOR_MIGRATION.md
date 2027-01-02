# Native editor migration acceptance contract

This amendment supersedes the sequencing in the initial audit. A check below requires behavior and removal of superseded production paths. The initial investigation used master 621ba86 plus local changes. Implementation and runtime evidence should be tracked separately.

## A. Native interaction and presentation

This work can ship independently of V3 persistence. Use InteractionContext for eligibility and immediate cancellation on ownership loss, including stationary pointers and child panels. Keep Haru menus, managed tooltips, custom focus styling and current task virtualization. New macOS controls use AppKit. Use native responders, cursor APIs, appearance propagation and TextKit 2. Optional collection-view experiments are outside this migration.

The shared keyboard decision preserves composition and applicable suggestions, code, table and list operations. In ordinary text, empty allows traversal both ways, document start allows Shift-Tab, end allows Tab and interior positions or range selections stay in the editor. The form owns the actual destination, including description back to title. Only committed slash input at logical line start or after whitespace opens commands. Recheck the original trigger when editing a query.

### Unified native editor gutter

One native gutter owns a permanent 24–28 pt lane outside text per editor. Clip its drawing and hit testing to that lane. Both icons share a horizontal center. Resolve TextKit line geometry using block identity and the active selection. A blocking scope or composition hides controls and cancels interaction. During an eligible drag pin the source. On macOS, hovering a nonempty block within the gutter or the first 8 pt of the text column gives its move handle precedence over an active empty paragraph’s insertion caret. Only the gutter accepts a grip drag. Move list subtrees and objects as units. Full document editors move whole heading sections. Embedded macOS editors move the heading paragraph alone. The macOS drag preview uses the rendered block at its original size and disappears on release. An empty paragraph without a caret never generates a plus. When the hover ends, restore the eligible caret target. UIKit provides corresponding selection, touch and pointer access.

Use interruptible transitions of 100 ms for opacity and 120 ms for icon changes. Animate position for 140 ms only when the pointer moves between block targets. Cancel that motion on return to the caret, scroll or resize. Reconcile the anchor after native layout. Keep the plus within one point of the caret’s vertical center through selection changes, Return, Backspace and reflow. Clip at the viewport edge without shifting the center. A protected list prefix alone does not count as paragraph content. Reduce Motion removes position animation. For moves inside a macOS editor, track the pointer through release with a closed hand. Capture whole selected blocks without the selection highlight when the grip belongs to the selection. Use the same source range for the preview, guide and single undoable edit. Escape, loss of focus or a stale document revision cancels the move. External drops continue through AppKit drag sessions. Test clipping at narrow widths and after resizing, zoom and scrolling.

### Geometry measurements

Compare native content frames, TextKit fragment origins, baselines, caret heights and viewport offsets before and after each transition. Hold width and scale fixed. Test presentation and dismissal, including interrupted transitions.

| Transition | Invariant |
|---|---|
| Hover or focus | Content and field frames stay fixed |
| Checkbox | Text origin and line metrics stay fixed |
| Gutter icon change, suggestions | No text reflow or displacement |
| Theme | No logical geometry, history or document revision change |
| Async result with same dimensions | Repaint without layout invalidation |
| Modal | Underlying viewport stays fixed |
| Text scale | Intentional reflow preserves selection, responder, undo and visible anchor |

### V3 regression requirement for list transitions

Rendered paragraph attributes, native typing attributes and insertion geometry must derive from the same resolved semantic block context. Entering, exiting or toggling list formatting must never produce transient disagreement between those metrics.

The semantic editor supplies the block identity, kind, nesting level and position within the list group. `HaruDocumentTypography` resolves line height, spacing and indentation for that context. Apply those metrics to attributed text, paragraph terminators, empty paragraphs (including the final paragraph without a terminator) and native typing attributes. TextKit 2 lays out the result. Use the resulting line fragment for the native insertion indicator, list marker and gutter positioning. Never compensate with manual caret offsets or animation.

**Native verification pending.** On AppKit and UIKit, convert an empty paragraph to a bullet, numbered item and checklist, toggle each off, and press Return on an empty numbered item to exit the list. Repeat between populated paragraphs and at document end. Include a control that inserts a new paragraph.

At fixed width and scale, trace the block and selection before the command, at each native attribute and selection update, and on every displayed layout pass through the settled frame. Compare rendered and typing paragraph styles with the resolved metrics. Record the fragment origin, baseline, caret rect, visible marker and gutter centers, viewport offset and following block origin in consistent coordinates. When the plus targets the caret line, both must share its vertical center. Allow movement explained by a new paragraph, resolved spacing or wrapping from indentation. Fail on any unexplained vertical jump, even if it corrects itself on the next frame.

## B. Semantic editing integration

Rust EditorEngine validates schema and computes transformations. The Rust replica EditorSession owns committed operations, history and replication. Swift EditorSession adopts native input and projects semantic selections. EditorProjection reconciles affected native storage ranges. AppKit and UIKit handle text input, composition, selection interaction, drawing and layout. Share committed state and revision per document. Keep selection, focus, viewport, composition and visibility per view.

Carry real before and resulting semantic selections, base revision, origin and history grouping through each transaction. Reject stale or incomplete results before publication. Publish once. Undo must restore the initiating view's selection without changing another window's focus.

The first release fixture starts with a paragraph, types a bullet, numbered or checklist prefix, commits a structural command, maps the caret to content offset zero, tests boundary movement and atomic Backspace, then undoes, redoes, saves and reopens. Check stable identity, marks, checked state, nesting, selection and text. The native adapter projects block and inline coordinates from the semantic document.

## C. Persistence and replication

Use the same fixtures as B. Transport typed V3 payloads through entities, local storage, replica import/export, history and recovery. Derive search and export projections. Check old-client rejection, interruption and idempotent migration, two-device concurrent edits, recovery and restart.

## Exit gates

These checks describe the live editor contract. Runtime coverage and rollout limits are recorded below.

The checks apply to live rich editors. Plain Markdown source editing remains a distinct mode. V3 is the sole writable rich document format for all three apps. No existing library is upgraded by running the tests.

| Gate | Required behavior | Evidence |
|---|---|---|
| 1 | One rich list command path | Typed conversion, splitting, unwrapping and toggle use Rust steps. Toolbar, slash and list Tab dispatch ReconcileListCommand against the same source revision. Rust verifies the source and uses one prefix planner for both the semantic change and the native patches. Native storage applies UTF-16 patches while retaining attributes. |
| 2 | No editable marker positions | Both native adapters clamp selections and reject partial replacements. The surface tests probe every offset of five prefix shapes, native movement and character-by-character checklist input. |
| 3 | One insertion gutter | The dedicated SwiftUI overlay is gone. AppKit and UIKit reserve 28 points for one native control. |
| 4 | Native document dragging | AppKit and UIKit own the drag session, preview lifecycle and drop callback. The document drag monitor, cursor stack and UIKit pan overlay were removed. |
| 5 | Shared outline document | One library record owns the source and revision. The outline uses that state and validates a proposed edit before publication. A second outline receiving the old record revision must see the committed section order. |
| 6 | One authoritative undo history | Rust orders event IDs per document. Swift keeps attributed payloads, view endpoints and the last acknowledged order. A second view cannot erase the ledger by mounting or changing focus. Tests exercise routing, rollback and three-step undo and redo. |
| 7 | Conditional Tab traversal | AppKit key-view tests exercise forward and backward traversal, interior carets and range selections. UIKit shares the boundary predicate. |
| 8 | One slash predicate | EditorKeyboard checks logical starts and Unicode whitespace on insertion and query validation. |
| 9 | Appearance is presentation-only | AppKit checks text, semantic runs, revision, selection and undo depth under an appearance change. Async results with identical bounds request only repaint. |
| 10 | Compatible payloads and no legacy writes after cutover | The store rejects malformed and downgraded writes. A typed envelope carries V3 through storage and replication. A two-store test merges concurrent checklist and text changes, rebuilds the compatibility projection from the merged tree and checks restart. |

## Regression coverage

| Suite | What to check |
|---|---|
| [EditorSurfaces](../../tests/ux/EditorSurfaces.swift) | Character-by-character checklist entry, semantic list commands, selection, native history, document sharing, IME, gutter and block movement |
| [Lists](../../tests/editor/Lists.swift) | Native key-view traversal, text sizing and appearance, editing, undo coalescing and layout diagnostics |
| [NativeInteraction](../../tests/interaction/NativeInteraction.swift) | Blocking surfaces, hover cancellation and interaction ownership |
| [Rust model](../../crates/haru-model/src/editor_v3/transaction.rs) | Invalid source and range rejection, mark offsets, structural results and transaction inverses |
| [Storage](../../crates/haru-storage/tests/rich_documents.rs) | Typed saves, old-client behavior, replication, search, history and reopening |

A native test build must link the current haru-ffi static library. Use an isolated temporary store for the storage tests. Exercise upgrades from historical databases and new V3 libraries separately. Treat a TextKit diagnostic as a failure even if the process exits successfully.

## Verification record

- The full AppKit Lists suite passed without the TextKit nil-content-manager diagnostic. When undo removes text immediately before a newline, the native replacement preserves the attributed terminator. The semantic projection excludes that unchanged terminator from the deletion. The regression checks the combined edit range, both undo and redo steps and their caret positions. The repository check script fails on a recurrence of the diagnostic.
- The locked, offline Rust workspace run passed 445 tests with six ignored. The separate 652-example CommonMark run compared the original and restored V3 trees for equality. The workspace suite exercises migration, search, recovery, command dispatch, undo and replication. The compatibility matrix opens copies of schema 12–14 libraries. Schema 15 cases cover both plain and rich rows.
- The AppKit editor suite typed a checklist, saved its typed payload through UniFFI and verified the complete document and body using a second SQLite connection. The isolated native interaction and Tasks editor workflow suites also passed.
- macOS Notes and Journal passed whole-module type checking. Tasks, Notes and Journal passed the equivalent iOS 17 target checks.
- Interaction and localization checks passed across the supported targets.

## Validation scope

The AppKit suites use isolated test stores and offscreen windows. Swift type checking covers Tasks, Notes and Journal for the iOS 17 target. The UIKit editor surface suite runs separately on an iPhone simulator. Physical-device behavior needs separate runtime evidence. A unit check of routing cannot certify animation quality, VoiceOver, scrolling or pointer ergonomics.

## Writable document and native projection

The entity carries a typed V3 tree. The native block array and UTF-16 positions are projections. A publication hands the validated tree and the exact blocks that produced it to the library together, so a paste cannot allocate a second set of object IDs during save. For incremental edits, expand the changed range to include complete affected groups, then replace the corresponding V3 roots. Preserve unchanged roots outside the range. Initial loads and ambiguous identity mappings use full conversion to avoid losing content. Unsupported projections remain readable without allowing an edit to flatten the original document.

The Rust session checks the expected ledger revision and semantic transaction revision before committing. Replace All plans steps against the current source, then uses the same command path as structural edits. Native composition and attributed undo fragments stay with the view. Rust owns undo ordering and rejects stale operations.

Replica nodes use a Loro tree for order, Loro text for text and formatting ranges, and stable per-cell containers for table text. A deterministic initial replica snapshot gives peers the same tree operations when they migrate the same source independently. Test concurrent migration separately from concurrent edits to a previously shared V3 document.

## Opening an existing library

Schema 16 creates a pre-upgrade checkpoint for an existing on-disk library. It upgrades eligible plain and V2 rows in a SQLite transaction. The conversion preserves entity revisions and block identities. Rows that fail conversion or validation, and rows paused for repair, remain in their original form. Keep a verified backup with its attachments before updating a production library. Opening a pre-upgrade backup in an older build requires a separate, unsynced recovery location.

The current replica packet format is 12. The tree supplies the body and native blocks for search, export and display. The production replica API rejects untyped document writes. The storage tests use a development-only historical fixture generator to exercise previous packet encodings. Native editing requires a faithful projection. Preserve the typed document when a projection is unavailable. A plain-text API edit to an existing formatted document must go through a deliberate semantic replacement.

The secure zone requires the owner to sign the document format upgrade. It uses the server change tag to reject a stale manifest. The client retains pending writes if publication fails. Late legacy rich packets for upgraded documents remain in the inbox with a reason. Compatible packets in the same batch can still apply. Verify upgrade, offline queues, legacy import, owner and secondary device behavior against a disposable CloudKit library before rolling out to existing synced libraries. Local replica tests do not exercise the CloudKit server.

## Local cutover verification

The Rust workspace run passed 450 tests with six ignored. The separate rich document run including ignored fixtures passed 12 tests, including the 652-example CommonMark corpus. Native checks covered macOS editor surfaces, lists, task editing and interaction ownership, plus UIKit editor surfaces on an iOS simulator.

Two consecutive optimized Tasks runs passed the strict rich-block operation audit. Each sampled 381 typing operations and 36 Return operations above an image. The slower p95 was 7.64 ms for typing and 9.67 ms for Return. Accepting a slash command left the outer scroll position unchanged in both runs. These measurements cover this fixture and machine. Repeat on target hardware and verify VoiceOver and physical-device input before release.

The native two-process replica test passed in plain and encrypted modes using the rebuilt release FFI. Both isolated libraries received retries and concurrent offline edits before verification. Each verified the resulting text and checklist, task metadata and links, and attachment payloads in Tasks, Notes and Journal. This test uses local packet exchange.

## V3 cutover audit

The numbering follows section 33 of the cutover guide. Covered means the implementation is present and supported by code review or automated checks. Partial identifies verification that still requires a live service or assistive technology.

| # | Criterion | Status | Evidence and boundary |
|---|---|---|---|
| 1 | No production V2 document creation | Covered | Storage upgrades untyped input before persistence. Creation and import use `rich::upgrade_document`. |
| 2 | One writable format without flags | Covered | V3 is mandatory for production document edits. Format numbers still identify historical data. |
| 3 | Body edits go through typed documents | Covered | Swift body bindings produce semantic replacements. Rust validates the derived body and embeds. The Notes inspector now saves the projected blocks and V3 payload together. |
| 4 | No independent replicated document JSON | Covered | The scalar Loro map omits `richDocumentV3`. The replicated tree owns document state. |
| 5 | No competing Loro body writes | Covered | `Document::edit` rejects untyped writes. The historical writer is restricted to test fixtures. |
| 6 | Structural operations use semantics | Covered | List marker recognition is native. Committed rich operations require a semantic transaction. Rust expands the edit to complete affected groups and checks the source for stale changes outside the requested range. |
| 7 | List markers cannot receive the caret | Covered | `ListProjection` clamps selection and guards native edits. The AppKit suite exercises movement, deletion and selection. |
| 8 | One Rust command execution path | Covered | Replica transactions prepare changes with `EditorEngine`. The Swift session supplies the base revision and validates publication. |
| 9 | Outline uses the shared document | Covered | `OutlineNavigatorModel` requires a shared document. Rich outline commands use the Rust native projection. The two-view test checks revision, ordering and styled list content. |
| 10 | Rust orders committed undo history | Covered | Rust orders undo and redo. Native views retain attributed fragments and restore selection. Native tests cover Replace All and checklist history. |
| 11 | One native macOS gutter | Covered | AppKit owns the insertion and move controls. Native tests exercise contextual handles. |
| 12 | Native drag sessions | Covered | Native drag sessions use semantic destinations. The block test checks distinct drop positions across consecutive blank paragraphs. |
| 13 | Contextual Tab handling | Covered | `EditorKeyboard.shouldTraverseFocus` covers boundary traversal, composition and editor-specific operations. |
| 14 | Shared slash eligibility | Covered | `EditorSuggestions` delegates boundary checks to `EditorKeyboard.isSlashTriggerBoundary`. |
| 15 | Appearance preserves revisions | Covered | `Lists.swift` asserts appearance changes preserve text, marks, revision, undo depth and selection. |
| 16 | Validation, persistence and history | Covered | Rust storage and native entity tests exercise validation, reopen and history. |
| 17 | Inbound and outbound V3 replication | Covered | Format 12 uses typed replicated nodes. The two-process suite exercises plain and encrypted offline exchange and retries. |
| 18 | Migration preserves content and references | Covered | Schema 16 checkpoints existing libraries and preserves failed migrations. Verify each live library separately. |
| 19 | Legacy writes fenced after upgrade | Partial | Signed policy upgrades gate sync. Late legacy rich packets are quarantined. Live server enforcement still needs a disposable signed zone. |
| 20 | Historical compatibility isolated | Covered | Historical decoding and fixture generation remain for compatibility and recovery. |
| 21 | All rich editor surfaces use V3 | Covered | Notes, Tasks and Journal share the native V3 publication path on macOS and iOS. |
| 22 | All producers write V3 | Covered | Creation, import, capture and restoration pass through typed persistence. Storage checks the resulting projection. |
| 23 | IME and accessibility parity | Partial | AppKit marked text, Hangul composition and gutter button roles and labels are covered. Physical input and a manual VoiceOver pass remain unverified. |
| 24 | Native performance regressions | Covered | The optimized Tasks audit with rich media passed. Measurements apply to the test machine. |
| 25 | Obsolete flags and tests removed | Covered | Legacy runtime switches were removed. Historical tests still exercise recovery. |

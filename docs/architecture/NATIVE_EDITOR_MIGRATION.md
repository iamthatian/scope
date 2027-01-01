# Native editor migration acceptance contract

This amendment supersedes the sequencing in the initial audit. A check below requires behavior and removal of superseded production paths. The initial investigation used master 621ba86 plus local changes. Implementation and runtime evidence should be tracked separately.

## A. Native interaction and presentation

This work can ship independently of V3 persistence. Use InteractionContext for eligibility and immediate cancellation on ownership loss, including stationary pointers and child panels. Keep Haru menus, managed tooltips, custom focus styling and current task virtualization. New macOS controls use AppKit. Use native responders, cursor APIs, appearance propagation and TextKit 2. Optional collection-view experiments are outside this migration.

The shared keyboard decision preserves composition and applicable suggestions, code, table and list operations. In ordinary text, empty allows traversal both ways, document start allows Shift-Tab, end allows Tab and interior positions or range selections stay in the editor. The form owns the actual destination, including description back to title. Only committed slash input at logical line start or after whitespace opens commands. Recheck the original trigger when editing a query.

### Unified native editor gutter

One native gutter owns a permanent 24–28 pt lane outside text per editor. Clip its drawing and hit testing to that lane. Both icons share a horizontal center. Resolve TextKit line geometry using block identity and the active selection. A blocking scope or composition hides controls and cancels interaction. During an eligible drag pin the source. Otherwise a hovered nonempty block takes precedence over an active empty paragraph's insertion caret. Move whole heading sections, list subtrees and objects. An empty paragraph without a caret never generates a plus. When the hover ends, restore the eligible caret target. UIKit provides corresponding selection, touch and pointer access.

Use interruptible Core Animation transitions. Start with 100 ms for opacity, 120 ms for icon change and 140 ms for vertical movement. Track scroll geometry immediately. Reduce Motion removes position animation. Use native drag sessions with custom previews and semantic destination validation. Test clipping at narrow widths and after resizing, zoom and scrolling.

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

## B. Semantic editing integration

Rust EditorEngine validates schema and computes transformations. The Rust replica EditorSession owns committed operations, history and replication. Swift EditorSession adopts native input and projects semantic selections. EditorProjection reconciles affected native storage ranges. AppKit and UIKit handle text input, composition, selection interaction, drawing and layout. Share committed state and revision per document. Keep selection, focus, viewport, composition and visibility per view.

Carry real before and resulting semantic selections, base revision, origin and history grouping through each transaction. Reject stale or incomplete results before publication. Publish once. Undo must restore the initiating view's selection without changing another window's focus.

The first release fixture starts with a paragraph, types a bullet, numbered or checklist prefix, commits a structural command, maps the caret to content offset zero, tests boundary movement and atomic Backspace, then undoes, redoes, saves and reopens. Check stable identity, marks, checked state, nesting, selection and text. A V2 projection may adapt storage during rollout. Do not add an independent list mutation engine. Extend the same path to richer structures after this fixture passes.

## C. Persistence and replication

Use the same fixtures as B. Transport typed V3 payloads through entities, local storage, replica import/export, history and recovery. Derive search and export projections. Verify old-client rejection, interruption and idempotent migration, two-device concurrent edits, recovery and restart before default activation. Keep V3 opt-in until the full path passes.

## Exit gates

All ten implementation checks passed review for the live editor and the opt-in storage path. Runtime coverage and rollout limits are recorded below.

The checks apply to live rich editors. Plain Markdown source editing remains a distinct mode. The V3 cutover is an explicit per-store setting. No existing library is upgraded by running the tests.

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
| 10 | Compatible payloads and no legacy writes after cutover | The opt-in store rejects malformed and downgraded writes. A typed envelope carries V3 through storage and replication. A two-store test merges concurrent checklist and text changes, rebuilds the compatibility projection from the merged tree and checks restart. |

## Regression coverage

| Suite | What to check |
|---|---|
| [EditorSurfaces](../../tests/ux/EditorSurfaces.swift) | Character-by-character checklist entry, semantic list commands, selection, native history, document sharing, IME, gutter and block movement |
| [Lists](../../tests/editor/Lists.swift) | Native key-view traversal, text sizing and appearance, editing, undo coalescing and layout diagnostics |
| [NativeInteraction](../../tests/interaction/NativeInteraction.swift) | Blocking surfaces, hover cancellation and interaction ownership |
| [Rust model](../../crates/haru-model/src/editor_v3/transaction.rs) | Invalid source and range rejection, mark offsets, structural results and transaction inverses |
| [Storage](../../crates/haru-storage/tests/rich_documents.rs) | Typed saves, old-client behavior, replication, search, history and reopening |

A native test build must link the current haru-ffi static library. Use an isolated temporary store for the storage tests. Exercise the normal V2 default and the V3 opt-in separately. Treat a TextKit diagnostic as a failure even if the process exits successfully.

## Verification record

- The full AppKit Lists suite passed without the TextKit nil-content-manager diagnostic. When undo removes text immediately before a newline, the native replacement preserves the attributed terminator. The semantic projection excludes that unchanged terminator from the deletion. The regression checks the combined edit range, both undo and redo steps and their caret positions. The repository check script fails on a recurrence of the diagnostic.
- The locked, offline Rust workspace run passed 427 tests. Six tests were ignored, covering optional benchmarks and fixture-dependent checks.
- The AppKit editor suite typed a checklist, saved its typed payload through UniFFI and verified the complete document and body using a second SQLite connection. The isolated native interaction and Tasks editor workflow suites also passed.
- macOS Notes and Journal passed whole-module type checking. Tasks, Notes and Journal passed the equivalent iOS 17 target checks.
- Interaction and localization checks passed across the supported targets.

## Validation scope

The AppKit suites use isolated test stores and offscreen windows. Swift type checking covers Tasks, Notes and Journal for the iOS 17 target. Native simulator and physical-device behavior require separate runtime evidence. A unit check of routing cannot certify animation quality, VoiceOver, scrolling or pointer ergonomics.

Storage defaults to V2 for existing libraries. HARU_EDITOR_V3_STORAGE=1 enables the opt-in store contract and Swift producer together. Documents that cannot be represented faithfully in native compatibility storage must retain their typed payload and remain read-only in that editor.

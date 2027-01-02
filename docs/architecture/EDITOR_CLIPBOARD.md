# Structural clipboard and transfer

Proposed V3 migration for [the master plan](EDITOR_REFACTOR_PLAN.md), based on the supplied remediation guide §§11–14 and source at `c85e72c`. Preserve existing interoperability during cutover. The tests below are release criteria.

## Implementation update

The [Rust slice engine](../../crates/haru-model/src/editor_v3/slice.rs) validates the selection, destination and resource manifest. Both native hosts offer the [V3 representation](../../apple/Packages/HaruDocument/EditorProjection.swift) for supported text, headings, lists, blockquotes, canonical callouts and media. A resource ID alone does not grant access. The destination must independently resolve each ID and match the supplied media key. The adapter previews a structural fit and checks for a lossless native projection before dispatch. AppKit no longer inserts a cached attributed snapshot into an empty destination.

As of `7fddf3f`, the 32,768 UTF-16 threshold selects a performance strategy. It no longer excludes a document from structural transfer. A partial selection of up to 4,096 units in an ordinary paragraph of up to 8,192 units can use a local preview. The local document stays isolated and the resulting edit goes through the live host. A whole paragraph, a list, an object or a multiline selection requires structural context. The encoded envelope limit is 4 MiB. Both hosts retain portable and legacy representations for interoperability, including cross-record imports requiring actual bytes and source-backed tables whose cell identities cannot round-trip.

[Native clipboard tests](../../tests/editor/StructuralClipboardTests.swift) cover Unicode, marks, fresh identities, lossy quote projections, large documents and resource mismatches. The [native comparison](../../tests/editor/comparison/Native.swift) checks paste, one revision advance and replay.

## Original limits before implementation

- [DocumentSlice.extract](../../crates/haru-model/src/editor_v3/slice.rs#L19) handles All and object selections. Same-node partial text becomes a paragraph. Multi-node lookup searches root children, converts text edges into paragraphs and uses (1, 1) openness. Cells and boundaries fall through to empty. An empty boundary copy can be legitimate. Insertion at that boundary still needs a defined target.
- [paste_into](../../crates/haru-model/src/editor_v3/slice.rs#L110) has a narrow inline replacement case. The general branch inserts rekeyed root clones after the target or at document end. It does not generally replace the selected content. Switching codecs alone would preserve this defect.
- [AppKit](../../apple/Packages/HaruEditor/ListTextView.swift#L3557) can reuse a local attributed snapshot in empty storage, rebinding objects. [UIKit](../../apple/Packages/HaruComponents/Editor/MobileWriting.swift#L585) routes pasteboard data through EditorPaste. [Shared formats](../../apple/Packages/HaruInteraction/DragDrop/ClipboardTransfer.swift#L11) include native V2, entity fragments, Markdown and embeds. [HaruPasteContext](../../apple/Packages/HaruInteraction/DragDrop/ClipboardTransfer.swift#L39) defines a native range and IDs. No other reference to that type was found in apple or tests. Trace each deferred provider and wire real callbacks before relying on it.

## Gate 8 · Semantic extraction and replacement

Extend DocumentSlice and the V3 transaction engine. Extract both selection directions by ancestor path, preserve marks, partial edges, actual open depths, required wrappers, cell IDs and resource references. Preserve selection direction separately from ordered content. Represent empty, unsupported and invalid extraction distinctly. Copy a collapsed boundary as no content. Insert at its explicit side.

Implement a typed operation equivalent to `ReplaceSelectionWithSlice(selection, slice, policy)`. Resolve the current destination and permissions, remove the selected span in a candidate, fit open edges against schema and defining or isolated containers, allocate identities, normalize and validate. Return the resulting selection, inverse, changed IDs and position map in one transaction. Never append at EOF because resolution failed. Do not cut until export succeeds.

| Source and destination | Required fit |
| --- | --- |
| Partial paragraph or several paragraphs into prose | Merge compatible inline edges. Split for interior blocks. Preserve unselected prefix, suffix and receiving marks. |
| Nested list into compatible list or empty document | Preserve nesting and ordinal intent. Close required ancestors in an empty root. |
| Block image or whole table into prose | Split prose where required and insert a typed object. Preserve trailing access. |
| Cells into a grid | Fit a rectangle, preserve blank cells, validate spans and enforce the table fill policy before commit. |
| Prose into code or rich content into task title | Use literal code text or single-line title text. |
| Unsupported or inaccessible content | Use an authorized portable fallback or reject explicitly before mutation. |

## Gate 9 · Representations and destination policy

Copy from the semantic selection into a versioned V3 document fragment containing the slice, resource manifest and portable fallback. Exclude view objects, layout, callbacks and responder state. Keep cross-app entity transfers distinct. Continue reading V2. Publish appropriate HTML, RTF, Markdown, plain text, TSV and file or image representations. Validate access before exporting any representation, including fallback text and locked Journal content.

Keep [HaruClipboardPlanner](../../apple/Packages/HaruInteraction/DragDrop/ClipboardTransfer.swift#L233) and [plan_paste](../../crates/haru-model/src/clipboard.rs#L1168). Platform adapters enumerate available types and deliver bytes. Shared policy chooses intent and representation, decodes and sanitizes, applies extension rules then fits the candidate. Validate version, resource access, size, nesting, URL schemes and payload structure before import. Test malformed fragments, unsafe URLs and oversized assets without partially staging content.

| Target | Automatic behavior |
| --- | --- |
| Rich document | Prefer valid V3, then compatible legacy or best supported rich representation and portable fallback. A copied URL over eligible text links the literal label. |
| Plain field, code, title | Plain text, literal source, single-line text respectively. |
| Table cell or grid | Fit text, TSV or structured cells according to focus. |
| Task list, note collection, Journal timeline | Ask the host to import authorized entities or create appropriate records. Support multiline task creation. |
| Attachment collection | Import permitted resources as files. |

Explicit Paste and Match Style retains compatible structure with destination appearance. Paste as Plain Text inserts literal characters. Markdown invokes parsing, Link inserts a URL reference and Attachment imports material as a resource. Decline unavailable explicit modes instead of silently switching intent. These are policy targets. Host availability must be checked separately.

## Transfer and recovery

- Copy and duplicate allocate new node, inline occurrence and cell IDs. Reuse authorized resources within a document and resolve or import across documents. A copied reference retains an accessible entity target. Undo deletion restores original occurrence and reference. Keep referenced media alive while undo or redo can restore it.
- Internal moves preserve IDs and resources via semantic move. External drops use the paste pipeline. Cross-document moves require explicit transfer semantics, destination acceptance before source removal and recovery if source removal fails.
- Capture operation ID, document, revision, semantic bookmark and intent before async work. Load, validate and stage assets. Recheck access, document and target, map through intervening changes and commit all files once. Reject deleted or ambiguous targets. Cancel on switching records. Release staged assets on failure or cancellation and ignore duplicate completions.
- Keep the local snapshot optimization only if differential tests agree with ordinary semantic paste on structure, fresh IDs, resources, marks, selection, history, validation and reopen. Compare cold and warm first paste with objects and without, including 32,767–32,769 UTF-16 units. Disable the shortcut for unproven cases.

Run Rust slice and planner fixtures and actual copy, cut, paste and drop through both platform dispatchers. Cover reversed partial nested ranges, mixed blocks, repeated images, cell rectangles, cross-app transfer, lost access, delayed completion after edits or record switch, cancellation and multi-file Undo. Keep native V2 import after retiring attributed fragments as the primary rich format.

# Shared parsers and native clients

## Rich documents

Tasks, Notes and Journal share semantic document v2. A record has `richVersion: 2` and a nonempty `richBlocks` array. Each block has a stable ID, kind, text, local marks and ordered objects. Each line owns its terminating LF. An empty document and a trailing newline both end in an empty paragraph. Concatenating block text gives the exact `body` used for search. The `embeds` index must agree with the attachment references at object positions.

Marks and object positions use UTF-16 offsets within their block. Different mark kinds may overlap. Ranges cannot split surrogate pairs, overlap their own kind, or extend beyond the block. Each embedded object has a distinct occurrence ID. Media objects reference attachments, equations and diagrams retain source, and tables contain aligned rows of cells with local text and marks and optional column widths.

Apple clients use one contiguous TextKit projection and a block start index. A single edit replaces only the affected blocks. Compound edits rebuild the projection. Native clipboard fragments use v2 blocks. The Markdown parser returns temporary `richRuns` for interchange. Storage and replication reject v1 documents, including history and format 10 packets. Semantic edits persist v2 anchors in Loro and emit format 11. Unversioned plain input remains available for Markdown import.

Loro format 11 uses nonexpanding identity and style spans on the shared text. An empty final paragraph has no character to anchor to, so its ID lives in the replica fields. The replica reconstructs the block array after merging. Markdown export projects local marks and serializes typed tables at the boundary.

Run `cargo test -p haru-storage --test rich_documents` for encrypted reopen, rollback and recovery. With `HARU_EDITOR_FIXTURES` pointing to the directory containing CommonMark’s 652-example `spec.json`, append `-- --include-ignored` to check range validity and replica persistence across the corpus.

The importer turns table separators into tabs and stores alignment on each row. It retains wiki targets, image destinations, link titles, footnote labels, heading attributes, alert kinds, definition lists, math, dividers and superscript or subscript as semantic ranges. Apple editors collapse images and formulas to a single object replacement character with a JSON-encoded payload for alt text or the original equation. They rebase existing embed offsets at the same time. Stored image and math ranges from earlier versions are projected on load. A local image resolves from the library or inline data. HTTPS images use an ephemeral session without cookies, credentials, redirects or persistent caches and a 12 MiB transfer limit. Missing assets show their alternative text. The equation renderer lays out Haru-generated MathML. Paste accepts dollar delimiters, \(\ldots\) and \[\ldots\], plus standalone TeX expressions that begin with a command or a short mathematical left side. Code spans remain literal. Export normalizes delimiters and keeps the original expression in the payload.

### Offline diagrams and equations on Apple platforms

Tasks, Notes and Journal render Mermaid 13.0.0 and MathJax 3.2.2 from the local InlineRender resource folder. Paste a Mermaid declaration such as `flowchart LR` followed by its graph, or use a `mermaid` Markdown fence. For math use `$…$`, `$$…$$`, TeX delimiters, a standalone TeX expression, or a `math`, `mathjax`, `tex` or `latex` fence. Ordinary code blocks keep their text.

Inline rendering starts on demand. On macOS the app sends uncached previews to its bundled HaruPreview helper over a private socket. The helper inherits the app sandbox and exits after 12 seconds of inactivity. On iOS, WebKit setup runs in stages on the main actor, only after a request. See [first-paste measurements](DIAGRAM_BENCHMARKS.md) for the latency tradeoffs.

Each attachment carries its original source as a JSON string in a payload run. Markdown export restores the source. The editor shows a native equation preview while WebKit produces a transparent image. Each job uses an isolated, nonpersistent page with network access blocked. A memory cache reuses completed previews. Unavailable math rendering leaves the native preview in place. Invalid diagrams show a notice and retain their source. Mermaid reads YAML front matter and inline configuration directives locally, including titles, themes and diagram spacing. Paste them along with the diagram, either directly or in the same Markdown fence. Haru keeps strict security, SVG labels, content filtering and resource limits under app control. Haru accepts a limited `themeCSS` string in an init directive or a YAML scalar. It applies validated SVG properties to the detached image. The following example styles one node and all node labels.

```mermaid
---
config:
  theme: forest
  themeCSS: |
    #Draft rect { fill: #deeaf9; stroke: navy; rx: 6px; }
    .node text { font-weight: bold; }
---
flowchart LR
  Draft --> Review --> Publish
```

Selectors support a simple class, node ID or drawing element with one optional descendant. Supported properties include fill, stroke, stroke width and dashes, opacity, text color, selected local font families, font size and weight, rx and ry. External resources, arbitrary CSS, animations and filters are excluded. The parser inspects the first 64 KiB of text for CSS and bounds rules and matched elements. Mermaid 13 still handles its standard theme variables.

Mermaid accepts up to 1 MiB of UTF-8 source with a 1,000,000-character parser limit, 5,000 nodes, 5,000 edges, depth 100, 3 million units of layout work and 12 million characters of SVG. Diagrams have a 60-second rendering deadline. Equations retain the 64 KiB and ten-second limits. A deadline drops the WebKit view and ignores late results. It does not guarantee immediate process termination. Rendering runs locally with one active job, visible attachments first among queued jobs. Identical requests share work until their last listener cancels.

Inline bitmaps are capped at 2,048 pixels per side and three megapixels before padding. Very long or wide diagrams show a central detail. Click or tap the preview to open the full vector with Fit and zoom controls. The memory cache has a 32 MB cost target. Diagram previews use authenticated encryption with a device-only Keychain key in the app cache directory, capped at 64 MB and 128 entries. Cache misses, eviction or unavailable Keychain access leave the original document intact.

Run `python3 scripts/vendor-inline.py` to refresh the pinned libraries and notices from verified archives. Builds use the checked-in files directly. Run `scripts/check-inline-rendering.sh` for pixel and rejection checks, and `HARU_EDITOR_ONLY=1 scripts/check-task-workflows.sh` for editor integration.

Run `scripts/benchmark-diagrams.sh` for synthetic WebKit render, cache and typing measurements. Run `HARU_EDITOR_ONLY=1 HARU_DIAGRAM_BENCH=1 scripts/check-task-workflows.sh` to measure rich editor paste, typing, vector zoom and source preservation. The typing probes request an 8 ms sleep after each edit. The measured intervals include insertion, layout, scheduling and sleep. The 968 KB case uses padding comments to isolate source size from graph complexity.

### Native equation preview

The parser uses only the command dictionary from latex2mathml. Haru parses groups, escapes text and emits a closed set of MathML tags itself. Native layout supports fractions, indexed roots, binomials, superscripts, subscripts, explicit limits, over/under annotations, accents, boxes, mathematical alphabets, spacing and delimiters. Matrix variants, cases, aligned equations, gather and arrays share a grid layout. Column specifications and optional row spacing are consumed but do not control native layout.

Unknown control words display as inert names alongside their arguments. Incomplete, oversized or unsupported expressions get a bounded text preview of the formula. The original expression remains available for export. Standalone macro or diagram pastes (including fenced tikz, tex or latex snippets) use a math run with value "tex". The original payload survives export without extra delimiters. Expansion is local to the object and supports \newcommand, \renewcommand, \providecommand, \def with sequential parameters, \DeclareMathOperator and single-variable \foreach lists or integer ranges. The expander limits input, output, nesting, substitution count and total work. It never executes TeX, loads packages or reads files.

### TikZ in the Apple editors

The editor uses the native Core Graphics renderer for a limited TikZ subset. It handles numeric coordinates, named nodes, arrows, lines, cubic paths, rectangles, grids, circles, arcs, ellipses, and math labels. Some styling options are ignored. The editor does not load TeX libraries, run an external compiler, or send diagrams to a service.

The original source is the stored payload, independent of the preview. When a diagram cannot be rendered, the editor shows a short notice and keeps the payload for export. For precise rendering of complex diagrams, insert a rendered image.


HTML input is tokenized without a browser. Supported elements become native runs, unknown wrappers are discarded, and active content is excluded. HTML syntax and CSS are not round-tripped. Code stays literal. Input conversion never reruns on cursor movement. Existing rich documents keep their saved text, including deliberately literal Markdown.

## Markdown

`haru_text::markdown` configures pulldown-cmark for task lists, strikethrough, wiki links, tables, footnotes, math, definition lists, heading attributes, GFM alerts, superscript and subscript. `haru_model::markdown` adds links, file keys and attachment formatting. Link rewrites copy untouched source directly. A replaced outer link consumes its nested images, while an untouched outer link still allows an image replacement. Imports resolve destinations against the picker inventory. They never use a parsed destination as a filesystem path.

The graph reads links, images and plain text events. Inline code and code blocks cannot create backlinks. Import, export, word counts, outlines and editor spans use the same parser options. Haru only folds ATX headings at the start of a paragraph. Loro keeps its exact round-trip checks for editable text. Attachment retention still scans the raw source so a temporary syntax error during editing cannot orphan a file.

Rust source ranges use UTF-8 bytes. Editor spans and outline offsets use UTF-16 code units. Swift calls the generated UniFFI functions `haruSpans`, `haruOutline` and `haruCaptureTitles`. The corresponding JSON commands remain available to automation. Apple storage calls use the generated `HaruOperation` enum from the Rust command definitions. Nested documents and replies still use JSON. Entity links use `haru-api` through UniFFI with scheme substitution for isolated test apps. Regenerate bindings with `scripts/bindings.sh`.

## Dates and capture

`haru-calendar` owns the Foundation epoch, explicit locale region lookup and local time resolution. Capture and TickTick reject missing wall times. Recurrence advances to the first valid minute. A local day boundary cannot advance to the following date. A repeated time uses its earlier occurrence.

TickTick imports use `rrule` for parsing. Haru checks that the supplied properties map exactly to its task model. The task engine owns completion-relative rules, skips, history, reset and the nominal cursor.

Compact-script vocabulary matching uses an anchored, longest-match Aho-Corasick automaton. Phrase context and dismissal boundaries remain part of capture. `haru-text` shares NFC lowercase keys between capture and search. File names keep contextual lowercasing for compatibility.

## Compatibility checks

For each eight-byte month record in `haru-calendar/src/data`, convert its stored Gregorian start date using ICU4X 2.4.0. Count a difference when the day is not 1 or the length differs. These checks cover boundaries, not year or leap-month labels.

| Calendar | Differing records | Records checked |
| --- | ---: | ---: |
| Dangi | 2 | 2,487 |
| Chinese | 10 | 2,487 |
| Umm al-Qura | 1,137 | 1,896 |
| Islamic civil | 0 | 2,487 |
| Indian | 0 | 2,413 |
| Persian | 0 | 2,413 |
| Hebrew | 0 | 2,486 |

Keep the versioned tables together. Replacing only a subset would add a second calendar implementation and still require the table reader.

Jiff 0.2.46 resolved the New York spring gap at 02:30 on March 9, 2025 to 03:30 by default. Haru needs rejection or 03:00 depending on the operation. Chrono already supports these policies and is required by the recurrence parser.

In a rendering probe, latex2mathml 0.2.3 emitted an unescaped less-than sign and returned success with an embedded error for an incomplete fraction. A separate math-core 0.9.1 probe using default settings escaped the less-than sign and rejected an incomplete fraction, but accepted 100 balanced nested groups around x. Keep Haru's depth limit of 48, 8192-byte source limit and XML escaping tests.

## Archive imports

The Notes and Journal migration picker accepts a ZIP containing the same files as a folder import. Select a Day One JSON export with media, an Obsidian vault, or Notion Markdown or HTML with its linked files. Nested ZIPs and Notion database conversion are outside this importer.

The native archive reader pins one file and never extracts paths to disk. It rejects traversal, links, overlapping entries, encrypted entries and ambiguous names. Both compressed and declared expanded size are capped at 512 MiB with at most 105,000 entries. Both picker paths share document classification, media planning and one capture transaction. Only planned attachments are read. The limits are 5,000 documents, 32 MiB total text, 64 MiB linked media and 32 MiB per selected file.

## Editor and history

Tree-sitter queries run on fenced Rust, Swift, Python, JavaScript, TypeScript (including TSX), JSON, Bash, SQL, HTML, CSS, YAML, TOML, C, C++ and Go snippets up to 128 KiB. The editor styles keywords, strings, comments, numeric literals, functions, types and properties according to each grammar. Rich editor math objects and reading mode share the formula parser. Untagged fences use Rust. Unknown languages keep the code style. Picker completion uses nucleo-matcher for the subsequence fallback after exact, prefix, Korean initial and substring matches.

History compares the selected revision to the current one. Removed lines belong to the selection and additions belong to the current version. Each title or body comparison has a 256 KiB combined input limit and an 80 ms diff algorithm timeout. Reading and restoring large versions remain available.

## Diagnostics and development

Set `HARU_TRACE=1` to enable CLI operation timing on stderr. Only the dedicated operation target is enabled. Span fields contain schema action names. Never add arguments, paths, identifiers, content or keys. The automation protocol keeps stdout.

Regenerate native bindings with `scripts/bindings.sh` after changing the UniFFI surface. Inline Insta snapshots live beside the Markdown and graph projections. Run the document performance suite with `cargo bench -p haru-model --bench documents`.


## Native interaction tests

Run `swift test --package-path tests/interaction` on macOS. The test package links the shared UI sources and supplies the three app names without loading the app bridge. Swift Clocks drives hover and toast expiration. Swift Async Algorithms supplies the reference debounce sequence for rapid hover changes. SnapshotTesting compares the macOS drop and toast views against light and dark PNGs at 1×. Review baseline changes on the same macOS version. None of these test dependencies ship in the apps.

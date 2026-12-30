# Interaction checks for Notes, Tasks and Journal

## Using the controls

- In Tasks on Mac, press F outside a text field to open Filters. Use the arrow keys and Return to choose values. Escape goes back or closes the popover. Shift-F clears the filters. Check that typing either shortcut in a task title enters text.
- Select Todo and In progress, then High priority. The button should count two conditions. Only high-priority tasks in either status should appear. Check that the composer stays in place, switching layouts keeps the filters, and returning to a list restores its conditions during the session.
- Filter out all tasks and add a task that does not match. Check the creation notice, then choose **Clear filters** and verify that the task appears with the previous sorting and grouping.
- On Mac, use Command-N for capture, Command-F for library search, Option-Command-F for editor find and replace, and Command-G or Shift-Command-G for matches. Option-Command-Up and Down move between items. Command-[ and Command-] revisit previous scopes, filters and items. Visits retain the selection anchor, selected rows, search focus and scroll position. Restoring the text range requires unchanged editor content. The iPhone actions menu exposes the same navigation commands and hardware shortcuts.
- On Mac, Command-click adds an individual item and Shift-click extends a selection. On iPhone, open More actions, choose Select, then touch and hold the last item for **Select through here**. Tasks includes bulk planning. Tag and move actions apply to the selected rows.
- Use native text undo for typing. Option-Command-Z undoes a library action and Shift-Option-Command-Z redoes it. The iPhone actions menu also exposes Undo and Redo. Up to 100 changes are kept in memory, including tag and folder changes, pinning, favorites, task capture, completion, duplication, scheduling, trash, restore and linking. If another edit changes a participant, the reversal fails as a unit. The reversal itself syncs as an ordinary edit.
- Drag a saved item onto a row or its Related items menu. Haru stores the app and item ID, without copying text or attachments. The menu opens a linked item or removes the relationship. Task drops on planning targets still schedule or move the task.
- Journal opens on the timeline. Choose Write to start today's entry or open Calendar, select a date and choose Write. An empty draft only becomes a stored entry after an edit. Day review can include completed tasks and Apple Calendar events. Those previews stay out of the journal text.
- Click or tap an image to expand it. The context menu offers widths and shows original EXIF capture time when available. Preview size is local to the view. The original file stays intact. A sender or photo provider can omit metadata.

## Navigation checks

Use a sample library with an earlier entry, a note, a saved filter and a project containing open tasks.

- On Mac, expand the first, middle and last tasks. Check that no line crosses the rounded background. Open the same project as a list, board, timeline and matrix. Check that the project and filter stay selected.
- In Matrix, create a task in Do first. Confirm that the same item appears in List and that completing it removes it from the matrix. Drag a pinned, overdue task over Delegate and cancel the drag. Check that nothing changed. Drop it on Delegate and verify it moves immediately, loses its pin and keeps its overdue deadline. Undo once to restore it. Dropping in the same quadrant should do nothing.
- On iPhone, complete a task and immediately switch to Upcoming, Calendar and Browse while Undo is visible. Check that each tab responds. In Browse, open Focus and try the Extra tab picker.
- With Apple Calendar disconnected, verify that single dates and ranges appear on their dates. Drag a task to an hour, resize it, and verify its estimate stays unchanged. Undo both changes. Check a month beginning midweek, the first and last dates, and the transition to the next month.
- In Notes, open Library, select a folder and open a note. Open Whiteboard, return and switch between Connections and Properties in Note details. On Mac, use Shift-Command-F to enter and leave focus mode without losing the note.
- In Journal, open an entry from the timeline and go back. Choose a day with no entries in Calendar and verify it offers Write. Check Review and return to the timeline without creating an empty entry.

## Automated verification

| Command | Coverage |
| --- | --- |
| `./scripts/check.sh` | Rust tests, Mac app builds, local replica convergence and recovery, AppKit editing, shared model workflows, attachment round trips and domain isolation |
| `./scripts/check-phone-link.sh` | Device and simulator builds linked with their matching Rust libraries |
| `./scripts/bench.sh` | Optimized Mac workload and ten fresh processes per app |
| `./scripts/bench-ios.sh --build-only` | Compile the same workload for the Apple Silicon simulator |
| `./scripts/bench-ios.sh` | Run with one booted simulator, or supply its UDID as the argument |

Use synthetic stores only. The runners set HARU_TEST_DIR to a unique temporary directory and remove it on exit. Each app receives 250 multilingual items. Search changes the query each iteration and checks the visible result. Opening selects a warm model row and lays out native editor text. Save includes the synchronous local write. Tasks also measures completion and capture with reload. The runners report median and nearest-rank p95 over 40 samples. Compare search and open against 100 ms and synchronous edits against a 16.67 ms budget at 60 Hz. Measure again at the intended display refresh rate before claiming frame-rate performance.

Mac launch timing starts before starting the process. It records the first local list and first offscreen SwiftUI layout separately. OS caches can remain warm. The simulator reports model and first-list timing inside the process. Neither measurement establishes time to a visible, interactive window. Use an actual device for launch, render hitches, keyboard latency and CloudKit delivery.

The shared workload also starts one background import per search from a separate SQLite replica. Each run validates 40 unique Loro updates and checks that the expected search results remain available. This tests local contention. Network latency and the CloudKit scheduler are outside the measurement.

In Xcode choose **Benchmark Notes**, **Benchmark Tasks** or **Benchmark Journal** on a physical device. Each scheme runs a Debug build with a separate temporary store, suppresses CloudKit and reminder reconciliation, and prints the results in the debug console. The next benchmark process cleans up the previous store after SQLite connections have closed. Run the ordinary scheme to return to normal storage. The benchmark app uses the normal bundle ID.

## Manual acceptance checks still needed on hardware

1. Start each signed app offline. Type immediately, switch apps during a Korean composition, complete the word, then undo and redo. Test right-to-left selection around emoji. Repeat during a sync from another device.
2. Find a match below the fold. Navigate to another document and back. Check the caret, text selection, focus, scroll position and search controls with a hardware keyboard.
3. Paste formatted text, a multiline task list and an image. Drag a reference between apps. Open a photo in Quick Look and compare the exported original. Test a photo with and without EXIF.
4. On Tasks, reorder Today, postpone multiple tasks and verify deadlines. Exercise complete, snooze and reschedule from a delivered notification. Test undo after a remote change.
5. Open Journal on an empty day and leave without typing. Confirm no blank entry syncs. Write twice, backdate one entry, review the day, and confirm calendar events are absent from the export.
6. Repeat capture, selection, search, attachment preview and recovery with VoiceOver, large text, reduced motion and light and dark appearance. Check split view and phone landscape for clipped controls.

## Recorded runs on 2026-12-27

All figures are milliseconds. Each search-during-import row covers 40 imports. The Mac builds were optimized. The iPhone 17 running iOS 27.2.1 used Debug schemes through Xcode. These runs used synthetic local libraries and were collected while other changes were underway. Compare each row with its budget rather than comparing platforms.

| Platform and product | Search p95 | Open and layout p95 | Save p95 | Search during import p95 |
| --- | ---: | ---: | ---: | ---: |
| Mac Notes | 4.82 | 1.65 | 3.08 | 5.15 |
| Mac Tasks | 4.74 | 1.02 | 2.99 | 4.78 |
| Mac Journal | 6.60 | 2.32 | 2.26 | 9.92 |
| iPhone Notes | 2.78 | 6.67 | 2.13 | 2.88 |
| iPhone Tasks | 2.82 | 7.73 | 2.82 | 3.33 |
| iPhone Journal | 3.03 | 6.60 | 0.60 | 3.03 |

Tasks capture and completion including reload measured 6.17 and 6.53 ms at p95 on Mac, and 3.99 and 3.99 ms on iPhone.

| Product | Mac first list median | Mac first layout median | Mac first layout max | iPhone model and first list |
| --- | ---: | ---: | ---: | ---: |
| Notes | 23.49 | 219.96 | 283.56 | 7.37 |
| Tasks | 29.66 | 238.92 | 258.49 | 7.06 |
| Journal | 29.80 | 283.22 | 352.74 | 6.42 |

Earlier runs under concurrent builds included a 1084.78 ms Tasks layout and a 36.32 ms Notes save p95. The Mac results above were recorded after avoiding redundant backlink writes for unchanged links and title preparation for date sorting. Load differed across runs. The iPhone results predate that optimization. The Mac layout was offscreen. The iPhone model time starts inside an already running process after seeding. Neither proves cold launch to a usable window.

All three physical-device editor checks passed in separate runs. They mounted PhoneDetail at accessibility size 2 with right-to-left layout, set Korean marked text, verified the committed text after reopening the library, revisited an emoji selection, then linked and trashed an item and reversed both operations. The test calls the drop handler directly. Tasks and Journal used a fixed source snapshot with its matching linked Rust library. This test does not exercise the physical drag gesture, a real input-method keyboard, VoiceOver speech or live CloudKit delivery.

## December 27 follow-up

The Mac run used `HARU_BENCH_COUNT=2500 scripts/bench.sh` with an isolated copy of the release library. The simulator ran the Debug Benchmark schemes with 250 records on an iPhone 18 Pro running iOS 27.3. Each cell is p95 in milliseconds over 40 operations. Search includes materializing visible rows. Each import test checked 40 records.

| Platform and product | Search | Warm open and layout | Durable save | Search during import |
| --- | ---: | ---: | ---: | ---: |
| Mac Notes | 39.61 | 1.23 | 10.10 | 44.58 |
| Mac Tasks | 41.06 | 1.30 | 1.87 | 42.39 |
| Mac Journal | 60.50 | 2.42 | 2.29 | 63.45 |
| Simulator Notes | 5.50 | 7.53 | 4.47 | 5.75 |
| Simulator Tasks | 5.98 | 8.82 | 4.13 | 6.83 |
| Simulator Journal | 3.76 | 4.16 | 1.39 | 3.44 |

Tasks completion and capture including reload reached 6.03 and 5.55 ms on Mac, and 5.21 and 3.90 ms in the simulator. A generation-checked projection in Rust avoids re-encoding the whole task catalog on each change. It falls back to the full schedule input when the loaded generation has changed.

The three simulator runs mounted the editor, checked Korean marked text isolation, committed mixed-script input, restored an emoji selection after navigation, linked another item and undid changes. The fixture uses UIKit calls. Physical keyboard composition, actual VoiceOver navigation, cloud propagation and cold launch timing require independent checks. Synthetic editor benchmarks use temporary stores without Keychain-backed encryption.

## Editor benchmark and profiling

The editor benchmark lives in `tests/editor/Benchmark.swift` and runs through `./scripts/bench-editor.sh`. It builds a release binary with the shared Haru packages and reports JSON plus a human summary for the editor corpus: 10 KB plain prose, 100 KB mixed Markdown, 500 KB and 1 MB long documents, a 2,000-line code block, a 500×8 table and 50 inline media embeds.

```sh
./scripts/bench-editor.sh --quick --output build/benchmarks/editor-quick.json
./scripts/bench-editor.sh --output build/benchmarks/editor.json
./scripts/bench-editor.sh --scroll-audit --task-window --strict --output build/benchmarks/scroll.json
HARU_BENCH_REBUILD=0 ./scripts/bench-editor.sh --scroll-audit --task-window --rich-blocks --strict --output build/benchmarks/scroll-rich.json
HARU_BENCH_REBUILD=0 ./scripts/bench-editor.sh --edit-audit --task-window --rich-blocks --strict --output build/benchmarks/edit-rich.json
HARU_BENCH_REBUILD=0 ./scripts/bench-editor.sh --operation-audit --task-window --rich-blocks --strict --output build/benchmarks/operations.json
HARU_BENCH_REBUILD=0 ./scripts/bench-editor.sh --edit-audit --task-window --rich-blocks --media-dir build/benchmarks/operation-media --strict --output build/benchmarks/edit-media.json
HARU_BENCH_REBUILD=0 ./scripts/bench-editor.sh --middle-audit --large-library --task-window --rich-blocks --media-dir build/benchmarks/operation-media --strict --output build/benchmarks/middle.json
./scripts/bench-editor.sh --profile "Time Profiler" --output build/benchmarks/editor-profile.json
```

The scenarios cover steady and rapid scrolling, pointer movement, typing at EOF, formatting selections, editor width changes, manual table column resizing, fits-content outer-scroll viewport propagation and incremental syntax highlighting. Structural assertions guard viewport-only drawing (`blockBounds.forcedLayouts == 0` and no `ensureLayout` during scrolling), bounded painted blocks per frame, table measurement reuse and fits-content viewport clipping. `--strict` additionally fails when steady-scroll p95 drawing exceeds 2 ms.

For continuous scrolling, keep the benchmark window visible. The `--task-window` flag opens the Tasks detail window with navigation and properties visible in a temporary library. Omit it to isolate the editor. Add `--stress-markdown path` to supply a long local document. The rich variant adds tables, diagrams, equations and an image in the task window.

Each scroll speed runs for eight seconds of requested frames at both 60 and 120 Hz, reversing at the document edges. The report separates synchronous AppKit work from callback intervals. A display link measures display cadence, and a timer exercises rates above the screen maximum. Neither measures final GPU presentation. Strict mode requires motion on every scrolling sample, no forced block layouts, p99 work within one frame and at most 1% missed ticks.

The editing audit alternates one second of scrolling with one second of editing at the end of the document. Each run repeats this cycle eight times, or once with `--quick`. The 30 actions exercise text input, Korean marked text, emoji, selections, bold, clipboard operations, history, block replacement, dividers and code indentation. Per-operation times include synchronous layout and display work. Callback intervals cover the whole run, including intervening frames. The test stops issuing edits after a correctness failure and checks the saved task by reopening its temporary database. Inspect `failures` before interpreting incomplete timings.

The middle audit inserts a photo halfway through the document and alternates one second of typing above it with one second of downward scrolling. Each cycle returns to the insertion point before typing. Input alternates between marked text followed by a commit and direct insertion of `ㅎ`. This exercises AppKit composition APIs without driving the system keyboard input source. The quick run only covers the first cycle. The optional `--large-library` flag adds 1,500 in-memory tasks to the Tasks window. The edited task alone is saved and reopened.

The scroller metrics sample the native knob rectangle and the outer clip offset on each callback. Reversals count movement of half a point or more against the document scroll direction. Maximum error compares actual knob travel with travel expected at the prior document height. The deliberate return to the insertion point is excluded. These measurements describe AppKit geometry before compositing.

The operation audit types repeated short and long lines immediately above a photo in the middle of a task. It records the caret and clip offsets around individual edits and slash menu actions. The report separates attachment insertion from elapsed time until the thumbnail is available, the audio player is prepared or the playable video asset has a player. These timings exclude playback. The script uses ffmpeg to generate a silent audio file and a test pattern video unless you supply a directory containing `test.m4a` and `test.mp4` with `--media-dir`. Reuse this directory in the rich scrolling and editing audits to include all three media types. Formatting and Markdown paste run three times each, or once with `--quick`. Strict mode checks the typing sequence, image position, unexpected movement away from viewport edges, slash completion, media preparation and database reopen.

Signposts use subsystem `Haru`, category `Editor`, and cover `WritingView.sizeThatFits`, `ensureLayout`, `drawBackground`, `draw`, `blockBounds`, `updateCodeBlockHover`, `Formatting.paint`, `RichDocument.runs`, `syncTables`, `HaruTableLayout.compute`, `haruHighlightCode`, attachment `loadView` and palette dismissal reasons. `--profile` writes an Instruments trace to `build/benchmarks/editor.trace`; the default Time Profiler trace was verified from the command line, while Allocations and Animation Hitches are best recorded from a visible app window or Instruments GUI session. Pair those traces with the printed `HaruEditorStats` counters and intervals to compare changes. Signpost intervals and counters are not included in app user-visible storage or exported Markdown.

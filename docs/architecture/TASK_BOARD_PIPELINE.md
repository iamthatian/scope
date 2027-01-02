# First Board opening on macOS

The same eight visible cards can cost 68 ms or 109 ms from List. Two independent issues matter. SwiftUI mounts the Board hierarchy on first use. A List that omits completed tasks can also force a wider synchronous schedule during that mount. Preparing just the data leaves the first issue intact.

## What runs when

1. [TaskLayoutPicker and TaskLayouts](../../apple/Apps/Tasks/Features/Detail/TaskReview.swift#L255) set the [layout](../../apple/Apps/Tasks/Model.swift#L810) and close the menu. The layout setter checkpoints navigation and updates the displayed pane. Preference persistence is deferred. Retained panes switch visibility.
2. On first mount, [BoardData](../../apple/Apps/Tasks/Features/Board/TaskBoard.swift#L195) synchronously obtains a [projection](../../apple/Apps/Tasks/Features/Board/TaskBoard.swift#L93) during SwiftUI layout. This makes a layout timer inclusive of any storage or scheduling work. A valid prepared projection exits early.
3. [List reuse](../../apple/Apps/Tasks/Model.swift#L1477) depends on scope, dates, coverage, hierarchy and closed rows. With 10,000 open tasks the existing List plan and section rows suffice. With one completed task hidden in List, Board needs a wider plan. Blind reuse would lose data.
4. [ScheduleQuery](../../apple/Packages/HaruCoreBridge/Storage.swift#L207) checks the Swift cache by generation and encoded request. On a miss, UniFFI calls [haru_execute](../../crates/haru-ffi/src/lib.rs#L407). The [thread-local store](../../crates/haru-core/src/workspace.rs#L315) checks the database generation and [updates or reuses cached rows](../../crates/haru-storage/src/schedule.rs#L60). A generation mismatch can instead trigger Swift encoding all timings for a separate schedule operation. That fallback did not occur here.
5. Rust [plan_rows](../../crates/haru-model/src/tasks.rs#L60) scans the in-memory rows, builds dependencies, applies workflow rules and sorts. Swift decodes the returned JSON, [matches IDs to records](../../apple/Apps/Tasks/Model.swift#L1966) and groups the results into Board columns.
6. [Board](../../apple/Apps/Tasks/Features/Board/TaskBoard.swift#L460) creates a horizontal lazy stack with vertical scrolling columns. [Cards](../../apple/Apps/Tasks/Features/Board/TaskBoard.swift#L709) include title and completion UI, [property labels and buttons](../../apple/Apps/Tasks/Features/Board/TaskBoardProperties.swift#L575), hover and popover behavior, drag, drop and context actions. [Flow layout](../../apple/Apps/Tasks/Features/Composer/TaskComposerView.swift#L24) asks each child for its intrinsic size before wrapping.

## Measured cost

Fresh-process medians in milliseconds. List was already visible. Idle preparation was disabled for this table. All columns after the first two are independent medians. Projection is **inside** layout.

| Dense fixture | Runs | First Board | Layout | Projection | Board → List | List → retained Board |
|---|---:|---:|---:|---:|---:|---:|
| Project, 1,000 open | 3 | 68.30 | 62.48 | 0.23 | 5.14 | 4.24 |
| Project, 10,000 open | 5 | 68.45 | 62.53 | 0.55 | 4.76 | 4.23 |
| Project, 9,999 open and one completed | 5 | 109.22 | 103.33 | 36.55 | 5.35 | 3.56 |
| All Tasks, 10,000 open | 3 | 79.04 | 72.10 | 0.71 | 5.00 | 4.35 |

The 10k open project ranged from 66.18 to 89.97 ms. Outside layout, the setter took 0.19 ms, display 0.96 ms and transaction flush 4.82 ms. No SQL or Rust calls occurred during that switch or the next 200 ms. The same probes recorded 30 statements and 13.35 MB of returned JSON during model load (527 ms), then a separate local schedule at project selection. Initial List mount took 195 ms. Those are separate startup costs.

With one completed row, the first switch ranged from 103.32 to 117.33 ms. Of the 36.55 ms projection, scheduling took 26.73 ms including one 19.32 ms bridge call and 6.97 ms Swift JSON decoding for 780,359 bytes. Matching and grouping took another 9.76 ms. SQLite reported two statements and two row events on the existing connection, below its profile timer resolution. In a separate sample run, 45 of 49 main-thread samples inside haru_execute included plan_rows. Its stacks included JSON field access, sorting and stage resolution. Only one sample included SQLite. An index change offers little leverage here.

## Which parts of rendering matter

The open project built three columns, eight cards and 56 chip labels and controls once. All Tasks built 64 chips. Timed Swift builders for the eight cards totaled 0.68 ms including 0.33 ms of descriptor work. Measuring the chip children took 7.48 ms. Flow placement took 0.02 ms. Timings overlap and exclude downstream SwiftUI work triggered by returned view descriptions.

Separate diagnostic builds or branches removed pieces only for measurement. Each row is the whole switch. These are sensitivity tests with different view trees, so differences are approximate and cannot be summed.

| 10k open project | Median ms |
|---|---:|
| Pane change to clear content | 10.26 |
| Board shell with placeholder columns | 20.67 |
| Column headers without vertical scrolling content | 29.46 |
| Vertical lists with 167 pt blank slots | 33.93 |
| Cards with 82 pt blank property area | 45.76 |
| Property labels without interactive controls | 61.34 |
| Full properties without card drag, drop and context wrapper | 64.77 |
| Full Board | 68.45 |

In 346 main-thread samples across five separate first openings, 318 included AttributeGraph updates, 196 sizeThatFits, 191 lazy stacks, 152 scroll views, 52 Swift type metadata lookup and 50 property flow layout. These are overlapping stack counts. Sampling perturbs timings and was excluded from latency runs. After releasing layout caches and recreating the Board in the same process, the first remount took 45.97 ms median (45.03–66.74). This suggests substantial first-use work. The difference cannot all be attributed to metadata. A retained Board skipped card reconstruction entirely.

## Idle preparation and selection

[TaskLayouts](../../apple/Apps/Tasks/Features/Detail/TaskReview.swift#L431) normally waits 400 ms and for scrolling to settle. [prepareBoard](../../apple/Apps/Tasks/Features/Board/TaskBoard.swift#L76) prepares data only. With the production delay restored, opening the menu after idle and invoking its selection handler took 76.57 ms from selection for all-open and 75.56 ms with one completed (three runs each). The menu itself opened separately in about 4 ms. Projection lookup was about 0.02 ms in both. Neither selection touched Rust or SQLite. Two shorter waits per fixture with 140 ms menu dwell also found the projection ready.

The cost moved earlier for the completed fixture. The detached request runs without the main Swift schedule cache. On a fresh worker, the Rust thread-local store opened a connection, issued 19 statements and produced 10,058 SQLite row events. Preparation took 60–79 ms across the three idle picker runs, versus about 0.6 ms for all-open. SQL can be material here even though the foreground miss reused its existing connection.

**Confirmed duplicate work.** With the completed fixture, a 200 ms post-mount wait and a 90 ms menu dwell, selection landed during preparation in four of five fresh processes. Each of those four ran localSchedule twice and decoded 780,359 bytes twice, once per thread. Selection took 104.04–115.76 ms (107.75 ms median for those four). The fifth had finished preparation and took 75.68 ms. The detached result is only reusable after publication to the main actor. Blocking that actor while waiting for publication would be unsafe. The sample deliberately targeted overlap and says nothing about its frequency in normal use.

## Next experiments, in order

1. For a genuinely cold opening, test a flatter column and card host with the same dimensions and interaction semantics. Measure the empty scrolling shell first, then the full hierarchy. The 34 ms blank-slot result leaves just 16 ms for everything on the cards. Even plain labels missed 50 ms. Preserve text metrics, VoiceOver, keyboard focus, hover, menus, property editing and drag targets. Compare screenshots and interaction tests before adopting any change.
2. For incomplete List plans, share one exact Board request per generation across preparation and selection. Test a reusable storage worker or shared immutable row snapshot to avoid reloading the catalog. Keep date, scope, hierarchy, filter and revision checks. Measure the remaining Swift matching cost independently. A smaller plan response could reduce decoding but cannot recover the 19 ms spent inside the bridge by itself.
3. Test idle mounting separately for perceived latency, measuring startup, scrolling, memory pressure and invalidation. Report this as prepared performance. Keep a genuinely cold benchmark and recheck all six warm directions.

## Method and limits

Used isolated optimized copies of the [dense interaction benchmark](TASK_LAYOUT_BENCHMARKS.md) with synthetic local libraries and a 1020 × 730 macOS window, inspector closed, eight sections and all 14 display options enabled. The completed fixture was independently seeded. Each cold case began in a new process after List mount and 200 ms of run loop time. The direct test set the model layout. The picker test opened the SwiftUI menu and programmatically invoked its actual selection handler. Timing ends after synchronous layout, displayIfNeeded and CATransaction.flush. It excludes input delivery, GPU presentation and physical scanout. The idle picker series waited another 900 ms before opening the menu and 140 ms before selecting.

Probes counted Swift view evaluations, generated UniFFI calls, operation types, response bytes and decode time, plus SQLite connection, statement, profile and row events via sqlite3_trace_v2 on main and worker threads. SQL profiles have coarse resolution and can include time between steps. Main-thread stack samples used macOS sample at 1 ms in separate runs. Diagnostic branches and probes can affect absolute times. These small samples identify bottlenecks and do not establish tail-latency guarantees. This investigation covers List and Board only. It made no shipping code changes.

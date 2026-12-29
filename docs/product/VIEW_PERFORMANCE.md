# macOS view performance

See [Tasks release measurements](TASK_RELEASE_PERFORMANCE.md) for native wheel and mouse events, isolated Board allocations and the populated timeline.

Run `scripts/bench-views.sh` from the repo for optimized builds. Pass one or more of `Tasks Notes Journal` to limit the run. Use `HARU_DIAGNOSTIC=1` to compare with the diagnostic results below. The script builds native dependencies, seeds an isolated local library per product and deletes the temporary libraries on exit.

- `HARU_BENCH_COUNT` defaults to 250 documents with multilingual bodies. UXWorkload clamps it to 250–100,000.
- `HARU_CYCLES` defaults to two mount, interaction and teardown cycles in the same process. The runner fails if the hosting view or model is still reachable after one second of event processing. For investigation, `HARU_PROFILE_WAIT=1` holds the process for another minute so the retained address can be inspected with `leaks --trace`.
- `HARU_EVENTS=rows scripts/bench-views.sh Tasks` compares native wheel p95 across the [SwiftUI list and table prototypes](TASK_ROW_BENCHMARKS.md).
- `HARU_SCROLL_ONLY=1` runs two 128-step passes over the same list in each cycle. Use 1,000 records for the [scrolling comparison](SCROLL_PERFORMANCE.md).
- `HARU_TRACE=1` adds a separate Instruments Animation Hitches recording in build. Use `HARU_TRACE_TEMPLATE='Time Profiler'` for CPU stacks. Compare app updates with display GPU intervals. A zero or unavailable process GPU counter prints n/a.

## What the measurements cover

The runner mounts the real SwiftUI root in an AppKit window. It drives model actions and scrolls the largest vertical AppKit scroll range in 128-point steps down and back. Actions include opening 12 documents, toggling selection, palette and search, switching layouts, moving between Trash and All, and task-specific completion, folding and sidebar navigation. Notes also covers gallery sorting and switching the whiteboard. Journal covers Timeline, Calendar, Media and Maps. Graph is excluded.

Elapsed time runs from the action through forced layout, display and Core Animation flush. CPU time per action includes an additional 17 ms event-loop interval for deferred work. Peak footprint is the highest sample taken after a step, so shorter spikes can be missed. Mount excludes initial database loading. These timings do not measure physical input latency or presentation on a display. The visible x10 row measures ten list projections per sample.

[Recorded results for both cycles](view-benchmarks.csv) use macOS 27.2.1 on Apple silicon, unoptimized Swift and release Rust. Each run used 250 records. The control and changed builds used the same native archives and a source snapshot to isolate concurrent editor changes. Development builds ran on the same machine during parts of the comparison. Small differences may be noise. Repeated action times in the original logs use the lower middle observation for even sample counts. The current runner averages the middle pair and reports p95. Empty p95 cells are from the earlier runner. The updated Tasks run additionally scrolls the nested board and matrix between layout changes, so later memory samples include those interactions. Layout switches have just one sample per cycle.

## Findings

- Journal rebuilt the day grouping for every calendar cell and repeatedly filtered entries for timeline, map and media views. Sharing the grouping reduced first Calendar open from 678 to 137 ms and CPU time from 663 to 134 ms. The second open fell from 709 to 126 ms. First Media open fell from 226 to 59 ms. These fixtures have no attachments or map pins.
- Notes repeated list projection and rebuilt a document dictionary. Ten projections fell from 38.3 to 1.9 ms. First-cycle median note opening moved from 72 to 60 ms. Journal entry opening remained variable at 45 to 48 ms despite improvements in the surrounding views.
- An Instruments run on the original Tasks list recorded 104 hitches. Across 167 app updates, median duration was 35.2 ms and p95 was 189.2 ms. Across 1,362 display GPU intervals, median duration was 2.48 ms, p95 was 3.21 ms and the longest was 24.8 ms. These intervals include compositor work and cannot establish app-specific GPU utilization. The trace covers list and detail work, not every layout.
- The window host released but every original model survived both teardown checks. macOS leaks reported zero unreachable allocations in Journal. Tracing the still-reachable model showed text view callbacks retaining the writing view and editor owner. Capturing the record identifier separately and holding the owner and library weakly released the models in both cycles. Process footprint also includes framework caches and can stay elevated after release.

## Tasks and remaining costs

| Action | Original first cycle | Changed first cycle | Original repeat | Changed repeat |
| --- | ---: | ---: | ---: | ---: |
| List scroll step | 65.8 ms | 47.2 ms | 86.8 ms | 47.6 ms |
| Open task | 128 ms | 97 ms | 129 ms | 94 ms |
| Select or deselect | 79 ms | 76 ms | 88 ms | 71 ms |
| Fold or expand | 78 ms | 102 ms | 85 ms | 105 ms |
| Open matrix | 702 ms | 117 ms | 852 ms | 193 ms |

Task detail now computes the previous and next controls from one projection. The list shares the width across rows so newly visible properties can start in the correct layout. Matrix quadrants lazily create task rows. In the repeat, matrix opening used 192 ms of CPU compared with 827 ms. The first matrix footprint change went from +94 MiB to −5 MiB, including any memory released by the preceding board.

The first list scroll in the repeat used 52 ms of CPU per step compared with 93 ms, but the footprint climbed by 71 MiB compared with 18 MiB. Opening detail released about 31 MiB in the changed run. Selection still added about 85 MiB and timeline entry about 91 MiB. These are sampled process deltas, not allocations attributed to individual views. Folds took longer at the median while worst-case latency and average CPU improved. First mount, search, and completion were variable and sometimes slower. The measurements do not establish smooth scrolling at 60 Hz.

## Integration run

The CSV also includes a separate `integration` run after concurrent changes to row caching, preview loading and the editor. It used regenerated bindings and the latest runner, with p95 for repeated actions. Both cycles passed the teardown assertions in all three apps. The figures below include those other changes.

| First cycle | Median | p95 | CPU per action |
| --- | ---: | ---: | ---: |
| Tasks list scroll | 38.5 ms | 50.1 ms | 38.5 ms |
| Tasks board scroll | 18.0 ms | 25.1 ms | 28.6 ms |
| Tasks matrix scroll | 13.2 ms | 18.2 ms | 13.1 ms |
| Task open | 77.0 ms | 266.9 ms | 95.0 ms |
| Notes list scroll | 11.9 ms | 18.4 ms | 13.6 ms |
| Note open | 52.8 ms | 63.4 ms | 51.0 ms |
| Journal timeline scroll | 33.5 ms | 44.0 ms | 34.1 ms |
| Entry open | 41.2 ms | 140.3 ms | 63.4 ms |

The main remaining costs are task list updates, the slowest editor opens, and memory during selection and timeline entry. The first Tasks scroll added 77.7 MiB, selection added 71.1 MiB, and process footprint after teardown rose from 166.8 to 202.8 MiB across cycles even though both weak references cleared. The [release follow-up](TASK_RELEASE_PERFORMANCE.md) isolates the Board header animation and separates live heap growth from malloc fragmentation and transient graphics allocations.

## Regression checks

View memory passed for the three products. Journal tracking, habit workflows, task summary snapshots, editor formatting and undo, task composer, selection, attachments, focus, filters, timeline changes, matrix actions and task reload checks passed. The interaction package now links the missing shared UI dependencies. Its four hover and toast timer tests passed. The light and dark visual assertions still expect green drop indicators and success icons while the current shared colors render neutral gray. The reference images were left intact.

## Coverage limits

The original model-driven benchmark bypasses pointer hit testing and physical gestures. It does not cover every popover, populated media and map content, sign-in, live cloud services, iPhone, iPad or Watch. The task fixture has no dated schedule or populated habits. Use the existing task workflow, journal tracking and view memory suites for persistence, editing, drag logic and navigation regressions.

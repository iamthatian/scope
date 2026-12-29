# macOS Tasks list migration

For the migrated AppKit window, see the [frame delivery study](TASK_FRAME_PIPELINE.md). The measurements below are historical.

The Tasks list now uses an NSTableView inside an NSScrollView. AppKit recycles hosting views. SwiftUI still renders TaskLine, section headers, habits and the footer. The board, timeline and the other apps keep their existing containers.

## Wheel benchmark

Pooled p95 fell **41.2%** with inline properties and **33.6%** with stacked properties. At both widths the slowest table trial had a lower p95 than the fastest LazyVStack trial. The wide table still took over 40 ms at p95.

| Width | Renderer | Events | p50 ms | p95 ms | p99 ms | Run p95 range, ms | CPU ms/event | Peak MiB |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 895 | LazyVStack | 600 | 50.72 | 71.73 | 86.17 | 53.69–82.10 | 49.32 | 153.56 |
| 895 | Hosted table | 600 | 36.10 | 42.17 | 45.20 | 40.72–43.54 | 35.21 | 73.31 |
| 577 | LazyVStack | 480 | 32.75 | 43.17 | 53.57 | 39.07–46.89 | 28.85 | 103.03 |
| 577 | Hosted table | 480 | 21.47 | 28.66 | 31.88 | 26.58–29.54 | 21.55 | 69.27 |

The table shows pooled event percentiles and the median CPU and peak memory readings across runs. Compare within each width because a 128-point step exposes fewer rows when properties stack.

Each process opened its own copy of a 1,000-task store grouped by priority. The 1120 × 730 window had a 627-point-high list. The inspector reduced list width from 895 to 577 points, which stacks properties under titles. Each trial sent 64 forward and 56 reverse 128-point wheel events. The harness checked direction at every step and verified teardown. Runs alternated in pairs with the starting renderer reversed on successive pairs.

The timing starts just before sending the wheel event. It includes waiting for movement, updating windows, layout, display and a Core Animation flush. It excludes the settling interval. These figures measure synchronous input handling. They cannot establish frame rate or display presentation latency. CPU time includes settling. Peak memory is sampled process footprint during scrolling.

Both optimized builds used the same snapshot, Swift compiler flags, native libraries and event harness. Only the list integration and tooltip coordinate conversion differed. Other builds were active on the machine. Treat the run ranges as important context. The matched comparison excludes later changes to checkboxes, section snapshot reuse, tooltip updates and activating clicks.

[Individual runs](task-table-runs.csv) · [Ranked samples within each run](task-table-samples.csv) · [Earlier fixed-height experiment](TASK_ROW_BENCHMARKS.md)

## Follow-up runs

The two follow-ups repeated two pairs per width against the original LazyVStack build. The **merged** build includes the concurrent row changes and the activation fix. The **current** build also uses bounded reuse identifiers for the first two large groups. Its Tasks sources matched the checkout when tested. This separately built executable used a different native archive build. These runs measure the combined app changes. The controlled comparison above is the basis for attributing improvements to the migration.

| Build | Width | Before p95 ms | After p95 ms | Reduction | Before peak MiB | After peak MiB |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Merged | 895 | 43.94 | 24.48 | 44.3% | 150.97 | 70.71 |
| Merged | 577 | 36.79 | 19.61 | 46.7% | 104.25 | 63.33 |
| Current | 895 | 50.38 | 27.58 | 45.3% | 153.10 | 80.05 |
| Current | 577 | 26.96 | 18.11 | 32.8% | 101.00 | 73.69 |

The follow-ups use 240 wheel events per renderer per width. The baseline shifted between batches. Compare within a row. The trials do not isolate the cost of changing reuse identifiers.

## Behavior

- A row's identity includes its section occurrence. Rebinding a host to a different occurrence resets SwiftUI state. The table estimates heights until SwiftUI reports the actual layout, batches height changes and compensates for changes above the viewport.
- The model owns selection and keyboard navigation. The hosted text field owns rename focus. The row keeps its existing completion, menu, popover and drag handlers.
- The table fixture resizes the window, opens and cancels an insertion gap, jumps to both ends, edits a title and delivers a test pasteboard to the recycled row's registered drop destination. It verifies the saved title and parent ID. This tests the destination independently of physical pointer tracking, drag previews and edge autoscroll.

The original accessory window sometimes consumed a click while activating. The hosted task content now accepts window activation events. The original window passed title and whitespace clicks, editing after recycling, and wheel navigation to both ends with that change. The tests also covered selection, menus, status changes, folding and teardown. The current build passed the paired disclosure and table checks. VoiceOver and physical cross-window drag sessions were outside this test.

## Repeat on a checkout

Run the first two commands on each version under comparison. Use a fresh process per trial. The third command runs the interaction suite on the migrated version.

```sh
HARU_EVENTS=1 HARU_CYCLES=1 HARU_PHASES=scroll HARU_BENCH_COUNT=1000 HARU_LONG_SCROLL=1 HARU_INSPECTOR=0 scripts/bench-views.sh Tasks
HARU_EVENTS=1 HARU_CYCLES=1 HARU_PHASES=scroll HARU_BENCH_COUNT=1000 HARU_LONG_SCROLL=1 HARU_INSPECTOR=1 scripts/bench-views.sh Tasks
HARU_EVENTS=suite scripts/bench-views.sh Tasks
```

The rows benchmark labels the shipping implementation production. Its hosted mode remains the simplified fixed-height prototype.

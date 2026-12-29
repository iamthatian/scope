# Tasks list scrolling on macOS

This experiment predates the [variable-height production table](TASK_TABLE_MIGRATION.md). The current rows benchmark labels the app renderer production.

**The strongest result with the real task controls came from reusing NSTableView cells that host TaskLine.** Pooled p95 fell from 52.43 to 33.76 ms per wheel event, a 35.6% reduction. Even the slowest Hosted run had a lower p95 than the fastest Base run. The table used fixed heights, so this measures the combined change in container, sizing and reuse.

The SwiftUI layout experiment lowered pooled median time from 38.77 to 34.27 ms, but p95 changed by only 0.56 ms and p99 increased slightly. The direction of the p95 change varied across rounds. The extra layout code remains an opt-in benchmark experiment.

## Wheel timing

| Renderer | p50 ms | p95 ms | p99 ms | Run p95 range, ms | CPU ms/event | Peak MiB |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Base SwiftUI | 38.77 | 52.43 | 57.81 | 40.18–54.63 | 36.85 | 126.0 |
| Lean SwiftUI | 34.27 | 51.87 | 58.56 | 36.07–53.59 | 31.40 | 125.6 |
| Hosted SwiftUI in NSTableView | 23.00 | 33.76 | 41.14 | 23.82–38.32 | 24.22 | 71.2 |
| New native cell per request | 18.73 | 24.01 | 27.43 | 20.67–27.35 | 18.74 | 55.1 |
| Reused native cells | 5.99 | 8.77 | 10.45 | 6.40–10.15 | 5.64 | 55.8 |

**Cell reuse in isolation** cut native p95 from 24.01 to 8.77 ms (63.5%). Every reusable table run created 20 cells and rebound them 450 times. Every allocation control created 470 cells and reused zero. This is the cleanest test of reuse. The 83.3% reduction between Base and Native also includes removing much of the row behavior.

For a production experiment, start with Hosted for flat lists. First verify focus, keyboard navigation, popover and editing state across reuse, drag insertion, accessibility and scroll restoration. Keep the existing list available for wrapped properties, searches and other variable-height rows until they have matching behavior and measurements. None of these figures establishes a frame rate.

## What changed between tests

- **Base** used the Tasks list at the start of this pass. It uses LazyVStack, an adaptive HStack or VStack, and a wrapping chip layout.
- **Lean** used the same SwiftUI controls. A two-region Layout measured the chip group first and gave the remaining space to the title. It cached measurements for the proposed width, replaced an extra tap target with a spacer over the existing row background and placed wrapped chips directly from the measured sizes.
- **Hosted** put the original TaskLine in a reusable NSHostingView inside NSTableView. Rebinding assigns a fresh SwiftUI identity for the new task to reset row-local state.
- **Native** used reusable NSTableCellViews with a label, completion button, status, flag and add-property buttons. Those controls show the uniform fixture's data and have no actions. This measures the potential of a simpler renderer. It omits editing, menus, drag and drop, live timers, nested tasks and variable-height content.
- **Allocate** used the same native controls and bindings as Native, constructing a new cell for every request. This comparison isolates cell reuse.

The tables replace only the list inside the benchmark app root. They assume a single priority section and 34-point rows. The header is simplified. They do not implement scroll restoration or selection synchronization. The full app has a different view hierarchy and supports variable heights, so the difference between Base and Native cannot be attributed solely to reuse.

## Measurement

All builds used optimized Swift with testing enabled, the same native archives, and a frozen source snapshot. Each process opened a separate copy of one 1,000-task library. The viewport was 895 × 627 points. Each run sent 64 downward and 56 upward AppKit wheel events of 128 points. The driver checked the direction of every movement, then verified release of the model, host and window.

Each sample starts before dispatching the wheel event and includes waiting for the scroll offset to move, updating windows, layout, display and a Core Animation flush. A separate 17 ms event-loop interval contributes to process CPU and footprint sampling. Timings do not measure screen presentation, display hitches or physical trackpad latency. Profiling and smoke tests are excluded from the timing table.

The five renderers rotated through all five positions. Percentiles use nearest rank over 600 events per renderer, with a separate p95 for each 120-event run. CPU and peak footprint are medians across processes. Treat small differences cautiously given concurrent development activity and variation across launches.

[Run statistics](task-row-runs.csv) · [Sorted event samples within each run](task-row-samples.csv)

## Instruments

Time Profiler recorded a separate traversal for each of the first four renderers. Counts include main-thread CPU samples with TaskEvents.scroll on the stack, excluding app startup and teardown. The percentages are inclusive and overlap. A smaller share does not necessarily mean less time.

| Renderer | Samples | NSHostingView.layout | GraphHost.flushTransactions | LazyStack placement | TaskPropertyFlowLayout |
| --- | ---: | ---: | ---: | ---: | ---: |
| Base | 5,122 | 79.7% | 45.1% | 15.3% | 3.0% |
| Lean | 6,899 | 81.4% | 43.3% | 13.9% | 3.5% |
| Hosted | 3,391 | 21.9% | 64.1% | — | 2.4% |
| Native | 769 | 1.3% | 9.9% | — | — |

The custom layout still had to measure both child views. Its measurement path appeared in 9% of Lean samples including that child work. Nearly all the chip layout samples appeared in makeCache, which asks each child for its ideal size. Removing the temporary arrays affected placement.

With the original TaskLine hosted in a table, SwiftUI still had to update each reused view. AttributeGraph subgraph updates appeared in 64.7% of samples and SwiftUI preference combination in 22.3%. With AppKit controls, 61.5% of samples included a Core Animation transaction commit. Reusing the container and reducing the work inside it have different effects.

## Reproduction

Run in a logged-in macOS session with the repository's native build prerequisites.

```sh
HARU_EVENTS=rows scripts/bench-views.sh Tasks
HARU_EVENTS=rows HARU_ROW_LAYOUT=lean scripts/bench-views.sh Tasks
HARU_EVENTS=rows HARU_TRACE=1 scripts/bench-views.sh Tasks
```

The normal run compares the current app against Hosted, Native and Allocate in four rotated rounds. The second invocation applies [the experimental layout](../../tests/ux/TaskRowLayout.patch) to a temporary build copy of the app and reruns the same comparison. Hosted uses the TaskLine from whichever build is under test. The third invocation adds separate Time Profiler recordings in build. Each command prints sorted event samples. The archived comparison above used five rotated rounds and the original TaskLine for Hosted.

The shipping app excludes the test hook and retains the existing list. Concurrent changes to fold state and width tracking were preserved in the workspace. The numbers refer to the snapshots, so future runs may differ. Tests of the layout candidate covered title editing, opening via blank space, selection, folding, completion, repeated popovers, context menus, 577-point narrow scrolling and teardown. These functional checks do not establish feature parity for the table prototypes.

# Scrolling in the three macOS apps

[Per-pass data](scroll-benchmarks.csv) includes the experiments and the final comparison. [Previous results](SWIFTUI_RELEASE_BENCHMARKS.md) used shorter 32-step passes and two processes per variant. Their absolute times are not directly comparable to the longer run here.

## Results

| App | Median ms per step | p95 ms | CPU ms per step | Median of pass peaks, MiB |
| --- | ---: | ---: | ---: | ---: |
| Tasks | 30.37 → 28.23 | 40.89 → 42.38 | 34.76 → 32.52 | 158.15 → 142.20 |
| Notes | 13.46 → 12.93 | 18.42 → 17.04 | 19.69 → 13.18 | 70.90 → 67.00 |
| Journal | 24.28 → 13.72 | 27.98 → 17.09 | 23.54 → 13.67 | 68.10 → 68.45 |

Journal showed the clearest improvement. Notes gained a little by creating the macOS context menu popover only on demand. The secondary click target and accessibility actions stay mounted. Two consecutive right-click, action and dismissal cycles passed in a test window. The Notes results use the separate `menu` series comparing `base` and `menus`. System load varied between series, so compare only within each series.

Tasks and Journal use the `matched` series. Journal compares `base` and `rows`. Tasks compares the starting snapshot (`base`) with `light`. Concurrent work changed folding, drag gaps, optional status views and popover hosts. That intermediate build (`merged`) alone reached 28.74 ms median, 42.81 ms p95 and 149.70 MiB. The additional row changes accounted for a small difference in time and a larger reduction in memory. The initial pass was similar (27.65 → 27.80 ms), while the repeat pass fell from 33.03 to 28.75 ms. The slowest 5% did not improve against the starting snapshot.

The Tasks list now uses each ForEach element's identity directly. It reserves the same selection gutter while the checkbox is hidden, mounts the button when hovered, highlighted or selecting, and stores drop height without invalidating the row. This removes the previous opacity animation when the checkbox appears. The window tests exercised selection and folding. They did not verify manual pointer hover, drag reordering or navigation to a distant selection.

The measurements used isolated snapshots to avoid mixing concurrent edits between runs. Later workspace edits to sidebar and fold animations and popover dismissal were preserved during integration. The measured Tasks numbers apply to the snapshots, not an exact replay of those later edits.

## Method

Each optimized Swift build used the same native libraries, generated bindings and benchmark driver. Each process started with a copy of the same isolated 1,000-record library for that series and app. Tasks opened List, Notes opened the list index and Journal opened Timeline. The runner scrolled the longest vertical NSScrollView 64 steps of 128 points down and 64 back to the start, then repeated the path in the same window. Each step includes forced layout, display and a Core Animation flush. CPU includes the extra 17 ms event-loop interval. Other development builds ran during portions of the experiment. Small changes can reflect load.

For the matched series, each build ran in three processes. Values are medians of the six pass statistics, including the median of six p95 values. Peak memory is sampled process footprint. The workload has multilingual text and no media. It measures app work and cannot establish display frame rate, physical trackpad latency or phone performance.

## Instruments

Time Profiler captured all three apps. Filtering main-thread samples to stacks inside the benchmark scroll function excluded launch, seeding and teardown. Inclusive counts overlap.

- Tasks had 8,127 samples. NSHostingView.layout appeared in 82%, GraphHost.flushTransactions in 58% and lazy stack placement in 25%. About 20% included LazyHVStack.lengthAndSpacing. The latter also contains a geometry argument, so a broad geometry symbol search overstates the contribution of explicit geometry observers. TaskPropertyFlowLayout accounted for 3.7% including child measurement.
- Notes had 3,756 samples. Layout appeared in 62%, lazy stack work in 17% and text layout in 11%. Note.listPreview appeared in 0.2%.
- Journal had 6,429 samples. About 60% included text layout or shaping symbols, while Entry.cleanPreview appeared in 0.2%. Passing a whole entry through a two-line Text view still left work for the text renderer.

The follow-up Tasks Time Profiler run had 10,261 scroll samples. NSHostingView.layout remained the dominant path at 79.7%, GraphHost.flushTransactions appeared in 54.9%, lazy stack placement in 22.5% and length and spacing calculation in 20.8%. These are shares of the recorded CPU samples. The share alone cannot establish an absolute reduction in time.

The separate Tasks SwiftUI recording produced CPU samples but its SwiftUI updates table was empty. No view-body counts are inferred. Timings exclude Instruments runs.

## Reproduction

Run from a logged-in macOS session. The second command records a separate Instruments trace in build.

```sh
HARU_SCROLL_ONLY=1 HARU_BENCH_COUNT=1000 HARU_CYCLES=1 scripts/bench-views.sh Tasks Notes Journal
HARU_SCROLL_ONLY=1 HARU_BENCH_COUNT=1000 HARU_CYCLES=1 HARU_TRACE=1 HARU_TRACE_TEMPLATE='Time Profiler' scripts/bench-views.sh Tasks
```

## Regression checks

The CSV series named `run` isolates tooltip handling. The control restored only the previous TooltipModifier, which measured all global frames. The starting version added a conditional geometry background at every trigger and only measured hovered anchors. Restoring the earlier implementation took Tasks from 33.30 to 31.58 ms, Notes from 9.21 to 10.45 ms and Journal from 25.99 to 30.94 ms. The Tasks difference is consistent with some added overhead per control, but the distributions overlap. The Notes regression from the shorter benchmark did not reproduce as a tooltip effect.

The experimental Tasks build labeled `fix` consolidated hover callbacks, replaced per-trigger activation gestures with an event monitor and simplified drop geometry. It reached 31.77 ms and a p95 of 36.78 ms. The global event change adds dismissal behavior across windows and did not clearly improve on the old trigger median, so it was left out. The final comparison retains the starting tooltip code.

Journal now sends the first two hard lines plus the first character of the third to the renderer, preserving truncation and the complete accessibility label. The full entry, search results and editor are unchanged. Single paragraphs are not shortened. Checks covered empty lines, CRLF, Unicode separators and multi-scalar emoji.

In Notes, moving the Pinned and Notes headers outside the repeated rows and splitting the collection into slices (`rows`) measured 7.49 ms versus 7.42 ms, with p95 increasing from 8.94 to 9.54 ms. That refactor was discarded.

## Native Tasks checks

[Native results](scroll-wheel.csv) use the repository's TaskEvents harness compiled in the same optimized module as the application for each build. The 250-task fixture is grouped by priority. It sends 24 pixel wheel events through AppKit, verifies movement in the intended direction after each event and checks that the model, view and window release after teardown. The fresh and list fixtures each used two processes per build in ABBA order. List also toggled selection eight times and folded or reopened the first section eight times before scrolling.

| Fixture | Median ms | p95 ms | Sampled peak MiB |
| --- | ---: | ---: | ---: |
| Fresh wheel | 25.82 → 28.09 | 37.01 → 37.18 | 111.14 → 102.08 |
| Wheel after fold | 26.60 → 27.50 | 37.36 → 37.16 | 114.52 → 102.72 |
| Toggle selection | 43.73 → 47.74 | 76.81 → 77.81 | 64.13 → 63.53 |
| Fold or reopen | 68.79 → 50.87 | 114.36 → 85.24 | 67.73 → 64.11 |

The direct list and wheel workloads differ in event delivery, distance, window size, grouping and fixture size. Neither should be compared against older numbers from a different build or against each other as if they measured the same interaction.

The follow-up `confirm` fixture repeated the fresh wheel test in three rotated orders. Median per-run times were 34.33 ms for the starting snapshot, 40.09 ms for the intermediate snapshot and 29.83 ms for the new rows. Corresponding p95 values were 48.95, 60.55 and 40.55 ms. The candidate's three medians ranged from 29.03 to 42.45 ms. Direction changed between series, so these tests do not establish a reliable wheel speedup. Peak footprint was lower in both series.

## Tasks right sidebar

Run `HARU_EVENTS=sidebar ./scripts/bench-views.sh Tasks` in a macOS login session. The native event runner opens a disposable 250-task library and selects a task with 30 dependencies so Properties has enough content to scroll. Each tab gets 12 pixel-wheel events in each direction. The driver checks the offset after every event. It also exercises task pickup, cancellation, release, scheduling, and scroll restoration after switching tabs. Set `HARU_SCROLL_ONLY=1` to isolate the wheel measurements.

The comparison used three optimized launches per version, alternating the order of the first two pairs. Each column reports the median of the three run statistics in milliseconds. The baseline used the SwiftUI task stack. The updated Tasks tab uses the main list's AppKit table and native cells.

| Tab | Median before | Median after | p95 before | p95 after |
| --- | ---: | ---: | ---: | ---: |
| Properties | 4.67 | 5.04 | 6.25 | 5.90 |
| Tasks | 33.11 | 6.51 | 52.48 | 8.11 |
| Schedule | 2.81 | 2.74 | 4.65 | 4.62 |

The Tasks tab used 53.91 → 6.25 ms of CPU per step, including event-loop settling. Properties had a slightly higher median and lower p95. Schedule changed little. The wheel timings include event dispatch, layout, display and a Core Animation flush. They exclude physical input and display latency. Drop checks use synthetic dragging information with the mounted AppKit views and real model writes in the test library.

# Task graphics memory and native scrolling

This follows the [native task interaction study](NATIVE_TASK_INTERACTIONS.md). The earlier study compared hybrid rows with native rows. Here the control is the **native** row that exhibited the graphics regression.

## What changed

The prior renderer could trigger a large Core Animation allocation during dense scrolling and selection. A sample showed accelerated rendering and Metal context creation in the Core Animation drawing queue. Changing just the layer setting left the graphics peak at 80.09 MiB. Suppressing symbols or chips individually left it at 78.08 or 79.33 MiB. Drawing a prebuilt bitmap through the same view drawing path still reached 81.95 MiB. These probes point to the rendering path and do not establish a specific driver allocation.

The cell now draws at backing scale into a bitmap and assigns the result directly to its layer. Passive rows can update the selection indicator and chip opacity without repainting the title. Interactive states use the same painter, including the original text, icons, focus rings and target rectangles. Detaching a cell releases its layers' contents. The workspace bounds chip artwork to 2 MiB and recurring property widths to 512 entries. Printing and snapshots still use the shared drawing code.

## Isolated cell comparison

Each optimized macOS process opened a fresh copy of a 250-task test library. The before and after builds used the same compiled Rust and scene libraries and differed only in AppKitTaskCell.swift. Each pair ran four processes per renderer. The second pair reversed the launch order. Values are means of two per-process statistics. Hover (16 events) and start rename (6) used simple rows with navigation visible. Selection extension and mode toggling (8 each) and the two scrolling sweeps used populated properties with navigation hidden. The inspector was closed.

Graphics is the peak sampled sum of the macOS task's graphics footprint and compressed graphics footprint. Total is peak process physical footprint. Both are in MiB. Graphics is part of that total. Neither metric measures all GPU memory or WindowServer allocations. The 120 Hz test measures scheduled callback gaps and changing scroll offsets over 3,000 points. It cannot determine display frame rate or main-thread work per frame. CPU is relative to one core.

During compilation the two [paired runs](task-graphics-builds.csv) showed selection mode moving from 27.48 to 14.33 ms and its total peak from 160.49 to 66.75 MiB. Graphics peaked at 80.09 MiB before and 0.02 MiB after in both selection runs. Hover moved from 1.90 to 2.42 ms and rename from 13.45 to 14.47 ms. One updated ordinary scroll run recorded four stalls above 33.34 ms. The [earlier high-load runs](task-graphics-stress.csv) are separate because of severe system memory pressure. They also reproduced the selection graphics reduction.

## Integrated builds

### Mac Tasks

The [final runs](task-graphics-memory.csv) repeat the paired procedure against the full updated Tasks build, including the new sidebar and Board, after the optimized builds finished and with the simulator shut down. All 16 launches released their host, model and window. The integrated run used a frozen source snapshot. While the tests were running, other workspace changes moved Board into the AppKit window and cropped unused transparent pixels in passive row bitmaps. Those changes are outside this paired comparison.

| Metric | Before | After |
| --- | ---: | ---: |
| Selection mode graphics peak, MiB | 80.11 | 0.02 |
| Selection mode total peak, MiB | 170.89 | 68.37 |
| Extend selection total peak, MiB | 151.52 | 69.75 |
| Toggle selection mode median, ms | 21.77 | 14.93 |
| Extend selection median, ms | 8.70 | 9.67 |
| Hover median, ms | 1.75 | 2.09 |
| Start rename median, ms | 10.99 | 11.90 |
| Scroll callback gap p95, ms | 8.44 | 8.36 |
| Scroll offset changes/s | 119.70 | 119.55 |
| Scroll CPU | 46.10% | 37.45% |
| Scroll total peak, MiB | 119.17 | 76.47 |
| Selected scroll callback gap p95, ms | 8.39 | 8.52 |
| Selected scroll offset changes/s | 118.25 | 117.85 |
| Selected scroll CPU | 50.25% | 42.20% |
| Selected scroll total peak, MiB | 103.25 | 84.22 |

The updated graphics ledger stayed at 0.02 MiB across all measured list phases. The baseline varied from 0.02 to 80.34 MiB in ordinary scrolling. Selection mode's total peak fell 60%. Selection toggling averaged below the 16 ms target, though its two medians were 11.81 and 18.05 ms. Hover, rename and selection extension got slightly slower at the median. Their mean p95s improved or stayed within 0.03 ms. The earlier hybrid study measured 9.23 ms hover and 28.70 ms rename on a different run.

Ordinary scrolling had zero stalls. Each build recorded one selected-scroll gap above 33.34 ms (37.91 ms before, 40.91 ms after). The CPU target was met. The zero-stall target was missed and the 5 ms main-thread target remains unverified. These small samples describe this machine and workload.

### Follow-up with the newer Tasks window

A separate optimized run of the newer window and cropped row renderer used the same fixtures. Selection toggling took 13.83 ms at the median with 56.47 MiB peak footprint. Hover was 1.82 ms, rename 14.22 ms and extension 10.74 ms. Ordinary and selected scrolling both delivered 119.8 offset changes per second with 8.36 ms p95 gaps, no stalls and 34.1% and 34.8% CPU respectively. Graphics stayed at 0.02 MiB through these phases and a separate vertical Board sweep. These are single verification runs, kept separate from the two-pair comparison.

### Board

The original build already used a scrolling viewport with hosted columns and a mix of native and hosted cards. The updated Board uses AppKit tiling in both directions and the same bitmap helper as the task list. This preserves nested column scrolling and the existing editor actions. The comparison includes concurrent Board changes to headings, backgrounds and invalidation. An intermediate build still reached 82.45 MiB of graphics memory at Board entry.

| Dense Board, 250 tasks | Before | After |
| --- | ---: | ---: |
| Enter Board from list, ms, average of two launches | 175.34 | 61.00 |
| Graphics peak on entry, MiB | 80.34 | 0.02 |
| Total peak on entry, MiB, average | 183.50 | 94.58 |
| Vertical callback gap p95, ms | 14.16 | 8.35 |
| Horizontal callback gap p95, ms | 10.06 | 8.58 |
| Vertical CPU | 40.9% | 15.4% |
| Horizontal CPU | 31.6% | 19.4% |
| Vertical scroll total peak, MiB | 91.09 | 96.06 |
| Horizontal scroll total peak, MiB | 95.81 | 103.00 |

These are single sweeps per axis under variable load. The updated Board used 5–7 MiB more process memory during sustained scrolling, despite lower graphics peaks (8.34 to 0.02 MiB). The original horizontal sweep recorded ten stalls in the completed pair. The new sweeps recorded zero. One earlier launch missed the layout picker before horizontal scrolling began, so both horizontal launches were repeated. A separate matched project capture showed a normalized mean absolute pixel difference of 0.00107. The images retained the same visible columns, controls, card positions and property wrapping.

### Notes and Journal

AppKit manages the shared table, measured heights, insertions and deletions, scroll position, and Notes gallery reuse. The three sidebars use NSOutlineView. Command results use NSTableView on Mac and UITableView on iPhone. These containers retain SwiftUI content for the existing row controls and styles. The Mac context action list opens in an NSPopover and the tooltip uses a tracking area and the existing bubble. This keeps the nested controls and appearance of the original menus and tips.

The [individual library runs](native-library-scroll.csv) use 250 records per product, two launches per build with reversed order, and two passes per launch. A pass takes 128 synchronous 128-point scroll steps down and back, including layout, display and flush. The warm pass revisits the same range. These durations are work per jump and cannot be compared directly to the Tasks callback gaps.

| Library | First pass p95, ms | Warm p95, ms | Warm total peak, MiB |
| --- | ---: | ---: | ---: |
| Notes before | 10.45 | 11.74 | 61.50 |
| Notes after | 10.31 | 8.95 | 44.05 |
| Journal before | 19.58 | 22.50 | 63.95 |
| Journal after | 16.21 | 13.20 | 39.35 |

Notes first-pass CPU per jump rose slightly (9.18 to 9.46 ms). Its warm CPU fell from 9.27 to 8.07 ms. Journal warm CPU fell from 15.94 to 10.67 ms.

### iPhone simulator

UICollectionView owns the three lists, including reuse, swipe actions, refresh, selection backgrounds and history offsets. The Notes gallery uses a compositional grid. Board uses snapping columns. UIKit controls draw the task chips and present the existing property editors on demand. Row bodies and Board column contents still use hosted SwiftUI views.

The [phone runs](phone-library-scroll.csv) used iPhone 17 on iOS 27.3 Simulator. Both revisions used the same rebuilt Rust library. The fixture mounts PhoneHome's list in isolation and creates 250 synthetic records on each launch. The benchmark takes 100 steps of 48 points down and back, then toggles selection of the first record 12 times. It measures synchronous layout and transaction flush after each programmatic action. The sample delay is excluded. The harness reports sorted samples at zero-based indices n/2 and floor(0.95n). For 12 selection samples its reported p95 is the maximum. The numbers below average two launches per build in reversed order. Peak is vmmap's host-process physical footprint in M. Neither peak nor the Core Animation region measures device GPU memory.

| iPhone simulator | Scroll median, ms | Scroll p95, ms | Selection median, ms | Peak, M |
| --- | ---: | ---: | ---: | ---: |
| Tasks before | 4.31 | 15.35 | 38.42 | 120.75 |
| Tasks after | 5.09 | 9.90 | 17.90 | 109.85 |
| Notes before | 1.06 | 10.89 | 43.36 | 111.00 |
| Notes after | 1.49 | 12.97 | 22.19 | 104.15 |
| Journal before | 2.01 | 9.73 | 45.68 | 119.00 |
| Journal after | 1.91 | 8.30 | 16.49 | 108.55 |

The corrected Tasks test reduced p95 scroll time by 35% and median selection time by 53%. **Median scroll time increased by 18%.** The baseline medians ranged from 2.65 to 5.97 ms, while the updated medians were 5.09 and 5.10 ms. Selection p95 fell from 96.22 to 27.98 ms. The resident Core Animation region after the workload averaged 2,792 KiB before and 2,384 KiB after. Only the updated version opened an editor before memory sampling.

An initial implementation used a UIKit bridge per chip and had slower scrolling and larger icons. The replacement shares one bridge per strip, caches chip artwork and prepares up to three upcoming rows. Preparation runs asynchronously between samples, so the synchronous scroll measurements do not capture all CPU costs. The task row height and header positions matched the baseline in the final capture.

In the [earlier loaded Tasks comparison](phone-task-loaded.csv), median scroll time went from 5.93 to 3.48 ms and selection from 54.06 to 14.69 ms. The subsequent expansion checks failed because the test stopped at enclosing controls. The revised test searches the full hierarchy for a visible chip. It uses UIKit actions to expand and collapse the strip and verifies that the Status editor opens. This passed in both diagnostic and optimized builds. The table uses the two optimized runs with corrected checks. Completion passed on all four launches. The tests did not simulate a finger tap.

Notes scrolling got slower despite faster selection and lower footprint. Host load was high and variable during simulator startup and testing. In particular the two updated Notes p95s were 9.14 and 16.81 ms. These tests need confirmation on physical hardware. The screenshots retained the visible row positions and typography. A follow-up adjustment to chevron and timestamp spacing is outside the two library runs.

## Regression checks

All 15 task-list validation launches released the host, model and window. Repeating these checks and all seven Board checks on the newer Tasks window gave the same results. Checks included hover, passive hit targets, rename after reuse, Return, Escape, Tab and Shift-Tab, selection, folding, completion, priority editing after recycling, menu targeting, last-row clearance, nesting and undo. All 12 reorder trials reused the source and left no residual gap.

Eighteen matched captures using the same states as the earlier study covered 895- and 1120-point widths, simple and dense rows, idle, hover, selection, extended selection and simple-row editing. Normalized mean absolute pixel error ranged from 0.000000032 to 0.00000103. These compare the snapshot drawing path. The interaction and scrolling runs also exercise on-screen layers. Images alone cannot establish parity for live compositing.

All seven Board checks passed. They covered virtualization and restoration on both axes, settings and column visibility, the composer, drag source identity, opening a task, context actions, accessibility actions and completion. The sidebar test covered expansion, collapse, identity, measurement and reuse. Palette, tooltip and hover tests passed. A separate fixture verified primary, secondary and Control-click actions on a hosted row. The integrated palette retained search focus while wrapping keyboard selection and restored results after clearing a query.

Both 250-item libraries revealed the last item and restored history to within one point of the saved position. Notes also verified gallery spacing, reuse, reveal, reflow at a narrower width and return to list mode. These are programmatic tests. They do not exhaust physical drag gestures, VoiceOver, every editor, appearance, language or sync under load.


The Mac harness linked prebuilt Rust objects that emitted a 27.3 versus 27.2 macOS deployment warning. The optimized test builds ran successfully. The harness did not test compatibility on an older system.

## Reproduction

Run from the root at each revision using a clean test library. The checked-in runner also supports the integrated suite.

```sh
HARU_EVENTS=graphics scripts/bench-views.sh Tasks
HARU_EVENTS=suite HARU_CELL_PARITY=1 scripts/bench-views.sh Tasks
HARU_EVENTS=1 HARU_PHASES="menus paletteResults" HARU_INSPECTOR=0 HARU_NAVIGATION=1 HARU_CYCLES=1 scripts/bench-views.sh Tasks
HARU_LIBRARY_CHECKS=1 HARU_CYCLES=1 scripts/bench-views.sh Notes Journal
HARU_SCROLL_ONLY=1 HARU_CYCLES=1 scripts/bench-views.sh Notes Journal
for app in Tasks Notes Journal; do scripts/bench-phone-lists.sh "$app"; done
```

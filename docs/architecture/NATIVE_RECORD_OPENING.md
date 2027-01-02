# Phase 10 · Opening records on Mac

31 December 2026 · Tasks, Notes and Journal

## Workload

[InteractionBench](../../tests/ux/InteractionBench.swift) can now isolate navigation through the first 60 records of a seeded library. The first selection opens the detail surface. The other 59 switch records. Each iteration checks the selected ID, lays out the window, displays pending changes and flushes the Core Animation transaction. The clock stops before the run loop advances. This measures synchronous preparation, excluding later work and physical display presentation.

```sh
HARU_OPEN_ONLY=1 HARU_AUDIT=1 HARU_BENCH_COUNT=1000 HARU_CYCLES=2 scripts/bench-views.sh
```

Use HARU_TRACE=1 and HARU_TRACE_TEMPLATE='Time Profiler' for a separate recording. The benchmark uses AppKit test windows. SwiftUI reports scene storage and URL lifecycle warnings in these hosts. The run does not validate scene restoration or URL handling.

## Findings

The baseline Time Profiler traces include startup, mounting and teardown. In the main-thread benchmark stacks, Notes had 331 samples in ListTextView.layout and Journal had 325. Most Notes samples within this call were in TextKit viewport layout. Tasks had 483 samples in TaskViewportController.layoutDocument and 223 in WritingView.fullHeightMeasurement. Counts overlap and cannot be added. The editor needs to show the selected document immediately, including rich text and attachments. This pass keeps that work synchronous.

The traces also showed sidebar icon rendering, inspector button configuration, Tasks reloads and linked-task refreshes. The changes target repeated work in these paths.

- [SidebarCell](../../apple/Packages/HaruWorkspace/Sidebar/SidebarCell.swift) keeps one configured symbol per cell and checks its resolved color, name, weight and size before rebuilding it.
- [NativeChoice](../../apple/Packages/HaruComponents/Pickers/NativeChoice.swift) always replaces the action and menu data. It skips resetting the button face when all display and accessibility inputs match.
- [Tasks](../../apple/Apps/Tasks/Model.swift) keeps the selection refresh for pending writes and day rollover. Other changes continue to arrive through notifications, application activation and the periodic refresh. A missed notification can now leave an external change unseen until activation or the next timer tick.
- [Notes and Journal](../../apple/Packages/HaruPlatform/Library.swift) still fetch linked tasks and advance their version, but avoid publishing identical preview arrays.

## Release comparison

For each app, the run order was baseline, candidate, candidate, baseline. Each launch used a fresh 1,000-record library and two window cycles. Both builds used the same source snapshot except for the five production files changed in this pass. Each column reports the median of four window statistics in milliseconds, baseline → candidate. Stage percentiles are independent. Small differences can reflect run-to-run variation.

| App | Median open | p95 open | p95 action | p95 layout | p95 display and flush |
| --- | ---: | ---: | ---: | ---: | ---: |
| Notes | 24.97 → 24.13 | 27.99 → 29.72 | 0.45 → 0.58 | 21.70 → 23.37 | 5.94 → 6.50 |
| Journal | 39.53 → 37.12 | 44.14 → 44.53 | 0.72 → 0.76 | 35.75 → 35.02 | 8.00 → 8.38 |
| Tasks | 47.30 → 41.13 | 53.45 → 49.93 | 0.54 → 0.52 | 46.06 → 44.09 | 7.00 → 5.71 |

The largest observed improvement was in Tasks. The median fell by 6.17 ms and p95 fell by 3.52 ms. Notes and Journal medians improved slightly, while p95 rose by 1.73 ms and 0.39 ms respectively. The runs do not establish a consistent improvement in the slowest opens. None of the three apps reached a 16.67 ms median.

The comparison included 1,440 opens across 24 window cycles. Every cycle released the host and model. The Tasks comparison used an isolated copy of the Rust and drawing libraries for both builds after a concurrent build replaced a library during compilation. Other builds were running during part of the experiment.

In separate Time Profiler runs, a sidebar frame appeared in 310 of 3,607 main-thread benchmark stacks for Notes before and 131 of 5,698 after. Journal went from 373 of 5,592 to 252 of 6,749. These are shares of captured stacks, not elapsed milliseconds. The next investigation should measure the editor's first viewport layout and Tasks document height measurement at the actual content width, checking that the initial text, caret and attachment positions stay correct.

## Interaction checks

Tasks completed both standard benchmark cycles. The first native check run hit deselection assertions in the Notes gallery and Journal list. Both passed two cycles each on an isolated rerun. The cause is unconfirmed. The selection path reads the live Shift modifier, so these checks can depend on concurrent keyboard input. The separate AppKit button check passed for disabled state, replacing actions with identical labels and switching to a menu. It used the production button code in a standalone harness with priority glyph rendering stubbed out.

# macOS Tasks list frame delivery

[Frame trials](task-pipeline-frames.csv) · [Click trials](task-pipeline-clicks.csv) · [Previous direct-cell results](TASK_DIRECT_ONLY.md)

## What the counters mean

A display link asks the app to do work. The benchmark sends pixel wheel events through AppKit, records the scroll offset, samples the clip view's Core Animation presentation bounds on the next callbacks and measures wheel return against the link's target. The window recorder counts complete ScreenCaptureKit samples, then counts changes to pixels in the list. These stages can have different rates. A layer sample can advance before pixels reach the display. A capture stream can miss an update that the compositor rendered.

Apple describes the separate [commit](https://developer.apple.com/videos/play/tech-talks/10856/) and [render](https://developer.apple.com/videos/play/tech-talks/10857/) deadlines. The capture uses [minimumFrameInterval](https://developer.apple.com/documentation/screencapturekit/scstreamconfiguration/minimumframeinterval) zero and a [five-frame buffer queue](https://developer.apple.com/documentation/screencapturekit/scstreamconfiguration/queuedepth). Neither forces delivery of every display refresh.

## Investigating the 75 FPS result

On the previous direct-cell executable with ScreenCaptureKit off, Instruments showed 434 distinct frame lifetime ends in the densest four seconds of selected scrolling, or 108.5/s. It flagged 22 hitches. Update p95 was 11.99 ms, over the 8.33 ms budget. Render p95 was 5.00 ms. The longest interval between lifetime ends was 108.33 ms. The machine was under heavy load. There are real late frames.

In a simultaneous recording on the intermediate build with both sidebars and selection active, the wheel driver reported 108.1 callbacks/s and 107.1 movements/s. The clip presentation bounds changed 431 times. Instruments recorded 235 updates with distinct lifetime ends (58.75/s), 177 hitches, 31.41 ms update p95 and 13.54 ms render p95. ScreenCaptureKit delivered 162 complete buffers, of which 156 changed (38.76/s). Only six buffers were filtered as duplicates. The timing gap already existed upstream of the hash comparison. Both commit and render deadlines were missed in this heavily instrumented run.

**Migrated window, capture off, fast selected scrolling, both sidebars, 120 Hz.** The driver delivered 119.7 callbacks/s and 119.5 movements/s. The clip presentation layer changed 478 times. Instruments reported 469 app updates and 469 distinct lifetime ends, or **117.25/s**, with **10 hitches**. Two wheel returns missed their targets. The sampled footprint peaked at 83.42 MiB. While most frames fit, the update tail exceeded 8.33 ms more often than the render tail. At least one render also exceeded budget.

| Instruments interval | p50 ms | p95 ms | Max ms |
| --- | ---: | ---: | ---: |
| App update | 3.09 | 9.71 | 64.46 |
| Render | 1.83 | 4.71 | 12.95 |
| Gap between distinct lifetime ends | 8.33 | 8.33 | 16.67 |

The Instruments counts join app updates to frame lifetimes by swap ID. The densest four seconds are an approximation and may include setup or settling. The simultaneous recording adds overhead. The first two diagnostic traces predate the window migration. The last one uses the migrated window without capture. All three are separate launches from the matrix below. The numbers cannot be used as a correction factor for capture or as a measurement of physical scanout.

## Changes in the production path

- A passive row paints the title and other inline content only out to its last non-layered control plus symbol padding. Property and checkbox layers keep the same positions. Selection backgrounds, search excerpts, hover, editing and right-to-left rows keep full-size drawing.
- The inspector reuses the editor for the same task during multi-selection while its ID remains in the selection. The summary controls the panel size. The inactive editor is transparent, excluded from hit testing and accessibility, and loses its presentation when the user changes context.
- The connections section used to filter the library twice and build URLs through the Swift/Rust bridge inside the filter. The model now computes one ordered set of offsets per lookup, invalidates it with row changes and checks the source revision, task ID, body and link targets. Plain text without a colon skips outbound URL construction. The benchmark compares cached and uncached results to the original predicate.
- The test runner uses the migrated taskDesktop content with TaskWindowContent, SwiftUI chrome and the production AppKit table. Board is an AppKit sibling of the chrome. Task rows have no runtime renderer switch. The test uses a 1120 × 730 fixture window and a separate optimized runner, without the app delegate's live services or saved window geometry.

## Release measurements

Swift -O with whole-module optimization, Release Rust library, 250 tasks including 200 children, 50 blocked, 250 references, 14 enabled properties and three tags per task. Each launch starts with a copy of the same temporary library. Both sidebars means navigation and inspector. Four seconds per wheel sweep, 3,000 points per leg, fast (0.5 s) and steady (2 s), with and without selection. Requested 60/120 Hz on the same display. Automated input only. System load varied substantially during the study.

Each entry below is the median across four trials. CPU uses 100% for one core. Peak is the median of per-run process footprint peaks. Wheel time includes event creation and clip sampling. The previous comparison used a different window host and system load, so these are descriptive changes, not isolated effects.

| Requested Hz | Sidebars | Changes/s | Changed-window FPS | Wheel p95 ms | CPU % | Peak MiB |
| ---: | --- | ---: | ---: | ---: | ---: | ---: |
| 60 | Neither | 59.5 | 50.6 | 1.79 | 22.8 | 66.6 |
| 60 | Both | 59.7 | 55.9 | 2.04 | 25.3 | 80.1 |
| 120 | Neither | 119.8 | 98.8 | 1.07 | 28.5 | 66.9 |
| 120 | Both | 119.7 | 101.6 | 1.28 | 32.2 | 81.4 |

Across both widths, median changed-window rates went from 52.3 to 52.6 at 60 Hz and 75.3 to 101.6 at 120 Hz. No measured wheel return passed its display-link target timestamp. There were zero callback gaps over 33.34 ms and 70 changed-window intervals over 33.34 ms. The highest scrolling footprint was 86.11 MiB and the highest sampled graphics ledger reading was 0.02 MiB. The ledger covers only part of graphics memory.

### Selection

Eight verified clicks per condition. The first column of timings is the previous direct build. The remaining columns are independent medians in milliseconds, except the maximum. Update/layout includes NSApp.updateWindows and synchronous subtree layout. Display includes drawing and a transaction flush. These times end before physical presentation.

| Sidebars | Action | Previous | Current | Dispatch | Update/layout | Display | Max |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Neither | Enter / exit | 17.18 | 14.91 | 2.71 | 9.95 | 2.08 | 27.74 |
| Neither | Toggle second | 9.62 | 9.79 | 2.69 | 5.77 | 1.34 | 14.93 |
| Both | Enter / exit | 29.66 | 27.18 | 2.52 | 22.70 | 2.10 | 57.12 |
| Both | Toggle second | 31.69 | 26.03 | 2.35 | 22.00 | 1.67 | 30.66 |

The intermediate zero-height inspector experiment reached 39.66 ms for the second task. The final layout keeps the same size proposal. Both-sidebar selection remains over budget, and the no-sidebar second toggle is slightly slower than previously recorded.

### Repeats

[Repeated selected scrolls](task-pipeline-frames-repeat.csv) · [Repeated sidebar clicks](task-pipeline-clicks-repeat.csv)

The initial steady selected run at 60 Hz with no sidebars had a 2.06 s gap between changes in the captured region. The clip presentation bounds still changed 237 times. In fresh launches, the four selected 60 Hz cases delivered 59.25–59.75 changed-window FPS. At 120 Hz repeats ranged from 77.78 to 116.00, with 77.78 fast and 86.07 steady with both sidebars. The offset still changed 119.7–119.8 times per second. This variability prevents claiming a stable presentation rate. Repeated both-sidebar entry/exit took 27.54 ms and second-task toggles 26.44 ms.

## Validation

All 48 clicks including repeats verified selected IDs. The runner also checked contextual selection on second-task toggles, native cells, keyboard navigation, property controls, context menu target and dismissal, folding, completion in place, list edges and selection bar clearance. Window captures at both widths showed the expected chips, selection bar and single/multiple inspector layouts. One steady 120 Hz launch without sidebars stopped between the inspector and row checks. Its retry passed. The cause is unresolved. Host and model released on accepted scrolls. Screen capture could still hold a detached window at the one-second check.

On the simpler fixture, eight folds had a 5.92 ms median (previously 9.08). A single completion took 47.90 ms (previously 35.21), so completion needs a larger sample. On the migrated Board with both sidebars, the uncaptured 120 Hz smoke tests returned to List and released all three objects. Horizontal scrolling reached 115.8 changes/s and had five late wheel returns. Vertical reached 119.5 changes/s with none.

The optimized benchmark snapshot includes the AppKit window migration. Subsequent parallel edits to Board visibility, chrome coordinates and review UI are outside that snapshot. The working tree passed separate production and workflow type checks. No live user database or cloud service was used.

The Release storage unit suite passed 36 tests with one opt-in latency test ignored. This includes WAL preservation, refusal to overwrite a destination, encrypted index conversion, migration recovery, completion index invalidation and the expanded v10 → v11 upgrade and reopen test in Notes, Journal and Tasks. The upgrade checks German case folding and Korean matching including initials.

## Reproduction

```sh
HARU_EVENTS=frames HARU_DENSE_MATRIX=1 HARU_DISPLAY=1 zsh scripts/bench-views.sh Tasks
HARU_EVENTS=frames HARU_HITCH_TRACE=1 HARU_INSPECTOR=1 HARU_HZ=120 zsh scripts/bench-views.sh Tasks
python3 scripts/task-frame-stages.py build/task-hitches.XXXXXX/list.trace
```

Use the output directory printed by the second command. Set HARU_DISPLAY=0 for an uncaptured Instruments run. The trace can temporarily use several GiB.

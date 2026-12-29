# Board interaction routing on macOS

This run compares the [first AppKit card renderer](TASK_BOARD_APPKIT.md) with a version that also makes the native card its own drag source and secondary-click target. The previous implementation mounted two extra AppKit views through SwiftUI for every standard card. The card now handles right-click, Control-click and the accessibility menu action and requests a menu host only when needed. Menu commands, property editors, previews and drop commits use the existing implementations. The drag controller checks the visible control first so smaller background anchors in retained layouts cannot take over a Board drag.

The scrolling stacks, card surfaces, drop targets, creation-date footer, open panels, and flexible cards for hierarchy and alternate layouts still use SwiftUI. This is a partial migration. No prewarming, placeholder rendering or delayed property loading was added.

## Method

The two optimized runners use the same Rust archive, the same List implementation and the same dense benchmark. List was independently being rewritten during this comparison, so the timings hold it at the previous version. Each build starts at List in a fresh process, with eight sections, 14 display options enabled, a closed inspector and a 1020 × 730 window. Every seventh task is complete. List filters them out and Board includes them. The order alternates between paired runs. The cold figures are medians and the data column measures schedule lookup plus projection.

To reproduce with the previous and new runner paths exported as `HARU_DENSE_BASELINE` and `HARU_DENSE_RUNNER`, run the following command.

```sh
HARU_DENSE_COMPLETED_EVERY=7 HARU_DENSE_LAUNCHES=3 HARU_DENSE_SWITCH=10 \
  HARU_DENSE_CAPTURE=1 scripts/bench-task-switches.sh 10000 1000
```

## Discarded footer experiment

I also tried drawing the creation date inside the native view. In a separate trial at 10,000 tasks the first Board increased the process footprint by about 99 MiB versus about 10 MiB before. In a diagnostic run, the footprint remained near 198 MiB through the last card draw and reached 294 MiB by the post-flush measurement. The extra allocation also appeared with a different date formatter. The native footer was removed. The measurement does not establish which component allocated that memory.

## Results

All times in milliseconds. Three fresh launches per build per size. Each pair uses the same seeded database. Cold time includes the first layout, display and transaction flush after setting Board. Idle Board preparation is disabled. The test verifies the projection cache is empty and the Board contains the expected total number of cards. Physical scanout and input delivery are outside the timing.

| Tasks | Completed | First Board before | First Board after | After range | Data after |
|---:|---:|---:|---:|---:|---:|
| 10,000 | 1,429 | 66.55 | 51.72 | 51.54–51.94 | 2.33 |
| 1,000 | 143 | 56.18 | 48.14 | 44.79–59.81 | 0.33 |

Each direction has 30 warm switches per build and size. The p50 figures are medians of the three launch medians. Maxima and counts use all observed switches.

| Tasks | Switch | Before p50 | After p50 | Before max | After max | Under 16 ms before → after |
|---:|---|---:|---:|---:|---:|---:|
| 10,000 | List → Board | 3.52 | 3.68 | 7.49 | 4.97 | 30 → 30 |
| 10,000 | Board → Matrix | 3.72 | 3.73 | 6.47 | 7.95 | 30 → 30 |
| 10,000 | Matrix → List | 5.23 | 5.33 | 10.21 | 15.63 | 30 → 30 |
| 10,000 | List → Matrix | 3.70 | 4.02 | 8.05 | 5.17 | 30 → 30 |
| 10,000 | Matrix → Board | 3.39 | 3.96 | 6.35 | 7.51 | 30 → 30 |
| 10,000 | Board → List | 5.33 | 5.07 | 43.67 | 11.67 | 29 → 30 |
| 1,000 | List → Board | 3.54 | 3.29 | 4.65 | 4.80 | 30 → 30 |
| 1,000 | Board → Matrix | 3.59 | 3.65 | 4.38 | 5.73 | 30 → 30 |
| 1,000 | Matrix → List | 5.11 | 5.11 | 6.76 | 8.15 | 30 → 30 |
| 1,000 | List → Matrix | 3.87 | 3.54 | 14.83 | 5.16 | 30 → 30 |
| 1,000 | Matrix → Board | 3.91 | 3.35 | 4.68 | 8.50 | 30 → 30 |
| 1,000 | Board → List | 5.51 | 4.65 | 8.28 | 8.00 | 30 → 30 |

Of 360 warm switches, 359 were below 16 ms before and 360 after. All twelve processes released their hosts and models.

Byte-identical PNG pairs included 6/6 List, 6/6 Matrix and 6/6 Board. At most 0.000% of Board pixels differed by more than two levels in any RGB channel.

## Budget checks

10,000 tasks. First openings in launch order were 55.85, 85.01, 66.55 ms before and 51.94, 51.54, 51.72 ms after. 0 of three new launches finished under 50 ms.

1,000 tasks. First openings in launch order were 47.66, 56.18, 59.03 ms before and 44.79, 59.81, 48.14 ms after. 2 of three new launches finished under 50 ms.

## Regression checks

All 16 macOS workflow checks passed in a separate combined workspace build, as did iOS Tasks type-checking. Six additional tests used the optimized runner with 10,000 tasks and the foreground event loop. Use HARU_BOARD_CONTROL_TEST with one of the following values, HARU_BOARD_FOREGROUND=1 and capture disabled to run them separately.

| Test | Verified |
|---|---|
| open | Accessibility press selects the expected task |
| complete | Mouse events toggle the expected task |
| status | Mouse events on the status control open a window |
| menu | Secondary mouse click opens a window |
| actions | Accessibility menu action opens a window |
| drag | Routing selects the visible card, produces the expected payload and preview builder output, begins the correct task drag and clears it on cancellation |

The drag check initially failed with the area-based hit test after all three layouts had been mounted. The same test passed after prioritizing the native hit view. The test calls the drag controller directly and does not perform a system drag or commit a drop. The popover tests check window presentation, not every command. Capture comparisons cover the initial viewport only.

## Interpretation

All 360 warm samples finished within 16 ms. The slowest was Matrix → List at 15.63 ms. Warm medians moved in both directions. The cold goal was missed on four of six launches. The previous renderer had a 52.16 ms median on 10,000 tasks in the earlier benchmark and 66.55 ms in this paired run. This variability and the small sample size limit how much of the difference can be attributed to the code. A future column-level AppKit experiment should measure the vertical scroll container and card compositing separately and retain the existing fallback layouts and drag targets.

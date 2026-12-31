# Phase 12 · Editor viewport and resize audit

31 December 2026 · Tasks, Notes and Journal

Production input, viewport anchoring, document layout and persistence are unchanged. The additions are confined to the benchmark runners and documentation.

## Mac window resize

The previous window benchmark resized the list before opening a record. Widening the window with a record open also proved insufficient. The editor width increased by only 32 pt in Notes and stayed fixed in Journal and Tasks. All six initial cycles retained their content and selection.

The new [resize workload](../../tests/ux/InteractionBench.swift) selects a composed character in the middle of the seeded record, shrinks the window by 240 pt in 20 pt steps and restores the original width. It checks the selected record, editor identity, exact UTF-16 text, selection, width change and return to the original width and vertical position. Run separately from navigation timing.

```sh
HARU_EDITOR_RESIZE=1 HARU_AUDIT=1 HARU_BENCH_COUNT=1000 HARU_CYCLES=2 scripts/bench-views.sh
```

The two cycles per app each used 24 window changes. All 144 changes completed. The original text and selected range matched at the end of each cycle, and all six windows released the host and model. The seeded documents started at the top. Mid-document scrolling is tested separately below.

| App | Initial editor width (pt) | Width change (pt) | Peak vertical shift (pt) | Resize p95 by cycle (ms) |
| --- | ---: | ---: | ---: | ---: |
| Tasks | 644 | 205 | 0 | 21.73 / 19.49 |
| Notes | 648 | 240 | 0 | 13.43 / 11.14 |
| Journal | 764 | 151 | 0 | 9.04 / 5.65 |

## Scrolling in the Mac editor

Run the editor workload separately from the list and resize probes on a 120 Hz display.

```sh
HARU_EDITOR_SCROLL=1 HARU_AUDIT=1 HARU_BENCH_COUNT=1000 HARU_CYCLES=2 scripts/bench-views.sh
```

The [interaction benchmark](../../tests/ux/InteractionBench.swift) opens a long synthetic record in each app and locates the scroll view that actually moves the editor. Each cycle requests 300 callbacks at 60 Hz and 300 at 120 Hz, moving 2,400 pt and returning three times per rate. It checks the final offset, peak travel, editor identity, selected record, exact UTF-16 text and selection. An unsupported display rate leaves that rate untested.

Read the observed rate, late callbacks and gaps alongside the p95 and p99 work times. A gap counts one interval longer than 1.5 times the median. The [rich document audit](../../tests/editor/Benchmark.swift) separately counts every estimated missed tick and checks blank frames and stalls. The two workloads have different content and frame counts. Neither measures GPU presentation directly.

## Physical iPhone control

The plugged-in iPhone 17 ran the existing signed Phase 9 display fixtures with 1,000 synthetic records per app. This repeats the UIKit baseline. The new Mac probes exercise AppKit only. All three temporary apps were uninstalled and the device inventory was checked after the runs.

| App | Scroll 60 Hz | Scroll 120 Hz | Selection | Open and layout | Edit and save | JPEG |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Tasks | 6.598 | 5.995 | 21.317 | 28.417 | 26.739 | 25.706 |
| Notes | 7.101 | 5.998 | 18.251 | 26.964 | 26.023 | 25.274 |
| Journal | 10.755 | 8.337 | 32.381 | 34.456 | 35.037 | 24.305 |

Values are p95 milliseconds for 300 scroll samples per rate and 24 samples per other operation. Both requested callback rates were observed in all apps with zero intervals above 1.5 times the median. All six scroll timings exceeded the 5 ms preparation target. Callback cadence does not measure GPU presentation. Battery drain on external power and physical iPad performance remain unmeasured.

## Long-document release

The [dedicated editor benchmark](../../tests/editor/Benchmark.swift) splits the same release interval into the call to viewDidEndLiveResize and the following layoutSubtreeIfNeeded call. Both still count towards the 8.33 ms budget. The first optimized run included concurrent compilation.

| Fixture | Drag p95 (ms) | End resize (ms) | Following layout (ms) | Total release (ms) |
| --- | ---: | ---: | ---: | ---: |
| 500 KB | 1.213 | 1.108 | 25.268 | 26.376 |
| 1 MB | 2.004 | 1.396 | 36.895 | 38.290 |

Approximately 96% of the release time fell in the subsequent layout call for both fixtures. Deferring that call would move the cost outside the measurement and could hide stale wrapping. The benchmark still checks the text container against the final width. The suite passed 80 of 86 checks, with the same two release and four drawing budget failures as Phase 11. The separate display probe recorded one late interval out of 200 at 60 Hz and zero out of 200 at 120 Hz.

After the app builds finished, a second run measured 16.69 of 17.56 ms and 36.71 of 38.05 ms in the layout pass. It passed 79 of 86 checks. The additional miss was 1 MB formatting at 17.09 ms p95 against 16.67 ms. Both runs retained all existing thresholds.

## Typing while scrolling

Repeat the [Phase 11 middle audit](NATIVE_EDITOR_LAYOUT.md#reproducing-the-viewport-shift) without the quick flag. Each run alternates direct and marked Hangul input above an image with downward scrolling in the Tasks window. It checks the caret, text, image position and saved content. The benchmark now records the first change of more than 1 pt during an editing frame in the JSON field `scroller.firstDrift`. It reports the operation, frame, selection, document height and vertical offset before and after editing, layout and display. It excludes the intentional return to the middle using the existing reset rule.

The frozen Phase 12 source snapshot already contained fitted clip alignment in SelectionBar.swift and a plain Return optimization in ListTextView.swift that differed from the Phase 11 build. The comparison cannot establish which change affected the result. Separate bookmark work appeared after the snapshot and was outside this test.

The first run had zero typing drift in all four scenarios. All four missed timing limits. On repeat, only 60 Hz at 2,400 pt/s passed all checks. Both runs had zero blank or stationary frames and no text, caret, attachment or reopen failures.

| Repeat scenario | First failing frame (zero-based) | Origin before → after input (pt) | Document height before → after frame (pt) |
| --- | ---: | ---: | ---: |
| 60 Hz, 36,000 pt/s | 2 | 207186.89 → 206959.43 | 236464 → 233230 |
| 120 Hz, 2,400 pt/s | 4 | 207216.89 → 206989.43 | 236494 → 233260 |
| 120 Hz, 36,000 pt/s | 4 | 207216.89 → 206989.43 | 236494 → 233260 |

All three first failures occurred on the first marked Hangul operation, before the first downward scroll. The insertion point advanced from UTF-16 offset 50408 to 50409. The 227.46 pt movement was already present when the input operation returned. The explicit layout and display calls did not move it further. The document height dropped by 3,234 pt across that frame. This narrows the investigation to synchronous input and any layout it triggers. The operation combines setMarkedText and insertText, so the measurements cannot separate those calls or prove the height change caused the shift. Avoid suppressing caret reveal or clamping scroll offsets on this evidence.

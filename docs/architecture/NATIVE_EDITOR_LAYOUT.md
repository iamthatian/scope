# Phase 11 · Mac editor opening and layout

31 December 2026 · Tasks, Notes and Journal

## Decision

Keep the production editor unchanged. I tested setting the writing font explicitly on first paint and asking TextKit to lay out fragments during the height scan. Neither the app timings nor a separate fragment benchmark established a consistent benefit. In Tasks, baseline window medians ranged from 37.71 to 59.53 ms. The second pair of baseline windows was already as fast as the experimental build. Other builds were active during this comparison.

The existing editor still lays out the selected document synchronously. Fitted editors keep the width and font cache, incremental edit path, terminal caret measurement and extra line fragment. Documents of at least 32,768 UTF-16 units use viewport sizing, with exact height retained for documents containing tables through 96 Ki UTF-16 units. No changes to input handling, persistence, rendering or UIKit are needed for the probes.

## Paired experiment

Each build opened 60 records per window, twice per launch, with 1,000 seeded records. The launch order was baseline, experiment, experiment, baseline. All 24 windows released both the host and model. Times are medians of the four window statistics in milliseconds. Each column shows baseline → experiment.

| App | Median open | p95 open | p95 action | p95 layout | p95 display and flush |
| --- | ---: | ---: | ---: | ---: | ---: |
| Notes | 20.74 → 20.43 | 23.16 → 22.35 | 0.47 → 0.47 | 17.70 → 16.92 | 5.22 → 5.04 |
| Journal | 34.33 → 34.58 | 36.05 → 37.42 | 0.69 → 0.68 | 29.42 → 30.05 | 6.18 → 6.44 |
| Tasks | 46.51 → 39.50 | 50.93 → 45.69 | 0.54 → 0.49 | 45.10 → 40.38 | 5.66 → 4.98 |

## Repeating the checks

```sh
HARU_OPEN_ONLY=1 HARU_EDITOR_OPEN=1 HARU_AUDIT=1 HARU_BENCH_COUNT=1000 HARU_CYCLES=2 scripts/bench-views.sh
scripts/audit-editor.zsh
scripts/check-editor-surfaces.zsh
swift -swift-version 6 -module-cache-path build/modules tests/editor/NativeCaret.swift
```

[InteractionBench](../../tests/ux/InteractionBench.swift) reads the visible text container width and clipped height after the first synchronous display flush. Index zero is the first open in each window. Subsequent indices are switches. The fit and draw intervals are editor counters collected across the opening action, layout and display. They can overlap other timings. A zero fit time is expected for independently scrolling editors. Omit HARU_EDITOR_OPEN for timing comparisons without inspection overhead.

The [editor suite](../../tests/editor/Benchmark.swift) now compares cold and settled height, raw height and fragment ranges for six texts at 110, 320, 544.5 and 680 points. It includes blank lines, terminal newlines, multilingual text and soft wrapping. A separate comparison of the two TextKit strategies on fresh text views agreed on fragment geometry, usage bounds and final caret position in 28 cases.

## Production editor measurements

A separate optimized build with the experimental changes removed captured one visible editor per selection for 120 opens in each product. All six windows released their hosts and models. The source snapshot included concurrent workspace edits, so these timings are separate from the paired comparison.

| App | Text width × visible height (pt) | Fit median / p95 (ms) | Draw median / p95 (ms) |
| --- | ---: | ---: | ---: |
| Notes | 648 × 544 | No fitted layout | 0.236 / 0.263 |
| Journal | 764 × 480 | No fitted layout | 0.051 / 0.071 |
| Tasks | 644 × 534 | 1.188 / 1.795 | 0.367 / 0.488 |

Tasks recorded a median of four height cache misses and 20 hits per open. The first opens in the two windows took 2.486 and 1.487 ms for fitting. The visible width is the final width. The fit time includes all proposals, which may have different widths. The seeded records did not trigger long-document viewport estimation. Neither draw time nor fit time includes all of AppKit's viewport work. In particular, Notes recorded no synchronous draw interval on the first selection of either window. The next useful measurement is time spent in TextKit layout within the containing window's layout pass.

## Dedicated editor checks

The optimized Mac editor suite passed 80 of 86 checks with the original layout code. Cold height parity, incremental edits, double Return at EOF and external scroll propagation passed. The six timing failures also occurred in the experimental build.

- The 500 KB and 1 MB documents took 16.01 and 27.02 ms to settle after resizing. The budget was 8.33 ms. Drag p95 stayed under 1.55 ms for both.
- Draw p95 exceeded 2 ms for mixed Markdown (3.06 ms), 500 KB (2.76 ms), 1 MB (2.53 ms) and 2,000 lines of code (3.81 ms).
- The separate resize display probe reported zero late intervals across 200 samples at 60 Hz and 201 at 120 Hz. This probe measures callback cadence during resizing and does not cover the final release cost.
- The Tasks window with 1,500 background tasks, rich blocks, image, audio and video fixtures passed the operation audit. All 60 Return presses preserved content with zero clipped samples or late reveals.

The standalone TextKit caret control passed 12 checks. Separate AppKit list and editor surface tests passed on the experimental build, including marked input, bidirectional selection, media, Find, replacement and undo. The interactive test window passed its double Return caret check and reported one embed after resizing. It was closed after those probes.

### Reproducing the viewport shift

Run the full middle-of-document scenario with direct and marked Hangul input above an image. Use a 120 Hz display and a fixture directory containing test.mp4 and test.m4a. The operation audit creates those files when run through scripts/audit-editor.zsh.

```sh
scripts/bench-editor.sh --strict --middle-audit --task-window --large-library --rich-blocks \
  --media-dir build/benchmarks/operation-media --output build/benchmarks/phase11-middle.json
```

Both builds recorded a 227.46 pt maximum change in the clip origin during an editing frame at 120 Hz and 36,000 pt/s. The limit is 1 pt. The other three combinations of speed and refresh rate recorded zero drift. The fast scenario also recorded one scrollbar reversal at 60 Hz and two at 120 Hz. The measurements do not identify which edit or height update caused the movement. Capture the previous and current clip origin, selected range and document height at the first failing frame before changing scroll anchoring.

### Full window runs with the original layout

| Scenario | Strict passes | Empty frames | Stationary frames | Failures |
| --- | ---: | ---: | ---: | --- |
| Scroll | 1/4 | 0 | 1 | Missed deadlines and one stall at 60 Hz, 36,000 pt/s |
| Alternate editing and scrolling | 1/4 | 0 | 0 | Timing limits. No content or reopen failures |
| Type above an image and scroll | 0/4 | 0 | 0 | Timing limits, scrollbar reversals and the viewport shift above |

The two passing scenarios ran at 60 Hz and 2,400 pt/s. Each row covers both speeds at 60 and 120 Hz. The strict assessment includes both timing and correctness. The thresholds were unchanged.

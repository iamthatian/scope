# Tasks on macOS · Native list interactions and completion graphics

[List follow-up](TASK_LIST_CONTINUITY.md) · [Per-process measurements](task-interaction-release.csv) · [Earlier baseline](TASK_MOUNT_FOLD.md)

## Release results

Previous → updated. Latency and CPU are milliseconds per input. Peak footprint and its increase above the start of each phase are MiB. The percentages compare median latency. The 1,000-task run uses the same wheel step size with 64 down and 56 up.

| Interaction | Median | Change | p95 | CPU | Peak | Increase |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| List mount | 174.48 → 195.74 | +12.2% | — | 217.08 → 308.35 | 57.97 → 56.61 | 42.06 → 41.48 |
| Selection | 42.71 → 31.14 | -27.1% | 76.29 → 48.67 | 87.08 → 52.49 | 62.70 → 60.91 | 5.45 → 4.44 |
| One group disclosure | 19.04 → 28.04 | +47.3% | 23.89 → 51.61 | 28.38 → 53.54 | 60.80 → 148.58 | 0.00 → 89.67 |
| Two groups disclosure | 52.59 → 51.28 | -2.5% | 89.45 → 89.33 | 120.69 → 98.34 | 79.36 → 160.13 | 22.67 → 104.05 |
| Wheel after folding | 22.97 → 18.45 | -19.7% | 29.71 → 22.04 | 17.42 → 17.76 | 99.59 → 149.91 | 39.33 → 1.62 |
| Wheel with two groups | 30.05 → 18.87 | -37.2% | 48.69 → 23.94 | 27.61 → 28.13 | 132.95 → 154.56 | 56.95 → 0.00 |
| Fresh wheel | 24.14 → 18.41 | -23.7% | 30.10 → 26.04 | 20.90 → 20.63 | 98.28 → 60.45 | 41.05 → 3.66 |
| 1,000 tasks, 120 wheel events | 27.23 → 17.51 | -35.7% | 34.28 → 20.22 | 23.91 → 19.54 | 126.09 → 71.42 | 60.06 → 6.12 |
| First completion | 92.14 → 113.55 | +23.2% | — | 519.26 → 235.52 | 162.41 → 73.11 | 105.38 → 17.02 |

Selection improved 27% and the 1,000-task wheel p95 improved 41%. All five updated first completions peaked at 0.02 MiB in the graphics ledger, down from 89.00 MiB in every control. Completion CPU fell 55%, but median click latency increased 21.41 ms and the list took 21.26 ms longer to mount.

With two groups, CPU per disclosure fell 19%. The 1.31 ms median improvement is small relative to run-to-run variation. The p95 was effectively flat. Single-group disclosure regressed by 9 ms versus the matched control and was slightly slower than the historical 27.5 ms baseline. Scrolling after disclosure added little memory itself, but sometimes inherited a large outstanding graphics allocation from the preceding fold.

### Memory around first completion

| Sample | Footprint (MiB) | Live heap (MiB) | Graphics (MiB) |
| --- | ---: | ---: | ---: |
| pre-complete | 56.84 → 56.20 | 26.55 → 26.53 | 0.02 → 0.02 |
| complete | 158.59 → 66.75 | 31.04 → 28.13 | 89.00 → 0.02 |
| closed-1 | 65.69 → 59.97 | 12.41 → 11.27 | 8.00 → 0.02 |

## What caused the graphics spike

I isolated the completion action in the previous optimized module with the real Tasks root mounted. The control was a native click. The other probes invoked individual parts of the action directly. These diagnostic readings are separate from the timed clicks.

| Probe | Graphics ledger (MiB) |
| --- | ---: |
| Completion circle click | 89.00 |
| Feedback toast alone, with or without animation | 0.02 |
| Toggle without outer animation | 0.02 |
| Animated change that removes the row immediately | 0.02 |
| Animated change that keeps the completed row visible, without toast | 89.00 |
| Native click with animations disabled in the transaction | 0.02 |

Animating the in-place completion was sufficient to reproduce the allocation. The list now calls the same toggle directly. The completed row stays visible and the feedback still offers Undo. The test verifies both completion and the presence of the Undo action. It does not click Undo. This change is scoped to the list circle. Other completion entry points were outside this experiment.

## Measurement method

The previous build is the last build in [the mounting and folding report](TASK_MOUNT_FOLD.md), rerun with the same timed actions and sampling code as the update. Both snapshots include concurrent source changes. These results compare integrated builds and cannot assign the gains to individual edits. The linker warned that a native object targeted macOS 27.3 while linking for 27.2. Both use whole-module Swift `-O` with testing enabled, optimized event drivers and release Rust libraries. The driver mounts the actual Tasks root in a 1120 × 730 AppKit window with an 895-point list. It is a testable release build outside the signed bundle.

Five rounds varied launch order for 250 tasks. Three rounds covered 1,000 tasks. The two extra short-list rounds were added because system load varied substantially. Each process opened a fresh copy of a seeded library. The single-group fixture has 250 multilingual tasks. The two-group fixture has two priorities with 125 simple tasks each. Each list run clicked the checkbox eight times, alternated folding and expanding eight times, then sent 24 pixel-wheel events of 128 pixels, reversing after 14. Two-group runs skipped selection and toggled the first group while checking the other's row count and document height. Fresh wheel and completion used independent launches. Clicks go through AppKit and wheel events go to the native scroll view. Assertions check IDs, height, scroll direction and release of the window, view host and model.

Results are medians of per-process statistics. Timing ends after layout, display and a Core Animation flush. CPU includes settling for 17 ms per wheel step, 300 ms per ordinary click and 650 ms for completion. The eight-click p95 is the slowest click in each launch. Single-action phases have no meaningful within-run percentile. Measurements exclude time to physical display. The Mach graphics ledger overlaps footprint and measures memory, not GPU time. Sampling before the phase, after flush and roughly every 8 ms during settling can miss shorter peaks. GPU utilization was unavailable.

## Verification and limitations

The updated release passed the six-click sequence that closes both sections, opens the first alone, then restores both. Each step checked the visible IDs and table row count. Additional native checks covered opening a task via whitespace, renaming after cell reuse, dragging a task under another, cancelling a drop gap, changing window width, property popover reopening, context menu presentation and dismissal, both wheel boundaries, both highlight jumps, and clicking the first title after returning. The 577-point inspector fixture folded in 29.14 ms and scrolled in 17.79 ms median in one run. The tooltip coordinator suite passed ten consecutive runs on the measured module.

Three open, select, fold, scroll and close cycles in one process released the model, view host and window each time. Live heap after closing was 11.51, 11.76 and 11.76 MiB. This short run cannot rule out slower leaks.

One control process stopped after mounting during the third two-group round. Both sides were rerun on fresh copies for that pair. The discarded updated run reported 41.29 ms median disclosure, 74.32 ms p95 and an 86.59 MiB graphics peak. Heavy concurrent compilation affected timings. The Swift snapshot includes the concurrent table integration and predates later unrelated edits in InlineRenderer.swift. No dictionary, tokenization or search logic was changed in this pass.

### Other graphics allocations

- Folding sometimes triggered a large transient graphics allocation. In isolated probes the same code produced either 0.02 or 84.27 MiB. Suppressing AppKit animations did not reliably prevent it. The control without suppression also returned to 0.02 MiB. In eight subsequent isolated runs, hiding parked hosts, setting their alpha to zero, disabling SwiftUI animations and leaving the hosts unchanged all yielded 0.02 MiB. These probes did not isolate the cause.
- The menu fixture left 88.09 MiB in the graphics ledger one second after closing even though all three weak references had cleared. In the preceding module, one close with the context menu open still retained the model and window at one second. Later checks with and without explicit cancellation released all three objects by five seconds. Two of those runs dropped from 88.09 to 2.23 MiB by the two-second sample. The final menu fixture explicitly cancels the panel and verifies dismissal.

In the 46 successful timed launches, three of five updated list runs and three of five updated two-group runs recorded a fold graphics peak above 80 MiB. The largest was 86.59 MiB. The controls did not reproduce this. The extra disclosure transaction did not eliminate the issue. Two more edge traversals and three two-group stress cycles passed. After exercising both headers before timing each stress cycle, all three fold peaks were 0.02 MiB and the closed heap was 10.49, 10.73 and 10.76 MiB. Those warm runs are excluded from the table.

## Changes and tradeoffs

- A concurrent change in the workspace moved the production list to NSTableView with SwiftUI rows. The comparison includes that change. The runner does not use the fixed-height benchmark table. A row's measured height can change during editing, wrapping or a drag.
- Selection, keyboard highlight and editing already notify TaskLine directly. When the cached section contents, visibility, layout and environment are unchanged, the coordinator avoids rebuilding the task index and replacing each visible task host's root. Headers and the footer still refresh. New task snapshots with identical IDs refresh too. Sections containing habits take the full update path.
- The checkbox appears in a fixed gutter. A spacer lets the existing row background handle whitespace clicks. Selection mutations avoid a second publish when removing an ID. Tooltip triggers defer cleanup and activation handling until first hover. The cleanup remains active after pointer exit for the tooltip grace period.
- The header toggles disclosure in a transaction with animations disabled. Reloading the table previously destroyed the visible task views. The coordinator takes up to 20 task views out of the general reuse queue during a fold. A later disclosure can reclaim a detached view by section and task ID. It rebinds the view to its current row so height updates use the correct index. The cache clears on scrolling, changed data or layout, changed environment coordinators, or growth beyond 40 entries. It is scoped to the table coordinator.
- Cycling through 20 reuse identifiers per leading group did not reliably return the matching views after reloading the table. In a separate matched batch this version folded one group in 42.51 ms and a group in a pair in 68.85 ms. The final build uses a general reuse queue for normal scrolling.
- Two alternatives were tried before the table integration. Keeping up to four lazy group stacks mounted improved two-group disclosure but raised scroll memory. A custom row layout did not reliably improve post-fold scrolling. Neither is in the measured production path.

## Reproduction

Run `HARU_EVENTS=suite scripts/bench-views.sh Tasks` for the native interaction suite. For long scrolling use `HARU_EVENTS=1 HARU_PHASES=scroll HARU_CYCLES=1 HARU_LONG_SCROLL=1 HARU_BENCH_COUNT=1000 scripts/bench-views.sh Tasks`. The earlier release was retained locally as the control. The scripts build the current workspace.

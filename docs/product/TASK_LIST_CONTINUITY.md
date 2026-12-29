# Tasks · Disclosure, completion and continuous scrolling on macOS

[Scroll frame pacing](TASK_SCROLL_FRAMES.md) · [Per-launch data](task-list-continuity.csv) · [Previous release](TASK_INTERACTION_RELEASE.md)

The measurements compare the previous integrated build with this update on the same Mac. Times are milliseconds per action. Memory columns show peak process footprint and its increase above the start of each phase, in MiB. Lower is better.

| Interaction | Median | Change | p95 | CPU | Peak | Increase |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| List mount | 179.88 → 182.35 | +1.4% | — | 216.29 → 281.86 | 56.34 → 56.28 | 41.25 → 40.85 |
| Selection | 34.97 → 34.52 | -1.3% | 51.80 → 61.79 | 48.02 → 51.25 | 60.73 → 60.86 | 4.21 → 4.50 |
| One group disclosure | 28.77 → 15.00 | -47.9% | 38.41 → 27.35 | 45.34 → 30.13 | 60.20 → 60.09 | 0.68 → 0.31 |
| Two groups disclosure | 43.49 → 17.97 | -58.7% | 85.07 → 82.98 | 82.00 → 47.67 | 71.75 → 72.03 | 17.23 → 16.39 |
| Wheel after folding | 18.70 → 18.51 | -1.0% | 22.24 → 23.94 | 18.12 → 19.01 | 60.91 → 61.87 | 1.44 → 2.17 |
| Wheel with two groups | 19.07 → 19.20 | +0.7% | 24.00 → 22.42 | 18.70 → 19.24 | 71.72 → 76.25 | 0.00 → 3.86 |
| Fresh wheel | 19.00 → 18.33 | -3.5% | 23.39 → 23.64 | 19.31 → 18.59 | 60.08 → 59.30 | 3.31 → 3.53 |
| 1,000 tasks, 120 wheel events | 18.33 → 17.87 | -2.5% | 21.96 → 25.98 | 19.27 → 18.24 | 70.88 → 68.75 | 5.11 → 3.06 |
| Continuous | 2.31 → 2.29 | -0.9% | 10.65 → 9.45 | 4.21 → 4.23 | 58.20 → 59.39 | 1.67 → 2.61 |
| First completion | 101.13 → 69.40 | -31.4% | — | 119.84 → 71.21 | 73.13 → 57.41 | 16.92 → 2.16 |

## Interpretation

- Folding reached 15.00 ms, beating the earlier 19.04 ms baseline. The previous build reached 86.59 MiB graphics in one of six single-group trials and 84.27 MiB in one of three two-group trials. The updated build stayed at 0.02 MiB in all nine timed trials. These are sampled absolute peaks. The first reveal of another populated group remains expensive, with an 82.98 ms p95 across two-group trials.
- First completion beat the earlier 92.14 ms baseline. The completed row stayed in place in all three updated trials and moved in all three previous trials. The peak footprint increase fell from 16.92 to 2.16 MiB. Search indexing and dictionary loading were unchanged.
- Mounting remains unresolved. Across all 15 fresh launches per build with the same 250-task single-group fixture, median time was 176.08 → 176.29 ms, CPU was 215.16 → 233.45 ms and peak footprint was 56.41 → 56.24 MiB. The six list-only comparisons above are slower than the historical 174.48 ms target. Selection also has a slower worst click despite similar median latency.
- Continuous input reached 576 points in every trial. Median p95 time between event starts fell from 20.48 to 18.10 ms. The number of gaps above 16.67 ms fell from 17 to 16 of 95. This includes the runner's settling interval. The 1,000-task p95 worsened by 4.02 ms even though its median and memory improved. Two-group scrolling used 4.53 MiB more at peak. These results do not establish hitch-free scrolling.

### Completion memory in MiB

| Sample | Footprint | Live heap | Graphics |
| --- | ---: | ---: | ---: |
| pre-complete | 56.14 → 55.33 | 26.34 → 26.38 | 0.02 → 0.02 |
| complete | 66.70 → 56.74 | 28.01 → 27.69 | 0.02 → 0.02 |
| closed-1 | 59.31 → 46.49 | 11.25 → 11.21 | 0.02 → 0.02 |

## Validation and exceptions

The 42 successful timed launches all released the model, hosting view and window. One earlier 1,000-task run stopped in a scroll precondition after mounting. Both halves of that pair were rerun. An initial menu check stopped in the interaction runner and one checkbox failed to deselect on the second click during an initial reopen test. Three isolated menu runs and the repeated single-group run subsequently passed. The causes of the initial failures remain uncertain.

The separate three-cycle single-group test recorded a **92.22 MiB graphics peak on first mount**. Graphics fell to 2.23 MiB before folding and stayed there through reopening. Live heap after close was 15.36, 15.43 and 15.45 MiB. This does not identify the allocator or rule out slower leaks. The folding result should not be generalized to window creation.

Table parity, row hit testing, drag and editor reuse, narrow layout, scroll limits, and independent disclosures passed. With selection active, 96 small wheel steps took 2.11 ms median and 8.85 ms p95. Both with and without the inspector, the list kept its full 627-point height and reached the last task with 144 points of clearance. Three additional two-group reopen cycles released all three references each time and recorded 0.02 MiB graphics during folds. Run the native interaction suite with `HARU_EVENTS=suite` in `scripts/bench-views.sh` to exercise these paths.

In a separate four-run experiment, requesting 136 extra points of prepared content before scrolling left AppKit’s prepared height unchanged at 648.5 points. The two attempts had mixed p95 results, so the app does not request extra preparation.

## What changed

- The selection bar used to take 122 points out of the viewport. A checkbox click on the previous build reduced it from 627 to 505 points and clipped a partially visible row. The updated list keeps all 627 points and supplies clearance in the scrolling footer. Native wheel input reached the last task with 144 points below it.
- In lists of up to four groups whose first group has more than 20 tasks and a header, the list retains one extra table after the first collapse. It switches visibility, hit testing and accessibility between the expanded and collapsed tables. This avoids detaching and parking individual hosting views. Other groups and smaller lists still use ordinary table updates. The second viewport costs memory, particularly when another large group becomes visible.
- A newly completed task can leave the active plan. Appending it to the bottom required replacing the visible cells. The unsearched list now records the task's prior position and merges recently completed rows there if they still match. Unchanged task cells retain their hosting roots. Drop targets receive section metadata without retaining old task arrays.
- Rows start with their real SwiftUI content. The table opts into AppKit responsive scrolling and accepts precise offsets between row boundaries. A concurrent workspace change moved inspector spacing into the content of each row. The tested source snapshot predates later edits to other views.

## Method

Six paired rounds for the list sequence and three per other interaction used independent processes and fresh database copies, varying launch order. Both builds used optimized whole-module Swift with testing enabled and release Rust libraries. The AppKit runner hosted the production Tasks root in a 1120 × 730 window. It sent real mouse events through AppKit and pixel wheel events to the scroll view. It did not launch the signed bundle. The linker warned about a native object targeting macOS 27.3 while linking for 27.2.

Each 250-task list run clicked the checkbox eight times, alternated collapse and expansion eight times, then sent 24 wheel events of 128 pixels. Two-group runs used two priorities with 125 tasks each and skipped selection. Separate processes measured first completion, fresh scrolling, 96 consecutive six-pixel steps with an eight-millisecond settling interval, and 120 wheel steps on 1,000 tasks.

The table reports medians of per-process statistics. Mount and completion have one sample per process. For eight clicks the per-process p95 is the maximum. Timings include synchronous layout, display and Core Animation flush. CPU includes settling. Graphics ledger samples overlap footprint and can miss brief peaks. These tests measure input processing, not physical display frame rate, GPU utilization or the feel of a trackpad. Other active builds and window focus can affect measurements.

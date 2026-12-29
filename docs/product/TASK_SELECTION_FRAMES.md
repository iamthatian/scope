# Tasks · Selection and row layout

[Native row comparison](TASK_NATIVE_ROWS.md) · [Per-launch scroll data](task-selection-frames.csv) · [Earlier CPU study](TASK_SCROLL_CPU.md)

**The build still misses visible frame deadlines.** Steady scroll offsets changed 59.7–59.8 times per second at 60 Hz input and 119.3–119.8 at 120 Hz. Observed window changes were 52.8–55.5 and 66.2–73.9 per second respectively. At 120 Hz the steady callback p95 was 8.73–10.61 ms. During fast movement CPU reached 92.7–99.6% and observed window changes reached 76.9–83.2 per second. The current harness cannot distinguish every rendering hitch from losses in window capture.

## Correctness first

The previous build could leave a property editor active during selection. A native checkbox click left neighboring property strips visually unchanged. Clicking the High priority flag opened its editor while the task was selected. The old selection timings undercounted the work needed to disable controls.

The control for this comparison adds an explicit disabled modifier around the property strip on the old row path. The candidate tracks selection mode in each reused host and observes it in the checkbox, title and property subtrees. The individual selected ID still refreshes its own row. The title keeps modifier-click selection, inline editing and its change of pointer and tooltip. Only an editing row needs to watch for committing on selection entry.

The measured property strip now uses the existing priority layout with an intrinsic proposal for controls already known to fit. Unknown sizes and partially populated rows keep their normal measurement path. The editor closure stays with the current task. The button receives its label and a binding to the local presentation state. Selection mode disables the property strip and renders the original dimmed labels with their tooltips and accessibility information. Recycled read-only values skip the editor state entirely.

An intermediate build kept disabled buttons mounted throughout selection. It improved toggle latency but repeatedly slowed fast selection scrolling. In three capture-off comparisons the full-width median went from 105.5 to 86.5 offset changes per second. With both sidebars it went from 114.0 to 102.2. This version was rejected.

## Optimized build and native UI input

Swift whole-module optimization and the Release core ran the Tasks root in a real 1,120 × 730 AppKit window. Each launch used a temporary library with 250 fully populated tasks in 12 projects, 200 subtasks, 50 blocked items and 14 properties enabled. Both sidebars means navigation and inspector. Neither hides both. The selection sweep starts with a checkbox click and verifies the selected ID.

A display link drives pixel wheel events through the native scroll view over four seconds. The fast sweep crosses 3,000 points in half a second. The steady sweep takes two seconds for the same distance. No hardware trackpad input was used. CPU uses 100% per core. Memory is sampled process footprint in MiB. Each row is one launch and concurrent system load can affect comparisons.

Window FPS counts changed pixel samples from ScreenCaptureKit complete frames using their display timestamps. A capture may miss changes or introduce work. Moving/s counts observed changes of the native scroll offset. Neither value guarantees panel FPS. The 60 and 120 Hz inputs have budgets of 16.67 and 8.33 ms. The CSV records callback and window gaps separately. Zero gaps over 33.34 ms does not imply zero dropped frames.

## Selection latency

Each timing covers eight native checkbox clicks per layout through synchronous window layout and transaction flush. A separate correctness assertion follows each click. The measurement excludes the subsequent settling interval. The earlier build with stale enabled controls took 34.88 and 49.11 ms median. The corrected control and final candidate both do more work. Selection entry and exit remain well above a frame, and the p95 values increased slightly.

| Sidebars | Control median ms | Final median ms | Control p95 ms | Final p95 ms |
| --- | ---: | ---: | ---: | ---: |
| Neither | 106.40 | 98.52 | 112.04 | 113.79 |
| Both | 80.57 | 79.23 | 93.93 | 95.87 |

A separate phase keeps the first task selected while adding and removing the second task eight times. It verifies both IDs after each click. This phase avoids changing the enabled state of every visible property. The extra cost of opening both sidebars remains substantial.

| Sidebars | Control median ms | Final median ms | Control p95 ms | Final p95 ms |
| --- | ---: | ---: | ---: | ---: |
| Neither | 23.59 | 21.72 | 26.18 | 22.58 |
| Both | 44.21 | 42.48 | 68.33 | 52.10 |

## Fast input without capture

The corrected control and final candidate ran in separate batches. The final run improved offset throughput in all four comparisons. The full-width List had two callback gaps above 33.34 ms. Its peak footprint increased by 1.69 MiB. Selected peak rose by 2.31 MiB full-width and 3.08 MiB with both sidebars. The raw CSV uses the prefix `window_` for capture measurements. Those fields are empty here.

| Build | Input | Sidebars | View | Window FPS | Window p95 ms | Moving/s | Callback p95 ms | Gaps over 33 ms | CPU % | Peak MiB |
| --- | ---: | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| control10 | 120 | Neither | List | – | – | 93.2 | 17.84 | – | 98.6 | 82.11 |
| read10 | 120 | Neither | List | – | – | 110.3 | 12.77 | – | 94.6 | 83.8 |
| control10 | 120 | Neither | Selection | – | – | 112.5 | 12.71 | – | 92.7 | 87.3 |
| read10 | 120 | Neither | Selection | – | – | 113.0 | 12.64 | – | 90.8 | 89.61 |
| control10 | 120 | Both | List | – | – | 101.2 | 14.68 | – | 96.6 | 90.44 |
| read10 | 120 | Both | List | – | – | 112.3 | 13.33 | – | 87.7 | 89.7 |
| control10 | 120 | Both | Selection | – | – | 111.4 | 13.11 | – | 95.1 | 93.72 |
| read10 | 120 | Both | Selection | – | – | 117.5 | 10.0 | – | 83.4 | 96.8 |

## Fast input with capture

| Build | Input | Sidebars | View | Window FPS | Window p95 ms | Moving/s | Callback p95 ms | Gaps over 33 ms | CPU % | Peak MiB |
| --- | ---: | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| read10 | 120 | Neither | List | 76.93 | 23.39 | 96.1 | 17.5 | 2.0 | 99.6 | 88.02 |
| read10 | 120 | Neither | Selection | 81.91 | 23.07 | 108.4 | 14.34 | 1.0 | 98.2 | 93.56 |
| read10 | 120 | Both | List | 81.91 | 18.74 | 103.8 | 14.48 | 1.0 | 96.1 | 91.31 |
| read10 | 120 | Both | Selection | 83.15 | 18.85 | 115.0 | 11.81 | 0.0 | 92.7 | 99.56 |
| read10 | 60 | Neither | List | 57.19 | 23.62 | 57.7 | 21.75 | 4.0 | 80.2 | 89.02 |
| read10 | 60 | Neither | Selection | 57.01 | 25.22 | 58.5 | 19.71 | 6.0 | 78.7 | 90.92 |
| read10 | 60 | Both | List | 58.75 | 25.56 | 59.5 | 16.73 | 1.0 | 71.6 | 93.5 |
| read10 | 60 | Both | Selection | 57.0 | 25.45 | 57.7 | 18.18 | 3.0 | 70.6 | 98.53 |

## Steady input with capture

| Build | Input | Sidebars | View | Window FPS | Window p95 ms | Moving/s | Callback p95 ms | Gaps over 33 ms | CPU % | Peak MiB |
| --- | ---: | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| read10 | 120 | Neither | List | 66.22 | 25.81 | 119.5 | 10.61 | 1.0 | 58.6 | 84.47 |
| read10 | 120 | Neither | Selection | 69.21 | 25.41 | 119.3 | 9.48 | 1.0 | 53.7 | 90.42 |
| read10 | 120 | Both | List | 70.6 | 25.72 | 119.8 | 9.9 | 0.0 | 51.2 | 91.24 |
| read10 | 120 | Both | Selection | 73.85 | 25.57 | 119.7 | 8.73 | 0.0 | 50.5 | 98.42 |
| read10 | 60 | Neither | List | 55.52 | 33.37 | 59.8 | 16.71 | 13.0 | 48.1 | 82.03 |
| read10 | 60 | Neither | Selection | 52.78 | 33.72 | 59.8 | 16.71 | 17.0 | 44.3 | 90.05 |
| read10 | 60 | Both | List | 55.25 | 27.17 | 59.7 | 16.71 | 8.0 | 44.8 | 89.94 |
| read10 | 60 | Both | Selection | 53.75 | 33.5 | 59.7 | 16.72 | 12.0 | 42.1 | 95.8 |

## Behavior checks

All 49 comparable property fingerprints matched between the corrected control and final build. The final runner additionally recycled rows while selected, verified the disabled appearance on return and checked that deselecting restored the original controls. It rejected a priority editor click during selection and then changed High to Medium on the intended recycled task after deselection. These checks use native events and bitmap comparisons in a different launch from the timing sweeps.

The final simple fixture passed row hit targets, selection scrolling with 144 points below the last task, two status picker openings and dismissals, context menu dismissal, eight folds and first completion with Undo feedback. Median fold latency was 5.73 ms and first completion was 32.68 ms. An intermediate version had intermittent menu failures. One final full-width steady 60 Hz selection launch stopped after mount without a frame result and passed on retry. The cause remains unknown. The CSV includes completed sweeps only.

Sampled graphics memory peaked at 0.02 MiB in the scroll, fold and completion runs. The separate menus run reported 88.09 MiB graphics one second after close in both control and final builds. The original control from the earlier study also showed that allocation. The samples cannot attribute it or rule out transient peaks. The root host and model released. Captured runs retained an empty closed window shell at one second, and capture-off sweeps released the window.

## Repeat

```sh
HARU_EVENTS=frames HARU_DENSE_MATRIX=1 HARU_DISPLAY=1 zsh scripts/bench-views.sh
HARU_EVENTS=1 HARU_PHASES="select extendSelection" HARU_DENSE=1 HARU_BENCH_COUNT=250 HARU_NAVIGATION=0 HARU_INSPECTOR=0 HARU_CYCLES=1 zsh scripts/bench-views.sh
HARU_EVENTS=1 HARU_PHASES=denseProperties HARU_DENSE=1 HARU_BENCH_COUNT=250 HARU_NAVIGATION=1 HARU_INSPECTOR=0 HARU_CYCLES=1 zsh scripts/bench-views.sh
```

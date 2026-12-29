# Tasks list native row comparison

[Individual launches and frame gaps](task-native-rows.csv) · [Previous SwiftUI study](TASK_SELECTION_FRAMES.md)

All pairs read **SwiftUI → native**. Both arms share the same selection isolation. This measures the incremental effect of native drawing. It cannot attribute the difference to selection isolation alone.

**Historical hosted experiment.** For fast 120 Hz input, median window changes across the four configurations rose from 73.8 to 94.3 per second and median CPU dropped from 97.1% to 65.4% of a core. Median peak footprint rose from 92.1 to 104.5 MiB. At 60 Hz the same medians were 55.9 → 58.0 window changes per second, 77.1% → 48.0% CPU and 93.0 → 104.2 MiB. The fast 60 Hz list with both sidebars regressed slightly in capture. The native steady 120 Hz selection run without sidebars had a 35.45 ms callback gap. Selection entry and exit still exceed a frame budget at either refresh rate.

## What changed

The list still uses NSTableView and a SwiftUI host. For an eligible single-line row the host can now show one AppKit drawing view. It draws text directly and uses the existing property definitions and SwiftUI labels for small pieces of reusable artwork. The artwork cache is scoped to one table, bounded at 256 entries and cleared on scale, appearance or locale changes. CPU bitmap rendering avoids the graphics allocation seen with ImageRenderer.nsImage in a discarded prototype.

Selection mode and membership are separate from the task content revision. The table still checks visible items. It updates the affected checkbox and highlight when membership changes, and dims or restores the visible property controls when entering or leaving selection. Other parts of the app still receive model notifications.

Hover, first mouse-down and keyboard traversal can restore the original controls. A promoted row stays interactive until reuse to keep editors and popovers alive. The SwiftUI outer row owns drag and drop. Editing, keyboard highlighting, history, search, closed tasks, reminders, timers, recurrence, narrow widths and accessibility configurations including VoiceOver retain the existing content path.

## Reproduction

The renderer switches used in this historical comparison have since been removed. See the [direct-only results](TASK_DIRECT_ONLY.md) for current commands.

```sh
HARU_EVENTS=frames HARU_DENSE_MATRIX=1 HARU_DISPLAY=1 zsh scripts/bench-views.sh Tasks
```

One optimized Swift module built with `-O -whole-module-optimization`, release libraries and an optimized test executable hosted the real Tasks window. This is a Release benchmark harness with test hooks. It opens a 1120 × 730 window on temporary data. The scroll trials used fresh copies of a single fixture with 250 tasks including 200 children, 50 blocked tasks, all 14 properties enabled and 250 identifiers. Both sidebars means navigation plus the inspector. Each trial verifies the active renderer, single-line height and scroll travel. The selection runs click a checkbox and verify the selected ID before scrolling.

The display link requests 60 or 120 Hz on the same display. Each four-second trial sends pixel wheel events through the live scroll view. It traverses 3,000 points per leg in 0.5 seconds for fast and 2 seconds for steady. The order reverses for selection. Each cell is one launch per renderer, so small differences can reflect machine load and concurrent builds. No physical trackpad was used.

Window FPS counts changed pixel samples from complete ScreenCaptureKit frames using WindowServer display timestamps. Capture can miss changes or add load. Moving/s counts document offset changes sampled at display callbacks. Neither metric proves physical panel presentation. CPU uses 100% per core. Peak is sampled process footprint during the sweep. The CSV includes callback and captured gaps over 33.34 ms, worst gaps, graphics ledger peaks and mount metrics.

## Fast scroll

| Hz | Sidebars | View | Window FPS | Window p95 ms | Moving/s | Callback p95 ms | CPU % | Peak MiB |
| ---: | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 120 | Neither | List | 71.0 → 94.6 | 25.2 → 17.3 | 87.4 → 119.5 | 17.4 → 8.8 | 98.9 → 64.1 | 83.6 → 104.2 |
| 120 | Neither | Selection | 69.7 → 99.1 | 24.8 → 15.8 | 98.8 → 117.3 | 17.3 → 9.7 | 97.2 → 70.8 | 90.1 → 111.2 |
| 120 | Both | List | 76.7 → 89.4 | 23.7 → 16.4 | 96.8 → 119.6 | 15.7 → 8.9 | 97.0 → 64.5 | 94.1 → 104.5 |
| 120 | Both | Selection | 78.7 → 94.0 | 18.6 → 17.0 | 108.3 → 118.5 | 13.4 → 9.6 | 95.6 → 66.3 | 97.2 → 104.4 |
| 60 | Neither | List | 52.2 → 59.2 | 33.5 → 25.7 | 55.0 → 59.7 | 31.0 → 16.7 | 94.0 → 50.6 | 85.6 → 98.2 |
| 60 | Neither | Selection | 57.0 → 57.3 | 25.1 → 25.7 | 58.8 → 58.3 | 17.5 → 17.3 | 76.4 → 50.4 | 94.4 → 107.5 |
| 60 | Both | List | 55.5 → 55.0 | 26.8 → 32.1 | 57.5 → 59.8 | 22.5 → 16.7 | 77.7 → 45.5 | 91.5 → 100.9 |
| 60 | Both | Selection | 56.3 → 58.8 | 26.1 → 25.4 | 59.3 → 59.8 | 17.2 → 16.7 | 71.6 → 45.2 | 95.6 → 108.0 |

## Steady scroll

| Hz | Sidebars | View | Window FPS | Window p95 ms | Moving/s | Callback p95 ms | CPU % | Peak MiB |
| ---: | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 120 | Neither | List | 67.4 → 103.1 | 25.8 → 16.8 | 117.5 → 119.3 | 10.9 → 8.4 | 54.4 → 44.2 | 81.7 → 93.1 |
| 120 | Neither | Selection | 62.9 → 87.4 | 25.3 → 24.6 | 118.8 → 113.5 | 9.7 → 11.2 | 50.9 → 50.8 | 90.6 → 102.8 |
| 120 | Both | List | 64.4 → 78.1 | 32.9 → 21.5 | 114.3 → 119.5 | 13.9 → 8.5 | 54.9 → 45.1 | 90.4 → 102.3 |
| 120 | Both | Selection | 71.3 → 75.8 | 25.4 → 17.7 | 119.0 → 119.3 | 9.1 → 8.6 | 49.4 → 49.5 | 95.9 → 102.7 |
| 60 | Neither | List | 50.6 → 58.8 | 33.5 → 25.4 | 59.1 → 59.7 | 16.8 → 16.7 | 43.6 → 31.9 | 82.7 → 87.4 |
| 60 | Neither | Selection | 48.5 → 58.0 | 33.9 → 25.4 | 59.8 → 59.0 | 16.7 → 16.9 | 43.0 → 36.0 | 92.4 → 92.9 |
| 60 | Both | List | 48.8 → 58.5 | 33.9 → 25.0 | 59.3 → 59.8 | 16.7 → 16.7 | 47.2 → 30.2 | 91.4 → 91.9 |
| 60 | Both | Selection | 54.3 → 56.0 | 32.3 → 26.7 | 59.8 → 57.8 | 16.7 → 24.0 | 47.2 → 42.5 | 99.1 → 102.2 |

## Fast scroll without capture

| Hz | Sidebars | View | Window FPS | Window p95 ms | Moving/s | Callback p95 ms | CPU % | Peak MiB |
| ---: | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 120 | Neither | List | – | – | 50.3 → 111.8 | 36.5 → 12.2 | 98.7 → 68.7 | 84.2 → 86.7 |
| 120 | Neither | Selection | – | – | 84.6 → 102.0 | 19.0 → 19.1 | 97.3 → 79.8 | 90.0 → 96.0 |
| 120 | Both | List | – | – | 88.5 → 113.6 | 18.1 → 11.7 | 96.7 → 68.1 | 90.2 → 94.1 |
| 120 | Both | Selection | – | – | 104.0 → 117.5 | 14.6 → 10.9 | 94.1 → 69.7 | 97.8 → 100.2 |

## Selection and mounting

Each click series verifies eight changes of selection. Timing ends after synchronous layout, display and transaction flush. CPU includes the settling interval. With eight samples p95 is the maximum. These times measure click processing through the transaction flush. They exclude presentation latency.

| Sidebars | Click | Median ms | p95 ms | CPU ms per click |
| --- | --- | ---: | ---: | ---: |
| Neither | Enter / exit | 90.15 → 43.39 | 122.00 → 65.19 | 100.96 → 54.81 |
| Neither | Toggle second task | 29.53 → 20.01 | 33.02 → 39.43 | 36.47 → 29.13 |
| Both | Enter / exit | 68.37 → 47.80 | 94.02 → 67.68 | 77.82 → 58.24 |
| Both | Toggle second task | 48.14 → 37.54 | 59.59 → 48.14 | 54.09 → 49.29 |

Across 20 fresh processes per renderer the median mount time was 283.4 → 226.1 ms and median mount peak was 82.7 → 72.4 MiB.

## Checks and limitations

The first title click entered editing and the first completion click updated the intended task without prior pointer movement. Both renderers passed with both sidebar arrangements. The first eight rows were captured at rest, with one selected task and with two selected tasks at both widths. The snapshots retain the same property chips, hierarchy and selection states. Text rasterization still differs slightly. These checks do not establish pixel equality for every appearance or full interaction parity.

An [earlier comparison](task-native-rows-initial.csv) predates a change in narrow title truncation. It is separate from the tables above. On that build, three consecutive fast 120 Hz passes with neither sidebar and no capture settled at 83.0, 83.6, 83.8 MiB for SwiftUI and 92.4, 91.6, 88.6 MiB for native. After closing the window the process footprints fell to 48.9 and 46.6 MiB. Native live malloc bytes only grew from 24.7 to 25.7 MiB during those passes. The footprint increase cannot be attributed solely to live heap allocations. Three passes do not rule out a longer-term leak.

The later build uses Core Text for narrow-title truncation. Normalized image RMSE across the three two-sidebar snapshots dropped from 0.0366–0.0400 to 0.0091–0.0104. Full-width RMSE was 0.0072–0.0076. The A/B tables use the same optimized Tasks module for both renderers. The system was also running other work, so tail latencies are noisy.

On the first build, the row hit, table parity, edge, folding, first completion and selected-scroll checks passed. The last row had 144 points of clearance. Tab and Shift-Tab with Full Keyboard Access restored the original controls on all 16 passive rows. The status popover opened and dismissed twice. Both implementations opened the right-click menu, but a programmatic cancelOperation sent directly to the popover window failed to close it. A synthetic outside click also failed in both arms.

All 40 tabulated runs released the model and host. ScreenCaptureKit still held the detached, hidden window at the one-second check in the 32 recorded cases. All eight uncaptured windows released. One additional fast 120 Hz SwiftUI selection trial without sidebars failed the model release assertion after one second. It recorded 71.24 window changes per second, 96.2 moving updates per second and an 88.23 ms worst callback gap. The table uses the retry that passed. The failure needs longer lifetime tracing before drawing a conclusion about a leak.

The maximum sampled graphics ledger was 0.02 MiB during mounting and scrolling in this matrix. This metric does not cover all graphics resources or GPU time. The older large graphics spike did not reproduce here. With capture disabled the system load rose substantially, including a 50.3 updates per second SwiftUI outlier. The uncaptured results should not be used to estimate capture overhead.

On the updated build both renderers passed the dense property checks, keyboard traversal in both layouts, first clicks and selection identity checks. After waiting for layout and clicking the first menu item's center, both dismissed the context menu and opened Add connection for the correct task. Automated outside-click dismissal remains unverified. The optimized module was frozen for the run. Later concurrent edits to the separate direct-cell and drop paths are outside these measurements.

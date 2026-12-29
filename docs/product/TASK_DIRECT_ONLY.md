# Tasks list · Direct AppKit cells

For the migrated AppKit window, see the [frame delivery study](TASK_FRAME_PIPELINE.md). The measurements below are historical.

The macOS task list has one renderer. Every task row is an AppKitTaskCell, including when hovering, editing, showing a search excerpt or navigating with the keyboard. A row owns its AppKit drawing, hit testing, accessibility actions and inline field. Section headers, habits, the footer, the floating selection bar and separate editor popovers still use their existing UI. There is no runtime renderer switch.

[Scroll launches](task-direct-frames.csv) · [Checkbox launches](task-direct-selection.csv) · [Historical hosted study](TASK_NATIVE_ROWS.md)

## What changed

The table gets the current selection and mode explicitly. On macOS Tasks they use Observation instead of publishing every checkbox change to all library observers. Other products keep the original published properties. Selection mode still affects every visible row's controls. Membership changes update the affected cells without rebuilding their chip layout. The selection bar reads a snapshot of selected IDs before filtering. The direct renderer draws cached CGImages and limits the chip cache to 128 entries and 2 MiB of bitmap data per table. That budget excludes visible controls, symbol caches, transient drawing buffers and AppKit backing stores. Each cell paints into a backing-scale bitmap sized to its bounds. Passive rows keep their titles and update separate checkbox and property layers when entering selection mode. Cells clear their contents and remove control layers on detachment.

## Memory investigation

The earlier direct drawing prototype reached 183.5 MiB process footprint during scrolling and 160.55 MiB during selection. Samples showed Core Animation accelerated drawing activity during a spike. Enabling a layer alone still produced an 80 MiB graphics reading. Explicit cell-sized bitmaps changed the rendering path, and the new tests below check whether that spike recurs. These samples cannot identify a specific GPU allocation or rule out spikes between samples.

## Method

All pairs read **hosted native → direct AppKit**. The control is the last frozen hosted native build, including its existing switch to live controls during interaction. The candidate has no hosted task path. The comparison includes the change to selection observation. The candidate also includes the newer sidebar. The results measure the combined changes.

Each arm uses a Swift release-optimized module with whole-module optimization, release libraries and a separate optimized UI test runner. Unrelated Board sources were held at the control revision during concurrent Board work. The test launches the real Tasks root in a 1120 × 730 AppKit window. Both arms use fresh copies of one temporary library with 250 tasks including 200 children, 50 blocked tasks, 250 identifiers and all 14 properties enabled. Both sidebars means navigation and inspector. Selection trials click the first checkbox and verify the selected task before the wheel sweep.

Fast and steady runs cover 3,000 points in 0.5 and 2 seconds per leg, respectively. Four-second sweeps deliver pixel wheel events to the live scroll view with 60 or 120 Hz requested from the same display. ScreenCaptureKit complete-frame display timestamps and changed pixel hashes estimate window FPS. Moving/s counts offset changes. Neither measurement establishes physical panel FPS or real trackpad momentum. CPU uses 100% per core. Peak is sampled process footprint in MiB during scrolling. The graphics ledger does not cover all graphics resources. System load and concurrent builds varied. Each case has one accepted launch per arm. Hosted went first for unselected scrolling and selection entry/exit. Direct went first for selected scrolling and second-task toggles. These are individual runs, so small differences may be noise.

## Results and limits

Across 16 pairs, direct cells used less CPU and less peak footprint in every scroll trial. Median CPU fell from 62.0% to 28.7% and median peak from 103.9 to 82.6 MiB. Worst direct peak was 95.2 MiB. Both arms reported at most 0.02 MiB on the sampled graphics ledger during mount, scrolling and checkbox clicks. Median mount fell from 345 to 326 ms, with four slower direct mounts.

Median changed-window FPS at 60 Hz went from 52.3 to 54.4 and at 120 Hz from 65.6 to 75.3. Direct improved 12 of 16 pairs. The largest loss was steady unselected scrolling with neither sidebar at 120 Hz (88.8 to 72.3). The hosted value there came from a later retry. Across four-second trials, gaps over 33.34 ms fell from 17 to 2 for scroll callbacks and from 130 to 90 for changed window frames. Capture can miss changes. These measurements do not demonstrate sustained 60 or 120 FPS.

An outlier in fast 120 Hz scrolling with both sidebars and no selection showed a 1,717 ms hosted capture gap. A separate reverse-order repeat measured 92.1 → 105.8 window FPS, 66.3% → 39.5% CPU and 103.6 → 90.6 MiB. The tables retain the first pair.

## Verification and retries

The runner verified both selection layouts, passive clicks, keyboard navigation, dense properties, cell actions, row targets, popovers, context menu target and dismissal, table behavior, scrolling with selection, folding, completion and list edges. The simpler fixture measured folding at 9.08 ms median over eight actions and completion at 35.21 ms once. One direct steady launch stopped after the inspector check and one simple completion launch stopped before confirmation. Both passed on retry. The cause remains unresolved.

Three hosted steady attempts retained the model at the one-second check (twice unselected at 120 Hz and once selected at 60 Hz, both without sidebars). One also retained the host. Successful retries supply those table entries. All accepted captures released the host and model but still held a hidden, detached window at one second. Uncaptured selection launches released all three. This is a short lifetime check, not a long-term leak test.

The optimized test executable used a frozen Tasks snapshot. Concurrent changes subsequently extracted the bitmap painter into TaskBacking.swift and simplified detach cleanup. The measurements predate that extraction. Production and workflow type checks passed separately.

## Checkbox latency

Eight clicks per series with task identity checked after every click. Enter / exit alternates between no selection and one selected task. Toggle second task keeps the first selected. The timer covers dispatch, synchronous layout, display and transaction flush. CPU includes settling. With eight observations p95 is the maximum.

| Sidebars | Action | Median ms | p95 ms | CPU ms/action | Peak MiB |
| --- | --- | ---: | ---: | ---: | ---: |
| Neither | Enter / exit | 73.43 → 17.18 | 81.78 → 28.51 | 98.92 → 36.64 | 99.77 → 68.56 |
| Neither | Toggle second task | 20.41 → 9.62 | 29.92 → 15.69 | 45.16 → 21.91 | 70.30 → 69.56 |
| Both | Enter / exit | 54.46 → 29.66 | 72.55 → 49.12 | 76.26 → 58.14 | 100.83 → 84.00 |
| Both | Toggle second task | 46.98 → 31.69 | 55.73 → 38.62 | 60.85 → 47.74 | 88.28 → 84.81 |

## Fast scrolling

| Hz | Sidebars | Selection | Window FPS | Moving/s | Window p95 ms | CPU % | Peak MiB |
| ---: | --- | --- | ---: | ---: | ---: | ---: | ---: |
| 120 | Neither | No | 69.2 → 78.3 | 113.8 → 119.8 | 17.9 → 17.4 | 80.9 → 49.5 | 113.4 → 80.7 |
| 120 | Neither | Yes | 65.8 → 65.6 | 110.8 → 119.8 | 18.1 → 17.7 | 94.7 → 54.6 | 117.9 → 82.6 |
| 120 | Both | No | 37.5 → 98.3 | 107.5 → 119.5 | 23.2 → 16.9 | 86.4 → 44.8 | 113.4 → 89.2 |
| 120 | Both | Yes | 59.4 → 83.4 | 111.8 → 119.5 | 33.2 → 17.6 | 80.9 → 47.9 | 122.6 → 95.2 |
| 60 | Neither | No | 47.8 → 55.6 | 58.2 → 59.6 | 34.2 → 32.7 | 57.9 → 33.9 | 108.8 → 80.2 |
| 60 | Neither | Yes | 55.8 → 59.8 | 56.3 → 59.8 | 25.3 → 25.1 | 54.3 → 30.3 | 109.6 → 79.2 |
| 60 | Both | No | 53.5 → 52.5 | 59.7 → 59.7 | 33.3 → 33.9 | 56.3 → 43.3 | 104.4 → 88.0 |
| 60 | Both | Yes | 52.4 → 53.2 | 55.6 → 59.7 | 33.3 → 33.5 | 75.6 → 36.1 | 110.4 → 91.4 |

## Steady scrolling

| Hz | Sidebars | Selection | Window FPS | Moving/s | Window p95 ms | CPU % | Peak MiB |
| ---: | --- | --- | ---: | ---: | ---: | ---: | ---: |
| 120 | Neither | No | 88.8 → 72.3 | 119.7 → 119.8 | 18.2 → 20.6 | 44.3 → 26.1 | 96.7 → 73.1 |
| 120 | Neither | Yes | 65.3 → 92.1 | 117.6 → 119.8 | 18.8 → 17.1 | 75.7 → 23.6 | 103.3 → 78.0 |
| 120 | Both | No | 63.2 → 66.8 | 114.3 → 118.7 | 27.7 → 22.4 | 73.6 → 27.0 | 97.3 → 84.6 |
| 120 | Both | Yes | 66.2 → 72.3 | 118.3 → 119.8 | 18.5 → 18.5 | 66.0 → 23.6 | 99.8 → 91.7 |
| 60 | Neither | No | 58.0 → 57.0 | 59.8 → 59.8 | 21.3 → 26.1 | 48.6 → 21.8 | 84.3 → 71.5 |
| 60 | Neither | Yes | 52.2 → 59.5 | 57.7 → 59.8 | 33.9 → 23.7 | 53.1 → 19.7 | 98.0 → 75.1 |
| 60 | Both | No | 46.6 → 48.9 | 59.8 → 58.6 | 35.0 → 34.8 | 53.6 → 25.3 | 92.0 → 82.7 |
| 60 | Both | Yes | 50.3 → 51.0 | 59.8 → 59.8 | 34.1 → 36.0 | 54.8 → 25.8 | 98.4 → 86.9 |

## Reproduce the current direct-only benchmark

```sh
HARU_EVENTS=frames HARU_DENSE_MATRIX=1 HARU_DISPLAY=1 zsh scripts/bench-views.sh Tasks
```

The historical arm requires an earlier build. The current benchmark checks direct cell types and rejects hosted controls inside visible task cells.

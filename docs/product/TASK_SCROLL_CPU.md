# Tasks · CPU cost of populated lists

[Selection and row layout follow-up](TASK_SELECTION_FRAMES.md) · [All 56 scroll runs](task-scroll-cpu.csv) · [Earlier property layout study](TASK_PROPERTY_SCROLL.md)

**Sustained 60 and 120 FPS remain unverified.** With capture disabled, all four steady 120 Hz sweeps moved 119.8 times per second at 48–55% CPU. Their callback p95 ranged from 9.35 to 10.47 ms, over the 8.33 ms deadline. Fast motion still consumed 93–99% CPU and dropped to 87.7–109.4 offset changes per second.

With capture enabled, the integrated fast sweeps had 18 gaps above 33.34 ms. Steady sweeps had 101, including 39 in the 60 Hz List with both sidebars. That run saw 59.7 offset changes per second, a callback p95 of 16.67 ms and only 45.75 observed window changes per second. The disagreement between view offsets and window frames needs further investigation. The capture rate alone cannot identify where a frame went missing.

## Where the CPU goes

The main thread spent much of the fast sweep laying out SwiftUI content inside recycled AppKit rows. One branch under `NSWindow._layoutViewTree` accounted for 898 of 1,065 main-thread samples on the prior integrated build. Of these, 593 included `NSHostingView.layout()` on one path. A shorter profile with the optimization still showed 220 of 373 main-thread samples on one hosting layout path, including SwiftUI graph updates. These are inclusive stack counts from separate diagnostic samples. Sampling perturbs the run and the counts cannot measure the change in CPU time.

At 6,000 points per second, the list crosses about 176 rows per second. One core has roughly 5.7 ms per row crossing for all work, including drawing and event handling. The 120 Hz frame interval is 8.33 ms. Apple recommends aiming for [under 5 ms of main-thread work per frame](https://developer.apple.com/documentation/xcode/improving-app-responsiveness) and [reducing repeated view updates](https://developer.apple.com/documentation/xcode/understanding-and-improving-swiftui-performance).

## Change and controls

The native table already tracks row hover. Task property controls now attach native tooltip regions only when the pointer enters their row. The buttons, labels, menus, accessibility and actions remain mounted. Non-task hosts keep their normal tracking. A late region can use the most recent pointer event after layout. A click or scroll cancels pending entry.

On identical source snapshots the initial experiment (`lazy9`) improved observed FPS and reduced peak footprint in all eight fast comparisons with the control (`ref9`). The number of gaps over 33.34 ms fell from 167 to 62. The integrated build (`merged9`) reuses the shared deferred hover entry mechanism and includes other concurrent workspace changes. Machine load varied and each cell is a single fresh launch. Compare the paired runs for direction and avoid attributing all differences across builds to the patch.

| Rate | Sidebars | View | Observed FPS | Window p95 ms | Gaps >33 ms | Moving/s | CPU % | Peak MiB |
| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 120 Hz | Neither | List | 32.0 → 59.5 | 50.6 → 32.8 | 48 → 10 | 33.0 → 67.2 | 101.7 → 100.9 | 92.8 → 88.5 |
| 120 Hz | Neither | Selection | 42.1 → 58.9 | 35.2 → 33.1 | 25 → 11 | 43.6 → 68.3 | 101.4 → 101.5 | 95.6 → 89.6 |
| 120 Hz | Both | List | 59.9 → 80.0 | 25.9 → 21.7 | 4 → 1 | 63.7 → 97.5 | 101.4 → 99.7 | 95.9 → 94.1 |
| 120 Hz | Both | Selection | 55.0 → 93.1 | 32.3 → 17.8 | 8 → 1 | 59.5 → 112.5 | 101.2 → 97.8 | 100.6 → 98.3 |
| 60 Hz | Neither | List | 36.2 → 46.2 | 43.2 → 40.8 | 31 → 29 | 36.7 → 45.0 | 99.7 → 96.7 | 92.8 → 88.7 |
| 60 Hz | Neither | Selection | 37.2 → 57.2 | 49.5 → 24.8 | 26 → 4 | 39.0 → 58.5 | 99.5 → 77.4 | 97.1 → 91.0 |
| 60 Hz | Both | List | 51.5 → 57.2 | 33.5 → 25.6 | 13 → 4 | 54.0 → 59.2 | 97.9 → 81.5 | 97.4 → 95.3 |
| 60 Hz | Both | Selection | 53.0 → 58.2 | 33.4 → 25.6 | 12 → 2 | 56.2 → 59.2 | 96.4 → 73.8 | 102.2 → 99.1 |

The `trim` experiment deferred more tooltip work. It slowed all four comparisons. The `width` experiment used a fixed-capacity width cache. About 93% of width plans were complete but the wide List dropped from 80.9 to 74.3 observed FPS. Neither experiment shipped. Repeated `lazy9` wide List measurements ranged from 36.6 to 80.9 FPS under changing load.

## Integrated fast sweeps

| Rate | Sidebars | View | Observed FPS | Window p95 ms | Gaps >33 ms | Moving/s | CPU % | Peak MiB |
| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 120 Hz | Neither | List | 67.7 | 24.8 | 1 | 76.9 | 101.2 | 86.6 |
| 120 Hz | Neither | Selection | 78.8 | 23.4 | 0 | 99.7 | 100.5 | 89.6 |
| 120 Hz | Both | List | 73.1 | 24.8 | 1 | 92.8 | 98.4 | 92.6 |
| 120 Hz | Both | Selection | 81.3 | 18.5 | 0 | 111.0 | 98.4 | 97.7 |
| 60 Hz | Neither | List | 60.5 | 26.5 | 7 | 56.0 | 92.1 | 88.7 |
| 60 Hz | Neither | Selection | 57.8 | 23.5 | 3 | 58.0 | 83.5 | 91.2 |
| 60 Hz | Both | List | 58.0 | 24.4 | 3 | 59.2 | 91.7 | 92.5 |
| 60 Hz | Both | Selection | 55.3 | 25.4 | 3 | 57.3 | 90.7 | 98.6 |

## Integrated steady sweeps

| Rate | Sidebars | View | Observed FPS | Window p95 ms | Gaps >33 ms | Moving/s | CPU % | Peak MiB |
| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 120 Hz | Neither | List | 65.1 | 25.4 | 2 | 118.5 | 74.0 | 85.0 |
| 120 Hz | Neither | Selection | 68.0 | 25.9 | 1 | 119.5 | 55.7 | 86.9 |
| 120 Hz | Both | List | 71.8 | 26.2 | 2 | 119.0 | 63.6 | 92.7 |
| 120 Hz | Both | Selection | 73.3 | 25.4 | 1 | 119.8 | 52.5 | 96.9 |
| 60 Hz | Neither | List | 57.2 | 33.6 | 21 | 59.7 | 53.3 | 84.5 |
| 60 Hz | Neither | Selection | 57.0 | 26.5 | 8 | 59.7 | 43.0 | 86.9 |
| 60 Hz | Both | List | 45.8 | 33.8 | 39 | 59.7 | 50.6 | 91.9 |
| 60 Hz | Both | Selection | 46.1 | 34.0 | 27 | 59.3 | 54.7 | 97.8 |

## Capture disabled

These runs separate scroll movement from the cost of capturing the window. The first table uses fast input and the second uses steady input.

| Rate | Sidebars | View | Observed FPS | Window p95 ms | Gaps >33 ms | Moving/s | CPU % | Peak MiB |
| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 120 Hz | Neither | List | – | – | – | 87.7 | 99.1 | 85.0 |
| 120 Hz | Neither | Selection | – | – | – | 107.4 | 95.5 | 88.6 |
| 120 Hz | Both | List | – | – | – | 107.5 | 94.9 | 89.7 |
| 120 Hz | Both | Selection | – | – | – | 109.4 | 92.7 | 96.4 |

| Rate | Sidebars | View | Observed FPS | Window p95 ms | Gaps >33 ms | Moving/s | CPU % | Peak MiB |
| --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 120 Hz | Neither | List | – | – | – | 119.8 | 55.3 | 84.0 |
| 120 Hz | Neither | Selection | – | – | – | 119.8 | 49.0 | 85.8 |
| 120 Hz | Both | List | – | – | – | 119.8 | 48.3 | 90.2 |
| 120 Hz | Both | Selection | – | – | – | 119.8 | 50.1 | 95.4 |

## Functional checks and memory

The control and integrated builds matched all 35 property-strip fingerprints across scroll, return, resize and restore. Both edited the intended recycled task from High to Medium. Counting native tooltip regions in the table gave 96 at rest in the control, 7 with the isolated change and 2 in the integrated build, which also includes concurrent property-level hover deferral. Moving between rows in the integrated fixture transferred four regions from the previous row to the new row.

Eight checkbox toggles per configuration verified the selected ID and deselection after each click. The synchronous click through layout and transaction flush still exceeds a frame. These are separate launches from the scroll CSV.

| Sidebars | Control median ms | Integrated median ms | Control p95 ms | Integrated p95 ms |
| --- | ---: | ---: | ---: | ---: |
| Neither | 57.05 | 34.88 | 77.93 | 52.24 |
| Both | 53.45 | 49.11 | 70.18 | 64.14 |

The optimized hover test passed on fixed and variable height tables from 100 to 100,000 rows. It checks one-move entry after attachment and cancellation by click and scroll. The integrated native runner passed menu dismissal, edge navigation, row hit targets and selection scrolling with 144 points below the final row. On the simple fixture eight folds took 12.70 ms median and 32.73 ms p95. First completion took 31.76 ms. These are synchronous event-through-flush timings.

The sampled graphics ledger peaked at 0.02 MiB during integrated sweeps, folding and completion. Sampling cannot exclude shorter spikes or measure all GPU allocations. The model and root host released in every run. With capture active the closed window shell persisted at the one-second check with no content view. All eight capture-off sweeps released the window too.

## Measurement

The optimized native macOS Tasks benchmark uses Swift `-O` with whole-module optimization, a Release core and temporary libraries. Each launch seeds 250 fully populated tasks with 14 properties, 250 references, 200 children, 50 blocked tasks and 12 nested projects. The 1,120 × 730 window has both navigation and inspector visible or both hidden. Selection clicks the first task's checkbox and checks its ID before scrolling. The measured interval covers scrolling with the selection bar active. It excludes the initial click.

Four-second sweeps send pixel wheel events to the live scroll view at the requested display-link cadence. Fast input traverses 3,000 points in half a second and steady input takes two seconds. Moving/s counts changed offsets. CPU is process CPU with 100% equal to one core. Peak is sampled process footprint during the sweep. CSV memory fields are MiB and timings are ms. Sidebars 1 means both open.

Observed FPS uses ScreenCaptureKit complete window frames with changed pixels in the sampled strip and display timestamps. Capture can miss changes or add overhead. These measurements cannot prove physical panel delivery. The CSV includes gaps above 1.5 frame periods (`window_late`) and 33.34 ms (`window_stalls`). Zero long gaps still permits missed deadlines. The test display supported up to 120 Hz. The automation does not measure physical trackpad gestures.

## Reproduce

```sh
HARU_EVENTS=frames HARU_DENSE_MATRIX=1 HARU_DISPLAY=1 zsh scripts/bench-views.sh
```

Set `HARU_DISPLAY=0` to measure scroll offsets without capture. The matrix runs all 16 combinations in separate fixture directories using one optimized binary.

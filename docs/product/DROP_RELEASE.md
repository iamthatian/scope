# Drag release performance

## Loaded cross-view drops and system touch-up

### macOS

The earlier drops occasionally missed a frame during compilation. Matrix and Calendar were both subscribed to every drag proposal. A target change in Matrix could therefore rebuild the calendar that supplied the item. Each quadrant now updates its own hover projection. Calendar observes only the proposals and dragged task IDs it needs for an hourly preview. Board skips the insertion animation when a card crosses its own slot.

[Loaded gesture samples](drop-loaded.csv) show native Quartz input, ScreenCaptureKit destination timings and the interval between the last pre-release and first post-release capture. A negative signed time means the destination already matched its saved appearance before mouse-up. The sampling interval can exceed one frame. These are observations of a region, not measurements of every pixel or proof that the compositor never missed a refresh.

The paired runs used 250 dated tasks, 11 moves, a requested 16 ms final hold and six repetitions per route. The first workload ran ten bounded CPU workers on a 15-logical-CPU Mac. The second started an optimized ten-job Swift build alongside each suite. Compilation finished before the end of each suite, so the CPU load varied. The snapshots included other ongoing changes.

**Both versions passed 48/48** at 120 Hz in the paired runs. The table shows median milliseconds that the destination was stable *before* mouse-up. Higher values mean it appeared earlier. The older outliers did not reproduce, so these measurements cannot establish that the changes eliminated their cause. In particular, the list-to-calendar preview appeared later in both retests.

| Route | CPU before | CPU after | Build before | Build after |
| --- | ---: | ---: | ---: | ---: |
| Board to Matrix | 86.24 | 104.54 | 90.99 | 102.73 |
| Calendar to Matrix | 36.10 | 45.86 | 33.48 | 44.11 |
| List to Matrix | 87.01 | 96.16 | 100.27 | 99.03 |
| List to Calendar | 44.50 | 33.38 | 48.92 | 35.38 |

After the Board source gap change, a further 36-move run with ten CPU workers passed 24/24 cross-view and 18/18 same-view Board, Matrix and Calendar drops. The narrowest observed cross-view margin was 20.65 ms on list-to-calendar. A separate 11-move list-to-calendar repeat alongside the Simulator tests passed 12/12 with at least 21.31 ms to spare. That makes 84/84 updated cross-view drops and 18/18 same-view checks across the runs. One earlier setup attempt stopped at the obscured-window guard and produced no gesture.

### iOS Simulator

[Per-gesture lift measurements](drop-lift.csv) replace the Board and Matrix callback comparison below. UIKit cancels the source touch during transfer to the system drag service. The simulator records a separate “Observed touch up” event in the DragUI log. The harness matches exactly one record from the fixture process in its gesture window. It converts the continuous clock timestamp to display-link uptime using the measured offset and rejects a clock change greater than 0.5 ms. Notes and Timeline use the direct UITouch end timestamp. The gate fails closed on missing or ambiguous records, a bad commit or an unchanged destination. The session callback is diagnostic only.

These measurements begin when the simulator's drag service observes the lift. Logging and event delivery may lag the underlying input. The log format is specific to the tested iOS 27.3 runtime and could change. A 60 Hz display link samples a UIKit hierarchy image. Neither physical finger contact nor hardware display latency was measured.

The two reference gestures per route used the new clock on the earlier fixture. The app callbacks on those Board and Matrix gestures followed system touch-up by 13.36–25.47 ms. The table uses three additional gestures per route on the updated build. Negative numbers mean the destination was stable before lift. All runs used a requested 16 ms final hold and verified the saved change.

| Route | Under 16.67 ms | Latest stable position relative to lift (ms) | App callback after lift (ms) |
| --- | ---: | ---: | ---: |
| Notes canvas | 3/3 | -3.21 | — |
| Timeline | 3/3 | -92.45 | — |
| Board | 3/3 | -240.02 | 18.41–29.20 |
| Matrix | 3/3 | -271.71 | 14.10–26.16 |

### Repeat

Use an idle desktop for the opt-in mouse test. The command moves the system pointer. Choose fewer workers than logical CPUs. Each worker stops when the fixture exits or after 120 seconds. Use the other route names in the table with lowercase letters and a hyphen, such as calendar-matrix. Use 36 steps for the higher-cadence run.

```sh
HARU_NATIVE_MOUSE=1 HARU_EVENTS=native-drops HARU_DROP_WORKERS=10 HARU_DROP_HOLD_MS=16 HARU_DROP_STEPS=11 HARU_SURFACE=board-matrix HARU_REQUIRE_FRAME=1 ./scripts/bench-views.sh Tasks
HARU_DROP_SAMPLES=3 HARU_REQUIRE_FRAME=1 ./scripts/bench-touch.sh
python3 -B tests/ux/test_touch_latency.py
```

## Earlier cross-view mouse drags and touch gestures

[Raw gesture timings](drop-gestures.csv) cover additional native mouse routes, Notes retests and iOS Simulator gestures. Times measure the destination region. When that region already matches the eventual result, elapsed time is zero. The CSV preserves signed offsets. These timings exclude the system drag image, storage completion and other parts of the window.

### macOS at 120 Hz

The harness mounted two real views side by side with one shared task library for transfers. It posted Quartz input, captured the fixture with ScreenCaptureKit, checked the change and undid it before the next gesture. It used 250 dated tasks or a single free canvas card. The list-to-calendar fixture was 1,300 pt wide. Other fixtures were 1,120 pt wide. The requested pause at the final point was 16 ms. The frame budget was 8.33 ms.

| Route | Earlier worst (ms) | Retest worst (ms) | Under budget |
| --- | ---: | ---: | ---: |
| Notes canvas | 12.63 | 4.57 | 12/12 |
| Board to Backlog | 100.14 | 0 | 6/6 |
| List to Calendar, 11 moves | 44.84 | 76.15 | 23/24 |
| List to Calendar, 36 moves | 0 | 0 | 6/6 |
| List to Matrix | 0 | 0 | 6/6 |
| Board to Matrix | 0 | 0 | 6/6 |
| Calendar to Matrix | 0 | 0 | 6/6 |

The table shows the six-drop repeat of each Matrix route and the stage change after compilation finished. It combines all short-path list-to-calendar runs with the final hit areas. The longer path uses more pointer updates over a similar duration. The same-view board, calendar and Matrix regression checks each passed 6/6.

Free Notes cards now keep their own transform through the write and account for any difference between the saved position and the cached scene. Group moves, connected cards, ink and the minimap still use graph motion. An intermediate build missed once in 12 at 10.04 ms during compilation and then passed 12/12. The last version also removes the group lookup from each free-card motion sample. The earlier Notes measurements are in [the original run](drop-native.csv).

The board preview initially showed the new card with the old status chip until the stored plan refreshed. The preview now resolves the destination stage within the task's project. The test moves one item between open stages. Other groupings, terminal stages and multi-item drops have different semantics. The three Matrix transfers already met the target in the two-drop pilots. One concurrent build run subsequently missed on Board to Matrix (1/6, 76.51 ms) and Calendar to Matrix (2/6, worst 90.68 ms). The timing alone cannot establish how much of that delay was CPU contention.

The default path posts 11 moves at 52 ms intervals. A list-to-calendar move just before the last one landed in a six-point gap between dates. The original three drops took 13.84–44.84 ms. Localizing hover to each day helped, but one sample still took 87.25 ms. Preloading rows also missed four times in six and was removed. The final week grid splits the gap equally between adjacent hit areas without changing visible spacing. The destination appeared 17.66–40.19 ms before release on the first six drops after that change. The next six included a 76.15 ms miss during the simulator suite. All 12 subsequent standalone drops passed the exact-date check and settled before mouse-up. A second path with 36 moves at 15 ms intervals passed before and after. Both paths retain the same endpoints and final hold.

### iPhone 17 Simulator at 60 Hz

XCUITest presses for 550 ms, drags at slow velocity and requests a 16 ms hold at the destination. The fixture hosts the actual SwiftUI surfaces with synthetic data. A display link samples a UIKit hierarchy image of the destination at scale 1 and timestamps it with the display link's frame timestamp. The runner checks the resulting record or order and verifies a visual change. The sample can miss intermediate frames or add work on the main thread. These simulator estimates need validation on a physical display.

For Notes and Timeline, the reference is the final UITouch timestamp. The last move and lift can arrive together. Notes filters sub-point jitter during finger movement and saves the exact final translation. Timeline keeps the date callout farther from the finger and moving row. UIKit cancels application touches when the system takes over Board and Matrix drags. Their reference is the app's drag coordinator clearing its task IDs. The CSV leaves their frame verdict blank because the callback can occur after finger-up.

| Clean simulator run | Reference | Saved and visibly changed | Worst elapsed (ms) |
| --- | --- | ---: | ---: |
| Notes canvas | Finger lift | 3/3 | 0 |
| Timeline | Finger lift | 3/3 | 0 |
| Board | App session end | 3/3 | 19.02 |
| Matrix | App session end | 3/3 | 0 |

All six gestures with a touch-end timestamp settled before lift in the clean run. One board drop continued changing beyond a 16.67 ms frame even when timed from the later session callback. Neither system-managed route has a verified finger-lift budget. The fixtures use one note card, two board tasks and one task each for Matrix and Timeline. No physical iPhone or iPad was measured.

The original two Notes drops took 26.30 and 26.84 ms. The first local handoff still had a 66.45 ms miss. The initial Timeline measurements were 37.65 and 38.89 ms. A preliminary board and Matrix test lost the touch at UIKit takeover and checked the model too early. Those invalid measurements are excluded. The updated fixture waits for the system drop to finish and only reports session timing when it observes the coordinator transition. The first system-drag checks requested a 350 ms final hold. Both subsequent repetitions used 16 ms on every route.

### Reproduction

Set `HARU_REQUIRE_FRAME=1` to fail on measured release misses. The previous iOS gate covered only Notes and Timeline. The current gate covers all four routes. Use the macOS command below with `HARU_SURFACE` set to list-calendar, list-matrix, board-matrix, calendar-matrix, board-column or canvas as appropriate. Omit HARU_SURFACE to run every fixture. The iOS script requires an Apple Silicon Mac, Xcode, the iPhone 17 simulator profile and the Rust aarch64-apple-ios-sim target. It creates and removes its own simulator.

```sh
HARU_NATIVE_MOUSE=1 HARU_EVENTS=native-drops HARU_DROP_HOLD_MS=16 HARU_SURFACE=list-calendar ./scripts/bench-views.sh Tasks
HARU_NATIVE_MOUSE=1 HARU_EVENTS=native-drops HARU_DROP_HOLD_MS=16 HARU_DROP_STEPS=36 HARU_SURFACE=list-calendar ./scripts/bench-views.sh Tasks
HARU_DROP_SAMPLES=3 ./scripts/bench-touch.sh
```

## Earlier native mouse drags on macOS

The target is **less than 8.33 ms** from posting mouse-up to a stable destination on a display reporting 120 Hz. The table uses milliseconds. A zero means the destination already matched the saved placement before release and stayed there through the remaining samples. It says nothing about how long persistence took.

| Surface | Before median | After median | After worst | Under 8.33 ms |
| --- | ---: | ---: | ---: | ---: |
| List, 250 tasks | 90.83 | 0.00 | 0.00 | 6/6 |
| List, 1,000 tasks | 92.54 | 0.00 | 0.00 | 6/6 |
| Board | 248.08 | 0.00 | 0.00 | 6/6 |
| Matrix | 287.77 | 0.00 | 0.00 | 6/6 |
| Calendar week | 44.39 | 0.00 | 0.00 | 6/6 |
| Timeline | 69.22 | 0.00 | 0.00 | 6/6 |
| Notes canvas | 2.06 | 1.63 | 12.63 | 11/12 |

[Per-drop samples](drop-native.csv) include the signed time of the first stable frame relative to mouse-up. Negative values mean the target was already in place. Each task case uses three baseline drops on the previous optimized build and six drops on the new build. The earlier scope used simulated destination callbacks and model submissions. Those numbers below are historical and use a different starting point.

**47 of 48 updated drops met the target.** All 36 task destinations were already settled by mouse-up. One of 12 Notes drops took 12.63 ms. Notes improved slightly at the median, but its worst observed time increased. There is no evidence of a consistent improvement in the tail for Notes.

### What was exercised

The runner posts Quartz mouse-down, 11 drag events and mouse-up through the system event stream. It uses an independent sender so AppKit can enter its native tracking loop. The path advances every 52 ms with a requested 16 ms pause at the last point. Each fixture uses a 1,120 × 730 pt window, synthetic data and undo between gestures. The runner checks the resulting records, including order for list and board. ScreenCaptureKit captures only the fixture window. It compares a region of the destination against its final appearance over the next 750 ms, counting intermediate reversions as unsettled.

- **List** moves row two ahead of row one in All. Equal-height, visible sibling rows rotate their content under stable drop targets. An earlier nesting gap no longer animates past release.
- **Board** reorders the second card before the first within a column. The preview rotates cards using the same ordering as the commit.
- **Matrix** moves a task from Reconsider to Do first. The preview retains its projected deadline across mouse-up.
- **Calendar** moves a task between days in the week grid. The local drag supplies its task immediately and the destination holds it until reconciliation.
- **Timeline** shifts a bar three days later. The bar moves with the gesture. Packing preserves lane order when a change of date changes sort order.
- **Notes** moves one canvas card 90 pt by its handle. The first nine runs kept the pending position while saving, but one missed the budget at 10.44 ms. The updated board limits gesture updates to the individual tile for a free card. The rerun uses 12 drops. Connected cards, selections, ink and minimap mode retain the graph-wide projection.

During harness development, some attempts lost the pointer or produced no revision. They failed the run and were repeated. They are excluded from the paired timings. Other than the larger list, task fixtures have 250 tasks. Measurements cover these specific routes and destination regions. They exclude hardware input latency, the separate system drag image, and any change elsewhere in the window. They cannot guarantee a single frame when a pointer crosses a target at the instant of release. Nested and multi-item moves, sidebar transfers, external providers and live EventKit writes remain outside this benchmark. Other in-progress UI changes were present between the optimized snapshots. These are end-to-end comparisons, with a small sample size.

### Run the native benchmark

Use an idle macOS 14.4+ desktop with Accessibility permission for the runner. The opt-in test moves the system pointer and restores it after each drag. It checks the fixture at both endpoints and stops on an obscured window or a failed drop. Use the standard desktop layout and English labels. The fixtures assume the default scale and the visible control positions of this build.

```sh
HARU_NATIVE_MOUSE=1 HARU_EVENTS=native-drops HARU_DROP_HOLD_MS=16 ./scripts/bench-views.sh Tasks Notes
HARU_NATIVE_MOUSE=1 HARU_EVENTS=native-drops HARU_DROP_HOLD_MS=16 HARU_SURFACE=list HARU_BENCH_COUNT=1000 ./scripts/bench-views.sh Tasks
```

Set `HARU_REQUIRE_FRAME=1` for a failing exit status on any missed frame. The default final hold is 430 ms for comparison with steady hover. Change `HARU_DROP_SAMPLES` to adjust the six repetitions. The standard build uses whole-module optimization. The measured snapshots used optimized batch builds.

## Earlier task list callback benchmark

Time from starting drop preparation to the first captured frame matching the final row titles, in milliseconds. Each cell summarizes 24 drops across two runs. Percentiles use nearest rank.

| Tasks | Median before | Median after | p95 before | p95 after | Worst after |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 250 | 136.84 | 22.92 | 168.79 | 34.27 | 34.62 |
| 1,000 | 171.97 | 26.91 | 320.57 | 36.40 | 39.52 |

The old destination already returned quickly. At 1,000 tasks its median return time was 0.71 ms, yet the new order took 172 ms to appear. The provider callback could still perform synchronous storage, ranking and table rebuilding before the next frame. Measuring the callback alone would miss the delay.

Local payloads now bypass provider decoding. Ordinary sibling drops project the new order immediately. AppKit moves the row and removes the insertion gap together. Storage assigns ranks within a local window, commits through a serialized writer and reconciles changes with the current library version. All and Inbox share a list rank independent of Today and project order. A failed write clears the preview and reloads. A library accepts one pending drop at a time.

All 48 updated drops reused the row host, compared with zero before. All ended with zero residual gap. The first changed sample matched the settled titles on both builds. The improvement was in how soon that sample arrived. The result still exceeds a single 60 Hz refresh in many cases.

### Measurement

An optimized macOS build mounted Today in a 1,120 × 730 window with disposable dated tasks. After a 350 ms hover the harness sent simulated dragging information through the registered destination, alternating the second or ninth row before the first. The updated fixture supplied the local payload directly. ScreenCaptureKit sampled the benchmark window and compared the first two rows' title regions with the settled sample. The harness also checked persisted order and undo. The repeat reversed the order of fixture sizes. See [window samples](drop-window.csv).

These times exclude physical mouse-up delivery. Capture cadence limits precision. The baseline needed a test-only Objective-C tracking selector bridge to keep the original window from crashing. It kept the original drop path. The optimized snapshots also include concurrent hover and layout edits, so the comparison measures the combined change. It does not isolate each optimization.

## Earlier model benchmarks

Median main-thread submission and elapsed time to observing a revision in milliseconds, eight samples per surface per build. Task fixtures contained 250 tasks and the Notes canvas contained 300 cards. See [commit samples](drop-commits.csv).

| Surface | Submit before | Submit after | Revision before | Revision after |
| --- | ---: | ---: | ---: | ---: |
| Task board | 45.306 | 0.167 | 45.316 | 4.555 |
| Matrix | 4.830 | 0.151 | 4.837 | 4.326 |
| Calendar task scheduling | 4.772 | 0.150 | 4.780 | 4.473 |
| Timeline | 3.837 | 0.015 | 3.848 | 3.851 |
| Notes canvas | 3.498 | 0.024 | 3.507 | 5.823 |

The canvas releases the main thread sooner while the revision takes about 2.3 ms longer. These model tests do not measure visible frames, live EventKit, iOS touch input or compound operations such as reparenting. Some draft and compound operations still run synchronously.

## Repeat the earlier fixtures on macOS

Run each list size twice in an interactive session with window capture available. The standard script uses whole-module optimization. The recorded comparison used optimized batch builds so individual files could be relinked between runs. The storage example separately checks how many records a move touches.

```sh
HARU_EVENTS=drops HARU_DISPLAY=1 HARU_BENCH_COUNT=250 ./scripts/bench-views.sh Tasks
HARU_EVENTS=drops HARU_DISPLAY=1 HARU_BENCH_COUNT=1000 ./scripts/bench-views.sh Tasks
cargo run --locked --offline --release -p haru-storage --example drop_release
```

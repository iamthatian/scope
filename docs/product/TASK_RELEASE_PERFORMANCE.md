# Tasks on macOS · Release interaction benchmarks

[Latest release results for completion, mounting and folding](TASK_MOUNT_FOLD.md)

See the [follow-up release comparison](TASK_PERFORMANCE_FOLLOWUP.md) for updated folding, scrolling and Korean search measurements. The results below describe the earlier builds.

Run `HARU_EVENTS=suite scripts/bench-views.sh Tasks` in a logged-in macOS session. This builds once and creates a new temporary library for each workload. [Per-cycle measurements](task-release.csv) include footprint and CPU. The baseline is the working tree after the first diagnostic pass. Both versions use the same source snapshot outside the five changed Tasks files, with identical bindings and native archives.

## Release results

Values run from baseline to changed build. The first table uses the median of three per-run statistics, including the per-run p95. For single clicks, p95 equals the single observation in that run. Peak rise is the largest sampled increase from each action’s starting footprint. A zero rise can mean that the preceding picker already allocated more memory than the view required.

| Native input | Median ms | p95 ms | CPU ms per action | Peak rise MiB |
| --- | ---: | ---: | ---: | ---: |
| Toggle selection | 62.0 → 51.5 | 115.5 → 80.6 | 145.5 → 88.1 | 81.1 → 2.6 |
| Fold or expand 250 rows | 64.6 → 82.4 | 73.3 → 123.8 | 273.5 → 104.2 | 1.2 → 5.4 |
| List wheel after folding | 40.3 → 51.8 | 49.5 → 69.2 | 36.2 → 55.3 | 35.3 → 20.7 |
| List wheel on fresh open | 51.1 → 53.4 | 65.7 → 73.7 | 53.8 → 55.8 | 38.0 → 36.5 |
| Open Board | 430.8 → 337.6 | 430.8 → 337.6 | 720.0 → 362.5 | 5.1 → 4.0 |
| Board wheel | 32.8 → 33.3 | 55.0 → 54.5 | 41.3 → 32.0 | 7.9 → 1.4 |
| Empty Timeline, horizontal | 16.2 → 16.3 | 27.1 → 19.4 | 11.8 → 14.0 | 105.2 → 0.5 |
| Open populated Timeline | 440.1 → 293.3 | 440.1 → 293.3 | 441.1 → 319.9 | 74.7 → 0.0 |
| Populated Timeline, vertical | 83.3 → 59.5 | 94.5 → 66.6 | 77.0 → 56.8 | 3.8 → 2.7 |
| Open layout picker from dated List | 1212.3 → 825.2 | 1212.3 → 825.2 | 1216.8 → 837.3 | 100.1 → 105.0 |
| Return to dated List | 1612.7 → 1059.7 | 1612.7 → 1059.7 | 1581.8 → 1114.4 | 0.0 → 27.6 |

| After closing | Footprint MiB by cycle | Live heap MiB by cycle |
| --- | ---: | ---: |
| isolated base | 55.72 / 70.08 / 88.09 | 16.33 / 21.16 / 28.35 |
| isolated final | 50.72 / 69.14 / 68.25 | 11.76 / 11.91 / 11.92 |
| full base | 169.00 / 203.27 / 210.38 | 107.41 / 112.08 / 117.77 |
| full final | 165.47 / 151.41 / 188.97 | 104.06 / 104.48 / 104.62 |
| list base | 71.78 / 60.91 / 96.44 | 12.61 / 12.89 / 12.91 |
| list final | 67.36 / 51.34 / 82.78 | 11.46 / 11.73 / 11.75 |

The isolated Board’s live heap growth across three closes fell from **12.02 to 0.16 MiB**. The full replay fell from **10.36 to 0.56 MiB** of live heap growth. Footprint still varied by tens of MiB after close. In the final isolated run vmmap reported 28.3, 46.7 and 46.1 MiB of malloc fragmentation. The last two footprint samples were within 1 MiB of each other. Three cycles do not rule out longer-term leaks.

### Tradeoffs and remaining bottlenecks

- Removing the checkbox symbol transition and limiting fades to hover avoided the selection graphics spike. The batch bar now derives all its display state from one visible selection.
- For groups larger than 20 items the list skips the structural animation. CPU time including settling fell by 62%, but the first synchronous fold or expand update was slower. Its p95 is still above 120 ms.
- The list now shares property settings, starts with the usual row height and reuses ideal chip sizes during layout. Native list scrolling after a fold used less peak memory but took longer. A fresh-list comparison also showed no speedup. Programmatic scrolling on the full replay improved from 55.3 to 43.2 ms, which did not predict the native wheel results.
- The timeline axis uses paths and positioned labels. Horizontal scrolling almost eliminated the extra graphics allocation. Its CPU cost went up by about 2 ms per event. Returning to a property-heavy dated list still takes about a second. Opening the layout picker alone can add around 100 MiB before the layout changes.
- The populated monthly view was visually checked across a December–January boundary. Other zoom levels, drag gestures, physical input hardware and iOS were outside this pass.

## What ran

- Swift `-O`, whole-module optimization, release Rust, Apple silicon, macOS 27.2.1. The testable dylib exposes internal views to a separate optimized driver. This is an instrumented release build with `HARU_BENCH`, without the signed app bundle or cloud services.
- The list fixture contains 250 multilingual tasks grouped under one priority heading. Each cycle mounts the real SwiftUI root, clicks the first highlighted checkbox eight times, folds and expands the group four times, and dispatches 24 wheel events of 128 points each, 14 down and 10 up. The first highlight is fixture setup. The additional fresh-list check used three separate launches per build with only scrolling enabled. The runner checks selection IDs, folded state, layout and scroll direction.
- The dated fixture schedules 250 tasks for the same hour to force overlapping lanes. It opens Timeline through the layout picker, scrolls vertically and returns to List. The other layout run scrolls an empty timeline horizontally, returns to List, then opens and scrolls Board. The three-second pause after entering Timeline lets the picker's temporary graphics pool drain before measuring scroll.
- Mouse input uses AppKit event routing in the test process. Wheel events go directly to the appropriate NSScrollView. Hit points assume the standard 1120 × 730 window, English toolbar and visible sidebar. Keep the windows unobstructed and avoid modifier keys during a run. A missing popover or a no-op event fails the test.
- The isolated Board replay uses 32 programmatic scroll positions. The full replay repeats the earlier model-driven workload, including editing-related navigation, completion, Board, Matrix, Calendar, Timeline and sidebar changes. These controls are separate from the native event results. Each teardown drains events for one second and checks weak references.
- Timings run from dispatch through forced layout, display and Core Animation flush. CPU includes event processing during settling, 17 ms for scrolling and 300 ms for clicks. Neither metric measures physical display latency. Peaks are sampled during settling and can miss shorter allocations. GPU utilization was unavailable. Graphics memory uses the Mach graphics ledger including compressed pages. Footprint, malloc, graphics and compressed values overlap and must not be added together.
- Other builds ran on this Mac. The supplemental fresh-list check overlapped part of the final model replay. Both absolute timings and comparisons are sensitive to load. Each reported median is the median of three cycle medians. A layout switch has one sample per cycle.

## Where the memory went

The original 36 MiB increase was a process-footprint difference between two closed windows. The original two samples had no allocation history. Replays on the same fixture show three distinct effects.

1. **Board scrolling reproduces the growth.** In a separate optimized run, closing the Board workload three times left 74.94, 108.89 and 144.53 MiB. Live malloc bytes were 33.99, 58.98 and 83.48 MiB. The second-to-third increase of 35.64 MiB included 24.50 MiB of additional live allocations. The release full replay also reproduced a 34.27 MiB first-to-second increase, of which 4.67 MiB was additional live heap and the graphics ledger was flat at 2.72 MiB. In the instrumented Board control below, the first-to-third footprint increase was 32.37 MiB. Live malloc grew 12.02 MiB and vmmap's malloc fragmentation estimate grew 20.5 MiB. The split varies with timing and memory pressure. These are reproductions, not a byte-for-byte accounting of the original process.
2. **Selection and Timeline allocated temporary graphics storage.** A standalone Canvas took graphics from 0.02 to 84.11 MiB. A standalone static batch bar, material and shadow stayed at 0.02 MiB. The picker itself can still start a graphics pool before Timeline opens.
3. **First completion has a separate setup cost.** With no window mounted, six completion toggles took live heap from 2.75 to 87.61 MiB. Another 18 toggles took it to 87.71 MiB. In a separate stack-logged reproduction, nine large allocations totaling 83.45 MiB came through the Rust search tokenizer’s lazy Korean initializer, `haru_search::analyze::KO`. The bundled dictionary itself expands to 81.63 MiB. This pass leaves tokenization and search behavior unchanged.

Malloc stack logging on an isolated Board run showed two 8.07 MiB groups of Core Graphics glyph bitmap allocations under RenderBox image creation, plus smaller groups. The host and model released. The system leaks tool reported zero unreachable allocations, with restricted visibility for that process. Reachable graphics caches and allocator fragmentation can still grow.

Changing just the shadow did not stop growth. Plain text cards still reproduced it. Keeping the column controls and replacing the animated numeric count with plain monospaced digits reduced second-cycle live growth to 0.56 MiB in a standalone column experiment. Removing the count gave 0.53 MiB. Removing the header actions while retaining the animated count gave 13.89 MiB. The final macOS Board keeps the count and shadows only the card background.

## Reproducing individual runs

Use `HARU_EVENTS=1` with `scripts/bench-views.sh Tasks`. Select a subset with `HARU_PHASES='select fold scroll'`, `HARU_PHASES='timeline board'` or `HARU_PHASES=timeline HARU_DATED=1 HARU_IDLE=1`. To repeat the fresh-list check, use `HARU_PHASES=scroll HARU_CYCLES=1` in three separate launches. Use `HARU_REPLAY=1` for the full control and add `HARU_BOARD_ONLY=1` to isolate Board. `HARU_VM=1` and `HARU_HEAP=1` run vmmap and heap on closure. The optional `HARU_PRESSURE=1` requests allocator pressure relief only after a native-event cycle. These diagnostics perturb timings.

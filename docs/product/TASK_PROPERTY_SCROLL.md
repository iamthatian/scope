# Tasks · Scrolling with fully populated rows

[Per-launch data](task-property-scroll.csv) · [Earlier study](TASK_PRESENTATION.md) · [CPU and tooltip follow-up](TASK_SCROLL_CPU.md)

**The populated List still misses frame deadlines.** The direct layout improved observed window FPS in all six recorded fast comparisons, including selection and the wider list. The number of observed gaps over 33.34 ms fell from 240 to 152 across the six four-second sweeps. Peak footprint changed by −2.4 to +4.0 MiB. Fast scrolling still consumed about one CPU core.

## Integrated Release run

These unpaired measurements use the newer workspace snapshot with the direct layout, including the concurrent Board stage changes. This version also uses the compact creation date for width matching and falls back to normal layout when a referenced milestone no longer resolves.

| Profile | View | Window FPS | Window p95 ms | Gaps over 33 ms | Moving/s | CPU % | Peak MiB |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 60 Hz fast | List | 53.24 | 33.42 | 13 | 56.2 | 94.4 | 96.2 |
| 60 Hz fast | Selection | 56.75 | 25.33 | 5 | 58.0 | 90.3 | 100.95 |
| 120 Hz fast | List | 60.87 | 25.47 | 1 | 66.3 | 100.8 | 95.44 |
| 120 Hz fast | Selection | 62.86 | 24.99 | 2 | 70.6 | 100.0 | 100.42 |
| 120 Hz steady | List | 65.36 | 26.05 | 0 | 119.5 | 68.3 | 95.2 |
| 120 Hz steady | Selection | 61.62 | 26.21 | 0 | 119.3 | 68.3 | 99.39 |
| 120 Hz wide | List | 44.5 | 34.79 | 22 | 45.0 | 101.8 | 98.72 |
| 120 Hz wide | Selection | 57.22 | 26.63 | 5 | 59.2 | 101.5 | 103.74 |

At 120 Hz input the steady List and selection sweeps had zero observed gaps above 33.34 ms. Their callback p95 times of 13.20 and 12.38 ms still exceed the 8.33 ms budget. Fast scrolling with the inspector closed remained particularly expensive at 44.5 observed List FPS. The integrated measurements ran after the machine load dropped. Use the controlled comparison below to estimate the effect of the layout alone.

## Controlled layout comparison

Arrows show the original build (`base8`) followed by the direct layout (`line8`). Simple rows are a standalone sanity check. Window measurements are blank when capture is off. The highest requested input rate is 120 Hz. A high callback rate alone cannot establish smooth presentation.

| Profile | View | Observed FPS | Window p95 ms | Gaps over 33 ms | Moving/s | Callback p95 ms | CPU % | Peak MiB |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 120 Hz | List | 40.9 → 48.0 | 49.4 → 37.8 | 36 → 20 | 43.4 → 55.0 | 41.4 → 36.2 | 99.7 → 100.5 | 92.0 → 95.3 |
| 120 Hz | Selection | 44.9 → 50.2 | 35.3 → 33.9 | 34 → 18 | 48.4 → 58.2 | 31.6 → 25.1 | 101.2 → 100.3 | 101.4 → 99.1 |
| 60 Hz | List | 36.0 → 44.2 | 49.8 → 35.2 | 42 → 30 | 37.4 → 49.0 | 41.9 → 35.6 | 98.3 → 97.9 | 93.2 → 94.8 |
| 60 Hz | Selection | 46.7 → 52.2 | 33.8 → 33.2 | 17 → 9 | 48.0 → 54.9 | 31.1 → 25.9 | 99.1 → 95.4 | 102.1 → 102.2 |
| 120 Hz wide | List | 28.2 → 35.0 | 51.7 → 45.0 | 62 → 40 | 28.7 → 36.2 | 46.6 → 39.3 | 101.6 → 101.8 | 96.1 → 100.1 |
| 120 Hz wide | Selection | 31.9 → 38.5 | 49.5 → 42.3 | 49 → 35 | 32.9 → 40.0 | 42.4 → 38.3 | 101.9 → 102.3 | 104.2 → 106.5 |
| 120 Hz steady | List | 56.9 → 59.4 | 26.1 → 25.7 | 1 → 3 | 113.5 → 115.0 | 15.2 → 14.9 | 72.0 → 74.5 | 94.2 → 95.2 |
| 120 Hz steady | Selection | 60.9 → 60.6 | 25.3 → 26.0 | 2 → 1 | 118.5 → 118.5 | 13.2 → 13.7 | 73.2 → 75.3 | 100.0 → 99.8 |
| 120 Hz capture off | List | – → – | – → – | – → – | 51.3 → 61.0 | 25.6 → 25.4 | 98.9 → 99.6 | 92.7 → 93.2 |
| 120 Hz capture off | Selection | – → – | – → – | – → – | 46.2 → 68.6 | 29.1 → 20.1 | 101.1 → 99.2 | 100.3 → 99.7 |
| 120 Hz simple | List | 96.6 | 17.9 | 0 | 118.3 | 9.1 | 87.4 | 70.8 |
| 120 Hz simple | Selection | 81.8 | 18.2 | 0 | 117.4 | 9.5 | 91.9 | 75.0 |

## What changed



Apple’s [SwiftUI performance guidance](https://developer.apple.com/documentation/xcode/understanding-and-improving-swiftui-performance) recommends looking for repeated work in view updates and layout. A three-second sample of the original scrolling process included repeated property line measurement, SwiftUI graph updates and chip construction. The sample was taken under load and is diagnostic only.

The first experiment cached the full ideal sizes of property controls and skipped additional measurements of labels that could not fit. In fast sweeps with the inspector open, observed List FPS went from 46.7 to 42.5 at 120 Hz and 37.7 to 34.4 at 60 Hz. Selection results differed between the two cadences. This version was discarded.

The second experiment uses [AppKit's existing reuse queue](https://developer.apple.com/documentation/appkit/nstableview/makeview%28withidentifier%3Aowner%3A%29) to match rows with similar controls. A host that previously displayed a parent is more likely to have the disclosure controls the next parent needs. Identifiers distinguish ordinary tasks, parents, nested parents, children, blocked tasks and structural rows. Each reused view still receives the current row, actions, measured height and interaction state. No user setting, property or input handler is removed.


Separate reuse queues improved one fast selection run from 38.5 to 47.3 observed FPS at 120 Hz. They also increased List peak footprint by 7.4 MiB with both sidebars and 11.0 MiB without the inspector. A third experiment let the table borrow spare hosts from other queues. Its 120 Hz List peak stayed within 1 MiB of its control, but the frame timings were inconsistent. Load rose sharply during that series, including a one-minute system load average above 200. Neither reuse variant was retained.

The fourth experiment keeps the original single reuse queue. It uses previously measured widths to fit lower-priority parent and creation labels too. When every relevant width is known, the layout uses one horizontal stack with the existing live property buttons. Rows with unknown widths or an add button keep the original priority layout and per-control fit checks.

## Functional checks

A new test uses the fully populated fixture with navigation open. It fingerprints the property half of seven visible rows at five stages, covering initial display, scrolling down 1,600 points, returning, narrowing the window from 1,120 to 940 points and restoring it. It then opens the High priority flag on the recycled row, chooses Medium and verifies the original task ID was edited. The paired test used two copies of the same seeded library. All 35 fingerprints matched between the control and each experiment. One direct-layout launch stopped just after mounting without a diagnostic. The paired retry passed. This checks the sampled property regions and one actual edit. It does not cover every combination of values, locale, window size or accessibility setting.

The integrated build passed the same property and editing test, plus row hit targets, menu dismissal, edge navigation, selection scrolling, eight folds and a completion with Undo feedback. Last-row clearance in selection was 144 points. Median synchronous fold time was 15.49 ms and first completion took 48.33 ms through the synchronous flush. Both sampled graphics peaks were 0.02 MiB. No timed scroll sweep exceeded 0.02 MiB in that ledger.

## Data coverage

The CSV separates the size cache (`results8`), dedicated reuse queues (`reportPool`), shared reuse queues (`reportShare`), direct layout (`reportLine`) and integrated run (`merged`). Compare each experiment with its own control. The three rejected variants were tested in temporary builds. The CSV includes only completed sweeps. The graphics ledger is a sampled memory category and does not measure GPU utilization. In capture-off runs the library, host view and window released. During capture the window shell could outlive the one-second check, with the content removed and the library and host released.

## Test method

The paired comparisons use a frozen copy of the app and Release libraries from the start of this study. The runner uses Swift whole-module optimization with testing enabled. The fixtures mount the production macOS Tasks root in a native window. Other workspace changes, including sync insertion handling, continued during the tests and are outside this comparison.

The dense library has 250 tasks across 12 projects in four three-level hierarchies. It includes 200 subtasks, grandchildren, 50 blocked tasks, three tags per task, multilingual titles, dates, identifiers, stages, milestones, estimates, priorities and effort. All 14 property switches are enabled. Both sidebars are open except in the wide profile. Selection starts with a checkbox click. Each four-second sweep sends pixel wheel events to the native scroll view and checks actual travel. Fast sweeps reach 6,000 points/s, about 176 ordinary rows per second. Steady sweeps reach 1,500 points/s. Each table entry is one run per build, so changes in machine load can obscure small effects. Some experimental runs overlapped with compilation. The separate integrated run was scheduled after compilation.

The requested display link rates target 16.67 ms at 60 Hz and 8.33 ms at 120 Hz. They control input scheduling and do not lock the physical display. Window FPS uses changed window content sampled through ScreenCaptureKit with WindowServer timestamps. Screen capture may merge or miss updates. Moving/s counts distinct document offsets per second on the main thread. CPU is a percentage of one core. Peak is the highest process footprint sampled during the sweep. No physical trackpad was used.

## Reproduce

Run one command at a time on a Mac with a 120 Hz display. Omit HARU_FAST for the steady sweep, set HARU_INSPECTOR to 0 for the wider list or omit HARU_DISPLAY for the capture-off comparison.

```sh
HARU_EVENTS=frames HARU_DENSE=1 HARU_INSPECTOR=1 HARU_FAST=1 HARU_DISPLAY=1 HARU_HZ=120 zsh scripts/bench-views.sh
HARU_EVENTS=frames HARU_DENSE=1 HARU_INSPECTOR=1 HARU_FAST=1 HARU_DISPLAY=1 HARU_HZ=60 zsh scripts/bench-views.sh
HARU_EVENTS=1 HARU_DENSE=1 HARU_INSPECTOR=0 HARU_FRAMES=1 HARU_CYCLES=1 HARU_PHASES=denseProperties zsh scripts/bench-views.sh
```

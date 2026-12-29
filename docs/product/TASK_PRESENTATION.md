# Tasks on macOS · Populated Lists and observed window FPS

[Follow-up at 60 and 120 Hz](TASK_PROPERTY_SCROLL.md)

[Per-launch measurements](task-presentation.csv) · [Previous report](TASK_SCROLL_RELEASE.md)

**The populated List still drops frames.** The regular List with both sidebars open showed 59.5 window updates/s during fast scrolling. With every property enabled and nested tasks, the same interaction saturated roughly one CPU core. The slowdown persisted with screen capture off. The dense run without an inspector managed 11.0 moving updates/s versus 99.9 for the regular List. Selection reached 9.8 versus 92.4. These are document offset changes, measured separately from observed window FPS.

A sample from the earlier dense build showed SwiftUI graph updates, property line measurement and chip construction during scrolling. Six of the first 15 rows measured 55 points in that build. All 15 measured 34 points after reserving room for identifiers and disclosure counts. Keeping rows on one line fixed the height discrepancy. It also means a fixed-distance scroll can bring more rows on screen. The experiment changes both task structure and properties, so it cannot assign the entire slowdown to a single field.

All ten deceleration replays on the updated build returned to the initial offset. Observed FPS fell from 57.0 on the regular List to 28.0 on the populated one and from 52.6 to 29.0 in selection. These are automated replay results. No physical trackpad was used.

**Speed changes the result.** With both sidebars open, steady scrolling rose from 52.6 to 54.9 observed FPS and steady selection from 52.0 to 55.0. At four times the speed, median FPS regressed from 32.0 to 20.2 and from 30.8 to 29.9 respectively. The three fast List pairs were 17.4 → 18.9, 32.0 → 20.2 and 46.0 → 45.4. Selection was slower in all three pairs. Variation between launches was large. The changes do not establish a fast scrolling win.

## Other views and memory

- With both sidebars open, the regular List improved from 58.1 to 59.5 observed FPS and from three to one window gap above 33.34 ms. Selection fell from 54.8 to 52.2 FPS and had nine such gaps. Without the inspector, horizontal Board fell from 96.9 to 72.2 FPS. With both sidebars, Board reached 58.8 FPS horizontally and 53.4 vertically. Removing macOS column snapping did not resolve frame pacing.
- Calendar with both sidebars averaged 57.0 observed FPS, with three long gaps in the recording despite zero callback stalls. Horizontal Timeline had fewer long window gaps with both sidebars, down from six to four. Vertical Timeline still had 13. Matrix had ten. None of the eight regular paths achieved zero long observed gaps in the latest fast sweep with both sidebars.
- Across the 16 regular fast conditions, median mount time was 352 → 347 ms and median scroll footprint peak rose from 70.2 to 82.2 MiB. Vertical Board with the inspector reached 100.5 MiB, up from 78.8. The earlier roughly 90 MiB graphics spike did not reproduce in the sampled scroll ledger. Retained layouts and Board preparation changed during this study. The larger total footprint needs separate attribution.
- The library and hosting view released in every recorded launch. With capture off, the window also released within the one-second check. With capture on, the closed, invisible window object remained alive at that check after its content was removed. This difference prevents a general leak-free conclusion.

## Interaction checks

The retained build passed separate layout picker dismissal, context menu, edge navigation, row hit target, selection scroll and completion checks. Entering selection left the viewport at 895 × 627 points. The final task cleared the bottom edge by 144 points. Across 96 small wheel inputs the selection scroll handler and flush took 4.85 ms at median and 15.17 ms at p95. One first completion took 64.69 ms through the synchronous flush, with 3.17 MiB footprint growth and a 0.02 MiB graphics peak. These timings exclude asynchronous presentation. The checks ran with the inspector closed on the regular fixture.

## Reading the comparison

Arrows run from the previous Release snapshot (`flow4`) to the retained snapshot (`pulse6`). The fast dense comparison with both sidebars shows the median of three four-second sweeps per build and condition, with build order reversed on the second pass. Other cells use one sweep per build and condition. Dense runs with both sidebars were paired back to back. The regular fixture comparisons were farther apart. Other builds ran on this Mac during the study, with large changes in system load. Treat small differences and individual spikes cautiously. These numbers describe the entire snapshot, including concurrent changes to layout retention, Board preparation and drag handling.

The CSV includes the intermediate build (`pulse5`) before the read-only property optimization, earlier dense runs (`rich`), the paired sweeps (`pairFast`, `repeat2`, `repeat3`, `pairSteady`), unrecorded sweeps (`plain`, `rawrich`) and deceleration (`coast`, `richcoast`). Only launches that passed travel and teardown checks are included. An earlier steady Selection control stopped after mount, so the updated run without a matching control is labeled `steadyUnpaired`. Some layout-picker attempts failed to open the popover and required a new launch. `fps` counts callbacks, `moving` counts offset changes, and `window_fps` counts observed window changes. A blank window value means capture was off. `mount` is measured in milliseconds. `session_peak` is the maximum of the sampled action and sweep peaks.

The tested sources were copied at 12:59 KST on December 29, 2026 and linked against the Release libraries available at build time. This is an optimized test executable with the production UI. Other workspace edits continued during measurement, including drag previews, scheduling and synchronization changes after the copy. The results do not validate those later edits.

## Width cache experiment

These arrows compare the retained cache (`pulse6`) to a separate optimized build with width-based pruning removed (`lean7`). Both ran the fast dense fixture with both sidebars open. The order reversed in the second pass. Removing the cache raised peak footprint by 9.8–14.8 MiB in every pair and reduced List FPS both times. Selection was mixed. The cache stays enabled. The comparison used the same app snapshot and a re-linked test runner with the matching row initializer.

| View | Pass | Window FPS | Window p95 ms | Gaps >33 ms | Moving/s | CPU % | Peak MiB |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| List | ab1 | 41.5 → 36.7 | 34.4 → 36.2 | 23 → 31 | 42.2 → 37.4 | 101.0 → 101.5 | 95.0 → 105.1 |
| List | ab2 | 42.9 → 31.7 | 34.0 → 43.0 | 26 → 53 | 43.4 → 32.4 | 101.2 → 101.8 | 95.1 → 109.9 |
| Selection | ab1 | 36.5 → 26.8 | 43.5 → 58.0 | 41 → 62 | 37.0 → 27.0 | 99.7 → 101.1 | 100.0 → 112.4 |
| Selection | ab2 | 38.5 → 40.4 | 36.7 → 34.1 | 38 → 23 | 39.7 → 42.4 | 100.7 → 100.6 | 101.7 → 111.5 |

## Dense List · steady with both sidebars

| View | Inspector | Window FPS | Window p95 ms | Gaps >33 ms | Moving/s | CPU % | Peak MiB |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| List | Open | 52.6 → 54.9 | 33.3 → 33.2 | 11 → 8 | 98.8 → 104.0 | 77.2 → 82.5 | 95.9 → 94.3 |
| Selection | Open | 52.0 → 55.0 | 33.5 → 32.9 | 13 → 8 | 99.7 → 87.9 | 78.1 → 88.5 | 100.7 → 101.4 |

## Dense List · fast with both sidebars, medians

| View | Inspector | Window FPS | Window p95 ms | Gaps >33 ms | Moving/s | CPU % | Peak MiB |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| List | Open | 32.0 → 20.2 | 67.1 → 83.2 | 47 → 58 | 32.2 → 21.0 | 100.5 → 100.0 | 96.6 → 96.1 |
| Selection | Open | 30.8 → 29.9 | 56.4 → 59.8 | 49 → 49 | 31.3 → 30.1 | 101.7 → 100.1 | 101.1 → 100.5 |

## Dense List · fast with navigation only

| View | Inspector | Window FPS | Window p95 ms | Gaps >33 ms | Moving/s | CPU % | Peak MiB |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| List | Closed | 9.2 → 15.3 | 215.1 → 118.1 | 28 → 54 | 8.7 → 15.6 | 71.8 → 98.2 | 100.2 → 100.5 |
| Selection | Closed | 13.3 → 16.1 | 133.0 → 106.4 | 48 → 50 | 13.6 → 16.5 | 101.6 → 101.0 | 105.0 → 103.8 |

## Regular fixtures · fast sweeps

| View | Inspector | Window FPS | Window p95 ms | Gaps >33 ms | Moving/s | CPU % | Peak MiB |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| List | Closed | 54.5 → 58.4 | 24.8 → 19.5 | 7 → 4 | 110.5 → 106.9 | 95.9 → 94.6 | 60.5 → 65.3 |
| List | Open | 58.1 → 59.5 | 19.7 → 17.5 | 3 → 1 | 103.7 → 116.0 | 96.0 → 92.9 | 65.6 → 71.3 |
| Selection | Closed | 58.5 → 57.2 | 20.0 → 18.3 | 2 → 6 | 116.7 → 95.2 | 96.6 → 98.8 | 66.2 → 70.1 |
| Selection | Open | 54.8 → 52.2 | 25.3 → 30.5 | 4 → 9 | 89.0 → 92.7 | 96.8 → 98.6 | 69.2 → 75.2 |
| Board X | Closed | 96.9 → 72.2 | 16.3 → 17.8 | 0 → 3 | 119.3 → 114.0 | 27.4 → 49.1 | 63.0 → 77.4 |
| Board X | Open | 59.6 → 58.8 | 17.6 → 22.3 | 0 → 5 | 119.5 → 112.7 | 39.2 → 49.2 | 68.1 → 83.1 |
| Board Y | Closed | 63.5 → 58.7 | 25.0 → 18.0 | 2 → 3 | 114.1 → 96.0 | 71.2 → 87.4 | 71.0 → 90.0 |
| Board Y | Open | 54.2 → 53.4 | 31.9 → 33.2 | 6 → 11 | 66.3 → 64.8 | 96.7 → 98.4 | 78.8 → 100.5 |
| Calendar | Closed | 70.3 → 57.0 | 19.1 → 19.3 | 1 → 4 | 115.1 → 74.7 | 73.4 → 97.2 | 71.2 → 81.2 |
| Calendar | Open | 58.9 → 57.0 | 18.4 → 23.1 | 0 → 3 | 102.1 → 73.7 | 94.0 → 98.5 | 77.6 → 91.4 |
| Timeline X | Closed | 77.7 → 56.6 | 19.1 → 20.2 | 9 → 6 | 110.2 → 111.4 | 69.9 → 76.2 | 72.9 → 77.6 |
| Timeline X | Open | 57.4 → 55.3 | 19.6 → 23.8 | 6 → 4 | 107.5 → 109.3 | 83.0 → 77.0 | 76.1 → 83.9 |
| Timeline Y | Closed | 58.2 → 54.4 | 23.2 → 32.7 | 1 → 5 | 118.1 → 60.6 | 69.4 → 100.3 | 74.5 → 78.0 |
| Timeline Y | Open | 54.5 → 52.6 | 32.6 → 33.4 | 7 → 13 | 70.0 → 66.6 | 95.7 → 96.0 | 75.7 → 83.4 |
| Matrix | Closed | 72.3 → 56.5 | 20.1 → 23.1 | 5 → 5 | 109.8 → 70.2 | 76.7 → 98.4 | 69.0 → 90.0 |
| Matrix | Open | 57.1 → 55.2 | 20.7 → 33.2 | 2 → 10 | 79.3 → 86.7 | 96.0 → 94.3 | 69.3 → 94.5 |

## Deceleration replay · both sidebars

| View | Inspector | Window FPS | Window p95 ms | Gaps >33 ms | Moving/s | CPU % | Peak MiB |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| List | Open | 57.0 | 25.4 | 7 | 108.2 | 73.5 | 70.2 |
| Selection | Open | 52.6 | 33.0 | 10 | 103.9 | 70.9 | 73.3 |
| Board X | Open | 52.3 | 33.4 | 13 | 102.2 | 42.0 | 82.1 |
| Board Y | Open | 44.7 | 42.0 | 14 | 72.3 | 79.3 | 99.1 |
| Calendar | Open | 54.2 | 30.3 | 7 | 98.1 | 73.7 | 84.2 |
| Timeline X | Open | 49.0 | 32.9 | 10 | 99.6 | 73.2 | 85.4 |
| Timeline Y | Open | 53.5 | 30.2 | 8 | 95.6 | 64.5 | 86.0 |
| Matrix | Open | 61.9 | 24.1 | 3 | 107.0 | 66.2 | 88.6 |

## Dense deceleration replay · both sidebars

| View | Inspector | Window FPS | Window p95 ms | Gaps >33 ms | Moving/s | CPU % | Peak MiB |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| List | Open | 28.0 | 86.1 | 37 | 43.5 | 84.2 | 96.8 |
| Selection | Open | 29.0 | 90.0 | 36 | 44.2 | 83.5 | 101.1 |

## Capture off · navigation open

| View | Moving/s | Callback p95 ms | Worst ms | Late | Stalls | CPU % | Peak MiB |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| List dense (flow4) | 21.4 | 85.7 | 119.7 | 87 | 73 | 100.5 | 92.7 |
| Selection dense (flow4) | 12.1 | 155.3 | 233.9 | 49 | 44 | 97.3 | 105.0 |
| List | 99.9 | 13.8 | 41.7 | 35 | 1 | 99.9 | 66.0 |
| List dense (pulse6) | 11.0 | 135.4 | 147.4 | 44 | 40 | 100.7 | 98.9 |
| Selection | 92.4 | 14.9 | 38.3 | 65 | 2 | 98.0 | 71.5 |
| Selection dense (pulse6) | 9.8 | 145.1 | 192.2 | 39 | 35 | 101.1 | 107.2 |
| Board X | 115.3 | 8.8 | 46.6 | 9 | 4 | 52.5 | 73.7 |
| Board Y | 100.8 | 14.7 | 21.2 | 91 | 0 | 86.3 | 88.9 |
| Calendar | 77.1 | 17.5 | 24.7 | 178 | 0 | 94.2 | 82.3 |
| Timeline X | 113.0 | 10.9 | 30.1 | 18 | 0 | 65.3 | 74.8 |
| Timeline Y | 115.4 | 12.5 | 20.8 | 24 | 0 | 81.1 | 78.2 |
| Matrix | 112.7 | 10.3 | 33.8 | 18 | 1 | 88.3 | 90.1 |

## What was measured

The test runner mounts the production macOS Tasks root in a 1120 × 730 window against a new temporary library per launch. It uses the optimized Swift module with whole-module optimization, testing enabled, and Release native libraries. It clicks the layout selector, selects the requested layout, scrolls the actual AppKit scroll view with pixel wheel events and returns to List. Selection uses a checkbox click. Each run has a one-second idle calibration followed by a four-second sweep. Navigation stays open, with the details sidebar closed or open. The runner validates sidebar state, scroll range, actual travel and return to the starting area. The comparison covers the eight scroll paths in the Tasks suite. It does not cover other products, mobile, Graph, or every possible task layout.

The steady profile covers one round trip at up to 1,500 points/s. The fast profile goes out and back four times over up to 3,000 points in each direction at up to 6,000 points/s. Board X uses 85% of its shorter range. The deceleration profile covers two round trips, each leg with 200 ms of direct motion followed by an 800 ms cubic coast. It replays pixel deltas. Synthetic phase-tagged events sometimes reported momentum with no corresponding travel, so those pilot runs were rejected. No human trackpad input was used. The end of a coast includes deliberate subpixel movement and stationary samples. Its raw frame gaps include those pauses.

**Window updates** count changes in sampled content from the fixture window using ScreenCaptureKit's WindowServer display timestamps. The collector reads complete frames, hides the pointer, downsamples to 560 × 365, and compares strips across the scrolling region to reject duplicate frames. It retains timestamps and a rolling fingerprint. These are actual observed content changes with a sampling limit. Capture can drop or merge frames, repeated content can look identical, and incidental visual changes can count as motion. The capture itself costs CPU. This cannot count every physical display refresh. An Instruments Animation Hitches pilot exposed display surface lifetimes, including overlapping surfaces. Counting those as unique task frames would be misleading.

**Moving updates** count changes in document offset between main-thread display callbacks. A 120 Hz frame has 8.33 ms. The CSV records gaps over 1.5 refresh periods and stalls above 33.34 ms separately for callbacks and sampled window content. A sweep with zero stalls can still miss deadlines. Process CPU is in units of one core. Footprint and the overlapping graphics ledger are sampled in MiB. Peak covers the scroll interval, with a separate field for the highest measured action peak. The graphics ledger does not measure GPU busy time.

**Dense List** uses 250 tasks across 12 projects in four three-level trees. There are 200 subtasks, including grandchildren, 50 blocked tasks, five workflow stages, three labels per task, multilingual titles, identifiers, milestones, planned and due dates, priorities, durations, effort and creation dates. All 14 list property switches are on. Parent and subtask properties apply where the hierarchy permits. Existing priority rules determine what fits on one line. The regular fixture uses 250 simple tasks, with scheduled tasks for Timeline and Calendar.

## Code changes

- List reserves room for identifiers and the subtask disclosure. A parent count squeezed into a narrow width was driving heights to 55 points on a 34-point list. The driver checks the first 15 task row heights in the dense fixture.
- Property layout caches the ideal size, sorts only on overflow, and reuses equivalent chip labels while keeping the current row's actions. A 512-entry cache holds measured widths so chips known to overflow can be skipped. The macOS selection state displays read-only values without creating their inactive buttons and popovers. Ordinary rows avoid publishing redundant geometry. The macOS Tasks selection bar uses the themed popover background with a shape shadow, removing live backdrop blur.
- Board uses free horizontal scrolling on macOS. The leading column binding remains, and iOS keeps its alignment behavior.
- Calendar resolves contextual selection once per day section and constructs the highlight only for the selected task. The hover router handles both AppKit tracking-area callbacks.

## Reproduction

Run from the repository root on a Mac. Use one suite at a time. Set the inspector flag to 0 to leave only navigation open. Omit the fast flag for steady sweeps. Omit the display flag for the unrecorded lifetime and CPU checks.

```sh
HARU_EVENTS=frames HARU_FAST=1 HARU_DISPLAY=1 HARU_INSPECTOR=1 zsh scripts/bench-views.sh
HARU_EVENTS=frames HARU_FAST=1 HARU_DENSE=1 HARU_DISPLAY=1 HARU_INSPECTOR=1 zsh scripts/bench-views.sh
HARU_EVENTS=frames HARU_MOMENTUM=1 HARU_DISPLAY=1 HARU_INSPECTOR=1 zsh scripts/bench-views.sh
```

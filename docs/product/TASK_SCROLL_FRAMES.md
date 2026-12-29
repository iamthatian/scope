# Tasks on macOS · Scroll frame pacing

[Timeline and graphics follow-up](TASK_SCROLL_RELEASE.md) · [Run data](task-scroll-frames.csv) · [Earlier wheel latency tests](TASK_LIST_CONTINUITY.md)

A steady stream of small wheel events can hide the cost of recycling rows. At 1,500 points per second the list crosses about 44 ordinary rows per second. At 6,000 it crosses about 176. On a 120 Hz display a frame has 8.33 ms. The old list frequently had to replace two SwiftUI row graphs during that interval.

## Fast sweeps

Before → after. Values are the means of two independent four-second runs per build, including the means of the per-run p95s and peak memory. The order was before, after, before, after. Counts are per sweep. The sample size is small and the two baseline list runs varied substantially.

| View | Moving updates/s | p95 ms | Late | Stalls | CPU % | Peak MiB |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| List | 55.9 → 117.7 | 37.6 → 9.5 | 100.0 → 9.5 | 26.0 → 0.0 | 98.6 → 65.3 | 64.2 → 58.3 |
| List with selection | 49.4 → 115.5 | 51.5 → 8.4 | 179.5 → 6.5 | 13.5 → 2.0 | 98.1 → 62.5 | 68.8 → 150.1 |
| Board vertical | 100.1 → 113.2 | 17.6 → 14.2 | 78.5 → 32.5 | 0.0 → 0.0 | 71.2 → 67.9 | 80.2 → 78.5 |
| Board horizontal | 112.7 → 118.2 | 16.1 → 12.3 | 77.5 → 37.5 | 0.0 → 0.0 | 33.2 → 32.8 | 69.3 → 70.3 |
| Timeline vertical | 82.8 → 118.9 | 14.6 → 13.9 | 118.0 → 107.0 | 0.0 → 0.0 | 98.2 → 69.3 | 79.8 → 81.1 |
| Timeline horizontal | 111.2 → 110.5 | 12.1 → 12.2 | 22.0 → 21.5 | 0.5 → 1.5 | 72.8 → 63.6 | 78.8 → 80.4 |

## Steady sweeps

One run per build per direction, updated build first. There were no updated callback gaps over 33.34 ms in this set.

| View | Moving updates/s | p95 ms | Late | Stalls | CPU % | Peak MiB |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| List | 115.0 → 118.5 | 9.4 → 8.4 | 8.0 → 4.0 | 3.0 → 0.0 | 54.4 → 37.5 | 144.8 → 57.6 |
| List with selection | 109.7 → 119.1 | 16.8 → 8.4 | 40.0 → 1.0 | 1.0 → 0.0 | 60.9 → 37.4 | 62.8 → 62.8 |
| Board vertical | 116.6 → 117.0 | 12.3 → 11.8 | 23.0 → 18.0 | 0.0 → 0.0 | 42.4 → 42.6 | 74.7 → 75.1 |
| Board horizontal | 113.1 → 118.7 | 14.1 → 8.4 | 28.0 → 4.0 | 1.0 → 0.0 | 34.4 → 30.7 | 69.6 → 70.3 |
| Timeline vertical | 119.3 → 119.5 | 10.6 → 12.1 | 2.0 → 8.0 | 0.0 → 0.0 | 90.0 → 39.9 | 78.5 → 80.9 |
| Timeline horizontal | 117.5 → 116.4 | 9.6 → 9.9 | 12.0 → 13.0 | 0.0 → 0.0 | 61.6 → 58.0 | 76.7 → 79.1 |

## Findings

- **List** was CPU-bound on fast sweeps. Updating the task ID on every reused hosting view discarded SwiftUI state and recreated the row graph. A diagnostic hosted table without per-task identity reached 117.5 moving updates/s. The production list now reconciles passive rows in place and resets local state on recycling after interaction, editing or VoiceOver use. Geometry still carries the actual item identity. Fast List went from 31.2 and 80.6 moving updates/s to 117.2 and 118.2.
- **Board** uses a direct card loop when lanes are off, tracks the leading column in a separate modifier, uses the shared drag source and reserves the insertion gap only at the drag target. Vertical Board still has irregular intervals when new cards enter view.
- **Timeline** previously updated the whole grid for every vertical pixel. It now tracks precise gesture coordinates separately, refreshes the visible set after three rows, keeps five extra rows on either side and compares unchanged blocks before rebuilding them. The date axis translates in strips with separate pinned month titles. Vertical CPU was lower, but callback spacing still varied. Horizontal CPU fell while fast horizontal movement was about 0.7 updates/s slower. The two updated fast horizontal runs each had at least one gap over 33 ms.
- **Memory** varied independently of input speed. Both fast selected runs rose by about 90 MiB, then returned to about 57 MiB after closing. The previous build showed a similar jump during an unselected steady run. A separate selected scroll on the intermediate build recorded 84.27 MiB in the graphics ledger. The main comparison measured process footprint and cannot attribute each transient to a specific allocation.
- All 36 measured launches released the Tasks model, root host and window. These weak-reference checks do not rule out other leaks.

## Additional checks

[Additional measurements](task-scroll-checks.csv) cover Matrix and Calendar, three selected scroll repeats with graphics sampling, and four alternating pairs of selection bar styles. These are separate from the main comparison. The Matrix and Calendar trials overlapped compilation, so each is a diagnostic sample only. Matrix moved at 111.5 → 115.0 updates/s and Calendar at 115.3 → 117.6. Neither view received a dedicated rendering change.

The three selected repeats rose by 2.50–2.61 MiB. One still recorded a 53.05 ms gap. The four subsequent fast sweeps with the standard bar and four with an opaque experimental bar all peaked at 0.02 MiB in the graphics ledger. Both versions remained over 116 moving updates/s. The experiment did not establish the cause of the intermittent spike, so the shipping source keeps the standard material.

Native checks passed for selection after recycling, 144 points of end clearance, rename, drop, row hit testing, status and context menus, resizing, independent disclosures, scroll boundaries and first completion. Physical momentum, cross-column Board dragging and Timeline gesture editing were not validated by these sweeps.

## How to reproduce

Run `HARU_EVENTS=frames HARU_FAST=1 zsh scripts/bench-views.sh` for fast sweeps. Omit `HARU_FAST=1` for steady sweeps. Keep the test window visible. The runner uses temporary databases and the production Tasks root in an AppKit window. It sends native clicks to enter selection and switch layouts, then delivers pixel wheel events to the actual scroll views.

The benchmark links an optimized whole-module Swift build with testing enabled and release Rust libraries. The signed app is not installed. The native linker warned about a Rust object targeting macOS 27.3 when linking for 27.2. The fixture uses 250 tasks, a 1120 × 730 window, and no inspector. The Timeline and Calendar fixtures put tasks on today's date.

Each run measures one second of idle main-thread display callbacks before four seconds of movement. A window display link requests the maximum refresh rate. Wheel deltas follow elapsed time, so a delayed callback must catch up. A steady sweep travels 3,000 points out and back once. Fast sweeps do this four times. Horizontal Board travel is capped at 85% of its shorter range, about 1,116 points each way. No explicit layout or Core Animation flush runs inside the frame loop.

**Moving updates/s** counts consecutive display callbacks where the visible scroll offset changed, divided by elapsed time. This is an app-side proxy for smoothness. It cannot see compositor drops, missing row pixels, or time between system input and display presentation. A physical trackpad's momentum curve differs from this repeatable workload. No external app was benchmarked.

**p95** is the 95th percentile of callback gaps in milliseconds. **Late** counts gaps above 1.5 times the measured idle interval. **Stalls** counts gaps over 33.34 ms. **CPU** is total process CPU as a percentage of one core. **Peak** is sampled process footprint in MiB during the sweep. The CSV also includes idle rate, callback rate, maximum gap, travel and footprint growth.


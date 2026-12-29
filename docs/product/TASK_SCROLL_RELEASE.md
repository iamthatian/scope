# Tasks on macOS · Timeline and graphics follow-up

[Follow-up with populated Lists and observed window FPS](TASK_PRESENTATION.md)

[Per-launch measurements](task-scroll-release.csv) · [Previous study](TASK_SCROLL_FRAMES.md)

Horizontal Timeline reached 118.2 moving updates/s at the median, up from 98.9 in this comparison and 110.5 in the previous study. Its slowest updated callback took 29.62 ms. The 12 paired fast sweeps per build recorded 129 gaps above 33.34 ms before and zero after. The previous vertical Timeline and Board runs were much slower than in the previous study, so their improvement here may overstate typical gains.

Across ten first layout picker clicks per build in the fast comparison, median sampled graphics fell from 90.91 to 0.02 MiB. Median footprint growth fell from 101.36 to 2.51 MiB. Median synchronous click and flush time fell from 72.56 to 10.04 ms. This excludes asynchronous presentation. All 28 updated scroll launches peaked at 0.02 MiB of sampled graphics.

**Remaining hitches** include List dropping from 119.8 to 117.9 moving updates/s and selection p95 increasing from 9.0 to 10.4 ms. The newer Calendar snapshot recorded 96.0, 117.1 and 119.2 moving updates/s. Its first sweep had five gaps above 33.34 ms with a worst gap of 71.64 ms. The other two had none. A control on the earlier updated snapshot reached 119.3. These additional Calendar runs are outside the paired table. No direct Board or Calendar rendering changes were made in this pass.

## Fast sweeps

Previous → updated. Each Timeline direction shows the median of three launches per build, including the median of each launch’s worst gap. Other views have one paired trial. Peak is the highest sampled process footprint across the measured actions, including changing layouts.

| View | Moving updates/s | p95 ms | Worst ms | CPU % | Peak MiB |
| --- | ---: | ---: | ---: | ---: | ---: |
| Timeline X | 98.9 → 118.2 | 19.4 → 8.4 | 60.0 → 19.4 | 82.6 → 50.6 | 182.5 → 74.3 |
| Timeline Y | 31.5 → 119.3 | 37.7 → 8.4 | 106.9 → 12.8 | 96.5 → 50.2 | 186.0 → 73.8 |
| List | 119.8 → 117.9 | 8.4 → 8.4 | 9.0 → 20.8 | 53.7 → 53.2 | 59.2 → 58.0 |
| Selection | 116.6 → 117.7 | 9.0 → 10.4 | 20.9 → 23.0 | 59.5 → 64.1 | 64.0 → 65.2 |
| Board Y | 78.4 → 119.5 | 26.2 → 8.4 | 93.1 → 13.8 | 89.4 → 56.7 | 189.5 → 68.2 |
| Board X | 119.3 → 119.5 | 8.4 → 8.4 | 9.1 → 8.5 | 36.7 → 30.7 | 175.0 → 65.9 |
| Matrix | 100.8 → 119.3 | 15.1 → 8.3 | 19.8 → 14.0 | 87.7 → 57.7 | 189.2 → 66.4 |
| Calendar | 113.0 → 119.5 | 11.4 → 8.3 | 16.8 → 8.7 | 88.7 → 54.7 | 200.8 → 70.2 |

## Steady sweeps

One launch per view on the updated build. Peak includes the same actions as above.

| View | Moving updates/s | p95 ms | Worst ms | CPU % | Peak MiB |
| --- | ---: | ---: | ---: | ---: | ---: |
| Timeline X | 119.2 | 8.3 | 17.9 | 44.3 | 74.4 |
| Timeline Y | 118.8 | 8.4 | 20.1 | 26.2 | 74.0 |
| List | 119.7 | 8.4 | 12.2 | 34.9 | 57.3 |
| Selection | 119.5 | 8.4 | 18.6 | 36.6 | 64.8 |
| Board Y | 119.5 | 8.3 | 10.3 | 42.1 | 67.4 |
| Board X | 119.5 | 8.3 | 8.5 | 23.9 | 64.7 |
| Matrix | 119.0 | 8.3 | 14.8 | 32.5 | 63.6 |
| Calendar | 119.5 | 8.3 | 8.4 | 34.5 | 71.1 |

## Validation

The layout picker passed Escape, outside click and reopening checks. Table parity, row hit targets, paired disclosures, edge cases and the narrow inspector flow passed. Scrolling to the last selected task left 144 points of clearance. In the inspector run, eight folds had a 12.49 ms median and a 21.97 ms p95. A separate first completion took 39.60 ms. Both stayed at 0.02 MiB sampled graphics. These are spot checks without paired timing baselines.

The status and context menu smoke check initially timed out waiting for a popover. A snapshot verified the click still lands on the status chip and the diagnostic retry passed. The unmodified driver also passed on retry.

The earlier build failed to open the layout picker in two horizontal attempts. An intermediate attempt overlapped a Calendar run. Both affected comparisons were rerun sequentially. Only complete isolated pairs enter the table. The updated half of the incomplete pair had 117.8 moving updates/s, and the next attempt had 116.5.

The pointer stayed over the viewport for all 233 List and 235 selected List samples in the updated `cover` runs. Both delivered 118.2 moving updates/s. The earlier `hover1` trials reached 84.27 MiB graphics with 100% and 30% coverage respectively. The earlier `hover4` trials stayed at 0.02 MiB with 93% and 0% coverage. The updated `pointer` trials had 31% and 0% coverage. Only `cover` tested uninterrupted hover on both updated paths. The earlier spike was intermittent, so these runs cannot prove it will never recur.

## What changed

- **Horizontal Timeline** compares the visible width and clipped edges of each block. A block that moves with its document can keep its labels, tooltips and gestures until its appearance changes. Dragging reads the live scroll origin, including when the same block remains visible across multiple callbacks. The date strip moves in 384-point sections.
- **Vertical Timeline** isolates the rendered row range from the toolbar and date axis. It keeps four extra rows at each edge and refreshes the window after two rows of movement. A pilot with the earlier three-row threshold fell to about 80 moving updates per second. Sampling showed substantial time in AppKit layout. Profiling itself affected pacing and those runs are excluded from the comparison.
- **Layout changes** use a child panel for the macOS Tasks layout picker. The panel retains the SwiftUI menu and peer dismissal behavior. It handles Escape, outside clicks, live resize, window deactivation and anchor removal. Opening a picker in an inactive window no longer tries to take key status from another application.
- **List** keeps the existing reusable hosting views. Row highlights and completion-circle hover changes are immediate. This avoids overlap between a hover animation and reuse of the same cell. The comparison also includes concurrent workspace edits that fit property chips on one line at narrow widths. The resize and inspector checks now enforce that layout.

## Graphics investigation

A minimal optimized macOS app started at 0.016 MiB in the Mach graphics ledger. Opening an AppKit popover with an empty AppKit view reached 87.78 MiB. An AppKit popover with hosted text reached 87.78 MiB with animations on or off. SwiftUI's popover with text reached the same value with or without transaction animations. A borderless child panel with hosted text and a shadow stayed at 0.016 MiB. A separate circle tint and rounded background animation probe alone did not reproduce the allocation.

The old app also reached about 84 MiB in the graphics ledger during scrolling while only one window was visible. This is a distinct observation. The popover experiment explains the consistent picker allocation but does not establish the exact trigger for every intermittent scrolling spike. The picker change is scoped to the layout menu. Other native popovers can still allocate graphics resources.

## Measurement and scope

The driver uses the production Tasks root with native clicks and pixel wheel events in a 1120 × 730 AppKit window. Swift was compiled with whole-module optimization, `-O` and testing enabled. Rust libraries were release builds. The linker warned that a native object targeted macOS 27.3 while linking for 27.2. The testable Release build ran outside the installed signed app.

Each launch uses a fresh temporary library with 250 tasks. Timeline and Calendar use scheduled tasks on the same day. A display link measures one second of idle cadence and drives four seconds of scrolling from elapsed time. Fast sweeps travel 3,000 points out and back four times. Steady sweeps travel the same distance once. Board horizontal travel is about 1,116 points each way because its range is shorter. Layout changes go through the picker, with a return to List after scrolling.

Moving updates/s counts visible offset changes between display callbacks. Gaps are main-thread callback intervals. A stall is a gap over 33.34 ms. This measures application pacing and cannot guarantee on-screen presentation, inertial trackpad feel or GPU utilization. Memory is sampled and short transients can be missed. The graphics ledger overlaps footprint. CPU counts process time in units of one core.

The CSV uses `pace3` for the previous build and `flow3` for the updated paired and steady runs. `flow4` is a follow-up Release snapshot including concurrent changes to Calendar controls and the Timeline trailing margin. Its Timeline runs are marked `confirm2` and `confirm3`. A concurrent change to the Timeline controls anchor landed after the last build and is untested. The inspector is closed for timed comparisons. The earlier build's unusually slow vertical Timeline result is retained in the raw data. Surface-specific results use few runs and should be read alongside the individual trials.

Run `HARU_EVENTS=frames HARU_FAST=1 zsh scripts/bench-views.sh` for fast sweeps or omit `HARU_FAST=1` for steady sweeps. `HARU_HOVER=1` positions the window beneath the current pointer without moving the cursor and records viewport coverage. `HARU_EVENTS=suite` includes the layout-picker dismissal test.

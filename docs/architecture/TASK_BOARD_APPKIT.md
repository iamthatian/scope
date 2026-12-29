# AppKit Board card benchmark

The macOS Board now uses one flipped AppKit view to measure, draw and hit-test ordinary cards. It draws the completion control, title and property chips, sharing button rectangles with keyboard navigation and accessibility. The creation-date footer and active popover use the existing SwiftUI components. Drag, drop, context actions, card background and gap animations stay in the surrounding Board. The renderer shares property descriptors and editing closures with List.

Cards with identifiers, parent or child information, blocked badges, trash or locked state keep their existing flexible SwiftUI layout. Right-to-left and bold accessibility layouts also use that path. The phone implementation is unchanged. This comparison exercises the AppKit path for the dense fixture. It does not establish parity for every script, accessibility configuration or interaction.

## Method

Optimized macOS builds used the same Swift flags, Rust library, synthetic local database and List source. A separate List prototype was being edited during the run, so both timed runners used a frozen List snapshot. The comparison uses the previous SwiftUI Board as baseline. The benchmark uses 14 display options, a closed inspector, a 1020 × 730 window, eight sections, multilingual bodies and every seventh task completed. List omits completed rows. Board includes them.

To repeat, supply the previous runner as `HARU_DENSE_BASELINE` and run the following from the repository root.

```sh
HARU_DENSE_COMPLETED_EVERY=7 HARU_DENSE_LAUNCHES=3 HARU_DENSE_SWITCH=10 \
  HARU_DENSE_CAPTURE=1 scripts/bench-task-switches.sh 10000 1000
```

The script alternates launch order and compares the first viewport after settling. The instrumented SwiftUI layout on the original 10k fixture measured 240 × 167 pt cards, 19 pt completion controls, 191 × 34 pt title areas and three 24 pt chip rows separated by 5 pt gaps. Native text and capsule rasterization can differ even at the same measured positions. No placeholder cards or idle Board mounts were used in timing.

## Results

All times in milliseconds. Three fresh launches per build per size. Each pair uses the same seeded database. Cold time includes the first layout, display and transaction flush after setting Board. Idle Board preparation is disabled. The test verifies the projection cache is empty and the Board contains the expected total number of cards. Physical scanout and input delivery are outside the timing.

| Tasks | Completed | First Board before | First Board after | After range | Data after |
|---:|---:|---:|---:|---:|---:|
| 10,000 | 1,429 | 75.80 | 52.16 | 49.67–53.37 | 2.32 |
| 1,000 | 143 | 78.28 | 53.42 | 49.28–63.52 | 0.32 |

Each direction has 30 warm switches per build and size. The p50 figures are medians of the three launch medians. Maxima and counts use all observed switches.

| Tasks | Switch | Before p50 | After p50 | Before max | After max | Under 16 ms before → after |
|---:|---|---:|---:|---:|---:|---:|
| 10,000 | List → Board | 4.52 | 3.83 | 12.27 | 6.23 | 30 → 30 |
| 10,000 | Board → Matrix | 5.01 | 4.18 | 11.22 | 5.75 | 30 → 30 |
| 10,000 | Matrix → List | 6.86 | 5.38 | 12.52 | 9.42 | 30 → 30 |
| 10,000 | List → Matrix | 5.13 | 4.10 | 8.35 | 7.28 | 30 → 30 |
| 10,000 | Matrix → Board | 4.63 | 3.83 | 8.19 | 7.23 | 30 → 30 |
| 10,000 | Board → List | 6.28 | 5.14 | 10.96 | 6.73 | 30 → 30 |
| 1,000 | List → Board | 4.71 | 3.62 | 8.09 | 6.32 | 30 → 30 |
| 1,000 | Board → Matrix | 5.09 | 4.35 | 9.84 | 7.05 | 30 → 30 |
| 1,000 | Matrix → List | 6.44 | 5.69 | 11.06 | 9.02 | 30 → 30 |
| 1,000 | List → Matrix | 5.50 | 4.48 | 7.20 | 6.66 | 30 → 30 |
| 1,000 | Matrix → Board | 4.92 | 3.92 | 7.32 | 7.02 | 30 → 30 |
| 1,000 | Board → List | 6.09 | 5.33 | 11.00 | 8.85 | 30 → 30 |

Of 360 warm switches, 360 were below 16 ms before and 360 after. All twelve processes released their hosts and models.

Byte-identical PNG pairs included 6/6 List, 6/6 Matrix and 0/6 Board. At most 0.157% of Board pixels differed by more than two levels in any RGB channel.

## Interpretation

Warm switches met the 16 ms budget in both builds. The largest new sample was 9.42 ms for Matrix → List. The uncached Board missed its 50 ms budget on four of six launches. Median time fell by 31.2% at 10,000 tasks and 31.8% at 1,000. The individual AppKit results were 52.16, 49.67 and 53.37 ms at 10,000 and 63.52, 49.28 and 53.42 ms at 1,000. The 1,000-task baseline also had a slow launch at 148.99 ms. All samples were included.

The cold columns show medians. Data covers schedule lookup and column projection. Even subtracting both from the 1,000-task median leaves over 53 ms. The earlier [pipeline probes](TASK_BOARD_PIPELINE.md) found substantial cost mounting the scrolling hierarchy with blank slots. A useful next measurement is the cost of mounting the per-card drag, drop and menu views inside the current column hierarchy. The new timings do not isolate those components.

## Checks

The first viewport retained the same card positions, chip wrapping, completion marks and date footer in the inspected pair. Across all six Board pairs no pixel differed by 32 or more levels in any RGB channel. Fine differences remain at text and shape edges. The captures cover the initial viewport only.

Separate 10,000-task tests checked the native control frames against window hit testing. Accessibility activation selected the expected task. Mouse clicks changed the expected task’s completion state and opened the status editor window. An instrumented build also passed both pointer tests through the foreground application event loop. Set `HARU_BOARD_CONTROL_TEST` to `open`, `complete` or `status` for a separate smoke run with capture disabled. Set `HARU_BOARD_FOREGROUND=1` for application event delivery. These tests exit before warm timing. They do not exhaustively cover editing, dragging, keyboard navigation or VoiceOver.

The combined workspace snapshot passed all 16 reported macOS workflow checks and the iOS Tasks type-check. The performance numbers above isolate the Board changes using the same List code for both builds.

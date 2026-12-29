# Native Tasks window and Board

## Ownership

The Mac app delegate opens an AppKit window through TaskWindowController. Its content view, TaskWindowContent, inserts BoardRoot directly for each active pane. The native Board and the host for the rest of the shared interface are siblings. No representable, hosting controller or SwiftUI fallback constructs or displays Board. The shared toolbar still sends the Display command and the surrounding interface reports pane bounds. Board settings open in an NSPopover owned by the window. The iOS implementation is separate.

AppKit owns card layout, scrolling, menus, hit testing, tooltips, drag previews and property editing. The shared application still uses SwiftUI for its toolbar, inspector, List and Matrix surfaces, settings scene and shared dialogs. System tooltips replace the previous custom tooltip overlay on the Board. Native window ownership also changes the path for opening links, restoring the window frame and reopening the app from the Dock.

The window parks inactive Boards outside its clipped bounds and removes their accessibility children. It discards inactive Boards under memory pressure. A stable appearance token avoids invalidating card styles on each activation. A separate owner ID protects the pane when navigation replaces one layout with another.

## Checks

The native-window launch probe used a synthetic project and stopped before enabling background services. It found BoardRoot and the shared chrome host as siblings. The benchmark checks for a direct AppKit parent and rejects hosting views anywhere in Board. It also checks visible card controls before yielding after first display. The split test opens two Boards, switches only one, closes the second pane and presents the settings popover. These checks do not exhaustively cover app lifecycle, shortcuts, manual accessibility navigation or third-party integrations.

## Measurement

The baseline uses the previous Board adapter on the same List and Matrix sources, Swift optimization flags, Rust archive and dense fixture. The new runner creates the same native content hierarchy used by the app delegate. Each process starts in List. The window measures 1020 × 730 points with the sidebar shown and the inspector closed. Eight sections and all 14 properties are enabled. The fixture has multilingual notes, labels, priorities, effort, dates and estimates. Every seventh task is completed. Board includes completed tasks and List filters them out.

Run with HARU_DENSE_BASELINE and HARU_DENSE_RUNNER set to the corresponding binaries.

```sh
HARU_DENSE_COMPLETED_EVERY=7 HARU_DENSE_LAUNCHES=3 HARU_DENSE_SWITCH=10 \
  HARU_DENSE_CAPTURE=1 scripts/bench-task-switches.sh 10000 1000
```

## Validation and earlier run

All 16 macOS workflow checks and the phone type-check passed. The optimized foreground checks covered card opening, completion, status, two menu routes, dragging, two-axis scrolling, settings and split panes. The split test failed once without an assertion message. Another test intended for dragging showed Board projection during the initial List mount, before the drag check. Disabling restoration of saved split state in the synthetic runner kept the fixture in one pane. Both checks passed three consecutive isolated retries. The first split failure remains unexplained.

The first paired run collected all twelve sets of timings, screenshots and release checks. Editing the benchmark script while the shell was executing it caused a parse error after the last capture. That run recorded 359 of 360 warm switches below 16 ms, with a 17.68 ms Matrix to Board switch. Five of six cold openings finished below 50 ms, with a 55.05 ms maximum. All 18 screenshot pairs matched byte for byte. The tables below report a full rerun of the same binaries with split restoration explicitly disabled. The earlier run is included in the evidence archive. Machine load varied during testing.

## Results

All times in milliseconds. Three fresh launches per build per size. Each pair uses the same seeded database. Cold time includes the first layout, display and transaction flush after setting Board. Idle Board preparation is disabled. The test verifies the projection cache is empty and the Board contains the expected total number of cards. Physical scanout and input delivery are outside the timing.

| Tasks | Completed | First Board before | First Board after | After range | Data after |
|---:|---:|---:|---:|---:|---:|
| 10,000 | 1,429 | 32.37 | 31.30 | 28.65–31.31 | 2.33 |
| 1,000 | 143 | 37.15 | 33.19 | 28.83–34.69 | 0.42 |

Each direction has 30 warm switches per build and size. The p50 figures are medians of the three launch medians. Maxima and counts use all observed switches.

| Tasks | Switch | Before p50 | After p50 | Before max | After max | Under 16 ms before → after |
|---:|---|---:|---:|---:|---:|---:|
| 10,000 | List → Board | 3.40 | 5.38 | 7.73 | 6.95 | 30 → 30 |
| 10,000 | Board → Matrix | 3.48 | 6.15 | 6.10 | 8.70 | 30 → 30 |
| 10,000 | Matrix → List | 3.95 | 6.11 | 5.82 | 15.04 | 30 → 30 |
| 10,000 | List → Matrix | 3.45 | 6.26 | 4.81 | 16.14 | 30 → 29 |
| 10,000 | Matrix → Board | 3.55 | 6.01 | 7.16 | 9.92 | 30 → 30 |
| 10,000 | Board → List | 3.47 | 5.70 | 6.76 | 8.49 | 30 → 30 |
| 1,000 | List → Board | 3.23 | 5.34 | 6.07 | 11.79 | 30 → 30 |
| 1,000 | Board → Matrix | 3.77 | 6.05 | 6.72 | 10.53 | 30 → 30 |
| 1,000 | Matrix → List | 3.59 | 6.10 | 5.34 | 10.13 | 30 → 30 |
| 1,000 | List → Matrix | 3.84 | 6.14 | 5.68 | 11.02 | 30 → 30 |
| 1,000 | Matrix → Board | 3.33 | 5.89 | 4.36 | 9.84 | 30 → 30 |
| 1,000 | Board → List | 3.47 | 5.76 | 5.50 | 10.02 | 30 → 30 |

Of 360 warm switches, 360 were below 16 ms before and 359 after. All twelve processes released their hosts and models.

Byte-identical PNG pairs included 6/6 List, 6/6 Matrix and 6/6 Board. At most 0.000% of Board pixels differed by more than two levels in any RGB channel.

## Budget checks

10,000 tasks. First openings in launch order were 32.37, 37.3, 29.64 ms before and 28.65, 31.3, 31.31 ms after. 3 of three new launches finished under 50 ms.

1,000 tasks. First openings in launch order were 37.15, 37.22, 33.6 ms before and 28.83, 34.69, 33.19 ms after. 3 of three new launches finished under 50 ms.


# Switching task layouts

## Reproduce

Run `scripts/bench-task-switches.sh 1000 10000` on a Mac with the normal development dependencies. The script builds an optimized Tasks runner and imports synthetic data into temporary libraries. To compare revisions, set `HARU_DENSE_BASELINE` to a previous executable built with the same InteractionBench harness. Set `HARU_DENSE_RUNNER` to reuse an existing build. Each executable opens its own copy of the same seed.

- `HARU_DENSE_SWITCH` sets the number of samples per direction. The default is 30.
- `HARU_DENSE_LAUNCHES=5` repeats the test in five fresh processes per build and alternates which build runs first. The default is one.
- `HARU_DENSE_PROJECT=0` exercises All Tasks instead of the project.
- `HARU_DENSE_CAPTURE=1` saves window captures for all three layouts under build after timing.

## Method

The fixture uses one project, eight sections, long titles, multilingual bodies, two labels per task, priority, planned and due dates, duration, effort and creation dates. All 14 display options are enabled. Missing values and available space determine which chips appear. Board groups by section. Matrix uses its usual task summaries. The inspector is closed in the comparison.

After mounting List, the runner switches to Board, Matrix and List once, then cycles through all six directed transitions. Each sample starts before setting the layout and ends after window layout, display and Core Animation flush. It allows another 50 ms of run-loop time outside each sample. This measures synchronous switch work. It excludes the picker interaction and doesn't measure the exact display presentation timestamp. The harness allows 200 ms after List mounts. The dense benchmark disables the speculative 400 ms preparation timer and checks for an empty Board cache before the first switch. List already has its normal schedule. The app keeps the timer in production.

## Board rendering and property layout

The Board groups small records containing a task ID and an index into a shared immutable task array. Reordering moves these records. A multi-tag task points to the same snapshot from every column. Columns and cards each present one lightweight item to the lazy stack, and only a mounted card looks up the complete task for its controls.

The property renderer builds an ordered sequence of editor descriptions. A Board card renders them directly and skips the List fit and priority wrappers. The flow layout measures the original SwiftUI controls and reuses placement positions while width, spacing and subviews stay the same. This keeps the actual buttons, tooltip triggers, menus, accessibility labels and editing panels on the existing interaction path.

Both runners used the same source snapshot apart from the rendering changes and the same Swift optimization level. Each Board time is the median of five fresh processes per build with alternating order. The main pair measured 30 warm switches per direction. Times are milliseconds.

| Tasks | First Board before → after | First Matrix before → after | Process MiB before → after |
|---:|---:|---:|---:|
| 1,000 | 76.69 → 72.56 | 45.66 → 42.22 | 110.6 → 110.3 |
| 10,000 | 74.13 → 72.14 | 46.23 → 54.99 | 170.7 → 202.6 |

The 10,000-task Board measurements ranged from 72.83 to 79.34 ms before and 65.57 to 76.51 ms after. In the main pair, scheduling and grouping together took 4.19 → 0.54 ms. Both Matrix measurements are single first visits. Footprint was sampled after warm switching.

| Tasks | Switch | Before p50 | After p50 | Before p95 | After p95 | After max | Under 16 ms before → after |
|---:|---|---:|---:|---:|---:|---:|---:|
| 1,000 | List → Board | 5.29 | 5.02 | 7.42 | 9.87 | 9.92 | 30 → 30 |
| 1,000 | Board → Matrix | 5.11 | 4.63 | 7.57 | 8.44 | 8.66 | 30 → 30 |
| 1,000 | Matrix → List | 6.65 | 5.91 | 9.11 | 10.49 | 12.26 | 30 → 30 |
| 1,000 | List → Matrix | 5.64 | 4.69 | 8.74 | 9.07 | 9.97 | 30 → 30 |
| 1,000 | Matrix → Board | 5.55 | 5.00 | 10.25 | 8.71 | 9.48 | 30 → 30 |
| 1,000 | Board → List | 6.57 | 5.75 | 10.16 | 10.51 | 10.78 | 30 → 30 |
| 10,000 | List → Board | 5.19 | 5.29 | 6.46 | 6.07 | 6.10 | 30 → 30 |
| 10,000 | Board → Matrix | 4.79 | 4.92 | 5.88 | 5.91 | 6.06 | 30 → 30 |
| 10,000 | Matrix → List | 5.95 | 6.24 | 6.77 | 7.03 | 8.26 | 30 → 30 |
| 10,000 | List → Matrix | 4.92 | 5.07 | 6.12 | 5.82 | 5.87 | 30 → 30 |
| 10,000 | Matrix → Board | 5.45 | 5.54 | 7.57 | 6.91 | 7.56 | 30 → 30 |
| 10,000 | Board → List | 6.00 | 5.76 | 7.10 | 7.49 | 7.65 | 30 → 30 |

Of 360 warm switches, 360 finished under 16 ms before and 360 after. Each row has 30 samples.

The uncached Board missed 50 ms in every run. The 10,000-task timing ranges overlap. The memory added during first Board opening fell from 26.4 to 14.8 MiB in the main pair. Whole-process footprint varied with launch and sample timing. The 10,000-task median across all five processes was 219.7 → 211.0 MiB, including four runs with shorter warm cycles. All 20 processes released their hosts and models.

All six layout captures matched byte for byte. Workflow tests cover multi-tag membership, rank order and task lookup across changed snapshots. The iPhone target was type-checked only.

A separate diagnostic with scrolling removed and only the visible cards mounted took 58.53 and 59.58 ms. A native AppKit property-button prototype changed wrapping and was slower. Neither experiment is in the app. The shipped code still uses SwiftUI scrolling and interactive controls.

## Previous pass on initial card controls

On macOS, property chips, card titles, completion buttons and creation dates register a native tooltip region on first hover. The pointer router sends the first movement to the new region after layout and discards the pending point on cancellation. A timestamp tooltip formats its full date only when needed. The chips use one SwiftUI view type regardless of which editor opens. The editor factory still captures the current row and builds its panel on demand. The first frame includes the original SwiftUI buttons, labels, layout, drag sources, drop targets and context menus.

Both runners used Swift `-O` with the same source snapshot apart from these UI changes. Each Board figure below is the median of five fresh processes, alternating which build ran first. The main pair ran 30 warm switches per direction. Four extra pairs per size supplied first visits only. All times are milliseconds.

| Tasks | First Board before → after | First Matrix before → after | Process MiB before → after |
|---:|---:|---:|---:|
| 1,000 | 78.87 → 66.39 | 44.05 → 38.54 | 116.5 → 111.7 |
| 10,000 | 87.46 → 73.75 | 43.43 → 44.80 | 225.8 → 227.9 |

The 10,000-task Board measurements ranged from 81.56 to 94.85 ms before and 69.15 to 75.58 ms after. In the main pair, scheduling and grouping together took 4.06 → 4.15 ms. Both Matrix measurements are single first visits. Footprint was sampled after warm switching.

| Tasks | Switch | Before p50 | After p50 | Before p95 | After p95 | After max | Under 16 ms before → after |
|---:|---|---:|---:|---:|---:|---:|---:|
| 1,000 | List → Board | 4.75 | 5.64 | 5.78 | 6.58 | 7.00 | 30 → 30 |
| 1,000 | Board → Matrix | 4.53 | 5.07 | 7.36 | 5.63 | 5.99 | 30 → 30 |
| 1,000 | Matrix → List | 7.27 | 5.84 | 8.36 | 7.19 | 7.71 | 30 → 30 |
| 1,000 | List → Matrix | 4.86 | 4.55 | 5.92 | 5.34 | 11.42 | 30 → 30 |
| 1,000 | Matrix → Board | 4.50 | 5.60 | 5.29 | 9.09 | 10.01 | 30 → 30 |
| 1,000 | Board → List | 6.89 | 6.61 | 8.05 | 7.86 | 9.38 | 30 → 30 |
| 10,000 | List → Board | 4.97 | 3.96 | 5.82 | 4.44 | 5.07 | 30 → 30 |
| 10,000 | Board → Matrix | 4.94 | 4.25 | 5.75 | 5.35 | 5.58 | 30 → 30 |
| 10,000 | Matrix → List | 7.55 | 6.07 | 8.51 | 6.42 | 6.63 | 30 → 30 |
| 10,000 | List → Matrix | 5.14 | 4.41 | 6.37 | 4.85 | 5.08 | 30 → 30 |
| 10,000 | Matrix → Board | 4.85 | 3.96 | 5.80 | 4.62 | 5.01 | 30 → 30 |
| 10,000 | Board → List | 7.47 | 5.80 | 8.47 | 6.18 | 6.57 | 30 → 30 |

Of 360 warm switches, 360 finished under 16 ms before and 360 after. Each row has 30 samples.

The first Board opening remains above 50 ms. A separate diagnostic with 10,000 tasks measured 91–94 ms for full cards, 57–61 ms with equal-height empty space in place of the properties and 43–48 ms for blank card slots. The diagnostics were run under different machine load and are excluded from the table. They show why optimizing only property controls is unlikely to meet the target. Most synchronous time was spent inside SwiftUI layout.

All 20 processes released their window host and model. All three 10,000-task captures matched byte for byte. At 1,000 tasks the only image difference was a hover highlight on one Board date chip. The hover regression checks first entry after lazy registration, scroll cancellation, stationary remount and re-entry.

The ad hoc Mac Tasks build in `scripts/build.sh` now uses `-O` unless `CONFIGURATION=Debug` or `HARU_DIAGNOSTIC=1`. The comparison above uses the same compiler optimization on both sides. The Xcode schemes are unchanged.

## Previous pass on SwiftUI mounting and warm visibility

On macOS each layout now owns its first mount. Opening Board or Matrix leaves the mounted List builder alone. When a layout has already opened, only a small visibility modifier needs to check which layout is active. It switches opacity, input and accessibility together. Keyboard focus stays local to the table. Memory pressure advances a generation counter, so the active layout stays in place and the others unmount until requested again.

Board now gives the lazy stack a single lightweight view per card. This avoids evaluating the whole card builder when the stack checks its structure. The first frame still uses the actual text, property controls, menus and drag targets. There is no placeholder frame or change to the benchmark timer.

The following comparison uses the previous schedule and grouping optimizations in both executables. The builds share a snapshot of the surrounding app code to isolate this change from concurrent edits. Times are milliseconds. Each size uses the same seed for both builds. The 10,000-task Board figure is the median of ten fresh processes per build, alternating order after the main pair.

| Tasks | First Board before → after | First Matrix before → after | Process MiB before → after |
|---:|---:|---:|---:|
| 1,000 | 99.98 → 87.28 | 56.02 → 46.14 | 110.3 → 110.4 |
| 10,000 | 99.47 → 95.67 | 65.15 → 52.98 | 166.8 → 177.9 |

The 10,000-task Board measurements ranged from 94.39 to 114.19 ms before and 91.69 to 123.27 ms after. In the main pair, scheduling and grouping together took 4.28 → 5.04 ms. The 1,000-task Board and both Matrix measurements are single first visits. Footprint was sampled after warm switching.

| Tasks | Switch | Before p50 | After p50 | Before p95 | After p95 | After max | Under 16 ms before → after |
|---:|---|---:|---:|---:|---:|---:|---:|
| 1,000 | List → Board | 13.59 | 5.54 | 16.82 | 8.37 | 9.56 | 27 → 30 |
| 1,000 | Board → Matrix | 13.40 | 5.50 | 16.98 | 8.25 | 8.25 | 26 → 30 |
| 1,000 | Matrix → List | 7.54 | 7.76 | 11.22 | 10.77 | 12.46 | 30 → 30 |
| 1,000 | List → Matrix | 5.39 | 5.76 | 7.85 | 6.88 | 7.34 | 30 → 30 |
| 1,000 | Matrix → Board | 5.25 | 5.34 | 10.00 | 7.21 | 7.63 | 30 → 30 |
| 1,000 | Board → List | 7.68 | 7.75 | 10.45 | 10.59 | 10.83 | 30 → 30 |
| 10,000 | List → Board | 13.86 | 5.36 | 18.15 | 8.48 | 9.17 | 25 → 30 |
| 10,000 | Board → Matrix | 14.06 | 5.21 | 18.59 | 7.24 | 8.42 | 24 → 30 |
| 10,000 | Matrix → List | 7.81 | 7.92 | 9.87 | 10.12 | 10.68 | 30 → 30 |
| 10,000 | List → Matrix | 5.95 | 5.69 | 6.73 | 7.25 | 7.52 | 30 → 30 |
| 10,000 | Matrix → Board | 5.27 | 5.22 | 7.61 | 6.67 | 7.75 | 30 → 30 |
| 10,000 | Board → List | 7.72 | 7.56 | 9.73 | 9.74 | 10.76 | 30 → 30 |

Of 360 warm switches, 342 finished under 16 ms before and 360 after. Each row has 30 samples.

The warm run met the 16 ms target in every direction. The uncached Board missed 50 ms in every process. Its before and after ranges overlap substantially. This Mac also had concurrent builds and simulator activity during the investigation. Compare the paired builds within this run, since absolute times vary across sessions.

All 22 processes released their hosting view and model. Board and Matrix captures matched byte for byte at both sizes. The 10,000-task List also matched. The only changed pixels at 1,000 tasks were the hover background of one Todo chip. An experimental batched property renderer changed wrapping and was excluded.

## Previous pass on uncached Board and warm switches

The control includes the earlier retained layouts. The new build reuses List’s schedule when the wider Board query cannot change membership or order. It falls back to the full query for cases such as omitted completed tasks and potentially different parent trees. Board groups the rows in one pass, skips sorting unranked buckets and builds its first frame with actual cards. The Mac window observes which pane to show. Only the layout controls and surfaces need to distinguish List, Board and Matrix. The Display button stays mounted and creates its popover when opened. In Matrix it occupies no space and cannot receive input.

The matched builds use the same local libraries, Swift optimization flags, benchmark harness and surrounding app code, including concurrent drag changes. For each size they use independent copies of one seed. The 10,000-task control runs first and the 1,000-task control runs second. Warm figures use 30 switches in each direction. Four extra pairs of fresh processes give five first visits per build for 10,000 tasks. All times are milliseconds.

| Tasks | First Board before → after | First Matrix before → after | Process MiB before → after |
|---:|---:|---:|---:|
| 1,000 | 95.63 → 74.24 | 55.01 → 62.02 | 109.3 → 112.7 |
| 10,000 | 131.70 → 80.67 | 66.74 → 60.47 | 165.5 → 170.2 |

The 10,000-task Board measurements ranged from 129.35 to 157.80 ms before and 79.04 to 112.31 ms after. In the main pair, scheduling and grouping together took 52.16 → 4.20 ms. The 1,000-task Board and both Matrix measurements are single first visits. Footprint was sampled after warm switching.

| Tasks | Switch | Before p50 | After p50 | Before p95 | After p95 | After max | Under 16 ms before → after |
|---:|---|---:|---:|---:|---:|---:|---:|
| 1,000 | List → Board | 21.87 | 15.81 | 25.56 | 18.53 | 19.06 | 0 → 16 |
| 1,000 | Board → Matrix | 17.41 | 13.80 | 19.97 | 17.44 | 17.89 | 0 → 28 |
| 1,000 | Matrix → List | 19.55 | 14.26 | 21.09 | 15.65 | 16.60 | 0 → 29 |
| 1,000 | List → Matrix | 19.92 | 16.31 | 21.50 | 17.26 | 17.84 | 0 → 13 |
| 1,000 | Matrix → Board | 18.52 | 13.23 | 20.93 | 15.17 | 16.13 | 0 → 29 |
| 1,000 | Board → List | 19.52 | 10.99 | 20.83 | 14.65 | 15.16 | 0 → 30 |
| 10,000 | List → Board | 22.02 | 18.01 | 24.47 | 21.39 | 23.48 | 0 → 5 |
| 10,000 | Board → Matrix | 17.62 | 14.87 | 27.07 | 17.53 | 19.93 | 0 → 22 |
| 10,000 | Matrix → List | 19.36 | 8.29 | 20.73 | 9.21 | 9.27 | 0 → 30 |
| 10,000 | List → Matrix | 20.28 | 6.34 | 25.50 | 7.83 | 11.20 | 0 → 30 |
| 10,000 | Matrix → Board | 18.75 | 6.37 | 22.21 | 9.95 | 11.20 | 0 → 30 |
| 10,000 | Board → List | 19.72 | 12.90 | 23.37 | 14.64 | 15.01 | 0 → 30 |

Of 360 warm switches, 0 finished under 16 ms before and 292 after. Each row has 30 samples.

The app updates the selected layout in memory immediately. It publishes that preference to UserDefaults on the next main queue turn to keep the resulting notifications out of the switch. Preferences are readable across instances in the meantime. An immediate reset or a later display change supersedes a queued write. The switch timer excludes the deferred write. Abrupt termination before the next turn could lose the last layout choice.

Across three runs of the optimized build on these seeds, 356, 292 and 308 of 360 switches finished under 16 ms (956 of 1,080 overall, 88.5%). The table above uses the middle run with the paired control. At 10,000 tasks, List → Board had medians of 12.45, 18.01 and 17.12 ms. The first run included a second Board projection during warm switching and a 110 ms worst case. The app still releases inactive surfaces under memory pressure. The measured results do not establish a 16 ms ceiling.

The six matched captures were byte-identical. They check the starting viewport. All 12 matched processes released their host and model. Mac workflows covered ranks, completed cards absent from List, filters, navigation, pane sharing, persistence ordering, reset, selection, undo and Matrix moves. The iPhone target passed a type-check. These measurements cover the Mac with the inspector closed and a single project of open tasks. A different scope, time-dependent filter or archive rule can still require a separate schedule. The first visible cards and their interactive controls account for most of the remaining cold cost.

## Earlier results from retaining layouts

Local optimized macOS 27.2.1 runs, 30 samples per direction per build and size. Timing values are milliseconds. The comparison used isolated source snapshots from this working tree and the same benchmark harness and linked libraries. Other development and builds were active on this machine. Small differences between runs can reflect machine load. The 1,000-task control ran first and the 10,000-task control ran last. Both builds released the window host and model after teardown.

### 1,000 tasks

| Switch | Before p50 | After p50 | Before p95 | After p95 | After max |
|---|---:|---:|---:|---:|---:|
| List → Board | 234.3 | 20.2 | 312.7 | 27.7 | 30.3 |
| Board → Matrix | 104.6 | 17.4 | 154.1 | 21.5 | 32.5 |
| Matrix → List | 146.1 | 19.6 | 190.1 | 25.9 | 34.0 |
| List → Matrix | 63.9 | 17.8 | 78.5 | 20.5 | 22.8 |
| Matrix → Board | 222.0 | 19.3 | 273.7 | 23.4 | 24.4 |
| Board → List | 194.6 | 20.2 | 246.9 | 23.6 | 24.4 |

The first switch into Board took 259.0 → 141.7 ms and the first switch into Matrix took 105.1 → 68.3 ms. Process footprint after the warm sequence was 103.2 → 118.6 MiB.

### 10,000 tasks

| Switch | Before p50 | After p50 | Before p95 | After p95 | After max |
|---|---:|---:|---:|---:|---:|
| List → Board | 246.9 | 19.5 | 381.0 | 23.8 | 25.1 |
| Board → Matrix | 115.2 | 17.0 | 136.0 | 23.4 | 27.7 |
| Matrix → List | 153.6 | 19.5 | 197.6 | 24.8 | 26.0 |
| List → Matrix | 76.9 | 17.5 | 93.7 | 19.9 | 20.2 |
| Matrix → Board | 249.7 | 19.1 | 279.0 | 23.3 | 24.0 |
| Board → List | 199.8 | 19.7 | 289.4 | 23.0 | 23.2 |

The first switch into Board took 332.8 → 219.8 ms and the first switch into Matrix took 138.8 → 72.4 ms. Process footprint after the warm sequence was 213.3 → 167.1 MiB.

### Earlier validation and tradeoffs

The six window captures after warm switching were byte-identical across builds for the same seeds. This checks the visible content at the starting scroll position. The workflow suite also exercises filtering, changing ranks, selection, completion, matrix moves, undo, saved views, and split panes. iPhone verification was a source type-check.

The app retains visited surfaces for one destination per pane. It discards inactive surfaces under memory pressure. The native list stops updating its hidden table, and Board checks whether its inputs changed when it returns. Matrix previews bypass the normal cache. Changes to tasks, filters or time-sensitive rules can still require a full projection. Board's scheduling request can run in the background after 400 ms of idle time. The first uncached visit can still run it synchronously.

In a separate 15-sample test, wrapping Board and Matrix in independent AppKit hosting views reduced some medians by 1–3 ms but did not consistently improve p95. With 10,000 tasks, process footprint at the end was 204 MiB versus 166 MiB in the shared SwiftUI hierarchy. Keeping the shared hierarchy also preserves the existing environment for menus, focus, popovers and drag targets. The Mac list continues to use NSTableView.

The follow-up measures the share of individual warm switches below 16 ms. Check cold entry, footprint and teardown separately.

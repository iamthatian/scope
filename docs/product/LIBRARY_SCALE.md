# Large-library macOS benchmarks

[Follow-up results after the fixes](LIBRARY_SCALE_AFTER.md) cover the same workloads through 100K records.

The three apps slow down in different places. Notes can spend over a minute locating a selection in the index, Tasks rebuilds its schedule during navigation, and Journal spends more time updating its sidebar as both dimensions grow.

[Measurements by action](library-scale.csv) include elapsed milliseconds through forced layout, display and Core Animation flush. The CPU column includes a further 17 ms event-loop interval. Peak memory is sampled process footprint, including caches and earlier actions, not allocations attributed to one view. Load includes model initialization. Mount starts after loading. Graph timings cover the initial request only, not a settled graph.

## Repeated navigation

At 100K, a fresh process alternated between the first group and All 20 times. Each row combines both directions. All three released the host and model. Tasks includes descendants, so it returned more records than the other apps.

| App | Median | p95 | Worst | Sampled peak |
| --- | ---: | ---: | ---: | ---: |
| Tasks | 6,764 ms | 8,131 ms | 10,024 ms | 1,237 MiB |
| Notes | 455 ms | 540 ms | 606 ms | 585 MiB |
| Journal | 169 ms | 212 ms | 238 ms | 413 MiB |

## Scaling by action

Each row shows milliseconds. Group and tag are single openings with 16 groups and 16 tags. Record is the median of the first six selections. Wide record repeats that test with 1,024 groups and 1,024 tags. The first six records are near the start of the list. Split switch is a different workload, navigating to distant notes or alternating Tasks scopes.

| App | Records | Group | Tag | Record | Wide record | Split open | Split switch |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Tasks | 1K | 275 | 311 | 74 | 7,637 | 237 | 71 |
| Tasks | 10K | 696 | 779 | 68 | 5,494 | 491 | 476 |
| Tasks | 50K | 2,821 | 3,306 | 150 | 4,611 | 2,826 | 2,623 |
| Tasks | 100K | 8,316 | 9,673 | 243 | 5,684 | 6,656 | 6,262 |
| Notes | 1K | 50 | 38 | 30 | 130 | 80 | 230 |
| Notes | 10K | 108 | 161 | 46 | 143 | 343 | 2,794 |
| Notes | 50K | 266 | 550 | 46 | 133 | 937 | 20,511 |
| Notes | 100K | 1,494 | 1,664 | 55 | 148 | 2,083 | 63,293 |
| Journal | 1K | 98 | 94 | 56 | 1,020 | — | — |
| Journal | 10K | 85 | 137 | 58 | 1,465 | — | — |
| Journal | 50K | 152 | 482 | 122 | 1,954 | — | — |
| Journal | 100K | 177 | 923 | 200 | 3,913 | — | — |

## Opening views at 100K

The first switch to each layout is shown below. Tasks and Journal used the combined run. Notes used a fresh process because the combined run aborted. Overview starts inside an already-open project. The List action in Tasks follows a separate 7.61 s return from the portfolio. The whiteboard figure averages opening and closing.

| App | View | Elapsed |
| --- | --- | ---: |
| Tasks | Calendar | 17,769 ms |
| Tasks | Timeline | 8,696 ms |
| Tasks | Projects | 8,426 ms |
| Tasks | Board | 5,757 ms |
| Tasks | Matrix | 2,938 ms |
| Tasks | List | 1,708 ms |
| Tasks | Overview | 363 ms |
| Journal | Calendar | 1,207 ms |
| Journal | Media | 425 ms |
| Journal | Timeline | 311 ms |
| Journal | Maps | 276 ms |
| Notes | Whiteboard toggle | 170 ms |
| Notes | Gallery | 57 ms |
| Notes | List | 38 ms |

In the 16-group runs, median main-list scroll steps took 42.94 ms in Tasks, 32.81 ms in Journal and 8.89 ms in Notes. A single 60 Hz frame lasts 16.67 ms. These timings measure application work and cannot establish actual frame rates.

| Split interaction at 100K | Tasks | Notes |
| --- | ---: | ---: |
| Open | 6,656 ms | 2,083 ms |
| Switch | 6,262 ms | 63,293 ms |
| Move divider | 104 ms | 24 ms |
| Scroll left | 24 ms | 4 ms |
| Scroll right | 23 ms | 4 ms |
| Resize window | 158 ms | 362 ms |
| Close | 248 ms | 49,862 ms |

## What the controls tell us

- **Notes.** On the same 10K store and build, a split test with the index visible jumped from row 568 to rows 9,655 through 9,652. Median switch time was 2,829 ms with a 531 MiB footprint increase. Hiding the index before the same jumps gave 57 ms and a 10 MiB increase. At 100K, the hidden-index follow-up on a copy of the original store took 52 and 77 ms across two sets of four switches. That follow-up used a rebuilt runner and a fresh process. The 10K pair is the cleaner comparison.
- **Notes failure.** The 100K combined run reached 5,846 MiB after closing the split, then aborted entering Gallery. At 50K, Gallery took 63.89 s after split close and returning to List aborted. Both crash reports show an AttributeGraph precondition failure in table growth (SIGABRT, status -6). The watchdog did not cause it. Gallery opened in 57 ms in a fresh process on the same 100K store and 42 ms on a separate 50K fixture. Regression tests should include the entire sequence. A standalone gallery timing would miss the failure.
- **Tasks teardown.** Both 50K and 100K combined runs released the window host but still held the model after one second, triggering the harness assertion (status -5). The 100K layouts-only run and a fresh Graph-only run released both. Test the full navigation sequence with a longer observation window before calling this a leak. The 100K Graph-only request took 540 ms through flush.
- **Fixture cost.** While importing tasks, 266 of 338 main-thread samples were under check_edges. [Nested project validation](../../crates/haru-storage/src/transaction.rs) reads and decodes the entire table for each new child project. The scale seeder now inserts groups before records. Seeding times are excluded from interaction measurements.

## What to fix first

1. **Notes selection and list restoration.** At 100K, opening the split picker took 2.08 s. Four switches between long notes had a median of 63.29 s and a maximum of 116.68 s. Sampled footprint rose by 5,104 MiB during those switches. Closing took 49.86 s. In contrast, the left and right editors scrolled in 3.71 and 3.59 ms per step. A 3-second sample during switching placed all 451 main-thread samples in [ListViewport](../../apple/Packages/HaruRendering/Viewport/LibraryViewport.swift) calling SwiftUI scrollTo and resolving the row through ForEachState.firstOffset. A later sample also caught layout work. The [Notes list](../../apple/Apps/Notes/Notes.swift) emits conditional section headings inside the ForEach. Test one stable view per row, separate section headers, and an indexed jump to the selection. Avoid scrolling the index for changes that only affect the secondary editor.
2. **Tasks navigation.** With 100K tasks and 16 lists, Today took 4.72 s, All 8.14 s, a project 8.32 s, a tag 9.67 s and a saved search 9.81 s. Opening a second pane took 6.66 s and switching its scope took 6.26 s at the median. A 5-second navigation sample repeatedly hit [TaskList.recordsChanged](../../apple/Apps/Tasks/Model.swift) from browse and restorePresentation. This rebuilds the schedule over the item array. Coalesce intermediate state changes and reuse projections by generation and scope. Calendar deserves its own pass. It took 17.77 s after split testing and 16.95 s in a separate process, with sampled process footprint above 3 GiB in both.
3. **Tasks list hierarchy.** At just 1K tasks, 1,024 projects and 1,024 tags, mounting took 15.35 s and the first expansion took 3.74 s. During mount, 297 of 530 main-thread samples were in catalog sorting. [The sidebar](../../apple/Apps/Tasks/Tasks.swift) looks up children per row. [Catalog.listChildren](../../apple/Packages/HaruCoreBridge/Models.swift) builds a dictionary from a filtered, sorted catalog on each call. Cache the active records and ordered child lists once per catalog change.
4. **Journal counts.** At 100K, increasing from 16 journals and tags each to 1,024 each raised mount from 0.73 to 9.46 s and median entry opening from 0.20 to 3.91 s. A sample repeatedly hit [JournalSidebar](../../apple/Apps/Journal/Journal.swift), which filters all items once per journal for counts. At 1,024 journals that is up to 102.4 million item checks per full refresh. Compute all counts in one pass and invalidate them on changes to membership or trash state.

## Animation Hitches

Separate Instruments recordings at 1K with 16 groups and 16 tags captured stalls while mounting and alternating group and All. The table uses the hitches schema filtered to the launched process. Recording lengths differed, so compare durations with caution and do not compare counts as rates. Journal was stopped early. The shorter initial Tasks capture yielded no samples and was replaced with a 40-action recording.

| App | Recorded hitches | Median duration | p95 duration |
| --- | ---: | ---: | ---: |
| Tasks | 55 | 167 ms | 283 ms |
| Notes | 226 | 75 ms | 108 ms |
| Journal | 272 | 33 ms | 67 ms |

## How to repeat

Run from the repository root in a logged-in macOS desktop session. The combined Notes sequence can hang or crash the benchmark process and consume several GiB. Use separate phases for routine measurements. Use the combined run to reproduce the failures.

```sh
HARU_SCALE=1 scripts/bench-views.sh
python3 scripts/bench-scale.py --groups 16 --rounds 1 --blocks 0 --phases all --out build/scale/base
python3 scripts/bench-scale.py --groups 1024 --rounds 1 --phases nav --out build/scale/wide
python3 scripts/bench-scale.py --counts 1000 --groups 16 --phases endurance --out build/scale/endurance
python3 scripts/bench-scale.py --apps Notes --counts 100000 --groups 16 --phases split --hide-index --out build/scale/control
python3 scripts/bench-scale.py --counts 100000 --groups 16 --phases endurance --blocks 1 --out build/scale/large-repeat
python3 scripts/scale-results.py build/scale/{base,wide,endurance,control,large-repeat} > build/scale/results.csv
```

The driver uses disposable stores. Run individual phases in fresh processes to isolate a particular view. The default watchdog stops a process after 600 seconds or a sampled resident size above 6 GiB. These are different from physical footprint. A nonzero status applies to the whole process. A row without a timing means the action began but did not finish before the process stopped. Never interpret a missing timing as zero.

## Reading the CSV

The run column identifies the experiment. Base and wide form the main sweep. Replay includes the replacement 10K Tasks run, the 10K–100K Tasks hierarchy tests and a separate 100K layouts pass. The large Tasks hierarchies used records from the original synthetic Tasks store reassigned to the expanded catalog, imported in two transactions through the native bridge. The runner now uses that import order directly. The original 10K Tasks tests restored a split from another process and were excluded. The driver now gives each launch a distinct executable name to isolate preferences.

Pilot repeats the 1K sequence. Isolated opens views or Graph separately. Visible and hidden are the paired 10K Notes runs. Control contains the rebuilt 100K Notes runner, with the index hidden only for the split phase. Endurance and large-repeat are the navigation loops. The latter also contains the isolated Tasks Graph check. Use the isolated or control Notes runs for whiteboard timings because the original combined sequence could toggle a board on an unselected note. In the original runner, a second split round could end at the picker. The updated runner reselects the first long note before reopening.

## Scope and limitations

- Optimized Swift and release Rust on macOS 27.2.1 on an Apple silicon Mac with 48 GiB of memory. The runner mounts the actual SwiftUI root at 1,560 × 730 points and invokes model actions, AppKit scrolling and resizing. Physical input and presentation latency are outside this measurement.
- Each store contains the indicated total records, including a trash subset, one saved search and equal numbers of groups and tags. Every seventh item is unassigned. Tasks mix dated, open, completed and canceled items with one habit. The hierarchy uses chains four levels deep. Notes has nested folder paths, Tasks has disclosure controls, and journals are flat. Journal has no split editor. Its history toggle is a separate model action. Media and Maps have no photos or pins. Notes has 24 long documents, the others are short. UUIDs and times vary across seeds, so selected positions and costs can vary.
- Most layout and sidebar openings are single observations. For small repeated samples the nearest-rank p95 is the maximum. Each scroll group contains eight steps, record opening six selections and split switching four changes. Notes switches documents while Tasks switches scopes. The 1K pilot repeats layout and navigation actions. The endurance run alternates group and All 200 times in ten blocks, without a deliberate pause beyond event processing. All three released the host and model after endurance. This is not a leak test at 100K.
- Builds, other benchmark processes and profiling overlapped parts of this sweep. Use the scale and profiles to prioritize investigation. Small differences need a quiet serial rerun. The captured stacks identify work on the sampled thread, not a percentage of the whole run.

# Large-library performance, second follow-up

[Previous results](LIBRARY_SCALE_AFTER.md) · [Current measurements](library-scale-next.csv) · [Action-by-action comparison](library-scale-next-comparison.csv) · [Original baseline](LIBRARY_SCALE.md)

All 45 runs finished and released the window host and model. The 595 paired comparisons show faster repeated navigation at 100K in all three apps. Tasks split switches and the slowest animation hitches still need work.

## What changed

**Tasks.** The initial navigation sample showed 985 of 1,181 main-thread layout samples under SwiftUI’s ForEachChild update, including array comparisons. Each line carried the entire section for drop handling. Sections now share immutable row storage. The model reuses summaries and focus lookup until items or collections change, skips unnecessary row filtering, and keeps an exact, generation-checked All schedule alongside the two recent queries. Split libraries share the owner's revision. Local edits invalidate reuse.

A concurrent change introduced an AppKit table while this work was underway. The primary Tasks numbers include that implementation. An intermediate SwiftUI build with the model changes measured a 508 ms median and a 623 ms p95 for the 100K alternating run. The AppKit snapshot measured 216 and 268 ms. Concurrent workload differed, so this is an integration result and cannot isolate the contribution of a single patch. Subsequent working-tree changes to table reuse and the fold animation are outside the snapshot.

**Notes.** The loaded order is shared by All and the most recently used folder. The Pinned shortcut reads the flag on loaded notes. Combined searches still use storage. Each visible row receives the two heading IDs without retaining the full list for its menu. The 50K and 100K split → Gallery → List regression sequences still complete.

**Journal.** The Calendar grid groups dates only in the displayed interval and the selected day. An SQLite expression index narrows the report query before decoding entries. The model still applies the exact local-midnight boundaries. Creating the index has a one-time cost on an existing database that a freshly seeded library does not measure. The timeline reuses adjacent month boundaries and the unfiltered chronological order.

**All three apps.** Trash now indexes standalone rows and container counts in one pass, and uses the same sorted entries for the header, results, day groups and selection controls. Changes to the records or catalog discard the index.

## Navigation by library size

Times are milliseconds, previous pass → current pass. Group and tag are single openings. Record is the median of six selections near the start of the list. Wide runs have 1,024 groups and tags each, up from 16. Split switching covers four distant selections in Notes and four scope changes in Tasks. Journal has no split editor.

| App | Records | Group | Tag | Record | Wide mount | Wide record | Split switch |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Tasks | 1K | 200 → 94 | 151 → 92 | 55 → 32 | 593 → 389 | 132 → 83 | 15 → 78 |
| Tasks | 10K | 112 → 114 | 123 → 141 | 57 → 37 | 426 → 488 | 138 → 104 | 30 → 174 |
| Tasks | 50K | 203 → 182 | 182 → 171 | 84 → 48 | 648 → 627 | 171 → 105 | 67 → 129 |
| Tasks | 100K | 362 → 327 | 237 → 213 | 229 → 78 | 844 → 534 | 270 → 119 | 144 → 206 |
| Notes | 1K | 72 → 68 | 41 → 38 | 52 → 46 | 385 → 469 | 109 → 113 | 74 → 74 |
| Notes | 10K | 77 → 73 | 70 → 77 | 47 → 52 | 390 → 518 | 115 → 110 | 85 → 79 |
| Notes | 50K | 91 → 87 | 95 → 92 | 52 → 49 | 376 → 418 | 113 → 112 | 120 → 114 |
| Notes | 100K | 103 → 77 | 84 → 51 | 53 → 41 | 412 → 459 | 111 → 109 | 153 → 140 |
| Journal | 1K | 53 → 54 | 40 → 46 | 42 → 42 | 255 → 193 | 79 → 54 | — |
| Journal | 10K | 54 → 77 | 61 → 66 | 45 → 38 | 247 → 183 | 78 → 66 | — |
| Journal | 50K | 69 → 74 | 52 → 56 | 41 → 39 | 338 → 191 | 79 → 76 | — |
| Journal | 100K | 82 → 78 | 59 → 62 | 43 → 47 | 377 → 200 | 78 → 77 | — |

## Repeated group and All navigation at 100K

Each app made 20 alternating changes in a fresh process. Times include both directions.

| App | Median ms | p95 ms | Worst ms | Peak MiB |
| --- | ---: | ---: | ---: | ---: |
| Tasks | 333 → 216 | 1,920 → 268 | 3,218 → 427 | 988 → 825 |
| Notes | 97 → 61 | 115 → 78 | 116 → 81 | 282 → 234 |
| Journal | 107 → 49 | 158 → 60 | 178 → 71 | 416 → 390 |

## Individual interactions at 100K

Times in milliseconds. A dash means unavailable or inapplicable. Graph measures the initial request through display flush. Background layout may still be running.

| Action | Tasks | Notes | Journal |
| --- | ---: | ---: | ---: |
| load | 2,955 → 2,327 | 1,752 → 1,926 | 977 → 2,051 |
| mount | 496 → 449 | 281 → 402 | 350 → 290 |
| sidebar scroll | — | 5 → 6 | 5 → 7 |
| list scroll | 21 → 26 | 7 → 7 | 7 → 9 |
| pinned | — | 682 → 69 | — |
| saved | 264 → 127 | 87 → 48 | 54 → 52 |
| Trash | 1,009 → 233 | 671 → 156 | 718 → 187 |
| return all | 1,701 → 188 | 395 → 89 | 475 → 153 |
| history toggle | — | — | 15 → 15 |
| split open | 380 → 263 | 126 → 152 | — |
| split switch | 144 → 206 | 153 → 140 | — |
| divider | 100 → 122 | 23 → 23 | — |
| left scroll | 19 → 17 | 4 → 3 | — |
| right scroll | 18 → 15 | 3 → 3 | — |
| split resize | 96 → 114 | 30 → 49 | — |
| split close | 136 → 149 | 91 → 86 | — |
| gallery | — | 33 → 50 | — |
| List (Notes) | — | 47 → 42 | — |
| whiteboard | — | 90 → 232 | — |
| Board | 1,283 → 1,110 | — | — |
| Matrix | 233 → 157 | — | — |
| Calendar | 749 → 450 | — | 795 → 202 |
| Timeline | 762 → 578 | — | 143 → 89 |
| Projects | 1,032 → 291 | — | — |
| Overview | 282 → 105 | — | — |
| portfolio return | 774 → 419 | — | — |
| List (Tasks) | 611 → 445 | — | — |
| Media | — | — | 240 → 175 |
| Maps | — | — | 55 → 53 |
| graph | 171 → 124 | 82 → 129 | — |
| Isolated gallery | — | 37 → 45 | — |
| Isolated list | — | 44 → 49 | — |
| Isolated whiteboard | — | 88 → 137 | — |

## Where time remains

- **Tasks split switching regressed at all four sizes.** At 10K the four-switch median rose from 30 to 174 ms. At 100K the median rose from 144 to 206 ms, while the worst switch went from 281 to 272 ms. Main-list scroll work at 100K rose from 20.91 to 26.01 ms per step. The wide sidebar improved from 22.60 to 12.66 ms at the median but its slowest step rose from 41 to 67 ms. With 16 projects there was no scrollable sidebar, so that row is blank. Board still took 1.11 seconds to open.
- **Notes** mounted more slowly in all four wide runs. At 100K the combined whiteboard toggle rose from 90 to 232 ms. The isolated first toggle also rose, from 88 to 137 ms. A follow-up 1K navigation sample put 499 of 509 main-thread layout samples under NSHostingView layout. Lazy stack measurement and SwiftUI dependency updates remain candidates for further work.
- **Journal** took 2.05 seconds to load at 100K in the combined run, up from 977 ms. The separate endurance process loaded in 1.14 seconds versus 1.04 seconds. The increase varied considerably by launch. History toggles stayed close to 15 ms.
- Across ten 20-switch blocks at 1K, the median of block medians changed from 192 to 96 ms for Tasks, 62 to 63 ms for Notes and 38 to 35 ms for Journal. A 60 Hz frame lasts 16.67 ms. All three still have visible stalls.

## Animation hitches

[Event durations](library-scale-hitches.csv) use the Instruments Animation Hitches table for the launched process. The previous recordings varied in length. Disk pressure limited the new recordings to seven seconds, so the comparison below includes only events that started and ended within the first seven seconds of each recording. This includes launch, mount and repeated navigation at 1K with 16 groups. Faster runs can complete more actions within the same time. Counts are sample sizes, and overlapping events should not be summed as stalled time. The p95 uses nearest rank.

| App | Samples | Median ms | p95 ms | Worst ms |
| --- | ---: | ---: | ---: | ---: |
| Tasks | 38 → 32 | 154 → 121 | 217 → 275 | 575 → 483 |
| Notes | 80 → 46 | 46 → 58 | 75 → 108 | 367 → 425 |
| Journal | 98 → 161 | 33 → 17 | 50 → 33 | 392 → 158 |

The [hitch comparison script](../../scripts/scale-hitches.py) takes two directories of xctrace XML exports for the hitches schema, named by app, for example `Journal-hitches.xml`. It prefers the extended `-hitches-long.xml` capture when present and retains `-hitches-repeat.xml` as a separate trial.

The Notes repeat ran after the scale suites and test builds had finished. Across 61 qualifying events the median was 58 ms, p95 was 83 ms and the longest hitch was 533 ms. Both Notes captures had higher p95 than the previous seven-second window. Tasks also had worse p95 despite the improvement in median hitch duration. Only Journal improved on both measures. These short samples do not establish an application-wide hitch rate.

## Verification and limits

The optimized macOS suite used the [same fixture and interaction definitions](LIBRARY_SCALE.md), with 1K, 10K, 50K and 100K total records, 16 or 1,024 groups and tags each, and disposable stores. The macOS builds used snapshots to avoid concurrent source edits. The Journal binary includes the native date index. Notes was built before that Journal-only change. Builds, seeding and profiling overlapped some of the trials. These measurements cover synthetic actions through forced layout, display and flush. They do not measure input-to-photon latency. Most single opens have one observation. Graph timings stop at the initial request. Media and Maps use empty media and location fixtures.

The comparison uses the immediately preceding run. Negative median changes mean faster. The separate 1K pilot and Notes visibility controls are available in the raw CSV and excluded from the paired rows. Memory is sampled process footprint. It contains earlier allocations and caches.

The frozen builds passed Tasks workflows, Journal tracking and view-memory checks for all three apps. The Rust storage library passed 35 tests with one ignored, including an indexed versus full-scan comparison across a 23-hour day and a date edit. The Swift checks cover moving an unsaved task between lists with a split open and updating cached Pinned, folder and Trash results after edits.

### Repeat the scale suite

Run in a logged-in macOS session from the repository root. Choose a new output directory.

```sh
export HARU_SCALE_BIN="$PWD/build/recheck/bin"
HARU_SCALE=1 scripts/bench-views.sh
python3 scripts/bench-scale.py --comparison --out build/recheck/next
python3 scripts/bench-scale.py --groups 16 --counts 1000 --phases all --rounds 2 --blocks 0 --out build/recheck/pilot
python3 scripts/bench-scale.py --apps Notes --groups 16 --counts 10000 --phases split --rounds 1 --out build/recheck/visible
python3 scripts/scale-results.py build/recheck/{next,pilot,visible} > build/recheck/results.csv
python3 scripts/compare-scale.py docs/product/library-scale-after.csv build/recheck/results.csv > build/recheck/comparison.csv
```

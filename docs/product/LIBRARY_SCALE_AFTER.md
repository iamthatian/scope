# Large-library performance after the fixes

[Second follow-up with navigation and hitch comparisons](LIBRARY_SCALE_NEXT.md)

The full Notes sequence now completes at 50K and 100K. Both large Tasks runs also pass the original one-second release check. The biggest reductions were in distant Notes selections, scheduling during Tasks navigation, and sidebar work in libraries with 1,024 groups.

[Original report](LIBRARY_SCALE.md) · [Before](library-scale.csv) · [After](library-scale-after.csv) · [Paired actions](library-scale-comparison.csv)

## What changed

- **Notes** now emits one stable row per note, including the optional heading. Gallery has its own lazy grid and switching presentation resets scroll geometry. The model reuses ordering when the sort stays the same. The 100K run jumped from rank 5,679 to 96,551. A separate 1K probe confirmed the visible index scrolled about 81,000 points. At 100K, sampled footprint growth over four split switches fell from 5,104 to 43 MiB. Closing the split fell from 49.86 seconds to 91 ms. Gallery and List then opened in 33 and 47 ms. At 50K they took 45 and 50 ms. In the baseline, Gallery took 63.89 seconds at 50K and List aborted. Gallery itself aborted at 100K.
- **Journal** computes total and per-journal counts in one pass and invalidates them on record changes. The sidebar renders lazily and history navigation avoids rebuilding unchanged rows.
- **Tasks** restores a destination in one step and shares up to two schedules between panes. The key includes the loaded generation and query. Local edits disable reuse until a matching reload. The sidebar shares a project lookup during rendering. Calendar builds long lists lazily. Board reuses grouped cards and Matrix uses the existing record index.
- **Graph teardown** can release the view while a cancelled native request finishes. Only the initial graph request is timed. Passing the release assertion does not establish that the worker or the whole process has freed its memory.
- **Import validation** now shares the project tree during deferred validation and skips subtree scans for new projects before insert. The timed binaries used the frozen native library from before this separate change. Seeding is excluded from all timings. The Rust tests cover maximum depth, deferred checks and moving a subtree.

## Navigation by library size

Times are in milliseconds, before → after. Group and tag are single openings. Record is the median of six selections near the start of the list. Wide runs have 1,024 groups and tags each, up from 16. Split switching covers four distant selections in Notes and four scope changes in Tasks. Journal has no split editor.

| App | Records | Group | Tag | Record | Wide mount | Wide record | Split switch |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Notes | 1K | 50 → 72 | 38 → 41 | 30 → 52 | 396 → 385 | 130 → 109 | 230 → 74 |
| Notes | 10K | 108 → 77 | 161 → 70 | 46 → 47 | 594 → 390 | 143 → 115 | 2,794 → 85 |
| Notes | 50K | 266 → 91 | 550 → 95 | 46 → 52 | 523 → 376 | 133 → 113 | 20,511 → 120 |
| Notes | 100K | 1,494 → 103 | 1,664 → 84 | 55 → 53 | 608 → 412 | 148 → 111 | 63,293 → 153 |
| Tasks | 1K | 275 → 200 | 311 → 151 | 74 → 55 | 15,346 → 593 | 7,637 → 132 | 71 → 15 |
| Tasks | 10K | 696 → 112 | 779 → 123 | 68 → 57 | 12,110 → 426 | 5,494 → 138 | 476 → 30 |
| Tasks | 50K | 2,821 → 203 | 3,306 → 182 | 150 → 84 | 12,388 → 648 | 4,611 → 171 | 2,623 → 67 |
| Tasks | 100K | 8,316 → 362 | 9,673 → 237 | 243 → 229 | 12,085 → 844 | 5,684 → 270 | 6,262 → 144 |
| Journal | 1K | 98 → 53 | 94 → 40 | 56 → 42 | 3,067 → 255 | 1,020 → 79 | — |
| Journal | 10K | 85 → 54 | 137 → 61 | 58 → 45 | 5,255 → 247 | 1,465 → 78 | — |
| Journal | 50K | 152 → 69 | 482 → 52 | 122 → 41 | 5,223 → 338 | 1,954 → 79 | — |
| Journal | 100K | 177 → 82 | 923 → 59 | 200 → 43 | 9,462 → 377 | 3,913 → 78 | — |

## Repeated group and All navigation at 100K

Each app made 20 alternating changes in a fresh process. Times include both directions.

| App | Median ms | p95 ms | Worst ms | Peak MiB |
| --- | ---: | ---: | ---: | ---: |
| Notes | 455 → 97 | 540 → 115 | 606 → 116 | 585 → 282 |
| Tasks | 6,764 → 333 | 8,131 → 1,920 | 10,024 → 3,218 | 1,237 → 988 |
| Journal | 169 → 107 | 212 → 158 | 238 → 178 | 413 → 416 |

## Individual interactions at 100K

Times in milliseconds. A dash means unavailable or inapplicable. The combined Notes run stopped at Gallery in the baseline. The isolated view test gives a separate comparison. Graph measures the initial request through display flush. Background layout may still be running.

| Action | Notes | Tasks | Journal |
| --- | ---: | ---: | ---: |
| load | 2,996 → 1,752 | 6,730 → 2,955 | 1,233 → 977 |
| mount | 651 → 281 | 1,260 → 496 | 731 → 350 |
| list scroll | 9 → 7 | 43 → 21 | 33 → 7 |
| saved | 1,606 → 87 | 9,809 → 264 | 1,237 → 54 |
| Trash | 1,209 → 671 | 4,923 → 1,009 | 1,218 → 718 |
| return all | 916 → 395 | 7,726 → 1,701 | 1,237 → 475 |
| history toggle | — | — | 103 → 15 |
| split open | 2,083 → 126 | 6,656 → 380 | — |
| split switch | 63,293 → 153 | 6,262 → 144 | — |
| divider | 24 → 23 | 104 → 100 | — |
| left scroll | 4 → 4 | 24 → 19 | — |
| right scroll | 4 → 3 | 23 → 18 | — |
| split resize | 362 → 30 | 158 → 96 | — |
| split close | 49,862 → 91 | 248 → 136 | — |
| Gallery (Notes) | — → 33 | — | — |
| List (Notes) | — → 47 | — | — |
| whiteboard | — → 90 | — | — |
| Board | — | 5,757 → 1,283 | — |
| Matrix | — | 2,938 → 233 | — |
| Calendar | — | 17,769 → 749 | 1,207 → 795 |
| Timeline | — | 8,696 → 762 | 311 → 143 |
| Projects | — | 8,426 → 1,032 | — |
| Overview | — | 363 → 282 | — |
| portfolio return | — | 7,615 → 774 | — |
| List (Tasks) | — | 1,708 → 611 | — |
| Media | — | — | 425 → 240 |
| Maps | — | — | 276 → 55 |
| graph | — → 82 | 617 → 171 | — |
| Isolated gallery | 57 → 37 | — | — |
| Isolated list | 38 → 44 | — | — |
| Isolated whiteboard | 170 → 88 | — | — |

## Remaining costs and regressions

- Tasks still has long pauses. At 100K, returning from Trash to All took 1.70 seconds. The 20-switch run had a 333 ms median, a 1.92 second p95 and a 3.22 second maximum. The main list took 20.91 ms per scroll step, above the 16.67 ms budget for 60 Hz. Board and Projects both exceeded one second. The isolated Board passes took 1.16 and 1.55 seconds. Matrix took 226 and 342 ms.
- Small-library Notes results were mixed. At 1K, mount increased from 210 to 337 ms, opening a group from 50 to 72 ms, and opening a record from 30 to 52 ms. At 100K the isolated return to List went from 38 to 44 ms. Repeat on an idle machine before attributing smaller differences to the patch.
- Journal's 100K Calendar and Trash openings still took 795 and 718 ms. At 1K its sidebar scroll step rose from 1.81 to 5.67 ms. The first 1K endurance mount took 446 ms versus 360 ms originally.
- At 1K with 16 groups, the median of ten block medians for 200 group switches changed from 90 to 62 ms for Notes, 343 to 192 ms for Tasks and 72 to 38 ms for Journal. Repeated navigation still produces visible stalls.
- In the 100K Tasks run with 1,024 groups, median sidebar scroll increased from 17.42 to 22.60 ms even as mount and task opening improved.

## Animation Hitches at 1K

Instruments captured the launched process mounting and alternating between a group and All. Durations below are milliseconds. The recordings had different lengths. Counts are sample sizes, not rates. Journal's original capture stopped early. The original Tasks run requested 40 actions. The first repeat with 40 yielded just two samples. The longer repeat shown here requested 80 actions and reached the 25-second capture limit.

| App | Samples before → after | Median | p95 |
| --- | ---: | ---: | ---: |
| Notes | 226 → 234 | 75 → 50 | 108 → 83 |
| Tasks | 55 → 126 | 167 → 133 | 283 → 208 |
| Journal | 272 → 218 | 33 → 33 | 67 → 50 |

## Measurement and reproduction

These are optimized native macOS runs. Other builds and profiling overlapped some trials. The apps were built from a local snapshot to keep concurrent edits out of the comparison. Tasks runs that exercise Board and Matrix were repeated after the layout changes. Navigation-only and endurance runs use the same navigation fixes. Later unrelated editor and task-row changes in the working tree are outside these numbers.

The [baseline methodology](LIBRARY_SCALE.md) applies. Each library has 1K, 10K, 50K or 100K total records including trash. The sidebar has either 16 groups and tags each or 1,024 each. IDs and timestamps vary by seed. Windows use disposable stores and a fresh process per phase. Journal Media and Maps use empty media and location data. Most view openings are single observations. Scroll steps, split switches and record opens have eight, four and six observations respectively. Elapsed time covers forced layout, display and flush. CPU time includes a further event-loop interval. Memory is sampled process footprint.

The comparison joins app, record count, group count, phase, action and sample. Percent change uses equal sample counts and a positive baseline. Negative values mean faster. A failed action has no timing. The pilot and separate index-visibility controls are excluded from the paired table. Missing baseline values also occur for actions added to the harness or reached only after a crash was fixed.

Run from the repository root in a logged-in macOS session. Use a new output directory for each sweep.

```sh
HARU_SCALE=1 scripts/bench-views.sh
python3 scripts/bench-scale.py --comparison --out build/scale/recheck
python3 scripts/bench-scale.py --groups 16 --counts 1000 --phases all --rounds 2 --blocks 0 --out build/scale/pilot
python3 scripts/bench-scale.py --apps Notes --groups 16 --counts 10000 --phases split --rounds 1 --out build/scale/visible
python3 scripts/scale-results.py build/scale/{recheck,pilot,visible} > build/scale/recheck.csv
python3 scripts/compare-scale.py docs/product/library-scale.csv build/scale/recheck.csv > build/scale/comparison.csv
```

# Tasks scrolling during remote updates

See the [follow-up measurements](TASKS_SYNC_PUBLICATION.md) for the remaining 50 ms stalls and commit-to-publication latency.

## Results

The worst step improved in all four fully overlapping pairs. Steps above 100 ms fell from 15 to 1. The number above 50 ms was unchanged. Model publication took longer, and the remaining steps still exceed a smooth frame budget.

| Concurrent scrolling | Before | After |
| --- | ---: | ---: |
| Median step containing a publication | 185.9 ms | 72.5 ms |
| Worst step | 281.6 ms | 104.0 ms |
| Steps above 100 ms | 15 / 384 | 1 / 384 |
| Steps above 50 ms | 19 / 384 | 19 / 384 |
| Step p95 | 48.3 ms | 50.0 ms |
| Mean process CPU per run | 2,931 ms | 2,341 ms |
| Mean elapsed per run | 3.973 s | 3.557 s |
| Median commit to publication | 82.7 ms | 94.2 ms |
| Maximum commit to publication | 166.6 ms | 254.2 ms |

[Per-run measurements](tasks-sync-stalls.csv) include all six pairs, alternating order. Runs 1, 4, 5 and 6 published all 12 batches before the scroll ended in both builds. Runs 2 and 3 published only six and zero batches in the control, respectively. Both pairs are excluded from the table to avoid treating late arrivals as smooth scrolling. All 12 processes passed the final content and ordering checks. All six candidate processes passed the split-pane and project checks.

[Step timings](tasks-sync-steps.csv) use zero-based steps and flag each iteration that published an update. The publication-step median pools 16 control and 17 candidate steps. Batch lag samples are listed in receipt order in the first 12 rows of each sync phase, independently of step number. Median and nearest-rank p95 use pooled observations. Quiet step p95 was 40.9 ms before and 39.4 ms after. The CPU and elapsed results include background sync. Deferred Board preparation may still consume CPU after scrolling ends.

## What changed

A cloud report and a Darwin change notification can refer to the same transaction. Both now use one Tasks refresh operation with a follow-up read if another notification arrives mid-refresh. The old list stays visible while the worker reads changes and requests schedules for the active panes. Publication requires the original library revision, pane identities, day boundary and encoded scheduling inputs to remain valid. A rejected database generation causes a fresh read. A full catalog response supplies the incoming project settings for scheduling.

The main actor owns the schedule cache. A prose-only delta can carry a matching cached plan forward when the stored snapshot is current and the query has no rule, modification sort or Trash ordering. The list still receives the updated rows. Drafts, legacy catalogs and initial loads retain the synchronous fallback. Local edits still use the immediate scheduling path.

Small insertions that preserve all existing row identities and ordering use AppKit row insertion and remap measured heights. Other structural changes retain the existing move or reload path. Speculative Board work waits for a 400 ms pause in list scrolling.

## Controls

The starting point includes the [earlier sync coalescing work](SYNC_SCROLL_BENCHMARKS.md). The previous run's saved fixture was copied and compared byte for byte. It contains 10,000 tasks, 8,171 visible rows in All, 64 projects, 64 tags, a saved search and a habit. The packet feed SHA-256 is `68677554fcb0f8cc63c48c258d15e14575d2f0b7d706f06899910025155ee554`.

Both optimized macOS builds use the same source snapshot apart from the changes under test, including the same generated bindings, Rust archive and scene library. Unrelated ongoing work was excluded. The shared archive produced the same macOS 27.3 object warning when linking for 27.2. The replay mounts the app's SwiftUI root and AppKit table in a window and uses isolated SQLite replicas. It exercises the real receive and presentation paths, without live CloudKit, external notifications or device reminder delivery.

Each fresh process runs 96 quiet and 96 concurrent scroll steps. Four bursts of three two-packet batches start at steps 2, 26, 50 and 74. The first six batches insert tasks and the last six edit their bodies. Each step measures scroll, layout, display, flush and a 16.7 ms run-loop interval. The times include deliberate pacing and cannot measure hardware frame rates.

An exploratory control during compilation spent 7.42 s in the first packet batch, longer than the scroll itself. The final driver records how many batches actually reached the model during scrolling. It waits for all 12 before stopping the wall and CPU timers. It checks the final count, every remote body, the scheduled order and the visible order against a fresh model. Separate untimed checks exercise overlapping notifications, split-pane navigation and a project settings change.

A publication step is a scroll iteration in which at least one batch finished updating the model. Publication lag starts at packet commit. The CSV separates the old synchronous reload and refresh from the new enqueue and asynchronous completion timings. The latter includes worker execution and waiting for the main thread. Comparing enqueue time alone with synchronous reload would exaggerate the improvement.

## Reproduction

Use the [suite build instructions](SYNC_SCROLL_BENCHMARKS.md#reproduction) with the original Tasks snapshot at the scratch root and the changed snapshot in its `after` directory. Keep `seed-Tasks` unchanged between trials. A newly generated seed will have different identifiers and dates. Run with fresh output directories.

```sh
python3 scripts/bench-sync.py "$work" --apps Tasks --variants current after --passes 6 --out "$work/results"
```

The recorded trials used four passes followed by two more after the partial-overlap controls. Run numbers in both CSVs are consecutive across those invocations. Profiling and exploratory builds are outside the reported trials.

# Tasks publication while scrolling

See the [follow-up with matched system load](TASKS_CONTROLLED_SYNC.md) for the next iteration.

## Results

**Both goals remain open.** The candidate reduced slow scroll steps by 45% during sync, but 27 steps still exceeded 50 ms. Pooled median publication lag was nearly unchanged. The validation set showed a regression.

| During sync, eight fully overlapping pairs | Before | After |
| --- | ---: | ---: |
| Steps over 50 ms | 49 / 768 | 27 / 768 |
| Publication steps over 50 ms | 33 / 33 | 19 / 32 |
| Median publication step | 79.7 ms | 51.9 ms |
| Worst publication step | 94.4 ms | 77.9 ms |
| All steps p95 | 53.3 ms | 47.5 ms |
| Worst step | 101.3 ms | 93.9 ms |
| Median commit to publication | 94.2 ms | 93.9 ms |
| Commit to publication p95 | 346.5 ms | 215.4 ms |
| Maximum commit to publication | 650.5 ms | 321.3 ms |
| Mean process CPU per phase | 2,710 ms | 2,494 ms |
| Mean elapsed per phase | 3.861 s | 3.639 s |

All 16 processes published all 12 batches during scrolling and passed the correctness checks. A coalesced publication may cover several batches. The [per-run results](tasks-sync-publication.csv) include both phases. The [step measurements](tasks-sync-publication-steps.csv) and [batch measurements](tasks-sync-publication-lag.csv) use zero-based indices.

| Set | Slow steps before → after | Median publication lag before → after | p95 lag before → after |
| --- | ---: | ---: | ---: |
| Pairs 1–4 | 24 → 14 | 109.0 → 93.3 ms | 478.9 → 244.8 ms |
| Pairs 5–8 | 25 → 13 | 86.3 → 94.0 ms | 179.1 → 212.1 ms |

In validation, median lag for inserts rose from 127.5 to 141.9 ms and edit lag rose from 44.5 to 50.3 ms. Reading, merging and ordering work now runs before model publication. Background execution and the wait to resume on the main actor still count toward lag. Load varied across trials, so the measurements cannot isolate the reason for this increase.

Eight of the candidate’s slow steps had no publication. The worst was step 19 of pair 1, with 77 ms spent in the scroll, layout and display portion alone. Quiet scrolling also had outliers, with 21 steps over 50 ms before and 11 after. A zero-stall or latency-neutral result cannot be inferred from pooled p95.

## Setup

The control is a fresh optimized build of the workspace before this pass. It already has [asynchronous scheduling](TASKS_SYNC_STALLS.md). Both builds used the same frozen sources outside the changes under test, Swift optimization flags, bindings, Rust archive and scene library. Four shared view files changed independently during the work. I held their versions fixed for timing and type-checked the integrated workspace separately. After the runs I restricted array capacity reservation to single-section lists to avoid repeated growth in grouped views. The measured All list used one section. Both links warned about the same macOS 27.3 dependency when targeting 27.2.

The previous two-replica seed was identical byte for byte, including its 10,000 Tasks, 8,171 visible records, 64 projects, 64 tags, habit, saved search and 24 sync packets. Each new window ran 96 quiet steps and 96 steps with four bursts of real imports to an isolated SQLite store. The app mounted its SwiftUI root and AppKit table. There was no live CloudKit network or device reminder work.

A step covers programmatic scrolling, layout, display, Core Animation flush and a 16.7 ms run-loop interval. A publication step is one where a commit reached the model. Publication lag runs from the commit timestamp through completion of the asynchronous refresh. This measures model availability. It does not measure hardware frame delivery. Only pairs where all 12 batches reached the model during scrolling on both sides count toward the comparison. Pooled observations give the median, nearest-rank p95 and maximum.

## Profiling and iteration

I sampled the app separately from timing. The first sample ran under heavy machine load and had zero overlapping batches. I used it to locate code paths and excluded it from comparisons. Samples showed row body and chip layout work, main-thread list projection, repeated catalog sorting and destruction of old task buffers during publication.

* Moving merging and ordering onto the scheduling worker and wrapping each row in a smaller observing view left 12 of 16 publication steps above 50 ms. Median lag increased from 78.7 to 80.3 ms.
* Observing at the table and invalidating individual hosts reduced that count to 5 of 16 in another comparison. Median lag was 73.7 ms before and 74.3 ms after. Cells compare selection, editing, search, catalog and derived schedule values. Offscreen insertions can update document length and footer geometry when no mounted cell or nonstandard height needs moving.
* The final version also reuses sorted projects until the catalog or locale changes and moves large obsolete task buffer releases off the main thread. The sync coalescing deadline and end-of-fetch delivery stayed unchanged.

Each comparison used a fresh control run. Absolute times vary with system load. The driver checks task counts, remote edits, order against a fresh model, split-pane navigation during refresh and a project settings change. Untimed table checks cover the old and new footer positions, row count, and highlight appearance and removal on a mounted row.

## Reproduction

Follow the [build instructions](SYNC_SCROLL_BENCHMARKS.md#reproduction) with the control at the scratch root, the candidate under `after` and the saved `seed-Tasks` directory at the root. A newly generated seed has different IDs and timestamps. Use a fresh output directory.

```sh
python3 scripts/bench-sync.py "$work" --apps Tasks --variants current after --passes 4 --out "$work/trials"
python3 scripts/bench-sync.py "$work" --apps Tasks --variants after current --passes 4 --out "$work/validation"
python3 scripts/summarize-task-sync.py "$work/trials" "$work/validation" --out "$work/comparison.csv"
```

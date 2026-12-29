# SwiftUI release benchmark

The most consistent improvement was selecting records. Selection took 45% less time in Tasks, 20% less in Notes and 13% less in Journal. The changes also made repeated list reads cheaper. Scroll performance was mixed.

## Controlled comparison

Each app ran four times in fresh processes in the order baseline, changed, changed, baseline. Each process started with a copy of the same 1,000-record library for its app. The two source snapshots used the same optimized Swift benchmark, Rust and scene archives on the same Apple silicon Mac. Both snapshots include the work already present at the start of this pass. This baseline differs from the earlier [250-record diagnostic measurements](VIEW_PERFORMANCE.md).

Each cell shows the mean of two run medians in milliseconds, rounded to two decimal places. Lower is better. The [per-run measurements](swiftui-release-benchmarks.csv) include p95, maximum, CPU and process memory. Use the two runs to check variability before interpreting small differences. These measurements cover application work through layout, display and a Core Animation flush. They cannot establish frame rate or physical input-to-display latency.

| Action | Tasks before → after | Notes before → after | Journal before → after |
| --- | ---: | ---: | ---: |
| Read visible rows ten times | 26.96 → 0.21 | 1.69 → 0.08 | 2.92 → 0.07 |
| Open record | 44.33 → 31.82 | 30.46 → 29.34 | 24.12 → 20.37 |
| Toggle selection | 49.04 → 26.79 | 19.09 → 15.23 | 21.41 → 18.58 |
| Scroll one step | 18.48 → 19.84 | 5.94 → 6.57 | 19.77 → 17.38 |
| Set or clear query | 53.89 → 51.06 | 20.59 → 21.98 | 27.42 → 24.67 |
| Highest sampled footprint, MiB | 669.8 → 729.5 | 81.7 → 78.5 | 102.5 → 104.2 |

The largest Tasks memory samples occurred in Matrix. The controlled pair used the original eager matrix in both builds. Task completion rose from 34.65 to 39.02 ms. Board opening fell from 109.38 to 93.10 ms, with one layout switch per run. Journal timeline opening fell from 35.61 to 27.43 ms. The fixture has no photos and cannot measure the cost of image decoding or thumbnail retention.

## Component checks

Each app ran once more with the expanded test harness, marked as `current` in the CSV. These runs included concurrent editor and matrix changes, indexed record lookups and revised text measurement. Treat them separately from the controlled comparison. The lazy matrix already in the merged workspace opened in 60.14 ms. The merged Tasks process peaked at 355.0 MiB across all interactions. This single run includes other changes, so the difference cannot be attributed to one optimization. The added thumbnail cache and phone viewport changes were checked at compile time and have no attributed performance result.

| Component | Reference median | Optimized median | Check |
| --- | ---: | ---: | --- |
| Tasks visible rows | 2.704 ms | 0.009 ms | Cold versus cached, including ordered ID comparison |
| Notes visible rows | 0.174 ms | 0.006 ms | Same check |
| Journal visible rows | 0.312 ms | 0.006 ms | Same check |
| Tasks calendar | 45.205 ms | 2.947 ms | Scan 31 days versus build index and return ordered IDs |
| Rich text painting in Tasks | 33.983 ms | 0.044 ms | Full document versus local repaint in 2,000 formatted lines |

Each component used one warm-up and eleven samples. Calendar checks cover duplicate planned and due dates, closed and trashed tasks, a daylight saving transition, midnight boundaries and zero-length events. The editor compares attributed strings after checkbox changes and line insertions and deletions. The paint benchmark excludes semantic run extraction, persistence and TextKit layout. An experimental single-pass run extractor was slower on fragmented rich text and was discarded.

The typed search check waited for results, including the 90 ms debounce. Medians were 117 ms for Tasks, 112 ms for Notes and 114 ms for Journal. No baseline was collected for this additional check. Every measured process released its host and model. No variable-row-count warning appeared in the captured output with `-LogForEachSlowPath YES`. This does not rule out slow paths in other groupings or OS versions.

## Tooltip comparison

A separate four-run Tasks experiment varied only tooltip position tracking. The retained implementation measures the hovered control. The alternative kept a non-published frame for every control. Both used the eager matrix to match the controlled baseline. The CSV marks these runs as `hover only` and `all anchors`.

| Metric | Hover only | All anchors |
| --- | ---: | ---: |
| List scroll step | 24.31 ms | 22.75 ms |
| Board scroll step | 8.86 ms | 11.11 ms |
| Toggle selection | 35.77 ms | 44.47 ms |
| Peak footprint | 718.6 MiB | 670.6 MiB |

The all-anchor variant reduced peak footprint but gave inconsistent interaction timings. The two selection medians for that variant were 59.23 and 29.71 ms. The hover-only version avoids work on inactive controls and had lower average selection and board scroll times. The experiment does not establish an overall scrolling win. Neither test simulates pointer dwell or verifies tooltip placement visually.

## Reproduce the merged checks

```sh
HARU_BENCH_COUNT=1000 HARU_CYCLES=1 HARU_BENCH_DETAILS=1 ./scripts/bench-views.sh
```

The script uses disposable stores. For a controlled comparison, keep the harness, optimization level, native dependencies and seed data fixed across variants. Leave the detail flag off for unmodified baseline sources. Run without other compilation or profiling jobs. The scroll test advances the largest scrollable range by 128 points per step for 16 steps, then returns. Deep jumps, long physical-device sessions and media-heavy workloads need separate profiling.

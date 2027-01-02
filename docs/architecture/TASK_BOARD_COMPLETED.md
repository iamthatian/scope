# First Board opening with completed tasks

This follow-up to [the pipeline investigation](TASK_BOARD_PIPELINE.md) uses optimized macOS Tasks runners. Both versions used the same updated fixture and timing harness. The baseline was built before the scheduling and rendering edits. The updated runner used ordinary whole-module Swift optimization and the updated release Rust library.

## Reproduce

Run on a Mac with the normal development dependencies. Supply the original runner built with the updated fixture support in `HARU_DENSE_BASELINE` for the paired comparison.

```sh
HARU_DENSE_COMPLETED_EVERY=7 HARU_DENSE_SWITCH=10 HARU_DENSE_LAUNCHES=3 \
  HARU_DENSE_CAPTURE=1 scripts/bench-task-switches.sh 10000 1000
```

Every seventh task starting with the first is completed. List hides those tasks. The benchmark asserts the completed count, visible List count, empty Board projection cache at first selection and full card count after mount. A fresh synthetic project has eight sections, long task titles, multilingual bodies, two labels per row and all property display options enabled. The window is 1020 × 730 with the inspector closed. The two versions open copies of the same library, alternating launch order.

Cold timing starts with the model layout change and ends after synchronous layout, display and Core Animation flush. List has loaded its ordinary schedule. Idle Board preparation is disabled, and neither the Board view nor its grouped projection has been created. Closed row positions are now produced by the List sort, so some data work moves earlier. Neither input delivery nor physical screen presentation is timed. Captures check the starting viewport after settling.

## Implementation

- The [Rust planner](../../crates/haru-model/src/tasks.rs) sorts eligible flat scopes once. It removes closed tasks from List order and returns their insertion offsets and IDs. The Swift model merges those entries and, when possible, groups indices into the original immutable snapshot. Parents or workflow predicates keep the full scheduling path. On a Board-only query the response includes order, depth and requested stages.
- A [dedicated scheduler connection](../../crates/haru-core/src/workspace.rs) retains a single library's generation-checked task catalog across worker changes. It checks the domain and database key. Changing paths replaces the connection. Other operations still use their usual connections.
- [Board preparation](../../apple/Apps/Tasks/Features/Board/TaskBoard.swift) and a concurrent mount share an exact request within the same model revision. The winner performs the query and publishes its result under a lock independent of the main actor. A synchronous mount can still wait for an in-flight query. On invalidation, a completed worker cannot reinstall the old result.
- Native SwiftUI Layout implementations allocate the column viewport and position the card controls and chip contents directly. Empty columns skip an unused scroll view until a drop needs it. The same buttons, text, tooltips, editors, context menus, accessibility modifiers and drag handlers remain attached.

The model and productivity suites passed (114 and 12 tests respectively). The new tests compare reconstructed order to a full schedule, check hierarchy and compact responses, and read across threads after a generation change. The macOS workflow checks and iPhone Tasks type-check passed. The dense fixture exercises the flat path. These checks don't time an overlapping worker on a hierarchical library or cover all accessibility and interaction scenarios.

The paired runners used the same ordinary compiler options. A separate three-launch experiment on the intermediate card code compared Swift generic metadata flags to the default. First Board medians were 62.50 and 64.87 ms respectively. The small gain and increased memory footprint did not justify enabling the frontend flags.

## Measurements

Values are milliseconds. Cold figures are medians across three fresh processes per build and size. Scheduling and grouping are included in first Board. Ranges show the fastest and slowest cold openings.

| Tasks | Completed | Board before | Board after | After range | Schedule + group before → after |
|---:|---:|---:|---:|---:|---:|
| 10,000 | 1,429 | 107.65 | 69.84 | 65.61–74.53 | 38.19 → 2.27 |
| 1,000 | 143 | 75.45 | 75.62 | 75.16–133.33 | 3.81 → 0.36 |

Each warm direction has ten samples per launch. The p50 columns report the median of launch medians. Maxima and counts use all 30 samples.

| Tasks | Switch | Before p50 | After p50 | Before max | After max | Under 16 ms before → after |
|---:|---|---:|---:|---:|---:|---:|
| 10,000 | List → Board | 6.38 | 6.51 | 9.93 | 12.83 | 30 → 30 |
| 10,000 | Board → Matrix | 8.62 | 8.89 | 12.37 | 11.80 | 30 → 30 |
| 10,000 | Matrix → List | 10.72 | 11.82 | 14.80 | 15.55 | 30 → 30 |
| 10,000 | List → Matrix | 6.18 | 6.93 | 11.11 | 9.88 | 30 → 30 |
| 10,000 | Matrix → Board | 7.24 | 7.70 | 11.74 | 10.43 | 30 → 30 |
| 10,000 | Board → List | 10.48 | 10.44 | 15.03 | 13.90 | 30 → 30 |
| 1,000 | List → Board | 6.55 | 6.05 | 13.08 | 9.02 | 30 → 30 |
| 1,000 | Board → Matrix | 9.13 | 8.33 | 13.34 | 12.20 | 30 → 30 |
| 1,000 | Matrix → List | 11.89 | 12.32 | 15.30 | 16.32 | 30 → 29 |
| 1,000 | List → Matrix | 6.68 | 6.71 | 17.51 | 12.35 | 29 → 30 |
| 1,000 | Matrix → Board | 8.05 | 8.64 | 11.69 | 12.87 | 30 → 30 |
| 1,000 | Board → List | 11.11 | 11.31 | 17.72 | 14.82 | 28 → 30 |

Of 360 warm switches, 357 were below 16 ms before and 359 after. 18 of 18 paired PNG captures were byte-identical. All twelve processes released both host and model.

The 10,000-task case improved by 35%. At 1,000 tasks the median was essentially unchanged, with one 133.33 ms cold outlier. No cold opening met 50 ms. One warm Matrix → List switch at 1,000 tasks took 16.32 ms. The data path accounts for most of the large-project improvement. Subtracting the measured schedule and grouping time leaves about 67 ms at 10,000 tasks for the rest of the switch, including SwiftUI mounting, layout, display and transaction flush. The UI work still exceeds the cold budget by itself.

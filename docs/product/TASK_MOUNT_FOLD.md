# Tasks on macOS · First completion, mounting and folding

[Follow-up on native interactions and graphics](TASK_INTERACTION_RELEASE.md) · [Per-launch measurements](task-mount-fold.csv) · [Previous memory analysis](TASK_PERFORMANCE_FOLLOWUP.md)

## Release measurements

The order is **original → previous → latest**. The original is the pre-optimization control from the [first pass](TASK_RELEASE_PERFORMANCE.md). The previous build is the integrated build from the dictionary-mapping pass. First completion compares the latter two only. The table reports milliseconds, except for sampled peak footprint increases in MiB.

| Native interaction | Median | p95 | CPU per action | Peak rise |
| --- | ---: | ---: | ---: | ---: |
| Open list | 188.8 → 183.3 → 166.7 | 188.8 → 183.3 → 166.7 | 256.7 → 236.1 → 205.1 | 46.4 → 45.2 → 42.0 |
| Toggle selection | 42.4 → 48.0 → 51.9 | 82.5 → 69.7 → 76.4 | 86.6 → 67.1 → 89.5 | 91.6 → 2.5 → 5.1 |
| Fold or expand | 27.5 → 55.8 → 22.4 | 50.0 → 70.6 → 28.5 | 303.7 → 78.1 → 31.2 | 1.2 → 5.4 → 0.0 |
| Wheel after folding | 21.1 → 22.8 → 22.2 | 29.0 → 28.8 → 27.8 | 17.5 → 17.6 → 17.9 | 46.3 → 43.7 → 39.1 |
| Wheel on fresh list | 22.5 → 22.0 → 22.8 | 29.2 → 29.0 → 29.2 | 18.4 → 17.2 → 17.4 | 48.5 → 45.3 → 41.8 |
| First completion | – → 342.7 → 123.4 | – → 342.7 → 123.4 | – → 665.5 → 513.9 | – → 111.1 → 105.3 |

First completion improved by 64% and list mounting by 9% versus the previous build. The latest fold median was 19% faster than the original, p95 was 43% faster and CPU fell 90%. All three latest fold medians were below all three original ones. No additional footprint was observed during folding at the sampling points. Selection became 3.9 ms slower and used 22.5 ms more CPU than the previous build. Fresh-list wheel latency increased by 0.8 ms. Both scrolling fixtures showed smaller peak memory increases.

### Memory on first completion

All figures are MiB, previous → latest. The graphics ledger overlaps footprint.

| Sample | Footprint | Live heap | Graphics |
| --- | ---: | ---: | ---: |
| pre-complete | 60.16 → 57.19 | 28.16 → 26.35 | 0.02 → 0.02 |
| complete | 169.09 → 158.36 | 34.45 → 31.19 | 89.00 → 89.00 |
| closed-1 | 74.27 → 66.22 | 14.40 → 12.47 | 8.00 → 8.00 |

The median sampled completion peak dropped from 171.38 to 162.53 MiB. The 89 MiB graphics allocation remains. Live heap after closure fell by another 1.93 MiB, preserving the earlier dictionary savings.

### What changed

- A metadata edit used to rewrite both FTS indexes. The storage layer now compares the full normalized title and body, including aliases, attachment metadata, transcripts and OCR, against the exact search projection. It skips both writes only when the projection matches and the lexical entry exists. Changed text still uses the complete analyzer. The mapped dictionary and owned fallback remain available when Korean text needs indexing.
- A refresh with an already-ready library no longer republishes readiness. The list uses the pane width minus the inspector inset on its first layout. Tooltip triggers create a coordinator identity on first hover.
- Section disclosure state uses Swift Observation so changing one fold no longer broadcasts a library refresh. For one labeled or dated group with more than 20 tasks and no habits, the lazy stack stays mounted. Folding reduces it to zero height, clips it, makes it invisible and excludes it from pointer and accessibility navigation. Keyboard commands use the model’s displayed rows. Multiple groups continue to remove folded rows to bound the number of retained viewports.
- This snapshot includes prior concurrent edits to row identity, checkbox mounting and drag geometry. The numbers compare integrated builds and cannot isolate each edit’s contribution.

## Method and verification

The optimized Swift Tasks module used whole-module compilation with testing enabled, the AppKit runner used Swift `-O`, and Rust used the release profile. The benchmark hosted the real root in a 1120 × 730 window with an 895-point list. No substitute table was enabled. It did not launch the signed app bundle. The linker warned that some native objects targeted macOS 27.3 while linking for 27.2.

The three rounds rotated build order. Each process opened a fresh copy of one seeded 250-task multilingual library. List runs clicked selection eight times, alternated collapse and expansion eight times, then sent 24 wheel events of 128 pixels, reversing after 14 events. Separate processes exercised fresh scrolling and the first completion circle. The runner checked task IDs, fold state, rendered height, wheel direction, completion state and release of the window, host and model. Clicks were AppKit events. The runner delivered wheel events directly to NSScrollView.

Each value is the median of three per-run statistics. Mount uses the list fixture for comparability with the earlier report. For a single event p95 repeats the measurement. With eight events, per-run p95 is the maximum. Times include synchronous layout, display and Core Animation flush. CPU includes settling for 17 ms per wheel event, 300 ms per ordinary click and 650 ms on completion. No physical display latency or GPU utilization was available. Other workloads on this Mac caused variation. Compare builds within each batch.

All 24 timed launches passed. Separate checks verified inline editing, opening a task via whitespace, reopening a property popover and opening the secondary-click menu. Earlier runs exposed a transient panel being replaced during the menu check. Requiring a newly visible panel that survives settling passed five repeats. Two earlier virtual-clock tooltip runs failed intermittently. The test clock now waits for resumed timer continuations. The coordinator suite passed 40 consecutive repeats against the first optimized module with the same tooltip code.

Additional runs of the latest module showed the following.

- A single section in the 577-point inspector layout folded in 17.54 ms median. A two-group fixture folded one 125-task section in 50.61 ms and left the other group visible. These are single-run checks without matched controls. The single-group speedup should not be extrapolated to multiple groups.
- The edge test folded to zero displayed tasks and ignored a click in the former row area. It expanded again and reached the first and last tasks via programmatic highlight changes and native wheel input. The lazy height estimate changed from 12,821 points at first layout to 8,633 at the bottom. After a full traversal, closure left 106.49 MiB of footprint and 12.61 MiB of live heap. The retained footprint warrants separate profiling.
- Repeating the selection, fold and scroll workload three times in one process left 11.62, 11.85 and 11.86 MiB of live heap on closure. The model, host and window released each time. This does not rule out all leaks.

All 50 enabled release search and storage tests passed. Three pre-existing tests were ignored. The new storage test verifies zero FTS writes for a completion, recovery of a missing lexical entry, updated title, body and transcript retrieval, and removal of obsolete terms. The 500-document, 2,500-query Korean probe matched the original byte for byte on three mapped runs and a forced fallback run. Median mapped peak footprint was 9.64 MiB. Cold indexing of genuinely changed Korean text still incurs dictionary setup and temporary file I/O.

## Reproduce

Run in a logged-in macOS session. The suite uses fresh libraries. For a matched comparison, seed once and copy the closed fixture to an independent temporary directory for each process. The comparison used ordinary Tasks rows with the inspector closed. The boundary check uses the standard 250-row window.

```sh
cargo test --locked --offline --release -p haru-storage -p haru-search
HARU_EVENTS=suite scripts/bench-views.sh Tasks
HARU_EVENTS=1 HARU_CYCLES=1 HARU_PHASES='select fold scroll' scripts/bench-views.sh Tasks
HARU_EVENTS=1 HARU_CYCLES=1 HARU_PHASES=complete scripts/bench-views.sh Tasks
HARU_EVENTS=1 HARU_CYCLES=1 HARU_PHASES=scroll scripts/bench-views.sh Tasks
HARU_EVENTS=1 HARU_CYCLES=1 HARU_PHASES=edges scripts/bench-views.sh Tasks
HARU_EVENTS=1 HARU_CYCLES=1 HARU_TWO_GROUPS=1 HARU_PHASES='fold scroll' scripts/bench-views.sh Tasks
```

# Tasks release follow-up

[Latest release results for completion, mounting and folding](TASK_MOUNT_FOLD.md)

[Native input samples](task-fold-scroll.csv) · [Earlier release pass and allocation traces](TASK_RELEASE_PERFORMANCE.md)

## UI measurements

The order is **original → previous → integrated**. Times and CPU are milliseconds per event. Peak rise is the median of each run’s sampled maximum increase in MiB. The first completion comparison uses only the previous and integrated builds.

| Event | Median | p95 | CPU | Peak rise |
| --- | ---: | ---: | ---: | ---: |
| Open list | 399.3 → 398.6 → 430.1 | 399.3 → 398.6 → 430.1 | 530.9 → 484.8 → 469.2 | 46.5 → 46.4 → 45.4 |
| Toggle selection | 55.2 → 53.1 → 48.8 | 120.3 → 99.3 → 92.8 | 133.8 → 103.7 → 94.1 | 90.5 → 2.4 → 2.6 |
| Fold or expand | 55.1 → 90.3 → 67.9 | 60.0 → 127.9 → 110.9 | 240.8 → 102.0 → 107.2 | 1.2 → 5.3 → 5.1 |
| Wheel after folding | 36.4 → 36.2 → 33.2 | 51.5 → 50.2 → 48.9 | 31.0 → 31.6 → 30.8 | 46.2 → 47.0 → 43.7 |
| Wheel on fresh list | 44.6 → 36.0 → 33.6 | 54.8 → 49.8 → 42.7 | 36.2 → 36.0 → 32.9 | 44.9 → 49.9 → 45.6 |
| First completion | – → 287.1 → 478.2 | – → 287.1 → 478.2 | – → 770.2 → 837.3 | – → 188.4 → 109.4 |

Both scrolling paths beat the original and previous medians. Folding recovered about 22 ms of the 35 ms regression. It still took 13 ms longer than the original while using 55% less CPU. Relative to the previous build, fold CPU increased 5%. List mount took 31.5 ms longer despite slightly lower CPU. The first completion took 191 ms longer. The isolated dictionary probe below measured a 77 ms cold penalty, so the full click difference cannot be attributed to the loader alone.

**First completion memory, previous → integrated**, in MiB

| Sample | Process footprint | Live heap | Graphics |
| --- | ---: | ---: | ---: |
| pre-complete | 63.09 → 61.67 | 29.38 → 28.08 | 0.02 → 0.02 |
| complete | 247.09 → 167.08 | 117.08 → 34.00 | 89.00 → 89.00 |
| closed-1 | 154.44 → 74.92 | 96.01 → 14.17 | 8.00 → 8.00 |

After closure the reduction in live heap was 81.84 MiB. Both builds still showed an 89 MiB graphics charge after the click. All 24 timed launches and the additional menu launch passed their state and release checks. This checks window ownership and does not rule out every leak.

The macOS runner hosts the Tasks root in an AppKit window with a temporary library of 250 tasks grouped by priority. The product module uses Swift `-O -whole-module-optimization -enable-testing`, the input runner uses `-O`, and Rust uses the release profile. This measures a testable application module outside the signed app bundle. The original and previous builds are the first report’s two snapshots. The integrated build includes the row changes, the concurrently updated sidebar and shared popover code, and refreshed bindings and native archives. Its snapshot predates later concurrent changes to explicit row IDs, drop measurements and conditional checkbox mounting. The linker warned that one Rust dependency was built for macOS 27.3 while linking for 27.2. The standalone Rust comparison isolates the dictionary change.

Each round rotates build order. Each fixture starts a new process. The list fixture dispatches eight selection clicks, eight alternating header clicks and 24 wheel events of 128 pixels each, reversing after 14. The fresh fixture scrolls immediately after opening. The completion fixture clicks the first completion circle. The runner verifies selected IDs, folded state, document height, scrolling direction, completion and release of the model, host and window. A separate menu check opens and dismisses the first status chip twice and opens a secondary-click menu.

The 1120 × 730 window has an 895-point list. A saved inspector setting could reduce it to 577 points and wrap the chips. The runner pins sidebar settings in the process argument domain and checks viewport width. It ignores stray queued wheel events while delivering the test wheel events directly to NSScrollView. Mouse clicks go through AppKit. Early exploratory runs missed two selection clicks, including one with a displaced viewport. A fixed-delay menu check also missed a panel once. The integrated run waits for a newly visible panel and checks that it stays open. The table uses fresh runs after isolating wheel input.

Times cover dispatch through layout, display and Core Animation flush. CPU includes settling for 17 ms per wheel event, 300 ms per selection or fold click and 650 ms on completion. Each cell summarizes three run statistics by their median. A click fixture with one event has no meaningful tail estimate. At eight events, nearest-rank p95 is the maximum. Peak footprint is sampled and can miss brief allocations. The graphics ledger overlaps footprint. GPU time was unavailable. Other builds ran on this Mac and system load varies, so compare the matched runs here independently of the earlier absolute times.

## Isolating the row changes

Each row previously installed popover infrastructure for every property chip and its context menu. These hosts now exist only while requested. Idle rows skip empty progress and metadata views. Drag insertion space uses padding and an overlay in place of two safe-area insets per row. For groups above 20 entries, collapse uses a 60 ms fade and expansion skips animation. Reduce Motion disables the fade.

Before integrating concurrent sidebar changes, I tested two animation choices against the previous build. Each batch used the same three-round design and a fixed Swift snapshot outside the four edited files. Other compilations overlapped these trials. Compare within each row.

| Large groups | Fold median ms | Fold p95 ms | Fold CPU ms | Post-fold wheel ms | Fresh wheel ms |
| --- | ---: | ---: | ---: | ---: | ---: |
| Collapse only, 60 ms | 66.3 → 51.3 | 106.8 → 71.3 | 76.0 → 83.8 | 31.9 → 29.6 | 32.2 → 25.6 |
| Both directions, 50 ms | 87.5 → 65.7 | 129.3 → 112.7 | 99.2 → 124.3 | 39.0 → 29.2 | 40.4 → 34.7 |

I kept the first variant for its smaller CPU increase and better relative tail latency. Neither trial recovered the original animated build’s click latency. Selection was inconsistent across these two batches, going from 41.1 to 50.1 ms and from 53.9 to 48.5 ms. In the collapse-only trial, live heap on closure after first completion went from 95.97 to 14.34 MiB. In two control launches in the second batch the old build instead retained about 163 MiB. The additional retention remains unattributed and is excluded from the dictionary estimate.

## Korean search

The earlier 83.45 MiB initializer trace included the 81.63 MiB dictionary. The six large tables now stream from the same compressed assets into private anonymous temporary files. Lindera reads them through read-only mappings. The kernel can discard clean file-backed pages. This costs about 82 MiB of temporary storage per process using Korean until the mappings are released. It also adds writes on first use. A failed temporary file, decode, size check or mapping falls back to owned decompression per table. No documents or queries go to these files.

| Standalone release probe, median of three launches | Owned | Mapped |
| --- | ---: | ---: |
| Peak footprint, MiB | 86.55 | 9.44 |
| Peak resident set, MiB | 111.19 | 83.36 |
| First index call, ms | 121.09 | 197.71 |
| Warm corpus with output, ms | 45.49 | 45.57 |

Resident memory includes mapped pages. The footprint reduction does not mean all those pages disappear from RAM immediately. First use is slower. The warm probe includes printing results and is a comparison of the entire workload.

The six mapped tables matched the old decoder byte for byte. The probe combined 25 stems with 20 endings in mixed-script text and ran five queries per document. Index output, lexical queries, ranges and snippets matched across the original, mapped and forced fallback runs. Each output was 547,396 bytes with SHA-256 `ccd6eb112a0fc2152f6b850ad555314c2d0a09ae91f7d6bfe00dbfa4ac1fe1b6`. This checks equivalence on generated cases, without changing the dictionary, segmentation mode or ranking.

## Reproduce

Run in a logged-in macOS session with the standard English UI. Use one fresh process per fixture and repeat three times. The suite also covers the menu and completion checks.

```sh
HARU_EVENTS=suite scripts/bench-views.sh Tasks
HARU_EVENTS=1 HARU_CYCLES=1 HARU_PHASES='select fold scroll' scripts/bench-views.sh Tasks
HARU_EVENTS=1 HARU_CYCLES=1 HARU_PHASES=scroll scripts/bench-views.sh Tasks
HARU_EVENTS=1 HARU_CYCLES=1 HARU_PHASES=complete scripts/bench-views.sh Tasks
cargo test --locked --release -p haru-search
cargo build --locked --release -p haru-search --example korean_probe
/usr/bin/time -l target/release/examples/korean_probe > mapped.txt
TMPDIR=/dev/null target/release/examples/korean_probe > fallback.txt
cmp mapped.txt fallback.txt
```

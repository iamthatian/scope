# Scrolling while two Haru replicas sync

See the [Tasks follow-up](TASKS_SYNC_STALLS.md) for asynchronous scheduling and worst-step measurements on the same fixture.

## Results

Across 18 fresh app processes, all 216 remote records matched their final, edited bodies. The three apps each received 24 packets per synced run. Four presentation updates replaced 12 without skipping an import. The clearest gains were lower CPU time and fewer long scroll steps while syncing. There was no consistent speedup in the quiet control.

[Per-run results](sync-scroll-benchmarks.csv) include both quiet and concurrent phases. Trials ran in historical → current → after order, then the reverse, without sampling or our app builds running. The table compares current → after, isolating this pass. CPU, wall time, reload totals and p95 are means of two per-run measurements. Counts cover all 192 steps per version. Worst is the slowest single step across both trials.

| App | CPU ms | Wall ms | Reload ms | Step p95 ms | Steps over 50 ms | Worst step ms |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Tasks | 4761 → 2944 | 5605 → 4037 | 650 → 182 | 261.2 → 46.5 | 28 → 9 | 324.1 → 345.4 |
| Notes | 1599 → 1013 | 2873 → 2393 | 375 → 16 | 70.2 → 27.4 | 24 → 1 | 83.4 → 52.7 |
| Journal | 1791 → 1592 | 3038 → 2952 | 76 → 12 | 50.4 → 38.9 | 10 → 6 | 76.0 → 71.4 |

When only four of 96 steps involve a refresh, p95 can miss all four. Tasks still had a 345 ms step. Its longest step was worse in the first comparison and better in the second. Journal also showed variable wall time. Two trials per version do not establish a latency guarantee.

| App | Quiet p95 ms, current → after | Publication median ms, current → after | Longest publication ms, current → after | CPU reduction during sync |
| --- | ---: | ---: | ---: | ---: |
| Tasks | 40.9 → 44.2 | 78.7 → 90.3 | 335.2 → 158.4 | 38.2% |
| Notes | 26.4 → 26.1 | 32.4 → 27.2 | 47.3 → 94.9 | 36.7% |
| Journal | 36.5 → 35.0 | 8.7 → 35.8 | 38.3 → 100.1 | 11.1% |

Publication median is the mean of the two per-run nearest-rank medians. Waiting for neighbouring batches increased the worst observed model publication delay in Notes and Journal. The longest delay in Tasks fell. The 150 ms timer is a scheduling policy, not a guarantee about display time.

For the broader historical → after comparison, mean sync CPU fell from 4,286 to 2,944 ms in Tasks, 1,559 to 1,013 ms in Notes and 1,694 to 1,592 ms in Journal. The historical control also differs in unrelated working-tree edits. The earlier drag and attachment microbenchmarks describe interactions this scrolling replay does not exercise.

## Measurement design

Each macOS runner links an optimized, testable app module with the product's actual SwiftUI root, model, editor, AppKit views, SQLite storage, Rust replica code and search stack. It hosts the root in a 1560 × 730 window. The benchmark replaces the app launch delegate and CloudKit network delivery. It does not access a signed-in account or send system notifications to other Haru apps.

Each app starts with 10,000 records, 64 groups, 64 tags and a saved search. The data includes mixed-length English and Korean text, Trash, pinned notes, hourly journal entries and task sections, priorities, durations, deadlines and completed or canceled tasks. The Tasks library also has a habit. The workload does not represent large media libraries or every possible document shape.

A second isolated SQLite store generates real sync packets for 12 new records and 12 subsequent edits. Every run uses a fresh copy of the same seed and packet file. Each phase scrolls the primary list 48 steps down and 48 back, 96 points at a time. In the sync phase a background queue delivers four fetches, each containing three pairs of packets. Each pair calls DomainTransport.receive, then invokes the same model refresh sequence as the desktop CloudSync callback. The updated runner uses the production SyncRefresh helper and signals fetch completion. The test verifies the final record count and the bodies of all 12 remote records. Notes also checks both chronological orders against Rust with the actual library and a high-collision set of timestamps.

These are programmatic scroll steps, not measurements of hardware input latency or presented frames. Each step includes layout, display, a Core Animation flush and a 16.7 ms run-loop interval that can overrun while processing sync. CPU time covers the whole process including the merger. Phase wall time includes draining outstanding updates. Publication lag runs from completing a batch's database work to returning from the model callback. It excludes network delivery and subsequent display. A fixed 150 ms refresh timer can run late when the main actor is busy. End of fetch flushes pending work immediately.

## Profiling and controls

The initial process samples used macOS sample at a 3 ms interval. In Notes, 102 of 124 samples under Library.reload during the replay passed through Storage.noteOrder. In Tasks, 203 of 253 passed through Storage.schedule. Journal spent 16 of 21 in one applyReload lookup path. These are sampling clues, not standalone duration estimates. They motivated a compact date sort, reuse of ID offsets for deltas, and batching of presentation work while leaving each import durable. Title and manual note sorting still use Rust.

The initial working tree already had local edits. Three frozen snapshots distinguish the earlier interaction work from this profiling pass.

- **historical** predates the interaction changes in the preceding pass. Other work also changed between this snapshot and the next, so differences cannot be attributed solely to the interaction edits.
- **current** is the snapshot at the start of this profiling pass.
- **after** differs from current only in the Notes model, Library, CloudSync and SyncRefresh. All builds use the same generated bindings, Rust archive and scene library.

Build host was Apple silicon running macOS 27.2.1 with Swift 6.4.4. The linker warned that one dependency in the shared Rust archive targeted macOS 27.3. The same archive ran in all variants.

## Reproduction

Use a fresh scratch directory for each new build. From the repository root with the local release bindings and static libraries present, run the following to benchmark the checked-out version.

```sh
work=$(mktemp -d /tmp/haru-interactions.XXXXXX)
scripts/build-sync-bench.sh "$work" Tasks Notes Journal
python3 scripts/bench-sync.py "$work" --passes 2 --out "$work/results"
```

The builder snapshots source on its first invocation and reuses existing modules on subsequent invocations. For a comparison, put the control under the scratch root and build the candidate with the same script under `$work/after`. Use `--variants current after` to reverse order on alternate passes. The optional historical build goes under `$work/before`. Use `--sample` separately from timed trials. The actual starting snapshots were local working trees, not release tags.

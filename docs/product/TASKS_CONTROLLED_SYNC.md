# Tasks scrolling and concurrent sync under matched CPU load

Four qualifying pairs used the same 10,000-task fixture. The cached build had **zero of 768 scroll steps over 50 ms**. Its worst step was 49.43 ms. The original build had one such step, during publication. Median publication latency improved in each pair, and the pooled median, p95 and maximum fell. This is a finite observation with just one slow control step and little margin on the candidate’s worst step. It cannot establish that stalls will never recur.

| Measure | Control | Cached build |
| --- | ---: | ---: |
| Quiet steps above 50 ms | 0 / 384 | 0 / 384 |
| Worst quiet step | 38.36 ms | 33.14 ms |
| Median first quiet step | 36.54 ms | 22.05 ms |
| Sync steps above 50 ms | 1 / 384 | 0 / 384 |
| Median sync step | 27.97 ms | 20.28 ms |
| Sync step p95 | 31.93 ms | 31.86 ms |
| Worst sync step | 51.63 ms | 49.43 ms |
| Publication steps above 50 ms | 1 / 16 | 0 / 25 |
| Worst publication step | 51.63 ms | 38.67 ms |
| Median commit to publication, 48 batches | 61.63 ms | 48.17 ms |
| Commit to publication p95 | 126.67 ms | 108.61 ms |
| Maximum commit to publication | 149.43 ms | 148.15 ms |
| Median insert publication | 85.28 ms | 76.46 ms |
| Median edit publication | 46.45 ms | 31.81 ms |
| Mean process CPU per sync phase | 1,475.88 ms | 906.17 ms |
| Mean wall time per sync phase | 2,750.07 ms | 2,086.12 ms |

All 12 batches reached the model before scrolling stopped in every included run. The 32 ms deadline increased the number of steps with publications. Sync step p95 barely moved. The first pair’s maximum publication latency increased from 126.67 to 148.15 ms even though the pooled maximum fell. Statistics use pooled observations and nearest-rank p95.

The cached experiment (`cached-run`) admitted attempts 2, 15, 19 and 21 in that order. Of 20 completed pairs, 16 failed the load criteria. Attempt 12 was incomplete because the gate timed out before the control launched. The gate resumed with the original binaries and data. Mean CPU idle across individual qualifying launches ranged from 61.88% to 80.78%, with at most a 4.49-point difference within each pair. The candidate had less CPU idle in all four pairs.

**Outside the load envelope**, attempt 14 had a 52.65 ms sync step with 35.09 ms in layout and display and no publication on that step. Its candidate averaged 58% idle and dipped to 43%. Attempt 11 had 239.29 ms publication lag under contention. Keep these limits in mind when applying the result to busier machines.

The [paired summary](tasks-controlled-sync.csv), [step measurements](tasks-controlled-steps.csv), [batch measurements](tasks-controlled-lag.csv) and [CPU readings with exclusions](tasks-controlled-attempts.csv) identify `current` as the control and `after` as the candidate. Pair numbers in the first three files are sequential across qualifying attempts. The attempt log records the mapping and launch order.

## Changes and verification

The control already prepared schedules and row order on a worker, coalesced sync notifications and reused mounted row hosts. The candidate combines three changes.

* The Rust schedule sorter resolves each sibling’s JSON sort keys once and reuses scratch storage across parents. It preserves manual ranks, pinning, positions, historical date order and the ID tie-break.
* The table uses the workspace’s AppKit cells by default. Each cell handles drawing and interaction directly and reuses the same frames for hit testing, keyboard navigation and accessibility. The table retains up to 256 rendered property chips per artwork cache. Hover and focus draw separately. A separate three-millisecond stack sample of the earlier native build showed repeated cell drawing, row configuration and property layout. It also included startup and untimed validation, so sample counts are not timing results.
* macOS Tasks waits up to 32 ms from the first change for another packet before requesting a refresh. Fetch completion still flushes immediately. Other apps retain the 150 ms deadline. The wait is only one part of publication latency. It does not bound scheduling, storage reads or UI work.

These are combined results. The renderer was under active development in the workspace, so the comparison uses frozen app sources and separate matching Rust archives. Both binaries used the same bindings, scene library, optimization flags and replay source. Both links warned about dependencies targeting macOS 27.3 while linking for 27.2.

All 115 release model tests passed. A separate differential check compared 1,408 complete schedule projections with the previous sorter across flat and nested tasks, 11 scopes, eight sort settings, four board modes and two output formats. The replay runs with Full Keyboard Access enabled on this Mac. The keyboard test delivers Tab to the first responder in a background window and checks that the focus image changes. It also checks for accessibility children. It does not simulate system-wide focus routing or a VoiceOver session. The batching tests passed under both deadlines.

## Iterations

The [attempt log](tasks-controlled-attempts.csv) includes all completed trial pairs, even when rejected by the load gate. Each experiment is separate. Test-only diagnostics and compiler runs are outside the trials.

* `run-full` was the two-pair quiet pilot. Both pairs failed the CPU criteria.
* `moderate` used the earlier passive AppKit row that restored SwiftUI controls on interaction, plus precomputed sort keys and a 150 ms deadline. Four of nine pairs qualified. The worst candidate sync step was 40.2 ms. Pooled median publication improved slightly from 71.5 to 70.2 ms but edit-only median rose from 38.9 to 53.1 ms.
* `final-run` tested the 32 ms deadline with that earlier row. Three of five pairs qualified before the next launch timed out. Sync steps above 50 ms fell from three to zero, median lag from 66.5 to 55.8 ms and p95 lag from 180.0 to 112.3 ms.
* `native-final` was the fully interactive native cell before caching rendered chips. Four of seven pairs qualified. There were no sync stalls on either side, but the candidate’s very first scroll took 50.1 ms in one qualifying run. Of that step, 33.1 ms was in layout and display. No first steps were discarded. Median publication fell from 60.9 to 48.0 ms, and p95 fell from 131.1 to 96.2 ms. A rejected pair had a 50.3 ms sync step and 279 ms maximum lag with a 9.7-point load mismatch.
* `cached-run` added the artwork cache. Its complete matched results appear above. While the gate was waiting, an exploratory analysis kept attempt 2 together and paired other individually eligible runs from different attempts (controls 5 and 4 with candidates 6 and 10). That yielded a 65.2 to 45.1 ms change in median lag. It lacked temporal pairing and is excluded from the four-pair comparison.

## Later workspace changes

During the long load-gated run, concurrent work replaced the window wrapper with `TaskWindowContent`, revised the cell artwork cache and changed selection observation. The four matched pairs above measure the frozen cached snapshot from before those later revisions. The replay now selects the production `taskDesktop` entry point when present, with the original SwiftUI root for older builds. A later optimized desktop build passed a separate compatibility replay with 19 native cells, keyboard checks, highlights, schedule and split-pane verification. Two five-minute gate timeouts prevented any complete matched desktop pair. The second stopped with three consecutive 0% idle samples. No desktop timings were pooled with the cached snapshot.

## Workload and controls

The optimized macOS Tasks window mounted the production SwiftUI root and AppKit list. Each launch copied the same two-replica SQLite seed used in the [prior comparison](TASKS_SYNC_PUBLICATION.md), verified byte for byte. It contains 10,000 tasks, 8,171 visible in All, 64 projects, 64 tags, a habit and a saved search. Four bursts delivered 24 packets in 12 batches through the real transport on a utility queue. Six batches inserted records and six edited them. The replay uses local delivery and excludes live CloudKit traffic and device notifications.

Each phase scrolled 96 points per step for 48 steps down and 48 back. Elapsed time includes layout, display, Core Animation flush and the 16.7 ms run-loop interval. This measures elapsed scroll steps. Actual frame delivery was outside the test. Publication lag runs from the end of a batch's store commit through the completion of model refresh. Several commits can share one publication. The replay checks the resulting order against a fresh model, visible IDs, synced bodies, footer geometry, highlight changes and overlapping refreshes across panes. Renderer and keyboard checks run after both timed phases.

Two preliminary quiet pairs failed the original idle requirements (80% pre-launch mean, 75% during, minimums of 75% and 65%). Neither was reused. We ran new trials under the moderate-load policy. The [runner](../../scripts/controlled-task-sync.py) alternates launch order across accepted pairs. Before each launch it requires three consecutive one-second CPU idle readings of at least 60%, averaging at least 65%, and a one-minute load average at most the logical CPU count. During each run, including the app itself, every sample must be at least 50% idle, with mean idle at least 60%. Pair means must be within five percentage points. Both runs with sync must publish all 12 batches before scrolling ends. No elapsed time or latency determines eligibility. The gate measures aggregate load and cannot exclude subsecond scheduling or compositor delays.

The SHA-256 of the 24-packet feed was `68677554fcb0f8cc63c48c258d15e14575d2f0b7d706f06899910025155ee554`. The cached experiment used the same immutable binaries and seed through all retries. The runner now fingerprints both binaries, both replay executables and every seed file when starting and resuming a new experiment.

## Reproduction

Use a fresh temporary directory under `/tmp/haru-interactions.XXXXXX`. Build each snapshot with its matching release Rust archive and the same bindings and scene library. Keep the control under `$work/Tasks` and the candidate under `$work/after/Tasks`. Use the original `$work/seed-Tasks` for both. A newly generated fixture has different IDs and timestamps. The build script caches the compiled module, so use a fresh directory for each revision.

```sh
# In the control checkout with its release archive
scripts/build-sync-bench.sh "$work" Tasks
# In the candidate checkout with its release archive
scripts/build-sync-bench.sh "$work/after" Tasks
python3 scripts/controlled-task-sync.py "$work" --load moderate --pairs 4 --max-attempts 36 --out "$work/controlled"
```

If the five-minute launch gate times out, rerun the last command with `--resume`. A partially completed pair does not qualify. The order of the next launch is determined by the number of accepted pairs. The original seeds, app module directories and logs are temporary local benchmark artifacts.

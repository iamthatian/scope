# Offline Mermaid measurements

## On-demand rendering and first-paste latency

The shared macOS editor starts a bundled HaruPreview process on the first uncached request. The worker owns WebKit, including page creation, navigation and JavaScript callbacks. The editor exchanges bounded binary property lists over an inherited local socket. A serial queue handles process startup, IPC and bitmap decoding. Memory and encrypted disk lookups stay in the parent. The worker is reused for 12 seconds after success. Timeout, cancellation of the last listener and failure discard the worker. No WebKit setup runs at app launch.

### What stalled

The earlier 153.2 ms interval occurred after a 25.7 ms paste. That trace had no stack or phase breakdown, so the exact cause of that particular interval is unknown. A separate sample of the previous path caught synchronous WebKit page setup, font registration and display-link initialization on the main thread. The new harness times insertion plus layout separately from the interval until the main actor resumes after an 8 ms sleep. This second interval includes scheduling and all intervening work.

In a 40-launch experiment with a utility-priority helper, the longest control gap was 70.6 ms, including 67.4 ms waiting to resume. Moving WebKit out of the editor reduced that wait but made the first preview slow under contention. The final worker runs at user-initiated priority. In the final 104 launches the largest helper-mode outlier occurred on the last tick of a 100-node run during compilation. The 73.6 ms gap included 53.3 ms inside the synchronous edit and layout section. This measurement includes preemption and cannot identify a particular AppKit call. The prior 153 ms gap did not recur in either arm.

### Paired macOS results

Each entry shows the median of each run's longest typing interval, then the worst single interval in that group, in milliseconds. Preview columns are median time from paste to vector availability. The control initializes WebKit during launch. The on-demand worker adds no launch setup. The control's median synchronous preparation cost ranged from 85 to 106 ms. These are setup timings only, not end-to-end app launch times.

| Load | Nodes | Runs per arm | Launch warmup gap | Worker gap | Warmup preview | Worker preview |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| No synthetic load | 100 | 6 | 37.5 / 40.7 | 14.4 / 18.6 | 326 | 519 |
| No synthetic load | 5,000 | 6 | 35.4 / 38.3 | 18.6 / 21.8 | 652 | 861 |
| CPU and reads | 100 | 10 | 28.4 / 50.8 | 15.5 / 29.8 | 381 | 625 |
| CPU and reads | 5,000 | 10 | 29.6 / 57.0 | 23.1 / 26.2 | 781 | 1,101 |
| CPU, reads and Notes build | 100 | 10 | 27.9 / 47.9 | 16.4 / 73.6 | 389 | 604 |
| CPU, reads and Notes build | 5,000 | 10 | 31.0 / 48.8 | 22.1 / 35.6 | 810 | 1,101 |

[Individual macOS samples](diagram-first-paste.csv) include handler time, first edit, peak edit plus layout, peak wait, and the zero-based peak tick. Independent maxima can occur on different ticks. The Tasks harness verified every typed character and the original diagram in each run. The editor was in an offscreen window. This excludes cross-app pasteboard transfer, autosave and physical display latency. The 15-core host ran 14 hashing workers plus uncached reads from a 64 MiB scratch file for stress tests. The final group overlapped a two-job macOS Notes build. Development and other compiler activity varied during these runs.

The renderer-only suite also exercised the 5,000-node chain, 1,000-message sequence, 968,020-byte source and both over-limit cases. Repeat hits on successful renders took at most 0.8 ms in this run. A signed sandbox probe with the apps' existing network-client entitlement passed with the bundled resources. A stricter experimental sandbox without that entitlement failed on its first preview. This is separate from internet connectivity. The page policy blocks network loads.

### iOS on demand

The shared iOS renderer creates WebKit configuration, the nonpersistent store, the view and its navigation in separate main-actor turns. The launch delegate and first scene do no speculative work. Only an uncached request initiates this sequence. An experiment that started WebKit 100 ms after presentation instead produced 85–97 ms gaps before the paste and was discarded.

The simulator probe uses an attached UITextView, a 5,000-node tree and 8 ms typing sleeps. Under 14 CPU workers and disk reads, each mode ran twice with a fresh installation. The prior warmup cost 52.5–56.7 ms in the delegate. The new callback measured 0.1 ms. Immediate rendering measured 73.9 and 77.0 ms peak typing intervals. With a 250 ms wait after presentation, the new path measured 84.9 and 82.2 ms versus 55.0 and 54.9 ms with the old launch warmup. Removing launch work therefore still has a first-render cost on iOS. All renders produced the last node and preserved the typed count. This is a small simulator sample, not a physical-device or full clipboard benchmark.

### Reproduce the current tests

- Run `HARU_COLD_BENCH=1 scripts/check-task-workflows.sh --rounds 5` for the fresh macOS editor runs. Add `--stress` for CPU and disk load. Control 1 uses the old launch warmup and control 0 uses the worker.
- Run `python3 scripts/benchmark-cold-editor.py --simulator DEVICE_ID` with a booted iPhone simulator. Add `--stress` to apply the same load. The script creates and removes a temporary probe app for each sample.
- Run `HARU_FIRST_ONLY=5000 HARU_FIRST_DELAY=32 scripts/benchmark-diagrams.sh` for the renderer-only delayed first request.

## Earlier first-paste measurements with launch preparation

In this earlier version each foreground app initializes one nonpersistent WebKit view during launch. It loads an empty page without accessing a document. A first paste during that navigation queues asynchronously. A four-second watchdog releases a failed warmup and resumes pending work through the regular rendering path. An unused view is released after 30 seconds. Successful renders retain a reusable view for 12 seconds and use a fresh page for the next object.

The macOS measurements below cover 60 fresh launches of the shared rich editor harness on a 15-core Apple silicon Mac. Each pair used the same binary, alternating warmup enabled and disabled. Five runs per size, configuration and workload. The harness starts with an empty editor, pastes a tree, then types on an 8 ms sleep loop until the vector is available. It verifies every typed character and the original diagram source. The test uses a temporary directory and bypasses persistent cache hits. Paste measures the paste handler with a synthetic pasteboard item. It excludes clipboard transfer from another application and autosave. All intervals include scheduling and layout, and do not represent display frame times.

Each gap column shows the median of the longest interval in each run, followed by the worst individual interval. Preview times are medians from paste to vector availability with warmup enabled.

| Workload | Nodes | Cold gap (ms) | Warmed gap (ms) | Preview (ms) |
| --- | ---: | ---: | ---: | ---: |
| No added load | 100 | 74.0 / 354.2 | 34.9 / 38.7 | 302.2 |
| No added load | 5,000 | 74.1 / 109.9 | 33.5 / 36.3 | 572.7 |
| CPU and reads | 100 | 122.3 / 143.6 | 53.8 / 78.2 | 381.7 |
| CPU and reads | 5,000 | 79.1 / 117.4 | 27.0 / 119.1 | 654.3 |
| CPU, reads and overlapping build | 100 | 169.5 / 243.8 | 50.4 / 153.2 | 393.7 |
| CPU, reads and overlapping build | 5,000 | 126.1 / 169.7 | 54.1 / 115.7 | 837.5 |

The load used 14 CPU workers and a reader repeatedly scanning a 64 MiB scratch file with the OS file cache disabled. The overlapping build was a simulator build with two build jobs. The workload varied over its duration. One loaded 5,000-node run still had a 97.1 ms paste and a 119.1 ms input interval. Warmup reduces typical stalls but cannot guarantee a latency ceiling. The setup itself costs launch time. Its median was 71–80 ms without load and 84–108 ms in the loaded groups. The slowest launch setup took 430 ms during the overlapping build. A separate probe after a 32-second idle period rendered 5,000 nodes with a peak interval of 60 ms during compilation.

### iOS simulator

The simulator probe runs a visible UITextView, waits 250 ms after attachment, then types during a 5,000-node render. Two launches per mode per workload, in reverse order for the second set. It checks the last node in the vector and the full typed count. This exercises the shared renderer with UIKit, not the full app clipboard flow or physical hardware.

| Workload | Typing only, peaks (ms) | Cold, peaks (ms) | Warmed, peaks (ms) |
| --- | ---: | ---: | ---: |
| No added load | 99.6 / 15.2 | 403.8 / 64.0 | 41.3 / 45.2 |
| CPU and reads | 141.5 / 12.9 | 779.5 / 112.1 | 59.1 / 61.2 |

Warmed launch setup took 36–48 ms in these comparisons. An earlier probe started typing immediately from a SwiftUI startup task during a build with an unattached text view. It observed a 616 ms interval and 2.18 seconds of setup. That run combines scene startup with simulated typing and is not directly comparable to the visible-editor samples.

## Earlier warm renderer measurements before launch preparation

These are local macOS measurements from three runs with no concurrent app builds. They describe this machine and workload. They are not performance guarantees. The shared rich editor was exercised in the Tasks harness. The renderer was already warm when the paste loop began.

| Input | Median paste | Median time to preview from paste | Longest interval between edits across runs |
| --- | ---: | ---: | ---: |
| 100-node tree | 0.6 ms | 59.8 ms | 11.6 ms |
| 500-node tree | 0.5 ms | 83.8 ms | 12.7 ms |
| 1,000-node tree | 0.6 ms | 118.7 ms | 12.9 ms |
| 2,500-node tree | 0.9 ms | 197.1 ms | 13.4 ms |
| 5,000-node tree | 1.1 ms | 342.6 ms | 15.3 ms |
| 968,020-byte source with padding comments | 14.8 ms | 65.9 ms | 10.7 ms |

The editor test calls the paste handler with a string and a pasteboard item, then inserts characters with an 8 ms sleep between edits. It checks the resulting text, preserved source and the zoom button on the full 5,000-node vector. Paste timings exclude external clipboard acquisition and autosave. Intervals include the sleep, layout, typing and scheduler delays. They do not measure display frame time.

The separate native text view probe rendered a 5,000-node chain in 373–477 ms. A 5,001-node tree and an oversized input were rejected. The first render in a new process had a longer input interval of 82–84 ms. Three follow-up runs priming the first text edit before starting WebKit still had 73–111 ms peak intervals on the first render. An earlier run under simultaneous builds and simulator startup reached 584 ms. Cold WebKit initialization can still cause a noticeable hitch. Memory cache hits and encrypted disk cache hits bypass WebKit.

A separate iOS simulator probe rendered a 5,000-node tree in both light and dark mode and checked the custom CSS output. It did not simulate typing on a physical device.

## Reproduction

- Run `scripts/benchmark-diagrams.sh` in a fresh process for the native text view probe.
- Run `HARU_EDITOR_ONLY=1 HARU_DIAGRAM_BENCH=1 scripts/check-task-workflows.sh` for the rich editor probe.
- Run `scripts/check-inline-rendering.sh` for preview pixels, configuration, CSS restrictions, cache validation, priority, and cancellation.

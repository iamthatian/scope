# Phase 8 performance audit

30 December 2026 · Tasks, Notes and Journal

## Where to spend the next optimization pass

1. **Open records on Mac.** All 24 Tasks opens, 22 of 24 Notes opens and all 24 Journal opens exceeded 16.67 ms of synchronous work. Start with Tasks. Measure how much time goes to replacing the list, constructing the inspector and laying out text separately.
2. **Check selection invalidation in Journal and Notes.** Journal exceeded 16.67 ms on 18 of 20 selection changes and Notes on 10 of 20. Trace how many visible cells redraw on a single toggle. In the full desktop Time Profiler recordings, the nearest application frame was [LibraryCell.render](../../apple/Packages/HaruWorkspace/Panes/LibraryCell.swift) for 191 Journal and 165 Notes main-thread samples.
3. **Separate window resizing from model updates in Tasks.** All 48 resize operations exceeded 8.33 ms. The full Tasks recording includes [TaskWindowContent.refresh](../../apple/Apps/Tasks/Window/TaskWindow.swift) on 570 of 5,274 main-thread sample stacks. Instrument unchanged pane refreshes before deciding what to skip.
4. **Check text measurement and image decoding on hardware.** [PhoneRecordCell.measure](../../apple/Phone/RecordViewport.swift) calls label sizing during fitting and placement. Its size helper was the nearest app frame on 193 Tasks, 180 Notes and 380 Journal main-thread samples on the simulated iPad. The corresponding iPhone simulator counts were 211, 208 and 411. Test reuse with changing width, content and Dynamic Type. Check the actual thumbnail call sites for main-thread work before changing the decoder.

Sample counts cover the whole recorded run, including startup and synthetic data setup on mobile. These are leads for targeted traces. They do not attribute a specific operation's duration to an individual method.

## Mac results

Optimized Swift and release Rust on a 48 GB MacBook Pro running macOS 27.2.1. Each app opened the same synthetic library twice in a single process. Values are **first / second window p95 in milliseconds** from unprofiled runs. The clock includes the action, layout, window display work and transaction flush. Deferred work and presentation to the screen can happen later.

| Product | Scroll (100) | Resize (24) | Open (12) | Toggle selection (10) | Footprint after close, MiB |
|---|---:|---:|---:|---:|---:|
| Tasks | 4.92 / 4.71 | 18.87 / 16.71 | 76.13 / 44.63 | 21.91 / 14.65 | 78.1 / 82.4 |
| Notes | 4.96 / 5.20 | 11.82 / 14.77 | 33.83 / 21.76 | 28.27 / 22.26 | 55.6 / 59.7 |
| Journal | 6.12 / 6.62 | 5.14 / 5.82 | 53.09 / 29.10 | 36.77 / 26.12 | 61.6 / 66.3 |

At 10 or 12 observations, nearest-rank p95 is the maximum. Each host and model was released after both closes. The process retained roughly 4–5 MiB more after the second close in each product. Two cycles cannot establish whether the increase plateaus. The release test exercises additional product-specific screens before closing.

Of 200 list scroll actions per app, 6 Tasks, 17 Notes and 57 Journal samples exceeded the 5 ms preparation target. All 600 stayed within 8.33 ms. These are workload thresholds. Display-link observations are separate below.

## Mac display cadence and component costs

Each window ran 300 scrolling callbacks at 60 Hz and 300 at 120 Hz, then closed. The reported p95 is the time inside the callback through the transaction flush. Late returns finished after the display link's target time. Gaps count intervals above 1.5 times the median. Each rate has 600 callbacks and 598 intervals across two windows. Simulated phone profiling overlapped some desktop component runs.

| Product | Observed Hz | Scroll p95 ms (1 / 2) | Late returns | Gaps |
|---|---:|---:|---:|---:|
| Tasks | 60 | 3.22 / 3.44 | 0 | 0 |
| Tasks | 120 | 3.27 / 3.17 | 0 | 0 |
| Notes | 60 | 3.08 / 2.83 | 0 | 0 |
| Notes | 120 | 2.77 / 3.49 | 0 | 0 |
| Journal | 60 | 4.29 / 5.44 | 0 | 0 |
| Journal | 120 | 4.31 / 4.41 | 0 | 0 |

The next table uses 40 samples per window, shown as first / second p95 in ms. Pickup builds a real drag image for a visible row. Tasks uses its list preview, Notes and Journal create reference dragging items. Insert adds one Hangul character to the native editor and forces text layout. Thumbnail measures in-memory JPEG decoding through the production preview helper. These isolate pickup, typing and decoding costs, excluding gesture travel, drop commit, disk reads and autosave.

| Product | Pickup | Insert | Thumbnail |
|---|---:|---:|---:|
| Tasks | 5.17 / 1.94 | 0.81 / 1.33 | 4.37 / 8.72 |
| Notes | 3.05 / 3.08 | 1.50 / 0.47 | 7.56 / 7.75 |
| Journal | 1.20 / 1.71 | 0.95 / 0.97 | 8.47 / 8.89 |

The separate Tasks resolver check handled 2,000 alternating hover points with a median of 2.07 ms for a 1,000-ID selection. It issued one proposal change per pass. This measures the resolver alone.

## Mobile measurements

Unprofiled, optimized runs on iOS 27.3 simulators. Each scroll pass used 300 display-link callbacks. Other columns report p95 over 24 operations. Both simulators capped the two passes at 60 Hz. Each device completed 1,794 measured intervals across three products with zero gaps above 1.5 times the median. The simulators shared a host with background builds, so treat small differences as noise.

| Simulator | Product | Scroll p95, ms (1 / 2) | Selection | Open + text layout | Edit + save | Thumbnail | Footprint after scroll, MiB (1 / 2) |
|---|---|---:|---:|---:|---:|---:|---:|
| iPhone 17 | Tasks | 2.92 / 2.14 | 10.28 | 11.22 | 13.86 | 11.43 | 97 / 97 |
| iPhone 17 | Notes | 2.57 / 2.13 | 8.11 | 11.72 | 10.81 | 11.03 | 92 / 92 |
| iPhone 17 | Journal | 3.10 / 3.17 | 10.03 | 11.90 | 13.26 | 10.89 | 100 / 101 |
| iPad Pro 13″ | Tasks | 2.94 / 2.06 | 9.54 | 10.97 | 15.15 | 10.50 | 97 / 97 |
| iPad Pro 13″ | Notes | 2.50 / 1.99 | 8.88 | 8.88 | 14.69 | 11.96 | 91 / 91 |
| iPad Pro 13″ | Journal | 3.17 / 3.31 | 13.21 | 16.65 | 18.49 | 10.89 | 97 / 97 |

[DisplayAudit](../../tests/ux/DisplayAudit.swift) measures list scrolling, multi-selection, selecting a record and laying out a separate native text view, a one-character model edit with save, and decoding a 600-pixel preview from a flat blue 2048 × 1536 JPEG in memory. The open measurement excludes full detail navigation. Thumbnail timings exclude file and network access. The memory figures describe simulator processes. Each run seeds a new 1,000-record library.

The nine Time Profiler captures are in the local `build/phase8/traces` directory. Timing logs, exported tables and the main-thread summary are in `build/phase8/results`. The simulator Time Profiler runs include the cost of seeding the library. Instruments warned that one table lacked an input source. The exported time-profile tables contained main-thread samples and application symbols. The Tasks Mac recording reached its time limit during the second window cycle. Timing and teardown results come from separate runs that completed.

## Hardware follow-up

A paired iPhone 17 became unreachable before installation. No physical iPad was available. No test app was installed on a personal device. Physical-device frame cadence, thermal behavior and power remain unmeasured. Use the same release fixture on hardware, verify the observed refresh rate and record Power Profiler separately from the timing run. Exclude seeding, align the active workload duration and record an idle control. Compare energy only on the same device at the same brightness and power settings.

## Reproduction

Use a local Apple Silicon development checkout with Xcode and the release FFI library built. The fixtures seed 1,000 records with the same repeating multilingual text and numbered search keys in disposable stores. IDs and creation times vary. UI, layout and available interactions follow each product. Never use a personal library for a replay.

```sh
HARU_BENCH_COUNT=1000 HARU_CYCLES=2 HARU_AUDIT=1 scripts/bench-views.sh
HARU_BENCH_COUNT=1000 HARU_CYCLES=2 HARU_AUDIT_COMPONENTS=1 scripts/bench-views.sh
scripts/bench-drop.sh
for app in Tasks Notes Journal; do
  HARU_AUDIT=1 scripts/bench-phone-lists.sh "$app"
  HARU_AUDIT=1 HARU_BENCH_DEVICE=com.apple.CoreSimulator.SimDeviceType.iPad-Pro-13-inch-M5-16GB scripts/bench-phone-lists.sh "$app"
done
```

Set `HARU_TRACE=1 HARU_TRACE_TEMPLATE='Time Profiler'` for a separate recording. The Mac `budget` lines report action, sample count and counts above 5, 8.33 and 16.67 ms. Mobile reports those counts as over5, over8 and over16. The two 300-step scroll passes request 60 and 120 Hz capped to the screen maximum. Read the observed frequency and requested rate, since a simulator can cap both passes at 60 Hz. A gap exceeds 1.5 times the observed median interval. A gap alone cannot identify the number of frames presented by the GPU.

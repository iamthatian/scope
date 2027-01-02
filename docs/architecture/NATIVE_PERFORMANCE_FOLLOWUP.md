# Phase 9 · Native list performance and device validation

31 December 2026 · Tasks, Notes and Journal

## What changed

- On iPhone and iPad, [record cells](../../apple/Phone/RecordViewport.swift) reuse a label's measurement between fitting and placement at the same width. Each label holds one size. A new binding, reuse, offscreen text discard or a sizing trait change invalidates it. No record content or decoded images enter this cache.
- On Mac, [Tasks](../../apple/Apps/Tasks/Views/List/TaskListTable.swift) keeps pending height changes through consecutive resizes and invalidates previously measured rows. Untouched rows retain their fixed fallback heights.

## Physical iPhone 17

iOS 27.3.1, release builds, 1,000 synthetic records per app. Each cell shows p95 milliseconds for the Phase 8 build → Phase 9 build. Each run used a fresh app container. The [display workload](../../tests/ux/DisplayAudit.swift) takes 300 samples per scroll pass and 24 per other operation. Open includes selection and a separate text view layout. Save includes a one-character edit. The isolated JPEG decode measures synchronous work in memory. It does not measure the latency of loading an attachment in the UI.

| App | Scroll 60 Hz | Scroll 120 Hz | Selection | Open and layout | Edit and save | JPEG |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Tasks | 7.819 → 8.128 | 6.579 → 6.404 | 24.263 → 26.838 | 32.058 → 32.790 | 27.675 → 31.061 | 25.123 → 25.391 |
| Notes | 7.234 → 7.618 | 6.714 → 6.496 | 21.022 → 19.364 | 28.136 → 26.980 | 27.186 → 27.463 | 25.403 → 25.602 |
| Journal | 10.682 → 10.096 | 8.248 → 8.053 | 33.323 → 33.110 | 35.096 → 35.530 | 34.449 → 34.140 | 27.321 → 26.735 |

All three new runs observed 60 and 120 Hz respectively, with zero callback intervals above 1.5 times the median. A display-link callback does not establish GPU presentation. Scroll p95 at 120 Hz fell slightly in all three apps. All three still exceeded the 5 ms target. Tasks selection and save were slower. A single run per build cannot establish a sustained gain or regression.

The iPad simulator completed all three workloads at a 60 Hz cap. The first pass had scroll p95 of 3.240 ms for Tasks, 3.207 ms for Notes and 4.061 ms for Journal. These were smoke checks during other build activity. No physical iPad was available.

## Power Profiler

Separate 19-second launches of the new builds included startup and fixture setup. Values below are duration-weighted averages of the target process's nonmissing Instruments `ProcessSubsystemPowerImpact` samples. Parentheses show the summed sample duration for each subsystem. Samples can cross recording boundaries. These scores have no conversion to watts or battery life here.

| App | CPU impact | Display impact | GPU impact |
| --- | ---: | ---: | ---: |
| Tasks | 3.08 (19.0 s) | 1.10 (19.0 s) | 0.04 (20.6 s) |
| Notes | 2.92 (19.0 s) | 1.10 (19.0 s) | 0.03 (18.5 s) |
| Journal | 2.29 (18.1 s) | 1.11 (18.1 s) | 0.05 (17.6 s) |

The phone was plugged in. Instruments reported battery drain unavailable on external power. A wireless run on battery is needed for drain estimates. The temporary apps were removed and the device inventory was checked after profiling.

## Mac

The [interaction benchmark](../../tests/ux/InteractionBench.swift) now times the action, explicit layout, and display plus transaction flush separately for opening, selection and resizing. Work that runs synchronously inside the action, including layout triggered by window resizing, counts toward that action. Each window runs 24 resizes, 12 opens and 10 selection changes. With this few samples the p95 for open and selection is the slowest sample. The selection workload repeatedly enters and exits multi-select, so it also exercises changes in text width.

First candidate release run, compared with the [archived Phase 8 measurements](NATIVE_PERFORMANCE_AUDIT.md). Values are p95 milliseconds for the first / second window, old → new.

| App | Resize | Open | Selection |
| --- | ---: | ---: | ---: |
| Tasks | 18.87 / 16.71 → 18.41 / 13.13 | 76.13 / 44.63 → 77.75 / 48.16 | 21.91 / 14.65 → 23.65 / 15.96 |
| Notes | 11.82 / 14.77 → 16.29 / 18.87 | 33.83 / 21.76 → 33.43 / 47.84 | 28.27 / 22.26 → 35.07 / 44.85 |
| Journal | 5.14 / 5.82 → 14.89 / 6.85 | 53.09 / 29.10 → 76.11 / 54.55 | 36.77 / 26.12 → 41.49 / 58.38 |

The opening breakdown from that run points to layout across all three apps. These are independent p95 values, so the columns cannot be added.

| App | Action | Layout | Display and flush |
| --- | ---: | ---: | ---: |
| Tasks | 0.50 / 0.59 | 66.66 / 41.64 | 10.63 / 7.29 |
| Notes | 0.54 / 0.67 | 26.50 / 38.11 | 6.43 / 10.56 |
| Journal | 0.69 / 0.82 | 66.20 / 44.84 | 9.75 / 9.83 |

The old and new release executables were also run consecutively per product to check sensitivity to machine load. Each run seeded its own 1,000-record library. The builds span other workspace edits, including an editor change, so these comparisons do not isolate a single patch.

| App | Resize | Open | Selection |
| --- | ---: | ---: | ---: |
| Tasks | 24.40 / 15.77 → 17.89 / 18.03 | 110.59 / 51.80 → 100.52 / 48.04 | 29.06 / 17.88 → 29.86 / 16.57 |
| Notes | 19.09 / 13.51 → 18.59 / 16.50 | 29.94 / 27.03 → 33.23 / 40.36 | 35.90 / 26.25 → 36.04 / 40.51 |
| Journal | 12.27 / 6.23 → 20.42 / 7.12 | 70.62 / 34.86 → 100.82 / 57.97 | 42.78 / 43.11 → 57.82 / 54.70 |

## Decision

Keep the Tasks height invalidation change. The first resize pass improved in both comparisons, while second-window results were mixed. Keep the shared UIKit measurement reuse and benchmark instrumentation. Revisit record opening by profiling the explicit layout call with a fixed editor and identical source snapshots. The measured workloads still miss the frame targets.

The Mac Notes and Journal candidates retained the table index on geometry changes and updated the checkmark without repeating text layout on selection-only changes. Opening and selection were slower in the paired runs. Both candidates were withdrawn, restoring the original two library files. Their Mac numbers above describe the experiment. The comparisons used isolated source snapshots. Concurrent workspace edits were excluded.

Both Mac windows released their host and model in all paired runs. Native Notes and Journal checks passed twice each on the candidate release builds. An initial Notes debug check failed at the deselection assertion in NativeLibraryChecks.swift. The isolated debug rerun passed both cycles. The cause remains unresolved.

To reproduce the timing breakdown, run the Mac workload from the [audit](NATIVE_PERFORMANCE_AUDIT.md) with HARU_AUDIT=1. Keep comparison runs sequential and separate from profiling.

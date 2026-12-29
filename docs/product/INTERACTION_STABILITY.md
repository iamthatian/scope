# Interaction stability measurements

The comparison used a copy of the working tree taken before the changes. The local tree already contained edits, so HEAD does not represent the baseline. Each script uses optimized Swift and synthetic data. To compare another revision, pass its saved `apple` directory as the first argument. Run without an argument to check the current implementation.

| Workload | Before | After |
| --- | ---: | ---: |
| 2,000 movements within one point of the drop midpoint | 2,000 proposal changes | 1 initial proposal |
| 24 thumbnail requests for one image | 24 reads | 1 read |
| 24 thumbnail requests for four images | 24 reads | 4 reads |
| 24 distinct thumbnails | 24 reads | 24 reads |
| 120 scroll steps in the shared list viewport | 121 model offset writes | 0 writes |
| Notes-style list, five rows inserted above the viewport | 0 pt drift | 0 pt drift |
| Task table, five rows inserted above the viewport | 170 pt drift | 0 pt drift |
| Task table, top row deleted | 34 pt drift | 0 pt drift |
| Task table, insertion immediately above an edited task | 34 pt drift | 0 pt drift |

## Release timings

These are milliseconds per batch. Each pair compares the same harness before and after. The second pass overlapped whole-app Swift compilation, which made timings substantially noisier. Neither pass measures full UI frame latency.

| Batch | First pass before → after | Loaded repeat before → after |
| --- | ---: | ---: |
| Drop, 1 selected task | 2.75 → 2.58 | 8.66 → 2.23 |
| Drop, 100 selected tasks | 9.48 → 2.65 | 55.09 → 2.27 |
| Drop, 1,000 selected tasks | 67.16 → 2.59 | 625.65 → 2.45 |
| Gallery, 1 distinct key | 55.72 → 11.48 | 125.63 → 47.78 |
| Gallery, 4 distinct keys | 47.20 → 9.17 | 59.17 → 49.81 |
| Gallery, 24 distinct keys | 44.95 → 34.42 | 121.17 → 76.90 |

The drag resolver builds its membership set once at session start. The update workload stays near constant across the measured selection sizes. Thumbnail sharing helps when the same content appears more than once. Distinct keys require the same number of reads, so the timing difference for that case may be ordinary scheduling variance.

## Reproduction

- `scripts/bench-drop.sh` runs the production session and drop resolver with identity-only task records. It alternates y = 19 and 21 on a 40 pt row, checks deliberate crossings and a change of target, and verifies cleanup on cancellation. Timing covers 2,000 updates, excluding drag setup, with the median of 11 runs.
- `scripts/bench-gallery.sh` uses an in-memory 2048 × 1536 JPEG and the real ImageIO thumbnail path. It creates a fresh gallery cache for each of nine runs. A separate cancellation check verifies that a second reader still gets its image and the cache remains usable.
- `scripts/bench-viewport.sh` hosts the shared SwiftUI modifier with 10,000 fixed-height rows. It checks that navigation samples the same 1,440 pt offset after scrolling and that the same content remains in place after insertion.
- `scripts/check-interaction-stability.sh` exercises the production anchor methods with 10,000 rows in an NSTableView and checks the current menu corridor geometry for left and right opening panels. The baseline table uses an ordinary reload without compensation. The geometry checks do not replay live popover events.

## Interpretation

The table reports work avoided and displacement. The measurements do not establish whole-app frame times, battery savings or latency during a real CloudKit merge. The SwiftUI list already held its position in the insertion fixture, so the change removes the continuous offset callback while retaining framework positioning. AppKit needs explicit compensation for structural reloads. Navigation, explicit reveals, live scrolling and folding take precedence.

An experiment replacing the hover router's weak hash table with a dictionary did not improve end-to-end dispatch consistently. The original registration structure was retained.

# Native canvas

In a saved note, open **Related items → Whiteboard**. Add a text card, pin another note, or choose an image from Files or Photos. Drag the top handle to move a card. Use **Connect** and select another card to set one outgoing connector. Removing a pin leaves the source note intact.

- The pen draws a stroke with a choice of four colors and four widths. The eraser removes whole strokes. Select the hand to pan or drag a stroke.
- Drag a selection rectangle or tap the multiple-selection control and select individual objects. Drag any selected object to move the set. The board constrains the group as a whole at its coordinate limits.
- Ink and drag previews stay transient. A finished stroke, group move, erase or group removal uses one revision-checked note save. Undo and redo use the Notes library history.

## Shared manipulation tools

- In Notes, tap a card or stroke. Use the checkmark or selection rectangle to select several, then choose **Group**. Select a member to move, transform, ungroup or remove the group. Double-click still edits an individual text card. Toggle **Snap and show guides** in the zoom menu.
- In a Tasks sketch, choose the pointer, turn on **Select multiple**, click each mark and choose **Selection → Group**. Turn off multiple selection to transform a temporary set. The Selection menu also reorders, duplicates or deletes the set. A duplicated group gets its own identity. **Snap** toggles alignment.
- Drag the lower-right handle to resize proportionally from the center or the top handle to rotate. Both have fixed screen-size controls and accessibility adjustments. Moving aligns edges and centers within six screen points. Pink guides mark matching axes. Scaling snaps near quarter increments of the initial size and rotation near multiples of 15°. Scale is limited to 10%–1,000% of the original.
- A single object uses its local axes. A set uses a common pivot at the center of its combined bounds. Drag previews leave the stored document unchanged. A completed transform is one history entry.

Each member holds an optional group ID, uniform scale and rotation in radians. Groups are flat. Regrouping replaces previous membership. Group IDs stay with each independent card during replication. A concurrent change to a single member can change that member independently. Old documents default to identity transforms. Older Notes clients may ignore these fields and discard them on a subsequent edit.

## Data and rendering

The note owns a map of cards. Each card is an independent Loro map entry under a b: key. Its geometry and payload change atomically. Separate cards can merge concurrently. Same-card edits resolve as one value. Missing connector targets are skipped. Pin titles resolve locally. Images retain original bytes in the existing domain-scoped attachment store and sync outbox. The board references the image digest. Board images count as references during media validation, backup and restore. The body remains unchanged. Thumbnail decoding uses ImageIO with a 1024-pixel limit. Original files are limited to 32 MiB.

The Notes board uses a viewport-sized NativeDrawing surface with Core Graphics connectors. A packed Swift R-tree indexes node and edge bounds once per scene. The query returns draw order. During a drag, BoardMotion projects the moving objects and their incident edges over that index. Overview starts below 40% zoom and switches at 38% and 42% to prevent flicker. VoiceOver keeps detailed cards accessible at every zoom. Small overview strokes share an evictable cache per viewport with an 8 MiB cost limit. The relationship graph retains its own Metal renderer.

On iOS, choose Image → Sketch to attach handwriting, then select the card and choose Edit to reopen it. The board stores a PencilKit source digest and a separate PNG preview digest. Both participate in media validation, archive export and replication. Editing uses an isolated sheet with local undo and an iOS 17 ink version limit. Attach commits the card. Existing pressure strokes stay editable in their original representation. The Mac displays the preview and can move or delete the card. Unattached handwriting is transient.

Notes and Tasks share CanvasDocument v1. Each element has an ID, order, geometry and typed content. Order ties resolve by ID. Notes constructs a whiteboard from the per-card map, preserving lexical card order and deriving connector IDs from their source slot. Opening a board leaves its stored representation untouched. Journal is a reserved document mode.

Tasks sketches use the same drawing host, camera and stroke painter. Opening an old `haru-board-v1:` PNG derives stable document and mark IDs. Saving writes a `haru-canvas-v1:` document inside the 1280 × 720 PNG. Reordering and moving preserve mark IDs and local samples. Older clients can display the preview. The Rust reader rejects unsupported versions and unknown fields so the editor cannot silently discard future data.

For saved Notes, editBoard accepts puts, absolute positions and removals against one revision. Rust checks the revision and library generation, removes dangling connectors on deletion and records the inverse for touched cards. The transaction updates the affected Loro keys and modification time. It retains the full validated SQLite note, replica checkpoint, history and sync outbox. Board-only mutations leave search inputs and external note relationships unchanged. Each store can reuse one committed note projection when identity and library generation match and no caller retains it. Switching notes, intervening writes and failed edits force a reload. New drafts and changes that also edit prose use the original save path.

## Reproduce the measurements

- `scripts/check-canvas.sh` runs spatial comparisons, bitmap rendering, drag projection and editable sketch round trips. Add `--with-bindings` to exercise the Swift to Rust transaction in memory. Add `--handles` for an opt-in foreground Mac window that simulates two drags and verifies exactly one commit per gesture.
- `scripts/bench-canvas-document.sh` measures whiteboard construction separately from drawing.
- `scripts/check-shared-ui.sh` type-checks shared code for all three simulator targets.
- `cargo test --locked --offline -p haru-model -p haru-core --test canvas -p haru-storage --test board` checks native dispatch, replication, undo, validation and media.
- `scripts/scene-bench.sh` generates the layout. Run `build/canvas/HaruSceneBench.app/Contents/MacOS/HaruSceneBench --once` in a visible Mac session. The iPhone target is in `tests/scene/SceneBench.xcodeproj`.
- `cargo run --locked --offline --release -p haru-storage --example board_edit` compares both commit paths. Append `-- --reload` to also hold the last returned revision during each subsequent edit and force a SQLite reload.

## M5 Pro at 2×, 2026-12-31

Both renderers used the same standalone palette, 360 × 420 point viewport, 60 Hz request, 30 warmups and 180 completed updates per phase. The board has 2,000 cards, 1,960 connectors and 1,000 pressure strokes of 64 samples. The generated DAG has 500 nodes and 600 edges. The detail fixtures retain simplified SwiftUI tiles for comparison.

| Workload | Old → native updates/s | Old interval p50/p95 ms | Native interval p50/p95 ms | Old → native surface p95 ms |
|---|---:|---:|---:|---:|
| Board 25% | 60.1 → 60.0 | 16.654 / 21.739 | 16.669 / 16.872 | 0.179 → 0.601 |
| DAG 25% | 59.9 → 60.0 | 16.661 / 21.814 | 16.665 / 16.835 | 0.096 → 0.520 |
| Board drag 100% | 59.9 → 60.0 | 16.688 / 22.482 | 16.659 / 16.835 | 0.088 → 0.104 |
| DAG select 100% | 60.0 → 60.0 | 16.305 / 22.049 | 16.666 / 16.808 | 0.096 → 0.095 |

A second paired run used the same fixtures after the rendering smoke test was added.

| Workload | Old → native updates/s | Old interval p50/p95 ms | Native interval p50/p95 ms | Old → native surface p95 ms |
|---|---:|---:|---:|---:|
| Board 25% | 59.0 → 59.7 | 16.666 / 21.919 | 16.661 / 16.930 | 0.294 → 0.727 |
| DAG 25% | 60.0 → 60.0 | 16.646 / 18.457 | 16.651 / 16.829 | 0.149 → 0.663 |
| Board drag 100% | 60.0 → 60.0 | 16.657 / 21.196 | 16.660 / 16.957 | 0.098 → 0.131 |
| DAG select 100% | 60.0 → 60.0 | 16.646 / 22.021 | 16.661 / 16.791 | 0.113 → 0.088 |

Intervals track completed callbacks for the old renderer and completed draw calls for Core Graphics. Neither measures display presentation. Old surface time included Metal submission, while native time measures CPU drawing. The initial uncached native board measured 3.562 ms surface p95 and 17.447 ms interval p95. Core Graphics exposes no corresponding command-buffer GPU sample. Both runs took place on a development machine with concurrent work. Hardware Pencil latency and sustained phone performance remain unmeasured.

The 100,000-query fixture returned 6,614,674 hits over 10,000 objects. The original unsorted C loop measured 0.531 µs/query. Including allocation and sorting through the Swift query API, the original took 2.522 µs and the packed tree took 1.206 µs. The 500 reference comparisons include boundary contacts.

### Commit timings

Median of three consecutive runs per path after limiting undo construction to affected cards. Each run includes two untimed writes followed by 20 measured saves of two cards and a stroke. Times exclude Swift encoding, FFI, encryption and network.

| Objects | save_properties p50 / p95 ms | edit_board p50 / p95 ms |
|---|---:|---:|
| 30 | 0.78 / 1.08 | 0.79 / 0.89 |
| 300 | 4.85 / 5.46 | 4.74 / 5.05 |
| 3,000 | 46.75 / 50.37 | 43.97 / 46.59 |

The first targeted implementation cloned the full board and reached 55.18 ms p95 at 3,000 objects versus 54.01 ms for the original in that run. Results vary with load. Large commits in that run exceeded the 16.7 ms frame budget.

## Unified document and targeted replica updates, 2026-12-31

The same M5 Pro ran the same fixtures. The first column measures one fresh run before changing the replica path. The last two columns give the median of three runs after migration. Each run used two warmups and 20 timed saves per size in memory.

| Objects | Previous edit_board p50 / p95 ms | Current save_properties p50 / p95 ms | Current edit_board p50 / p95 ms |
|---:|---:|---:|---:|
| 30 | 0.36 / 0.60 | 0.35 / 0.52 | 0.18 / 0.24 |
| 300 | 3.08 / 4.03 | 2.48 / 3.31 | 0.66 / 1.23 |
| 3,000 | 24.10 / 26.95 | 24.34 / 27.74 | 6.34 / 6.57 |

At 3,000 objects, updating only affected replica keys brought p95 to 12.67 ms. Reusing the committed projection brought it to 6.47 ms in the next run. Final p95 ranged from 5.89 to 8.50 ms. These warm timings exclude first load, Swift encoding, FFI, encryption, disk and network.

| Workload | Before → after updates/s | Before interval p50 / p95 ms | After interval p50 / p95 ms | CPU draw p95 ms before → after |
|---|---:|---:|---:|---:|
| Board 25% | 60.0 → 60.1 | 16.656 / 16.851 | 16.665 / 16.876 | 0.434 → 0.578 |
| DAG 25% | 60.0 → 60.0 | 16.667 / 16.754 | 16.668 / 16.772 | 0.385 → 0.335 |
| Board drag 100% | 60.0 → 60.0 | 16.661 / 16.822 | 16.668 / 16.802 | 0.073 → 0.079 |
| DAG select 100% | 60.0 → 59.9 | 16.667 / 16.760 | 16.657 / 16.821 | 0.068 → 0.103 |

With a simultaneous Mac app build, three more runs at 3,000 objects gave median p95 values of 45.05 ms for save_properties, 11.74 ms for edit_board and 20.48 ms for edit_board with a forced reload. Reloading a full note can exceed a 60 Hz frame interval even in memory.

SceneBench starts with prepared geometry. Separately, converting 2,000 cards, 1,000 pressure strokes and 1,960 links into a typed whiteboard took 0.551 / 0.607 ms p50 / p95 over 180 samples after 30 warmups. Spatial queries averaged 1.01 µs with the same 6,614,674 hits and 500 reference checks.

### Repeat after all app builds finished

Three runs with `--reload` at 3,000 objects produced the following median p50 / p95 times in ms. The reload case holds the previously returned projection, forcing a fresh decode of the in-memory SQLite row. It still uses an open database.

| Full properties | Targeted, warm | Targeted, reload |
|---:|---:|---:|
| 25.98 / 30.40 | 6.94 / 7.62 | 13.11 / 14.19 |

Document conversion measured 0.585 / 0.724 ms. During compilation the same measurement was 0.956 / 1.272 ms. The final scene repeat used the same viewport and sample counts.

| Workload | Updates/s | Interval p50 / p95 ms | CPU draw p95 ms |
|---|---:|---:|---:|
| Board 25% | 59.7 | 16.667 / 17.189 | 0.425 |
| DAG 25% | 60.0 | 16.658 / 16.828 | 0.516 |
| Board drag 100% | 60.0 | 16.653 / 16.940 | 0.085 |
| DAG select 100% | 60.0 | 16.662 / 16.795 | 0.075 |

## Manipulation tools, M5 Pro at 2×, 2026-12-31

The pre-change run used the same fixtures as the previous pass. The table compares that run with the median of three runs after compilation. Values are p95 ms. `cargo run --locked --offline --release -p haru-storage --example board_edit -- --reload --transform` adds a separate transform workload. It writes placement and group fields on two cards and one 64-sample pressure stroke in a single batch. The original movement workload still updates only positions.

| Objects | Warm move before → after | Reload before → after | Transform | Full save after |
|---:|---:|---:|---:|---:|
| 30 | 0.58 → 0.45 | 0.70 → 0.54 | 0.55 | 0.80 |
| 300 | 1.54 → 1.49 | 2.55 → 2.29 | 1.43 | 4.16 |
| 3,000 | 10.61 → 10.27 | 20.06 → 20.04 | 10.86 | 38.47 |

During compilation the 3,000-object warm move measured 15.45 ms p95 and reload measured 28.08 ms. All these measurements use in-memory SQLite. The reload path still exceeds a 60 Hz frame interval. A three-object change on a large board does not measure transforming every object at once.

| Workload | Updates/s before → after | Interval p95 ms before → after | CPU draw p95 ms before → after |
|---|---:|---:|---:|
| Board 25% | 59.7 → 59.3 | 17.216 → 17.583 | 0.920 → 0.593 |
| DAG 25% | 60.0 → 59.9 | 16.746 → 16.788 | 0.585 → 0.515 |
| Board drag 100% | 60.0 → 60.0 | 16.934 → 16.885 | 0.117 → 0.094 |
| DAG select 100% | 60.0 → 60.2 | 16.806 → 16.825 | 0.104 → 0.083 |

The intermediate scene run ranged from 59.1 to 60.0 updates/s. The final document conversion p95 rose from 0.977 to 1.166 ms. Spatial queries averaged 1.67 µs before and 1.90 µs after, with all 500 reference comparisons passing. The separate handle probe exercises live resize and rotation callbacks. SceneBench times the original four workloads and excludes handle input and snapping.

## Historical Doodle results

The sections below describe the retired renderer and the earlier storage benchmark.

## Hardware measurements, 2026-12-27

The benchmark pans a 360 × 420 point viewport at 25% zoom. The whiteboard contains 2,000 cards, 1,960 connectors and 1,000 strokes with 64 points each. The graph uses the generated layout. Both use the production CanvasGeometry and DoodleSurface in an isolated SwiftUI app. Each phase discards 30 warm-up submissions and measures 180 updates. These timings exclude layout, editing, text, image decoding, storage and sync.

| Device | Scene | Updates/s | Interval p50/p95 ms | Surface p95 ms | GPU p95 ms |
|---|---|---:|---:|---:|---:|
| M5 Pro @2x, run 1 | Board | 65.9 | 8.908 / 33.870 | 24.817 | 0.316 |
| M5 Pro @2x, run 1 | DAG | 95.5 | 8.349 / 23.119 | 15.369 | 0.145 |
| M5 Pro @2x, run 2 | Board | 67.2 | 5.765 / 37.877 | 31.438 | 0.133 |
| M5 Pro @2x, run 2 | DAG | 47.5 | 8.342 / 48.732 | 43.294 | 0.213 |
| M5 Pro @2x, run 3 | Board | 62.1 | 2.903 / 36.336 | 30.220 | 0.141 |
| M5 Pro @2x, run 3 | DAG | 60.5 | 3.200 / 35.998 | 30.879 | 0.053 |
| iPhone 17 A19 @3x | Board | 59.9 | 16.655 / 18.036 | 4.416 | 1.012 |
| iPhone 17 A19 @3x | DAG | 60.0 | 16.666 / 17.167 | 16.319 | 0.665 |

Update intervals measure the time between successful surface updates, including scheduling. They do not count distinct display refreshes. Surface time includes buffer and drawable waits. GPU timing samples the latest completed Metal command buffer and can lag the current submission. The Mac had concurrent development workloads. With layer display sync enabled, earlier runs measured 23.9–28.6 board updates/s. SwiftUI now paces Mac updates with layer display sync disabled. Frame pacing remains variable, and potential tearing needs visual assessment. No sustained frame-rate guarantee follows from these runs.

## Indexed drag and pressure measurements, 2026-12-27

The updated runner requests 60 Hz with the same display area, warmup and sample counts. It exercises normalized synthetic pressure from zero through maximum, clamping, missing samples and invalid force ranges before rendering. Native ink and Doodle use the same per-segment width function. Pencil input uses coalesced UIKit samples. Finger and mouse strokes keep their selected width. Physical stylus behavior and tilt were not measured.

At 100% the board moves two cards and a stroke, with updated connector endpoints and native SwiftUI detail tiles. The DAG cycles selection over the Rust-generated layout. This exercises the production R-tree, drag projection and Doodle submission code with simplified native cards. It excludes the photo picker, thumbnail decoding, real pointer delivery, typing, Rust relayout and database saves. BoardMotion reuses the committed index, includes moved IDs and their incident edges and keeps the original draw order. Only committing the drag invalidates the scene.

| Device | Workload | Updates/s | Interval p50/p95 ms | Surface p95 ms | GPU p95 ms |
|---|---|---:|---:|---:|---:|
| M5 Pro 1 | Board 25% | 57.2 | 16.648 / 31.930 | 15.607 | 0.805 |
| M5 Pro 1 | DAG 25% | 57.9 | 9.566 / 36.171 | 30.410 | 0.129 |
| M5 Pro 1 | Board drag 100% | 51.2 | 14.379 / 44.345 | 16.353 | 0.331 |
| M5 Pro 1 | DAG select 100% | 50.7 | 7.484 / 44.697 | 39.775 | 0.082 |
| M5 Pro 2 | Board 25% | 51.9 | 16.641 / 44.171 | 38.355 | 0.242 |
| M5 Pro 2 | DAG 25% | 57.8 | 16.658 / 32.894 | 17.940 | 0.539 |
| M5 Pro 2 | Board drag 100% | 54.2 | 15.570 / 39.489 | 17.076 | 0.279 |
| M5 Pro 2 | DAG select 100% | 49.5 | 16.647 / 47.130 | 40.467 | 0.101 |
| iPhone 17 | Board 25% | 60.0 | 16.694 / 17.381 | 15.998 | 1.074 |
| iPhone 17 | DAG 25% | 60.0 | 16.626 / 17.587 | 2.267 | 0.658 |
| iPhone 17 | Board drag 100% | 60.0 | 16.645 / 17.539 | 1.198 | 0.199 |
| iPhone 17 | DAG select 100% | 60.0 | 16.670 / 16.963 | 14.833 | 0.207 |

The Mac now submits on a serial worker and retains only the latest pending frame. Its interval measures completion callbacks. Surface time sums preparation and submission including waits, excluding dispatch time. The iPhone submits inline. The Mac had concurrent builds with one-minute load averages above 300. Neither these runs nor the earlier uncapped measurements isolate the effect of the queue. The Mac missed the 16.7 ms budget repeatedly.

The paired development test in HaruPlatform/Live.swift exercises a small board with a text card, a connected image and pressure-sensitive ink. Its independent timing sample covers 24 revision-checked saves after one warmup, with a final unmeasured restoration. It does not measure network round-trip latency.

### Signed development round trip

On 2026-12-27, the signed Notes development build on the M5 Pro uploaded the migrated fixture to a disposable encrypted CloudKit zone. The physical iPhone 17 verified the board and the attachment bytes, moved both cards and changed the ink path and pressure array. The Mac verified the returned board and bytes, then trashed the fixture. A relaunched phone confirmed that state. Zone deletion and local fixture cleanup passed. This was a sequential foreground sync using the test harness. It did not exercise background notification delivery or simultaneous offline edits on the devices.

| Signed Notes library | Save p50 ms | Save p95 ms |
|---|---:|---:|
| Mac | 3.470 | 8.810 |
| iPhone 17 | 0.829 | 1.260 |

The paired run preceded the compact undo change below. The final drag projection was measured separately in SceneBench. The test uses development signing only. It installs a debug build of Notes on the phone.

### Storage scaling

Run `cargo run --locked --offline --release -p haru-storage --example board_edit`. This separate in-memory SQLite and Loro benchmark moves two text cards and an ink stroke in an existing note. It times save_properties including history creation, excluding UI, FFI, encryption and network. Each board has one 64-sample pressure stroke per two cards. Twenty timed saves follow two untimed writes. These runs took place under heavy concurrent build load.

| Objects | Original p50 / p95 ms | Compact undo run 1 p50 / p95 ms | Compact undo run 2 p50 / p95 ms |
|---:|---:|---:|---:|
| 30 | 1.71 / 4.96 | 0.98 / 7.90 | 1.77 / 2.90 |
| 300 | 8.60 / 16.84 | 6.15 / 11.71 | 7.12 / 186.75 |
| 3,000 | 170.34 / 268.39 | 189.56 / 336.43 | 310.99 / 535.59 |

When both revisions have a board map, undo now records the affected cards and deletion markers. Missing and null boards still use whole-field restoration. Tests verify that unrelated card content stays out of both undo and redo tokens. Storage still validates and persists the whole note and projects the replica. Large commits can stall editing even when the preview is smooth. These measurements do not demonstrate a commit latency improvement.

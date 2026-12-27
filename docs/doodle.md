# Doodle in Haru

In a saved note, open **Related items → Whiteboard**. Add a text card, pin another note, or choose an image from Files or Photos. Drag the top handle to move a card. Use **Connect** and select another card to set one outgoing connector. Removing a pin leaves the source note intact.

- The pen draws a stroke with a choice of four colors and four widths. The eraser removes whole strokes. Select the hand to pan or drag a stroke.
- Drag a selection rectangle or tap the multiple-selection control and select individual objects. Drag any selected object to move the set. The board constrains the group as a whole at its coordinate limits.
- Ink and drag previews stay transient. A finished stroke, group move, erase or group removal uses one revision-checked note save. Undo and redo use the Notes library history.

## Data and rendering

The note owns a map of cards. Each card is an independent Loro map entry under a b: key. Its geometry and payload change atomically. Separate cards can merge concurrently. Same-card edits resolve as one value. Missing connector targets are skipped. Pin titles resolve locally. Images retain original bytes in the existing domain-scoped attachment store and sync outbox. The board references the image digest. Board images count as references during media validation, backup and restore. The body remains unchanged. Thumbnail decoding uses ImageIO with a 1024-pixel limit. Original files are limited to 32 MiB.

The Notes board, dependency DAG and backlink graphs share GraphViewport. Rust computes graph layout. CanvasGeometry bulk-loads Doodle R-trees for spatial queries on node and edge bounds. A scene change invalidates the index. Panning reuses it. The result indices are sorted to preserve draw order. SwiftUI handles the native cards, image thumbnails and strokes at reading zoom. Below 40% zoom Doodle draws card silhouettes and ink. Doodle draws connectors at both scales. Without a checkout, Metal device or successful surface submission, native views and Canvas remain available. VoiceOver skips silhouette mode.

## Build and tests

Use the sibling doodle checkout or set HARU_DOODLE_ROOT to its absolute path. Tested against 992dd495b0ff7fd2cfce8bc969b72ba382092cc0. The build compiles base, math, draw, spatial, atlas and Metal sources per SDK. It guards a macOS-only displaySyncEnabled assignment in a temporary copy. The sibling repository stays unchanged.

- scripts/check-spatial.sh compares 500 R-tree results with brute-force scans and times 100,000 viewport queries.
- scripts/check-doodle.sh checks presentation on a Mac with a Metal device. Exit 77 means Metal is unavailable to the process.
- scripts/check-shared-ui.sh type checks the simulator UI.
- cargo test -p haru-model -p haru-replica -p haru-storage -p haru-core exercises persistence, attachment handling, undo and replica merging.
- scripts/scene-bench.sh generates the 500-node, 600-edge DAG with Haru's Rust layout, builds the static libraries, and creates build/doodle/HaruSceneBench.app. Launch the app in the graphical macOS session. Open tests/scene/SceneBench.xcodeproj and run the HaruSceneBench scheme on a signed physical phone. The runner has its own bundle identifier and uses no library or CloudKit data.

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

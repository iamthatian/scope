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

The graph query cap is unchanged. Board previews still rebuild geometry during object moves. Stroke input uses sampled positions and fixed widths, with no Pencil pressure or tilt. The renderer uses screen-space native previews for active ink. Benchmark results do not establish a 60 or 120 FPS editing target.

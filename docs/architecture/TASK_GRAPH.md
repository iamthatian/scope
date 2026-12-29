# Task graph

Tasks opens a focused graph through `TaskList.showGraph`. Its route captures the focus separately from the open editor and the selection driving Details. The same `HaruGraphView` serves collections and focused tasks. Notes and Journal retain their own entry points. The older scroll-based `GraphViewport` still serves the Notes whiteboard.

## Update path

1. The Rust spatial projection runs on the graph reader actor. It retains the dependency plan and conflict reporting, and skips Dagre and project membership edges.
2. A detached worker measures titles, places components and builds immutable Core Graphics paths. The workspace checks cancellation, the request configuration and the interaction revision before installing the result. A layout that races a drag retries with the committed positions.
3. The canvas observes the interaction controller. A pan changes the transform. A node drag changes the moved rectangles and routes found through their incident edge lists. The canvas draws from the same geometry for both. The route bounds drive edge culling, so a path can cross the screen with both ends offscreen.
4. Mouse-up commits pins to local preferences and schedules obstacle refinement. The controller keeps session geometry separate from task records. Only explicit relationship actions use the existing task and organization transactions and undo history.

## Verification on macOS

- Run `cargo test --locked -p haru-model --lib graph` for projection, ordering, cycles and membership.
- Run `scripts/check-graph-scene.sh` for camera and interaction invariants, typed edges, layout, pin collisions and route geometry. The benchmark reports the p95 for 100 geometry updates after warmup. It excludes SwiftUI drawing, input delivery and presentation.
- Run `HARU_RENDER=1 scripts/check-task-workflows.sh` for transaction and undo checks and graph snapshots in `build/workflow-*.png`.
- Run `scripts/profile-graph.sh` for an Animation Hitches recording of a synthetic 1,000 by 640 point window. The harness cycles through 25, 100, 500 and 2,000 nodes. It includes initial layout and teardown, and drives the controller directly. The harness builds layouts synchronously for repeatability. The app builds them off the main actor. Inspect the timeline alongside the Graph signposts in Instruments before attributing hitches to a particular interaction.

For manual acceptance, open Details, select several tasks with Shift, move them, cancel a second drag, open an editor and return. Check the camera, selection, and graph scope. Repeat with Details closed. Verify VoiceOver announces status and relationship names, and check pinch anchoring on a physical trackpad.

### Measuring presentation in Haru Tasks

With the release bridge, bindings and Doodle library built, run these commands from the repository root on macOS.

```sh
scripts/profile-task-graph.sh build
scripts/profile-task-graph.sh baseline
scripts/profile-task-graph.sh metal
GRAPH_COUNT=500 scripts/profile-task-graph.sh metal
```

The optimized Tasks app opens a temporary library of five-task components. A display link requests 60 and 120 Hz in turn. After warmup it drives two seconds of node movement, empty-space panning and anchored magnification per rate through the macOS input surface. Keep the window visible on the display under test. A 120 Hz request alone does not establish that the display ran at 120 Hz. A separate monitor samples process names every 100 ms and waits for five quiet seconds before launch. It rejects overlapping builds with exit code 5. The app rejects fully occluded measurements with exit code 8.

The Metal path draws node and route geometry in one ordered stream and caches text masks in pages across camera changes. `MTLDrawable.presentedTime` supplies presentation timestamps. The report shows p95 render time, combined input and render work, and frame intervals in milliseconds. Late intervals exceed 1.5 refresh periods. Missing inputs have no positive presentation timestamp. The SwiftUI baseline only measures CPU work. The CSV for each mode in `build/task-graph-profile` is replaced on the next successful run of that mode. A simulated gesture cannot verify physical trackpad input latency.

### Sustained refresh check

Run the command below after the profile build. The default profile captures two seconds per phase. This longer check requires 1,200 successive samples for each of drag, pan and zoom at 120 Hz.

```sh
GRAPH_120_ONLY=1 GRAPH_SECONDS=10 GRAPH_VERIFY_120=1 scripts/profile-task-graph.sh metal
```

The verifier requires one distinct, ordered presentation per input, average cadence within 0.1 fps of 120 and every gap strictly between half and one and a half refresh periods. Set `GRAPH_MAXIMIZE=1` to test a maximized window. The capture retains failed cadence measurements for analysis. GPU execution time comes from the Metal command buffer. The `gpu>cut` column compares completion against the display link's deadline to call present. A GPU completion after that cutoff alone does not establish a missed frame.

Inspect consecutive `target` timestamps to detect skipped display targets. Compare `gpu` completion with `deadline` and the eventual `present` timestamp. A zero presentation timestamp cannot be counted as a displayed frame. A frame that finished early can still go unpresented. The graph in Tasks uses GraphMetal directly. The Doodle-backed viewport in Notes is a different rendering path.

# Doodle in Haru

Open a saved note’s related-items menu and choose **Whiteboard**. Add text cards or pin notes from this library. Drag a card by its top handle. Select a card, choose **Connect**, then select its destination. Each card supports one outgoing connector. Removing a pin leaves the source note intact.

The Notes board, dependency DAG and backlinks share GraphViewport. Rust still computes graph layout. Camera changes and drag previews are local. The Notes editor writes through the existing revision-checked save path on commit. A board is an optional map on the owning note. Loro stores each card under a separate b: key. Edits to the same card resolve as one value, including its coordinates, text and destination. A deleted destination can leave a dangling reference after concurrent edits. Rendering skips it. Pin titles are resolved locally and are never copied into the board.

## Building

Place the Doodle checkout beside haru-suite, or set HARU_DOODLE_ROOT to its absolute path. Tested compilation against revision 992dd495b0ff7fd2cfce8bc969b72ba382092cc0. The build compiles Doodle’s base, math, draw, atlas and Metal sources for each SDK. It guards a macOS-only displaySyncEnabled assignment in a temporary copy. The Doodle checkout is unchanged.

With no checkout, the build uses a stub. If scene creation or submission fails, SwiftUI Canvas draws edges and native cards remain available. VoiceOver skips the silhouette view. Graph list mode remains available.

- Run scripts/check-doodle.sh on a Mac with a Metal device. Exit 77 means no device was exposed. The test checks submission, not image fidelity or frame rate.
- Run scripts/check-shared-ui.sh for Swift simulator type checks.
- Run cargo test -p haru-model -p haru-replica and cargo test -p haru-storage --test board for validation, concurrent replicas and property undo.

## Scope

Doodle draws batched connectors and zoomed-out silhouettes. At reading zoom, visible cards and text editing use native views. The viewport still scans geometry linearly. Board geometry is rebuilt during drag. The existing graph query limit remains in force. Ink, image cards, freehand shapes, multi-selection, spatial indexing and integrated performance benchmarks are outside this prototype.

Older Haru builds do not understand board fields. Keep all writers on a board-aware build to avoid losing cards on edits.

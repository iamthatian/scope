# Pointer-driven collection hover

See the [macOS interaction contract](../../INTERACTION.md). Managed windows observe movement in AppKit dispatch. Other windows use the compatibility monitor. A wheel event or relevant clip offset suspends hover and cancels help. Reconcile once at scroll end or when the pointer moves again. A press always resolves the physical target. Modifier and geometry changes invalidate the stationary pointer. iOS keeps the platform hover path.

Use `.haruHover` for a mounted region with local presentation state, or `HaruHoverRow` for a view-builder row. For virtualized collections, give each viewport a `HoverScope` in the environment, pass a stable occurrence ID and reconcile removal against the model. Unmounting clears the hovered occurrence. A replacement must resolve against the current pointer. The window registry holds weak references to mounted AppKit regions. Lookup is linear in mounted regions. Overlapping regions favor nested scroll views and then the smaller region. These regions never handle clicks.

Tasks uses one table registration and AppKit's row lookup, with a separate observable presentation on each reusable hosting view. A task occurrence includes its section ID. A row can move without changing its identity. Normal selection, press, drag destination and keyboard focus continue through the existing handlers. Spatial previews and resize handles still track live geometry.

Selectors use movement callbacks even within the same option so that a key press can be followed by a small pointer movement. Only keyboard navigation should reveal an option by scrolling. Do not read retained hover when activating a command, opening a context menu or resolving a drop.

## Reproduction

Run on macOS from the repository root with Xcode selected.

```sh
mkdir -p build
swiftc -O apple/Packages/HaruInteraction/Ownership/InteractionContext.swift apple/Packages/HaruInteraction/Pointer/HaruHover.swift tests/ux/HoverTests.swift -o build/HoverTests
build/HoverTests
swiftc -O -g -D HARU_HOVER_PROFILE apple/Packages/HaruInteraction/Ownership/InteractionContext.swift apple/Packages/HaruInteraction/Pointer/HaruHover.swift tests/ux/HoverProfile.swift -o build/HoverProfile
build/HoverProfile
build/HoverProfile --legacy
```

The first harness uses local NSEvents, real NSTableView row geometry and a hosted lazy stack. It checks direct window delivery, re-entry, duplicate motion, suspended hover over 400 clip offsets per case, left and right clicks after scrolling, drag clearing, targeted row callbacks, remount, focus loss, tooltip cancellation and keyboard handoff. It does not load a user's library.

### Release comparison

Seven alternating runs of the original router at `9773d98` and the updated router on the same Mac. Each run used `swiftc -O` and 1,500 synthetic movement events per case. The baseline fixture printed the same three percentiles with its original scroll assertions. The table shows the median of each percentile across runs in **microseconds**. Dispatch includes AppKit row lookup and excludes production task rendering.

| Rows | Height | Original p50 / p95 / p99 | Updated p50 / p95 / p99 |
| ---: | --- | ---: | ---: |
| 100 | Fixed | 1.583 / 2.583 / 3.166 | 1.417 / 2.375 / 2.709 |
| 100 | Variable | 1.542 / 2.542 / 3.083 | 1.417 / 2.333 / 2.792 |
| 1,000 | Fixed | 1.542 / 2.542 / 3.125 | 1.417 / 2.333 / 2.875 |
| 1,000 | Variable | 1.500 / 2.417 / 2.833 | 1.417 / 2.292 / 2.833 |
| 10,000 | Fixed | 1.583 / 2.542 / 2.875 | 1.458 / 2.417 / 2.875 |
| 10,000 | Variable | 1.583 / 2.500 / 3.000 | 1.458 / 2.333 / 2.917 |
| 100,000 | Fixed | 1.542 / 2.500 / 2.917 | 1.458 / 2.375 / 2.792 |
| 100,000 | Variable | 1.583 / 2.500 / 3.125 | 1.458 / 2.250 / 2.958 |

The second harness scrolls a 10,000-item variable-height SwiftUI list for 480 steps. One updated run mounted at most 31 regions. It performed one initial lookup, zero additional lookups during stationary scrolling and 240 during movement. Lookup p95 was 0.022 ms and event dispatch p95 was 0.097 ms. The movement phase produced 480 state writes because each scroll cleared hover. Time to evaluate the highlighted body reached 5.34 ms at p95. Body evaluation excludes delivery to the display.

## Limits of the comparison

Synthetic mouse events do not move the hardware pointer. Legacy SwiftUI tracking callbacks varied with actual cursor position and in one run never fired. The runs cannot establish a speedup. In an earlier paired capture with the pointer moving in the same direction as the rows, the SwiftUI template reported 6 legacy and 22 movement-driven hitch records and no SwiftUI update data. Time Profiler exported 528 and 743 samples respectively. These are raw, unmatched counts. A separate Animation Hitches comparison was stopped for disk space. Repeat with equivalent physical input on a visible window before using these results as a release benchmark.

Still verify hardware momentum and scrollbar tracking, overlapping panels, multiwindow focus, VoiceOver, text editing and drag autoscroll in the applications. Measure actual frame presentation there.

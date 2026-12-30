# Pointer-driven collection hover

On macOS, HaruHover.swift routes local mouse movement by window. The Tasks window also forwards moves dispatched directly to the window. Both paths compare against the last resolved point, including window entry and drag completion, so duplicate moves do no work. The router never consumes events. Scrolling and layout cannot acquire a row. A wheel event, click, or relevant clip change cancels the active tooltip. The next movement can arm it again. A menu, drag, window exit, or loss of key status clears ordinary hover. iOS keeps the platform hover path.

Use `.haruHover` for a mounted region with local presentation state, or `HaruHoverRow` for a view-builder row. For virtualized collections, give each viewport a `HoverScope` in the environment, pass a stable occurrence ID and reconcile removal against the model. The scope keeps only the ID during recycling. The window registry holds weak references to mounted AppKit regions. Lookup is linear in mounted regions. Overlapping regions favor nested scroll views and then the smaller region. These regions never handle clicks.

Tasks uses one table registration and AppKit's row lookup, with a separate observable presentation on each reusable hosting view. A task occurrence includes its section ID. A row can move without changing its identity. Normal selection, press, drag destination and keyboard focus continue through the existing handlers. Spatial previews and resize handles still track live geometry.

Selectors use movement callbacks even within the same option so that a key press can be followed by a small pointer movement. Only keyboard navigation should reveal an option by scrolling. Do not read retained hover when activating a command, opening a context menu or resolving a drop.

## Reproduction

Run on macOS from the repository root with Xcode selected.

```sh
mkdir -p build
swiftc -O apple/Packages/HaruSharedUI/HaruHover.swift tests/ux/HoverTests.swift -o build/HoverTests
build/HoverTests
swiftc -O -g -D HARU_HOVER_PROFILE apple/Packages/HaruSharedUI/HaruHover.swift tests/ux/HoverProfile.swift -o build/HoverProfile
build/HoverProfile
build/HoverProfile --legacy
```

The first harness uses local NSEvents, real NSTableView row geometry and a hosted lazy stack. It checks direct window delivery, re-entry, duplicate motion, retained identity over 400 clip offsets per case, left and right clicks after scrolling, drag clearing, targeted row callbacks, remount, focus loss, tooltip cancellation and keyboard handoff. It does not load a user's library.

| Logical rows | Fixed p95 dispatch (ms) | Variable p95 dispatch (ms) |
| ---: | ---: | ---: |
| 100 | 0.006 | 0.007 |
| 1,000 | 0.009 | 0.008 |
| 10,000 | 0.022 | 0.007 |
| 100,000 | 0.005 | 0.013 |

One optimized run, 1,500 movement samples per cell. These are synthetic table dispatch times, including row lookup. They exclude production task rendering.

The second harness scrolls a 10,000-item variable-height SwiftUI list for 480 steps. One instrumented run registered at most 31 regions. There was one initial lookup, zero further lookups during the stationary phase and 240 lookups during motion. Unmounting the highlighted row cleared its local presentation once while retaining the ID. The motion phase produced 355 row state writes. Lookup p95 was 0.177 ms, full event dispatch p95 was 0.557 ms and p95 time from setting hover to evaluating the highlighted body was 1.64 ms. Body evaluation does not measure delivery to the display.

## Limits of the comparison

Synthetic mouse events do not move the hardware pointer. Legacy SwiftUI tracking callbacks varied with actual cursor position and in one run never fired. The runs cannot establish a speedup. In an earlier paired capture with the pointer moving in the same direction as the rows, the SwiftUI template reported 6 legacy and 22 movement-driven hitch records and no SwiftUI update data. Time Profiler exported 528 and 743 samples respectively. These are raw, unmatched counts. A separate Animation Hitches comparison was stopped for disk space. Repeat with equivalent physical input on a visible window before using these results as a release benchmark.

Still verify hardware momentum and scrollbar tracking, overlapping panels, multiwindow focus, VoiceOver, text editing and drag autoscroll in the applications. Measure actual frame presentation there.

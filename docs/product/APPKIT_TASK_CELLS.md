# Tasks on macOS · Direct AppKit cells

This report covers the initial hybrid implementation. See [Native task interactions](NATIVE_TASK_INTERACTIONS.md) for the subsequent migration of hover, editing and controls.

The direct cells more than halved median selection time and reduced CPU use during fast scrolling. Peak scrolling footprint rose by 12–13 MiB. Selection still took longer than a frame. These measurements apply to the populated list with both sidebars hidden.

| Metric | Hosted SwiftUI | Direct AppKit |
| --- | ---: | ---: |
| Toggle selection mode, median ms | 99.77 | 35.45 |
| Extend selection, median ms | 25.33 | 15.46 |
| Fast scroll callback gap, p95 ms | 25.02 | 8.38 |
| Fast scroll offset changes/s | 73.70 | 119.15 |
| Fast scroll CPU | 93.8% | 40.8% |
| Fast scroll peak MiB | 85.54 | 98.66 |
| Selected scroll callback gap, p95 ms | 14.96 | 8.37 |
| Selected scroll CPU | 93.95% | 38.50% |
| Selected scroll peak MiB | 92.57 | 104.59 |

Values are the means of two independent launch statistics per renderer and workload. [Individual runs](appkit-task-cells.csv) include measured travel, worst callback gaps and footprint. The four AppKit sweeps recorded zero callback gaps over 33.34 ms. The four control sweeps recorded 26. All 12 benchmark processes released the model, root host and window. The sample is small and the Mac was also running other work.

The renderer switches used in this historical comparison have since been removed. See the [direct-only results](TASK_DIRECT_ONLY.md) for current commands.

## How the comparison works

The optimized Tasks module and runner are shared by both renderers. Each process opens its own copy of one temporary library with 250 tasks, 200 subtasks, 50 blocked items and all 14 properties enabled. Both sidebars are hidden. The original renderer runs first in pair one and second in pair two. The runner counts direct native task cells before sending input so an unintended fallback fails the run.

Each selection trial times eight checkbox events through synchronous layout and transaction flush, with a selection assertion after each event. A separate trial extends an existing selection. Scroll trials use four seconds of synthetic pixel wheel input at a requested 120 Hz, moving 3,000 points in half a second and returning. Callback gaps and document offset changes measure app work. These runs do not measure panel FPS or physical trackpad latency. CPU uses 100% per core. Footprint is sampled in MiB. Concurrent builds and window activity can affect timing.


## Renderer boundaries

The table vends an NSTableCellView containing a single AppKit drawing surface for ordinary single-line rows. The property strip reuses the existing property descriptions, priorities and cached label artwork. Selection changes update the checkbox, background and dimming. Pointer interaction mounts the existing controls inside the cell until it is recycled. Tab traversal and local drag sessions prepare live controls for visible rows. External drops forward to the original drop delegate.

Search excerpts, editing, history, reminders, recurrence, focus timers, narrow layouts, right-to-left layout and nonstandard text or accessibility settings retain the original hosted controls. This keeps their existing layout and interaction logic available. The implementation still relies on SwiftUI for active controls and to generate cached label artwork.

## Interaction checks

The Release runner completed 15 launches across native and control fixtures. It verified first-click rename and completion without prior hover, whitespace opening, selection after recycling, keyboard editing after a jump, resizing, folding, navigation to both ends, Undo feedback and menu dismissal. The selected list left 144 points of clearance below its last task. The dense fixture verified disabled property editors in selection mode and changed High to Medium on the intended recycled task after leaving selection.

The first drop experiment exposed a difference in coordinate origins. The native cell now uses the same flipped coordinates as the hosted view. The repeat test performed 12 moves through the AppKit drag destination, retained each source cell, checked for a zero residual gap, reloaded and verified Undo against the original order.

Run `HARU_EVENTS=suite HARU_CELL_PARITY=1 zsh scripts/bench-views.sh Tasks` for same-seed snapshots. Each pair covers the first eight tasks at rest, with one selection and with two selections. The runner saves PNGs under a fresh directory in `build`. Use `HARU_EVENTS=1 HARU_DENSE=1 HARU_PHASES=denseProperties HARU_CYCLES=1 zsh scripts/bench-views.sh Tasks` for property interactions and `HARU_EVENTS=drops zsh scripts/bench-views.sh Tasks` for reordering.

The automated runs do not cover a physical mouse drag, VoiceOver, every locale, every editor or every appearance setting.

## Visual comparison

Twelve matched pairs covered simple and fully populated rows at 895 and 1120 points in all three selection states. The 34-point row height, hierarchy, chip order and control positions were retained. Native text, chevrons and symbol edges had small rendering differences. The normalized mean absolute error across the original PNGs ranged from 0.000086 to 0.000552. An average over the whole region can hide local differences, so the images were also inspected visually.

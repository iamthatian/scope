# Native macOS task list interactions

Hover and inline editing saw the biggest reductions in synchronous work. Selection improved, though toggling mode still took more than one 60 Hz frame. Ordinary scrolling held steady. The main regression was peak memory during dense selection and scrolling.

| Metric | Hybrid | Native |
| --- | ---: | ---: |
| Hover median, ms | 9.23 | 1.72 |
| Start rename median, ms | 28.70 | 11.20 |
| Extend selection median, ms | 16.18 | 9.54 |
| Toggle selection mode median, ms | 35.62 | 19.90 |
| Scroll callback gap p95, ms | 8.35 | 8.36 |
| Scroll offset changes/s | 119.05 | 119.50 |
| Scroll CPU | 39.9% | 41.1% |
| Selected scroll callback gap p95, ms | 12.22 | 8.36 |
| Selected scroll offset changes/s | 113.35 | 119.00 |
| Selected scroll CPU | 48.5% | 43.8% |
| Toggle selection peak, MiB | 73.07 | 159.95 |
| Scroll peak, MiB | 88.48 | 114.11 |
| Selected scroll peak, MiB | 93.25 | 169.74 |

The graphics ledger peaked at 80.09 MiB in both native selection runs and both selected scroll runs, compared with 0.02 MiB in the hybrid runs. Ordinary native scrolling varied from 0.02 to 80.09 MiB in graphics allocations. The measurements do not identify the cause. One slow hybrid run accounts for much of the selected scrolling difference. No native sweep recorded a callback gap above 33.34 ms.

The [graphics follow-up](TASK_GRAPHICS_MEMORY.md) isolates the renderer change and measures the integrated suite.

## Regression checks

All 15 dedicated validation launches released their model, host and window. The tests covered first-click rename and completion, Return to save after reuse, Tab and Shift-Tab, folding, selection after recycling, opening rows, resize, jump and return, scrolling to the last task, status popover dismissal, a context action on the intended task and a High to Medium priority change on a recycled row. The priority editor stayed disabled during selection. The 12 reorder trials reused the source and left no residual gap. The runner also checked nesting and Undo.

Eighteen matched image pairs covered 895- and 1120-point widths, simple and dense rows, idle, hover, one selection and two selections, plus active editing on simple rows. The rows stayed 34 points tall and retained their property order. The normalized mean absolute pixel error ranged from 0.00084 to 0.00214. Visual inspection showed minor differences in text, symbol edges and spacing. These checks do not prove pixel identity or cover physical mouse drags, actual VoiceOver operation, all property editors, every locale or dark mode.

One hybrid run ended after hover without a rename measurement. Both sides of that interaction pair were repeated in the original order. The table uses completed pairs only.

## Scope

The macOS task list now uses one reusable `AppKitTaskCell` per visible task. The table routes pointer moves to the visible cell. Drawing, cursor rectangles, click targets, keyboard traversal, accessibility actions and drag destinations share the cell's layout. Renaming adds one borderless `NSTextField`. Hovering, entering selection and dragging keep the same cell in place. A bounded cache owned by the table holds AppKit symbols and transparent property artwork. It contains no editor bindings.

The strip takes its property choices, ordering and editor actions from the existing task property definitions. An AppKit popover opens on demand. Its separate window keeps the existing SwiftUI editor or context menu content. The drag preview, section headers, habits and footer also retain their existing views. The superseded renderer and launch switch were removed during this run.

## Measurement

The comparison includes concurrent workspace changes to selection observation and a 2 MiB property bitmap cache. The baseline was the [previous hybrid implementation](APPKIT_TASK_CELLS.md), which mounted SwiftUI controls on interaction. Both optimized macOS builds used the same Rust and scene libraries. Each process opened a fresh copy of the corresponding 250-task fixture. The launch order reversed for the second pair. Results average the two per-process statistics. The [individual runs](native-task-interactions.csv) include p95, peak footprint in MiB and scroll travel.

The simple list used an 895-point viewport with navigation visible. The runner routed 16 moves across task titles and clicked six titles to start editing, typed replacement text and sent Escape after each click. Timing ends after synchronous layout, display and transaction flush. It excludes the settling interval and verification, so rename measures starting the edit. The native runner also checks for a single text field while editing and no hosted controls on hover.

The dense list used a 1120-point viewport with 200 subtasks, 50 blocked tasks and all 14 properties enabled. Each selection measurement used eight checkbox events. Each four-second scroll sweep requested 120 Hz and moved 3,000 points in each direction. Gaps measure callback timing. Offset changes measure application scrolling. Neither measures display refresh or physical input latency. CPU uses 100% per core. Two pairs give a local comparison with limited precision.

## Repeating the checks

Use separate launches for each phase. The historical baseline requires the earlier build.

```sh
HARU_EVENTS=1 HARU_CYCLES=1 HARU_NAVIGATION=1 HARU_INSPECTOR=0 HARU_DENSE=0 HARU_PHASES=cellActions zsh scripts/bench-views.sh Tasks
HARU_EVENTS=1 HARU_CYCLES=1 HARU_NAVIGATION=1 HARU_INSPECTOR=0 HARU_DENSE=1 HARU_PHASES=denseProperties zsh scripts/bench-views.sh Tasks
HARU_EVENTS=suite HARU_CELL_PARITY=1 zsh scripts/bench-views.sh Tasks
HARU_EVENTS=drops zsh scripts/bench-views.sh Tasks
```

# macOS Tasks view switching

## Ownership and rendering

[TaskWindowContent](../../apple/Apps/Tasks/Window/TaskWindow.swift) creates and retains the toolbar, List, Board and Matrix as direct AppKit children. The surrounding window supplies the space available to each pane. Only the active surface participates in hit testing. The others move outside the clipped content area, lose their accessibility children and can be evicted on memory pressure. A new visit reads current model state before display.

- [TaskToolbar](../../apple/Apps/Tasks/Navigation/TaskToolbar.swift) keeps the same buttons across layout changes. Layout selection, List settings, filters, saved views and the focus controls use AppKit. Actions that invoke existing project sheets still route to the surrounding application.
- [TaskListTable](../../apple/Apps/Tasks/Views/List/TaskListTable.swift) owns its scroll view and table. Section headers, quick entry, search continuation, empty states, habits and the completed disclosure are native. [AppKitTaskCell](../../apple/Apps/Tasks/Views/List/AppKitTaskCell.swift) uses native property editors, menus and drag previews.
- [PriorityMatrix](../../apple/Apps/Tasks/Views/Matrix/PriorityMatrix.swift) uses a flipped scroll document. It mounts a viewport of task rows and a small margin. A prefix sum tree stores corrections to estimated heights so a scroll thumb jump need not measure every skipped title. Each quadrant uses a layer fill and border to avoid allocating a bitmap as tall as the document.
- Board keeps its native card, column and scrolling implementation. The window schedules idle projection preparation. The benchmark disables preparation and checks that Board starts uncached.

The [native workspace](NATIVE_WORKSPACES.md) supplies the AppKit sidebar split. AppKit owns inspector switching and the editor, Calendar and Timeline scroll views. Native controls render property choices, agenda events and schedule marks. SwiftUI hosts sidebar controls, property grouping, specialized popovers, shared sheets and gesture overlays. On iOS, UIKit owns tab selection, compact record navigation, and the List, Board and Matrix collection views.

## Measurement

The baseline snapshot was taken before the migration. Both optimized Swift runners link the same local Rust and Metal archives. The workspace was being edited concurrently during development, so these figures compare two complete snapshots. They cannot attribute a timing change to a single edit.

Each pair gets separate copies of the same synthetic database. The window measures 1020 × 730 points. The sidebar is visible, the inspector is closed and saved split restoration is disabled. All 14 property options are enabled. Every seventh task is completed. The harness checks that Board includes every task and the open-task projection excludes completed tasks. This tests a mixed library with the normal visibility rules.

The timer starts before setting the layout and ends after window layout, display and Core Animation transaction flush. It excludes application startup, menu interaction, input delivery and physical display scanout. The benchmark checks the mounted destination immediately after timing, before allowing another main run loop turn. A returned List in the standard sequence is already warm. The dedicated cold List process opens in Matrix.

To compare two runners built with their matching harness versions, set HARU_DENSE_BASELINE and HARU_DENSE_RUNNER to their executable paths.

```sh
export HARU_DENSE_COMPLETED_EVERY=7 HARU_DENSE_LAUNCHES=3 HARU_DENSE_SWITCH=10
HARU_DENSE_CAPTURE=1 scripts/bench-task-switches.sh 10000 1000
HARU_COLD_LIST=1 scripts/bench-task-switches.sh 10000 1000
```

## Validation

- macOS workflow suite (`triwork3.log`): all workflow checks passed, including Matrix moves and undo, selection, filters, focus sessions, habits, timeline, and templates.
- iOS Tasks type-check (`triphone3.log`): `PASS Tasks`.
- Board interaction suite (`tri3-controls.log`): all 9 checks passed (two-axis scroll, split panes and settings popover, settings/composer/lanes/hide/restore, open, complete, status, context menu, accessibility actions, and drag).
- Surface hit-testing and scrolling (`tri6-surfaces.log`, `tri6-ui.log`): toolbar Layout button hit-tested in Board, List, and Matrix; Matrix completion buttons hit-tested at 0%, 60%, 97%, and back to 0% of the scroll range with 18–28 mounted buttons; List cell hit-tested with accessibility children intact; zero SwiftUI hosting views inside `TaskToolbar`, `TaskListTable`, `PriorityMatrix`, or `BoardRoot`.
- Interactive toolbar menu and List display settings (`tri6-actions2.log`): all 6 layout switches (`List → Matrix → Board → Matrix → List → Board`) passed through the Layout popover, plus toggling a List display property and restoring it through the Display popover.

## Cold switches

Each cell gives the median and full range of three fresh processes in milliseconds. List opens from Matrix in separate launches. Board opens from List and Matrix opens from Board. Each destination is constructed for the first time.

| Tasks | Completed | Destination | Before | After | After under 50 ms |
|---:|---:|---|---:|---:|---:|
| 10,000 | 1,429 | List | 52.79 (40.39–53.21) | 24.72 (22.73–27.50) | 3/3 |
| 10,000 | 1,429 | Board | 29.35 (28.65–31.42) | 29.90 (29.00–32.00) | 3/3 |
| 10,000 | 1,429 | Matrix | 54.09 (50.83–55.05) | 35.42 (29.90–116.12) | 2/3 |
| 1,000 | 143 | List | 34.30 (33.88–36.82) | 25.36 (23.08–32.94) | 3/3 |
| 1,000 | 143 | Board | 24.49 (23.32–26.36) | 28.26 (27.62–29.92) | 3/3 |
| 1,000 | 143 | Matrix | 53.36 (49.85–60.56) | 27.84 (24.35–35.11) | 3/3 |

At 10,000 tasks, cold Matrix launches were 29.90 ms, 116.12 ms (launch 2 outlier), and 35.42 ms.

## Warm switches

Each direction has 30 samples per build at each size. The p50 column gives the median of three launch medians. Maximum times and pass counts cover every sample.

| Tasks | Switch | Before p50 | After p50 | Before max | After max | Under 16 ms before | Under 16 ms after |
|---:|---|---:|---:|---:|---:|---:|---:|
| 10,000 | List → Board | 5.09 | 2.56 | 7.91 | 8.22 | 30/30 | 30/30 |
| 10,000 | Board → Matrix | 5.64 | 4.36 | 8.14 | 9.13 | 30/30 | 30/30 |
| 10,000 | Matrix → List | 5.80 | 5.03 | 8.21 | 10.74 | 30/30 | 30/30 |
| 10,000 | List → Matrix | 5.45 | 4.01 | 7.93 | 7.87 | 30/30 | 30/30 |
| 10,000 | Matrix → Board | 5.57 | 3.24 | 7.49 | 12.82 | 30/30 | 30/30 |
| 10,000 | Board → List | 5.44 | 2.41 | 7.90 | 5.59 | 30/30 | 30/30 |
| 1,000 | List → Board | 4.99 | 2.10 | 9.71 | 5.90 | 30/30 | 30/30 |
| 1,000 | Board → Matrix | 5.46 | 3.85 | 11.96 | 12.23 | 30/30 | 30/30 |
| 1,000 | Matrix → List | 6.18 | 3.78 | 11.73 | 8.75 | 30/30 | 30/30 |
| 1,000 | List → Matrix | 5.80 | 3.89 | 11.14 | 9.18 | 30/30 | 30/30 |
| 1,000 | Matrix → Board | 5.90 | 3.54 | 10.83 | 7.92 | 30/30 | 30/30 |
| 1,000 | Board → List | 5.32 | 2.13 | 10.89 | 6.82 | 30/30 | 30/30 |

Across 360 switches, 360 passed before and 360 passed after. All 24 processes released their window content and model.

# Haru Drag Lab

**Candidate** uses the drag behavior adopted in Tasks. **Current** preserves the previous behavior for comparison. Repeat a gesture in both modes and compare the result in the strip at the bottom. Changing modes or samples restores the original schedules and order. **Reset** repeats a case. Relaunch for a fresh temporary library. On iPhone or iPad, hold briefly before moving the item.

In **Free Drag Review**, use **Candidate**. Drag a wide Unscheduled row into a narrow Week column, through the gutter and back. The lifted row keeps its controls and height, narrowing to fit the column. The destination should have a blank, lightly shaded space. In Views, move Focus over Studio and check that the entire row lifts without warning symbols.

Grab near either edge of a row. The same point should stay under the pointer as you move. Hold outside the drop areas, including beyond the Mac window. The row should stay under the pointer. Come back and drop on a date, or release outside to watch it return to the pickup position.

In Month, Week and Agenda, drag the first of two tasks out of its area. The next task should slide up. Release over a new slot and watch the lifted row settle into it. Repeat with Unscheduled, the Due rows and Views. Reduce Motion makes the placement immediate.

For the Week release check, drag Ship from above Review into the column containing Print. After Review slides up it should hold still through release. In Month, repeat with two tasks in one cell.

In Hours, slowly slide Review down through Walk, past its start time and then completely clear of it. Enter the overlap again from below. The two blocks should keep the sides they entered on for each continuous overlap, including on release. A fresh layout starts with the earlier item on the left.

In Hours, drag Review to 2 AM or Proofs to 10:30 PM. Walk should stay at 3 AM. Only overlapping times should share a row. Move Studio visit to 2:15 AM. The block itself should advance in quarter-hour steps with no separate floating item. Release or cancel and check that it appears once. Drag a task across the boundary between Unscheduled and the hour grid. The row should float outside the grid and become a block inside it.

In Candidate on iPhone and iPad, use the calendar button on a task row to edit its date. Long press the row to drag. The order of untimed Due rows is local to the Hours sample.

The two chips at the top are fixed drag sources. You can also drag from the actual Calendar rows. The Views sample displays the contents of the saved-view popover inline so it stays open during a comparison.

| Sample | What to try | What to check |
| --- | --- | --- |
| Month | Drag Proofs across the boundary between two dates. Repeat with both tasks. | The highlighted day and the committed date match. Try both sides of the boundary and a gap. |
| Week, repeated returns | Move Print across two days, then return Print and Ship to Unscheduled without closing it. | Each day shows one landing position. The tray count and visible rows must agree after both releases. |
| Week | On a wide Mac, move slowly through the six-point gutter. On a phone, tablet or narrow Mac, drop onto a different day's task list. | The wide grid splits the gutter halfway. Check scrolling, preview flicker and the day on release. |
| Agenda | Drop Proofs beside Print. Drag the scheduled row down to Unscheduled. | Only scheduled tasks can be cleared. Check that the original row returns on cancellation. |
| Hours, Due rows | In Candidate, drag Print over Ship, then drag it over the hour ruler. | Only the top rows change order. Neither task gets a time. Reset restores the sample order. |
| Hours, collisions | Move Review to 4:15 AM, crossing Studio visit at 5 AM. | Review moves into the same column it will occupy on release. Both titles remain readable. |
| Hours | Drop either chip just above and below a quarter hour. Move Review and try the lower resize edge. | Each hour is 52 points. A 13-point step advances 15 minutes. Drops round down. Check the first and last slot and that the pair stays in order. |
| Hours, habit | Move Walk to an empty hour. | Check its preview, planned time and duration. |
| Hours, event | Move Studio visit, then resize it. | Moving preserves its 45 minutes. The event is simulated and changes stay in the lab. |
| Views | Drag Focus onto Studio and back onto Today. Then try dragging onto itself and outside the card. | Downward moves land after the original target. Upward moves land before it. A cancelled move should leave the order unchanged. |

For each case, record the platform, sample, starting item, release point and result. Mark it approved or describe what felt different. A passing automated test does not approve any case.

## Running locally

Use the same generated bindings, Rust static libraries and Mac scene library as a local Tasks build. Run from the repository root.

```sh
scripts/drag-lab.zsh mac
scripts/drag-lab.zsh check
open -n "build/drag-lab/mac/Haru Drag Lab.app" --args --candidate
scripts/drag-lab.zsh sim <booted-simulator-UDID>
scripts/test-drag-lab.zsh <booted-simulator-UDID>
```

The lab uses a fresh HARU_TEST_DIR and the bundle ID dev.haru.draglab on iOS or dev.haru.draglab.calendar on macOS. The shared drag implementation lives in HaruInteraction. The lab build restores the comparison branches in a disposable CalendarPanel copy and replaces EventKit connections and writes with sample data. The offscreen Mac check skips the comparison patch and uses the Tasks calendar with sample defaults and measurement probes. It checks task URLs, delayed provider ordering, selection isolation, rejected text, Timeline hover alignment, scrolling, immediate pickup during settlement, multi-item moves between List, Calendar and Board, and undo and redo after reload. It also replays the outgoing sync packets twice into a second local database and verifies the resulting schedules and board sections. These checks use the application drop handlers and bypass live iCloud delivery.

For a separate EventKit test, run `scripts/test-drag-eventkit.zsh <booted-disposable-simulator-UDID>`. It installs a temporary app, grants that app calendar access on the simulator, creates a local calendar and moves a 45-minute event using the Tasks calendar model. It verifies the start and duration after reload, deletes the temporary calendar and uninstalls the app. Use a simulator without personal accounts.

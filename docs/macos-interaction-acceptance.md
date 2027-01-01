# Tasks on macOS — interaction acceptance

**18 criteria passed the live checks. Six still need hands-on or profiling work** (10, 15, 16, 19, 23, 24).

Tested from the working tree on macOS 27.2.1 (26B131). The foreground check launches the Tasks SwiftUI application, its menu commands and AppKit window in a separate test bundle with a temporary library. It sends process-local events and checks the mounted views and model. It leaves the installed app unchanged. A test driver supplies six tasks, an attachment presenter with a TIFF, a nested popover anchor, and a reusable native row. These checks do not cover the attachment import workflow.

Run `scripts/check-live-interaction.sh` on an idle desktop with the project's generated Swift bindings and release FFI library available. The app activates its own window. Other applications taking focus can interrupt hover timing. Run `HARU_NATIVE_TAGS=1 scripts/check-live-interaction.sh` to include the separate native help probe. Its observations are logged separately from the pass/fail assertions.

The final foreground run passed 92 assertions, including setup and key-window checks. Earlier runs lost foreground status and interrupted timing or shortcut checks. The five Swift package tests, TooltipSystemTests, HoverTests, NativeInteraction, DragLifecycleTests, interaction stability checks and interaction lint passed. The two package snapshots were updated after visual comparison with the existing insertion-gap and toast design.

| # | Criterion | Result and evidence |
|---|---|---|
| 1 | ⌘K isolation | Live — command palette on the second pane. Background row hover clears, hit testing resolves to the overlay and ⌘N and ⌘D cannot change the workspace. |
| 2 | ⌘N across panes | Live — composer covers both inboxes. Checked row coordinates in both panes and attempted ⌘K. |
| 3 | ⌘⇧F across chrome and inspector | Live — opened search with a task selected. Probed sidebar, toolbar, detail and row coordinates and checked selection after dismissal. |
| 4 | Backdrop click | Live — mouse down and up over a row dismissed the palette without selecting the row. |
| 5 | Menus and popovers | Live — a native menu and a transient popover each cancelled pending and visible help on the workspace coordinator. |
| 6 | Animation isolation | Live — checked ownership at first mount and 45 ms after dismissal, then checked release. Sampling does not measure every frame. |
| 7 | Image Escape | Live — the actual lightbox closed with task detail still selected. |
| 8 | Crop Escape | Live — cancelling the editor left the viewer mounted and the task selected. |
| 9 | Nested Escape | Live — a native anchor inside the toolbar Display popover closed first. A second Escape closed Display. |
| 10 | Korean, Japanese and Chinese input | Partial — inserted marked text into the palette field. With each system input source, verify candidate selection, Escape to cancel composition, Return to commit and subsequent Escape to dismiss. |
| 11 | Escape repeat | Live — sent repeated Escape events after cancelling crop and viewer. The parent remained open. |
| 12 | Focus identity | Live — verified restoration to a mounted field, then rejected it after its owning task changed and after removal. |
| 13 | Row margins | Live — moved from a positive hover into the margin and checked row state and geometry. |
| 14 | Rounded corners and gaps | Live — probed a rounded corner and just beyond a row boundary. Adjacent 34-point rows share an edge. |
| 15 | Title cursor | Partial — checked the mounted cell's edit eligibility with Shift, Command and selection mode. Visually verify I-beam and arrow changes with the pointer stationary. |
| 16 | Interrupted resize | Partial — set the horizontal resize cursor and checked that opening the palette cleared it. Interrupt a real split or schedule resize with a modal and app switch, then check the cursor on return. |
| 17 | Scroll hover | Live — a wheel event cleared a hovered row. Check physical trackpad momentum and scrollbar dragging separately. |
| 18 | Row reuse | Live — reassigned a mounted cell between down and up and checked that the replacement task stayed unselected. |
| 19 | Tooltip eligibility | Partial — checked no help for a visible short title and completion control, and removed matrix completion narration. Inspect clipped names, disabled reasons, calendar, board, editor and inspector tips visually. |
| 20 | Stale timer | Live — opened the palette with help pending and checked after the 500 ms delay. |
| 21 | Managed exit | Live — pending exit cancelled immediately. Visible help survived the initial exit and disappeared after the 120 ms grace interval. |
| 22 | Unchanged hover | Live — repeated one target every 50 ms for 13 requests on the window coordinator. Help became visible while requests continued. |
| 23 | Drag previews and insertion | Partial — production drag lifecycle, preview, matrix and layout stability fixtures passed. A display-link probe sampled 488 list frames with simulated drag input. Maximum hierarchy alignment error was below 0.001 pt, including cancellation, rapid changes and handoff. Check physical pickup, insertion motion, cross-pane drop and cancellation on list, board and matrix at normal and reduced motion. |
| 24 | Teardown | Partial — checked weak references to the task window, viewer and crop panel, an empty presentation stack and zero pointer and drag registrations and monitors. Repeat open and close cycles under Instruments to check other observers, focus monitors and long-term growth. |

## Native tooltip evaluation

The live probe places a test view under the existing pointer in the Tasks window and exercises both AppKit tooltip rectangles and the ordinary view tooltip. It logs owner callbacks, key status and visible in-process windows. It replaces a rectangle, opens a palette and removes the registration. The probe does not move the system pointer.

One run delivered the original owner callback and showed a native help panel. Removing the original rectangle cleared that panel. In a separate run the replacement callback and visible native panel first appeared after the palette opened while Tasks was key. Explicitly removing the replacement registration cleared the panel. Other runs delivered no baseline callback, including runs where the app lost key status. The plain view tag did not yield a reproducible baseline.

**Keep the managed backend.** A native rectangle left registered under a modal did not reliably isolate help. Explicit removal looks promising, but this probe does not establish whether a native adapter that unregisters every affected rectangle before presentation would pass. No mixed backend was introduced.

Before switching, use a physical pointer to confirm the initial native tag appears. Repeat with a modal, menu and popover both during the delay and while visible. Explicitly unregister the old rectangle during reuse and on presentation, verify that no stale text appears, then verify re-entry and Escape. Compare plain view tags with rectangles under the same conditions.

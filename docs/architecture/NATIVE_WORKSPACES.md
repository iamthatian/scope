# Native workspaces

Tasks, Notes and Journal keep their own models, navigation histories and persistence. AppKit and UIKit own pane layout. The platform adapters live in the directories already included by the macOS build and the synchronized iOS source group. Shared haru-tasks://task/A5DEBC73-8C3C-4622-ADE7-61E156E58C94presentation rules belong in the shared Haru UI packages (HaruPresentation, HaruInteraction, HaruComponents, HaruWorkspace) alongside the existing domain adapters.

## Current boundaries

- [DesktopWorkspace](../../apple/Packages/HaruWorkspace/Chrome/DesktopWorkspace.swift) owns the AppKit divider, width constraints and sidebar collapse. The product supplies the visibility policy and a per-app width preference. The document controller stays mounted when the sidebar closes. Both hosting controllers draw through the title bar so the 44-point header includes the traffic lights. Keep preference readers such as the Tasks selection dock in the same hosting tree as their producers.
- [TaskWindowContent](../../apple/Apps/Tasks/Window/TaskWindow.swift) still owns the native List, Board and Matrix. Its pane geometry comes from the document column after AppKit lays out the sidebar. The secondary task split stays inside that column. [WindowDragArea](../../apple/Packages/HaruWorkspace/Window/WindowDragArea.swift) handles unoccupied header space. Keep buttons, fields and split dividers outside its hit area.
- [TaskViewport](../../apple/Packages/HaruRendering/Viewport/TaskViewport.swift) gives task and project properties, the task editor and Calendar a flipped AppKit document or a UIKit scroll view. [TaskTitleField](../../apple/Packages/HaruComponents/Inputs/TaskTitleField.swift) edits the title with NSTextField or UITextView. Existing rich-text views and attachments stay mounted inside the document. The Mac inspector retains its editor during eligible multiple selections. The iOS Properties sheet uses a navigation controller.
- [NativeChoice](../../apple/Packages/HaruComponents/Pickers/NativeChoice.swift) supplies AppKit and UIKit menu buttons. Inspector selections dispatch domain IDs through the existing model actions. [PopoverField](../../apple/Packages/HaruComponents/Inputs/PopoverField.swift) keeps marked text in the platform field editor. Date, estimate, section, label and project popovers use native inputs and option buttons inside hosted panels. Filtering, validation, creation and commit rules remain in the existing editors. [TaskDateControls](../../apple/Apps/Tasks/Features/Detail/TaskDateControls.swift) binds range, time and time-of-day controls to the draft until Apply.
- [TaskCalendarGrid](../../apple/Apps/Tasks/Features/Calendar/TaskCalendarGrid.swift) places hosted weekday and date cells using native child controllers. It measures a single month or year and mirrors columns for right-to-left layouts. [ScheduleGrid](../../apple/Apps/Tasks/Features/Timeline/ScheduleGrid.swift) scrolls a virtual document centered at 100,000 points. Its hosted slice is viewport-sized. [NativeSchedule](../../apple/Apps/Tasks/Features/Calendar/NativeSchedule.swift) draws mark labels, date spans and indicators. [NativeAgendaEvent](../../apple/Apps/Tasks/Features/Calendar/NativeAgendaEvent.swift) renders event times, calendar names and linked titles. [ScheduleDrawing](../../apple/Apps/Tasks/Features/Timeline/ScheduleDrawing.swift) paints the axis, hour lines, event blocks and previews. [ScheduleTracking](../../apple/Apps/Tasks/Features/Timeline/ScheduleTracking.swift) tracks taps, moves and resizes. Mark movement uses the clip's coordinates and timebox edges use window coordinates. The viewport owns magnification on Mac and pinch on iOS. ScheduleGrid previews the scale and commits the zoom at gesture end.
- The Notes library uses [LibraryRows and LibraryGallery](../../apple/Packages/HaruWorkspace/Panes/LibraryRows.swift) on Mac and [PhoneListViewport](../../apple/Phone/ListViewport.swift) on iPhone and iPad. Both reuse native cells for the list and gallery. Gallery mode persists during selection. The same reference drop, search excerpt and menu callbacks work in both layouts. Gallery cards display text previews and do not load attachment thumbnails.
- Journal uses the native library table on Mac and native collection cells for entries and month headings on iOS. The mobile day, ranked search and trash lists keep their original ordering. [EntryThumbnail](../../apple/Apps/Journal/Features/List/EntryThumbnail.swift) reads through the library preview queue and downsamples to the cell's display scale. Both editors use the native title field with an entry-specific date placeholder and the existing rich-text editor. Metadata triggers and mood and activity choices are native. The hosted place panel uses native search, map link and action controls. [JournalPinMap](../../apple/Apps/Journal/Features/Maps/JournalPinMap.swift) uses MKMapView for point selection.
- [CalendarButtons](../../apple/Packages/HaruComponents/Calendar/HaruCalendarDayCell.swift) reuses native buttons in day, month and year pickers. The hosted pickers supply date arithmetic, range state and keyboard navigation.
- [GraphCanvas](../../apple/Packages/HaruComponents/Graph/GraphCanvas.swift) uses Core Graphics for the minimap and portable renderer. Macs with Metal retain the accelerated path. [GraphInput](../../apple/Packages/HaruComponents/Graph/GraphInput.swift) handles navigation and selection. Shared search fields use PopoverField. Connection and graph searches use [PaletteTable](../../apple/Packages/HaruPresentation/Palettes/PaletteTable.swift) to display matches and resolve selection by ID.
- [NativePanel](../../apple/Packages/HaruComponents/Controls/NativePanel.swift) composes switch, segment and action rows in NSStackView and UIStackView. Graph preferences, node actions, traversal scope and filter controls share those rows. Graph projection uses a menu in compact windows. The existing graph scene owns selection, pins, layout and persistence.
- Advanced filters, Notes details, habits and the focus timer use TaskViewport. Filter inputs edit the draft until Apply or Save. Rule menus resolve a child by ID before excluding or removing it. Quick filters reuse PaletteTable. Notes and habits share native title inputs with Tasks and Journal. Return in a Mac note title transfers focus to the document, while Return in aliases inserts a line break. Task activity keeps the existing Mac rich comment editor and uses a growing UITextView on iOS.
- [SuggestionSurface](../../apple/Packages/HaruPresentation/Popovers/SuggestionSurface.swift) presents editor suggestions in NSTableView or UITableView. The editor owns keyboard navigation and checks the document and caret before committing a selection. The Mac panel cannot become key. UIKit positions the table above the keyboard. Document Find uses AppKit inputs and actions on Mac and the text view’s find interaction on iOS. Mac formatting and link controls use native buttons inside the floating host. The UIKit writing menu resolves templates and outline entries when opened.
- Attachment actions and saved-view menus use NativeChoice. File preview, unlocking and export stay with AttachmentPresenter. Task view reordering uses the same model action from drag and drop and Move up or Move down. Notes and Journal use the saved-search catalog.
- Habit history uses 28 date buttons plus weekday headers. Binary days toggle directly and measured days open the amount editor. Compact Calendar dates use the same button implementation inside the existing per-day drop targets. Calendar controls reuse the existing EventKit connection and scheduling actions.
- [PhoneWorkspace](../../apple/Phone/PhoneWorkspace.swift) uses the existing UUID path for compact navigation and regular-width detail selection. Regular windows show the collection at full width until a record opens. The trailing primary column then holds the detail. Closing the detail pops one UUID. Journal Calendar, Media and Maps each retain a separate history.
- [PhoneNavigation](../../apple/Phone/PhoneNavigation.swift) keeps a hosting controller per tab ID. UITabBarController reports user selection through the existing destination binding. UINavigationController owns compact record and habit history. Its delegate reconciles a completed back gesture with the model after the transition. Local SwiftUI navigation containers supply toolbar content and sheets.
- [PhoneTaskCells](../../apple/Apps/Tasks/Features/List/PhoneTaskCells.swift) supplies reusable hosted cells and diffable identities to vertical Board columns and Matrix. List keeps its specialized native cells and swipe actions. [PhoneMatrixLayout](../../apple/Apps/Tasks/Features/Matrix/PhoneMatrixLayout.swift) measures rows at the available column width and locates visible rows by binary search. Both platforms use [TaskList](../../apple/Apps/Tasks/Model.swift) for drag eligibility, insertion order and the pending Matrix projection.

Crossing a size class recreates the hosted hierarchy. The route survives that transition. Verify editing focus, text selection, and scroll position separately before assuming they survive too.

## Phase 3 editor surfaces

- [Document Find](../../apple/Packages/HaruComponents/Inputs/HaruSearchUI.swift) uses a pane-anchored AppKit view in Tasks, Notes and Journal. It keeps both text fields mounted when the match count, validation error or replacement controls change. The existing document session owns navigation and replacement. On iPhone and iPad, [MobileWriting](../../apple/Packages/HaruComponents/Editor/MobileWriting.swift) uses the text view’s UIKit Find navigator.
- [MediaPreview](../../apple/Packages/HaruComponents/Attachments/MediaPreview.swift) shares the width calculation between TextKit and the native image and video container. Resizing the container preserves the hosted card, its selection and its playback controls. Inline previews and the lightbox fit the image. Gallery thumbnails fill the tile. The editor retains its resize gestures and commits the width fraction on release.
- [RelationshipRow](../../apple/Packages/HaruComponents/Forms/RelationshipRow.swift) uses native stack views for task connections, note references and the mobile Related Items popover. The owning inspector or popover supplies navigation, draft saving and removal actions. Derived references have no unlink control.

## Phase 4 Calendar and Timeline

- [CalendarLine](../../apple/Apps/Tasks/Features/Calendar/CalendarLine.swift) lays out task rows and timed habits in AppKit and UIKit. CalendarPanel still owns date arithmetic, overlap lanes, drag feedback and scheduling. Habit check-ins and amount editing use the existing model.
- [CalendarDropReceiver](../../apple/Apps/Tasks/Features/Calendar/CalendarDropReceiver.swift) reads task links and text from the pasteboard or item providers. External references keep their order and never expand to include the local selection. Local drags retain the existing selection and landing behavior.
- [ScheduleTracking](../../apple/Apps/Tasks/Features/Timeline/ScheduleTracking.swift) positions the Timeline insertion hint in local coordinates. The hint ignores hit testing and hides on exit or drag.

## Phase 5 Notes library

- [LibraryCell](../../apple/Packages/HaruWorkspace/Panes/LibraryCell.swift) discards rendered text, symbols and accessibility children when a Notes row or gallery card detaches. The title starts a reference drag with a snapshot of the row or card. The menu anchors to the visible part of the cell.
- [PhoneRecordCell](../../apple/Phone/RecordViewport.swift) drops offscreen Notes label contents on memory warnings. It can rebuild a prefetched cell that returns without a new binding. A drag preview must match the original note reference. Drop completion resolves the destination ID captured at release.
- The [phone fixture](../../tests/ux/PhoneListBenchmark.swift) scrolls three passes through 1,000 synthetic notes per layout and posts a memory warning after each pass. [NoteLibraryDrag](../../tests/ux/NoteLibraryDrag.swift) drags between the visible cells and verifies both IDs on the saved link. Counts track previously visible cells that remain alive. The warnings exercise the app's response without putting the device under system-wide memory pressure.

The 1,000-note check on 30 December 2026 retained nine observed Mac list cells and 14 gallery cells across all three passes in two window cycles. Both window hosts and models released. On the physical iPhone 17 the observed list pool reached ten cells and the gallery held at 12. List and gallery link drags passed on that phone and the iPhone 17 and iPad Pro simulators. These are debug fixture measurements at the tested window sizes.

## Phase 6 Journal metadata and places

[JournalControls](../../apple/Apps/Journal/Features/Editor/JournalControls.swift) uses AppKit and UIKit scroll views for the metadata bar and for attached places, recent places, custom text and MapKit suggestions. The buttons use the current entry and the visible trigger position. [JournalMetadataPickers](../../apple/Apps/Journal/Features/Editor/JournalMetadataPickers.swift) retains the hosted picker content, compact sheet adaptation, map provider menus and editor bindings. Changing entries dismisses the prior picker. Only the current location action requests authorization. Cancelling the request invalidates any pending reverse geocode.

## Phase 7 Graph, saved views and habit activity

All three products anchor Graph actions and options with [NativePopoverAnchor](../../apple/Packages/HaruPresentation/Popovers/NativePopoverAnchor.swift). AppKit owns the transient popover and UIKit presents the adaptive popover. The hosted panels still use the window's theme, tooltip and peer coordination. Graph Find runs one cancellable search per query and layout, then reuses the ordered matches for navigation, count and highlights.

Tasks registers each saved-view list with its own [native drop markers](../../apple/Apps/Tasks/Features/Calendar/CalendarDropReceiver.swift). The source and target use record IDs. A list order change or dismissal invalidates the proposal. The inspector gathers activity for its selected habit during indexing. [Activity rows](../../apple/Apps/Tasks/Features/Habits/HabitActivityRows.swift) append 12 entries at a time, reuse existing labels and refresh changed amounts, units and localized dates. The inspector owns scrolling.

Run `scripts/check-graph-scene.sh` for optimized search and selection measurements. On 30 December 2026, 100 queries against 2,000 synthetic nodes took 3.54 ms median and 4.29 ms p95 for filtering. Locating the first result took 0.012 ms median and 0.037 ms p95. These timings cover the scan and selection method, excluding display and input latency. Use `scripts/check-workspace.sh <iPad-UDID>` for presentation and dismissal and add `--popover-only` for a compact iPhone check. The Mac habit workflow exercises mixed histories and paging with 2,000 check-ins.

## Verification

Run `HARU_LIBRARY_CHECKS=1 scripts/bench-views.sh Journal` on Mac and `scripts/bench-phone-lists.sh Journal` on iPhone and iPad simulators. Check title editing, narrow metadata layout, map links, recent places, removal and clearing. Run `scripts/check-journal-tracking.sh` to exercise authorization decisions, thumbnail decoding and draft recovery across a failed write, reload and retry. These fixtures use synthetic entries and do not request real location access.

Run `HARU_LIBRARY_CHECKS=1 HARU_BENCH_COUNT=1000 scripts/bench-views.sh Notes` to profile Mac list and gallery reuse, footprint and teardown. Run `HARU_NOTE_DRAG=1 scripts/bench-phone-lists.sh Notes` for the simulator drag tests. Set `HARU_BENCH_DEVICE` to an installed iPad device type to exercise the wider gallery.

Run `scripts/drag-lab.zsh check` for Mac Calendar transfers, overlapping Hours blocks, settlement and Timeline hover. Run `scripts/test-drag-lab.zsh <booted-simulator-UDID>` on iPhone and iPad after building the simulator lab. See the [lab guide](../../tests/drag-lab/README.md) for setup.

Run `scripts/check-editor-surfaces.zsh` after building the Tasks bindings and static libraries. The offscreen Mac check covers Find navigation, marked text, selection, regex validation, replacement permissions, undo and redo. Run `scripts/check-editor-surfaces.zsh <booted-simulator-UDID>` for the shared UIKit checks. Both platforms exercise image sizing and reuse, action rebinding and removal availability. The simulator check uses a temporary bundle and uninstalls it on exit.

Run `scripts/check-workspace.sh` on macOS. Give it a booted iPad simulator UDID to also run the standalone UIKit fixture. That fixture changes the environment size class and checks split sizes, compact record and habit pushes, back navigation, tab selection and Matrix layout with 500 rows in the first quadrant. The standalone tests also check document sizing, calendar rows and Timeline offsets. Both platforms exercise panel switches, segmented controls, actions and suggestion selection after scrolling and filtering. The Mac test checks title submission, alias line breaks and search keyboard navigation. It also probes blank header space and a button after sidebar and width changes. These fixtures use test models and do not exercise persistence or a real editor.

Run `scripts/bench-phone-lists.sh Tasks` to exercise List. Set `HARU_BOARD_TEST=1` or `HARU_MATRIX_TEST=1` to exercise the corresponding collection with seeded tasks.

Run `HARU_LIBRARY_CHECKS=1 scripts/bench-views.sh Notes` for the Mac library checks, `HARU_GALLERY_TEST=1 scripts/bench-phone-lists.sh Notes` for the UIKit gallery, and `scripts/check-timeline-ios.sh` for linked events, inspector menus, attachment insertion, habit history and mark snapshots.

Exercise each product with the sidebar initially shown and hidden. Resize the divider, relaunch, open a detail, move between compact and regular widths, then navigate back. Also check task split restoration, trash selection, Journal links and Notes editing during resizing.

## Phase 8 performance audit

The [cross-product audit](NATIVE_PERFORMANCE_AUDIT.md) records Mac frame preparation at 60 and 120 Hz, repeat visits and teardown, simulator scroll cadence, drag pickup, editing and thumbnail costs. The next optimization targets are Mac record opening, Journal and Notes selection, and Tasks window resizing.

## Phase 9 performance follow-up

[Measurements and changes](NATIVE_PERFORMANCE_FOLLOWUP.md) cover native row measurement, selection and resize invalidation, Mac opening times and the first physical iPhone comparison for all three products.

## Phase 10 record opening

[Record opening on Mac](NATIVE_RECORD_OPENING.md) isolates navigation, records layout and display time, and compares the three products on repeated window cycles. Use HARU_OPEN_ONLY=1 with the interaction benchmark for this workload.

## Phase 11 editor layout

[Mac editor measurements](NATIVE_EDITOR_LAYOUT.md) cover opening geometry across all three products, fitted height parity and the separate rich editor simulations. Use HARU_EDITOR_OPEN=1 with HARU_OPEN_ONLY=1 to inspect the editor after each synchronous display flush.

## Phase 12 viewport stability and resize

[Viewport audit](NATIVE_EDITOR_VIEWPORT.md) covers selected-text reflow across all three Mac apps, the cost of final layout, rich document scrolling and a plugged-in iPhone control. Use HARU_EDITOR_RESIZE=1 with the interaction benchmark to resize an open editor.

## Phase 13 device validation

[Physical iPhone and simulated iPad measurements](NATIVE_DEVICE_VALIDATION.md) cover all three apps. The wireless iPhone runs captured whole-device drain and process impact on battery.

## Remaining measurements

| Order | Work | Check before replacing the existing surface |
| --- | --- | --- |
| 1 | Physical iPad | Repeat the isolated display and Power Profiler workloads when a tablet is available. |

Keep Settings, onboarding and Overview hosted. Profile before reordering the remaining work. Compare identical datasets and release builds for scrolling, navigation, drag, typing, attachment loading and resizing. Record frame preparation and missed deadlines at 60 and 120 Hz, retained memory after repeated visits, and device energy use. Treat 5 ms of preparation as a target pending measurements.

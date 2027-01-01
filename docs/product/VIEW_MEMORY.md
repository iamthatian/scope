# Remembering views in Haru

A destination opens with its own display settings. If it has no override, it inherits the current default. Tasks previews changes until you save. Notes and Journal remember presentation changes on this device. Visiting it, opening a link, or going Back never changes its preference.

| Destination | What persists | Where to change it |
| --- | --- | --- |
| Tasks lists and projects | Layout, sort, grouping, sublist scope, completed visibility, board grouping and lanes, card details, hidden stages, timeline grouping, zoom and display switches | Display, then Save in the view strip |
| Tasks built-in destinations | The same settings where supported, with a separate default from projects | Display, then Save in the view strip |
| Notes folders, All Notes, Pinned, tags and saved views | List or Gallery and sort order | Display options above the notes |
| Individual notes | Note or Whiteboard | Switch in the document header |
| Journals, All Journals, tags and saved views | Timeline, Calendar, Media or Maps | Sidebar on Mac and tabs on iPhone |

**Use as Default** affects destinations without an override. **Reset View to Default** removes the current override. For Journal, use the context menu on a mode on Mac or Display options in Journals on iPhone.

## Task views

Projects start the strip with **Overview** and **Tasks**, followed by custom views. **Open overview** selects the fixed Overview tab. It shows project details, progress and milestones. Filter, Display and save controls return when you select a task view. Visiting Overview keeps each task view’s unsaved changes.

**Tasks** is the project’s default task view. Inbox, Today, Upcoming, All tasks and ordinary lists use **Default**. The table below calls both versions Default. Older saved views that specify Overview open as lists and keep their stored layout until you explicitly change it.

Filter narrows the current destination. Multiple selected values in one condition match any value. Separate conditions must all match. Advanced expressions keep their grouping and exclusions. The toolbar count is the number of conditions. Clearing filters preserves the destination and display order. Legacy named searches keep their separate navigation behavior.

Display changes the layout and its supported options immediately. List and Board have independent property selections. An implicit List selection keeps compact subtask metadata. A saved layout that cannot currently run falls back to List without changing the saved preference.

Each destination remembers its selected task view. The dot on a pill compares working criteria and presentation with their baseline, including changes made before switching away. Equivalent reordered or repeated Boolean predicates and implicit presentation defaults compare equal.

| Pill | Save | Revert or discard |
| --- | --- | --- |
| Default without filters | Save the presentation locally for this destination | Restore its unfiltered baseline |
| Default with filters | Name a new synced view | Restore the unfiltered baseline |
| Named view | Update its synced collection record | Load the latest saved configuration |
| Italic Untitled | Name the draft and replace its pill | Discard the draft and select Default |

Use **+** to start from the destination’s saved default. Drag a named pill to reorder it. Its context menu supports rename, duplicate and delete. Duplicate copies the saved version. **Save as new view** copies the current working version. The default task pill stays ahead of custom views. Its context menu also manages inherited display defaults.

Named configurations use the existing search collection, scope, criteria, presentation and fractional position fields. Older searches without a scope appear under All tasks. Working changes and temporary views stay local. An incoming update replaces a clean configuration. For conflicting edits, Save offers to keep a separate copy, use the incoming version, or replace it. Storage checks the preceding revision during the local transaction. A failed update leaves the draft available. Remote deletion returns clean views to Default and turns edited views into temporary drafts.

## Returning to a place

Back and Forward restore the working session for the visited pill. Individual filter edits do not add history entries. Folded tasks belong to each pill, and list, board and timeline positions also depend on layout. Reopening a destination restores its list offset and, where appropriate, a surviving selection. On iPhone, browsing a task list does not push a detail screen. The app keeps up to 32 recent list positions in scene storage. Restoration across launches depends on the system restoring that scene. Search phrases, drafts and document contents are excluded.

Calendar dates, timeline positions, graph viewports, board columns, and folded task sections are session state. A graph remembers its camera, selection and automatic positions separately for each collection or focused item and mode. Moving a node pins its position locally across launches. Arrange graph respects pins. Reset layout clears them for the current scope and mode. The app keeps the usual launch destinations and reads their saved preferences. These settings are independent on Mac and iPhone.

## Regression checks

Run `scripts/check-view-memory.sh` after building the native dependencies. It uses disposable libraries. An optional product argument such as `Notes` runs one suite.

For a device check, open a project in Board, change the column grouping, switch to Upcoming, change its timeline zoom, then return to the project. Repeat through Trash and the command palette. Save before relaunching to check persistence. Verify that a sibling list retains its own layout. In Notes, open the same whiteboard from two folders or searches and check a second note stays in text mode. In Journal, open a Calendar entry and return, switch journals, then reselect the original journal.

# Remembering views in Haru

A destination opens with its own display settings. If it has no override, it inherits the current default. Choosing a layout or display option saves the destination's configuration on this device. Visiting it, opening a link, or going Back never changes its preference.

| Destination | What persists | Where to change it |
| --- | --- | --- |
| Tasks lists and projects | Layout, sort, grouping, sublist scope, completed visibility, board grouping and lanes, card details, hidden stages, timeline grouping, zoom and display switches | Layout and display controls beside the title |
| Tasks built-in destinations | The same settings where supported, with a separate default from projects | Layout and display controls |
| Notes folders, All Notes, Pinned, tags and saved views | List or Gallery and sort order | Display options above the notes |
| Individual notes | Note or Whiteboard | Switch in the document header |
| Journals, All Journals, tags and saved views | Timeline, Calendar, Media or Maps | Sidebar on Mac and tabs on iPhone |

**Use as Default** affects destinations without an override. **Reset View to Default** removes the current override. For Journal, use the context menu on a mode on Mac or Display options in Journals on iPhone.

In Tasks, choose **Save view…** in Filters to name the current filters and display settings. A selector appears beside the title when the destination has saved views. Each view belongs to its originating list or built-in destination. Older filters without a destination appear under All tasks. Labels remain available in Filters.

Switching destinations preserves temporary edits for the session. A dot marks changes to a named view. Use the selector to update, revert, or save a copy. Drag a view to reorder it or use its ellipsis to rename, duplicate, or delete it. Deleting the active view restores Default and leaves tasks untouched. Saved configurations use the library’s sync path. Temporary filters and the current selection stay local.

Typing a search does not create a view. History and Trash use their supported layouts. A temporary fallback leaves the stored choice intact.

## Returning to a place

Back and Forward use the navigation history of the current session. Reopening a destination restores its list offset and, where appropriate, a surviving selection. On iPhone, browsing a task list does not push a detail screen. The app keeps up to 32 recent list positions in scene storage. Restoration across launches depends on the system restoring that scene. Search phrases, drafts and document contents are excluded.

Calendar dates, timeline positions, graph viewports, board columns, and folded task sections are session state. A graph remembers its camera, selection and automatic positions separately for each collection or focused item and mode. Moving a node pins its position locally across launches. Arrange graph respects pins. Reset layout clears them for the current scope and mode. The app keeps the usual launch destinations and reads their saved preferences. These settings are independent on Mac and iPhone.

## Regression checks

Run `scripts/check-view-memory.sh` after building the native dependencies. It uses disposable libraries. An optional product argument such as `Notes` runs one suite.

For a device check, open a project in Board, change the column grouping, switch to Upcoming, change its timeline zoom, then return to the project. Repeat through Trash, the command palette and a relaunch. Verify that a sibling list retains its own layout. In Notes, open the same whiteboard from two folders or searches and check a second note stays in text mode. In Journal, open a Calendar entry and return, switch journals, then reselect the original journal.

# Finding your way around Haru

Design review of Tasks, Notes and Journal on Mac and iPhone. Based on Haru’s sample builds, screenshots and SwiftUI routes, plus published competitor documentation. The proposals below are design recommendations. Competitor apps were not tested hands-on.

## The problem in one example

The Tasks sidebar permanently offers Canceled and Done. Board and Timeline live in a footer menu alongside Import TickTick. A person who wants to plan a project must discover that menu, open a sheet and close it to get back to the workspace. On iPhone, Browse looks like the place to find those views, but they live in the ellipsis menu instead. Making the icons larger would leave that trip intact.

## Where to put things

| User question | Control | What stays visible |
| --- | --- | --- |
| Where am I working? | Mac sidebar or labeled iPhone tabs | Selected destination, project, folder or journal |
| How do I want to see these items? | Layout switcher beside the collection title | Current layout, with alternatives one action away |
| Why am I seeing these items? | Filter and sort controls near the list | Active constraints and a clear way to remove them |
| How do I get back here? | Star a collection or save a filtered view | Named shortcuts in the sidebar and mobile library |
| What belongs to this item? | Inspector on Mac, details sheet on iPhone | Useful populated fields and links |
| What can I do once? | Context menu, action menu or settings | Frequent actions in context, destructive and maintenance commands farther away |

Use named destinations for places people revisit. Use a sheet for a short task with a natural finish. Preserve scope, selection, scroll position and filters on a layout change. Where a view has a different scope, say so in its title.

## Tasks

| Current route | Proposed change |
| --- | --- |
| [Mac sidebar footer](../../apple/Apps/Tasks/Tasks.swift#L87) and [iPhone More](../../apple/Phone/Phone.swift#L374) both enumerate [seven unrelated options](../../apple/Apps/Tasks/Features/Detail/TaskReview.swift#L5) | Start with Inbox, Today, Upcoming and Projects. Give Focus, Matrix and Weekly Review named entries in a collapsible Tools section. Move Import TickTick to Import and Export. Put Canceled and Done under History. |
| Board opens in a sheet. A project and a saved filter can also open it. | Use List and Board in the main workspace. Keep existing shortcuts into the same view. Check which [board filters](../../apple/Apps/Tasks/Features/Board/TaskBoard.swift#L58) match the list before promising identical results. |
| Timeline switches between tasks and projects. Dependencies can show a network. | Keep an explicitly labeled planning destination for cross-project work. Only offer a project-level view when its data really follows the project. |
| [Saved searches](../../apple/Packages/HaruComponents/Inputs/SearchActions.swift) can require opening a submenu and selecting Apply. | Tap the name to open. Put Edit, Rename and Remove in its context menu. Keep favorite searches visible on both platforms. |
| Task details expose several competing action groups. | Put title, completion, notes and scheduled date first. Show an existing reminder or dependency inline. Put optional properties behind one Details control. |

**iPhone starting point** — Today, Upcoming, Browse. Keep Add reachable from all three. Browse should list Inbox, Projects, Favorites, Tools and History. Let frequent users promote a project or tool to a tab.

**Today** — The midnight run produced a list of repeated “Planned Dec 27” labels. Group carried-over tasks under a single heading with a reschedule action. Preserve genuine deadline warnings. A missed planned date need not mean a missed deadline.

## Notes

| Current route | Proposed change |
| --- | --- |
| [All notes menu](../../apple/Apps/Notes/Notes.swift#L30) doubles as the folder navigator. | Give folders, favorites, tags and saved searches a library column. Keep results and editor independently collapsible. On iPhone, Library should remain reachable directly from the list. |
| [Whiteboard and Show backlinks](../../apple/Packages/HaruComponents/Pickers/References.swift#L43) share a link menu with sharing and unlinking. | Expose a labeled Note / Whiteboard switch on the document. Keep the board attached to the note. Show links and backlinks in a named Connections section. Use resolved titles when available, with a human-readable fallback for unavailable records. |
| [Note details](../../apple/Apps/Notes/Features/Inspector/NoteInspector.swift#L81) places a graph below editable properties and only offers it when relationships exist. | Separate reading related notes from editing metadata. Keep Connections discoverable even when empty. Explain how to link another note. Reserve Save and Cancel for edits. |
| [Browse attachments](../../apple/Packages/HaruComponents/Settings/LibrarySettings.swift#L48) sits among import and management commands. | Make Attachments a library destination. Keep Attach File in the editor. |
| Multiple rows of persistent controls sit above the writing. | Give the title and first paragraph the strongest visual weight. Put formatting at the selection or keyboard. Hide unused metadata and show one document action menu. |

**iPhone starting point** — Library, Notes, Search. A recent document or pinned folder should be accessible without reconstructing a search. Pinned notes within a folder and global shortcuts serve different purposes.

## Journal

The sample run crossed midnight. Journal correctly offered a new draft, but Back produced an empty day. The tester had to open Browse and switch to All Entries to find yesterday. This is a navigation failure even though the data is intact.

- Make **Timeline** the stable history destination. Open today's draft from a visible Write button. Preserve an explicit start-on-today preference for habitual writers. Back from a draft should restore the originating list or offer View all entries on an empty day.
- Put **Calendar** alongside Timeline. Mark dates with entries and let a tap show that day's entries. This would extend the existing date picker and week strip into a browsing view.
- Give **Review** a visible destination that opens the [existing period and activity controls](../../apple/Apps/Journal/Features/Editor/JournalReview.swift#L149). Keep Review this day as a shortcut into the same experience.
- Keep the journal selector separate from date navigation. Make Favorites and On This Day easy to access from Timeline. Show the active journal and date range when filtering.
- Lead timeline rows with a compact date column, a meaningful excerpt and an optional real attachment. Avoid repeating the full date, empty metadata and unrelated task actions on every entry.

**iPhone starting point** — Timeline, Calendar, Review. Write is an action available throughout. A map or media gallery can wait until the core history path works well.

## Competitor findings

| Product | Pattern worth borrowing | Boundary for Haru |
| --- | --- | --- |
| [TickTick](https://help.ticktick.com/articles/7055782010496745472) | Users can promote Focus into primary navigation. | Make the tool discoverable before customization. |
| [Todoist](https://www.todoist.com/help/todoist/features/customize-the-todoist-navigation-bar-L4qpkI0xj) | Mobile tabs can point to projects, filters and labels. | Provide useful defaults before asking anyone to configure tabs. |
| [Superlist](https://help.superlist.com/en/articles/22657-get-to-know-the-sidebar) | Today and Week are distinct workflows. Favorites sit alongside a searchable list directory. | Keep a complete directory even when there are no favorites. |
| [Linear](https://linear.app/docs/display-options) and [custom views](https://linear.app/docs/custom-views) | Layout and grouping belong to the current view. A filtered list or board can become a named destination. | Avoid replicating issue-tracker complexity in personal tasks. |
| [Notion](https://www.notion.com/help/views-filters-and-sorts) | The same collection can have multiple named views with different filters and layouts. | Keep the default view simple. Avoid an always-visible database toolbar. |
| [Obsidian](https://help.obsidian.md/plugins/bookmarks) | Bookmarks can point to searches, graphs and even headings. | Start with stable targets Haru can reliably reopen. |
| [Ulysses](https://help.ulysses.app/en_US/first-steps-library-editor) | Library, sheet selection and writing are distinct concerns. | Collapse columns as space narrows. |
| [UpNote](https://help.getupnote.com/organize-and-manage-notes/find-and-view-notes/add-notes-to-quick-access) and [Focus mode](https://help.getupnote.com/organize-and-manage-notes/view-control/focus-mode) | Global shortcuts help people return. Focus hides navigation while writing. | Preserve a clear exit and restore the same selection. |
| [Craft](https://support.craft.do/en/introduction/navigation) | Starred can contain documents, folders and collection views. The sidebar can show a document outline. | Give the outline a visible label. Hover-only switches are easy to miss. |
| [NoteClick listing](https://firstsited.com/launch/6pmmumlb/noteclick-notes-that-just-click) | Describes sortable, filterable folder views. | Secondary description only. Exact product identity and interactions remain unverified. |
| [Apple Journal](https://support.apple.com/en-euro/guide/iphone/iph6257be047/26/ios/26) | Search and filters support rediscovery through details such as photos and locations. | Show filters for data the library actually contains. |
| [Day One](https://dayoneapp.com/guides/day-one-ios/journal-views-in-day-one-for-ios/) | List, calendar, media and map sit together as ways to revisit a journal. | Put the strongest available modes first. |

## How to judge the next prototype

Run these tasks on Mac and iPhone without telling the tester which icon to press. Record first click, wrong turns, successful return and any lost context. Include a new library, a full library, a narrow window and large text.

1. Open a project, switch to Board, open a task and return to the same column. Return to List with the project intact.
2. Find Focus without using search. Pin a filtered project view and reopen it after launch.
3. Find a note in another folder, open its whiteboard, follow a backlink and return to the original paragraph.
4. Find a PDF without remembering which note contains it.
5. Start with an empty day, find yesterday's entry, then open the month's review. Confirm no blank entry was saved.
6. Begin writing in Notes and Journal. Verify that focus hides unrelated actions, leaves a visible exit and restores navigation afterward.

**Implementation order** — First relocate the existing destinations and fix the empty-day path. Next make Board a persistent layout and separate library navigation from document selection. Then add customizable shortcuts and new browsing surfaces where testing shows a need.

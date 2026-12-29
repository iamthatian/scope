# Suite of sync apps made simple (polish) - grounded
ok now we have the setup down.

here are some things our core philosophy is...

1. de-enshitification (we will build focused products not revenue finding options using slop)
2. we will bring all the things that makes already enshitified products useful also useful/viable (all the features from major competitors but without the paywall and "additional" enterprise functionality (for now → if it does end up happening i.e. due to people liking the ux etc, they will be separate products or be hidden from regular users)). please identify all of the necessary features that people actually want from the competitors (i.e. things apple notes is lacking (compared to all the good stuff lol), things reminders is lacking (compared to todoist, linear, things etc) things freeform is lacking (compared to miro,tldraw,obsidian)), things apple journal is lacking (compared to dedicated journal apps) these things can be small ux things as well that just make the whole thing smooth and intuitive
3. we should sell the app (priced/platform ease of access etc) and not the user/infra
  - data/sync is in the hands of the user (later on more control)
  - local-first (but honestly it is more important that the ux is good)
  - you do not have to be reliant on the platform or even our app (however, we will optimize for major platforms)
4. ai capabilities are there via integration not a built in chat interface
5. every app in the suite can talk to each other (proper integrations and linking with the viable reference within the "ecosystem" -> including perhaps calendar stuff (calendar is per-platform like google calendar or apple calendar or whatever))
6. we will not take VC money to drive our business
7. you pay for the app not the service
8. opinionated
9. avoid fucking making incomprehensible features rather than all handwavy or the other extreme like over cluttering...
10. make beautiful ui/ux
11. we wanna be able to share stuff with others how? well simple fucking app sharing internal links fucking simple af
12. fuck feature bloat (improvements should be non-invasive but immensely useful)



Rant: opinionated vs unopinionated
What i end up seeing with all these
1. People use something like obsidian and get flooded with fucking plugins and complex setups just to get shit done
2. Then i see people fucking using apple notes and "hacking" their way through the shit (like wtf man) and things are unintuitive as fuck
3. We need to provide controlled extensibility or just fucking a strong core library (golang for instance)

# Notes

## Text editing experience
- Instant opening and editing
- Automatic saving and crash recovery
- Rich-text editing (dedicated keyboard)
- Markdown shortcuts without requiring raw Markdown
- Headings, paragraphs, quotes and dividers
- Proper nested ordered and unordered lists
- Checklists and nested checklists
- Tables with intuitive cell navigation
- Code blocks and syntax highlighting
- Links, images and arbitrary attachments
- Find and replace within documents
- Reliable undo/redo
- Paste as plain text or Markdown
- Heading folding and collapsible sections
- Automatically generated document outline
- Footnotes
- Mathematical notation
- Reusable document templates (custom defined)
- Inline document references and embeds
- Focus mode and configurable reading width (just close sidebar)
- Split editing and multiple windows (for desktop)
- Source Markdown/editing mode


## Organization and retrieval
- Folders and nested folders
- Tags and nested tags
- Favorites, pinned notes and recent notes
- Archive and recoverable trash
- Full-text search
- Search by folder, tag, title and date
- Custom sorting and manual ordering
- Bulk move, tag, archive and export
- Smart folders and saved searches
- Note aliases (wtf is this?)
- Structured properties (date, number, text, reference, etc.)
- OCR indexing of images and PDFs (hmm how would we achieve this without a friggin model lmao, is this even useful?)
- Attachment browser
- Duplicate-note detection
- Optional table and gallery views over note collections (nope this is slop)
- Local knowledge graph

## Capture and portability
- System share-sheet capture
- Global quick-note shortcut
- Append content to an existing note
- Markdown, HTML and plain-text import
- Bulk Markdown export with attachments
- PDF export and printing
- Automatic local backup and version history
- Browser extension for article clipping
- Camera-based document scanning
- Web clips retaining their original source URL
- Inline drawing using Doodle
- Apple Notes, Evernote and Obsidian migration
- Audio recording and optional transcription integration


## Small UX details that matter
- New note: Cursor is immediately positioned for writing.
- Empty document: No mandatory title or configuration.
- Lists: Enter continues a list; an empty item exits it; Tab indents it.
- Renaming: All internal references remain valid.
- Search: Matching text is visible and selecting a result jumps to the occurrence.
- Navigation: Going back restores the previous scroll position and selection.
- Editor: Switching applications does not lose the cursor position.
- Clipboard: Markdown, formatted text and images behave predictably.
- Attachments: Drag and drop, preview, resize and open externally.
- Organization: A note can be created first and categorized later.


**Do not turn Notes into Notion**
There should be no mandatory database configuration, block handles beside every paragraph, plugin dependency for ordinary writing, or workspace onboarding flow.


# Tasks
- Tasks and subtasks
- Lightweight checklists
- Inbox
- Areas and projects
- Project sections and headings
- Task descriptions with rich text
- Tags and priorities
- Start or defer date
- Deadline
- Time-based reminders
- Recurring tasks
- Completed and canceled states
- Task duplication
- Attachments
- Estimated duration
- Task dependencies
- Waiting or blocked state
- Optional custom project statuses
- Project and task templates
- Project milestones
- Recurring projects
- Location-based reminders
- Sequential and parallel projects
- Optional effort estimation


Things makes an important distinction between when a task becomes actionable and when it must be completed. Todoist also distinguishes scheduling, deadlines and estimated duration. Haru should model these independently from the beginning.


## Recurrence

Fixed recurrence: Every Monday
Completion-based recurrence: Three months after last completion
Multiple weekdays: Every Monday, Wednesday and Friday
Monthly patterns: Last Friday of every month
Annual recurrence: Every December 25
End conditions: Repeat five times or until a particular date
Per-occurrence editing: Reschedule only this Monday's occurrence
Skip occurrence: Skip this week without changing the recurrence
Recurring subtasks: Reset a morning routine checklist
Repeating project: Create the same monthly maintenance project
Completion history: Retain previous occurrences and their completion dates


## Views
- Inbox
- Today
- Upcoming
- Anytime
- Someday
- Completed/history
- Project view
- Calendar agenda alongside tasks
- Search and filtering
- Saved custom views
- Kanban board
- Calendar day/week/month layout
- Drag tasks onto calendar
- Task duration and time blocking
- Project progress
- Weekly review
- Focus timer and work-session history
- Timeline and dependency visualization

## Fast capture


## Linear-inspired features

Speed, issue relationships, multi-selection and keyboard-first workflows


Borrow
- dependency tracking,
- project status,
- flexible filters,
- batch changes and command navigation.

Do not import
- organizational hierarchy
- team assignment requirements
- customer CRM
- sprint management
- mandatory workflows

## Small UX

Completing a task: Immediately records completion; Undo remains available.
Creating multiple tasks: Enter saves and begins the next task.
Pasting a multiline list: Offer to create separate tasks.
Postponing work: Change the planned date without changing the deadline.
Today view: Allow manual ordering regardless of priority.
Quick capture: No compulsory project, date or priority.
Project progress: Automatically derived from actual task completion.
Navigation: Full keyboard support with predictable selection.
Overdue work: Easy bulk rescheduling, without notification spam.
Completed tasks: Searchable and restorable.
Reminders: Actions for complete, snooze and reschedule.

# Doodle

## Canvas fundamentals

- Infinite canvas
- Smooth zooming and panning
- Pressure-sensitive drawing
- Pen, pencil, highlighter and eraser
- Shape tools
- Rich-text boxes
- Sticky notes
- Lines, arrows and connectors
- Images and attachments
- Multi-selection and lasso selection
- Move, resize and rotate
- Grouping and ungrouping
- Alignment and distribution
- Geometry and grid snapping
- Object locking
- Z-order manipulation
- Object duplication
- Reliable undo/redo
- Frames and named regions
- Layers with visibility controls
- Multiple pages
- Reusable object library
- Custom brushes
- Advanced vector path editing

## Diagramming (Perhaps enshitification partially)

- Connectors attached to shapes
- Connector labels
- Straight, curved and orthogonal connectors
- Search text across a canvas
- Zoom to selection and fit canvas
- Minimap and board overview
- Mind-map creation
- Automatic graph layout
- Flowchart shape library
- Swimlanes
- Tables and simple grids
- Nested frames
- Named viewport bookmarks
- Presentation mode
- Mermaid import



## Connected canvas (Perhaps unnecessary slop)

- Drag existing notes onto the canvas
- Drag tasks onto the canvas
- Create tasks from sticky notes
- Display a live preview of a note
- Reference an individual note section
- Complete tasks directly on the canvas
- Link to other canvases
- Embed Tracker charts
- Visualize project dependencies
- Convert spatially arranged notes into an outline


Obsidian Canvas already provides a useful precedent: cards can reference existing documents and specific portions of those documents rather than simply copying their contents.

## Portability
- Export entire board as SVG, PNG or PDF
- Export selected objects
- Copy selection as an image
- Editable native file format
- Documented structured export format
- Import SVG
- JSON Canvas import/export
- Excalidraw import/export
- Vector-preserving PDF export


## Small UX details that matter

- Drawing a shape: Immediately select it for further manipulation.
- Creating a connector: Keep it attached when the target moves.
- Adding text: Double-click empty space and begin typing.
- Duplicating objects: Option-drag on supported desktop platforms.
- Pasting an image: Place it near the cursor or viewport center.
- Zooming: Preserve the point beneath the cursor.
- Opening a board: Restore the previous viewport.
- Searching: Zoom directly to the matching object.
- Selecting objects: Show contextual tools instead of permanent property panels.
- Using a stylus: Support palm rejection and temporary tool switching.
- Exporting: Preview the actual region and background being exported.

# Journal

- Instant entry creation
- Multiple entries per day
- Multiple journals
- Rich-text and Markdown editing
- Correctly functioning nested lists
- Headings and checklists
- Editable entry date and time
- Photos and attachments
- Automatic saving
- Tags and favorites (perhaps favorites is slop? how many people actually use this lol)
- Entry templates
- User-defined prompts
- Audio and video attachments
- Handwriting and sketches
- Append to today's entry from share sheet
- Dictation
- Mood and activity logging

## Historical retrieval

- Chronological timeline
- Calendar view
- Navigate directly to any date
- Full-text search
- Search across multiple journals
- Filter by tags, dates and favorites
- On This Day
- Media gallery
- Map view
- Filter by mood, activities and location
- Weekly, monthly and annual review
- Entry and word-count statistics
- Optional journaling heatmap

## Optional contextual information

- Calendar: Appointments and events
- Tasks: Completed tasks and project progress
- Tracker: Habits, measurements and goals
- Photos: Images taken that day
- Location: Places visited, with explicit permission
- HealthKit / Health Connect: Selected activity and fitness information
- Doodle: Sketches and visual reflections
- Notes: Related thoughts and documents

All contextual information should be opt-in. External data should appear as suggestions or deliberately attached references, not silently accumulate into a surveillance log.

## Privacy and portability

- Biometric application lock
- Optional independent passcode
- Encrypted sensitive storage and sync
- Hide content in notifications
- Configurable visibility in suite-wide search
- Markdown and JSON export
- Complete media export
- PDF export
- Date-range export
- Apple Journal import
- Day One import
- Diarium import
- Print-friendly journals

## Small UX details

- Opening Journal: Resume today's entry or start writing immediately.
- Writing several times a day: Separate entries remain grouped under the same day.
- Missing a day: No guilt-inducing streak notifications.
- Backdating an entry: Simple, explicit date selection.
- Attaching photos: Original capture time is preserved.
- Browsing history: Fast navigation between dates.
- Searching: Show matching passages with their dates.
- Applying a template: Editable content, not a restrictive questionnaire.
- Recording thoughts: No mandatory mood, title, image or tags.
- Reviewing a day: Tasks and events are available without switching apps.


# Tracker

Tracker should not be limited to habits. It should allow users to track practically anything measurable.

## Types of trackers

Boolean: Read, exercise, clean the house
Quantity: Pages read, coffee, distance (24 pages)
Duration: Studying, coding, meditation (02:35:18)
Goal: Books, releases, savings (7 / 12)
Measurement: Weight, temperature, spending
Rating: Mood, energy, satisfaction (1~5)

## Features

- Custom measurement types and units
- Daily, weekly and monthly targets
- Flexible schedules
- Positive and negative habits
- Historical logging
- Edit or correct previous measurements
- Skip, rest and pause days
- Reminders
- Calendar heatmaps
- Completion rates and averages
- Streaks and personal records
- Line and bar charts
- CSV and JSON export
- Widgets and quick logging
- Timer-based logging
- HealthKit and Health Connect integration
- Automatically track completed Haru tasks
- Project-linked goals
- Moving averages
- Custom dashboards
- Correlation between trackers
- Derived metrics and formulas

## Distinction between Tasks and Tracker

A task is a commitment. A tracker measures occurrences, values or progress.

Completing a task can automatically create a tracker observation. It should never require the user to record the same event twice.


# What users actually complain about


| User pain point                                                        | Haru's response                                              |
| ---------------------------------------------------------------------- | ------------------------------------------------------------ |
| Obsidian feels like maintaining a system rather than writing notes.    | First-class functionality without mandatory plugins.         |
| Markdown syntax interferes with readability.                           | Rich editing with Markdown-compatible storage and shortcuts. |
| Searching existing notes is unreliable.                                | Fast, deterministic local indexing.                          |
| Note formatting breaks during Korean input.                            | Proper IME and Unicode testing.                              |
| Things is restricted to Apple platforms.                               | Cross-platform data and applications.                        |
| Task applications conflate deadlines and planned dates.                | Separate scheduling semantics.                               |
| Useful filters and calendar features require subscriptions.            | Include them in the purchased software.                      |
| Journal entries are difficult to migrate.                              | Complete, tested exports and imports.                        |
| Journaling applications prioritize engagement over writing.            | Optional prompts and reminders, no engagement pressure.      |
| Users must maintain separate copies of information in different tools. | Shared references and live projections.                      |
| Data is inaccessible when a service shuts down.                        | Independent storage, recovery and documented formats.        |

# Thoughts on telemetry and is it actually helping people? -> no lmao


# **Haru — A suite of sync apps made simple**

The opportunity is not simply to build open-source or local-first alternatives to existing productivity apps. It is to build **consumer-grade productivity software without the economic incentives that make existing products progressively worse.**

Haru should combine the polish of Apple's native applications, the functional depth of dedicated productivity tools, and the interoperability of systems like Org-mode—without requiring users to become system administrators.

## **1. Product constitution**

These should be enduring product and business constraints, not merely launch positioning.

| Principle               | Practical commitment                                                                            |
| ----------------------- | ----------------------------------------------------------------------------------------------- |
| Focused software        | Every application serves a distinct, well-defined purpose.                                      |
| Functional completeness | Simplicity must not come at the expense of useful functionality.                                |
| Software ownership      | Customers purchase software rather than rent access to their data.                              |
| Data sovereignty        | Users control where their data resides, how it synchronizes and how it is backed up.            |
| Local-first             | Core functionality works without connectivity or a Haru-operated server.                        |
| Interoperability        | Applications communicate through stable references, documented interfaces and portable formats. |
| Native experience       | Optimize for the conventions, capabilities and ergonomics of each platform.                     |
| AI neutrality           | Support external agents and models without imposing a particular AI provider or interface.      |
| Privacy                 | No advertising, data monetization or mandatory behavioral tracking.                             |
| Independence            | Sustainable revenue without VC-driven growth obligations.                                       |
| Longevity               | Users retain access to their purchased functionality even if Haru ceases operating.             |

**Simplicity should be a property of the user experience, not a limitation of the underlying software.**

Things is a good example of this distinction. It handles relatively sophisticated task organization while still presenting an approachable interface. Haru should pursue that balance across the entire suite.

## **2. Product lineup**

**Notes** · Knowledge

Capture, write, organize and connect information.

**Tasks** · Execution

Manage commitments, projects and actionable work.

**Doodle** · Visual thinking

Sketch, diagram, brainstorm and spatially organize information.

**Journal** · Reflection

Record experiences, thoughts and personal history.

**Tracker** · Measurement

Track habits, goals, quantities and progress.

Calendar should initially be an integration layer, not another competing calendar application. Focus sessions and time tracking can initially live within Tasks and Tracker.

Each application must be valuable independently. Purchasing Notes must not require purchasing Tasks, and installing the entire suite must not result in five copies of the same workspace-management interface.

# **3. Competitive feature specification**

I would classify functionality into three categories:

- **P0 — Essential:** Required for the application to replace its native or mainstream competitors for everyday use.
- **P1 — Differentiating:** Valuable functionality that attracts users of dedicated productivity applications.
- **P2 — Advanced:** Worth implementing, but should remain unobtrusive and not delay the core product.

These priorities are product recommendations, not statistically validated demand rankings. The objective is to cover real workflows rather than reproduce every competitor's feature inventory.

## **3.1. Notes**

**Product objective:** The accessibility of Apple Notes, the writing experience of Bear and UpNote, and the knowledge-management capabilities of Obsidian.

### **Competitive references**

| Competitor                                                       | What Haru should learn from it                                      |
| ---------------------------------------------------------------- | ------------------------------------------------------------------- |
| [Apple Notes](https://www.apple.com/ios/?utm_source=chatgpt.com) | Instant capture, native integration, scanning, handwriting          |
| [Bear](https://bear.app/?utm_source=chatgpt.com)                 | Typography, Markdown editing, nested tags, unobtrusive organization |
| [Obsidian](https://obsidian.md/?utm_source=chatgpt.com)          | Backlinks, portable knowledge, structured properties                |
| [UpNote](https://getupnote.com/?utm_source=chatgpt.com)          | Focus mode, collapsible content, notebook organization              |
| [Joplin](https://joplinapp.org/?utm_source=chatgpt.com)          | Offline operation, web clipping, alternative sync providers         |
| Notion                                                           | Structured collections, reusable content and templates              |
| Craft                                                            | Document composition, navigation and presentation                   |

Apple Notes already supports tags, smart folders, and Markdown import/export on supported versions. The opportunity is to improve how deeply these capabilities are integrated, rather than simply checking off their existence.&#x20;

[image](https://www.google.com/s2/favicons?domain=https://support.apple.com\&sz=32)

Apple Support (AE)+1



### **Writing and editing**

| Feature                                           | Priority |
| ------------------------------------------------- | -------- |
| Instant opening and editing                       | P0       |
| Automatic saving and crash recovery               | P0       |
| Rich-text editing                                 | P0       |
| Markdown shortcuts without requiring raw Markdown | P0       |
| Headings, paragraphs, quotes and dividers         | P0       |
| Proper nested ordered and unordered lists         | P0       |
| Checklists and nested checklists                  | P0       |
| Tables with intuitive cell navigation             | P0       |
| Code blocks and syntax highlighting               | P0       |
| Links, images and arbitrary attachments           | P0       |
| Find and replace within documents                 | P0       |
| Reliable undo/redo                                | P0       |
| Paste as plain text or Markdown                   | P0       |
| Heading folding and collapsible sections          | P1       |
| Automatically generated document outline          | P1       |
| Footnotes                                         | P1       |
| Mathematical notation                             | P1       |
| Reusable document templates                       | P1       |
| Inline document references and embeds             | P1       |
| Focus mode and configurable reading width         | P1       |
| Split editing and multiple windows                | P1       |
| Source Markdown editing mode                      | P2       |

Bear and UpNote demonstrate that folding, section navigation, attachment handling and focused writing can coexist with a relatively simple interface.&#x20;

[image](https://www.google.com/s2/favicons?domain=https://bear.app\&sz=32)

Markdown Notes+3



### **Organization and retrieval**

| Feature                                                     | Priority |
| ----------------------------------------------------------- | -------- |
| Folders and nested folders                                  | P0       |
| Tags and nested tags                                        | P0       |
| Favorites, pinned notes and recent notes                    | P0       |
| Archive and recoverable trash                               | P0       |
| Full-text search                                            | P0       |
| Search by folder, tag, title and date                       | P0       |
| Custom sorting and manual ordering                          | P0       |
| Bulk move, tag, archive and export                          | P0       |
| Smart folders and saved searches                            | P1       |
| Note aliases                                                | P1       |
| Structured properties (date, number, text, reference, etc.) | P1       |
| OCR indexing of images and PDFs                             | P1       |
| Attachment browser                                          | P1       |
| Duplicate-note detection                                    | P2       |
| Optional table and gallery views over note collections      | P2       |
| Local knowledge graph                                       | P2       |

Bear's hierarchical tagging, Obsidian's typed metadata, and Joplin's offline search are especially useful reference implementations.&#x20;

[image](https://www.google.com/s2/favicons?domain=https://bear.app\&sz=32)

Bear Markdown Notes+2



### **Linking and knowledge management**

| Feature                                                | Priority |
| ------------------------------------------------------ | -------- |
| Link to another note with autocomplete                 | P0       |
| Permanent links unaffected by renaming or moving notes | P0       |
| Backlinks                                              | P1       |
| Links to individual headings or paragraphs             | P1       |
| Create a note directly from an unresolved link         | P1       |
| Preview linked content without navigating              | P1       |
| Extract selected content into a new note               | P1       |
| Merge and split documents                              | P1       |
| Automatically discover unlinked mentions               | P2       |
| Reference live content from another document           | P2       |

UpNote already demonstrates convenient wiki-style linking and links to specific sections. Obsidian adds relationship discovery through linked and unlinked mentions.&#x20;

[image](https://www.google.com/s2/favicons?domain=https://help.getupnote.com\&sz=32)

UpNote Help+1



### **Capture and portability**

| Feature                                                | Priority |
| ------------------------------------------------------ | -------- |
| System share-sheet capture                             | P0       |
| Global quick-note shortcut                             | P0       |
| Append content to an existing note                     | P0       |
| Markdown, HTML and plain-text import                   | P0       |
| Bulk Markdown export with attachments                  | P0       |
| PDF export and printing                                | P0       |
| Automatic local backup and version history             | P0       |
| Browser extension for article clipping                 | P1       |
| Camera-based document scanning                         | P1       |
| Web clips retaining their original source URL          | P1       |
| Inline drawing using Doodle                            | P1       |
| Apple Notes, Evernote and Obsidian migration           | P1       |
| Audio recording and optional transcription integration | P2       |

### **Small UX details that matter**

| Interaction    | Expected behavior                                                        |
| -------------- | ------------------------------------------------------------------------ |
| New note: Cursor is immediately positioned for writing.                            |
| Empty document: No mandatory title or configuration.                                     |
| Lists: Enter continues a list; an empty item exits it; Tab indents it.          |
| Renaming: All internal references remain valid.                                    |
| Search: Matching text is visible and selecting a result jumps to the occurrence. |
| Navigation: Going back restores the previous scroll position and selection.          |
| Editor: Switching applications does not lose the cursor position.                |
| Clipboard: Markdown, formatted text and images behave predictably.                  |
| Attachments: Drag and drop, preview, resize and open externally.                      |
| Organization: A note can be created first and categorized later.                       |

Do not turn Notes into Notion. There should be no mandatory database configuration, block handles beside every paragraph, plugin dependency for ordinary writing, or workspace onboarding flow.

## **3.2. Tasks**

**Product objective:** The experience of Things, the scheduling power of Todoist and TickTick, and the personal project-management capabilities of Linear.

### **Competitive references**

| Competitor                                                        | What Haru should learn from it                             |
| ----------------------------------------------------------------- | ---------------------------------------------------------- |
| Apple Reminders                                                   | System integration, quick capture, location reminders      |
| [Things](https://culturedcode.com/things/?utm_source=chatgpt.com) | Task lifecycle, low-friction organization, daily planning  |
| [Todoist](https://todoist.com/?utm_source=chatgpt.com)            | Natural-language entry, recurrence, filters and priorities |
| TickTick                                                          | Calendar planning, time blocking and focus sessions        |
| [Linear](https://linear.app/?utm_source=chatgpt.com)              | Task relationships, project progress, keyboard navigation  |
| OmniFocus                                                         | Deferred work, sequential projects and review workflows    |

### **Task model**

| Feature                          | Priority |
| -------------------------------- | -------- |
| Tasks and subtasks               | P0       |
| Lightweight checklists           | P0       |
| Inbox                            | P0       |
| Areas and projects               | P0       |
| Project sections and headings    | P0       |
| Task descriptions with rich text | P0       |
| Tags and priorities              | P0       |
| Start or defer date              | P0       |
| Deadline                         | P0       |
| Time-based reminders             | P0       |
| Recurring tasks                  | P0       |
| Completed and canceled states    | P0       |
| Task duplication                 | P0       |
| Attachments                      | P1       |
| Estimated duration               | P1       |
| Task dependencies                | P1       |
| Waiting or blocked state         | P1       |
| Optional custom project statuses | P1       |
| Project and task templates       | P1       |
| Project milestones               | P1       |
| Recurring projects               | P1       |
| Location-based reminders         | P1       |
| Sequential and parallel projects | P2       |
| Optional effort estimation       | P2       |

Things makes an important distinction between when a task becomes actionable and when it must be completed. Todoist also distinguishes scheduling, deadlines and estimated duration. Haru should model these independently from the beginning.&#x20;

[image](https://www.google.com/s2/favicons?domain=https://culturedcode.com\&sz=32)

Things Support+1



For example:

**Submit app for review**

Start

January 4

Deadline

January 10

Estimated effort

2 hours

Reminder

January 4, 9:00 AM

Time block

January 6, 2–4 PM

Depends on

Complete release testing

A deadline is not an appointment. A reminder is not a deadline. A scheduled work session is not task completion.

Conflating them leads to unnecessary rescheduling and inaccurate overdue lists.

### **Recurrence**

This deserves particular attention because poorly implemented recurrence makes task applications frustrating.

| Feature                     | Example                                                |
| --------------------------- | ------------------------------------------------------ |
| Fixed recurrence: Every Monday
| Completion-based recurrence: Three months after last completion
| Multiple weekdays: Every Monday, Wednesday and Friday
| Monthly patterns: Last Friday of every month
| Annual recurrence: Every December 25
| End conditions: Repeat five times or until a particular date
| Per-occurrence editing: Reschedule only this Monday's occurrence
| Skip occurrence: Skip this week without changing the recurrence
| Recurring subtasks: Reset a morning routine checklist
| Repeating project: Create the same monthly maintenance project
| Completion history: Retain previous occurrences and their completion dates

Things supports recurring projects and completion-relative recurrence; Todoist provides flexible recurrence parsing and visibility of future occurrences.&#x20;

[image](https://www.google.com/s2/favicons?domain=https://culturedcode.com\&sz=32)

Things Support+1



### **Views and planning**

| Feature                               | Priority |
| ------------------------------------- | -------- |
| Inbox                                 | P0       |
| Today                                 | P0       |
| Upcoming                              | P0       |
| Anytime                               | P0       |
| Someday                               | P0       |
| Completed/history                     | P0       |
| Project view                          | P0       |
| Calendar agenda alongside tasks       | P0       |
| Search and filtering                  | P0       |
| Saved custom views                    | P1       |
| Kanban board                          | P1       |
| Calendar day/week/month layout        | P1       |
| Drag tasks onto calendar              | P1       |
| Task duration and time blocking       | P1       |
| Project progress                      | P1       |
| Weekly review                         | P1       |
| Focus timer and work-session history  | P1       |
| Timeline and dependency visualization | P2       |

Todoist's pricing documentation identifies calendar views, durations, time blocking and deadlines as paid-plan capabilities. These are precisely the kinds of useful individual features Haru should include in the purchased application rather than charge an ongoing fee for.&#x20;

[image](https://www.google.com/s2/favicons?domain=https://www.todoist.com\&sz=32)

todoist.com



### **Fast capture**

Tasks should support natural-language entry without AI or network access.

Submit application next Friday at 9am #Haru !high

&#x20;Next Friday

&#x20;9:00 AM

&#x20;Haru

&#x20;High

Parsed attributes are editable before creating the task.

Support English and Korean natural-language dates, keyboard shortcuts, system share sheets, widgets and platform-native voice capture. The underlying parser should be deterministic, with a conventional date picker always available.

### **Linear-inspired features for individuals**

Linear's speed, issue relationships, multi-selection and keyboard-first workflows are useful even without teams.&#x20;

[image](https://www.google.com/s2/favicons?domain=https://linear.app\&sz=32)

Linear Docs+2



Borrow dependency tracking, project status, flexible filters, batch changes and command navigation. Do not import organizational hierarchy, team assignment requirements, customer CRM, sprint management or mandatory workflows.

A user buying groceries should never see a project-management interface designed for a 500-person engineering organization.

### **Small UX details that matter**

| Interaction              | Expected behavior                                       |
| ------------------------ | ------------------------------------------------------- |
| Completing a task : Immediately records completion; Undo remains available.
| Creating multiple tasks : Enter saves and begins the next task.
| Pasting a multiline list : Offer to create separate tasks.
| Postponing work : Change the planned date without changing the deadline.
| Today view : Allow manual ordering regardless of priority.
| Quick capture : No compulsory project, date or priority.
| Project progress : Automatically derived from actual task completion.
| Navigation : Full keyboard support with predictable selection.
| Overdue work : Easy bulk rescheduling, without notification spam.
| Completed tasks : Searchable and restorable.
| Reminders : Actions for complete, snooze and reschedule.

Apple Reminders already supports custom Smart Lists, subtasks, sections, attachments, location-based reminders and Calendar integration. Haru's advantage needs to be a better task lifecycle and more coherent planning experience, not merely the presence of those features.&#x20;

[image](https://www.google.com/s2/favicons?domain=https://support.apple.com\&sz=32)

Apple Support+2



## **3.3. Doodle**

**Product objective:** The immediacy of Freeform, the interaction quality of tldraw, the diagramming capabilities of Miro, and the connected knowledge of Obsidian Canvas.

### **Competitive references**

| Competitor                                                                        | What Haru should learn from it                             |
| --------------------------------------------------------------------------------- | ---------------------------------------------------------- |
| Apple Freeform                                                                    | Native drawing, media integration, touch interaction       |
| [tldraw](https://tldraw.dev/?utm_source=chatgpt.com)                              | Canvas ergonomics, responsive manipulation, shape bindings |
| [Miro](https://miro.com/?utm_source=chatgpt.com)                                  | Structured diagrams, frames, layers and navigation         |
| [Excalidraw](https://excalidraw.com/?utm_source=chatgpt.com)                      | Fast, approachable diagramming                             |
| [Obsidian Canvas](https://obsidian.md/help/plugins/canvas?utm_source=chatgpt.com) | Spatial organization of existing knowledge                 |
| Concepts                                                                          | Precision drawing, infinite canvas and stylus experience   |
| FigJam                                                                            | Lightweight brainstorming interactions                     |

### **Canvas fundamentals**

| Feature                             | Priority |
| ----------------------------------- | -------- |
| Infinite canvas                     | P0       |
| Smooth zooming and panning          | P0       |
| Pressure-sensitive drawing          | P0       |
| Pen, pencil, highlighter and eraser | P0       |
| Shape tools                         | P0       |
| Rich-text boxes                     | P0       |
| Sticky notes                        | P0       |
| Lines, arrows and connectors        | P0       |
| Images and attachments              | P0       |
| Multi-selection and lasso selection | P0       |
| Move, resize and rotate             | P0       |
| Grouping and ungrouping             | P0       |
| Alignment and distribution          | P0       |
| Geometry and grid snapping          | P0       |
| Object locking                      | P0       |
| Z-order manipulation                | P0       |
| Object duplication                  | P0       |
| Reliable undo/redo                  | P0       |
| Frames and named regions            | P1       |
| Layers with visibility controls     | P1       |
| Multiple pages                      | P1       |
| Reusable object library             | P1       |
| Custom brushes                      | P2       |
| Advanced vector path editing        | P2       |

### **Diagramming and spatial organization**

| Feature                                    | Priority |
| ------------------------------------------ | -------- |
| Connectors attached to shapes              | P0       |
| Connector labels                           | P0       |
| Straight, curved and orthogonal connectors | P0       |
| Search text across a canvas                | P0       |
| Zoom to selection and fit canvas           | P0       |
| Minimap and board overview                 | P1       |
| Mind-map creation                          | P1       |
| Automatic graph layout                     | P1       |
| Flowchart shape library                    | P1       |
| Swimlanes                                  | P1       |
| Tables and simple grids                    | P1       |
| Nested frames                              | P1       |
| Named viewport bookmarks                   | P1       |
| Presentation mode                          | P1       |
| Mermaid import                             | P2       |

Freeform already supports connectors and named scenes. Miro adds a more structured approach to frames and layers, while tldraw demonstrates the importance of sophisticated snapping and object manipulation.&#x20;

[image](https://www.google.com/s2/favicons?domain=https://support.apple.com\&sz=32)

Apple Support+4



### **Connected canvas**

This should be Doodle's principal differentiator within Haru.

| Feature                                          | Priority |
| ------------------------------------------------ | -------- |
| Drag existing notes onto the canvas              | P1       |
| Drag tasks onto the canvas                       | P1       |
| Create tasks from sticky notes                   | P1       |
| Display a live preview of a note                 | P1       |
| Reference an individual note section             | P1       |
| Complete tasks directly on the canvas            | P1       |
| Link to other canvases                           | P1       |
| Embed Tracker charts                             | P2       |
| Visualize project dependencies                   | P2       |
| Convert spatially arranged notes into an outline | P2       |

Obsidian Canvas already provides a useful precedent: cards can reference existing documents and specific portions of those documents rather than simply copying their contents.&#x20;

[image](https://www.google.com/s2/favicons?domain=https://obsidian.md\&sz=32)

Obsidian Help



### **Portability**

| Feature                                | Priority |
| -------------------------------------- | -------- |
| Export entire board as SVG, PNG or PDF | P0       |
| Export selected objects                | P0       |
| Copy selection as an image             | P0       |
| Editable native file format            | P0       |
| Documented structured export format    | P0       |
| Import SVG                             | P1       |
| JSON Canvas import/export              | P1       |
| Excalidraw import/export               | P1       |
| Vector-preserving PDF export           | P1       |

JSON Canvas can serve as an interoperability format, although Doodle would need its own richer representation for precise graphics, handwriting and advanced shape properties.

### **Small UX details that matter**

| Interaction          | Expected behavior                                           |
| -------------------- | ----------------------------------------------------------- |
| Drawing a shape : Immediately select it for further manipulation.
| Creating a connector : Keep it attached when the target moves.
| Adding text : Double-click empty space and begin typing.
| Duplicating objects : Option-drag on supported desktop platforms.
| Pasting an image : Place it near the cursor or viewport center.
| Zooming : Preserve the point beneath the cursor.
| Opening a board : Restore the previous viewport.
| Searching : Zoom directly to the matching object.
| Selecting objects : Show contextual tools instead of permanent property panels.
| Using a stylus : Support palm rejection and temporary tool switching.
| Exporting : Preview the actual region and background being exported.

Doodle should remain a visual-thinking application, not become a general-purpose Figma competitor. Its existing native graphics engine can be an advantage in responsiveness, rendering quality and precise interaction.

## **3.4. Journal**

**Product objective:** The immediacy of Apple Journal, the memory-retrieval capabilities of Day One, and the independence of Diarium.

### **Competitive references**

| Competitor                                                | What Haru should learn from it                             |
| --------------------------------------------------------- | ---------------------------------------------------------- |
| Apple Journal                                             | Uncomplicated entry creation and native integration        |
| [Day One](https://dayoneapp.com/?utm_source=chatgpt.com)  | Memory retrieval, metadata, templates and historical views |
| [Diarium](https://diariumapp.com/?utm_source=chatgpt.com) | User-controlled sync, cross-platform access, ownership     |
| Daylio                                                    | Extremely fast mood and activity logging                   |
| Journey                                                   | Multimedia entries and historical organization             |
| Diarly                                                    | Focused writing and daily navigation                       |
| Penzu                                                     | Privacy-oriented journaling                                |

**Diarium is particularly relevant to Haru's entire business model.** It offers cross-platform journaling, optional synchronization through the user's own storage provider, and a one-time purchase per platform. It demonstrates that this approach is already commercially viable as a product model, although it does not establish how profitable Haru would be.&#x20;

[image](https://www.google.com/s2/favicons?domain=https://diariumapp.com\&sz=32)

Windows, Android, iOS, Mac & Linux



### **Writing and capture**

Journal should reuse the same high-quality text editor as Notes.

| Feature                                  | Priority |
| ---------------------------------------- | -------- |
| Instant entry creation                   | P0       |
| Multiple entries per day                 | P0       |
| Multiple journals                        | P0       |
| Rich-text and Markdown editing           | P0       |
| Correctly functioning nested lists       | P0       |
| Headings and checklists                  | P0       |
| Editable entry date and time             | P0       |
| Photos and attachments                   | P0       |
| Automatic saving                         | P0       |
| Tags and favorites                       | P0       |
| Entry templates                          | P1       |
| User-defined prompts                     | P1       |
| Audio and video attachments              | P1       |
| Handwriting and sketches                 | P1       |
| Append to today's entry from share sheet | P1       |
| Dictation                                | P1       |
| Mood and activity logging                | P1       |

### **Historical retrieval**

| Feature                                 | Priority |
| --------------------------------------- | -------- |
| Chronological timeline                  | P0       |
| Calendar view                           | P0       |
| Navigate directly to any date           | P0       |
| Full-text search                        | P0       |
| Search across multiple journals         | P0       |
| Filter by tags, dates and favorites     | P0       |
| On This Day                             | P1       |
| Media gallery                           | P1       |
| Map view                                | P1       |
| Filter by mood, activities and location | P1       |
| Weekly, monthly and annual review       | P1       |
| Entry and word-count statistics         | P1       |
| Optional journaling heatmap             | P1       |

Day One's historical retrieval features are especially valuable: entries can be rediscovered through their date, location, activities, tags and other metadata.&#x20;

[image](https://www.google.com/s2/favicons?domain=https://dayoneapp.com\&sz=32)

Day One | Your Journal for Life+1



### **Optional contextual information**

The application should help users remember their day without requiring them to manually reconstruct everything.

| Integration                | Information available                     |
| -------------------------- | ----------------------------------------- |
| Calendar: Appointments and events
| Tasks: Completed tasks and project progress
| Tracker: Habits, measurements and goals
| Photos: Images taken that day
| Location: Places visited, with explicit permission
| HealthKit / Health Connect: Selected activity and fitness information
| Doodle: Sketches and visual reflections
| Notes: Related thoughts and documents

All contextual information should be opt-in. External data should appear as suggestions or deliberately attached references, not silently accumulate into a surveillance log.

### **Privacy and portability**

| Feature                                      | Priority |
| -------------------------------------------- | -------- |
| Biometric application lock                   | P0       |
| Optional independent passcode                | P0       |
| Encrypted sensitive storage and sync         | P0       |
| Hide content in notifications                | P0       |
| Configurable visibility in suite-wide search | P0       |
| Markdown and JSON export                     | P0       |
| Complete media export                        | P0       |
| PDF export                                   | P0       |
| Date-range export                            | P1       |
| Apple Journal import                         | P1       |
| Day One import                               | P1       |
| Diarium import                               | P1       |
| Print-friendly journals                      | P2       |

Day One already offers templates, multiple journals and various export formats, with several multimedia and synchronization capabilities in its subscription tiers. These are useful product features, independent of whether the user needs a hosted service.&#x20;

[image](https://www.google.com/s2/favicons?domain=https://dayoneapp.com\&sz=32)

Day One | Your Journal for Life



### **Small UX details that matter**

| Interaction                 | Expected behavior                                      |
| --------------------------- | ------------------------------------------------------ |
| Opening Journal : Resume today's entry or start writing immediately.
| Writing several times a day : Separate entries remain grouped under the same day.
| Missing a day : No guilt-inducing streak notifications.
| Backdating an entry : Simple, explicit date selection.
| Attaching photos : Original capture time is preserved.
| Browsing history : Fast navigation between dates.
| Searching : Show matching passages with their dates.
| Applying a template : Editable content, not a restrictive questionnaire.
| Recording thoughts : No mandatory mood, title, image or tags.
| Reviewing a day: Tasks and events are available without switching apps.

Journal should feel like a private place to think, not a wellness engagement platform.

## **3.5. Tracker**

**Product objective:** The simplicity of Streaks, the flexible habit tracking of Loop, and the general-purpose measurement capabilities of Track & Graph.

Tracker should not be limited to habits. It should allow users to track practically anything measurable.

### **Types of trackers**

**Boolean**

Read, exercise, clean the house

**Quantity**

Pages read, coffee, distance

# **24 pages**

**Duration**

Studying, coding, meditation

# **02:35:18**

**Goal**

Books, releases, savings

# **7 / 12**

**Measurement**

Weight, temperature, spending

**Rating**

Mood, energy, satisfaction

1

2

3

4

5

### **Features**

| Feature                                  | Priority |
| ---------------------------------------- | -------- |
| Custom measurement types and units       | P0       |
| Daily, weekly and monthly targets        | P0       |
| Flexible schedules                       | P0       |
| Positive and negative habits             | P0       |
| Historical logging                       | P0       |
| Edit or correct previous measurements    | P0       |
| Skip, rest and pause days                | P0       |
| Reminders                                | P0       |
| Calendar heatmaps                        | P0       |
| Completion rates and averages            | P0       |
| Streaks and personal records             | P0       |
| Line and bar charts                      | P0       |
| CSV and JSON export                      | P0       |
| Widgets and quick logging                | P1       |
| Timer-based logging                      | P1       |
| HealthKit and Health Connect integration | P1       |
| Automatically track completed Haru tasks | P1       |
| Project-linked goals                     | P1       |
| Moving averages                          | P1       |
| Custom dashboards                        | P1       |
| Correlation between trackers             | P2       |
| Derived metrics and formulas             | P2       |

Loop demonstrates flexible schedules, historical statistics and portable exports without advertising or mandatory accounts. Streaks demonstrates strong platform integration, while Track & Graph illustrates the value of supporting arbitrary measurements rather than only binary habits.&#x20;

[image](https://www.google.com/s2/favicons?domain=https://play.google.com\&sz=32)

Apps on Google Play+2



### **Distinction between Tasks and Tracker**

| Tasks                           | Tracker                             |
| ------------------------------- | ----------------------------------- |
| Finish reading this book        | Read 20 pages every day             |
| Release an application          | Release five applications this year |
| Go to the gym tomorrow          | Exercise three times a week         |
| Complete project implementation | Track hours invested in the project |
| Clean the apartment             | Measure cleaning frequency          |

A task is a commitment. A tracker measures occurrences, values or progress.

Completing a task can automatically create a tracker observation. It should never require the user to record the same event twice.

# **4. What users actually complain about**

The recurring themes are more useful than individual feature requests.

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

These concerns appear in community discussions comparing Bear with Obsidian, Things with Todoist, and Apple Journal with Day One. Korean input and search reliability are also specifically mentioned in Apple Notes discussions. These are qualitative signals, not representative surveys.&#x20;

[image](https://www.google.com/s2/favicons?domain=https://www.reddit.com\&sz=32)

Reddit+4



The real product opportunity is the combination of:

- Excellent default UX.
- Enough depth to avoid outgrowing the application.
- Reliability during everyday use.
- Freedom from mandatory subscriptions.
- Freedom from ecosystem lock-in.

No single one of these is particularly novel. Delivering all five consistently across a connected suite is considerably more interesting.

# **5. Suite-wide interoperability**

This is where Haru becomes more than a collection of competing applications.

The applications should share an entity model and interoperability protocol while retaining their own domain-specific behavior.

Notes

Tasks

Doodle

Journal

Tracker

**Haru Core**

Identity · References · Search · Transactions · Events

**Local storage**

Entities, history, attachments

**Haru Sync**

Devices, replication, recovery

Calendar APIs

CLI / SDK / MCP

Backup / Export

Logical architecture. Haru Core does not need to be a continuously running daemon on every platform.

## **Shared entity model**

| Entity                      | Primary owning application |
| --------------------------- | -------------------------- |
| Note                        | Notes                      |
| Document section            | Notes                      |
| Task                        | Tasks                      |
| Project                     | Tasks                      |
| Canvas                      | Doodle                     |
| Canvas object               | Doodle                     |
| Journal entry               | Journal                    |
| Tracker                     | Tracker                    |
| Observation                 | Tracker                    |
| Work session                | Tasks                      |
| Attachment                  | Core                       |
| Tag                         | Core                       |
| Reference                   | Core                       |
| External calendar reference | Core                       |

A common entity envelope might look like this:

```rust
struct EntityMeta {
    id: EntityId,
    collection_id: CollectionId,
    created_at: Timestamp,
    updated_at: Timestamp,
    schema_version: u32,
}

struct EntityRef {
    collection_id: CollectionId,
    entity_id: EntityId,
    anchor: Option<AnchorId>,
}
```

Each application retains strongly typed domain entities rather than forcing all data into an untyped generic block system.

## **Reference semantics**

Haru needs to distinguish four operations.

| Operation | Semantics                                                             |
| --------- | --------------------------------------------------------------------- |
| Link      | Navigate to the original entity.                                      |
| Embed     | Display a live projection of the original entity.                     |
| Snapshot  | Preserve a representation at a specific point in time.                |
| Convert   | Create a different entity, preserving its relationship to the source. |

For example, a task embedded within a note is still a task. Checking it off inside Notes updates the original task, not a duplicated checkbox.

A task included in last year's journal review, however, might deliberately be a historical snapshot.

### **Stable deep links**

Illustrative URI scheme:

```plaintext
haru://note/01JX...
haru://note/01JX...#section-01JY...
haru://task/01JZ...
haru://project/01KA...
haru://canvas/01KB...#object-01KC...
haru://journal/01KD...
```

The actual reference must retain sufficient collection identity to resolve it unambiguously. Titles, filenames and paths must not determine identity.

If an entity is moved, renamed or archived, references continue to work. If it is deleted or inaccessible, the application shows a meaningful unresolved reference instead of silently losing it.

## **Cross-application workflows**

| From     | To       | Action                                            |
| -------- | -------- | ------------------------------------------------- |
| Notes    | Tasks    | Turn selected text into a task.                   |
| Notes    | Doodle   | Turn an outline into a mind map.                  |
| Notes    | Journal  | Reference research in a reflection.               |
| Tasks    | Notes    | Open the associated project specification.        |
| Tasks    | Calendar | Allocate a work session.                          |
| Tasks    | Tracker  | Record completion or time expenditure.            |
| Doodle   | Notes    | Convert a sticky note into a document.            |
| Doodle   | Tasks    | Convert a diagram object into an actionable task. |
| Journal  | Tasks    | Create a commitment from a reflection.            |
| Journal  | Tracker  | Log a measurement.                                |
| Tracker  | Journal  | Include a weekly progress summary.                |
| Calendar | Journal  | Reference the events of a particular day.         |

### **Example: a complete workflow**

Journal

**I want to release Haru Notes in January.**

Select the sentence and create a project.

Tasks

**Haru Notes Release**

A project is created with a reference to the original journal entry.

Notes

**Release specification**

Write requirements and turn relevant sections into tasks.

Doodle

**Application architecture**

Reference the specification and arrange implementation tasks spatially.

Calendar

**Implementation · 14:00–17:00**

Schedule work in the user's existing calendar.

Tracker

**3 hours recorded**

Update actual effort and project progress.

Journal

**Evening reflection**

Review the day's completed work and reflect on it.

This preserves the continuity of Org-mode without requiring users to interact with one enormous application or learn an underlying document language.

# **6. Calendar integration**

Do not attempt to replace Google Calendar, Apple Calendar or Outlook.

Haru should own **work planning**, while the existing calendar provider owns **calendar events**.

| Capability               | Responsibility           |
| ------------------------ | ------------------------ |
| Task start date          | Haru                     |
| Task deadline            | Haru                     |
| Task duration estimate   | Haru                     |
| Scheduled work block     | Haru, linked to calendar |
| Meeting invitation       | Calendar provider        |
| Attendee management      | Calendar provider        |
| Shared calendars         | Calendar provider        |
| Calendar synchronization | Calendar provider        |
| Actual work duration     | Haru                     |
| Historical reflection    | Haru                     |

### **Platform adapters**

| Platform/provider     | Integration         |
| --------------------- | ------------------- |
| Apple Calendar        | EventKit            |
| Android Calendar      | Calendar Provider   |
| Google Calendar       | Google Calendar API |
| Outlook               | Microsoft Graph     |
| Self-hosted calendars | CalDAV              |
| Portable exchange     | ICS                 |

Apple's EventKit offers write-only calendar access and full access. Reading events requires full permission, so Haru should request it only when agenda integration is enabled. Google Calendar supports incremental synchronization for efficient change retrieval.&#x20;

[image](https://www.google.com/s2/favicons?domain=https://developer.apple.com\&sz=32)

Apple Developer Documentation+1



When a user moves a calendar block, the linked Haru scheduling information can update. Completing the task should not automatically delete its historical calendar block.

Also, do not synchronize the same Google Calendar twice through both EventKit and a direct Google adapter.

# **7. Synchronization as a product feature**

The user should never have to understand CRDTs, NAT traversal, relays, replication logs or conflict reconciliation.

## **User-facing experience**

## **Sync**

Up to date

Illustrative settings interface

**MacBook**

This device

**iPhone**

Last synchronized just now

**iPad**

Last synchronized yesterday

Offline

**iCloud**

Optional synchronization storage

Add a device

## **Synchronization capabilities**

| Feature                                         | Priority |
| ----------------------------------------------- | -------- |
| Fully offline editing                           | P0       |
| Automatic synchronization                       | P0       |
| User-selected sync storage                      | P0       |
| Secure device enrollment                        | P0       |
| Encrypted transmission                          | P0       |
| Deterministic conflict reconciliation           | P0       |
| Deletion propagation                            | P0       |
| Interruption-safe uploads/downloads             | P0       |
| Device removal and revocation                   | P0       |
| Clear synchronization status                    | P0       |
| Complete recovery onto a new device             | P0       |
| Local backup and restore                        | P0       |
| Automatic local device discovery                | P1       |
| Direct peer-to-peer synchronization             | P1       |
| QR-based pairing                                | P1       |
| Selective attachment synchronization            | P1       |
| User-hosted synchronization node                | P1       |
| Configurable relay and discovery infrastructure | P2       |
| Advanced replication policies                   | P2       |

These priorities assume that conventional user-provided storage can deliver reliable synchronization first. If P2P is already your committed implementation foundation, its transport and pairing features move into P0.

## **Synchronization modes**

| Mode                           | Haru infrastructure cost                     | Availability characteristics                             |
| ------------------------------ | -------------------------------------------- | -------------------------------------------------------- |
| Local only                     | None                                         | Single-device access                                     |
| User-provided cloud storage    | No Haru data-hosting cost                    | Data can remain available when other devices are offline |
| Direct device-to-device        | Minimal if infrastructure is user-controlled | Requires overlapping device availability                 |
| User-hosted always-online node | None for Haru                                | Available while the node is operational                  |
| Haru-hosted sync               | Recurring                                    | Haru assumes service responsibility                      |

I would not introduce Haru-hosted sync initially.

**Pure P2P should not be prioritized over reliable synchronization UX.** A mobile operating system may suspend Haru's processes and decide when they can execute background work. Apple's background APIs do not guarantee continuous execution or timely peer synchronization.&#x20;

[image](https://www.google.com/s2/favicons?domain=https://developer.apple.com\&sz=32)

Apple Developer Documentation



If user-provided cloud storage solves availability with no Haru hosting bill, that is entirely consistent with the philosophy.

The user owns the infrastructure decision. Haru makes that decision easy.

## **Backup is separate from sync**

Synchronization propagates state, including mistaken deletions. Backups preserve recoverable historical state.

Haru should support consistent database snapshots, encrypted backup archives, incremental attachment backups and documented restore operations. Tools such as Restic should be able to back up a defined, consistent directory or exported snapshot without interpreting Haru's internal replication protocol.

# **8. AI integration without AI products**

Haru should be extremely agent-friendly without becoming an AI application.

External agents

User scripts

Automations

**MCP · CLI · SDK · Native automation**

**Haru Core API**

Permissions, validation, transactions and change history

**User-owned data**

### **Integration interfaces**

| Interface                 | Purpose                                         |
| ------------------------- | ----------------------------------------------- |
| CLI                       | Shell workflows and local agents                |
| MCP                       | Standardized AI tool integration                |
| SDK                       | Embedding functionality into other applications |
| App Intents / Shortcuts   | Native Apple automation                         |
| Android intents           | Android automation and inter-app communication  |
| Deep links                | Navigation and targeted actions                 |
| Local event subscriptions | Reactive integrations                           |
| Structured export         | Interoperability with arbitrary software        |

### **Example CLI**

```bash
haru notes search "release plan"
haru notes get <id> --format markdown

haru tasks list --view today --json
haru tasks create "Review release notes"
haru tasks complete <id>

haru journal entries --date today
haru tracker record reading --value 24

haru export --all --output ./backup
```

### **Example MCP tools**

| Tool                   | Behavior                                       |
| ---------------------- | ---------------------------------------------- |
| `search_entities`      | Search authorized collections.                 |
| `get_entity`           | Retrieve a typed entity.                       |
| `create_note`          | Create a note.                                 |
| `update_note`          | Apply validated changes.                       |
| `create_task`          | Create an actionable commitment.               |
| `list_tasks`           | Query project and scheduling information.      |
| `record_observation`   | Record tracker data.                           |
| `get_related_entities` | Traverse existing relationships.               |
| `create_canvas_object` | Programmatically construct visual content.     |
| `get_daily_summary`    | Retrieve authorized activity across the suite. |

All interfaces must use the same domain APIs and transaction boundaries as the native application.

### **AI security requirements**

Agents receive scoped access to explicitly authorized collections and operations. Journal access must be separately configurable. External writes should be attributable, reviewable and reversible where practical. Destructive bulk operations should require stronger authorization.

The application should never silently transmit private data to a model provider.

No proprietary AI credits, token subscriptions, mandatory chatbot, AI sidebar or AI-generated recommendations on the home screen.

AI is a capability that other applications can bring to Haru.

# **9. Shared UX standards**

These are arguably more important than several individual features.

## **Performance**

Proposed engineering targets, to be measured on defined reference devices:

| Operation                    | Target                                     |
| ---------------------------- | ------------------------------------------ |
| Visible response to input    | Within one display frame where practical   |
| Warm document opening        | Under 100 ms                               |
| Initial local search results | Under 100 ms                               |
| Task creation or completion  | Immediate visible feedback                 |
| Background sync              | No interruption to interaction             |
| Canvas navigation            | Native refresh rate under normal workloads |
| Cold launch to usable UI     | Under 1 second where platform permits      |

No loading spinner should appear merely because the network is unavailable.

## **Editing and navigation**

| Capability              | Standard                                                          |
| ----------------------- | ----------------------------------------------------------------- |
| Keyboard shortcuts      | Consistent across applications and platforms                      |
| Undo/redo               | First-class, including appropriate organizational actions         |
| Search                  | Accessible through a predictable shortcut                         |
| Back/forward navigation | Preserve selection, focus and scroll position                     |
| Clipboard               | Interoperate with standard text and media formats                 |
| Drag and drop           | Within and between applications                                   |
| Multi-selection         | Predictable range and individual selection                        |
| Contextual actions      | Available without navigating into settings                        |
| Accessibility           | Screen readers, dynamic type, keyboard and reduced-motion support |
| Localization            | Unicode, bidirectional text and reliable IME behavior             |
| Themes                  | Respect the operating system by default                           |
| Layout                  | Responsive and platform-native                                    |

Given your experience with HHEX and Doodle, text input, selection behavior, IME composition and undo semantics should be treated as foundational components rather than independently implemented in every Haru application.

## **Progressive disclosure**

Level 1

**Default**

Write a note

Create a task

Record an entry

Draw something

No setup required.

Level 2

**Organize**

Tags

Projects

Templates

Saved views

Available when needed.

Level 3

**Extend**

Automation

Custom storage

MCP / CLI

Advanced properties

Discoverable, not imposed.

The first-time experience should remain as simple as opening a native application. The advanced capabilities reveal themselves through use.

# **10. Individual use versus collaboration**

You do not need separate implementations of every application to support individuals and teams. You need a separation between the **application domain** and the **collaboration domain**.

| Individual functionality | Personal collaboration   | Organizational functionality   |
| ------------------------ | ------------------------ | ------------------------------ |
| Notes                    | Shared notebook          | Organization management        |
| Tasks                    | Shared household project | Role-based administration      |
| Doodle                   | Shared board             | Audit and compliance policies  |
| Tracker                  | Shared goals             | SSO and directory provisioning |
| Journal                  | Explicitly shared entry  | Retention and governance       |
| Personal devices         | Invited participants     | Managed deployment             |

Individual users should not see workspaces, seats, members, organization settings, team dashboards or billing administration unless they deliberately enter a shared or organizational context.

Basic person-to-person sharing is legitimate consumer functionality. Sharing a shopping list with a partner should not require purchasing an enterprise product.

From an implementation perspective, scope replication by authorized collection. Sharing a project must not replicate an individual's entire journal or unrelated attachments onto other participants' devices.

Enterprise functionality, if ever justified, should be a separate administrative layer over the same underlying protocols.

# **11. Data ownership and portability**

One of Haru's guarantees should be that users can leave.

| Application  | Human-readable export | Structured interchange            |
| ------------ | --------------------- | --------------------------------- |
| Notes        | Markdown, HTML, PDF   | JSON                              |
| Tasks        | Markdown, CSV         | JSON, ICS where applicable        |
| Doodle       | SVG, PNG, PDF         | Native format, JSON Canvas subset |
| Journal      | Markdown, PDF         | JSON with media and metadata      |
| Tracker      | CSV                   | JSON                              |
| Entire suite | Organized directory   | Versioned portable archive        |

~A complete export could look like:~ -> (no it will not look like the following... because what if the user does not have the necessary apps?)
and doodle has it's own format btw

```plaintext
Haru Export/
├── manifest.json
├── notes/
│   ├── architecture.md
│   └── release-plan.md
├── tasks/
│   ├── tasks.json
│   └── projects.json
├── journal/
│   └── 2026/
│       └── 12/
│           └── 26.md
├── doodle/
│   ├── architecture.svg
│   └── architecture.json
├── tracker/
│   ├── reading.csv
│   └── exercise.csv
├── attachments/
└── references.json
```

The export manifest preserves stable identities and relationships so that the suite can be restored without losing its connections.

However, the portable export format does not have to be the live internal storage representation. Use the most suitable transactional storage architecture internally and provide documented, tested import/export boundaries.

This avoids the complexity of simultaneously reconciling arbitrary external filesystem modifications and Haru's internal replicated state.

# **12. Business model**

**Sell software, not access.**

The following is an illustrative pricing model, not a market-validated pricing recommendation.

## **Illustrative one-time pricing**

USD · perpetual license for the purchased major version

Notes

$24.99

Tasks

$29.99

Doodle

$39.99

Journal

$19.99

Tracker

$14.99

Individual purchases

# **$129.95**

**Haru Suite**

All five applications

# **$89.99**

Approximately 31% below the combined individual prices.

### **Revenue options consistent with the philosophy**

| Revenue source                               | Alignment                                    |
| -------------------------------------------- | -------------------------------------------- |
| Upfront application purchases                | Excellent                                    |
| Discounted suite bundles                     | Excellent                                    |
| Optional major-version upgrades              | Excellent                                    |
| Additional independently useful applications | Excellent                                    |
| Paid organizational software                 | Compatible                                   |
| Paid deployment and support contracts        | Compatible                                   |
| Optional hosted infrastructure               | Possible, but introduces service obligations |
| Mandatory subscriptions                      | Poor                                         |
| Artificial feature quotas                    | Poor                                         |
| Advertising and data monetization            | Unacceptable                                 |
| AI token reselling as core revenue           | Poor                                         |

A perpetual license should mean perpetual use of the purchased functionality, not a promise of perpetual feature development or compatibility with every future operating system.

### **Sustainability without VC**

### **Annual sustainability calculator**

Annual operating budget

**$120,000**

Average purchase value

**$45**

Effective distribution fee

**15%**

Annual purchases needed

# **3,138**

Monthly purchases needed

# **262**

Net revenue per purchase

# **$38.25**

Daily purchases needed

# **8.6**

Simplified break-even model. Excludes taxes, refunds and other per-sale costs unless included in your assumptions.

Eliminating mandatory server-side infrastructure significantly reduces the marginal cost of acquiring and retaining users. It does not eliminate developer salaries, platform fees, maintenance, support, security updates or compatibility work.

A sustainable company should price its software to cover those costs rather than depend on future monetization of its existing users.

# **13. Engineering consolidation**

Do not build five unrelated codebases with five implementations of every foundational component.

| Shared subsystem                              | Consumers                       |
| --------------------------------------------- | ------------------------------- |
| Haru Core — identity, references, permissions | All                             |
| Haru Sync — replication and transport         | All                             |
| Storage and schema migrations                 | All                             |
| Text editing engine                           | Notes, Journal, Tasks, Doodle   |
| Graphics and canvas rendering                 | Doodle, Notes, Journal, Tracker |
| Attachment management                         | All                             |
| Full-text indexing                            | All                             |
| Query and filtering engine                    | All                             |
| Date and recurrence engine                    | Tasks, Tracker, Journal         |
| Calendar adapters                             | Tasks, Journal, Tracker         |
| Import/export framework                       | All                             |
| Backup and recovery                           | All                             |
| Native integration adapters                   | All                             |
| MCP / CLI / SDK                               | All                             |
| Design tokens and native UI components        | All                             |

A potential repository layout:

```plaintext
haru/
├── apps/
│   ├── notes/
│   ├── tasks/
│   ├── doodle/
│   ├── journal/
│   └── tracker/
├── core/
│   ├── identity/
│   ├── entities/
│   ├── references/
│   ├── storage/
│   ├── sync/
│   ├── search/
│   ├── attachments/
│   ├── temporal/
│   └── portability/
├── engines/
│   ├── text/
│   └── graphics/
├── integrations/
│   ├── calendar/
│   ├── health/
│   ├── storage/
│   └── automation/
├── interfaces/
│   ├── cli/
│   ├── mcp/
│   └── sdk/
├── platforms/
│   ├── apple/
│   ├── android/
│   ├── windows/
│   └── linux/
└── tests/
```

This is a conceptual separation, not necessarily a mandate to create an independent crate or package for every directory.

Keep the domain-specific functionality inside each application's core. Share infrastructure and interfaces, not arbitrary business logic.

# **14. Implementation order**

Trying to achieve feature parity with five established applications simultaneously would be a substantial undertaking, even with AI-assisted development.

I would sequence development according to how much reusable infrastructure each application establishes.

01

**Shared foundation**

Storage, synchronization, identity, attachments, references, backup and UI conventions.

02

**Journal**

Validate the text editor, daily capture, privacy, synchronization and portability with a focused product.

03

**Notes**

Extend the editor with organization, search, linking and document management.

04

**Tasks**

Introduce actionable entities, recurrence, projects, calendar integration and cross-app workflows.

05

**Doodle**

Integrate the existing graphics engine with Haru's entity and replication model.

06

**Tracker**

Derive measurements from tasks, sessions and other authorized activity while supporting standalone tracking.

07

**Suite integration**

Deepen live embeds, shared search, external automation, collaboration and platform coverage.

Doodle development can proceed independently and in parallel because its rendering foundation already exists.

Journal is a particularly appropriate first commercial release because it validates many of the suite's hardest shared requirements without first requiring the full organizational complexity of Notes or Tasks.

# **15. Product acceptance criteria**

Before adding a new feature, evaluate whether it satisfies these questions:

**Feature evaluation checklist**

0/8

Does it solve a real user problem?

Does it improve an existing workflow?

Can it remain unobtrusive for users who do not need it?

Can it operate without mandatory Haru infrastructure?

Does the user retain ownership and control of the resulting data?

Does it preserve interoperability with other applications?

Can we maintain it sustainably without creating artificial recurring revenue?

Would we still build it if it generated no additional revenue?

Reset checklist

This should prevent deenshitification from eventually becoming another form of feature bloat.

# **16. Haru's positioning**

# **haru.**

# **Your tools. Your data. Yours to keep.**

A suite of thoughtfully designed applications for writing, planning, thinking, reflecting and tracking.

Powerful individually. Connected naturally.

No mandatory subscriptions. No unnecessary complexity. No dependence on our servers.

Pay for the software. Own your data.

Notes

Tasks

Doodle

Journal

Tracker

The strongest positioning is not necessarily to market Haru as anti-enshittification, decentralized software or local-first infrastructure. Those are the principles behind the product.

What customers should experience is excellent software that works together, respects their ownership, and does not continually ask them for money.

**Apple's native experience. Org-mode's composability. Dedicated applications' functional depth. User-owned infrastructure.**

That is the product.

The feature inventory above is a proposed competitive baseline, not an exhaustive version-by-version audit of every competitor. The five-app lineup, release order, technical boundaries, performance targets and prices are recommendations rather than settled decisions. In particular, I would validate the P0 feature sets through actual usage and migration testing before treating them as release gates.


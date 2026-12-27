# Planning and focus

## Haru Tasks

Open **Schedule → Defaults on this device** to choose the priority and estimate for new tasks entered in the list, the early alert for a new reminder and the notification snooze interval. These preferences stay on that device. Each saved reminder and its offsets travel with the task. Snoozing leaves the original schedule intact.

For quick entry, try `리뷰 내일 오후 3시 !1 #개발` or `Plan ~"Deep Work" every weekday at 14:30`. Tags and project names resolve against the local catalog. Tap a recognized suggestion to keep its text literal. The underlying Monday–Friday rule uses the time zone where the task was created.

- **Views → Eisenhower matrix** uses the current task view. A deadline before tomorrow is urgent. Pinned tasks and priorities medium and high are important. Open a task for details or use its context menu to update it.
- **Views → Focus** starts four rounds for a selected task. The default is 25 minutes per round. Breaks last five minutes between rounds and 15 minutes at the end. Stop early to record the work portions through that moment. **More → Start focus timer** is the open-ended stopwatch.
- **Weekly review** counts completed occurrences, skipped occurrences and focus sessions. A session that spans two weeks contributes only the portion inside each week. The review also shows the longest interval and eight weeks of project history.
- **Apple Calendar → Unscheduled tasks** lists open tasks without a planned date or a linked event in the displayed range. Tap to prepare a block or drag it to a day. For a linked event, drag the handle or use the stepper. **Apply** updates that occurrence in Calendar. Use the existing change review to reconcile it with Tasks. Recurring, all-day and read-only events cannot be resized.
- Under **Project rules**, choose **Remind after** to set the main reminder a chosen number of minutes after a matching event. This replaces an existing main reminder and retains early offsets.

## Haru Journal

Go to **Review and statistics → Habits and important dates**. A check-in creates a private journal entry. Entries with the same name contribute one check-in per calendar day, including when two devices logged the same habit. Yesterday’s streak remains visible until the end of today. Use the ordinary journal editor and Trash to correct entries. A countdown keeps its original date. An annual entry advances to the next matching date, including the next leap year for February 29.

## Capture and migration

- The browser clipper opens a draft for review. Keep the source and selection short. Long articles can still be saved as Markdown. A custom URL carries the selected text to the app, so avoid this route for sensitive selections.
- **Add Task** and **Create Task from Email** are Shortcuts actions. Pass the subject and message from Mail or a personal automation. Haru does not poll a mailbox.
- After transcribing a recording on device, choose **Review as separate tasks**. Edit the proposed lines, save the draft and open it from Quick Capture. The split uses punctuation and English and Korean conjunctions. It does not attach the audio to each task.
- In **Views → Import TickTick**, select a UTF-8 CSV backup. Preview titles and the skipped count. Import creates areas, projects and tags in one transaction. A repeated import of identical file contents is rejected in that library. Overlapping exports can still duplicate tasks. A failed import writes no partial project tree.
- The importer accepts named English columns and an optional preamble. It maps start, due and completion times, priority, sections and parent links. It supports simple daily, weekly, monthly and yearly RRULEs, weekly weekday lists, intervals, occurrence counts and single relative alarms. Unsupported patterns remain in the description. Notes and untitled rows are skipped. Attachments are outside the CSV. Closed tasks missing completion time use the import time.

## Apple devices

The Tasks widget opens capture, Today and Focus. The rectangular Lock Screen version prioritizes capture. The iPhone Live Activity counts down the entire round set without displaying a task title. The Focus view and local notifications distinguish work and break phases. Available notification slots are shared with task reminders.

Open Haru Tasks on a paired iPhone before using Haru Watch. The companion requests the first 20 open tasks while the phone app is active. It can add a task and complete one using the revision it received. A stale revision requires refresh. After connection loss, refresh before retrying an add. The watch has no independent replica or offline queue.

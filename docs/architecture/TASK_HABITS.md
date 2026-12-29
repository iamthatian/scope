# Habits in Tasks

Habits is a destination in Tasks on macOS and iPhone. Cmd+N uses the habit
composer there. The command palette also offers New habit from other scopes.
The two composers use separate device-local draft queues. Journal's existing
name-based tracker is independent.

## Data and sync

A habit is a Tasks catalog document with its own identity. Its optional list ID
is a reference. It has no task identifier, workflow stage or completion date.
Its `habit.goals` array is ordered by effective local date. Editing a goal
applies it today, or tomorrow if a value has already been logged today.
Changing a goal starts a fresh evaluation period.

One `habitDay` document per definition and local date holds an absolute amount,
recording timestamp and time zone. Zero clears a check-in. Retries address the
same document. Separate days replicate independently. Concurrent replacements
of the same day's total resolve through the replica register and do not add.
Minute goals can receive work minutes from the existing Focus timer. The timer
captures the habit and day when it starts. Its stable session ID is recorded
with the day total so replaying a finished session cannot add it twice. Paused
time and Pomodoro breaks receive no credit. Fractional minutes round down.

Civil dates use Gregorian YYYY-MM-DD keys. Weekday numbers follow Foundation
(Sunday is 1). A weekly goal keeps the first weekday in effect at creation.
Calendar navigation uses the device's current first weekday. Day arithmetic
uses calendar components so DST changes do not shift the selected date.

Trash hides the definition. Restoring it reveals its check-ins. Permanent
deletion purges the definition and known day documents in one transaction.
Catalog documents travel in whole-library backups. Devices sharing this
library need a version that understands both new catalog kinds.

## Display

Daily and selected-weekday habits appear on matching dates. Weekly goals
accumulate across the week and have no automatic calendar appointments.
A plan is keyed by local day. Moving an occurrence records an exception without
rewriting the recurrence. Reminders use an independent time of day and the
same 64-request queue as task alerts. Each reconciliation projects 14 days.
The Upcoming list projects seven days starting tomorrow. Its calendar agenda
can browse other dates. Today and associated lists use the current date.
Task-specific search filters suppress habit rows. Task selection, totals,
overdue logic and project progress only operate on tasks.

## Navigation and conversion

The existing TaskList route and pane restoration capture the selected habit.
The Tasks inspector owns schedule, target, planned time, duration, reminder,
date boundaries, list, labels and task connections. The detail document owns
the title, details, four-week history and activity. Single-check-in habits
can also have a routine. Its checked step IDs live on each day document.
Completing every step checks in the day. Checking in directly marks every
step complete. The medium capture widget
opens `haru-tasks://habits`. An individual link appends the catalog ID and only
resolves in a library containing that definition.

The trackHabit and resumeTask commands use one revision-checked transaction
per transition. A task with a habitOwner is kept in the full archive, excluded
from Tasks rows and scheduling, and restored under the original ID. Converted
habits remain readable in History after tracking stops. Permanently deleting
an actively tracked habit also purges its dormant source task. A restored
recurring task is independent of later deletion of its historic habit.

Conversion accepts open, fixed daily or weekly tasks with interval one, no
repeat count, no parent or subtasks and no embedded content. For a weekly
quota choose specific days before switching back to task recurrence.

## Verification

Run `cargo test -p haru-core --test productivity` for the replica and lifecycle
tests. Run `HARU_HABITS_ONLY=1 ./scripts/check-task-workflows.sh` for an
isolated macOS workflow and screenshots in `build/workflow-habits.png`
and `build/workflow-habit-detail.png`.

## Interactive widgets

In Tasks, open a habit's properties and select **Show in widget**. Add the
Habits widget from the system gallery. This preference applies to the current
device. Small, medium and large widgets show up to two, three and seven of the
selected habits in name order. Tap the circle to check in or undo. Count
controls change the value by one and minute controls by five. Medium and
large widgets include a decrement control. Tap a name to edit in Tasks.

The Tasks host and its widget extension require the dedicated App Group
`group.haru.widget.tasks` on macOS and iOS. Register it for both app IDs
and refresh their provisioning profiles before a signed build. The widget
does not receive the library, capture inbox, integration or CloudKit groups.
The shared file contains an encrypted seven-day projection and outstanding
edits. The key is local to the group and accessible only while unlocked.

A tap stores the desired amount with its original civil day, definition
revision and day revision. The widget can render the change immediately.
Tasks consumes it when running or on next activation, then the usual replica
sync applies. A newer competing edit wins. Open Tasks to renew the projection
after a week away or a time zone change. Task reminders also reconcile when
Tasks processes the update.

## Measurements and writing activity

**Set Today's Habit Amount** accepts a habit and an absolute integer count or
number of minutes in Shortcuts. It replaces today's value, including any
manual or Focus credit. Zero clears it. A daily check-in takes zero or one.
A personal automation can pass the output of a measurement into this action.
Journal's Health and Photos previews remain read-only.

For a binary habit choose **New note** or **New journal entry** under
**Check in**. The device records the local creation day on the first save or
a new Quick Capture. An edit or append does not count. The source emits
only opted-in days, retaining up to 14 distinct dates in the Tasks group.
It sends no document identifiers or text. Tasks applies each eligible day
once, so a later manual correction survives. Select **Manual** to disconnect.

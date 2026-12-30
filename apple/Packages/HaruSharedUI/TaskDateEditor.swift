#if TASKS
import SwiftUI

struct TaskDateDraft {
  var selection: CalendarSelectionState
  var range: Bool
  var timed: Bool
  var first, last: Date
  var pending: Date?

  init(_ value: TaskDate?) {
    let day = value?.start ?? .now
    first = value?.timed == true ? day : Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: day) ?? day
    if let value, value.kind == .dayRange {
      last = Calendar.current.date(bySettingHour: 10, minute: 0, second: 0, of: value.due) ?? value.due
    } else {
      last = value?.end ?? first.addingTimeInterval(3600)
    }
    range = value?.end != nil
    timed = value?.timed == true
    selection = CalendarSelectionState(selectedDate: day)
    highlight()
  }

  mutating func highlight() {
    let cal = Calendar.current
    let a = cal.startOfDay(for: first), b = cal.startOfDay(for: last)
    selection.selectedRange = range && pending == nil ? min(a,b)...max(a,b) : nil
    selection.selectedDate = selection.selectedRange == nil ? a : nil
  }

  mutating func pick(_ day: Date) {
    let cal = Calendar.current
    func combine(_ d: Date, _ time: Date) -> Date {
      cal.date(bySettingHour: cal.component(.hour, from: time), minute: cal.component(.minute, from: time), second: 0, of: d) ?? d
    }
    if range, let anchor = pending {
      first = combine(min(anchor, day), first)
      last = combine(max(anchor, day), last)
      pending = nil
    } else {
      first = combine(day, first)
      last = combine(day, last)
      pending = range ? day : nil
    }
    highlight()
  }

  var value: TaskDate? {
    if range && (pending != nil || (timed && last <= first)) { return nil }
    return TaskDate(first, end: range ? last : nil, timed: timed)
  }
}

struct TaskDateEditor: View {
  @SwiftUI.State private var draft: TaskDateDraft
  @SwiftUI.State private var query = ""
  @SwiftUI.State private var error: String?
  let commit: (TaskDate?) -> Void

  init(_ date: TaskDate?, commit: @escaping (TaskDate?) -> Void) {
    _draft = SwiftUI.State(initialValue: TaskDateDraft(date))
    self.commit = commit
  }

  private var parsed: HaruParsedDate? {
    HaruDateInputParser.parseDetailed(query, reference: .now, calendar: .current)
  }

  private func submit() {
    if let value = InputPlan.read(query, .tasks, "capture", [])?.fields.taskDate {
      commit(value)
    } else if let parsed {
      commit(TaskDate(parsed.date, timed: parsed.hasTime))
    } else { error = String(localized: "Could not interpret date.") }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      DateRangeControl(range: $draft.range)
        .frame(maxWidth: .infinity)
        .onChange(of: draft.range) { _, _ in draft.pending = nil; draft.highlight() }
      HaruDateInput(text: $query, parsedPreview: parsed, errorMessage: error, calendar: .current,
        includeTime: true, onCommit: submit, onCommitDate: { _ in submit() })
      HaruCalendarView(calendar: .current, state: $draft.selection) { day in
        query = ""
        error = nil
        draft.pick(day)
      }
      HStack {
        Text("Include time").accessibilityHidden(true)
        Spacer()
        IncludeTimeControl(timed: $draft.timed).fixedSize()
      }
      if draft.timed {
        let firstLabel = draft.range ? String(localized: "From") : String(localized: "Time")
        HStack {
          Text(firstLabel).accessibilityHidden(true)
          Spacer()
          TaskClockControl(label: firstLabel, time: $draft.first).fixedSize()
        }
        if draft.range {
          HStack {
            Text("To").accessibilityHidden(true)
            Spacer()
            TaskClockControl(label: String(localized: "To"), time: $draft.last).fixedSize()
          }
        }
      }
      if draft.range {
        Text(draft.value?.label ?? (draft.pending == nil ? String(localized: "End must follow start") : String(localized: "Select end date")))
          .font(.caption).foregroundStyle(.secondary)
      }
      HStack {
        let clear = String(localized: "Clear")
        NativeChoice(label: clear, title: clear, action: { commit(nil) })
        Spacer()
        let apply = String(localized: "Apply")
        NativeChoice(label: apply, title: apply, symbol: "checkmark", tint: Kind.tasks.tint, action: {
          if !query.isEmpty { submit() } else if let value = draft.value { commit(value) }
        }).disabled(query.isEmpty && draft.value == nil)
      }
    }.padding(12).frame(width: 310)
  }
}
#endif

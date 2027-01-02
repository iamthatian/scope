#if TASKS
import Combine
#if os(macOS)
import AppKit
#else
import UIKit
#endif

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

final class TaskDateEditor: TaskForm {
  init(_ date: TaskDate?, apply: @escaping (TaskDate?) -> Void) {
    super.init()
    var draft = TaskDateDraft(date)
    choice("Date mode", ["Single date", "Date range"], index: draft.range ? 1 : 0) { draft.range = $0 == 1 }
    choice("Time", ["All day", "Include time"], index: draft.timed ? 1 : 0) { draft.timed = $0 == 1 }
    self.date(draft.first) { draft.first = $0 }
    label("End of range")
    self.date(draft.last) { draft.last = $0 }
    button("Save", primary: true) { [weak self] in
      if let value = draft.value { apply(value) }
      else { self?.label("Choose an end after the start.") }
    }
    button("Clear date") { apply(nil) }
  }
  #if os(macOS)
  required init?(coder: NSCoder) { nil }
  #else
  required init(coder: NSCoder) { fatalError("Programmatic dates") }
  #endif
}
#endif

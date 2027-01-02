#if TASKS
import Foundation
#if os(macOS)
import AppKit
private typealias TaskEditorLabel = NSTextField
private typealias TaskEditorStack = NSStackView
#else
import UIKit
private typealias TaskEditorLabel = UILabel
private typealias TaskEditorStack = UIStackView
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
    selection.selectedRange = range && pending == nil ? min(a, b)...max(a, b) : nil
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

/// Native task date editor preserving rapid natural-language scheduling (including
/// `InputPlan` ranges) alongside an explicit calendar range and time controls.
final class TaskDateEditor: TaskForm {
  private var draft: TaskDateDraft
  private let applyDate: (TaskDate?) -> Void
  private var error: String?

  private var rangeControl: HaruSegmentedControl<Bool>!
  private var queryField: HaruDateInput!
  private var calendarView: HaruCalendarView!
  private var timedControl: HaruSwitch!
  private var timeRow: TaskClockControl!
  private var endTimeRow: TaskClockControl!
  private var statusLabel: TaskEditorLabel!
  private var applyButton: HaruButton!

  init(_ date: TaskDate?, apply: @escaping (TaskDate?) -> Void) {
    draft = TaskDateDraft(date)
    applyDate = apply
    super.init()
    #if os(macOS)
    detachesHiddenViews = true
    #endif
    build()
  }

  #if os(macOS)
  required init?(coder: NSCoder) { nil }
  #else
  required init(coder: NSCoder) { fatalError("Programmatic dates") }
  #endif

  private var parsed: HaruParsedDate? {
    let raw = queryField.text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !raw.isEmpty else { return nil }
    return HaruDateInputParser.parseDetailed(raw, reference: .now, calendar: .current)
  }

  private func build() {
    rangeControl = HaruSegmentedControl(
      segments: [
        .init(false, title: String(localized: "Date")),
        .init(true, title: String(localized: "Range")),
      ],
      selection: draft.range,
      scale: .compact,
      expand: true
    ) { [weak self] range in
      guard let self else { return }
      self.draft.range = range
      self.draft.pending = nil
      self.draft.highlight()
      self.syncCalendar()
      self.syncControls()
    }
    #if os(macOS)
    rangeControl.setAccessibilityLabel(String(localized: "Due date"))
    #else
    rangeControl.accessibilityLabel = String(localized: "Due date")
    #endif
    append(rangeControl)

    queryField = HaruDateInput(
      text: "",
      parsedPreview: nil,
      errorMessage: nil,
      calendar: .current,
      includeTime: true,
      autoFocus: true,
      onChange: { [weak self] _ in self?.queryChanged() },
      onCommit: { [weak self] in self?.submit() },
      onCommitDate: { [weak self] _ in self?.submit() }
    )
    append(queryField)

    calendarView = HaruCalendarView(
      calendar: .current,
      referenceDate: .now,
      allowedDates: nil,
      fixedWeeks: false,
      dayDecoration: nil,
      state: draft.selection,
      changed: { [weak self] state in
        guard let self, self.draft.selection != state else { return }
        self.draft.selection = state
      },
      onSelectDate: { [weak self] day in self?.pick(day) }
    )
    append(calendarView)

    timedControl = HaruSwitch(
      title: String(localized: "Include time"),
      isOn: draft.timed,
      scale: .compact
    ) { [weak self] on in
      guard let self else { return }
      self.draft.timed = on
      self.syncControls()
    }
    append(timedControl, height: HaruMetrics.compactControlHeight)

    timeRow = TaskClockControl(
      label: draft.range ? String(localized: "From") : String(localized: "Time"),
      time: draft.first
    ) { [weak self] date in
      guard let self else { return }
      self.draft.first = date
      self.syncStatus()
    }
    append(timeRow)

    endTimeRow = TaskClockControl(label: String(localized: "To"), time: draft.last) { [weak self] date in
      guard let self else { return }
      self.draft.last = date
      self.syncStatus()
    }
    append(endTimeRow)

    statusLabel = makeTaskEditorLabel("", font: HaruTypography.supporting, color: HaruColors.textSecondary)
    append(statusLabel)

    let clear = HaruButton(String(localized: "Clear"), variant: .ghost, scale: .compact) { [weak self] in
      self?.applyDate(nil)
    }
    applyButton = HaruButton(
      String(localized: "Apply"),
      systemImage: "checkmark",
      variant: .primary,
      scale: .compact
    ) { [weak self] in
      self?.applySelected()
    }
    append(makeEditorRow([clear, makeHorizontalSpacer(), applyButton]))

    syncCalendar()
    syncControls()
  }

  private func queryChanged() {
    error = nil
    queryField.errorMessage = nil
    queryField.parsedPreview = parsed
    updateApplyEnabled()
  }

  private func updateApplyEnabled() {
    let raw = queryField.text.trimmingCharacters(in: .whitespacesAndNewlines)
    applyButton?.isEnabled = !raw.isEmpty || draft.value != nil
  }

  private func syncCalendar() {
    guard calendarView.state != draft.selection else { return }
    calendarView.state = draft.selection
  }

  private func syncControls() {
    if rangeControl.selection != draft.range { rangeControl.selection = draft.range }
    if timedControl.isOn != draft.timed { timedControl.isOn = draft.timed }
    timeRow.label = draft.range ? String(localized: "From") : String(localized: "Time")
    timeRow.time = draft.first
    endTimeRow.time = draft.last
    timeRow.isHidden = !draft.timed
    endTimeRow.isHidden = !(draft.timed && draft.range)
    statusLabel.isHidden = !draft.range
    syncStatus()
    queryField.parsedPreview = error == nil ? parsed : nil
    queryField.errorMessage = error
    updateApplyEnabled()
  }

  private func syncStatus() {
    guard draft.range else {
      #if os(macOS)
      statusLabel.stringValue = ""
      #else
      statusLabel.text = ""
      #endif
      timeRow.label = String(localized: "Time")
      return
    }
    timeRow.label = String(localized: "From")
    let text = draft.value?.label
      ?? (draft.pending == nil ? String(localized: "End must follow start") : String(localized: "Select end date"))
    #if os(macOS)
    statusLabel.stringValue = text
    statusLabel.setAccessibilityLabel(text)
    #else
    statusLabel.text = text
    statusLabel.accessibilityLabel = text
    #endif
  }

  private func pick(_ day: Date) {
    queryField.text = ""
    error = nil
    queryField.errorMessage = nil
    draft.pick(day)
    syncCalendar()
    syncControls()
  }

  private func applySelected() {
    let raw = queryField.text
    if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      if let value = draft.value { applyDate(value) }
      return
    }
    submit()
  }

  private func submit() {
    let raw = queryField.text
    guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
    if let value = InputPlan.read(raw, .tasks, "capture", [])?.fields.taskDate {
      error = nil
      queryField.errorMessage = nil
      applyDate(value)
    } else if let parsed {
      error = nil
      queryField.errorMessage = nil
      applyDate(TaskDate(parsed.date, timed: parsed.hasTime))
    } else {
      error = String(localized: "Could not interpret date.")
      queryField.errorMessage = error
    }
  }
}

// MARK: - Editor Layout Helpers

#if os(macOS)
private func makeTaskEditorLabel(_ text: String, font: NSFont, color: NSColor) -> NSTextField {
  let label = NSTextField(wrappingLabelWithString: text)
  label.font = font
  label.textColor = color
  label.maximumNumberOfLines = 0
  label.lineBreakMode = .byWordWrapping
  label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
  return label
}

private func makeHorizontalSpacer() -> NSView {
  let spacer = NSView()
  spacer.setContentHuggingPriority(.init(1), for: .horizontal)
  spacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)
  return spacer
}

private func makeEditorRow(_ views: [NSView]) -> NSStackView {
  let row = NSStackView(views: views)
  row.orientation = .horizontal
  row.alignment = .centerY
  row.spacing = 8
  row.translatesAutoresizingMaskIntoConstraints = false
  return row
}
#else
private func makeTaskEditorLabel(_ text: String, font: UIFont, color: UIColor) -> UILabel {
  let label = UILabel()
  label.text = text
  label.font = font
  label.textColor = color
  label.numberOfLines = 0
  label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
  return label
}

private func makeHorizontalSpacer() -> UIView {
  let spacer = UIView()
  spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
  spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
  return spacer
}

private func makeEditorRow(_ views: [UIView]) -> UIStackView {
  let row = UIStackView(arrangedSubviews: views)
  row.axis = .horizontal
  row.alignment = .center
  row.spacing = 8
  return row
}
#endif
#endif

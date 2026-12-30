#if TASKS
import SwiftUI

struct DateRangeControl {
  @Binding var range: Bool
  private var titles: [String] { [String(localized: "Date"), String(localized: "Range")] }
}

struct IncludeTimeControl {
  @Binding var timed: Bool
}

struct TaskClockControl {
  let label: String
  @Binding var time: Date
}

#if os(macOS)
import AppKit
extension DateRangeControl: NSViewRepresentable {
  final class Coordinator: NSObject {
    var range: Binding<Bool>!
    @objc func change(_ control: NSSegmentedControl) { range.wrappedValue = control.selectedSegment == 1 }
  }
  func makeCoordinator() -> Coordinator { Coordinator() }
  func makeNSView(context: Context) -> NSSegmentedControl {
    let control = NSSegmentedControl(labels: titles, trackingMode: .selectOne, target: context.coordinator,
                                    action: #selector(Coordinator.change))
    control.segmentDistribution = .fillEqually
    control.setAccessibilityLabel(String(localized: "Due date"))
    return control
  }
  func updateNSView(_ control: NSSegmentedControl, context: Context) {
    context.coordinator.range = $range
    control.selectedSegment = range ? 1 : 0
    control.isEnabled = context.environment.isEnabled
  }
}

extension IncludeTimeControl: NSViewRepresentable {
  final class Coordinator: NSObject {
    var timed: Binding<Bool>!
    @objc func change(_ control: NSSwitch) { timed.wrappedValue = control.state == .on }
  }
  func makeCoordinator() -> Coordinator { Coordinator() }
  func makeNSView(context: Context) -> NSSwitch {
    let control = NSSwitch()
    control.target = context.coordinator
    control.action = #selector(Coordinator.change)
    control.setAccessibilityLabel(String(localized: "Include time"))
    return control
  }
  func updateNSView(_ control: NSSwitch, context: Context) {
    context.coordinator.timed = $timed
    control.state = timed ? .on : .off
    control.isEnabled = context.environment.isEnabled
  }
}

extension TaskClockControl: NSViewRepresentable {
  final class Coordinator: NSObject {
    var time: Binding<Date>!
    @objc func change(_ control: NSDatePicker) { time.wrappedValue = control.dateValue }
  }
  func makeCoordinator() -> Coordinator { Coordinator() }
  func makeNSView(context: Context) -> NSDatePicker {
    let control = NSDatePicker()
    control.datePickerElements = .hourMinute
    control.datePickerStyle = .textFieldAndStepper
    control.target = context.coordinator
    control.action = #selector(Coordinator.change)
    return control
  }
  func updateNSView(_ control: NSDatePicker, context: Context) {
    context.coordinator.time = $time
    control.setAccessibilityLabel(label)
    if control.dateValue != time { control.dateValue = time }
    control.isEnabled = context.environment.isEnabled
  }
}
#else
import UIKit
extension DateRangeControl: UIViewRepresentable {
  func makeUIView(context: Context) -> UISegmentedControl {
    let control = UISegmentedControl(items: titles)
    control.accessibilityLabel = String(localized: "Due date")
    return control
  }
  func updateUIView(_ control: UISegmentedControl, context: Context) {
    control.selectedSegmentIndex = range ? 1 : 0
    control.isEnabled = context.environment.isEnabled
    control.addAction(UIAction(identifier: .init("range")) { [weak control] _ in
      range = control?.selectedSegmentIndex == 1
    }, for: .valueChanged)
  }
}

extension IncludeTimeControl: UIViewRepresentable {
  func makeUIView(context: Context) -> UISwitch {
    let control = UISwitch()
    control.accessibilityLabel = String(localized: "Include time")
    return control
  }
  func updateUIView(_ control: UISwitch, context: Context) {
    control.isOn = timed
    control.isEnabled = context.environment.isEnabled
    control.addAction(UIAction(identifier: .init("timed")) { [weak control] _ in
      if let control { timed = control.isOn }
    }, for: .valueChanged)
  }
}

extension TaskClockControl: UIViewRepresentable {
  func makeUIView(context: Context) -> UIDatePicker {
    let control = UIDatePicker()
    control.datePickerMode = .time
    control.preferredDatePickerStyle = .compact
    return control
  }
  func updateUIView(_ control: UIDatePicker, context: Context) {
    control.accessibilityLabel = label
    if control.date != time { control.date = time }
    control.isEnabled = context.environment.isEnabled
    control.addAction(UIAction(identifier: .init("time")) { [weak control] _ in
      if let control { time = control.date }
    }, for: .valueChanged)
  }
}
#endif
#endif

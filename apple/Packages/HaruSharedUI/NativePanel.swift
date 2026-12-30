import SwiftUI
#if os(macOS)
import AppKit
private typealias PanelStack = NSStackView
private typealias PanelLabel = NSTextField
private typealias PanelButton = NSButton
private typealias PanelSwitch = NSSwitch
private typealias PanelSegments = NSSegmentedControl
#else
import UIKit
private typealias PanelStack = UIStackView
private typealias PanelLabel = UILabel
private typealias PanelButton = UIButton
private typealias PanelSwitch = UISwitch
private typealias PanelSegments = UISegmentedControl
#endif

/// Reconcile the rows in place so changing a value doesn't replace the focused control.
struct NativePanel {
  enum Row {
    case flag(String, Binding<Bool>)
    case action(String, () -> Void)
    case segments(String, [String], Int, (Int) -> Void)

    var title: String {
      switch self {
      case .flag(let name, _), .action(let name, _), .segments(let name, _, _, _): name
      }
    }
    var kind: Int {
      switch self {
      case .flag: 0
      case .action: 1
      case .segments: 2
      }
    }
  }
  let rows: [Row]
  init(_ rows: [Row]) { self.rows = rows }
  init(_ title: String, isOn value: Binding<Bool>) { rows = [.flag(title, value)] }
  init(_ title: String, action: @escaping () -> Void) { rows = [.action(title, action)] }

  @MainActor final class Coordinator: NSObject {
    private var controls: [ObjectIdentifier: Row] = [:]
    private var kinds: [Int] = []

    @objc private func changed(_ sender: NSObject) {
      guard let row = controls[ObjectIdentifier(sender)] else { return }
      switch row {
      case .action(_, let perform): perform()
      case .flag(_, let binding):
        guard let toggle = sender as? PanelSwitch else { return }
        #if os(macOS)
        binding.wrappedValue = toggle.state == .on
        #else
        binding.wrappedValue = toggle.isOn
        #endif
      case .segments(_, let labels, _, let select):
        guard let control = sender as? PanelSegments else { return }
        #if os(macOS)
        let index = control.selectedSegment
        #else
        let index = control.selectedSegmentIndex
        #endif
        if labels.indices.contains(index) { select(index) }
      }
    }

    fileprivate func apply(_ rows: [Row], to stack: PanelStack, enabled: Bool) {
      let next = rows.map(\.kind)
      if kinds != next {
        kinds = next
        for view in stack.arrangedSubviews {
          stack.removeArrangedSubview(view)
          view.removeFromSuperview()
        }
        for row in rows {
          let line = PanelStack()
          line.spacing = 8
          #if os(macOS)
          line.orientation = .horizontal
          line.alignment = .centerY
          #else
          line.alignment = .center
          #endif
          switch row {
          case .flag:
            #if os(macOS)
            let label = NSTextField(wrappingLabelWithString: "")
            label.font = .systemFont(ofSize: 13)
            #else
            let label = UILabel()
            label.numberOfLines = 0
            label.font = .preferredFont(forTextStyle: .callout)
            label.adjustsFontForContentSizeCategory = true
            label.isAccessibilityElement = false
            #endif
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.setContentHuggingPriority(.defaultLow, for: .horizontal)
            line.addArrangedSubview(label)
            let toggle = PanelSwitch()
            toggle.setContentHuggingPriority(.required, for: .horizontal)
            toggle.setContentCompressionResistancePriority(.required, for: .horizontal)
            line.addArrangedSubview(toggle)
          case .action:
            #if os(macOS)
            let button = NSButton(title: "", target: nil, action: nil)
            button.isBordered = false
            button.alignment = .natural
            button.lineBreakMode = .byTruncatingTail
            #else
            let button = UIButton(type: .system)
            button.contentHorizontalAlignment = .leading
            button.titleLabel?.font = .preferredFont(forTextStyle: .callout)
            button.titleLabel?.adjustsFontForContentSizeCategory = true
            button.titleLabel?.numberOfLines = 0
            #endif
            button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            line.addArrangedSubview(button)
          case .segments:
            let segments = PanelSegments(frame: .zero)
            segments.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            line.addArrangedSubview(segments)
          }
          #if os(macOS)
          let control = line.arrangedSubviews.last as! NSControl
          control.target = self
          control.action = #selector(changed(_:))
          line.heightAnchor.constraint(greaterThanOrEqualToConstant: 24).isActive = true
          #else
          let control = line.arrangedSubviews.last as! UIControl
          control.addTarget(self, action: #selector(changed(_:)), for: control is UIButton ? .touchUpInside : .valueChanged)
          line.heightAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true
          #endif
          stack.addArrangedSubview(line)
          #if os(macOS)
          line.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
          #endif
        }
      }
      controls.removeAll(keepingCapacity: true)
      for (view, row) in zip(stack.arrangedSubviews, rows) {
        guard let line = view as? PanelStack, let control = line.arrangedSubviews.last else { continue }
        controls[ObjectIdentifier(control)] = row
        #if os(macOS)
        (control as? NSControl)?.isEnabled = enabled
        control.setAccessibilityLabel(row.title)
        switch row {
        case .flag(let name, let value):
          (line.arrangedSubviews.first as? PanelLabel)?.stringValue = name
          (control as? PanelSwitch)?.state = value.wrappedValue ? .on : .off
        case .action(let name, _):
          (control as? PanelButton)?.title = name
          control.toolTip = name
        case .segments(_, let titles, let index, _):
          guard let segments = control as? PanelSegments else { continue }
          segments.segmentCount = titles.count
          segments.segmentDistribution = .fillEqually
          for (i, title) in titles.enumerated() { segments.setLabel(title, forSegment: i) }
          segments.selectedSegment = index
        }
        #else
        (control as? UIControl)?.isEnabled = enabled
        control.accessibilityLabel = row.title
        switch row {
        case .flag(let name, let value):
          (line.arrangedSubviews.first as? PanelLabel)?.text = name
          (control as? PanelSwitch)?.isOn = value.wrappedValue
        case .action(let name, _):
          (control as? PanelButton)?.setTitle(name, for: .normal)
        case .segments(_, let titles, let index, _):
          guard let segments = control as? PanelSegments else { continue }
          if segments.numberOfSegments != titles.count {
            segments.removeAllSegments()
            for (i, title) in titles.enumerated() { segments.insertSegment(withTitle: title, at: i, animated: false) }
          } else {
            for (i, title) in titles.enumerated() { segments.setTitle(title, forSegmentAt: i) }
          }
          segments.selectedSegmentIndex = index
        }
        #endif
      }
    }
  }
  @MainActor func makeCoordinator() -> Coordinator { Coordinator() }
}

#if os(macOS)
extension NativePanel: NSViewRepresentable {
  func makeNSView(context: Context) -> NSStackView {
    let stack = NSStackView()
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 6
    return stack
  }
  func updateNSView(_ stack: NSStackView, context: Context) {
    context.coordinator.apply(rows, to: stack, enabled: context.environment.isEnabled)
  }
  func sizeThatFits(_ proposal: ProposedViewSize, nsView stack: NSStackView, context: Context) -> CGSize? {
    guard let width = proposal.width, width.isFinite else { return nil }
    stack.setFrameSize(CGSize(width: width, height: stack.frame.height))
    return CGSize(width: width, height: stack.fittingSize.height)
  }
}
#else
extension NativePanel: UIViewRepresentable {
  func makeUIView(context: Context) -> UIStackView {
    let stack = UIStackView()
    stack.axis = .vertical
    stack.spacing = 4
    return stack
  }
  func updateUIView(_ stack: UIStackView, context: Context) {
    context.coordinator.apply(rows, to: stack, enabled: context.environment.isEnabled)
  }
  func sizeThatFits(_ proposal: ProposedViewSize, uiView stack: UIStackView, context: Context) -> CGSize? {
    guard let width = proposal.width, width.isFinite else { return nil }
    return stack.systemLayoutSizeFitting(CGSize(width: width, height: 0),
      withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
  }
}
#endif

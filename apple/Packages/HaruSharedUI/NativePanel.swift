import Foundation
#if os(macOS)
  import AppKit
  typealias NativePanelStack = NSStackView
  private typealias PanelLabel = NSTextField
  private typealias PanelButton = NSButton
  private typealias PanelSwitch = NSSwitch
  private typealias PanelSegments = NSSegmentedControl
#else
  import UIKit
  typealias NativePanelStack = UIStackView
  private typealias PanelLabel = UILabel
  private typealias PanelButton = UIButton
  private typealias PanelSwitch = UISwitch
  private typealias PanelSegments = UISegmentedControl
#endif

/// Reconcile the rows in place so changing a value doesn't replace the focused control.
struct NativePanel {
  enum Row {
    case flag(String, Bool, (Bool) -> Void)
    case action(String, () -> Void)
    case segments(String, [String], Int, (Int) -> Void)

    var title: String {
      switch self {
      case .flag(let name, _, _), .action(let name, _), .segments(let name, _, _, _): name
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
  init(_ title: String, isOn: Bool, onChange: @escaping (Bool) -> Void) {
    rows = [.flag(title, isOn, onChange)]
  }
  init(_ title: String, action: @escaping () -> Void) {
    rows = [.action(title, action)]
  }

  @MainActor final class Coordinator: NSObject {
    private var controls: [ObjectIdentifier: Row] = [:]
    private var kinds: [Int] = []

    @objc private func changed(_ sender: NSObject) {
      guard let row = controls[ObjectIdentifier(sender)] else { return }
      switch row {
      case .action(_, let perform):
        perform()
      case .flag(_, _, let onChange):
        guard let toggle = sender as? PanelSwitch else { return }
        #if os(macOS)
          onChange(toggle.state == .on)
        #else
          onChange(toggle.isOn)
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

    func apply(_ rows: [Row], to stack: NativePanelStack, enabled: Bool = true) {
      let next = rows.map(\.kind)
      if kinds != next {
        kinds = next
        for view in stack.arrangedSubviews {
          stack.removeArrangedSubview(view)
          view.removeFromSuperview()
        }
        for row in rows {
          let line = NativePanelStack()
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
              label.font = HaruTypography.input
              label.textColor = HaruColors.textPrimary
            #else
              let label = UILabel()
              label.numberOfLines = 0
              label.font = HaruTypography.input
              label.textColor = HaruColors.textPrimary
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
              button.contentTintColor = HaruColors.textPrimary
            #else
              let button = UIButton(type: .system)
              button.contentHorizontalAlignment = .leading
              button.titleLabel?.font = HaruTypography.input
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
            control.addTarget(
              self,
              action: #selector(changed(_:)),
              for: control is UIButton ? .touchUpInside : .valueChanged
            )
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
        guard let line = view as? NativePanelStack, let control = line.arrangedSubviews.last else { continue }
        controls[ObjectIdentifier(control)] = row
        #if os(macOS)
          (control as? NSControl)?.isEnabled = enabled
          control.setAccessibilityLabel(row.title)
          switch row {
          case .flag(let name, let isOn, _):
            (line.arrangedSubviews.first as? PanelLabel)?.stringValue = name
            (control as? PanelSwitch)?.state = isOn ? .on : .off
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
          case .flag(let name, let isOn, _):
            (line.arrangedSubviews.first as? PanelLabel)?.text = name
            (control as? PanelSwitch)?.isOn = isOn
          case .action(let name, _):
            (control as? PanelButton)?.setTitle(name, for: .normal)
          case .segments(_, let titles, let index, _):
            guard let segments = control as? PanelSegments else { continue }
            if segments.numberOfSegments != titles.count {
              segments.removeAllSegments()
              for (i, title) in titles.enumerated() {
                segments.insertSegment(withTitle: title, at: i, animated: false)
              }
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

  @MainActor func makeView(enabled: Bool = true) -> NativePanelView {
    let view = NativePanelView()
    view.apply(rows, enabled: enabled)
    return view
  }
}

/// Native stack view that owns a `NativePanel.Coordinator` and reconciles rows in place.
@MainActor final class NativePanelView: NativePanelStack {
  let coordinator = NativePanel.Coordinator()

  init() {
    super.init(frame: .zero)
    #if os(macOS)
      orientation = .vertical
      alignment = .leading
      spacing = 6
    #else
      axis = .vertical
      spacing = 4
    #endif
  }

  #if os(macOS)
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
  #else
    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
  #endif

  func apply(_ rows: [NativePanel.Row], enabled: Bool = true) {
    coordinator.apply(rows, to: self, enabled: enabled)
  }

  func fittingSize(forWidth width: CGFloat) -> CGSize {
    #if os(macOS)
      setFrameSize(CGSize(width: width, height: frame.height))
      return CGSize(width: width, height: fittingSize.height)
    #else
      return systemLayoutSizeFitting(
        CGSize(width: width, height: 0),
        withHorizontalFittingPriority: .required,
        verticalFittingPriority: .fittingSizeLevel
      )
    #endif
  }
}

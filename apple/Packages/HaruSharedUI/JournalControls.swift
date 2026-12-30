#if JOURNAL
import SwiftUI
#if os(macOS)
import AppKit
private final class JournalDocument: NSView {
  override var isFlipped: Bool { true }
}
#else
import UIKit
#endif

/// Metadata scrolls horizontally. Place groups share a single vertical viewport.
struct JournalControls {
  struct Row {
    let choice: NativeChoice
    var help: String?
    var available = true
    var accessories: [NativeChoice] = []
  }
  struct Group {
    var heading: String?
    let rows: [Row]
  }
  let groups: [Group]
  var activate: ((Int, CGRect) -> Void)?
  var horizontal: Bool { activate != nil }

  #if os(macOS)
  typealias Scroll = NSScrollView
  typealias Heading = NSTextField
  #else
  typealias Scroll = UIScrollView
  typealias Heading = UILabel
  #endif

  @MainActor final class Surface: Scroll {
    #if os(macOS)
    private let canvas = JournalDocument()
    override func layout() { super.layout(); arrange(contentSize) }
    #else
    private let canvas = UIView()
    override func layoutSubviews() { super.layoutSubviews(); arrange(bounds.size) }
    #endif
    private var headings: [Heading] = []
    private var buttons: [NativeChoice.Button] = []
    private var horizontal = false
    private var rtl = false
    private enum Placement {
      case heading(y: CGFloat, height: CGFloat)
      case trigger(x: CGFloat, width: CGFloat)
      case result(y: CGFloat, height: CGFloat, reserved: CGFloat)
      case accessory(y: CGFloat, height: CGFloat, trailing: CGFloat, width: CGFloat)
    }
    private var frames: [Placement] = []
    private var extent = CGSize.zero

    override init(frame: CGRect) {
      super.init(frame: frame)
      #if os(macOS)
      drawsBackground = false
      autohidesScrollers = true
      documentView = canvas
      #else
      showsHorizontalScrollIndicator = false
      addSubview(canvas)
      #endif
    }
    required init?(coder: NSCoder) { nil }

    func update(_ model: JournalControls, enabled: Bool, rtl: Bool) {
      horizontal = model.horizontal
      self.rtl = rtl
      #if os(macOS)
      hasVerticalScroller = !horizontal
      #endif
      frames.removeAll(keepingCapacity: true)
      var headingIndex = 0, buttonIndex = 0
      var x: CGFloat = 0, y: CGFloat = 0
      var height: CGFloat = 0
      for group in model.groups where !group.rows.isEmpty {
        if let text = group.heading {
          if headingIndex == headings.count {
            #if os(macOS)
            let label = NSTextField(labelWithString: "")
            label.font = .systemFont(ofSize: 11, weight: .semibold)
            label.textColor = .secondaryLabelColor
            #else
            let label = UILabel()
            label.font = .preferredFont(forTextStyle: .caption1)
            label.adjustsFontForContentSizeCategory = true
            label.textColor = .secondaryLabel
            label.accessibilityTraits = .header
            #endif
            canvas.addSubview(label)
            headings.append(label)
          }
          let label = headings[headingIndex]
          #if os(macOS)
          label.stringValue = text
          #else
          label.text = text
          #endif
          let h = ceil(label.intrinsicContentSize.height)
          frames.append(.heading(y: y, height: h))
          y += h + 6
          headingIndex += 1
        }
        for row in group.rows {
          #if os(macOS)
          let side: CGFloat = 24
          var h: CGFloat = row.choice.subtitle == nil ? 24 : 36
          #else
          let side: CGFloat = 44
          var h: CGFloat = 44
          #endif
          let start = buttonIndex
          for (index, original) in ([row.choice] + row.accessories).enumerated() {
            var choice = original
            if buttonIndex == buttons.count {
              let button = choice.makeButton()
              canvas.addSubview(button)
              buttons.append(button)
            }
            let button = buttons[buttonIndex]
            if let activate = model.activate {
              choice.action = { [weak self, weak button] in
                guard let self, let button else { return }
                let frame = button.convert(button.bounds, to: self)
                activate(start, frame.offsetBy(dx: -self.bounds.minX, dy: -self.bounds.minY))
              }
            }
            choice.configure(button, enabled: enabled && row.available)
            #if os(macOS)
            button.toolTip = index == 0 ? row.help : choice.label
            let width = max(side, ceil(button.intrinsicContentSize.width) + 8)
            #else
            button.accessibilityHint = index == 0 ? row.help : nil
            let ideal = button.sizeThatFits(CGSize(width: 10000, height: 1000))
            let width = max(side, ceil(ideal.width))
            h = max(h, ceil(ideal.height))
            #endif
            let reserve = CGFloat(row.accessories.count) * (side + 2)
            if horizontal {
              frames.append(.trigger(x: x, width: width))
              x += width + 8
            } else if index == 0 {
              frames.append(.result(y: y, height: h, reserved: reserve))
            } else {
              let trailing = CGFloat(row.accessories.count - index) * (side + 2)
              frames.append(.accessory(y: y, height: h, trailing: trailing, width: side))
            }
            buttonIndex += 1
          }
          height = max(height, h)
          if !horizontal { y += h + 6 }
        }
      }
      while buttons.count > buttonIndex { buttons.removeLast().removeFromSuperview() }
      while headings.count > headingIndex { headings.removeLast().removeFromSuperview() }
      extent = CGSize(width: max(0, x - 8), height: horizontal ? height : max(0, y - 6))
      #if os(macOS)
      needsLayout = true
      #else
      setNeedsLayout()
      #endif
    }

    func measure(_ proposal: ProposedViewSize) -> CGSize {
      let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? (horizontal ? extent.width : 302)
      return CGSize(width: width, height: horizontal ? max(HaruMetrics.controlHeight, extent.height) : min(220, extent.height))
    }

    private func arrange(_ size: CGSize) {
      let width = max(size.width, extent.width)
      let content = CGSize(width: width, height: max(size.height, extent.height))
      if canvas.frame.size != content { canvas.frame.size = content }
      #if !os(macOS)
      if contentSize != content { contentSize = content }
      #endif
      var label = 0, button = 0
      for placement in frames {
        var rect: CGRect
        switch placement {
        case .heading(let y, let h):
          headings[label].frame = CGRect(x: 0, y: y, width: width, height: h)
          label += 1
          continue
        case .trigger(let x, let w):
          rect = CGRect(x: x, y: 0, width: w, height: size.height)
        case .result(let y, let h, let reserved):
          rect = CGRect(x: 0, y: y, width: max(0, width - reserved), height: h)
        case .accessory(let y, let h, let trailing, let w):
          rect = CGRect(x: width - trailing - w, y: y, width: w, height: h)
        }
        if rtl { rect.origin.x = width - rect.maxX }
        buttons[button].frame = rect
        button += 1
      }
    }
  }
}

#if os(macOS)
extension JournalControls: NSViewRepresentable {
  func makeNSView(context: Context) -> Surface { Surface(frame: .zero) }
  func updateNSView(_ view: Surface, context: Context) {
    view.update(self, enabled: context.environment.isEnabled, rtl: context.environment.layoutDirection == .rightToLeft)
  }
  func sizeThatFits(_ proposal: ProposedViewSize, nsView: Surface, context: Context) -> CGSize? { nsView.measure(proposal) }
}
#else
extension JournalControls: UIViewRepresentable {
  func makeUIView(context: Context) -> Surface { Surface(frame: .zero) }
  func updateUIView(_ view: Surface, context: Context) {
    view.update(self, enabled: context.environment.isEnabled, rtl: context.environment.layoutDirection == .rightToLeft)
  }
  func sizeThatFits(_ proposal: ProposedViewSize, uiView: Surface, context: Context) -> CGSize? { uiView.measure(proposal) }
}
#endif
#endif

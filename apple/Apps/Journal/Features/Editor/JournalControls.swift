#if JOURNAL
  #if os(macOS)
    import AppKit

    private final class JournalDocument: NSView {
      override var isFlipped: Bool { true }
    }
  #else
    import UIKit
  #endif

  /// Native metadata strip (horizontal) and place suggestion/attached list (vertical).
  struct JournalControls {
    struct Choice {
      struct Item {
        let title: String
        var symbol: String?
        var tint: HaruColors.Native?
        var checked = false
        var enabled = true
        var destructive = false
        var help: String?
        var group: String?
        let perform: () -> Void
      }

      let label: String
      let title: String
      var subtitle: String?
      var symbol: String?
      var tint: HaruColors.Native?
      var placeholder = false
      var expand = false
      var items: [Item] = []
      var action: (() -> Void)?
    }

    struct Row {
      let choice: Choice
      var help: String?
      var available = true
      var accessories: [Choice] = []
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

      final class Button: NSButton {
        var choice: Choice?
        private var tracking: NSTrackingArea?
        private var hovered = false

        override init(frame: NSRect) {
          super.init(frame: frame)
          isBordered = false
          target = self
          action = #selector(activate)
          font = .systemFont(ofSize: HaruMetrics.Menu.textSize)
          lineBreakMode = .byTruncatingTail
          setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }

        required init?(coder: NSCoder) { nil }

        override func updateTrackingAreas() {
          super.updateTrackingAreas()
          if let tracking { removeTrackingArea(tracking) }
          let area = NSTrackingArea(
            rect: .zero,
            options: [.inVisibleRect, .mouseEnteredAndExited, .activeInKeyWindow],
            owner: self,
            userInfo: nil
          )
          addTrackingArea(area)
          tracking = area
        }

        override func mouseEntered(with event: NSEvent) {
          hovered = true
          needsDisplay = true
          super.mouseEntered(with: event)
        }

        override func mouseExited(with event: NSEvent) {
          hovered = false
          needsDisplay = true
          super.mouseExited(with: event)
        }

        override func draw(_ dirtyRect: NSRect) {
          if isEnabled && (hovered || isHighlighted) {
            (isHighlighted ? HaruColors.surfacePressed : HaruColors.surfaceHover).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
          }
          super.draw(dirtyRect)
        }

        @objc func activate() {
          guard let choice, isEnabled else { return }
          if let action = choice.action {
            action()
            return
          }
          if !choice.items.isEmpty {
            let menu = makeMenu(for: choice)
            menu.popUp(
              positioning: nil,
              at: CGPoint(x: 0, y: isFlipped ? bounds.maxY : bounds.minY),
              in: self
            )
          }
        }

        private final class MenuAction: NSMenuItem {
          var performChoice: (() -> Void)?
          @objc func invoke() { performChoice?() }
        }

        private func makeMenu(for choice: Choice) -> NSMenu {
          let menu = NSMenu(title: choice.label)
          menu.autoenablesItems = false
          var previous: String?
          for option in choice.items {
            if previous != option.group {
              if !menu.items.isEmpty { menu.addItem(.separator()) }
              if let group = option.group, !group.isEmpty {
                menu.addItem(.sectionHeader(title: group))
              }
              previous = option.group
            }
            let item = MenuAction(
              title: option.title,
              action: #selector(MenuAction.invoke),
              keyEquivalent: ""
            )
            item.target = item
            item.performChoice = option.perform
            item.state = option.checked ? .on : .off
            item.isEnabled = option.enabled
            if option.destructive {
              item.attributedTitle = NSAttributedString(
                string: option.title,
                attributes: [.foregroundColor: HaruColors.destructive]
              )
            }
            item.toolTip = option.help
            item.image = Self.symbolImage(option.symbol, tint: option.tint)
            menu.addItem(item)
          }
          return menu
        }

        static func symbolImage(_ symbol: String?, tint: HaruColors.Native?) -> NSImage? {
          guard let symbol, let base = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) else {
            return nil
          }
          let config = NSImage.SymbolConfiguration(pointSize: HaruMetrics.Menu.iconSize, weight: .medium)
          if let tint {
            return base.withSymbolConfiguration(config.applying(.init(paletteColors: [tint])))
          }
          return base.withSymbolConfiguration(config)
        }

        func configure(_ choice: Choice, enabled: Bool) {
          self.choice = choice
          if isEnabled != enabled { isEnabled = enabled }
          if let subtitle = choice.subtitle {
            cell?.wraps = true
            let text = NSMutableAttributedString(
              string: choice.title,
              attributes: [
                .font: NSFont.systemFont(ofSize: 12),
                .foregroundColor: HaruColors.textPrimary,
              ]
            )
            text.append(
              NSAttributedString(
                string: "\n" + subtitle,
                attributes: [
                  .font: NSFont.systemFont(ofSize: 11),
                  .foregroundColor: HaruColors.textSecondary,
                ]
              )
            )
            attributedTitle = text
          } else {
            cell?.wraps = false
            lineBreakMode = .byTruncatingTail
            title = choice.title
          }
          image = Self.symbolImage(choice.symbol, tint: choice.tint)
          imagePosition = choice.title.isEmpty ? .imageOnly : image == nil ? .noImage : .imageLeading
          alignment = choice.title.isEmpty ? .center : .natural
          contentTintColor = choice.placeholder ? HaruColors.textSecondary : HaruColors.textPrimary
          setAccessibilityLabel(choice.label)
          setAccessibilityValue(choice.title)
          setAccessibilityRole(choice.items.isEmpty ? .button : .popUpButton)
        }
      }
    #else
      typealias Scroll = UIScrollView
      typealias Heading = UILabel

      final class Button: UIButton {
        var choice: Choice?
        private var invoke: (() -> Void)?

        override init(frame: CGRect) {
          super.init(frame: frame)
          addTarget(self, action: #selector(activate), for: .touchUpInside)
          setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }

        required init?(coder: NSCoder) { nil }

        @objc private func activate() {
          invoke?()
        }

        private static func symbolImage(_ symbol: String?, tint: HaruColors.Native?) -> UIImage? {
          guard let symbol, let base = UIImage(systemName: symbol) else { return nil }
          if let tint {
            return base.withTintColor(tint, renderingMode: .alwaysOriginal)
          }
          return base
        }

        func configure(_ choice: Choice, enabled: Bool) {
          self.choice = choice
          invoke = choice.action
          isEnabled = enabled
          var config = UIButton.Configuration.plain()
          config.title = choice.title
          config.subtitle = choice.subtitle
          config.subtitleLineBreakMode = .byTruncatingTail
          config.titleLineBreakMode = .byTruncatingTail
          config.image = Self.symbolImage(choice.symbol, tint: choice.tint)
          config.imagePadding = choice.title.isEmpty ? 0 : 6
          config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 6, bottom: 0, trailing: 6)
          config.baseForegroundColor = choice.placeholder ? HaruColors.textSecondary : HaruColors.textPrimary
          config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var result = incoming
            result.font = .preferredFont(forTextStyle: .callout)
            return result
          }
          configuration = config
          titleLabel?.numberOfLines = 1
          contentHorizontalAlignment = choice.title.isEmpty ? .center : .leading
          accessibilityLabel = choice.label
          accessibilityValue = choice.title

          if !choice.items.isEmpty {
            menu = UIMenu(
              title: choice.label,
              children: choice.items.map { item in
                UIAction(
                  title: item.title,
                  image: Self.symbolImage(item.symbol, tint: item.tint),
                  attributes: item.destructive ? [.destructive] : (item.enabled ? [] : [.disabled]),
                  state: item.checked ? .on : .off
                ) { _ in
                  item.perform()
                }
              }
            )
            showsMenuAsPrimaryAction = true
          } else {
            menu = nil
            showsMenuAsPrimaryAction = false
          }
        }
      }
    #endif

    @MainActor final class Surface: Scroll {
      #if os(macOS)
        private let canvas = JournalDocument()
        override func layout() {
          super.layout()
          arrange(contentSize)
        }
      #else
        private let canvas = UIView()
        override func layoutSubviews() {
          super.layoutSubviews()
          arrange(bounds.size)
        }
      #endif

      private var headings: [Heading] = []
      private var buttons: [Button] = []
      private var horizontal = false
      private var rtl = false

      private enum Placement {
        case heading(y: CGFloat, height: CGFloat)
        case trigger(x: CGFloat, width: CGFloat)
        case result(y: CGFloat, height: CGFloat, reserved: CGFloat)
        case accessory(y: CGFloat, height: CGFloat, trailing: CGFloat, width: CGFloat)
      }

      private var frames: [Placement] = []
      private(set) var extent = CGSize.zero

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

      var preferredHeight: CGFloat {
        horizontal ? max(HaruMetrics.controlHeight, extent.height) : min(220, extent.height)
      }

      #if os(macOS)
        override var intrinsicContentSize: NSSize {
          NSSize(
            width: horizontal ? extent.width : NSView.noIntrinsicMetric,
            height: preferredHeight
          )
        }
      #else
        override var intrinsicContentSize: CGSize {
          CGSize(
            width: UIView.noIntrinsicMetric,
            height: preferredHeight
          )
        }
      #endif

      func update(_ model: JournalControls, enabled: Bool, rtl: Bool) {
        horizontal = model.horizontal
        self.rtl = rtl
        #if os(macOS)
          hasVerticalScroller = !horizontal
          hasHorizontalScroller = horizontal
        #endif
        frames.removeAll(keepingCapacity: true)
        var headingIndex = 0
        var buttonIndex = 0
        var x: CGFloat = 0
        var y: CGFloat = 0
        var height: CGFloat = 0

        for group in model.groups where !group.rows.isEmpty {
          if let text = group.heading {
            if headingIndex == headings.count {
              #if os(macOS)
                let label = NSTextField(labelWithString: "")
                label.font = .systemFont(ofSize: 11, weight: .semibold)
                label.textColor = HaruColors.textSecondary
              #else
                let label = UILabel()
                label.font = .preferredFont(forTextStyle: .caption1)
                label.adjustsFontForContentSizeCategory = true
                label.textColor = HaruColors.textSecondary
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
                let button = Button(frame: .zero)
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
              button.configure(choice, enabled: enabled && row.available)
              #if os(macOS)
                button.toolTip = index == 0 ? row.help : choice.label
                let width = max(side, ceil(button.intrinsicContentSize.width) + 8)
              #else
                button.accessibilityHint = index == 0 ? row.help : nil
                let ideal = button.sizeThatFits(CGSize(width: 10_000, height: 1000))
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
        invalidateIntrinsicContentSize()
        #if os(macOS)
          needsLayout = true
          arrange(contentSize)
        #else
          setNeedsLayout()
          arrange(bounds.size)
        #endif
      }

      private func arrange(_ size: CGSize) {
        let width = max(size.width, extent.width)
        let content = CGSize(width: width, height: max(size.height, extent.height))
        if canvas.frame.size != content { canvas.frame = CGRect(origin: .zero, size: content) }
        #if !os(macOS)
          if contentSize != content { contentSize = content }
        #endif
        var label = 0
        var button = 0
        for placement in frames {
          var rect: CGRect
          switch placement {
          case .heading(let y, let h):
            headings[label].frame = CGRect(x: 0, y: y, width: width, height: h)
            label += 1
            continue
          case .trigger(let x, let w):
            rect = CGRect(x: x, y: 0, width: w, height: max(size.height, extent.height))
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
#endif

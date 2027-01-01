#if TASKS && os(iOS)
  import SwiftUI
  import UIKit

  /// One host for the entire row. Only an open editor needs a SwiftUI presenter.
  struct PhonePropertyStrip: View {
    let source: TaskInlineProperties
    @Binding var expanded: Bool
    @SwiftUI.State private var active: TaskLinePriority?
    @SwiftUI.State private var anchor = CGRect.zero

    var body: some View {
      let chips = source.propertyChips(showEmpty: expanded, properties: source.properties)
      Controls(items: descriptors(chips), active: active) { key, frame in
        if key == .add {
          expanded.toggle()
        } else {
          anchor = frame
          active = key
        }
      }
      .overlay(alignment: .topLeading) {
        if let active, let chip = chips.first(where: { $0.id == active }) {
          Editor(chip: chip, active: $active)
            .frame(width: anchor.width, height: anchor.height)
            .offset(x: anchor.minX, y: anchor.minY)
            .id(chip.id)
        }
      }
    }

    private struct Editor: View {
      let chip: PropertyControl
      @Binding var active: TaskLinePriority?
      @SwiftUI.State private var shown = false
      @SwiftUI.State private var id = UUID().uuidString
      var body: some View {
        Color.clear
          .haruAnchoredPopover(id: id, isPresented: $shown) { chip.content($shown) }
          .onAppear { shown = true }
          .onChange(of: shown) { if !shown && active == chip.id { active = nil } }
          .allowsHitTesting(false)
      }
    }

    fileprivate struct Item: Hashable {
      let key: TaskLinePriority
      let title: String
      let value: String?
      let text: String?
      let icon: String?
      var glyph: TaskPriorityGlyph? = nil
      let tint: Color
      var caption = false
    }

    private func descriptors(_ chips: [PropertyControl]) -> [Item] {
      var items = chips.map { chip in
        Item(
          key: chip.id, title: chip.title, value: chip.value,
          text: chip.value ?? (chip.iconOnlyWhenEmpty ? nil : chip.title), icon: chip.icon,
          glyph: chip.priorityGlyph, tint: chip.tint)
      }
      let row = source.row
      let properties = source.properties
      let w = source.w
      if source.inList {
        if properties.contains(.blocked), let condition = w.availability(for: row) {
          let title = condition.title
          items.append(
            Item(
              key: .blocked, title: title, value: nil, text: title, icon: condition.symbol,
              tint: HaruColors.statusWaiting, caption: true))
        }
        if w.isFlatSubtaskView, properties.contains(.parent), let id = row.parentID,
          let title = w.item(UUID(uuidString: id))?.name
        {
          items.append(
            Item(
              key: .parent, title: title, value: nil, text: title, icon: "arrow.turn.down.right",
              tint: .secondary, caption: true))
        }
        for detail in TaskRowDetail.resolve(row, properties: properties, grouping: w.filter.grouping, history: w.isHistory) {
          items.append(Item(key: .secondary, title: detail.key.title, value: detail.value,
            text: detail.value, icon: detail.icon, tint: .secondary, caption: true))
        }
        if properties.contains(.recurrence), row.recurrence != nil {
          items.append(Item(key: .secondary, title: TaskPropertyKey.recurrence.title, value: nil,
            text: nil, icon: "repeat", tint: .secondary, caption: true))
        }
        if properties.contains(.reminder), row.reminder != nil || row.placeAlert != nil {
          items.append(Item(key: .secondary, title: TaskPropertyKey.reminder.title, value: nil,
            text: nil, icon: row.placeAlert == nil ? "bell" : "location", tint: .secondary, caption: true))
        }
        if properties.contains(.created), let date = row.created {
          let short = Calendar.current.isDate(date, equalTo: .now, toGranularity: .year)
          let day =
            short
            ? date.formatted(.dateTime.month().day())
            : date.formatted(date: .abbreviated, time: .omitted)
          items.append(
            Item(
              key: .created, title: date.formatted(date: .long, time: .shortened), value: nil,
              text: String(localized: "Created \(day)"), icon: nil, tint: .secondary, caption: true)
          )
        }
      }
      if source.hasEmptyProperties {
        items.append(
          Item(
            key: .add,
            title: expanded
              ? String(localized: "Hide empty properties") : String(localized: "Add property"),
            value: nil, text: nil, icon: expanded ? "minus" : "plus",
            tint: expanded ? Kind.tasks.tint : .secondary))
      }
      return items
    }

    /// Reuse these controls directly in native cells without a SwiftUI host.
    static func configure(_ strip: Strip, source: TaskInlineProperties, expanded: Bool,
      active: TaskLinePriority?, environment: EnvironmentValues,
      action: @escaping (TaskLinePriority, CGRect) -> Void
    ) -> [PropertyControl] {
      let chips = source.propertyChips(showEmpty: expanded, properties: source.properties)
      let model = PhonePropertyStrip(source: source, expanded: .constant(expanded))
      Controls(items: model.descriptors(chips), active: active, action: action)
        .configure(strip, environment: environment)
      return chips
    }

    private struct Controls: UIViewRepresentable {
      let items: [Item]
      let active: TaskLinePriority?
      let action: (TaskLinePriority, CGRect) -> Void
      func makeUIView(context: Context) -> Strip { Strip() }
      func updateUIView(_ strip: Strip, context: Context) {
        configure(strip, environment: context.environment)
      }

      func configure(_ strip: Strip, environment env: EnvironmentValues) {
        strip.action = action
        strip.tooltip = env.haruTooltipCoordinator
        strip.isUserInteractionEnabled = env.isEnabled
        strip.alpha = env.isEnabled ? 1 : 0.55
        strip.semanticContentAttribute =
          env.layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
        while strip.buttons.count > items.count { strip.buttons.removeLast().removeFromSuperview() }
        for (index, item) in items.enumerated() {
          if index == strip.buttons.count {
            let button = Chip(frame: .zero)
            strip.buttons.append(button)
            strip.addSubview(button)
          }
          let button = strip.buttons[index]
          button.apply(item, traits: strip.traitCollection)
          button.isEnabled = env.isEnabled && !item.caption
          button.isSelected = item.key == active
        }
        strip.setNeedsLayout()
      }
      func sizeThatFits(_ proposal: ProposedViewSize, uiView: Strip, context: Context) -> CGSize? {
        uiView.arrange(proposal.width ?? .infinity, place: false)
      }
    }

    final class Strip: UIView {
      var action: ((TaskLinePriority, CGRect) -> Void)?
      weak var tooltip: TooltipCoordinator?
      fileprivate var buttons: [Chip] = []
      override func layoutSubviews() {
        super.layoutSubviews()
        _ = arrange(bounds.width, place: true)
      }
      func arrange(_ width: CGFloat, place: Bool) -> CGSize {
        var first = 0
        var y: CGFloat = 0
        var widest: CGFloat = 0
        while first < buttons.count {
          var last = first
          var x: CGFloat = 0
          var height: CGFloat = 0
          while last < buttons.count {
            let size = buttons[last].size
            let start = last == first ? 0 : x + 4
            if last > first && start + size.width > width { break }
            x = start + size.width
            height = max(height, size.height)
            last += 1
          }
          if first > 0 { y += 5 }
          if place {
            var offset: CGFloat = 0
            for i in first..<last {
              let size = buttons[i].size
              let left =
                effectiveUserInterfaceLayoutDirection == .rightToLeft
                ? width - offset - size.width : offset
              buttons[i].frame = CGRect(
                origin: CGPoint(x: left, y: y + (height - size.height) / 2), size: size)
              offset += size.width + 4
            }
          }
          widest = max(widest, x)
          y += height
          first = last
        }
        return CGSize(width: min(width, widest), height: y)
      }
    }

    fileprivate final class Chip: UIControl {
      private var item: Item?
      private var symbol: UIImage?
      private var text: NSAttributedString?
      private var font: UIFont?
      private var hovering = false
      var size: CGSize = .zero
      private var strip: Strip? { superview as? Strip }
      override var isSelected: Bool { didSet { if isSelected != oldValue { updateImage() } } }
      override var isHighlighted: Bool { didSet { updateImage() } }

      override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        isAccessibilityElement = true
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self,
          UITraitDisplayScale.self, UITraitLayoutDirection.self]) { (button: Chip, _: UITraitCollection) in
          button.updateImage()
        }
        addTarget(self, action: #selector(activate), for: .touchUpInside)
        if UIDevice.current.userInterfaceIdiom != .phone {
          addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
        }
      }
      required init?(coder: NSCoder) { nil }
      @objc private func activate() {
        guard isEnabled, let item, let strip else { return }
        var rect = frame
        if strip.effectiveUserInterfaceLayoutDirection == .rightToLeft {
          rect.origin.x = rect.maxX - strip.bounds.width
        }
        strip.action?(item.key, rect)
      }
      override func accessibilityActivate() -> Bool {
        guard isEnabled else { return false }
        activate()
        return true
      }
      @objc private func hover(_ recognizer: UIHoverGestureRecognizer) {
        guard let item else { return }
        let id = ObjectIdentifier(self)
        if recognizer.state == .began {
          hovering = true
          strip?.tooltip?.request(
            id: id, content: .init(title: item.title, description: item.value),
            anchorRect: convert(bounds, to: window))
        } else if recognizer.state == .ended || recognizer.state == .cancelled {
          hovering = false
          strip?.tooltip?.pointerExited(id: id)
        }
        updateImage()
      }
      override func willMove(toWindow newWindow: UIWindow?) {
        if newWindow == nil && hovering {
          strip?.tooltip?.invalidateTrigger(id: ObjectIdentifier(self))
          hovering = false
        }
        super.willMove(toWindow: newWindow)
      }

      func apply(_ next: Item, traits: UITraitCollection) {
        let style: UIFont.TextStyle = next.caption ? .caption1 : .callout
        let type = UIFont.preferredFont(forTextStyle: style, compatibleWith: traits)
        guard next != item || font != type else { return }
        item = next
        font = type
        accessibilityLabel = next.caption ? (next.text ?? next.title) : next.title
        accessibilityValue = next.value
        accessibilityTraits = next.caption ? .staticText : .button
        if next.key == .blocked && next.text == TaskAvailability.blocked.title {
          symbol = TaskBlockedGlyph.uiImage(size: 13, color: UIColor(next.tint))
        } else if let glyph = next.glyph {
          symbol = glyph.image(size: 14)
        } else {
          symbol = next.icon.flatMap {
            UIImage(systemName: $0, withConfiguration: UIImage.SymbolConfiguration(font: type))
          }
        }
        let color: UIColor = if next.key == .labels {
          UIColor { traits in
            UIColor(LabelAppearance.ink(next.tint, dark: traits.userInterfaceStyle == .dark,
              contrast: traits.accessibilityContrast == .high))
          }
        } else { next.caption ? UIColor(next.tint) : .secondaryLabel }
        text = next.text.map {
          NSAttributedString(string: $0, attributes: [.font: type, .foregroundColor: color])
        }
        let spacing: CGFloat = symbol != nil && text != nil ? (next.caption ? 8 : 4) : 0
        let width = (symbol?.size.width ?? 0) + spacing + ceil(text?.size().width ?? 0)
        if next.key == .add {
          size = CGSize(width: 24, height: 24)
        } else if next.caption {
          size = CGSize(
            width: next.key == .parent ? min(width, 140) : width, height: ceil(type.lineHeight))
        } else {
          size = CGSize(
            width: min(140, max(24, width + 12)), height: max(24, ceil(type.lineHeight)))
        }
        updateImage()
      }

      // Most cells have the same few status, priority and add controls.
      // Share immutable pixels, never the editor, row, or action.
      private struct Key: Hashable {
        let item: Item
        let font: UIFont
        let scale: CGFloat
        let dark, contrast, rtl, active: Bool
      }
      private static var images = [Key: CGImage]()
      private static var bytes = 0
      private func updateImage() {
        guard let item, let font, size.width > 0, size.height > 0 else { return }
        let traits = traitCollection
        let key = Key(item: item, font: font, scale: max(1, traits.displayScale),
          dark: traits.userInterfaceStyle == .dark, contrast: traits.accessibilityContrast == .high,
          rtl: effectiveUserInterfaceLayoutDirection == .rightToLeft,
          active: isSelected || isHighlighted || hovering)
        if let image = Self.images[key] { layer.contents = image; return }
        let format = UIGraphicsImageRendererFormat(for: traits)
        format.scale = key.scale
        let bounds = CGRect(origin: .zero, size: size)
        var result: CGImage?
        traits.performAsCurrent {
          result = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            self.paint(item, in: bounds)
          }.cgImage
        }
        guard let image = result else { return }
        let bytes = image.bytesPerRow * image.height
        if Self.bytes + bytes > 1_048_576 { Self.images.removeAll(); Self.bytes = 0 }
        if bytes <= 1_048_576 { Self.images[key] = image; Self.bytes += bytes }
        layer.contents = image
      }

      private func paint(_ item: Item, in bounds: CGRect) {
        if item.key == .labels {
          UIColor(item.tint).withAlphaComponent(LabelAppearance.opacity(
            dark: traitCollection.userInterfaceStyle == .dark, active: isHighlighted || hovering)).setFill()
          UIBezierPath(roundedRect: bounds, cornerRadius: 5).fill()
        } else if !item.caption {
          let capsule = UIBezierPath(
            roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerRadius: bounds.height / 2)
          if isSelected || isHighlighted || hovering {
            UIColor(HaruColors.primaryTone(opacity: 0.09)).setFill()
            capsule.fill()
          }
          UIColor(HaruColors.primaryTone(opacity: 0.12)).setStroke()
          capsule.stroke()
        }
        let inset: CGFloat = item.caption ? 0 : 6
        let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
        var start = inset
        if let symbol {
          let x =
            text == nil
            ? (bounds.width - symbol.size.width) / 2
            : rtl ? bounds.width - inset - symbol.size.width : inset
          symbol.withTintColor(UIColor(item.tint), renderingMode: .alwaysOriginal)
            .draw(at: CGPoint(x: x, y: (bounds.height - symbol.size.height) / 2))
          start += symbol.size.width + (item.caption ? 8 : 4)
        }
        if let text {
          let area = CGRect(
            x: rtl ? inset : start, y: (bounds.height - ceil(text.size().height)) / 2,
            width: max(0, bounds.width - inset - start), height: bounds.height)
          text.draw(
            with: area, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
        }
      }
    }
  }
#endif

#if os(macOS)
import AppKit
import SwiftUI

final class PaletteResultCell: NSView {
  override var isFlipped: Bool { true }
  override var wantsUpdateLayer: Bool { true }
  private let region = HoverRegion()
  private let token = UUID()
  private weak var tips: TooltipCoordinator?
  private var item: PaletteItem?
  private var heading: String?
  private var highlighted = false
  private var pressed: String?
  private var activate: ((PaletteItem) -> Void)?
  private var hover: ((String) -> Void)?
  private var compact = false
  private var contrast = false
  private var rtl = false
  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    region.navigation = true
    region.tooltip = true
    region.changed = { [weak self] inside in self?.pointer(inside) }
    region.cancel = { [weak self] in self?.cancelTip() }
    addSubview(region)
  }
  required init?(coder: NSCoder) { nil }

  func configure(item: PaletteItem?, heading: String?, highlighted: Bool, compact: Bool = false, environment: EnvironmentValues,
    hover: @escaping (String) -> Void, activate: @escaping (PaletteItem) -> Void) {
    if item?.id != self.item?.id { cancelTip(); pressed = nil }
    self.item = item
    self.heading = heading
    self.compact = compact
    self.highlighted = highlighted
    self.hover = hover
    self.activate = activate
    contrast = environment.colorSchemeContrast == .increased
    rtl = environment.layoutDirection == .rightToLeft
    tips = environment.haruTooltipCoordinator
    toolTip = nil
    region.isHidden = item == nil
    setAccessibilityElement(item != nil || heading != nil)
    setAccessibilityRole(item == nil ? .staticText : .button)
    setAccessibilitySelected(highlighted)
    let shortcut = item?.shortcut.map { HaruKeyboardShortcut(parsing: $0).accessibilityDescription }
    setAccessibilityLabel([heading, item?.title, item?.subtitle, item?.detail, shortcut].compactMap { $0 }.joined(separator: ", "))
    needsDisplay = true
    needsLayout = true
  }

  private var targetRect: CGRect { compact ? bounds : CGRect(x: 8, y: 0, width: max(0, bounds.width - 16), height: max(0, bounds.height - 2)) }
  override func layout() { super.layout(); region.frame = targetRect }
  override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if window !== newWindow { cancelTip(); pressed = nil }
    super.viewWillMove(toWindow: newWindow)
  }
  private func cancelTip() { haruInvalidateTooltip(id: token, coordinator: tips) }
  private func pointer(_ inside: Bool) {
    guard inside, let item else {
      haruExitTooltip(id: token, coordinator: tips)
      return
    }
    hover?(item.id)
    if !compact {
      _ = haruRequestTooltip(id: token, content: item.tooltip, in: targetRect, coordinator: tips)
    }
  }
  override func mouseDown(with event: NSEvent) {
    pressed = targetRect.contains(convert(event.locationInWindow, from: nil)) ? item?.id : nil
  }
  override func mouseUp(with event: NSEvent) {
    defer { pressed = nil }
    if let item, pressed == item.id, targetRect.contains(convert(event.locationInWindow, from: nil)) {
      activate?(item)
    }
  }
  override func accessibilityPerformPress() -> Bool {
    guard let item else { return false }
    activate?(item)
    return true
  }
  override func updateLayer() { updateTaskBacking { paint() } }
  override func draw(_ dirtyRect: NSRect) { paint() }

  private func paint() {
    func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
      CGRect(x: rtl ? bounds.width - x - width : x, y: y, width: max(0, width), height: height)
    }
    func text(_ value: String, _ size: CGFloat, _ color: NSColor, _ weight: NSFont.Weight = .regular) -> NSAttributedString {
      NSAttributedString(string: value, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color])
    }
    func label(_ value: NSAttributedString, _ x: CGFloat, _ center: CGFloat, _ limit: CGFloat) {
      let size = value.size()
      guard limit > 0 else { return }
      value.draw(with: rect(x, center - size.height/2, min(limit, ceil(size.width)), ceil(size.height)),
        options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
    if let heading {
      label(text(heading, 11, .secondaryLabelColor, .medium), 18, bounds.height - 12, bounds.width - 36)
      return
    }
    guard let item else {
      NSColor.separatorColor.withAlphaComponent(0.25).setFill()
      rect(16, bounds.midY - 1, bounds.width - 32, 0.5).fill()
      return
    }
    let area = targetRect
    if highlighted {
      let radius: CGFloat = compact ? HaruMetrics.Menu.rowRadius : 8
      let fill = compact ? NSColor(HaruColors.surfaceHover) : NSColor(HaruColors.primaryTone(opacity: 0.085))
      fill.setFill()
      NSBezierPath(roundedRect: area, xRadius: radius, yRadius: radius).fill()
    }
    let sub = item.subtitle?.isEmpty == false
    var start: CGFloat = compact ? HaruMetrics.Menu.rowInset : 18
    var end = bounds.width - start
    let danger = NSColor(HaruColors.destructive)
    if let glyph = item.taskPriorityGlyph {
      let side: CGFloat = compact ? HaruMetrics.Menu.iconSize : 18
      TaskGlyphImages.priority(glyph, size: side).draw(
        in: rect(start, (sub ? 17 : area.midY) - side / 2, side, side),
        from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
      start += compact ? HaruMetrics.Menu.iconColumn : 28
    }
    if let symbol = item.icon {
      let trailing = compact && (symbol == "checkmark" || symbol == "chevron.right")
      let tint: NSColor = trailing && symbol == "checkmark" ? NSColor(HaruColors.accent) : item.isDestructive ? danger : (highlighted ? .labelColor : .secondaryLabelColor)
      let config = NSImage.SymbolConfiguration(pointSize: compact ? HaruMetrics.Menu.accessorySize : 14, weight: .regular).applying(.init(paletteColors: [tint]))
      if let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config) {
        let size = icon.size
        let center = trailing ? end - HaruMetrics.Menu.iconSize / 2 : start + (compact ? HaruMetrics.Menu.iconSize / 2 : 9)
        icon.draw(in: rect(center - size.width/2, (sub ? 17 : area.midY) - size.height/2, size.width, size.height),
          from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
      }
      if trailing { end -= HaruMetrics.Menu.iconColumn }
      else { start += compact ? HaruMetrics.Menu.iconColumn : 28 }
    }
    if let shortcut = item.shortcut, !shortcut.isEmpty {
      for token in HaruKeyboardShortcut(parsing: shortcut).tokens.reversed() {
        let joiner = token.lowercased() == "then" || token == "/"
        let title = text(token, joiner ? 10.5 : 11, NSColor(joiner ? HaruColors.textTertiary : HaruColors.textSecondary),
          joiner ? .regular : .medium)
        let width = joiner ? title.size().width + 2 : max(18, title.size().width + (token.count == 1 ? 9 : 11))
        end -= width
        if !joiner {
          let path = NSBezierPath(roundedRect: rect(end, area.midY - 8.5, width, 17).insetBy(dx: 0.4, dy: 0.4),
            xRadius: 3.5, yRadius: 3.5)
          NSColor(HaruColors.surfaceKeycap).setFill()
          path.fill()
          path.lineWidth = contrast ? 1 : 0.75
          NSColor(contrast ? HaruColors.borderStrong : HaruColors.borderSubtle).setStroke()
          path.stroke()
        }
        label(title, end + (width - title.size().width)/2, area.midY, width)
        end -= 2
      }
      end -= 8
    }
    if let detail = item.detail, !detail.isEmpty {
      let value = text(detail, 11.5, .tertiaryLabelColor)
      let width = min(ceil(value.size().width), max(0, (end-start)*0.45))
      end -= width
      label(value, end, area.midY, width)
      end -= 10
    }
    let more = item.kind == .showAllSearch
    let color: NSColor = item.isDestructive ? danger : (more ? .secondaryLabelColor : .labelColor)
    label(text(item.title, compact ? HaruMetrics.Menu.textSize : 13.5, color, more ? .medium : .regular), start, sub ? 16 : area.midY, end-start)
    if sub, let subtitle = item.subtitle { label(text(subtitle, 11.5, .secondaryLabelColor), start, 33, end-start) }
  }
}
#elseif os(iOS)
import UIKit
import SwiftUI

final class PaletteResultCell: UITableViewCell {
  private let symbol = UIImageView()
  private let name = UILabel()
  private let subtitle = UILabel()
  private let detail = UILabel()
  private let labels = UIStackView()
  private let row = UIStackView()
  private var item: PaletteItem?
  private weak var tips: TooltipCoordinator?
  private let token = UUID()

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    name.font = .preferredFont(forTextStyle: .body)
    subtitle.font = .preferredFont(forTextStyle: .caption1)
    detail.font = subtitle.font
    subtitle.numberOfLines = 2
    subtitle.textColor = .secondaryLabel
    detail.textColor = .tertiaryLabel
    labels.axis = .vertical
    labels.spacing = 3
    for label in [name, subtitle, detail] { label.adjustsFontForContentSizeCategory = true }
    labels.addArrangedSubview(name)
    labels.addArrangedSubview(subtitle)
    symbol.contentMode = .center
    row.spacing = 12
    row.addArrangedSubview(symbol)
    row.addArrangedSubview(labels)
    row.addArrangedSubview(detail)
    detail.setContentHuggingPriority(.required, for: .horizontal)
    detail.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
    name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    subtitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    row.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(row)
    let margins = contentView.layoutMarginsGuide
    let width = symbol.widthAnchor.constraint(equalToConstant: 22)
    width.priority = .defaultHigh
    NSLayoutConstraint.activate([width, row.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
      row.trailingAnchor.constraint(equalTo: margins.trailingAnchor), row.topAnchor.constraint(equalTo: margins.topAnchor),
      row.bottomAnchor.constraint(equalTo: margins.bottomAnchor), row.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)])
    isAccessibilityElement = true
    accessibilityTraits = .button
    addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
  }
  required init?(coder: NSCoder) { nil }

  func configure(_ item: PaletteItem, tips: TooltipCoordinator?) {
    self.item = item
    self.tips = tips
    name.text = item.title
    name.textColor = item.isDestructive ? UIColor(HaruColors.destructive) : .label
    subtitle.text = item.subtitle
    subtitle.isHidden = item.subtitle?.isEmpty != false
    row.alignment = subtitle.isHidden ? .center : .top
    detail.text = item.detail
    detail.isHidden = item.detail?.isEmpty != false
    if let glyph = item.taskPriorityGlyph {
      symbol.image = glyph.image()
      symbol.tintColor = UIColor(glyph.color)
    } else {
      symbol.image = item.icon.flatMap { UIImage(systemName: $0, withConfiguration: UIImage.SymbolConfiguration(pointSize: 16)) }
      symbol.tintColor = item.isDestructive ? UIColor(HaruColors.destructive) : .secondaryLabel
    }
    accessoryType = item.taskPriorityGlyph != nil && item.icon == "checkmark" ? .checkmark : .none
    symbol.isHidden = symbol.image == nil
    accessibilityLabel = [item.title, item.subtitle, item.detail].compactMap { $0 }.joined(separator: ", ")
  }
  override func prepareForReuse() {
    super.prepareForReuse()
    tips?.invalidateTrigger(id: token)
    item = nil
  }
  @objc private func hover(_ gesture: UIHoverGestureRecognizer) {
    if gesture.state == .began, let item {
      tips?.request(id: token, content: item.tooltip, anchorRect: convert(bounds, to: window))
    } else if gesture.state == .ended || gesture.state == .cancelled { tips?.pointerExited(id: token) }
  }
}
#endif

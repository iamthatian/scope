import SwiftUI
#if os(macOS)
import AppKit
typealias DateSurface = NSView
private typealias DateButton = NSButton
private typealias DateColor = NSColor
private typealias DateFont = NSFont
#else
import UIKit
typealias DateSurface = UIView
private typealias DateButton = UIButton
private typealias DateColor = UIColor
private typealias DateFont = UIFont
#endif

/// Reuse buttons by position. The date, accessibility text and action change
/// together when moving between months, even for adjacent-month cells.
struct CalendarButtons {
  enum HistoryMark {
    case missing, open, future, checked, amount(String)
  }

  struct Item {
    let title: String
    let label: String
    var value = ""
    var selected = false
    var current = false
    var outside = false
    var disabled = false
    var focused = false
    var interior = false
    var dots = 0
    var dotColor: Color?
    var history: HistoryMark?
    var hover: ((Bool) -> Void)?
    let action: () -> Void
  }

  let columns: Int
  let height: CGFloat
  let gap: CGFloat
  var weekdays: [String] = []
  var names: [String] = []
  let items: [Item]

  var total: CGFloat {
    let rows = (items.count + columns - 1) / columns
    return (weekdays.isEmpty ? 0 : 24) + CGFloat(rows) * height + CGFloat(max(0, rows - 1)) * gap
  }

  final class Grid: DateSurface {
    private var cells: [Cell] = []
    private var model: CalendarButtons?
    private var rtl = false

    func apply(_ model: CalendarButtons, accent: Color, fill: Color, enabled: Bool, rightToLeft: Bool) {
      self.model = model
      rtl = rightToLeft
      let count = model.weekdays.count + model.items.count
      while cells.count > count { cells.removeLast().removeFromSuperview() }
      while cells.count < count {
        let cell = Cell(frame: .zero)
        cell.install()
        addSubview(cell)
        cells.append(cell)
      }
      for (i, cell) in cells.enumerated() {
        let header = i < model.weekdays.count
        let item = header ? Item(title: model.weekdays[i],
          label: model.names.indices.contains(i) ? model.names[i] : model.weekdays[i], action: {})
          : model.items[i - model.weekdays.count]
        cell.configure(item, header: header, accent: accent, fill: fill, enabled: enabled)
      }
      arrange()
    }
    private func arrange() {
      guard let model else { return }
      let step = (bounds.width + model.gap) / CGFloat(model.columns)
      for (i, cell) in cells.enumerated() {
        let col = i % model.columns
        let x = CGFloat(rtl ? model.columns - 1 - col : col) * step
        let header = i < model.weekdays.count
        let row = (i - model.weekdays.count) / model.columns
        let y = header ? 0 : (model.weekdays.isEmpty ? 0 : 24) + CGFloat(row) * (model.height + model.gap)
        cell.frame = CGRect(x: x, y: y, width: max(0, step - model.gap), height: header ? 20 : model.height)
      }
    }
    #if os(macOS)
    override var isFlipped: Bool { true }
    override func layout() { super.layout(); arrange() }
    #else
    override func layoutSubviews() { super.layoutSubviews(); arrange() }
    #endif
  }

  private final class Cell: DateButton {
    private var item: Item?
    private var header = false
    private var accent = Color.accentColor
    private var fill = Color.accentColor
    private var hovering = false
    #if os(macOS)
    override var isFlipped: Bool { true }
    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true; item?.hover?(true) }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true; item?.hover?(false) }
    #endif

    func install() {
      #if os(macOS)
      isBordered = false
      focusRingType = .none
      target = self
      action = #selector(choose)
      addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited],
        owner: self, userInfo: nil))
      #else
      isOpaque = false
      contentMode = .redraw
      addTarget(self, action: #selector(choose), for: .touchUpInside)
      #endif
    }
    @objc private func choose() { if isEnabled, !header { item?.action() } }

    func configure(_ item: Item, header: Bool, accent: Color, fill: Color, enabled: Bool) {
      self.item = item
      self.header = header
      self.accent = accent
      self.fill = fill
      isEnabled = !header && !item.disabled && enabled
      #if os(macOS)
      setAccessibilityRole(header ? .staticText : .button)
      setAccessibilityLabel(item.label)
      setAccessibilityValue(item.value)
      setAccessibilitySelected(item.selected)
      toolTip = header ? nil : item.label
      needsDisplay = true
      #else
      isAccessibilityElement = true
      accessibilityLabel = item.label
      accessibilityValue = item.value
      accessibilityTraits = header ? [.staticText, .header] : .button
      if item.selected { accessibilityTraits.insert(.selected) }
      if item.disabled { accessibilityTraits.insert(.notEnabled) }
      setNeedsDisplay()
      #endif
    }

    private func drawHistory(_ mark: HistoryMark, item: Item, context: CGContext) {
      let muted = HaruColors.textSecondary.opacity(item.disabled ? 0.5 : 1)
      let center = CGPoint(x: bounds.midX, y: bounds.height * 0.68)
      func caption(_ string: String, at y: CGFloat, color: Color) {
        var size: CGFloat = 12
        var text: NSAttributedString {
          NSAttributedString(string: string, attributes: [
            .font: DateFont.monospacedDigitSystemFont(ofSize: size, weight: .medium),
            .foregroundColor: DateColor(color)
          ])
        }
        if text.size().width > bounds.width - 2 {
          size = max(8, size * (bounds.width - 2) / text.size().width)
        }
        let label = text
        label.draw(at: CGPoint(x: bounds.midX - label.size().width / 2, y: y - label.size().height / 2))
      }
      if !item.disabled && (hovering || isHighlighted) {
        context.setFillColor(DateColor(HaruColors.surfaceHover).cgColor)
        context.addPath(CGPath(roundedRect: bounds, cornerWidth: 6, cornerHeight: 6, transform: nil))
        context.fillPath()
      }
      caption(item.title, at: 9, color: item.current ? accent : muted)
      let circle = CGRect(x: center.x - 8, y: center.y - 8, width: 16, height: 16)
      switch mark {
      case .missing: caption("–", at: center.y, color: muted)
      case .amount(let value): caption(value, at: center.y, color: accent)
      case .open, .future:
        context.setStrokeColor(DateColor(muted).cgColor)
        context.setLineWidth(1.4)
        if case .future = mark { context.setLineDash(phase: 0, lengths: [2, 2]) }
        context.strokeEllipse(in: circle)
      case .checked:
        context.setFillColor(DateColor(fill).cgColor)
        context.fillEllipse(in: circle)
        context.setStrokeColor(DateColor(HaruColors.onPrimaryAction).cgColor)
        context.setLineWidth(1.6)
        context.setLineCap(.round)
        context.move(to: CGPoint(x: center.x - 3.5, y: center.y))
        context.addLine(to: CGPoint(x: center.x - 1, y: center.y + 3))
        context.addLine(to: CGPoint(x: center.x + 4, y: center.y - 3))
        context.strokePath()
      }
    }

    override func draw(_ rect: CGRect) {
      guard let item else { return }
      #if os(macOS)
      guard let context = NSGraphicsContext.current?.cgContext else { return }
      let size: CGFloat = header ? 11 : 13
      #else
      guard let context = UIGraphicsGetCurrentContext() else { return }
      let size: CGFloat = header ? 12.5 : 16
      #endif
      if let mark = item.history { drawHistory(mark, item: item, context: context); return }
      let foreground: Color
      if header { foreground = HaruColors.textTertiary }
      else if item.disabled { foreground = HaruColors.textTertiary.opacity(0.45) }
      else if item.selected { foreground = HaruColors.onPrimaryAction }
      else if item.current { foreground = accent }
      else { foreground = item.outside ? HaruColors.textTertiary : HaruColors.textPrimary }
      if !header && !item.disabled {
        let radius = HaruCalendarMetrics.selectionRadius
        let shape = CGPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), cornerWidth: radius, cornerHeight: radius, transform: nil)
        let color = item.selected ? fill : item.interior ? accent.opacity(0.14)
          : hovering || isHighlighted ? HaruColors.surfaceHover : item.current ? accent.opacity(0.10) : Color.clear
        context.setFillColor(DateColor(color).cgColor)
        context.addPath(shape)
        context.fillPath()
        if item.focused || (item.current && !item.selected) {
          context.setStrokeColor(DateColor(item.focused ? HaruColors.focusRing(accent: accent) : accent.opacity(0.45)).cgColor)
          context.setLineWidth(item.focused ? HaruMetrics.focusRingWidth : 1)
          context.addPath(shape)
          context.strokePath()
        }
      }
      let font = DateFont.monospacedDigitSystemFont(ofSize: size,
        weight: header || item.current || item.selected ? .medium : .regular)
      let text = NSAttributedString(string: item.title, attributes: [.font: font, .foregroundColor: DateColor(foreground)])
      let dot = HaruCalendarMetrics.decorationDotSize
      let y = bounds.midY - text.size().height / 2 - (item.dots > 0 ? (dot + 1.5) / 2 : 0)
      text.draw(at: CGPoint(x: bounds.midX - text.size().width / 2, y: y))
      guard item.dots > 0 else { return }
      let tint = item.selected ? HaruColors.onDarkSurfaceStrongText : item.disabled
        ? HaruColors.textTertiary.opacity(0.35) : item.dotColor ?? accent.opacity(item.outside ? 0.45 : 0.8)
      context.setFillColor(DateColor(tint).cgColor)
      let start = bounds.midX - (CGFloat(item.dots) * (dot + 2) - 2) / 2
      for index in 0..<item.dots {
        context.fillEllipse(in: CGRect(x: start + CGFloat(index) * (dot + 2), y: y + text.size().height + 1.5, width: dot, height: dot))
      }
    }
  }
}

#if os(macOS)
extension CalendarButtons: NSViewRepresentable {
  func makeNSView(context: Context) -> Grid { Grid(frame: .zero) }
  func updateNSView(_ view: Grid, context: Context) {
    let env = context.environment
    view.apply(self, accent: env.haruAccent, fill: env.haruPrimaryFill, enabled: env.isEnabled,
      rightToLeft: env.layoutDirection == .rightToLeft)
  }
}
#else
extension CalendarButtons: UIViewRepresentable {
  func makeUIView(context: Context) -> Grid { Grid(frame: .zero) }
  func updateUIView(_ view: Grid, context: Context) {
    let env = context.environment
    view.apply(self, accent: env.haruAccent, fill: env.haruPrimaryFill, enabled: env.isEnabled,
      rightToLeft: env.layoutDirection == .rightToLeft)
  }
}
#endif

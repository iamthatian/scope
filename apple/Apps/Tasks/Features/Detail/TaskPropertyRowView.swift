#if TASKS
import Foundation
#if os(macOS)
import AppKit
typealias TaskInspectorView = NSView
typealias TaskInspectorViewController = NSViewController
#else
import UIKit
typealias TaskInspectorView = UIView
typealias TaskInspectorViewController = UIViewController
#endif

/// Platform-neutral command descriptor used by inspector value menus.
struct TaskInspectorAction {
  let title: String
  var symbol: String?
  var tint: HaruColors.Native?
  var selected: Bool
  var enabled: Bool
  var destructive: Bool
  var help: String?
  var children: [TaskInspectorAction]
  var glyph: TaskPriorityGlyph?
  let run: () -> Void

  init(
    _ title: String,
    symbol: String? = nil,
    tint: HaruColors.Native? = nil,
    selected: Bool = false,
    enabled: Bool = true,
    destructive: Bool = false,
    help: String? = nil,
    children: [TaskInspectorAction] = [],
    glyph: TaskPriorityGlyph? = nil,
    run: @escaping () -> Void = {}
  ) {
    self.title = title
    self.symbol = symbol
    self.tint = tint
    self.selected = selected
    self.enabled = enabled
    self.destructive = destructive
    self.help = help
    self.children = children
    self.glyph = glyph
    self.run = run
  }
}

#if os(macOS)

/// Native AppKit value button for inspector property rows. A menu opens the
/// shared BoardPanel renderer; an action runs directly.
final class TaskInspectorButton: NSView {
  private let button: BoardButton
  private let menuActions: [TaskInspectorAction]?
  private let primaryAction: (() -> Void)?
  private let menuWidth: CGFloat
  private var panel: BoardPanel?

  init(
    title: String,
    label: String,
    symbol: String? = nil,
    tint: NSColor? = nil,
    destructive: Bool = false,
    enabled: Bool = true,
    glyph: TaskPriorityGlyph? = nil,
    menu: [TaskInspectorAction]? = nil,
    menuWidth: CGFloat = HaruMetrics.Menu.width,
    action: (() -> Void)? = nil
  ) {
    self.menuActions = menu
    self.primaryAction = action
    self.menuWidth = menuWidth
    button = BoardButton(title, symbol: symbol) {}
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    button.translatesAutoresizingMaskIntoConstraints = false
    if let glyph {
      button.image = TaskGlyphImages.priority(glyph, size: 13)
      button.imagePosition = .imageLeading
    }
    button.font = HaruTypography.compactControl
    button.contentTintColor = destructive ? HaruColors.validationError : (tint ?? HaruColors.textPrimary)
    button.focusRingType = .none
    button.setAccessibilityLabel(label)
    button.setAccessibilityValue(title)
    button.setAccessibilityRole(menu == nil ? .button : .popUpButton)
    button.isEnabled = enabled
    button.click = { [weak self] in self?.fire() }
    addSubview(button)
    NSLayoutConstraint.activate([
      button.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
      button.trailingAnchor.constraint(equalTo: trailingAnchor),
      button.topAnchor.constraint(equalTo: topAnchor),
      button.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
  }

  required init?(coder: NSCoder) { nil }

  override var intrinsicContentSize: NSSize {
    NSSize(width: NSView.noIntrinsicMetric, height: HaruMetrics.compactControlHeight)
  }

  private func fire() {
    if let menuActions, !menuActions.isEmpty {
      open(menuActions)
    } else {
      primaryAction?()
    }
  }

  private func open(_ actions: [TaskInspectorAction]) {
    let panel = BoardPanel(actions: Self.map(actions), width: menuWidth)
    panel.closed = { [weak self] in self?.panel = nil }
    self.panel = panel
    panel.show(from: button, rect: button.bounds)
  }

  private static func map(_ actions: [TaskInspectorAction]) -> [BoardAction] {
    actions.map { item in
      var action = BoardAction(
        item.title,
        item.symbol,
        symbolTint: item.tint,
        selected: item.selected,
        enabled: item.enabled,
        children: map(item.children),
        glyph: item.glyph,
        run: item.run
      )
      action.disabledReason = item.help
      return action
    }
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if window != nil, newWindow == nil, let panel {
      self.panel = nil
      panel.close()
    }
    super.viewWillMove(toWindow: newWindow)
  }
}

/// Fixed-size inspector accessory button (clear/remove/activity/overflow).
final class TaskInspectorIconButton: NSView {
  private let button: BoardButton
  private let menuActions: [TaskInspectorAction]?
  private let primaryAction: (() -> Void)?
  private var panel: BoardPanel?

  init(
    symbol: String,
    label: String,
    tint: NSColor? = HaruColors.textSecondary,
    enabled: Bool = true,
    menu: [TaskInspectorAction]? = nil,
    action: (() -> Void)? = nil
  ) {
    self.menuActions = menu
    self.primaryAction = action
    button = BoardButton("", symbol: symbol) {}
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    button.translatesAutoresizingMaskIntoConstraints = false
    if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
      .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12.5, weight: .medium))
    {
      button.image = image
      button.imagePosition = .imageOnly
    }
    button.contentTintColor = tint
    button.setAccessibilityLabel(label)
    button.setAccessibilityRole(menu == nil ? .button : .popUpButton)
    button.isEnabled = enabled
    button.click = { [weak self] in self?.fire() }
    addSubview(button)
    NSLayoutConstraint.activate([
      button.leadingAnchor.constraint(equalTo: leadingAnchor),
      button.trailingAnchor.constraint(equalTo: trailingAnchor),
      button.topAnchor.constraint(equalTo: topAnchor),
      button.bottomAnchor.constraint(equalTo: bottomAnchor),
      widthAnchor.constraint(equalToConstant: 24),
      heightAnchor.constraint(equalToConstant: 24),
    ])
  }

  required init?(coder: NSCoder) { nil }

  private func fire() {
    if let menuActions, !menuActions.isEmpty {
      let panel = BoardPanel(actions: Self.map(menuActions), width: HaruMetrics.Menu.width)
      panel.closed = { [weak self] in self?.panel = nil }
      self.panel = panel
      panel.show(from: button, rect: button.bounds)
    } else {
      primaryAction?()
    }
  }

  private static func map(_ actions: [TaskInspectorAction]) -> [BoardAction] {
    actions.map { item in
      var action = BoardAction(
        item.title,
        item.symbol,
        symbolTint: item.tint,
        selected: item.selected,
        enabled: item.enabled,
        children: map(item.children),
        glyph: item.glyph,
        run: item.run
      )
      action.disabledReason = item.help
      return action
    }
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if window != nil, newWindow == nil, let panel {
      self.panel = nil
      panel.close()
    }
    super.viewWillMove(toWindow: newWindow)
  }
}

/// Reusable aligned property row: fixed glyph and label columns, a flexible
/// value control, and an optional trailing accessory. Layout never depends on
/// concatenated whitespace.
final class TaskPropertyRowView: NSView {
  let glyphView = NSImageView()
  let labelView = NSTextField(labelWithString: "")
  let valueControl: NSView
  let trailingAccessory: NSView?

  private let rowHeight: CGFloat = HaruMetrics.TaskDetail.rowHeight
  private let labelWidth: CGFloat

  init(
    label: String,
    icon: String?,
    iconColor: NSColor = HaruColors.textSecondary,
    valueControl: NSView,
    trailingAccessory: NSView? = nil,
    labelWidth: CGFloat = HaruMetrics.propertyLabelWidth
  ) {
    self.valueControl = valueControl
    self.trailingAccessory = trailingAccessory
    self.labelWidth = max(0, labelWidth)
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false

    let hasGlyph = icon.map { !$0.isEmpty } ?? false
    glyphView.translatesAutoresizingMaskIntoConstraints = false
    if let icon, !icon.isEmpty {
      glyphView.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)?
        .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12.5, weight: .regular))
    }
    glyphView.contentTintColor = iconColor
    glyphView.imageScaling = .scaleProportionallyDown
    glyphView.imageAlignment = .alignCenter
    glyphView.setAccessibilityElement(false)
    glyphView.isHidden = !hasGlyph
    if hasGlyph { addSubview(glyphView) }

    labelView.translatesAutoresizingMaskIntoConstraints = false
    labelView.stringValue = label
    labelView.font = HaruTypography.propertyLabel
    labelView.textColor = HaruColors.textSecondary
    labelView.lineBreakMode = .byTruncatingTail
    labelView.maximumNumberOfLines = 1
    labelView.setContentHuggingPriority(.required, for: .horizontal)
    labelView.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
    labelView.isHidden = label.isEmpty || self.labelWidth == 0

    valueControl.translatesAutoresizingMaskIntoConstraints = false
    addSubview(valueControl)

    var constraints = [
      heightAnchor.constraint(equalToConstant: rowHeight),
      valueControl.topAnchor.constraint(equalTo: topAnchor, constant: 1),
      valueControl.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1),
    ]
    if hasGlyph {
      constraints += [
        glyphView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
        glyphView.centerYAnchor.constraint(equalTo: centerYAnchor),
        glyphView.widthAnchor.constraint(equalToConstant: HaruMetrics.TaskDetail.iconWidth),
        glyphView.heightAnchor.constraint(equalToConstant: HaruMetrics.TaskDetail.iconWidth),
      ]
    }

    if self.labelWidth > 0 {
      addSubview(labelView)
      if hasGlyph {
        constraints.append(
          labelView.leadingAnchor.constraint(equalTo: glyphView.trailingAnchor, constant: HaruMetrics.TaskDetail.propertyIconGap))
      } else {
        constraints.append(labelView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7))
      }
      constraints += [
        labelView.centerYAnchor.constraint(equalTo: centerYAnchor),
        labelView.widthAnchor.constraint(equalToConstant: self.labelWidth),
        valueControl.leadingAnchor.constraint(equalTo: labelView.trailingAnchor, constant: HaruMetrics.TaskDetail.propertyIconGap),
      ]
    } else if hasGlyph {
      constraints.append(valueControl.leadingAnchor.constraint(equalTo: glyphView.trailingAnchor, constant: HaruMetrics.TaskDetail.propertyIconGap))
    } else {
      constraints.append(valueControl.leadingAnchor.constraint(equalTo: leadingAnchor))
    }

    if let trailingAccessory {
      trailingAccessory.translatesAutoresizingMaskIntoConstraints = false
      addSubview(trailingAccessory)
      constraints += [
        trailingAccessory.trailingAnchor.constraint(equalTo: trailingAnchor),
        trailingAccessory.centerYAnchor.constraint(equalTo: centerYAnchor),
        valueControl.trailingAnchor.constraint(equalTo: trailingAccessory.leadingAnchor, constant: -4),
      ]
    } else {
      constraints.append(valueControl.trailingAnchor.constraint(equalTo: trailingAnchor))
    }

    NSLayoutConstraint.activate(constraints)
  }

  convenience init(
    label: String,
    icon: String,
    iconColor: NSColor = HaruColors.textSecondary,
    valueText: String,
    valueColor: NSColor = HaruColors.textPrimary,
    trailingAccessory: NSView? = nil,
    labelWidth: CGFloat = HaruMetrics.propertyLabelWidth
  ) {
    let field = NSTextField(labelWithString: valueText)
    field.font = HaruTypography.compactControl
    field.textColor = valueColor
    field.lineBreakMode = .byTruncatingTail
    field.maximumNumberOfLines = 1
    field.setContentHuggingPriority(.defaultLow, for: .horizontal)
    field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    self.init(
      label: label,
      icon: icon,
      iconColor: iconColor,
      valueControl: field,
      trailingAccessory: trailingAccessory,
      labelWidth: labelWidth
    )
  }

  required init?(coder: NSCoder) { nil }

  override var intrinsicContentSize: NSSize {
    NSSize(width: NSView.noIntrinsicMetric, height: rowHeight)
  }
}

#else

/// Native UIKit value button for inspector property rows.
final class TaskInspectorButton: UIButton {
  private var menuActions: [TaskInspectorAction] = []

  init(
    title: String,
    label: String,
    symbol: String? = nil,
    tint: UIColor? = nil,
    destructive: Bool = false,
    enabled: Bool = true,
    glyph: TaskPriorityGlyph? = nil,
    menu: [TaskInspectorAction]? = nil,
    menuWidth: CGFloat = HaruMetrics.Menu.width,
    action: (() -> Void)? = nil
  ) {
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    var config = UIButton.Configuration.plain()
    config.title = title
    if let glyph {
      config.image = glyph.image(size: 14).withTintColor(glyph.color, renderingMode: .alwaysOriginal)
    } else {
      config.image = symbol.flatMap { UIImage(systemName: $0) }
    }
    config.imagePadding = title.isEmpty ? 0 : 4
    config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0)
    config.baseForegroundColor = destructive ? .systemRed : (tint ?? HaruColors.textPrimary)
    config.titleLineBreakMode = .byTruncatingTail
    config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var value = incoming
      value.font = HaruTypography.compactControl
      return value
    }
    configuration = config
    contentHorizontalAlignment = .leading
    setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    accessibilityLabel = label
    accessibilityValue = title
    isEnabled = enabled
    heightAnchor.constraint(equalToConstant: HaruMetrics.compactControlHeight).isActive = true
    if let menu, !menu.isEmpty {
      menuActions = menu
      showsMenuAsPrimaryAction = true
      self.menu = Self.makeMenu(menu)
    } else if let action {
      addAction(UIAction { _ in action() }, for: .touchUpInside)
    }
  }

  required init?(coder: NSCoder) { nil }

  private static func image(_ symbol: String?, tint: HaruColors.Native?, glyph: TaskPriorityGlyph? = nil) -> UIImage? {
    if let glyph {
      return glyph.image().withTintColor(glyph.color, renderingMode: .alwaysOriginal)
    }
    guard let symbol, var image = UIImage(systemName: symbol) else { return nil }
    if let tint { image = image.withTintColor(tint, renderingMode: .alwaysOriginal) }
    return image
  }

  private static func makeMenu(_ actions: [TaskInspectorAction]) -> UIMenu {
    let elements: [UIMenuElement] = actions.map { item -> UIMenuElement in
      if !item.children.isEmpty {
        return UIMenu(
          title: item.title,
          image: image(item.symbol, tint: item.tint, glyph: item.glyph),
          children: makeMenu(item.children).children
        )
      }
      var attributes: UIMenuElement.Attributes = []
      if item.destructive { attributes.insert(.destructive) }
      if !item.enabled { attributes.insert(.disabled) }
      let action = UIAction(
        title: item.title,
        image: image(item.symbol, tint: item.tint, glyph: item.glyph),
        attributes: attributes,
        state: item.selected ? .on : .off
      ) { _ in item.run() }
      if let help = item.help { action.subtitle = help }
      return action
    }
    return UIMenu(children: elements)
  }
}

/// Fixed-size inspector accessory button (clear/remove/activity/overflow).
final class TaskInspectorIconButton: UIView {
  private let button: UIButton

  init(
    symbol: String,
    label: String,
    tint: UIColor? = HaruColors.textSecondary,
    enabled: Bool = true,
    menu: [TaskInspectorAction]? = nil,
    action: (() -> Void)? = nil
  ) {
    var config = UIButton.Configuration.plain()
    config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium))
    config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0)
    config.baseForegroundColor = tint ?? HaruColors.textPrimary
    button = UIButton(configuration: config)
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    button.translatesAutoresizingMaskIntoConstraints = false
    button.accessibilityLabel = label
    button.isEnabled = enabled
    if let menu, !menu.isEmpty {
      button.showsMenuAsPrimaryAction = true
      button.menu = Self.makeMenu(menu)
    } else if let action {
      button.addAction(UIAction { _ in action() }, for: .touchUpInside)
    }
    addSubview(button)
    NSLayoutConstraint.activate([
      button.leadingAnchor.constraint(equalTo: leadingAnchor),
      button.trailingAnchor.constraint(equalTo: trailingAnchor),
      button.topAnchor.constraint(equalTo: topAnchor),
      button.bottomAnchor.constraint(equalTo: bottomAnchor),
      widthAnchor.constraint(equalToConstant: 44),
      heightAnchor.constraint(equalToConstant: 44),
    ])
  }

  required init?(coder: NSCoder) { nil }

  private static func image(_ symbol: String?, tint: HaruColors.Native?, glyph: TaskPriorityGlyph? = nil) -> UIImage? {
    if let glyph {
      return glyph.image().withTintColor(glyph.color, renderingMode: .alwaysOriginal)
    }
    guard let symbol, var image = UIImage(systemName: symbol) else { return nil }
    if let tint { image = image.withTintColor(tint, renderingMode: .alwaysOriginal) }
    return image
  }

  private static func makeMenu(_ actions: [TaskInspectorAction]) -> UIMenu {
    let elements: [UIMenuElement] = actions.map { item -> UIMenuElement in
      if !item.children.isEmpty {
        return UIMenu(
          title: item.title,
          image: image(item.symbol, tint: item.tint, glyph: item.glyph),
          children: makeMenu(item.children).children
        )
      }
      var attributes: UIMenuElement.Attributes = []
      if item.destructive { attributes.insert(.destructive) }
      if !item.enabled { attributes.insert(.disabled) }
      let action = UIAction(
        title: item.title,
        image: image(item.symbol, tint: item.tint, glyph: item.glyph),
        attributes: attributes,
        state: item.selected ? .on : .off
      ) { _ in item.run() }
      if let help = item.help { action.subtitle = help }
      return action
    }
    return UIMenu(children: elements)
  }
}

/// Reusable aligned property row. UIKit stacks the glyph, fixed label column,
/// flexible value control and optional trailing accessory with Auto Layout.
final class TaskPropertyRowView: UIView {
  let glyphView = UIImageView()
  let labelView = UILabel()
  let valueControl: UIView
  let trailingAccessory: UIView?

  private let rowHeight = max(HaruMetrics.TaskDetail.rowHeight, HaruMetrics.compactControlHeight)

  init(
    label: String,
    icon: String,
    iconColor: UIColor = HaruColors.textSecondary,
    valueControl: UIView,
    trailingAccessory: UIView? = nil,
    labelWidth: CGFloat = HaruMetrics.propertyLabelWidth
  ) {
    self.valueControl = valueControl
    self.trailingAccessory = trailingAccessory
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false

    glyphView.translatesAutoresizingMaskIntoConstraints = false
    glyphView.image = UIImage(systemName: icon, withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .regular))
    glyphView.tintColor = iconColor
    glyphView.contentMode = .scaleAspectFit
    glyphView.isAccessibilityElement = false
    addSubview(glyphView)

    labelView.translatesAutoresizingMaskIntoConstraints = false
    labelView.text = label
    labelView.font = HaruTypography.propertyLabel
    labelView.adjustsFontForContentSizeCategory = true
    labelView.textColor = HaruColors.textSecondary
    labelView.lineBreakMode = .byTruncatingTail
    labelView.numberOfLines = 1
    labelView.setContentHuggingPriority(.required, for: .horizontal)
    labelView.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
    labelView.isHidden = label.isEmpty || labelWidth <= 0

    valueControl.translatesAutoresizingMaskIntoConstraints = false
    addSubview(valueControl)

    var constraints = [
      heightAnchor.constraint(greaterThanOrEqualToConstant: rowHeight),
      glyphView.leadingAnchor.constraint(equalTo: leadingAnchor),
      glyphView.centerYAnchor.constraint(equalTo: centerYAnchor),
      glyphView.widthAnchor.constraint(equalToConstant: HaruMetrics.TaskDetail.iconWidth),
      glyphView.heightAnchor.constraint(equalToConstant: HaruMetrics.TaskDetail.iconWidth),
      valueControl.topAnchor.constraint(equalTo: topAnchor),
      valueControl.bottomAnchor.constraint(equalTo: bottomAnchor),
    ]

    if labelWidth > 0 {
      addSubview(labelView)
      constraints += [
        labelView.leadingAnchor.constraint(equalTo: glyphView.trailingAnchor, constant: HaruMetrics.TaskDetail.propertyIconGap),
        labelView.centerYAnchor.constraint(equalTo: centerYAnchor),
        labelView.widthAnchor.constraint(equalToConstant: max(0, labelWidth)),
        valueControl.leadingAnchor.constraint(equalTo: labelView.trailingAnchor, constant: HaruMetrics.TaskDetail.propertyIconGap),
      ]
    } else {
      constraints.append(valueControl.leadingAnchor.constraint(equalTo: glyphView.trailingAnchor, constant: HaruMetrics.TaskDetail.propertyIconGap))
    }

    if let trailingAccessory {
      trailingAccessory.translatesAutoresizingMaskIntoConstraints = false
      addSubview(trailingAccessory)
      constraints += [
        trailingAccessory.trailingAnchor.constraint(equalTo: trailingAnchor),
        trailingAccessory.centerYAnchor.constraint(equalTo: centerYAnchor),
        valueControl.trailingAnchor.constraint(equalTo: trailingAccessory.leadingAnchor, constant: -4),
      ]
    } else {
      constraints.append(valueControl.trailingAnchor.constraint(equalTo: trailingAnchor))
    }

    NSLayoutConstraint.activate(constraints)
  }

  convenience init(
    label: String,
    icon: String,
    iconColor: UIColor = HaruColors.textSecondary,
    valueText: String,
    valueColor: UIColor = HaruColors.textPrimary,
    trailingAccessory: UIView? = nil,
    labelWidth: CGFloat = HaruMetrics.propertyLabelWidth
  ) {
    let field = UILabel()
    field.text = valueText
    field.font = HaruTypography.compactControl
    field.adjustsFontForContentSizeCategory = true
    field.textColor = valueColor
    field.lineBreakMode = .byTruncatingTail
    field.numberOfLines = 1
    field.setContentHuggingPriority(.defaultLow, for: .horizontal)
    field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    self.init(
      label: label,
      icon: icon,
      iconColor: iconColor,
      valueControl: field,
      trailingAccessory: trailingAccessory,
      labelWidth: labelWidth
    )
  }

  required init?(coder: NSCoder) { nil }
}

#endif

#if os(macOS)
final class TaskMetadataFooterView: NSView {
  private let dateLabel = NSTextField(labelWithString: "")
  private var renderedDay: Date?
  private var renderedShortYear: Bool?
  private var renderedHelp = ""

  init(created: Date?, accessories: [TaskInspectorIconButton]) {
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    dateLabel.font = HaruTypography.supporting
    dateLabel.textColor = HaruColors.textSecondary
    dateLabel.lineBreakMode = .byTruncatingTail
    dateLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    updateCreated(created)
    let spacer = NSView()
    spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
    var views: [NSView] = [dateLabel, spacer]
    views.append(contentsOf: accessories.map { $0 as NSView })
    let stack = NSStackView(views: views)
    stack.orientation = .horizontal
    stack.alignment = .centerY
    stack.spacing = 2
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    let height = accessories.isEmpty ? 18 : 24
    NSLayoutConstraint.activate([
      heightAnchor.constraint(equalToConstant: CGFloat(height)),
      stack.leadingAnchor.constraint(equalTo: leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor),
      stack.topAnchor.constraint(equalTo: topAnchor),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
  }

  func updateCreated(_ created: Date?) {
    dateLabel.isHidden = created == nil
    guard let created else { return }
    let calendar = Calendar.current
    let dayStart = calendar.startOfDay(for: created)
    let short = calendar.isDate(created, equalTo: .now, toGranularity: .year)
    if renderedDay != dayStart || renderedShortYear != short {
      renderedDay = dayStart
      renderedShortYear = short
      let day = short
        ? created.formatted(.dateTime.month().day())
        : created.formatted(date: .abbreviated, time: .omitted)
      let title = String(localized: "Created \(day)")
      if dateLabel.stringValue != title { dateLabel.stringValue = title }
    }
    let help = created.formatted(date: .long, time: .shortened)
    if renderedHelp != help {
      renderedHelp = help
      dateLabel.setAccessibilityHelp(help)
    }
  }

  required init?(coder: NSCoder) { nil }

  override var intrinsicContentSize: NSSize {
    NSSize(width: NSView.noIntrinsicMetric, height: 24)
  }
}
#else
final class TaskMetadataFooterView: UIView {
  private let dateLabel = UILabel()
  private var renderedDay: Date?
  private var renderedShortYear: Bool?
  private var renderedHelp = ""

  init(created: Date?, accessories: [TaskInspectorIconButton]) {
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    dateLabel.font = HaruTypography.supporting
    dateLabel.adjustsFontForContentSizeCategory = true
    dateLabel.textColor = HaruColors.textSecondary
    dateLabel.lineBreakMode = .byTruncatingTail
    dateLabel.numberOfLines = 1
    dateLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    updateCreated(created)
    let spacer = UIView()
    spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
    var views: [UIView] = [dateLabel, spacer]
    views.append(contentsOf: accessories.map { $0 as UIView })
    let stack = UIStackView(arrangedSubviews: views)
    stack.axis = .horizontal
    stack.alignment = .center
    stack.spacing = 2
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    let height: CGFloat = accessories.isEmpty ? 20 : HaruMetrics.compactControlHeight
    NSLayoutConstraint.activate([
      heightAnchor.constraint(equalToConstant: height),
      stack.leadingAnchor.constraint(equalTo: leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor),
      stack.topAnchor.constraint(equalTo: topAnchor),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
  }

  func updateCreated(_ created: Date?) {
    dateLabel.isHidden = created == nil
    guard let created else { return }
    let calendar = Calendar.current
    let dayStart = calendar.startOfDay(for: created)
    let short = calendar.isDate(created, equalTo: .now, toGranularity: .year)
    if renderedDay != dayStart || renderedShortYear != short {
      renderedDay = dayStart
      renderedShortYear = short
      let day = short
        ? created.formatted(.dateTime.month().day())
        : created.formatted(date: .abbreviated, time: .omitted)
      let title = String(localized: "Created \(day)")
      if dateLabel.text != title { dateLabel.text = title }
    }
    let help = created.formatted(date: .long, time: .shortened)
    if renderedHelp != help {
      renderedHelp = help
      dateLabel.accessibilityHint = help
    }
  }

  required init?(coder: NSCoder) { nil }
}
#endif


#if os(macOS)
final class TaskFocusClockView: NSView {
  private let timeLabel = NSTextField(labelWithString: "00:00")
  private let captionLabel = NSTextField(labelWithString: "")

  init() {
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    timeLabel.font = .monospacedDigitSystemFont(ofSize: 46, weight: .light)
    timeLabel.alignment = .center
    timeLabel.textColor = HaruColors.textPrimary
    captionLabel.font = .systemFont(ofSize: 12, weight: .regular)
    captionLabel.alignment = .center
    captionLabel.textColor = HaruColors.textSecondary
    let stack = NSStackView(views: [timeLabel, captionLabel])
    stack.orientation = .vertical
    stack.alignment = .centerX
    stack.spacing = 4
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      heightAnchor.constraint(equalToConstant: 84),
      stack.leadingAnchor.constraint(equalTo: leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor),
      stack.centerYAnchor.constraint(equalTo: centerYAnchor),
      timeLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
      captionLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
    ])
  }

  required init?(coder: NSCoder) { nil }

  func update(time: String, caption: String?) {
    timeLabel.stringValue = time
    captionLabel.stringValue = caption ?? ""
    captionLabel.isHidden = caption == nil
    timeLabel.setAccessibilityLabel(time)
  }
}
#else
final class TaskFocusClockView: UIView {
  private let timeLabel = UILabel()
  private let captionLabel = UILabel()

  init() {
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    timeLabel.font = .monospacedDigitSystemFont(ofSize: 46, weight: .light)
    timeLabel.adjustsFontForContentSizeCategory = true
    timeLabel.textAlignment = .center
    timeLabel.textColor = HaruColors.textPrimary
    timeLabel.text = "00:00"
    captionLabel.font = .preferredFont(forTextStyle: .caption1)
    captionLabel.adjustsFontForContentSizeCategory = true
    captionLabel.textAlignment = .center
    captionLabel.textColor = HaruColors.textSecondary
    let stack = UIStackView(arrangedSubviews: [timeLabel, captionLabel])
    stack.axis = .vertical
    stack.alignment = .center
    stack.spacing = 4
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      heightAnchor.constraint(equalToConstant: 88),
      stack.leadingAnchor.constraint(equalTo: leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor),
      stack.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
  }

  required init?(coder: NSCoder) { nil }

  func update(time: String, caption: String?) {
    timeLabel.text = time
    captionLabel.text = caption
    captionLabel.isHidden = caption == nil
    timeLabel.accessibilityLabel = time
  }
}
#endif

#if os(macOS)
func makeTaskInspectorValueLabel(_ text: String, color: NSColor = HaruColors.textPrimary) -> NSTextField {
  let field = NSTextField(labelWithString: text)
  field.font = HaruTypography.compactControl
  field.textColor = color
  field.lineBreakMode = .byTruncatingTail
  field.maximumNumberOfLines = 1
  field.setContentHuggingPriority(.defaultLow, for: .horizontal)
  field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
  return field
}
#else
func makeTaskInspectorValueLabel(_ text: String, color: UIColor = HaruColors.textPrimary) -> UILabel {
  let label = UILabel()
  label.text = text
  label.font = HaruTypography.compactControl
  label.adjustsFontForContentSizeCategory = true
  label.textColor = color
  label.lineBreakMode = .byTruncatingTail
  label.numberOfLines = 1
  label.setContentHuggingPriority(.defaultLow, for: .horizontal)
  label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
  return label
}
#endif

#if os(macOS)
func makeTaskInspectorNoteLabel(_ text: String) -> NSTextField {
  let field = NSTextField(wrappingLabelWithString: text)
  field.font = HaruTypography.supporting
  field.textColor = HaruColors.textSecondary
  field.isSelectable = true
  field.translatesAutoresizingMaskIntoConstraints = false
  return field
}
#else
func makeTaskInspectorNoteLabel(_ text: String) -> UILabel {
  let label = UILabel()
  label.text = text
  label.font = HaruTypography.supporting
  label.adjustsFontForContentSizeCategory = true
  label.textColor = HaruColors.textSecondary
  label.numberOfLines = 0
  label.translatesAutoresizingMaskIntoConstraints = false
  return label
}
#endif
#endif

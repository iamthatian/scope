import SwiftUI

extension EnvironmentValues {
  @Entry var nativeInspectorControls = false
}

/// Build a new menu when opened. Each action captures its domain ID so a
/// model refresh while tracking cannot redirect the choice to a different row.
struct NativeChoice {
  struct Item {
    let title: String
    var symbol: String?
    var priority: TaskPriorityGlyph?
    var tint: Color?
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
  var priority: TaskPriorityGlyph?
  var tint: Color?
  var placeholder = false
  var struck = false
  var expand = false
  var wraps = false
  var items: [Item] = []
  var action: (() -> Void)?
}

/// The checkmark shares the option's action so the entire row is clickable.
struct PopoverOption: View {
  let title: String
  var detail: String?
  var symbol: String?
  var priority: TaskPriorityGlyph?
  var tint: Color?
  let selected: Bool
  let accent: Color
  let action: () -> Void

  var body: some View {
    HStack(spacing: 0) {
      NativeChoice(label: title, title: title, subtitle: detail, symbol: symbol,
        priority: priority, tint: tint, expand: true, action: action)
      if selected {
        NativeChoice(label: title, title: "", symbol: "checkmark", tint: accent, action: action)
          .frame(width: 24).accessibilityHidden(true)
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(title)
    .accessibilityValue(detail ?? "")
    .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    .accessibilityAction(.default, action)
  }
}

struct PropertyTrigger: View {
  @Environment(\.nativeInspectorControls) private var native
  let action: () -> Void
  let label: () -> HaruSelectionTrigger
  var body: some View {
    if native {
      let value = label()
      NativeChoice(label: value.accessibilityTitle, title: value.valueTitle,
        symbol: value.systemImage ?? (value.dotColor == nil ? nil : "circle.fill"),
        priority: value.taskPriorityGlyph, tint: value.iconColor ?? value.dotColor,
        placeholder: value.isPlaceholder, expand: value.expand, action: action)
    } else {
      Button(action: action, label: label)
    }
  }
}

#if os(macOS)
import AppKit
extension NativeChoice: NSViewRepresentable {
  final class Button: NSButton {
    var choice: NativeChoice?
    @objc func activate() {
      guard let choice, isEnabled else { return }
      if let action = choice.action { action(); return }
      let menu = choice.makeMenu()
      menu.popUp(positioning: nil, at: CGPoint(x: 0, y: isFlipped ? bounds.maxY : bounds.minY), in: self)
    }
  }

  func makeMenu() -> NSMenu {
    let menu = NSMenu(title: label)
    menu.autoenablesItems = false
    var previous: String?
    for option in items {
      if previous != option.group {
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        if let group = option.group, !group.isEmpty { menu.addItem(.sectionHeader(title: group)) }
        previous = option.group
      }
      let item = MenuAction(title: option.title, action: #selector(MenuAction.invoke), keyEquivalent: "")
      item.target = item
      item.performChoice = option.perform
      item.state = option.checked ? .on : .off
      item.isEnabled = option.enabled
      if option.destructive {
        item.attributedTitle = NSAttributedString(string: option.title, attributes: [.foregroundColor: NSColor.systemRed])
      }
      item.toolTip = option.help
      item.image = NativeChoice.image(option.symbol, option.priority, option.tint)
      menu.addItem(item)
    }
    return menu
  }

  private final class MenuAction: NSMenuItem {
    var performChoice: (() -> Void)?
    @objc func invoke() { performChoice?() }
  }

  private static func image(_ symbol: String?, _ priority: TaskPriorityGlyph?, _ tint: Color?) -> NSImage? {
    if let priority { return TaskGlyphImages.priority(priority, size: HaruMetrics.Menu.iconSize) }
    guard let symbol, let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) else { return nil }
    if let tint {
      let config = NSImage.SymbolConfiguration(pointSize: HaruMetrics.Menu.iconSize, weight: .medium)
      return image.withSymbolConfiguration(config.applying(.init(paletteColors: [NSColor(tint)])))
    }
    return image
  }

  func makeNSView(context: Context) -> Button { makeButton() }

  func makeButton() -> Button {
    let button = Button(frame: .zero)
    button.isBordered = false
    button.target = button
    button.action = #selector(Button.activate)
    button.font = .systemFont(ofSize: HaruMetrics.Menu.textSize)
    button.lineBreakMode = .byTruncatingTail
    button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return button
  }

  func updateNSView(_ button: Button, context: Context) {
    configure(button, enabled: context.environment.isEnabled)
  }

  func configure(_ button: Button, enabled: Bool) {
    let previous = button.choice
    // Always replace actions and menu items, even when the face is identical.
    button.choice = self
    if button.isEnabled != enabled { button.isEnabled = enabled }
    if let previous, previous.title == title, previous.label == label,
      previous.subtitle == subtitle, previous.symbol == symbol, previous.priority == priority,
      previous.tint == tint, previous.placeholder == placeholder, previous.struck == struck,
      previous.wraps == wraps, previous.items.isEmpty == items.isEmpty { return }
    button.cell?.wraps = wraps
    button.lineBreakMode = wraps ? .byWordWrapping : .byTruncatingTail
    if let subtitle {
      button.cell?.wraps = true
      let label = NSMutableAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.labelColor])
      label.append(NSAttributedString(string: "\n" + subtitle, attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]))
      button.attributedTitle = label
    } else if struck {
      button.attributedTitle = NSAttributedString(string: title, attributes: [
        .font: button.font ?? NSFont.systemFont(ofSize: 12),
        .foregroundColor: NSColor.secondaryLabelColor,
        .strikethroughStyle: NSUnderlineStyle.single.rawValue
      ])
    } else { button.title = title }
    button.image = Self.image(symbol, priority, tint)
    button.imagePosition = title.isEmpty ? .imageOnly : button.image == nil ? .noImage : .imageLeading
    button.alignment = title.isEmpty ? .center : .natural
    button.contentTintColor = placeholder ? .secondaryLabelColor : .labelColor
    button.setAccessibilityLabel(label)
    button.setAccessibilityValue(title)
    button.setAccessibilityRole(items.isEmpty ? .button : .popUpButton)
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: Button, context: Context) -> CGSize? {
    let ideal = max(24, nsView.intrinsicContentSize.width + 8)
    let available = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? ideal
    if wraps, let font = nsView.font, available > 0 {
      let size = (title as NSString).boundingRect(
        with: CGSize(width: max(1, available - 10), height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
      return CGSize(width: available, height: max(24, ceil(size.height) + 6))
    }
    return CGSize(width: expand ? available : min(ideal, available), height: subtitle == nil ? 24 : 36)
  }
}
#else
import UIKit
extension NativeChoice: UIViewRepresentable {
  final class Button: UIButton {
    var invoke: (() -> Void)?
    @objc func activate() { invoke?() }
  }

  private func image(_ symbol: String?, _ priority: TaskPriorityGlyph?, _ tint: Color?) -> UIImage? {
    if let priority {
      return priority.image().withTintColor(UIColor(priority.color), renderingMode: .alwaysOriginal)
    }
    guard let symbol, let image = UIImage(systemName: symbol) else { return nil }
    if let tint { return image.withTintColor(UIColor(tint), renderingMode: .alwaysOriginal) }
    return image
  }

  func makeUIView(context: Context) -> Button { makeButton() }

  func makeButton() -> Button {
    let button = Button(frame: .zero)
    button.addTarget(button, action: #selector(Button.activate), for: .touchUpInside)
    button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return button
  }

  func updateUIView(_ button: Button, context: Context) {
    configure(button, enabled: context.environment.isEnabled)
  }

  func configure(_ button: Button, enabled: Bool) {
    button.invoke = action
    button.isEnabled = enabled
    var config = UIButton.Configuration.plain()
    if struck {
      var label = AttributedString(title)
      label.strikethroughStyle = .single
      config.attributedTitle = label
    } else { config.title = title }
    config.subtitle = subtitle
    config.subtitleLineBreakMode = .byTruncatingTail
    config.titleLineBreakMode = wraps ? .byWordWrapping : .byTruncatingTail
    config.image = image(symbol, priority, tint)
    config.imagePadding = title.isEmpty ? 0 : 6
    config.contentInsets = .init(top: 0, leading: 4, bottom: 0, trailing: 4)
    config.baseForegroundColor = placeholder ? .secondaryLabel : .label
    config.titleTextAttributesTransformer = .init { incoming in
      var result = incoming
      result.font = .preferredFont(forTextStyle: .callout)
      return result
    }
    button.configuration = config
    button.titleLabel?.numberOfLines = wraps ? 0 : 1
    button.contentHorizontalAlignment = title.isEmpty ? .center : .leading
    button.accessibilityLabel = label
    button.accessibilityValue = title
    button.setPrimaryChoices(menuSections())
  }

  static func submenu(_ title: String, symbol: String? = nil, children: [UIMenuElement]) -> UIMenuElement {
    UIMenu(title: title, image: symbol.flatMap { UIImage(systemName: $0) }, children: children)
  }

  func menuSections() -> [UIMenuElement] {
    var sections = [UIMenuElement]()
    var index = 0
    while index < items.count {
      let group = items[index].group
      var actions = [UIAction]()
      repeat {
        let option = items[index]
        let action = UIAction(title: option.title, image: image(option.symbol, option.priority, option.tint),
          attributes: option.enabled ? (option.destructive ? [.destructive] : []) : [.disabled], state: option.checked ? .on : .off) { _ in option.perform() }
        action.subtitle = option.help
        actions.append(action)
        index += 1
      } while index < items.count && items[index].group == group
      sections.append(UIMenu(title: group ?? "", options: .displayInline, children: actions))
    }
    return sections
  }

  func sizeThatFits(_ proposal: ProposedViewSize, uiView: Button, context: Context) -> CGSize? {
    let ideal = uiView.sizeThatFits(CGSize(width: 10000, height: 1000))
    let available = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? max(44, ideal.width)
    if wraps, let label = uiView.titleLabel, available > 0 {
      let size = label.sizeThatFits(CGSize(width: max(1, available - 8), height: .greatestFiniteMagnitude))
      return CGSize(width: available, height: max(44, ceil(size.height) + 8))
    }
    return CGSize(width: expand ? available : min(max(44, ideal.width), available), height: max(44, ideal.height))
  }
}

extension UIButton {
  func setPrimaryChoices(_ choices: [UIMenuElement], primary: Bool = true) {
    menu = choices.isEmpty ? nil : UIMenu(children: choices)
    showsMenuAsPrimaryAction = primary && !choices.isEmpty
  }
}
#endif

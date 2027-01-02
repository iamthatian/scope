#if TASKS || NOTES
#if os(macOS)
import AppKit

/// Native adaptive record-selection control for record lists and searchable pickers.
/// Keeps multiline titles, optional detail, symbols, keyboard focus and
/// accessibility semantics consistent on macOS.
final class RecordActionControl: NSButton {
  private var handler: (() -> Void)?
  private let titleText: String
  private let detailText: String?
  private let lineLimit: Int
  private let callout: Bool

  init(
    title: String,
    subtitle: String? = nil,
    lines: Int = 1,
    callout: Bool = false,
    symbol: String? = nil,
    action: @escaping () -> Void
  ) {
    titleText = title
    detailText = subtitle
    lineLimit = max(1, lines)
    self.callout = callout
    handler = action
    super.init(frame: .zero)
    isBordered = false
    alignment = .left
    setButtonType(.momentaryChange)
    focusRingType = .exterior
    refusesFirstResponder = false
    setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    let font = NSFont.systemFont(ofSize: callout ? 12 : 13)
    let attributed = NSMutableAttributedString(
      string: title,
      attributes: [.font: font, .foregroundColor: NSColor.labelColor])
    if let subtitle, !subtitle.isEmpty {
      attributed.append(
        NSAttributedString(
          string: "\n" + subtitle,
          attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]))
    }
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byTruncatingTail
    attributed.addAttribute(
      .paragraphStyle, value: paragraph,
      range: NSRange(location: 0, length: attributed.length))
    attributedTitle = attributed
    cell?.wraps = lineLimit > 1 || detailText != nil
    cell?.truncatesLastVisibleLine = true
    lineBreakMode = .byTruncatingTail
    if let symbol {
      image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      imagePosition = .imageLeading
    } else {
      imagePosition = .noImage
    }
    target = self
    self.action = #selector(invoke)
    setAccessibilityLabel(accessibilityText)
    setAccessibilityRole(.button)
  }
  required init?(coder: NSCoder) { nil }

  private var accessibilityText: String {
    guard let detailText, !detailText.isEmpty else { return titleText }
    return titleText + ", " + detailText
  }

  @objc private func invoke() {
    handler?()
  }
}
#elseif os(iOS)
import UIKit

/// Native adaptive record-selection control for record lists and searchable pickers.
/// Keeps multiline titles, optional detail, symbols, keyboard focus and
/// accessibility semantics consistent on iOS.
final class RecordActionControl: UIButton {
  private var handler: (() -> Void)?
  private let titleText: String
  private let detailText: String?
  private let lineLimit: Int

  init(
    title: String,
    subtitle: String? = nil,
    lines: Int = 1,
    callout: Bool = false,
    symbol: String? = nil,
    action: @escaping () -> Void
  ) {
    titleText = title
    detailText = subtitle
    lineLimit = max(1, lines)
    handler = action
    super.init(frame: .zero)
    var configuration = UIButton.Configuration.plain()
    configuration.title = title
    configuration.subtitle = subtitle
    configuration.image = symbol.flatMap { UIImage(systemName: $0) }
    configuration.imagePadding = symbol == nil ? 0 : 8
    configuration.imagePlacement = .leading
    configuration.titleAlignment = .leading
    configuration.titleLineBreakMode = .byTruncatingTail
    configuration.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0)
    configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var outgoing = incoming
      outgoing.font = UIFont.preferredFont(forTextStyle: callout ? .callout : .body)
      return outgoing
    }
    configuration.subtitleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var outgoing = incoming
      outgoing.font = UIFont.preferredFont(forTextStyle: .caption1)
      return outgoing
    }
    self.configuration = configuration
    contentHorizontalAlignment = .leading
    titleLabel?.numberOfLines = lineLimit
    titleLabel?.lineBreakMode = .byTruncatingTail
    titleLabel?.adjustsFontForContentSizeCategory = true
    addAction(UIAction { [weak self] _ in self?.handler?() }, for: .touchUpInside)
    accessibilityLabel = accessibilityText
    accessibilityTraits = .button
  }
  required init?(coder: NSCoder) { nil }

  private var accessibilityText: String {
    guard let detailText, !detailText.isEmpty else { return titleText }
    return titleText + ", " + detailText
  }
}
#endif
#endif

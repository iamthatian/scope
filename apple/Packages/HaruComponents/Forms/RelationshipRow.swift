import Foundation
#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Stable native controls for the destination, optional status and unlink action.
/// The caller owns the relationship and decides whether removal is allowed.
#if os(macOS)
  final class RelationshipRow: NSView {
    struct Action {
      let label: String
      let title: String
      var symbol: String?
      var tint: NSColor?
      var perform: (() -> Void)?
    }

    private let stack = NSStackView()
    private let openButton = RowButton()
    private let statusLabel = NSTextField(labelWithString: "")
    private let unlinkButton = RowButton()
    private var currentDestination: Action
    private var currentRemove: Action?
    private var currentAvailable: Bool
    private var currentBadge: String?
    private var currentRevealRemoval: Bool
    private var isControlEnabled = true

    private final class RowButton: NSButton {
      var onPress: (() -> Void)?
      var hovered = false { didSet { needsDisplay = true } }
      private var tracking: NSTrackingArea?

      override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        bezelStyle = .regularSquare
        imagePosition = .imageLeading
        lineBreakMode = .byTruncatingTail
        setButtonType(.momentaryChange)
        target = self
        action = #selector(pressed)
        wantsLayer = true
        layer?.cornerRadius = 6
      }

      required init?(coder: NSCoder) { nil }

      override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
          rect: bounds,
          options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
          owner: self,
          userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
      }

      override func mouseEntered(with event: NSEvent) {
        hovered = true
      }

      override func mouseExited(with event: NSEvent) {
        hovered = false
      }

      override func draw(_ dirtyRect: NSRect) {
        if hovered && isEnabled {
          HaruColors.primaryTone(opacity: 0.06).setFill()
          NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }
        super.draw(dirtyRect)
      }

      @objc private func pressed() {
        guard isEnabled else { return }
        onPress?()
      }
    }

    init(
      destination: Action,
      available: Bool = true,
      badge: String? = nil,
      remove: Action? = nil,
      revealRemoval: Bool = true
    ) {
      self.currentDestination = destination
      self.currentAvailable = available
      self.currentBadge = badge
      self.currentRemove = remove
      self.currentRevealRemoval = revealRemoval
      super.init(frame: .zero)
      setup()
      apply()
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize {
      let fitting = stack.fittingSize
      return NSSize(width: NSView.noIntrinsicMetric, height: max(24, fitting.height))
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      apply()
    }

    func update(
      destination: Action,
      available: Bool = true,
      badge: String? = nil,
      remove: Action? = nil,
      revealRemoval: Bool = true,
      enabled: Bool = true
    ) {
      currentDestination = destination
      currentAvailable = available
      currentBadge = badge
      currentRemove = remove
      currentRevealRemoval = revealRemoval
      isControlEnabled = enabled
      apply()
    }

    private func setup() {
      stack.orientation = .horizontal
      stack.alignment = .centerY
      stack.spacing = 6
      stack.detachesHiddenViews = true
      stack.translatesAutoresizingMaskIntoConstraints = false

      openButton.alignment = .left
      openButton.font = HaruTypography.compactControl
      openButton.setContentHuggingPriority(.defaultLow, for: .horizontal)
      openButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

      statusLabel.font = .systemFont(ofSize: 10)
      statusLabel.lineBreakMode = .byTruncatingTail
      statusLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)

      unlinkButton.imagePosition = .imageOnly
      unlinkButton.translatesAutoresizingMaskIntoConstraints = false
      unlinkButton.widthAnchor.constraint(equalToConstant: 24).isActive = true
      unlinkButton.heightAnchor.constraint(equalToConstant: 24).isActive = true

      stack.addArrangedSubview(openButton)
      stack.addArrangedSubview(statusLabel)
      stack.addArrangedSubview(unlinkButton)

      addSubview(stack)
      NSLayoutConstraint.activate([
        stack.leadingAnchor.constraint(equalTo: leadingAnchor),
        stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        stack.topAnchor.constraint(equalTo: topAnchor),
        stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        heightAnchor.constraint(greaterThanOrEqualToConstant: 24),
      ])
    }

    private func apply() {
      configure(openButton, with: currentDestination, enabled: isControlEnabled && currentAvailable)
      statusLabel.isHidden = currentBadge == nil
      statusLabel.stringValue = currentBadge ?? ""
      statusLabel.textColor =
        currentBadge == "Cycle" ? HaruColors.statusOverdue : HaruColors.textSecondary

      unlinkButton.isHidden = currentRemove == nil
      let visible = currentRevealRemoval && currentRemove != nil
      if let remove = currentRemove {
        configure(unlinkButton, with: remove, enabled: isControlEnabled && visible)
      } else {
        unlinkButton.onPress = nil
        unlinkButton.toolTip = nil
      }
      unlinkButton.alphaValue = visible ? 1 : 0
    }

    private func configure(_ button: RowButton, with action: Action, enabled: Bool) {
      button.isEnabled = enabled
      button.onPress = action.perform
      button.toolTip = action.label
      button.setAccessibilityLabel(action.label)
      button.title = action.title
      if let symbol = action.symbol,
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: action.label)
      {
        let tint = action.tint ?? HaruColors.textSecondary
        let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .regular)
          .applying(.init(paletteColors: [tint]))
        button.image = image.withSymbolConfiguration(config)
        button.imagePosition = action.title.isEmpty ? .imageOnly : .imageLeading
      } else {
        button.image = nil
        button.imagePosition = .noImage
      }
      if !action.title.isEmpty {
        let color = enabled ? HaruColors.textPrimary : HaruColors.textTertiary
        button.attributedTitle = NSAttributedString(
          string: action.title,
          attributes: [
            .font: HaruTypography.compactControl,
            .foregroundColor: color,
          ]
        )
      }
    }
  }
#else
  final class RelationshipRow: UIView {
    struct Action {
      let label: String
      let title: String
      var symbol: String?
      var tint: UIColor?
      var perform: (() -> Void)?
    }

    private let stack = UIStackView()
    private let openButton = UIButton(type: .system)
    private let statusLabel = UILabel()
    private let unlinkButton = UIButton(type: .system)
    private var currentDestination: Action
    private var currentRemove: Action?
    private var currentAvailable: Bool
    private var currentBadge: String?
    private var isControlEnabled = true

    init(
      destination: Action,
      available: Bool = true,
      badge: String? = nil,
      remove: Action? = nil,
      revealRemoval: Bool = true
    ) {
      self.currentDestination = destination
      self.currentAvailable = available
      self.currentBadge = badge
      self.currentRemove = remove
      super.init(frame: .zero)
      setup()
      apply()
    }

    required init?(coder: NSCoder) { nil }

    func update(
      destination: Action,
      available: Bool = true,
      badge: String? = nil,
      remove: Action? = nil,
      revealRemoval: Bool = true,
      enabled: Bool = true
    ) {
      currentDestination = destination
      currentAvailable = available
      currentBadge = badge
      currentRemove = remove
      isControlEnabled = enabled
      apply()
    }

    private func setup() {
      stack.axis = .horizontal
      stack.alignment = .center
      stack.spacing = 6
      stack.translatesAutoresizingMaskIntoConstraints = false

      openButton.contentHorizontalAlignment = .leading
      openButton.titleLabel?.lineBreakMode = .byTruncatingTail
      openButton.setContentHuggingPriority(.defaultLow, for: .horizontal)
      openButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      openButton.addTarget(self, action: #selector(openTapped), for: .touchUpInside)

      statusLabel.font = .preferredFont(forTextStyle: .caption2)
      statusLabel.adjustsFontForContentSizeCategory = true
      statusLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)

      unlinkButton.translatesAutoresizingMaskIntoConstraints = false
      let width = unlinkButton.widthAnchor.constraint(equalToConstant: 44)
      width.priority = .defaultHigh
      width.isActive = true
      unlinkButton.addTarget(self, action: #selector(unlinkTapped), for: .touchUpInside)

      stack.addArrangedSubview(openButton)
      stack.addArrangedSubview(statusLabel)
      stack.addArrangedSubview(unlinkButton)

      addSubview(stack)
      NSLayoutConstraint.activate([
        stack.leadingAnchor.constraint(equalTo: leadingAnchor),
        stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        stack.topAnchor.constraint(equalTo: topAnchor),
        stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
      ])
    }

    private func apply() {
      configure(openButton, with: currentDestination, enabled: isControlEnabled && currentAvailable)
      statusLabel.isHidden = currentBadge == nil
      statusLabel.text = currentBadge
      statusLabel.textColor =
        currentBadge == "Cycle" ? HaruColors.statusOverdue : HaruColors.textSecondary

      unlinkButton.isHidden = currentRemove == nil
      if let remove = currentRemove {
        configure(unlinkButton, with: remove, enabled: isControlEnabled)
      }
    }

    private func configure(_ button: UIButton, with action: Action, enabled: Bool) {
      var config = UIButton.Configuration.plain()
      config.title = action.title.isEmpty ? nil : action.title
      config.imagePadding = 6
      config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 6)
      config.baseForegroundColor = enabled ? HaruColors.textPrimary : HaruColors.textTertiary
      if let symbol = action.symbol {
        let imgConfig = UIImage.SymbolConfiguration(textStyle: .subheadline)
        let img = UIImage(systemName: symbol, withConfiguration: imgConfig)
        if let tint = action.tint {
          config.image = img?.withTintColor(tint, renderingMode: .alwaysOriginal)
        } else {
          config.image = img
        }
      }
      button.configuration = config
      button.isEnabled = enabled
      button.accessibilityLabel = action.label
    }

    @objc private func openTapped() {
      guard isControlEnabled && currentAvailable else { return }
      currentDestination.perform?()
    }

    @objc private func unlinkTapped() {
      guard isControlEnabled else { return }
      currentRemove?.perform?()
    }
  }
#endif

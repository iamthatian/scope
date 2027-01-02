#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

#if os(macOS)
  /// Dedicated native AppKit search input shared across search, popovers, reference pickers,
  /// tag pickers, and command palettes.
  final class HaruSearchField: NSView, NSTextFieldDelegate {
    var text: String {
      get { field.stringValue }
      set {
        if field.stringValue != newValue {
          field.stringValue = newValue
          updateAccessories()
        }
      }
    }
    var onChange: ((String) -> Void)?
    var onSubmit: (() -> Void)?
    var onEscape: (() -> Void)?
    var onMove: ((Int) -> Void)?

    private let variant: HaruInputVariant
    private let shortcutHint: String?
    private let field = NSTextField()
    private let iconView = NSImageView()
    private let clearButton = NSButton()
    private let hintLabel = NSTextField(labelWithString: "")
    private var tracking: NSTrackingArea?
    private var isHovered = false
    private var isFocused = false

    init(
      text: String = "",
      placeholder: String = "Search…",
      shortcutHint: String? = nil,
      variant: HaruInputVariant = .subtle,
      scale: HaruControlScale = .compact,
      onChange: ((String) -> Void)? = nil,
      onSubmit: (() -> Void)? = nil,
      onEscape: (() -> Void)? = nil,
      onMove: ((Int) -> Void)? = nil
    ) {
      self.variant = variant
      self.shortcutHint = shortcutHint
      self.onChange = onChange
      self.onSubmit = onSubmit
      self.onEscape = onEscape
      self.onMove = onMove
      super.init(frame: .zero)

      wantsLayer = true
      translatesAutoresizingMaskIntoConstraints = false

      let row = NSStackView()
      row.orientation = .horizontal
      row.alignment = .centerY
      row.spacing = HaruMetrics.iconTextSpacing
      row.translatesAutoresizingMaskIntoConstraints = false

      iconView.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
      iconView.symbolConfiguration = .init(pointSize: HaruMetrics.smallIconSize + 1, weight: .medium)
      iconView.contentTintColor = HaruColors.textTertiary
      row.addArrangedSubview(iconView)

      field.stringValue = text
      field.placeholderString = placeholder
      field.isBordered = false
      field.drawsBackground = false
      field.focusRingType = .none
      field.font = scale.font
      field.textColor = HaruColors.textPrimary
      field.delegate = self
      field.setAccessibilityLabel(placeholder)
      field.setContentHuggingPriority(.defaultLow, for: .horizontal)
      row.addArrangedSubview(field)

      clearButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Clear search")
      clearButton.isBordered = false
      clearButton.contentTintColor = HaruColors.textTertiary
      clearButton.target = self
      clearButton.action = #selector(clearText)
      row.addArrangedSubview(clearButton)

      if let shortcutHint {
        hintLabel.stringValue = shortcutHint
        hintLabel.font = .monospacedSystemFont(ofSize: HaruTypography.supporting.pointSize, weight: .regular)
        hintLabel.textColor = HaruColors.textTertiary
        hintLabel.wantsLayer = true
        hintLabel.layer?.cornerRadius = 4
        row.addArrangedSubview(hintLabel)
      }

      addSubview(row)
      NSLayoutConstraint.activate([
        heightAnchor.constraint(greaterThanOrEqualToConstant: scale.minHeight),
        row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: HaruMetrics.inputHorizontalPadding),
        row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -HaruMetrics.inputHorizontalPadding),
        row.centerYAnchor.constraint(equalTo: centerYAnchor),
      ])

      updateAccessories()
      refreshChrome()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func focus() {
      window?.makeFirstResponder(field)
    }

    @objc private func clearText() {
      field.stringValue = ""
      updateAccessories()
      onChange?("")
    }

    private func updateAccessories() {
      let empty = field.stringValue.isEmpty
      clearButton.isHidden = empty
      hintLabel.isHidden = shortcutHint == nil || !empty || isFocused
    }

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

    override func mouseEntered(with event: NSEvent) { isHovered = true; refreshChrome() }
    override func mouseExited(with event: NSEvent) { isHovered = false; refreshChrome() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); refreshChrome() }

    private func refreshChrome() {
      HaruInputChrome.apply(to: self, variant: variant, isFocused: isFocused, isHovered: isHovered)
      effectiveAppearance.performAsCurrentDrawingAppearance {
        hintLabel.layer?.backgroundColor = HaruColors.surfaceHover.cgColor
      }
    }

    func controlTextDidBeginEditing(_ obj: Notification) {
      isFocused = true
      updateAccessories()
      refreshChrome()
    }

    func controlTextDidEndEditing(_ obj: Notification) {
      isFocused = false
      updateAccessories()
      refreshChrome()
    }

    func controlTextDidChange(_ obj: Notification) {
      updateAccessories()
      onChange?(field.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
      guard !HaruIMEState.hasMarkedText else { return false }
      switch commandSelector {
      case #selector(NSResponder.insertNewline(_:)):
        onSubmit?()
        return true
      case #selector(NSResponder.cancelOperation(_:)):
        if let onEscape {
          onEscape()
          return true
        }
        return false
      case #selector(NSResponder.moveDown(_:)):
        if let onMove {
          onMove(1)
          return true
        }
        return false
      case #selector(NSResponder.moveUp(_:)):
        if let onMove {
          onMove(-1)
          return true
        }
        return false
      default:
        return false
      }
    }
  }
#else
  /// Dedicated native UIKit search input shared across search, popovers, reference pickers,
  /// tag pickers, and command palettes.
  final class HaruSearchField: UIView, UITextFieldDelegate {
    var text: String {
      get { field.text ?? "" }
      set {
        if field.text != newValue {
          field.text = newValue
          updateAccessories()
        }
      }
    }
    var onChange: ((String) -> Void)?
    var onSubmit: (() -> Void)?
    var onEscape: (() -> Void)?
    var onMove: ((Int) -> Void)?

    private let variant: HaruInputVariant
    private let shortcutHint: String?
    private let field = UITextField()
    private let iconView = UIImageView()
    private let clearButton = UIButton(type: .system)
    private let hintLabel = UILabel()
    private var hasFocus = false

    init(
      text: String = "",
      placeholder: String = "Search…",
      shortcutHint: String? = nil,
      variant: HaruInputVariant = .subtle,
      scale: HaruControlScale = .compact,
      onChange: ((String) -> Void)? = nil,
      onSubmit: (() -> Void)? = nil,
      onEscape: (() -> Void)? = nil,
      onMove: ((Int) -> Void)? = nil
    ) {
      self.variant = variant
      self.shortcutHint = shortcutHint
      self.onChange = onChange
      self.onSubmit = onSubmit
      self.onEscape = onEscape
      self.onMove = onMove
      super.init(frame: .zero)

      translatesAutoresizingMaskIntoConstraints = false

      let row = UIStackView()
      row.axis = .horizontal
      row.alignment = .center
      row.spacing = HaruMetrics.iconTextSpacing
      row.translatesAutoresizingMaskIntoConstraints = false

      let config = UIImage.SymbolConfiguration(pointSize: HaruMetrics.smallIconSize + 1, weight: .medium)
      iconView.image = UIImage(systemName: "magnifyingglass", withConfiguration: config)
      iconView.tintColor = HaruColors.textTertiary
      iconView.contentMode = .scaleAspectFit
      row.addArrangedSubview(iconView)

      field.text = text
      field.placeholder = placeholder
      field.font = scale.font
      field.textColor = HaruColors.textPrimary
      field.returnKeyType = .search
      field.delegate = self
      field.accessibilityLabel = placeholder
      field.addTarget(self, action: #selector(handleEditingChanged), for: .editingChanged)
      row.addArrangedSubview(field)

      clearButton.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
      clearButton.tintColor = HaruColors.textTertiary
      clearButton.accessibilityLabel = "Clear search"
      clearButton.addTarget(self, action: #selector(clearText), for: .touchUpInside)
      row.addArrangedSubview(clearButton)

      if let shortcutHint {
        hintLabel.text = shortcutHint
        hintLabel.font = .monospacedSystemFont(ofSize: HaruTypography.supporting.pointSize, weight: .regular)
        hintLabel.textColor = HaruColors.textTertiary
        hintLabel.backgroundColor = HaruColors.surfaceHover
        hintLabel.layer.cornerRadius = 4
        hintLabel.layer.masksToBounds = true
        row.addArrangedSubview(hintLabel)
      }

      addSubview(row)
      NSLayoutConstraint.activate([
        heightAnchor.constraint(greaterThanOrEqualToConstant: scale.minHeight),
        row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: HaruMetrics.inputHorizontalPadding),
        row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -HaruMetrics.inputHorizontalPadding),
        row.topAnchor.constraint(equalTo: topAnchor),
        row.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])

      updateAccessories()
      refreshChrome()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func focus() {
      field.becomeFirstResponder()
    }

    @objc private func handleEditingChanged() {
      updateAccessories()
      onChange?(field.text ?? "")
    }

    @objc private func clearText() {
      field.text = ""
      updateAccessories()
      onChange?("")
    }

    private func updateAccessories() {
      let empty = (field.text ?? "").isEmpty
      clearButton.isHidden = empty
      hintLabel.isHidden = shortcutHint == nil || !empty || hasFocus
    }

    private func refreshChrome() {
      HaruInputChrome.apply(to: self, variant: variant, isFocused: hasFocus)
    }

    func textFieldDidBeginEditing(_ textField: UITextField) {
      hasFocus = true
      updateAccessories()
      refreshChrome()
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
      hasFocus = false
      updateAccessories()
      refreshChrome()
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
      guard !HaruIMEState.hasMarkedText else { return true }
      onSubmit?()
      return true
    }
  }
#endif

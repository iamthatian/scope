import Foundation

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Cross-platform check for active IME composition (Korean, Japanese, Chinese, etc.).
/// Custom keyboard handlers (Return, Escape, arrow keys) must yield while marked text is active.
@MainActor
enum HaruIMEState {
  static var hasMarkedText: Bool {
    #if os(macOS)
      guard let responder = NSApp?.keyWindow?.firstResponder else { return false }
      if let client = responder as? NSTextInputClient {
        return client.hasMarkedText()
      }
      return false
    #else
      guard
        let scene = UIApplication.shared.connectedScenes
          .compactMap({ $0 as? UIWindowScene })
          .first(where: { $0.activationState == .foregroundActive }),
        let window = scene.windows.first(where: { $0.isKeyWindow }),
        let responder = window.haruFirstResponder()
      else { return false }
      if let textInput = responder as? UITextInput {
        return textInput.markedTextRange != nil
      }
      return false
    #endif
  }
}

#if !os(macOS)
  private extension UIView {
    func haruFirstResponder() -> UIResponder? {
      if isFirstResponder { return self }
      for subview in subviews {
        if let found = subview.haruFirstResponder() { return found }
      }
      return nil
    }
  }
#endif

// MARK: - HaruTextField

#if os(macOS)
  /// Native AppKit single-line text field with Haru chrome, leading icon, clear button, and validation.
  final class HaruTextField: NSView, NSTextFieldDelegate {
    var text: String {
      get { field.stringValue }
      set {
        if field.stringValue != newValue {
          field.stringValue = newValue
          updateClearButton()
        }
      }
    }
    var validation: HaruFieldValidation = .valid {
      didSet {
        messageView.validation = validation
        refreshChrome()
      }
    }
    var onChange: ((String) -> Void)?
    var onSubmit: (() -> Void)?

    private let variant: HaruInputVariant
    private let scale: HaruControlScale
    private let showClearButton: Bool
    private let leadingIconColor: NSColor?
    private let chromeView = NSView()
    private let field = NSTextField()
    private let iconView = NSImageView()
    private let clearButton = NSButton()
    private let messageView = HaruFieldMessage()
    private var tracking: NSTrackingArea?
    private var isHovered = false
    private var isFocused = false

    init(
      title: String,
      text: String = "",
      placeholder: String = "",
      variant: HaruInputVariant = .subtle,
      scale: HaruControlScale = .regular,
      leadingIcon: String? = nil,
      leadingIconColor: NSColor? = nil,
      showClearButton: Bool = false,
      validation: HaruFieldValidation = .valid,
      onChange: ((String) -> Void)? = nil,
      onSubmit: (() -> Void)? = nil
    ) {
      self.variant = variant
      self.scale = scale
      self.showClearButton = showClearButton
      self.leadingIconColor = leadingIconColor
      self.validation = validation
      self.onChange = onChange
      self.onSubmit = onSubmit
      super.init(frame: .zero)

      let root = NSStackView()
      root.orientation = .vertical
      root.alignment = .leading
      root.spacing = 5
      root.translatesAutoresizingMaskIntoConstraints = false

      chromeView.wantsLayer = true
      chromeView.translatesAutoresizingMaskIntoConstraints = false

      let row = NSStackView()
      row.orientation = .horizontal
      row.alignment = .centerY
      row.spacing = HaruMetrics.iconTextSpacing
      row.translatesAutoresizingMaskIntoConstraints = false

      if let leadingIcon {
        iconView.image = NSImage(systemSymbolName: leadingIcon, accessibilityDescription: nil)
        iconView.symbolConfiguration = .init(pointSize: HaruMetrics.iconSize, weight: .regular)
        row.addArrangedSubview(iconView)
      }

      field.stringValue = text
      field.placeholderString = placeholder.isEmpty ? title : placeholder
      field.isBordered = false
      field.drawsBackground = false
      field.focusRingType = .none
      field.font = scale.font
      field.textColor = HaruColors.textPrimary
      field.delegate = self
      field.setAccessibilityLabel(title)
      field.setContentHuggingPriority(.defaultLow, for: .horizontal)
      row.addArrangedSubview(field)

      if showClearButton {
        clearButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Clear \(title)")
        clearButton.isBordered = false
        clearButton.contentTintColor = HaruColors.textTertiary
        clearButton.target = self
        clearButton.action = #selector(clearText)
        clearButton.toolTip = String(localized: "Clear \(title)")
        row.addArrangedSubview(clearButton)
      }

      chromeView.addSubview(row)
      NSLayoutConstraint.activate([
        chromeView.heightAnchor.constraint(greaterThanOrEqualToConstant: scale.minHeight),
        row.leadingAnchor.constraint(equalTo: chromeView.leadingAnchor, constant: HaruMetrics.inputHorizontalPadding),
        row.trailingAnchor.constraint(equalTo: chromeView.trailingAnchor, constant: -HaruMetrics.inputHorizontalPadding),
        row.centerYAnchor.constraint(equalTo: chromeView.centerYAnchor),
      ])

      messageView.validation = validation
      root.addArrangedSubview(chromeView)
      root.addArrangedSubview(messageView)
      chromeView.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

      addSubview(root)
      NSLayoutConstraint.activate([
        root.leadingAnchor.constraint(equalTo: leadingAnchor),
        root.trailingAnchor.constraint(equalTo: trailingAnchor),
        root.topAnchor.constraint(equalTo: topAnchor),
        root.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])

      updateClearButton()
      refreshChrome()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func clearText() {
      field.stringValue = ""
      updateClearButton()
      onChange?("")
    }

    private func updateClearButton() {
      clearButton.isHidden = !showClearButton || field.stringValue.isEmpty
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
      HaruInputChrome.apply(
        to: chromeView,
        variant: variant,
        isEnabled: field.isEnabled,
        isFocused: isFocused,
        isHovered: isHovered,
        validation: validation
      )
      iconView.contentTintColor = leadingIconColor ?? (isFocused ? HaruColors.textPrimary : HaruColors.textTertiary)
    }

    func controlTextDidBeginEditing(_ obj: Notification) {
      isFocused = true
      refreshChrome()
    }

    func controlTextDidEndEditing(_ obj: Notification) {
      isFocused = false
      refreshChrome()
    }

    func controlTextDidChange(_ obj: Notification) {
      updateClearButton()
      onChange?(field.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
      if commandSelector == #selector(NSResponder.insertNewline(_:)) {
        guard !HaruIMEState.hasMarkedText else { return false }
        onSubmit?()
        return true
      }
      return false
    }
  }

  /// Native AppKit scrollable multiline plain-text editor with shared chrome.
  final class HaruTextArea: NSView, NSTextViewDelegate {
    var text: String {
      get { textView.string }
      set {
        if textView.string != newValue {
          textView.string = newValue
          placeholderLabel.isHidden = !newValue.isEmpty
        }
      }
    }
    var validation: HaruFieldValidation = .valid {
      didSet {
        messageView.validation = validation
        refreshChrome()
      }
    }
    var onChange: ((String) -> Void)?

    private let variant: HaruInputVariant
    private let chromeView = NSView()
    private let scrollView = NSScrollView()
    private let textView = NSTextView()
    private let placeholderLabel = NSTextField(labelWithString: "")
    private let messageView = HaruFieldMessage()
    private var tracking: NSTrackingArea?
    private var isHovered = false
    private var isFocused = false

    init(
      title: String,
      text: String = "",
      placeholder: String = "",
      variant: HaruInputVariant = .subtle,
      minHeight: CGFloat = 96,
      validation: HaruFieldValidation = .valid,
      onChange: ((String) -> Void)? = nil
    ) {
      self.variant = variant
      self.validation = validation
      self.onChange = onChange
      super.init(frame: .zero)

      let root = NSStackView()
      root.orientation = .vertical
      root.alignment = .leading
      root.spacing = 5
      root.translatesAutoresizingMaskIntoConstraints = false

      chromeView.wantsLayer = true
      chromeView.translatesAutoresizingMaskIntoConstraints = false

      scrollView.drawsBackground = false
      scrollView.hasVerticalScroller = true
      scrollView.autohidesScrollers = true
      scrollView.translatesAutoresizingMaskIntoConstraints = false

      textView.string = text
      textView.drawsBackground = false
      textView.isRichText = false
      textView.font = HaruTypography.body
      textView.textColor = HaruColors.textPrimary
      textView.isVerticallyResizable = true
      textView.isHorizontallyResizable = false
      textView.autoresizingMask = [.width]
      textView.textContainer?.widthTracksTextView = true
      textView.delegate = self
      textView.setAccessibilityLabel(title)
      scrollView.documentView = textView

      placeholderLabel.stringValue = placeholder
      placeholderLabel.font = HaruTypography.body
      placeholderLabel.textColor = HaruColors.textTertiary
      placeholderLabel.isHidden = !text.isEmpty || placeholder.isEmpty
      placeholderLabel.translatesAutoresizingMaskIntoConstraints = false

      chromeView.addSubview(scrollView)
      chromeView.addSubview(placeholderLabel)
      NSLayoutConstraint.activate([
        scrollView.leadingAnchor.constraint(equalTo: chromeView.leadingAnchor, constant: 6),
        scrollView.trailingAnchor.constraint(equalTo: chromeView.trailingAnchor, constant: -6),
        scrollView.topAnchor.constraint(equalTo: chromeView.topAnchor, constant: 4),
        scrollView.bottomAnchor.constraint(equalTo: chromeView.bottomAnchor, constant: -4),
        scrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: minHeight),
        placeholderLabel.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor, constant: 5),
        placeholderLabel.topAnchor.constraint(equalTo: scrollView.topAnchor, constant: 2),
      ])

      messageView.validation = validation
      root.addArrangedSubview(chromeView)
      root.addArrangedSubview(messageView)
      chromeView.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

      addSubview(root)
      NSLayoutConstraint.activate([
        root.leadingAnchor.constraint(equalTo: leadingAnchor),
        root.trailingAnchor.constraint(equalTo: trailingAnchor),
        root.topAnchor.constraint(equalTo: topAnchor),
        root.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
      refreshChrome()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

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
      HaruInputChrome.apply(
        to: chromeView,
        variant: variant,
        isFocused: isFocused,
        isHovered: isHovered,
        validation: validation
      )
    }

    func textDidBeginEditing(_ notification: Notification) { isFocused = true; refreshChrome() }
    func textDidEndEditing(_ notification: Notification) { isFocused = false; refreshChrome() }
    func textDidChange(_ notification: Notification) {
      placeholderLabel.isHidden = !textView.string.isEmpty
      onChange?(textView.string)
    }
  }

  /// Native AppKit secure text field with Haru input chrome and optional reveal toggle.
  final class HaruSecureField: NSView, NSTextFieldDelegate {
    var text: String {
      get { isRevealed ? plainField.stringValue : secureField.stringValue }
      set {
        secureField.stringValue = newValue
        plainField.stringValue = newValue
      }
    }
    var validation: HaruFieldValidation = .valid {
      didSet {
        messageView.validation = validation
        refreshChrome()
      }
    }
    var onChange: ((String) -> Void)?
    var onSubmit: (() -> Void)?

    private let title: String
    private let variant: HaruInputVariant
    private let allowReveal: Bool
    private var isRevealed = false
    private let chromeView = NSView()
    private let secureField = NSSecureTextField()
    private let plainField = NSTextField()
    private let revealButton = NSButton()
    private let messageView = HaruFieldMessage()
    private var tracking: NSTrackingArea?
    private var isHovered = false
    private var isFocused = false

    init(
      title: String,
      text: String = "",
      placeholder: String = "",
      variant: HaruInputVariant = .form,
      scale: HaruControlScale = .regular,
      allowReveal: Bool = false,
      validation: HaruFieldValidation = .valid,
      onChange: ((String) -> Void)? = nil,
      onSubmit: (() -> Void)? = nil
    ) {
      self.title = title
      self.variant = variant
      self.allowReveal = allowReveal
      self.validation = validation
      self.onChange = onChange
      self.onSubmit = onSubmit
      super.init(frame: .zero)

      let root = NSStackView()
      root.orientation = .vertical
      root.alignment = .leading
      root.spacing = 5
      root.translatesAutoresizingMaskIntoConstraints = false

      chromeView.wantsLayer = true
      chromeView.translatesAutoresizingMaskIntoConstraints = false

      let row = NSStackView()
      row.orientation = .horizontal
      row.alignment = .centerY
      row.spacing = HaruMetrics.iconTextSpacing
      row.translatesAutoresizingMaskIntoConstraints = false

      let resolvedPlaceholder = placeholder.isEmpty ? title : placeholder
      for f in [secureField, plainField] as [NSTextField] {
        f.stringValue = text
        f.placeholderString = resolvedPlaceholder
        f.isBordered = false
        f.drawsBackground = false
        f.focusRingType = .none
        f.font = scale.font
        f.textColor = HaruColors.textPrimary
        f.delegate = self
        f.setAccessibilityLabel(title)
        f.setContentHuggingPriority(.defaultLow, for: .horizontal)
      }
      plainField.isHidden = true
      row.addArrangedSubview(secureField)
      row.addArrangedSubview(plainField)

      if allowReveal {
        revealButton.isBordered = false
        revealButton.contentTintColor = HaruColors.textSecondary
        revealButton.target = self
        revealButton.action = #selector(toggleReveal)
        row.addArrangedSubview(revealButton)
        updateRevealButton()
      }

      chromeView.addSubview(row)
      NSLayoutConstraint.activate([
        chromeView.heightAnchor.constraint(greaterThanOrEqualToConstant: scale.minHeight),
        row.leadingAnchor.constraint(equalTo: chromeView.leadingAnchor, constant: HaruMetrics.inputHorizontalPadding),
        row.trailingAnchor.constraint(equalTo: chromeView.trailingAnchor, constant: -HaruMetrics.inputHorizontalPadding),
        row.centerYAnchor.constraint(equalTo: chromeView.centerYAnchor),
      ])

      messageView.validation = validation
      root.addArrangedSubview(chromeView)
      root.addArrangedSubview(messageView)
      chromeView.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

      addSubview(root)
      NSLayoutConstraint.activate([
        root.leadingAnchor.constraint(equalTo: leadingAnchor),
        root.trailingAnchor.constraint(equalTo: trailingAnchor),
        root.topAnchor.constraint(equalTo: topAnchor),
        root.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
      refreshChrome()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func toggleReveal() {
      guard allowReveal else { return }
      let current = text
      isRevealed.toggle()
      secureField.isHidden = isRevealed
      plainField.isHidden = !isRevealed
      secureField.stringValue = current
      plainField.stringValue = current
      updateRevealButton()
    }

    private func updateRevealButton() {
      let symbol = isRevealed ? "eye.slash" : "eye"
      let tip = isRevealed ? "Hide \(title)" : "Show \(title)"
      revealButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)
      revealButton.toolTip = tip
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
      HaruInputChrome.apply(
        to: chromeView,
        variant: variant,
        isFocused: isFocused,
        isHovered: isHovered,
        validation: validation
      )
    }

    func controlTextDidBeginEditing(_ obj: Notification) { isFocused = true; refreshChrome() }
    func controlTextDidEndEditing(_ obj: Notification) { isFocused = false; refreshChrome() }
    func controlTextDidChange(_ obj: Notification) {
      let current = text
      secureField.stringValue = current
      plainField.stringValue = current
      onChange?(current)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
      if commandSelector == #selector(NSResponder.insertNewline(_:)) {
        guard !HaruIMEState.hasMarkedText else { return false }
        onSubmit?()
        return true
      }
      return false
    }
  }
#else
  /// Native UIKit single-line text field with Haru chrome, leading icon, clear button, and validation.
  final class HaruTextField: UIView, UITextFieldDelegate {
    var text: String {
      get { field.text ?? "" }
      set {
        if field.text != newValue {
          field.text = newValue
          updateClearButton()
        }
      }
    }
    var validation: HaruFieldValidation = .valid {
      didSet {
        messageView.validation = validation
        refreshChrome()
      }
    }
    var onChange: ((String) -> Void)?
    var onSubmit: (() -> Void)?

    private let variant: HaruInputVariant
    private let showClearButton: Bool
    private let leadingIconColor: UIColor?
    private let chromeView = UIView()
    private let field = UITextField()
    private let iconView = UIImageView()
    private let clearButton = UIButton(type: .system)
    private let messageView = HaruFieldMessage()
    private var hasFocus = false

    init(
      title: String,
      text: String = "",
      placeholder: String = "",
      variant: HaruInputVariant = .subtle,
      scale: HaruControlScale = .regular,
      leadingIcon: String? = nil,
      leadingIconColor: UIColor? = nil,
      showClearButton: Bool = false,
      validation: HaruFieldValidation = .valid,
      onChange: ((String) -> Void)? = nil,
      onSubmit: (() -> Void)? = nil
    ) {
      self.variant = variant
      self.showClearButton = showClearButton
      self.leadingIconColor = leadingIconColor
      self.validation = validation
      self.onChange = onChange
      self.onSubmit = onSubmit
      super.init(frame: .zero)

      let root = UIStackView()
      root.axis = .vertical
      root.spacing = 5
      root.translatesAutoresizingMaskIntoConstraints = false

      chromeView.translatesAutoresizingMaskIntoConstraints = false
      let row = UIStackView()
      row.axis = .horizontal
      row.alignment = .center
      row.spacing = HaruMetrics.iconTextSpacing
      row.translatesAutoresizingMaskIntoConstraints = false

      if let leadingIcon {
        let config = UIImage.SymbolConfiguration(pointSize: HaruMetrics.iconSize)
        iconView.image = UIImage(systemName: leadingIcon, withConfiguration: config)
        iconView.contentMode = .scaleAspectFit
        row.addArrangedSubview(iconView)
      }

      field.text = text
      field.placeholder = placeholder.isEmpty ? title : placeholder
      field.font = scale.font
      field.textColor = HaruColors.textPrimary
      field.delegate = self
      field.accessibilityLabel = title
      field.addTarget(self, action: #selector(handleEditingChanged), for: .editingChanged)
      row.addArrangedSubview(field)

      if showClearButton {
        clearButton.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        clearButton.tintColor = HaruColors.textTertiary
        clearButton.accessibilityLabel = "Clear \(title)"
        clearButton.addTarget(self, action: #selector(clearText), for: .touchUpInside)
        row.addArrangedSubview(clearButton)
      }

      chromeView.addSubview(row)
      NSLayoutConstraint.activate([
        chromeView.heightAnchor.constraint(greaterThanOrEqualToConstant: scale.minHeight),
        row.leadingAnchor.constraint(equalTo: chromeView.leadingAnchor, constant: HaruMetrics.inputHorizontalPadding),
        row.trailingAnchor.constraint(equalTo: chromeView.trailingAnchor, constant: -HaruMetrics.inputHorizontalPadding),
        row.topAnchor.constraint(equalTo: chromeView.topAnchor),
        row.bottomAnchor.constraint(equalTo: chromeView.bottomAnchor),
      ])

      messageView.validation = validation
      root.addArrangedSubview(chromeView)
      root.addArrangedSubview(messageView)

      addSubview(root)
      NSLayoutConstraint.activate([
        root.leadingAnchor.constraint(equalTo: leadingAnchor),
        root.trailingAnchor.constraint(equalTo: trailingAnchor),
        root.topAnchor.constraint(equalTo: topAnchor),
        root.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])

      updateClearButton()
      refreshChrome()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func handleEditingChanged() {
      updateClearButton()
      onChange?(field.text ?? "")
    }

    @objc private func clearText() {
      field.text = ""
      updateClearButton()
      onChange?("")
    }

    private func updateClearButton() {
      clearButton.isHidden = !showClearButton || (field.text ?? "").isEmpty
    }

    private func refreshChrome() {
      HaruInputChrome.apply(
        to: chromeView,
        variant: variant,
        isEnabled: field.isEnabled,
        isFocused: hasFocus,
        validation: validation
      )
      iconView.tintColor = leadingIconColor ?? (hasFocus ? HaruColors.textPrimary : HaruColors.textTertiary)
    }

    func textFieldDidBeginEditing(_ textField: UITextField) { hasFocus = true; refreshChrome() }
    func textFieldDidEndEditing(_ textField: UITextField) { hasFocus = false; refreshChrome() }
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
      guard !HaruIMEState.hasMarkedText else { return true }
      onSubmit?()
      return true
    }
  }

  /// Native UIKit scrollable multiline plain-text editor with shared chrome.
  final class HaruTextArea: UIView, UITextViewDelegate {
    var text: String {
      get { textView.text ?? "" }
      set {
        if textView.text != newValue {
          textView.text = newValue
          placeholderLabel.isHidden = !newValue.isEmpty
        }
      }
    }
    var validation: HaruFieldValidation = .valid {
      didSet {
        messageView.validation = validation
        refreshChrome()
      }
    }
    var onChange: ((String) -> Void)?

    private let variant: HaruInputVariant
    private let chromeView = UIView()
    private let textView = UITextView()
    private let placeholderLabel = UILabel()
    private let messageView = HaruFieldMessage()
    private var hasFocus = false

    init(
      title: String,
      text: String = "",
      placeholder: String = "",
      variant: HaruInputVariant = .subtle,
      minHeight: CGFloat = 96,
      validation: HaruFieldValidation = .valid,
      onChange: ((String) -> Void)? = nil
    ) {
      self.variant = variant
      self.validation = validation
      self.onChange = onChange
      super.init(frame: .zero)

      let root = UIStackView()
      root.axis = .vertical
      root.spacing = 5
      root.translatesAutoresizingMaskIntoConstraints = false

      chromeView.translatesAutoresizingMaskIntoConstraints = false
      textView.text = text
      textView.backgroundColor = .clear
      textView.font = HaruTypography.body
      textView.textColor = HaruColors.textPrimary
      textView.delegate = self
      textView.accessibilityLabel = title
      textView.translatesAutoresizingMaskIntoConstraints = false

      placeholderLabel.text = placeholder
      placeholderLabel.font = HaruTypography.body
      placeholderLabel.textColor = HaruColors.textTertiary
      placeholderLabel.isHidden = !text.isEmpty || placeholder.isEmpty
      placeholderLabel.translatesAutoresizingMaskIntoConstraints = false

      chromeView.addSubview(textView)
      chromeView.addSubview(placeholderLabel)
      NSLayoutConstraint.activate([
        textView.leadingAnchor.constraint(equalTo: chromeView.leadingAnchor, constant: 6),
        textView.trailingAnchor.constraint(equalTo: chromeView.trailingAnchor, constant: -6),
        textView.topAnchor.constraint(equalTo: chromeView.topAnchor, constant: 4),
        textView.bottomAnchor.constraint(equalTo: chromeView.bottomAnchor, constant: -4),
        textView.heightAnchor.constraint(greaterThanOrEqualToConstant: minHeight),
        placeholderLabel.leadingAnchor.constraint(equalTo: textView.leadingAnchor, constant: 5),
        placeholderLabel.topAnchor.constraint(equalTo: textView.topAnchor, constant: 8),
      ])

      messageView.validation = validation
      root.addArrangedSubview(chromeView)
      root.addArrangedSubview(messageView)

      addSubview(root)
      NSLayoutConstraint.activate([
        root.leadingAnchor.constraint(equalTo: leadingAnchor),
        root.trailingAnchor.constraint(equalTo: trailingAnchor),
        root.topAnchor.constraint(equalTo: topAnchor),
        root.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
      refreshChrome()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func refreshChrome() {
      HaruInputChrome.apply(to: chromeView, variant: variant, isFocused: hasFocus, validation: validation)
    }

    func textViewDidBeginEditing(_ textView: UITextView) { hasFocus = true; refreshChrome() }
    func textViewDidEndEditing(_ textView: UITextView) { hasFocus = false; refreshChrome() }
    func textViewDidChange(_ textView: UITextView) {
      placeholderLabel.isHidden = !(textView.text ?? "").isEmpty
      onChange?(textView.text ?? "")
    }
  }

  /// Native UIKit secure text field with Haru input chrome and optional reveal toggle.
  final class HaruSecureField: UIView, UITextFieldDelegate {
    var text: String {
      get { field.text ?? "" }
      set { field.text = newValue }
    }
    var validation: HaruFieldValidation = .valid {
      didSet {
        messageView.validation = validation
        refreshChrome()
      }
    }
    var onChange: ((String) -> Void)?
    var onSubmit: (() -> Void)?

    private let title: String
    private let variant: HaruInputVariant
    private let allowReveal: Bool
    private var isRevealed = false
    private let chromeView = UIView()
    private let field = UITextField()
    private let revealButton = UIButton(type: .system)
    private let messageView = HaruFieldMessage()
    private var hasFocus = false

    init(
      title: String,
      text: String = "",
      placeholder: String = "",
      variant: HaruInputVariant = .form,
      scale: HaruControlScale = .regular,
      allowReveal: Bool = false,
      validation: HaruFieldValidation = .valid,
      onChange: ((String) -> Void)? = nil,
      onSubmit: (() -> Void)? = nil
    ) {
      self.title = title
      self.variant = variant
      self.allowReveal = allowReveal
      self.validation = validation
      self.onChange = onChange
      self.onSubmit = onSubmit
      super.init(frame: .zero)

      let root = UIStackView()
      root.axis = .vertical
      root.spacing = 5
      root.translatesAutoresizingMaskIntoConstraints = false

      chromeView.translatesAutoresizingMaskIntoConstraints = false
      let row = UIStackView()
      row.axis = .horizontal
      row.alignment = .center
      row.spacing = HaruMetrics.iconTextSpacing
      row.translatesAutoresizingMaskIntoConstraints = false

      field.text = text
      field.placeholder = placeholder.isEmpty ? title : placeholder
      field.font = scale.font
      field.textColor = HaruColors.textPrimary
      field.isSecureTextEntry = true
      field.delegate = self
      field.accessibilityLabel = title
      field.addTarget(self, action: #selector(handleEditingChanged), for: .editingChanged)
      row.addArrangedSubview(field)

      if allowReveal {
        revealButton.tintColor = HaruColors.textSecondary
        revealButton.addTarget(self, action: #selector(toggleReveal), for: .touchUpInside)
        row.addArrangedSubview(revealButton)
        updateRevealButton()
      }

      chromeView.addSubview(row)
      NSLayoutConstraint.activate([
        chromeView.heightAnchor.constraint(greaterThanOrEqualToConstant: scale.minHeight),
        row.leadingAnchor.constraint(equalTo: chromeView.leadingAnchor, constant: HaruMetrics.inputHorizontalPadding),
        row.trailingAnchor.constraint(equalTo: chromeView.trailingAnchor, constant: -HaruMetrics.inputHorizontalPadding),
        row.topAnchor.constraint(equalTo: chromeView.topAnchor),
        row.bottomAnchor.constraint(equalTo: chromeView.bottomAnchor),
      ])

      messageView.validation = validation
      root.addArrangedSubview(chromeView)
      root.addArrangedSubview(messageView)

      addSubview(root)
      NSLayoutConstraint.activate([
        root.leadingAnchor.constraint(equalTo: leadingAnchor),
        root.trailingAnchor.constraint(equalTo: trailingAnchor),
        root.topAnchor.constraint(equalTo: topAnchor),
        root.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
      refreshChrome()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func handleEditingChanged() { onChange?(field.text ?? "") }

    @objc private func toggleReveal() {
      guard allowReveal else { return }
      isRevealed.toggle()
      field.isSecureTextEntry = !isRevealed
      updateRevealButton()
    }

    private func updateRevealButton() {
      let symbol = isRevealed ? "eye.slash" : "eye"
      let tip = isRevealed ? "Hide \(title)" : "Show \(title)"
      revealButton.setImage(UIImage(systemName: symbol), for: .normal)
      revealButton.accessibilityLabel = tip
    }

    private func refreshChrome() {
      HaruInputChrome.apply(to: chromeView, variant: variant, isFocused: hasFocus, validation: validation)
    }

    func textFieldDidBeginEditing(_ textField: UITextField) { hasFocus = true; refreshChrome() }
    func textFieldDidEndEditing(_ textField: UITextField) { hasFocus = false; refreshChrome() }
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
      guard !HaruIMEState.hasMarkedText else { return true }
      onSubmit?()
      return true
    }
  }
#endif

import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// MARK: - HaruDateInput

#if os(macOS)
/// Compact natural-language date input with short placeholder, live parsed preview,
/// inline invalid-input explanation, optional auto-focus, and Korean/CJK IME safety.
final class HaruDateInput: NSView, NSTextFieldDelegate {
  var text: String {
    get { field.stringValue }
    set {
      if field.stringValue != newValue {
        field.stringValue = newValue
        lastEditedText = newValue
      }
    }
  }
  var parsedPreview: HaruParsedDate? {
    didSet { if parsedPreview != oldValue { refreshMessage() } }
  }
  var errorMessage: String? {
    didSet {
      if errorMessage != oldValue {
        refreshMessage()
        refreshChrome()
      }
    }
  }
  var calendar: Calendar {
    didSet { refreshMessage() }
  }
  var includeTime: Bool {
    didSet { refreshMessage() }
  }
  var autoFocus: Bool
  var onChange: ((String) -> Void)?
  var onCommit: (() -> Void)?
  var onCommitDate: ((HaruParsedDate) -> Void)?

  private let chrome = NSView()
  private let field = NSTextField()
  private let messageContainer = NSView()
  private let errorLabel = NSTextField(wrappingLabelWithString: "")
  private var previewButton: NativeChoice.Button?
  private var tracking: NSTrackingArea?
  private var isHovered = false
  private var isEditingText = false
  private var didAutoFocus = false
  private var lastEditedText = ""

  private var inputHeight: CGFloat { HaruControlScale.compact.minHeight }
  private let previewHeight: CGFloat = 36
  private let messageSpacing: CGFloat = 6

  init(
    text: String = "",
    parsedPreview: HaruParsedDate? = nil,
    errorMessage: String? = nil,
    calendar: Calendar = .current,
    includeTime: Bool = false,
    autoFocus: Bool = true,
    onChange: ((String) -> Void)? = nil,
    onCommit: @escaping () -> Void = {},
    onCommitDate: @escaping (HaruParsedDate) -> Void = { _ in }
  ) {
    self.parsedPreview = parsedPreview
    self.errorMessage = errorMessage
    self.calendar = calendar
    self.includeTime = includeTime
    self.autoFocus = autoFocus
    self.onChange = onChange
    self.onCommit = onCommit
    self.onCommitDate = onCommitDate
    self.lastEditedText = text
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false

    chrome.wantsLayer = true
    addSubview(chrome)

    field.stringValue = text
    field.placeholderString = String(localized: "Type a date…")
    field.isBordered = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.font = HaruTypography.compactControl
    field.textColor = HaruColors.textPrimary
    field.delegate = self
    field.setAccessibilityLabel(String(localized: "Date"))
    chrome.addSubview(field)

    errorLabel.font = HaruTypography.supporting
    errorLabel.textColor = HaruColors.validationError
    errorLabel.maximumNumberOfLines = 0
    errorLabel.setAccessibilityRole(.staticText)

    messageContainer.wantsLayer = true
    addSubview(messageContainer)
    refreshMessage()
    refreshChrome()
  }

  required init?(coder: NSCoder) { nil }

  override var isFlipped: Bool { true }
  override var intrinsicContentSize: NSSize {
    let width = bounds.width > 0 ? bounds.width : 260
    return NSSize(width: NSView.noIntrinsicMetric, height: height(forWidth: width))
  }

  func focus() {
    window?.makeFirstResponder(field)
  }

  func height(forWidth width: CGFloat) -> CGFloat {
    var height = inputHeight
    if let errorMessage {
      height += messageSpacing + Self.measure(errorMessage, width: max(1, width - 4))
    } else if parsedPreview != nil {
      height += messageSpacing + previewHeight
    }
    return ceil(height)
  }

  override func layout() {
    super.layout()
    layoutContent()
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

  override func mouseEntered(with event: NSEvent) {
    isHovered = true
    refreshChrome()
  }

  override func mouseExited(with event: NSEvent) {
    isHovered = false
    refreshChrome()
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    refreshChrome()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard window != nil, autoFocus, !didAutoFocus else { return }
    didAutoFocus = true
    DispatchQueue.main.async { [weak self] in self?.focus() }
  }

  private func layoutContent() {
    let width = bounds.width
    guard width > 0 else { return }
    chrome.frame = CGRect(x: 0, y: 0, width: width, height: inputHeight)
    let fieldHeight = ceil(field.intrinsicContentSize.height)
    field.frame = CGRect(
      x: HaruMetrics.inputHorizontalPadding,
      y: (inputHeight - fieldHeight) / 2,
      width: max(1, width - 2 * HaruMetrics.inputHorizontalPadding),
      height: fieldHeight
    )

    if let errorMessage {
      let height = Self.measure(errorMessage, width: max(1, width - 4))
      messageContainer.frame = CGRect(x: 0, y: inputHeight + messageSpacing, width: width, height: height)
      errorLabel.frame = CGRect(x: 2, y: 0, width: max(1, width - 4), height: height)
    } else if parsedPreview != nil {
      messageContainer.frame = CGRect(x: 0, y: inputHeight + messageSpacing, width: width, height: previewHeight)
      previewButton?.frame = messageContainer.bounds
    } else {
      messageContainer.frame = .zero
    }
  }

  private func refreshChrome() {
    let validation: HaruFieldValidation = errorMessage.map { .error($0) } ?? .valid
    HaruInputChrome.apply(
      to: chrome,
      variant: .subtle,
      isFocused: isEditingText,
      isHovered: isHovered,
      validation: validation
    )
  }

  private func refreshMessage() {
    messageContainer.subviews.forEach { $0.removeFromSuperview() }
    previewButton = nil
    messageContainer.layer?.backgroundColor = NSColor.clear.cgColor
    invalidateIntrinsicContentSize()

    if let errorMessage {
      errorLabel.stringValue = errorMessage
      errorLabel.setAccessibilityLabel(String(localized: "Error: \(errorMessage)"))
      messageContainer.addSubview(errorLabel)
    } else if let preview = parsedPreview {
      let fullDate = formattedFullDate(preview.date)
      let title = HaruDateInputParser.displayLabel(
        for: preview.date,
        includeTime: includeTime || preview.hasTime,
        calendar: calendar
      )
      let choice = NativeChoice(
        label: String(localized: "Apply parsed date \(fullDate)"),
        title: title,
        subtitle: fullDate,
        symbol: "return",
        tint: HaruColors.accent,
        expand: true,
        action: { [weak self] in self?.onCommitDate?(preview) }
      )
      let button = choice.makeButton()
      choice.configure(button)
      button.toolTip = nil
      button.frame = messageContainer.bounds
      messageContainer.addSubview(button)
      previewButton = button
      messageContainer.wantsLayer = true
      messageContainer.layer?.cornerRadius = HaruMetrics.cornerRadius
      messageContainer.layer?.backgroundColor = HaruColors.accent.withAlphaComponent(0.08).cgColor
    } else {
      errorLabel.stringValue = ""
    }
    needsLayout = true
  }

  private func formattedFullDate(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.calendar = calendar
    formatter.locale = calendar.locale ?? .current
    formatter.timeZone = calendar.timeZone
    formatter.setLocalizedDateFormatFromTemplate("yMMMd")
    return formatter.string(from: date)
  }

  private static func measure(_ text: String, width: CGFloat) -> CGFloat {
    let rect = (text as NSString).boundingRect(
      with: CGSize(width: max(1, width), height: .greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin, .usesFontLeading],
      attributes: [.font: HaruTypography.supporting]
    )
    return max(16, ceil(rect.height))
  }

  // MARK: NSTextFieldDelegate

  func controlTextDidBeginEditing(_ obj: Notification) {
    isEditingText = true
    refreshChrome()
  }

  func controlTextDidEndEditing(_ obj: Notification) {
    isEditingText = false
    refreshChrome()
    notifyEditIfNeeded()
  }

  func controlTextDidChange(_ obj: Notification) {
    guard (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
    notifyEditIfNeeded()
  }

  private func notifyEditIfNeeded() {
    let value = field.stringValue
    guard value != lastEditedText else { return }
    lastEditedText = value
    onChange?(value)
  }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
    guard !textView.hasMarkedText() else { return false }
    if commandSelector == #selector(NSResponder.insertNewline(_:)) {
      onCommit?()
      return true
    }
    return false
  }
}
#else
/// Compact natural-language date input with short placeholder, live parsed preview,
/// inline invalid-input explanation, and Korean/CJK IME safety.
final class HaruDateInput: UIView, UITextFieldDelegate {
  var text: String {
    get { field.text ?? "" }
    set {
      if field.text != newValue {
        field.text = newValue
        lastEditedText = newValue
      }
    }
  }
  var parsedPreview: HaruParsedDate? {
    didSet { if parsedPreview != oldValue { refreshMessage() } }
  }
  var errorMessage: String? {
    didSet {
      if errorMessage != oldValue {
        refreshMessage()
        refreshChrome()
      }
    }
  }
  var calendar: Calendar {
    didSet { refreshMessage() }
  }
  var includeTime: Bool {
    didSet { refreshMessage() }
  }
  var autoFocus: Bool
  var onChange: ((String) -> Void)?
  var onCommit: (() -> Void)?
  var onCommitDate: ((HaruParsedDate) -> Void)?

  private let chrome = UIView()
  private let field = UITextField()
  private let messageContainer = UIView()
  private let errorLabel = UILabel()
  private var previewButton: NativeChoice.Button?
  private var isEditingText = false
  private var lastEditedText = ""

  private var inputHeight: CGFloat { HaruControlScale.compact.minHeight }
  private let previewHeight: CGFloat = 38
  private let messageSpacing: CGFloat = 6

  init(
    text: String = "",
    parsedPreview: HaruParsedDate? = nil,
    errorMessage: String? = nil,
    calendar: Calendar = .current,
    includeTime: Bool = false,
    autoFocus: Bool = false,
    onChange: ((String) -> Void)? = nil,
    onCommit: @escaping () -> Void = {},
    onCommitDate: @escaping (HaruParsedDate) -> Void = { _ in }
  ) {
    self.parsedPreview = parsedPreview
    self.errorMessage = errorMessage
    self.calendar = calendar
    self.includeTime = includeTime
    self.autoFocus = autoFocus
    self.onChange = onChange
    self.onCommit = onCommit
    self.onCommitDate = onCommitDate
    self.lastEditedText = text
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false

    addSubview(chrome)

    field.text = text
    field.placeholder = String(localized: "Type a date…")
    field.borderStyle = .none
    field.font = HaruTypography.compactControl
    field.textColor = HaruColors.textPrimary
    field.returnKeyType = .done
    field.autocorrectionType = .no
    field.autocapitalizationType = .none
    field.delegate = self
    field.accessibilityLabel = String(localized: "Date")
    field.addTarget(self, action: #selector(textChanged), for: .editingChanged)
    chrome.addSubview(field)

    errorLabel.font = HaruTypography.supporting
    errorLabel.textColor = HaruColors.validationError
    errorLabel.numberOfLines = 0

    addSubview(messageContainer)
    refreshMessage()
    refreshChrome()
  }

  required init?(coder: NSCoder) { nil }

  override var intrinsicContentSize: CGSize {
    let width = bounds.width > 0 ? bounds.width : 260
    return CGSize(width: UIView.noIntrinsicMetric, height: height(forWidth: width))
  }

  func focus() {
    field.becomeFirstResponder()
  }

  func height(forWidth width: CGFloat) -> CGFloat {
    var height = inputHeight
    if let errorMessage {
      errorLabel.text = errorMessage
      let measured = errorLabel.sizeThatFits(CGSize(width: max(1, width - 4), height: .greatestFiniteMagnitude)).height
      height += messageSpacing + max(16, ceil(measured))
    } else if parsedPreview != nil {
      height += messageSpacing + previewHeight
    }
    return ceil(height)
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    layoutContent()
  }

  override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
    super.traitCollectionDidChange(previousTraitCollection)
    if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
      refreshChrome()
    }
  }

  private func layoutContent() {
    let width = bounds.width
    guard width > 0 else { return }
    chrome.frame = CGRect(x: 0, y: 0, width: width, height: inputHeight)
    let fieldHeight = max(ceil(field.font?.lineHeight ?? 17) + 4, ceil(field.intrinsicContentSize.height))
    field.frame = CGRect(
      x: HaruMetrics.inputHorizontalPadding,
      y: (inputHeight - fieldHeight) / 2,
      width: max(1, width - 2 * HaruMetrics.inputHorizontalPadding),
      height: fieldHeight
    )

    if let errorMessage {
      errorLabel.text = errorMessage
      let height = max(16, ceil(errorLabel.sizeThatFits(CGSize(width: max(1, width - 4), height: .greatestFiniteMagnitude)).height))
      messageContainer.frame = CGRect(x: 0, y: inputHeight + messageSpacing, width: width, height: height)
      errorLabel.frame = CGRect(x: 2, y: 0, width: max(1, width - 4), height: height)
    } else if parsedPreview != nil {
      messageContainer.frame = CGRect(x: 0, y: inputHeight + messageSpacing, width: width, height: previewHeight)
      previewButton?.frame = messageContainer.bounds
    } else {
      messageContainer.frame = .zero
    }
  }

  private func refreshChrome() {
    let validation: HaruFieldValidation = errorMessage.map { .error($0) } ?? .valid
    HaruInputChrome.apply(
      to: chrome,
      variant: .subtle,
      isFocused: isEditingText,
      validation: validation
    )
  }

  private func refreshMessage() {
    messageContainer.subviews.forEach { $0.removeFromSuperview() }
    previewButton = nil
    messageContainer.backgroundColor = .clear
    errorLabel.text = ""
    errorLabel.removeFromSuperview()
    invalidateIntrinsicContentSize()

    if let errorMessage {
      errorLabel.text = errorMessage
      errorLabel.accessibilityLabel = String(localized: "Error: \(errorMessage)")
      messageContainer.addSubview(errorLabel)
    } else if let preview = parsedPreview {
      let fullDate = formattedFullDate(preview.date)
      let title = HaruDateInputParser.displayLabel(
        for: preview.date,
        includeTime: includeTime || preview.hasTime,
        calendar: calendar
      )
      let choice = NativeChoice(
        label: String(localized: "Apply parsed date \(fullDate)"),
        title: title,
        subtitle: fullDate,
        symbol: "return",
        tint: HaruColors.accent,
        expand: true,
        action: { [weak self] in self?.onCommitDate?(preview) }
      )
      let button = choice.makeButton()
      choice.configure(button)
      button.frame = messageContainer.bounds
      messageContainer.addSubview(button)
      previewButton = button
      messageContainer.backgroundColor = HaruColors.accent.withAlphaComponent(0.08)
      messageContainer.layer.cornerRadius = HaruMetrics.cornerRadius
    }
    setNeedsLayout()
  }

  private func formattedFullDate(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.calendar = calendar
    formatter.locale = calendar.locale ?? .current
    formatter.timeZone = calendar.timeZone
    formatter.setLocalizedDateFormatFromTemplate("yMMMd")
    return formatter.string(from: date)
  }

  @objc private func textChanged() {
    guard field.markedTextRange == nil else { return }
    notifyEditIfNeeded()
  }

  private func notifyEditIfNeeded() {
    let value = field.text ?? ""
    guard value != lastEditedText else { return }
    lastEditedText = value
    onChange?(value)
  }

  // MARK: UITextFieldDelegate

  func textFieldDidBeginEditing(_ textField: UITextField) {
    isEditingText = true
    refreshChrome()
  }

  func textFieldDidEndEditing(_ textField: UITextField) {
    isEditingText = false
    refreshChrome()
    notifyEditIfNeeded()
  }

  func textFieldShouldReturn(_ textField: UITextField) -> Bool {
    guard field.markedTextRange == nil else { return false }
    onCommit?()
    return true
  }
}
#endif

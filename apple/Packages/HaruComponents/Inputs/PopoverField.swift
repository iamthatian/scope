import Foundation
#if os(macOS)
  import AppKit

  /// Native AppKit field that keeps the field editor alive as filtering or validation changes the panel.
  @MainActor final class PopoverField: NSView, NSTextFieldDelegate {
    let textField: NSTextField
    private let searchIcon: NSImageView?
    private let clearButton: NSButton?
    private var didAutoFocus = false

    let search: Bool
    let inline: Bool
    var autoFocus: Bool
    var numeric: Bool {
      didSet { applyStyle() }
    }
    var endOnSubmit: Bool
    var placeholder: String {
      didSet { textField.placeholderString = placeholder; updateAccessibility() }
    }
    var label: String? {
      didSet { updateAccessibility() }
    }
    var isEnabled: Bool = true {
      didSet {
        textField.isEnabled = isEnabled
        clearButton?.isEnabled = isEnabled
      }
    }
    var onTextChange: ((String) -> Void)?
    var focusChanged: ((Bool) -> Void)?
    var move: ((Int) -> Void)?
    var escape: (() -> Void)?
    var submit: (() -> Void)?

    var text: String {
      get { textField.stringValue }
      set {
        if (textField.currentEditor() as? NSTextView)?.hasMarkedText() != true && textField.stringValue != newValue {
          textField.stringValue = newValue
        }
        updateClearButton()
      }
    }

    init(
      text: String = "",
      placeholder: String,
      label: String? = nil,
      search: Bool = false,
      autoFocus: Bool = true,
      inline: Bool = false,
      numeric: Bool = false,
      endOnSubmit: Bool = false,
      onTextChange: ((String) -> Void)? = nil,
      focusChanged: ((Bool) -> Void)? = nil,
      move: ((Int) -> Void)? = nil,
      escape: (() -> Void)? = nil,
      submit: (() -> Void)? = nil
    ) {
      self.placeholder = placeholder
      self.label = label
      self.search = search
      self.autoFocus = autoFocus
      self.inline = inline
      self.numeric = numeric
      self.endOnSubmit = endOnSubmit
      self.onTextChange = onTextChange
      self.focusChanged = focusChanged
      self.move = move
      self.escape = escape
      self.submit = submit

      let useInlineSearchChrome = search && inline
      let useNativeSearchField = search && !inline
      let input: NSTextField = useNativeSearchField ? NSSearchField() : NSTextField()
      self.textField = input

      if useInlineSearchChrome {
        let icon = NSImageView()
        let config = NSImage.SymbolConfiguration(pointSize: 12.5, weight: .medium)
        icon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
          .withSymbolConfiguration(config)
        icon.contentTintColor = HaruColors.textTertiary
        icon.setAccessibilityElement(false)
        self.searchIcon = icon

        let clear = NSButton(frame: .zero)
        clear.isBordered = false
        let clearConfig = NSImage.SymbolConfiguration(pointSize: 12, weight: .regular)
        clear.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: nil)?
          .withSymbolConfiguration(clearConfig)
        clear.contentTintColor = HaruColors.textTertiary
        clear.setAccessibilityLabel("Clear search")
        self.clearButton = clear
      } else {
        self.searchIcon = nil
        self.clearButton = nil
      }

      super.init(frame: .zero)

      input.delegate = self
      input.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      if useNativeSearchField {
        input.target = self
        input.action = #selector(searchFieldAction(_:))
      }
      clearButton?.target = self
      clearButton?.action = #selector(clearSearch)

      setupLayout()
      applyStyle()
      input.placeholderString = placeholder
      input.stringValue = text
      updateAccessibility()
      updateClearButton()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setupLayout() {
      if let searchIcon, let clearButton {
        let stack = NSStackView(views: [searchIcon, textField, clearButton])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = HaruMetrics.Menu.iconTextSpacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        searchIcon.translatesAutoresizingMaskIntoConstraints = false
        clearButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
          searchIcon.widthAnchor.constraint(equalToConstant: HaruMetrics.Menu.iconSize),
          searchIcon.heightAnchor.constraint(equalToConstant: HaruMetrics.Menu.iconSize),
          stack.leadingAnchor.constraint(equalTo: leadingAnchor),
          stack.trailingAnchor.constraint(equalTo: trailingAnchor),
          stack.topAnchor.constraint(equalTo: topAnchor),
          stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
      } else {
        textField.translatesAutoresizingMaskIntoConstraints = false
        addSubview(textField)
        NSLayoutConstraint.activate([
          textField.leadingAnchor.constraint(equalTo: leadingAnchor),
          textField.trailingAnchor.constraint(equalTo: trailingAnchor),
          textField.topAnchor.constraint(equalTo: topAnchor),
          textField.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
      }
    }

    private func applyStyle() {
      textField.isBezeled = !inline
      if inline {
        textField.isBordered = false
        textField.drawsBackground = false
        textField.focusRingType = .none
        textField.font = .systemFont(ofSize: HaruMetrics.Menu.textSize)
        textField.textColor = HaruColors.textPrimary
      }
      if numeric {
        textField.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
      }
    }

    private func updateAccessibility() {
      textField.setAccessibilityLabel(label ?? placeholder)
    }

    private func updateClearButton() {
      clearButton?.isHidden = textField.stringValue.isEmpty
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if autoFocus, !didAutoFocus, window != nil {
        didAutoFocus = true
        DispatchQueue.main.async { [weak self] in
          guard let self, self.isEnabled else { return }
          self.window?.makeFirstResponder(self.textField)
        }
      }
    }

    @objc private func clearSearch() {
      textField.stringValue = ""
      updateClearButton()
      onTextChange?("")
    }

    @objc private func searchFieldAction(_ sender: NSSearchField) {
      if sender.stringValue.isEmpty {
        onTextChange?("")
      }
    }

    func controlTextDidBeginEditing(_ note: Notification) {
      focusChanged?(true)
    }

    func controlTextDidEndEditing(_ note: Notification) {
      focusChanged?(false)
    }

    func controlTextDidChange(_ note: Notification) {
      guard let input = note.object as? NSTextField,
        (input.currentEditor() as? NSTextView)?.hasMarkedText() != true
      else { return }
      updateClearButton()
      onTextChange?(input.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
      guard !textView.hasMarkedText() else { return false }
      switch command {
      case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)):
        guard let move else { return false }
        move(command == #selector(NSResponder.moveUp(_:)) ? -1 : 1)
      case #selector(NSResponder.insertNewline(_:)):
        onTextChange?(textView.string)
        submit?()
        if endOnSubmit && control.currentEditor() === textView {
          control.window?.makeFirstResponder(nil)
        }
      case #selector(NSResponder.cancelOperation(_:)):
        if search && !textView.string.isEmpty {
          textView.string = ""
          updateClearButton()
          onTextChange?("")
        } else if let escape {
          escape()
          if endOnSubmit { control.window?.makeFirstResponder(nil) }
        } else {
          return false
        }
      default:
        return false
      }
      return true
    }
  }
#else
  import UIKit

  /// Native UIKit field that keeps the field editor alive as filtering or validation changes the panel.
  @MainActor final class PopoverField: UIView, UITextFieldDelegate {
    private final class Plain: UITextField {
      weak var owner: PopoverField?
      override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if markedTextRange == nil, presses.count == 1, presses.first?.key?.keyCode == .keyboardEscape,
          let owner, let escape = owner.escape
        {
          escape()
          if owner.endOnSubmit { resignFirstResponder() }
          return
        }
        super.pressesBegan(presses, with: event)
      }
    }

    private final class Search: UISearchTextField {
      weak var owner: PopoverField?
      override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if markedTextRange == nil, presses.count == 1, let key = presses.first?.key,
          key.modifierFlags.intersection([.command, .alternate, .shift, .control]).isEmpty,
          let owner
        {
          switch key.keyCode {
          case .keyboardDownArrow, .keyboardUpArrow:
            if let move = owner.move { move(key.keyCode == .keyboardDownArrow ? 1 : -1); return }
          case .keyboardEscape:
            if !(text ?? "").isEmpty {
              text = ""
              owner.onTextChange?("")
              return
            }
            if let escape = owner.escape { escape(); return }
          default: break
          }
        }
        super.pressesBegan(presses, with: event)
      }
    }

    let textField: UITextField
    private var didAutoFocus = false

    let search: Bool
    let inline: Bool
    var autoFocus: Bool
    var numeric: Bool
    var endOnSubmit: Bool
    var placeholder: String {
      didSet { textField.placeholder = placeholder; updateAccessibility() }
    }
    var label: String? {
      didSet { updateAccessibility() }
    }
    var isEnabled: Bool = true {
      didSet { textField.isEnabled = isEnabled }
    }
    var onTextChange: ((String) -> Void)?
    var focusChanged: ((Bool) -> Void)?
    var move: ((Int) -> Void)?
    var escape: (() -> Void)?
    var submit: (() -> Void)?

    var text: String {
      get { textField.text ?? "" }
      set {
        if textField.markedTextRange == nil && textField.text != newValue {
          textField.text = newValue
        }
      }
    }

    init(
      text: String = "",
      placeholder: String,
      label: String? = nil,
      search: Bool = false,
      autoFocus: Bool = true,
      inline: Bool = false,
      numeric: Bool = false,
      endOnSubmit: Bool = false,
      onTextChange: ((String) -> Void)? = nil,
      focusChanged: ((Bool) -> Void)? = nil,
      move: ((Int) -> Void)? = nil,
      escape: (() -> Void)? = nil,
      submit: (() -> Void)? = nil
    ) {
      self.placeholder = placeholder
      self.label = label
      self.search = search
      self.autoFocus = autoFocus
      self.inline = inline
      self.numeric = numeric
      self.endOnSubmit = endOnSubmit
      self.onTextChange = onTextChange
      self.focusChanged = focusChanged
      self.move = move
      self.escape = escape
      self.submit = submit

      let input: UITextField = search ? Search() : Plain()
      self.textField = input
      super.init(frame: .zero)

      (input as? Plain)?.owner = self
      (input as? Search)?.owner = self
      if numeric { input.keyboardType = .numbersAndPunctuation }
      input.returnKeyType = search ? .search : .done
      if !search { input.borderStyle = .roundedRect }
      if inline {
        input.borderStyle = .none
        input.backgroundColor = .clear
      }
      input.clearButtonMode = .whileEditing
      input.delegate = self
      input.addTarget(self, action: #selector(changed(_:)), for: .editingChanged)
      input.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      input.font = HaruTypography.input
      input.textColor = HaruColors.textPrimary
      input.adjustsFontForContentSizeCategory = true
      input.placeholder = placeholder
      input.text = text
      updateAccessibility()

      input.translatesAutoresizingMaskIntoConstraints = false
      addSubview(input)
      NSLayoutConstraint.activate([
        input.leadingAnchor.constraint(equalTo: leadingAnchor),
        input.trailingAnchor.constraint(equalTo: trailingAnchor),
        input.topAnchor.constraint(equalTo: topAnchor),
        input.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func updateAccessibility() {
      textField.accessibilityLabel = label ?? placeholder
    }

    override var intrinsicContentSize: CGSize {
      let size = textField.intrinsicContentSize
      return CGSize(width: size.width, height: max(36, size.height))
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      if autoFocus, !didAutoFocus, window != nil {
        didAutoFocus = true
        DispatchQueue.main.async { [weak self] in
          guard let self, self.isEnabled else { return }
          self.textField.becomeFirstResponder()
        }
      }
    }

    func textFieldDidBeginEditing(_ input: UITextField) {
      focusChanged?(true)
    }

    func textFieldDidEndEditing(_ input: UITextField) {
      focusChanged?(false)
    }

    @objc private func changed(_ input: UITextField) {
      if input.markedTextRange == nil {
        onTextChange?(input.text ?? "")
      }
    }

    func textFieldShouldReturn(_ input: UITextField) -> Bool {
      guard input.markedTextRange == nil else { return false }
      changed(input)
      submit?()
      if endOnSubmit { input.resignFirstResponder() }
      return false
    }
  }
#endif

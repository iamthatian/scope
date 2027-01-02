import SwiftUI
#if os(macOS)
  import AppKit

  // MARK: - Shared AppKit Search Text Field

  /// Native AppKit text input for Haru Search with IME-safe keyboard command interception
  /// (`NSTextFieldDelegate`), and focus/select-all support.
  final class HaruSearchNSTextField: NSTextField {
    var onCommand: ((SearchAction) -> Bool)?
    var onTextChanged: ((String) -> Void)?
    var onFocusChanged: ((Bool) -> Void)?

    private final class DelegateProxy: NSObject, NSTextFieldDelegate {
      weak var owner: HaruSearchNSTextField?

      func controlTextDidBeginEditing(_ obj: Notification) {
        owner?.onFocusChanged?(true)
      }

      func controlTextDidEndEditing(_ obj: Notification) {
        owner?.onFocusChanged?(false)
      }

      func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSTextField else { return }
        owner?.onTextChanged?(field.stringValue)
      }

      func control(
        _ control: NSControl,
        textView: NSTextView,
        doCommandBy commandSelector: Selector
      ) -> Bool {
        // Never intercept Return, Escape, or arrows while Korean/CJK IME is composing.
        guard !textView.hasMarkedText() else {
          return false
        }

        let flags = NSApp.currentEvent?.modifierFlags.intersection(.deviceIndependentFlagsMask) ?? []

        switch commandSelector {
        case #selector(NSResponder.moveDown(_:)):
          return owner?.onCommand?(.next) ?? false

        case #selector(NSResponder.moveUp(_:)):
          return owner?.onCommand?(.previous) ?? false

        case #selector(NSResponder.insertNewline(_:)),
          #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)),
          #selector(NSResponder.insertLineBreak(_:)):
          if flags.contains(.command) {
            return owner?.onCommand?(.submitInSplit) ?? false
          }
          if flags.contains(.shift) {
            return owner?.onCommand?(.previous) ?? false
          }
          return owner?.onCommand?(.submit) ?? false

        case #selector(NSResponder.cancelOperation(_:)):
          return owner?.onCommand?(.dismiss) ?? false

        default:
          return false
        }
      }
    }

    private let proxy = DelegateProxy()

    override init(frame frameRect: NSRect) {
      super.init(frame: frameRect)
      configure()
    }

    required init?(coder: NSCoder) {
      super.init(coder: coder)
      configure()
    }

    private func configure() {
      isBordered = false
      isBezeled = false
      drawsBackground = false
      focusRingType = .none
      font = .systemFont(ofSize: 13)
      textColor = .labelColor
      lineBreakMode = .byTruncatingTail
      cell?.usesSingleLineMode = true
      cell?.isScrollable = true
      cell?.wraps = false
      proxy.owner = self
      delegate = proxy
    }

    func focusAndSelectAll() {
      guard let window else { return }
      window.makeFirstResponder(self)
      if let editor = currentEditor() {
        editor.selectedRange = NSRange(location: 0, length: (stringValue as NSString).length)
      }
    }
  }

  /// SwiftUI wrapper around `HaruSearchNSTextField`.
  struct HaruSearchInputField: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String
    var focusNonce: Int
    var onFocusChanged: ((Bool) -> Void)? = nil
    var onCommand: (SearchAction) -> Bool

    func makeCoordinator() -> Coordinator {
      Coordinator(self)
    }

    func makeNSView(context: Context) -> HaruSearchNSTextField {
      let field = HaruSearchNSTextField()
      field.placeholderString = placeholder
      field.stringValue = text
      field.setAccessibilityLabel(placeholder)
      field.onTextChanged = { newValue in
        if context.coordinator.parent.text != newValue {
          context.coordinator.parent.text = newValue
        }
      }
      field.onFocusChanged = { focused in
        context.coordinator.parent.onFocusChanged?(focused)
      }
      field.onCommand = { action in
        context.coordinator.parent.onCommand(action)
      }
      context.coordinator.lastFocusNonce = focusNonce
      DispatchQueue.main.async {
        field.focusAndSelectAll()
      }
      return field
    }

    func updateNSView(_ nsView: HaruSearchNSTextField, context: Context) {
      context.coordinator.parent = self
      if nsView.placeholderString != placeholder {
        nsView.placeholderString = placeholder
      }
      let editor = nsView.currentEditor() as? NSTextView
      let composing = editor?.hasMarkedText() == true
      if !composing && nsView.stringValue != text {
        nsView.stringValue = text
      }
      if context.coordinator.lastFocusNonce != focusNonce {
        context.coordinator.lastFocusNonce = focusNonce
        DispatchQueue.main.async {
          nsView.focusAndSelectAll()
        }
      }
    }

    final class Coordinator {
      var parent: HaruSearchInputField
      var lastFocusNonce: Int = -1

      init(_ parent: HaruSearchInputField) {
        self.parent = parent
      }
    }
  }

  // MARK: - VoiceOver Throttled Announcement

  @MainActor
  enum HaruSearchAccessibility {
    private static var announcementTask: Task<Void, Never>?

    static func announceCount(_ message: String) {
      announcementTask?.cancel()
      guard !message.isEmpty else { return }
      announcementTask = Task {
        try? await Task.sleep(nanoseconds: 350_000_000)
        guard !Task.isCancelled else { return }
        if let app = NSApp {
          NSAccessibility.post(
            element: app,
            notification: .announcementRequested,
            userInfo: [
              .announcement: message,
              .priority: NSAccessibilityPriorityLevel.medium.rawValue
            ]
          )
        }
      }
    }
  }

  // MARK: - Document Find Bar (Pane-Anchored, Minimal)

  /// The pane supplies the anchor. AppKit keeps both field editors mounted as
  /// matches, validation and replacement availability change.
  struct HaruDocumentFindBar: NSViewRepresentable {
    @ObservedObject var session: DocumentFindSession
    var tint: Color = .accentColor

    func makeNSView(context: Context) -> DocumentFindView { DocumentFindView() }
    func updateNSView(_ view: DocumentFindView, context: Context) {
      view.update(session, tint: NSColor(tint))
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: DocumentFindView, context: Context) -> CGSize? {
      nsView.measure(min(320, proposal.width ?? 320))
    }
  }

  final class DocumentFindView: NSView {
    override var isFlipped: Bool { true }
    private weak var session: DocumentFindSession?
    private let search = NSView(), replace = NSView()
    let query = HaruSearchNSTextField(), replacement = HaruSearchNSTextField()
    private let count = NSTextField(labelWithString: "")
    private let error = NSTextField(wrappingLabelWithString: "")
    private let options = NSButton(), previous = NSButton(), next = NSButton(), close = NSButton()
    private let one = NSButton(), all = NSButton()
    private let icon = NSImageView()
    private var focusNonce: Int?
    private var tint = NSColor.controlAccentColor

    override init(frame: NSRect) {
      super.init(frame: frame)
      for row in [search, replace] {
        row.wantsLayer = true
        row.layer?.cornerRadius = 7
        addSubview(row)
      }
      addSubview(error)
      error.font = .systemFont(ofSize: 11)
      error.textColor = .secondaryLabelColor
      count.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
      count.textColor = .secondaryLabelColor
      count.alignment = .right
      search.addSubview(count)
      func field(_ input: HaruSearchNSTextField, _ row: NSView, _ hint: String) {
        row.addSubview(input)
        input.placeholderString = hint
        input.setAccessibilityLabel(hint)
        input.onFocusChanged = { [weak self] _ in self?.refreshBorder() }
      }
      field(query, search, String(localized: "Find in document…"))
      field(replacement, replace, String(localized: "Replace with…"))
      query.onTextChanged = { [weak self] text in
        guard let session = self?.session, !session.query.utf8.elementsEqual(text.utf8) else { return }
        session.query = text
        session.queryChanged()
      }
      query.onCommand = { [weak self] in self?.session?.handle($0) ?? false }
      replacement.onTextChanged = { [weak self] in self?.session?.replacement = $0 }
      replacement.onCommand = { [weak self] action in
        guard let session = self?.session else { return false }
        if case .submit = action { session.replaceCurrent(); return true }
        return session.handle(action)
      }
      func button(_ control: NSButton, _ row: NSView, _ title: String, _ symbol: String?, _ action: Selector) {
        row.addSubview(control)
        control.target = self
        control.action = action
        control.toolTip = title
        control.setAccessibilityLabel(title)
        if let symbol {
          control.isBordered = false
          control.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
          control.imagePosition = .imageOnly
        } else {
          control.title = title
          control.bezelStyle = .rounded
          control.controlSize = .small
        }
      }
      button(options, search, String(localized: "Find options"), "magnifyingglass", #selector(showOptions))
      button(previous, search, String(localized: "Previous match"), "chevron.up", #selector(back))
      button(next, search, String(localized: "Next match"), "chevron.down", #selector(forward))
      button(close, search, String(localized: "Close Find"), "xmark", #selector(dismissFind))
      button(one, replace, String(localized: "Replace"), nil, #selector(replaceOne))
      button(all, replace, String(localized: "All"), nil, #selector(replaceAllMatches))
      icon.image = NSImage(systemSymbolName: "arrow.2.squarepath", accessibilityDescription: nil)
      replace.addSubview(icon)
    }

    required init?(coder: NSCoder) { nil }
    @objc private func back() { session?.step(-1) }
    @objc private func forward() { session?.step(1) }
    @objc private func dismissFind() { session?.close() }
    @objc private func replaceOne() { session?.replaceCurrent() }
    @objc private func replaceAllMatches() { session?.replaceAll() }
    @objc private func showOptions() {
      query.menu?.popUp(positioning: nil, at: NSPoint(x: 0, y: 0), in: options)
    }

    private func menu(_ session: DocumentFindSession) -> NSMenu {
      func option(_ name: String, _ key: WritableKeyPath<SearchOptions, Bool>) -> NativeChoice.Item {
        .init(title: name, checked: session.options[keyPath: key]) { [weak session] in
          session?.options[keyPath: key].toggle()
          session?.optionsChanged()
        }
      }
      var items = [option(String(localized: "Match Case"), \.caseSensitive),
                   option(String(localized: "Whole Word"), \.wholeWord),
                   option(String(localized: "Regular Expression"), \.regularExpression)]
      if session.canReplace {
        let title = session.isReplacePresented ? String(localized: "Hide Replace") : String(localized: "Find and Replace…")
        items.append(.init(title: title) { [weak session] in session?.toggleReplace() })
      }
      return NativeChoice(label: "Find", title: "", items: items).makeMenu()
    }

    func update(_ model: DocumentFindSession, tint: NSColor) {
      let focus = session !== model || focusNonce != model.focusNonce
      session = model
      focusNonce = model.focusNonce
      self.tint = tint
      for (field, text) in [(query, model.query), (replacement, model.replacement)] {
        if field.stringValue != text && (field.currentEditor() as? NSTextView)?.hasMarkedText() != true {
          field.stringValue = text
        }
      }
      query.menu = menu(model)
      if count.stringValue != model.countDisplay {
        count.stringValue = model.countDisplay
        HaruSearchAccessibility.announceCount(model.countDisplay)
      }
      count.isHidden = model.query.isEmpty
      error.stringValue = model.message ?? ""
      error.isHidden = model.message == nil
      replace.isHidden = !model.isReplacePresented || !model.canReplace
      previous.isEnabled = model.canNavigate
      next.isEnabled = previous.isEnabled
      one.isEnabled = previous.isEnabled && model.canReplace
      all.isEnabled = one.isEnabled && !model.truncated
      refreshBorder()
      invalidateIntrinsicContentSize()
      needsLayout = true
      if focus {
        DispatchQueue.main.async { [weak self, weak model] in
          guard let self, let model, self.session === model, model.isPresented,
                (self.query.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
          self.query.focusAndSelectAll()
        }
      }
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); refreshBorder() }
    private func refreshBorder() {
      effectiveAppearance.performAsCurrentDrawingAppearance {
        for (row, field) in [(search, query), (replace, replacement)] {
          let focused = field.currentEditor() != nil
          row.layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
          row.layer?.borderWidth = focused ? 1.25 : 1
          row.layer?.borderColor = (focused ? tint.withAlphaComponent(0.55) : NSColor.separatorColor).cgColor
        }
      }
    }

    func measure(_ width: CGFloat) -> CGSize {
      let message = error.isHidden ? 0 : ceil(error.cell?.cellSize(forBounds: CGRect(x: 0, y: 0, width: max(1, width - 16), height: 1000)).height ?? 16) + 6
      return CGSize(width: width, height: 30 + message + (replace.isHidden ? 0 : 36))
    }

    override func layout() {
      super.layout()
      let w = bounds.width
      search.frame = CGRect(x: 0, y: 0, width: w, height: 30)
      options.frame = CGRect(x: 3, y: 3, width: 26, height: 24)
      for (i, button) in [close, next, previous].enumerated() {
        button.frame = CGRect(x: w - 27 - 24 * CGFloat(i), y: 3, width: 24, height: 24)
      }
      let digits = count.isHidden ? 0 : min(max(64, count.intrinsicContentSize.width), max(0, w - 150))
      count.frame = CGRect(x: w - 78 - digits, y: 7, width: digits, height: 16)
      query.frame = CGRect(x: 30, y: 6, width: max(0, count.frame.minX - 33), height: 18)
      let height = measure(w).height
      error.frame = CGRect(x: 8, y: 36, width: max(0, w - 16), height: max(0, height - 36 - (replace.isHidden ? 0 : 36)))
      replace.frame = CGRect(x: 0, y: height - 30, width: w, height: 30)
      icon.frame = options.frame
      let end = max(32, w - 4)
      let last = min(all.intrinsicContentSize.width, (end - 32) / 3)
      let first = min(one.intrinsicContentSize.width, (end - 32) / 2)
      all.frame = CGRect(x: end - last, y: 3, width: last, height: 24)
      one.frame = CGRect(x: all.frame.minX - first, y: 3, width: first, height: 24)
      replacement.frame = CGRect(x: 30, y: 6, width: max(0, one.frame.minX - 32), height: 18)
    }
  }

  // MARK: - Collection Find Bar (SwiftUI Header-Embedded, Linear-Style)

  /// Minimal header-embedded collection filter bar for SwiftUI views (Notes list, Journal, Tasks secondary views).
  struct HaruCollectionSearchBar: View {
    @Binding var query: String
    let matchCount: Int
    let focusNonce: Int
    var placeholder: String = "Find in view…"
    var tint: Color = .accentColor
    var width: CGFloat = 204
    let onCommand: (SearchAction) -> Bool
    let onClose: () -> Void

    @SwiftUI.State private var isFocused = false

    var body: some View {
      HStack(spacing: 4) {
        Image(systemName: "magnifyingglass")
          .font(.system(size: 12.5, weight: .medium))
          .foregroundStyle(isFocused ? HaruColors.textSecondary : HaruColors.textTertiary)
          .padding(.leading, 7)
          .accessibilityHidden(true)

        HaruSearchInputField(
          text: $query,
          placeholder: placeholder,
          focusNonce: focusNonce,
          onFocusChanged: { isFocused = $0 },
          onCommand: onCommand
        )
        .frame(maxWidth: .infinity)

        if !query.isEmpty {
          Text(verbatim: String(matchCount))
            .font(.system(size: 11.5, weight: .regular).monospacedDigit())
            .foregroundStyle(HaruColors.textTertiary)
            .frame(minWidth: 22, alignment: .trailing)
            .accessibilityLabel("\(matchCount) matches")
        }

        NativeChoice(label: "Close Find", title: "", symbol: "xmark", action: onClose)
          .frame(width: 24, height: 24)
        .accessibilityLabel("Close Find")
        .haruTooltip("Close Find")
        .padding(.trailing, 2)
      }
      .frame(width: width, height: 28)
      .background(
        HaruColors.surfaceInput,
        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 7, style: .continuous)
          .strokeBorder(
            isFocused ? tint.opacity(0.55) : HaruColors.primaryTone(opacity: 0.12),
            lineWidth: isFocused ? 1.25 : 1
          )
      )
    }
  }

  // MARK: - Collection Find Bar (AppKit Header-Embedded for TaskToolbar)

  /// Native AppKit inline search control embedded directly in `TaskToolbar` when Find-in-View
  /// is active in Tasks List, Board, or Matrix.
  final class HaruAppKitCollectionSearchField: NSView {
    let textField = HaruSearchNSTextField()
    private let iconView = NSImageView()
    private let countLabel = NSTextField(labelWithString: "")
    private let closeButton = HaruTooltipNSButton(frame: .zero)
    private var isFieldFocused = false
    var accentColor: NSColor = .controlAccentColor {
      didSet { updateBorder() }
    }

    var onQueryChanged: ((String) -> Void)?
    var onCommand: ((SearchAction) -> Bool)?
    var onClose: (() -> Void)?

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
      super.init(frame: frameRect)
      wantsLayer = true
      layer?.cornerRadius = 7
      layer?.cornerCurve = .continuous

      let iconConfig = NSImage.SymbolConfiguration(pointSize: 12.5, weight: .medium)
      iconView.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
        .withSymbolConfiguration(iconConfig)
      iconView.contentTintColor = .tertiaryLabelColor
      addSubview(iconView)

      textField.placeholderString = "Find in view…"
      textField.setAccessibilityLabel("Find in view")
      textField.onTextChanged = { [weak self] text in
        self?.onQueryChanged?(text)
      }
      textField.onFocusChanged = { [weak self] focused in
        self?.isFieldFocused = focused
        self?.updateBorder()
      }
      textField.onCommand = { [weak self] action in
        self?.onCommand?(action) ?? false
      }
      addSubview(textField)

      countLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
      countLabel.textColor = .tertiaryLabelColor
      countLabel.alignment = .right
      countLabel.lineBreakMode = .byClipping
      addSubview(countLabel)

      let closeConfig = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
      closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close Find")?
        .withSymbolConfiguration(closeConfig)
      closeButton.isBordered = false
      closeButton.contentTintColor = .tertiaryLabelColor
      closeButton.target = self
      closeButton.action = #selector(handleClose)
      closeButton.haruTip = HaruTooltipContent(title: String(localized: "Close Find"))
      closeButton.setAccessibilityLabel("Close Find")
      addSubview(closeButton)

      updateBorder()
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func handleClose() {
      onClose?()
    }

    func update(query: String, matchCount: Int) {
      let editor = textField.currentEditor() as? NSTextView
      let composing = editor?.hasMarkedText() == true
      if !composing && textField.stringValue != query {
        textField.stringValue = query
      }
      let nextCount = query.isEmpty ? "" : String(matchCount)
      if countLabel.stringValue != nextCount {
        countLabel.stringValue = nextCount
      }
      countLabel.isHidden = query.isEmpty
      needsLayout = true
    }

    func focusAndSelectAll() {
      textField.focusAndSelectAll()
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      updateBorder()
    }

    private func updateBorder() {
      effectiveAppearance.performAsCurrentDrawingAppearance {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        layer?.backgroundColor = NSColor(
          srgbRed: isDark ? 1 : 0.12,
          green: isDark ? 1 : 0.12,
          blue: isDark ? 1 : 0.12,
          alpha: isDark ? 0.068 : 0.048
        ).cgColor
        layer?.borderWidth = isFieldFocused ? 1.25 : 1
        layer?.borderColor = (isFieldFocused
          ? accentColor.withAlphaComponent(0.55)
          : NSColor.labelColor.withAlphaComponent(0.12)).cgColor
        iconView.contentTintColor = isFieldFocused ? .secondaryLabelColor : .tertiaryLabelColor
      }
    }

    override func layout() {
      super.layout()
      let h = bounds.height
      iconView.frame = CGRect(x: 7, y: round((h - 14) / 2), width: 14, height: 14)
      let closeW: CGFloat = 24
      closeButton.frame = CGRect(x: bounds.width - closeW - 2, y: round((h - 24) / 2), width: closeW, height: 24)
      let countW: CGFloat = countLabel.isHidden ? 0 : 28
      countLabel.frame = CGRect(
        x: closeButton.frame.minX - countW - 2,
        y: round((h - 15) / 2),
        width: countW,
        height: 15
      )
      let fieldX = iconView.frame.maxX + 5
      let fieldMaxX = (countLabel.isHidden ? closeButton.frame.minX : countLabel.frame.minX) - 2
      textField.frame = CGRect(
        x: fieldX,
        y: round((h - 18) / 2),
        width: max(20, fieldMaxX - fieldX),
        height: 18
      )
    }
  }
#endif

import SwiftUI
#if os(macOS)
  import AppKit

  // MARK: - Shared AppKit Search Text Field

  /// Native AppKit text input for Haru Search with IME-safe keyboard command interception
  /// (`NSTextFieldDelegate`), focus/select-all support, and optional context-menu options.
  final class HaruSearchNSTextField: NSTextField {
    var onCommand: ((SearchAction) -> Bool)?
    var onTextChanged: ((String) -> Void)?
    var onFocusChanged: ((Bool) -> Void)?
    var optionsMenuProvider: (() -> NSMenu?)?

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

    override func menu(for event: NSEvent) -> NSMenu? {
      optionsMenuProvider?() ?? super.menu(for: event)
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
    var optionsMenuProvider: (() -> NSMenu?)? = nil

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
      field.optionsMenuProvider = optionsMenuProvider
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
      nsView.optionsMenuProvider = optionsMenuProvider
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

  /// Minimal pane-anchored document search bar.
  /// Sits outside the text editor's layout hierarchy so it never shifts document content
  /// or overlaps selected images. Advanced options (Match Case, Whole Word, Regex, Replace)
  /// stay hidden in the field's context menu and Edit → Find menu unless explicitly requested.
  struct HaruDocumentFindBar: View {
    @ObservedObject var session: DocumentFindSession
    var tint: Color = .accentColor

    @SwiftUI.State private var isFieldFocused = false
    @SwiftUI.State private var isReplaceFocused = false
    @SwiftUI.State private var replaceFocusNonce = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 4) {
          Image(systemName: "magnifyingglass")
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(isFieldFocused ? HaruColors.textSecondary : HaruColors.textTertiary)
            .padding(.leading, 8)
            .accessibilityHidden(true)

          HaruSearchInputField(
            text: $session.query,
            placeholder: "Find in document…",
            focusNonce: session.focusNonce,
            onFocusChanged: { isFieldFocused = $0 },
            onCommand: { action in session.handle(action) },
            optionsMenuProvider: { makeOptionsMenu() }
          )
          .frame(maxWidth: .infinity)
          .onChange(of: session.query) {
            session.queryChanged()
          }

          // Fixed-width match count so 9 of 9 -> 10 of 210 never shifts buttons.
          if !session.query.isEmpty {
            Text(verbatim: session.countDisplay)
              .font(.system(size: 11.5, weight: .regular).monospacedDigit())
              .foregroundStyle(HaruColors.textTertiary)
              .lineLimit(1)
              .frame(minWidth: 64, alignment: .trailing)
              .padding(.trailing, 2)
              .accessibilityLabel(session.countDisplay)
          }

          HStack(spacing: 0) {
            findIconButton(
              systemImage: "chevron.up",
              label: "Previous match",
              disabled: session.matches.isEmpty
            ) {
              session.step(-1)
            }

            findIconButton(
              systemImage: "chevron.down",
              label: "Next match",
              disabled: session.matches.isEmpty
            ) {
              session.step(1)
            }

            findIconButton(
              systemImage: "xmark",
              label: "Close Find",
              disabled: false
            ) {
              session.close()
            }
          }
          .padding(.trailing, 3)
        }
        .frame(height: 30)
        .background(
          HaruColors.surfaceBase,
          in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
        .overlay(
          RoundedRectangle(cornerRadius: 7, style: .continuous)
            .strokeBorder(
              isFieldFocused ? tint.opacity(0.55) : HaruColors.primaryTone(opacity: 0.14),
              lineWidth: isFieldFocused ? 1.25 : 1
            )
        )

        if let error = session.regexError {
          Text(verbatim: error)
            .font(.system(size: 11))
            .foregroundStyle(HaruColors.textSecondary)
            .padding(.horizontal, 8)
        }

        if session.isReplacePresented && session.canReplace {
          HStack(spacing: 4) {
            Image(systemName: "arrow.2.squarepath")
              .font(.system(size: 12, weight: .medium))
              .foregroundStyle(HaruColors.textTertiary)
              .padding(.leading, 8)
              .accessibilityHidden(true)

            HaruSearchInputField(
              text: $session.replacement,
              placeholder: "Replace with…",
              focusNonce: replaceFocusNonce,
              onFocusChanged: { isReplaceFocused = $0 },
              onCommand: { action in
                switch action {
                case .submit:
                  session.replaceCurrent()
                  return true
                case .dismiss:
                  session.close()
                  return true
                case .next:
                  session.step(1)
                  return true
                case .previous:
                  session.step(-1)
                  return true
                default:
                  return false
                }
              }
            )
            .frame(maxWidth: .infinity)

            Button("Replace") {
              session.replaceCurrent()
            }
            .buttonStyle(.plain)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(session.activeMatch == nil ? HaruColors.textTertiary : HaruColors.textPrimary)
            .padding(.horizontal, 7)
            .frame(height: 24)
            .background(
              HaruColors.primaryTone(opacity: session.activeMatch == nil ? 0.03 : 0.07),
              in: RoundedRectangle(cornerRadius: 5, style: .continuous)
            )
            .disabled(session.activeMatch == nil)

            Button("All") {
              session.replaceAll()
            }
            .buttonStyle(.plain)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(session.matches.isEmpty ? HaruColors.textTertiary : HaruColors.textPrimary)
            .padding(.horizontal, 7)
            .frame(height: 24)
            .background(
              HaruColors.primaryTone(opacity: session.matches.isEmpty ? 0.03 : 0.07),
              in: RoundedRectangle(cornerRadius: 5, style: .continuous)
            )
            .disabled(session.matches.isEmpty)
            .padding(.trailing, 4)
          }
          .frame(height: 30)
          .background(
            HaruColors.surfaceBase,
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
          )
          .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
              .strokeBorder(
                isReplaceFocused ? tint.opacity(0.55) : HaruColors.primaryTone(opacity: 0.14),
                lineWidth: isReplaceFocused ? 1.25 : 1
              )
          )
        }
      }
      .frame(width: 320)
      .shadow(color: HaruColors.blackOverlay(opacity: 0.08), radius: 8, y: 2)
      .onChange(of: session.countDisplay) { _, value in
        HaruSearchAccessibility.announceCount(value)
      }
    }

    private func findIconButton(
      systemImage: String,
      label: String,
      disabled: Bool,
      action: @escaping () -> Void
    ) -> some View {
      Button(action: action) {
        Image(systemName: systemImage)
          .font(.system(size: 11, weight: .semibold))
          .foregroundStyle(disabled ? HaruColors.secondaryTone(opacity: 0.35) : HaruColors.textSecondary)
          .frame(width: 24, height: 24)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .disabled(disabled)
      .accessibilityLabel(label)
      .haruTooltip(label)
    }

    private func makeOptionsMenu() -> NSMenu {
      let menu = NSMenu(title: "Find Options")

      let caseItem = NSMenuItem(
        title: "Match Case",
        action: #selector(FindMenuTarget.toggleCase),
        keyEquivalent: ""
      )
      caseItem.state = session.options.caseSensitive ? .on : .off

      let wordItem = NSMenuItem(
        title: "Whole Word",
        action: #selector(FindMenuTarget.toggleWholeWord),
        keyEquivalent: ""
      )
      wordItem.state = session.options.wholeWord ? .on : .off

      let regexItem = NSMenuItem(
        title: "Regular Expression",
        action: #selector(FindMenuTarget.toggleRegex),
        keyEquivalent: ""
      )
      regexItem.state = session.options.regularExpression ? .on : .off

      let target = FindMenuTarget(session: session)
      for item in [caseItem, wordItem, regexItem] {
        item.target = target
        item.representedObject = target
        menu.addItem(item)
      }

      if session.canReplace {
        menu.addItem(.separator())
        let replaceItem = NSMenuItem(
          title: session.isReplacePresented ? "Hide Replace" : "Find and Replace…",
          action: #selector(FindMenuTarget.toggleReplace),
          keyEquivalent: ""
        )
        replaceItem.target = target
        replaceItem.representedObject = target
        menu.addItem(replaceItem)
      }

      return menu
    }
  }

  @MainActor
  private final class FindMenuTarget: NSObject {
    weak var session: DocumentFindSession?
    init(session: DocumentFindSession) { self.session = session }

    @objc func toggleCase() {
      session?.options.caseSensitive.toggle()
      session?.optionsChanged()
    }

    @objc func toggleWholeWord() {
      session?.options.wholeWord.toggle()
      session?.optionsChanged()
    }

    @objc func toggleRegex() {
      session?.options.regularExpression.toggle()
      session?.optionsChanged()
    }

    @objc func toggleReplace() {
      session?.toggleReplace()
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

        Button(action: onClose) {
          Image(systemName: "xmark")
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(HaruColors.textTertiary)
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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

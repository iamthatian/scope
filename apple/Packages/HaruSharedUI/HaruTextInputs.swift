import SwiftUI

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

/// Shared single-line text field wrapping SwiftUI's native `TextField`.
/// Preserves native IME, selection, clipboard, dictation, and accessibility behavior.
struct HaruTextField: View {
  let title: String
  @Binding var text: String
  var placeholder: String = ""
  var variant: HaruInputVariant = .subtle
  var scale: HaruControlScale = .regular
  var leadingIcon: String? = nil
  var leadingIconColor: Color? = nil
  var showClearButton: Bool = false
  var validation: HaruFieldValidation = .valid
  var onSubmit: (() -> Void)? = nil

  @FocusState private var isFocused: Bool
  @SwiftUI.State private var isHovered = false

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack(spacing: HaruMetrics.iconTextSpacing) {
        if let leadingIcon {
          Image(systemName: leadingIcon)
            .font(.system(size: HaruMetrics.iconSize))
            .foregroundStyle(leadingIconColor ?? (isFocused ? HaruColors.textPrimary : HaruColors.textTertiary))
            .accessibilityHidden(true)
        }

        TextField(
          title,
          text: $text,
          prompt: Text(placeholder.isEmpty ? title : placeholder)
            .foregroundStyle(HaruColors.textTertiary)
        )
        .textFieldStyle(.plain)
        .font(scale.font)
        .foregroundStyle(HaruColors.textPrimary)
        .focused($isFocused)
        .onSubmit {
          guard !HaruIMEState.hasMarkedText else { return }
          onSubmit?()
        }

        if showClearButton && !text.isEmpty {
          Button {
            text = ""
          } label: {
            Image(systemName: "xmark.circle.fill")
              .font(.system(size: HaruMetrics.smallIconSize + 1))
              .foregroundStyle(HaruColors.textTertiary)
          }
          .buttonStyle(.plain)
          .haruTooltip(String(localized: "Clear \(title)"))
          .accessibilityLabel("Clear \(title)")
        }
      }
      .haruInputChrome(
        variant: variant,
        scale: scale,
        isFocused: isFocused,
        isHovered: isHovered,
        validation: validation
      )
      .onTapGesture {
        isFocused = true
      }
      #if os(macOS)
        .onHover { isHovered = $0 }
      #endif

      HaruFieldMessage(validation: validation)
    }
  }
}

// MARK: - HaruInlineEditor

/// Seamless editable typography for project names, task titles, note titles, and journal titles.
/// Looks like ordinary title text at rest, reveals a subtle editing affordance on hover/focus,
/// commits on Return or focus loss, restores on Escape, and never overwrites active drafts on remote sync.
struct HaruInlineEditor: View {
  let label: String
  let value: String
  var placeholder: String = "Untitled"
  var font: Font = HaruTypography.inlineTitle
  var axis: Axis = .horizontal
  var validate: ((String) -> HaruFieldValidation)? = nil
  let onCommit: (String) -> Void

  @SwiftUI.State private var draft: String
  @SwiftUI.State private var validation: HaruFieldValidation = .valid
  @SwiftUI.State private var isHovered = false
  @SwiftUI.State private var isFocused = false
  @FocusState private var multilineFocus: Bool

  init(
    label: String,
    value: String,
    placeholder: String = "Untitled",
    font: Font = HaruTypography.inlineTitle,
    axis: Axis = .horizontal,
    validate: ((String) -> HaruFieldValidation)? = nil,
    onCommit: @escaping (String) -> Void
  ) {
    self.label = label
    self.value = value
    self.placeholder = placeholder
    self.font = font
    self.axis = axis
    self.validate = validate
    self.onCommit = onCommit
    _draft = SwiftUI.State(initialValue: value)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Group {
        if axis == .horizontal {
          PopoverField(text: $draft, placeholder: placeholder, label: label, autoFocus: false,
            inline: true, endOnSubmit: true, focusChanged: { isFocused = $0 }, escape: revert, submit: {})
        } else {
          TextField(label, text: $draft,
            prompt: Text(placeholder).foregroundStyle(HaruColors.textTertiary), axis: axis)
            .textFieldStyle(.plain)
            .font(font)
            .foregroundStyle(HaruColors.textPrimary)
            .focused($multilineFocus)
            .onChange(of: multilineFocus) { isFocused = multilineFocus }
        }
      }
      .padding(.vertical, 3)
      .haruInputChrome(
        variant: .inline,
        scale: .compact,
        isFocused: isFocused,
        isHovered: isHovered,
        validation: validation,
        horizontalPadding: 6
      )
      .onSubmit {
        guard !HaruIMEState.hasMarkedText else { return }
        attemptCommit(endEditing: true)
      }
      .onKeyPress(.escape) {
        guard !HaruIMEState.hasMarkedText else { return .ignored }
        revert()
        return .handled
      }
      .onChange(of: isFocused) { _, focused in
        if !focused {
          attemptCommit(endEditing: false)
        }
      }
      .onChange(of: value) { _, newValue in
        // Reflect authoritative remote/domain edits only when not actively editing.
        if !isFocused {
          draft = newValue
          validation = .valid
        }
      }
      #if os(macOS)
        .onHover { isHovered = $0 }
      #endif

      HaruFieldMessage(validation: validation)
    }
  }

  private func attemptCommit(endEditing: Bool) {
    let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    if let validate {
      let result = validate(trimmed)
      validation = result
      if result.isError {
        // Retain the draft and explain the error rather than silently reverting.
        return
      }
    } else {
      validation = .valid
    }
    if trimmed != value {
      onCommit(trimmed)
    } else {
      draft = value
    }
    if endEditing {
      multilineFocus = false
      isFocused = false
    }
  }

  private func revert() {
    draft = value
    validation = .valid
    multilineFocus = false
    isFocused = false
  }
}

// MARK: - HaruExpandingTextField

/// Growing multiline text field for short descriptions, summaries, and quick capture.
struct HaruExpandingTextField: View {
  let title: String
  @Binding var text: String
  var placeholder: String = ""
  var variant: HaruInputVariant = .subtle
  var lineLimit: ClosedRange<Int> = 2...6
  var validation: HaruFieldValidation = .valid
  var onSubmit: (() -> Void)? = nil

  @FocusState private var isFocused: Bool
  @SwiftUI.State private var isHovered = false

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      TextField(
        title,
        text: $text,
        prompt: Text(placeholder.isEmpty ? title : placeholder)
          .foregroundStyle(HaruColors.textTertiary),
        axis: .vertical
      )
      .textFieldStyle(.plain)
      .font(HaruTypography.input)
      .foregroundStyle(HaruColors.textPrimary)
      .lineLimit(lineLimit)
      .focused($isFocused)
      .padding(.vertical, HaruMetrics.inputVerticalPadding)
      .haruInputChrome(
        variant: variant,
        scale: .regular,
        isFocused: isFocused,
        isHovered: isHovered,
        validation: validation
      )
      .onSubmit {
        guard !HaruIMEState.hasMarkedText else { return }
        onSubmit?()
      }
      #if os(macOS)
        .onHover { isHovered = $0 }
      #endif

      HaruFieldMessage(validation: validation)
    }
  }
}

// MARK: - HaruTextArea

/// Scrollable multiline plain-text editor with transparent editor background and shared chrome.
struct HaruTextArea: View {
  let title: String
  @Binding var text: String
  var placeholder: String = ""
  var variant: HaruInputVariant = .subtle
  var minHeight: CGFloat = 96
  var validation: HaruFieldValidation = .valid

  @FocusState private var isFocused: Bool
  @SwiftUI.State private var isHovered = false

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      ZStack(alignment: .topLeading) {
        if text.isEmpty && !placeholder.isEmpty {
          Text(placeholder)
            .font(HaruTypography.body)
            .foregroundStyle(HaruColors.textTertiary)
            .padding(.horizontal, 5)
            .padding(.vertical, 8)
            .allowsHitTesting(false)
        }
        TextEditor(text: $text)
          .scrollContentBackground(.hidden)
          .font(HaruTypography.body)
          .foregroundStyle(HaruColors.textPrimary)
          .focused($isFocused)
          .frame(minHeight: minHeight)
          .accessibilityLabel(title)
      }
      .padding(.vertical, 4)
      .haruInputChrome(
        variant: variant,
        scale: .regular,
        isFocused: isFocused,
        isHovered: isHovered,
        validation: validation,
        horizontalPadding: 6
      )
      #if os(macOS)
        .onHover { isHovered = $0 }
      #endif

      HaruFieldMessage(validation: validation)
    }
  }
}

// MARK: - HaruSecureField

/// Native `SecureField` styled with Haru input chrome and an optional reveal toggle.
/// Sensitive values are never logged or persisted as drafts.
struct HaruSecureField: View {
  let title: String
  @Binding var text: String
  var placeholder: String = ""
  var variant: HaruInputVariant = .form
  var scale: HaruControlScale = .regular
  var allowReveal: Bool = false
  var validation: HaruFieldValidation = .valid
  var onSubmit: (() -> Void)? = nil

  @SwiftUI.State private var isRevealed = false
  @SwiftUI.State private var isHovered = false
  @FocusState private var isFocused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack(spacing: HaruMetrics.iconTextSpacing) {
        Group {
          if allowReveal && isRevealed {
            TextField(
              title,
              text: $text,
              prompt: Text(placeholder.isEmpty ? title : placeholder)
                .foregroundStyle(HaruColors.textTertiary)
            )
          } else {
            SecureField(
              title,
              text: $text,
              prompt: Text(placeholder.isEmpty ? title : placeholder)
                .foregroundStyle(HaruColors.textTertiary)
            )
          }
        }
        .textFieldStyle(.plain)
        .font(scale.font)
        .foregroundStyle(HaruColors.textPrimary)
        .focused($isFocused)
        .onSubmit {
          guard !HaruIMEState.hasMarkedText else { return }
          onSubmit?()
        }

        if allowReveal {
          Button {
            isRevealed.toggle()
          } label: {
            Image(systemName: isRevealed ? "eye.slash" : "eye")
              .font(.system(size: HaruMetrics.smallIconSize + 1))
              .foregroundStyle(HaruColors.textSecondary)
          }
          .buttonStyle(.plain)
          .haruTooltip(isRevealed ? "Hide \(title)" : "Show \(title)")
          .accessibilityLabel(isRevealed ? "Hide \(title)" : "Show \(title)")
        }
      }
      .haruInputChrome(
        variant: variant,
        scale: scale,
        isFocused: isFocused,
        isHovered: isHovered,
        validation: validation
      )
      #if os(macOS)
        .onHover { isHovered = $0 }
      #endif

      HaruFieldMessage(validation: validation)
    }
  }
}

#if os(macOS)
  import AppKit

  @MainActor final class ConfirmationView: NSView, NativePresentationSized {
    private let titleLabel = NSTextField(wrappingLabelWithString: "")
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private let cancelButton: HaruButton
    private let confirmButton: HaruButton
    private let onCancel: () -> Void
    private let onConfirm: () -> Void
    private var lastWidth: CGFloat = 0

    var initialFocusView: NSView? { cancelButton }

    init(
      title: String,
      message: String,
      confirm: String,
      destructive: Bool,
      onCancel: @escaping () -> Void,
      onConfirm: @escaping () -> Void
    ) {
      self.onCancel = onCancel
      self.onConfirm = onConfirm
      cancelButton = HaruButton(
        String(localized: "Cancel"), variant: .secondary, scale: .compact
      ) { onCancel() }
      confirmButton = HaruButton(
        confirm, variant: destructive ? .destructive : .primary, scale: .compact
      ) { onConfirm() }
      super.init(frame: .zero)
      titleLabel.stringValue = title
      titleLabel.font = HaruTypography.inlineTitle
      titleLabel.textColor = HaruColors.textPrimary
      titleLabel.maximumNumberOfLines = 0
      titleLabel.setAccessibilityRole(.staticText)
      addSubview(titleLabel)
      messageLabel.stringValue = message
      messageLabel.font = HaruTypography.input
      messageLabel.textColor = HaruColors.textSecondary
      messageLabel.maximumNumberOfLines = 0
      messageLabel.setAccessibilityRole(.staticText)
      addSubview(messageLabel)
      cancelButton.translatesAutoresizingMaskIntoConstraints = true
      cancelButton.keyEquivalent = "\u{1b}"
      cancelButton.keyEquivalentModifierMask = []
      cancelButton.setAccessibilityLabel(String(localized: "Cancel"))
      addSubview(cancelButton)
      confirmButton.translatesAutoresizingMaskIntoConstraints = true
      confirmButton.keyEquivalent = "\r"
      confirmButton.keyEquivalentModifierMask = []
      addSubview(confirmButton)
      setAccessibilityRole(.group)
      setAccessibilityLabel(title)
      setAccessibilityModal(true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    override func cancelOperation(_ sender: Any?) { onCancel() }

    func presentationSize(forWidth width: CGFloat, maxHeight: CGFloat) -> CGSize {
      let height = measure(width: width).height
      return CGSize(width: width, height: min(maxHeight, height))
    }

    override func layout() {
      super.layout()
      applyLayout(width: bounds.width)
    }

    private struct Layout {
      let titleHeight: CGFloat
      let messageHeight: CGFloat
      let buttonSizes: [(CGSize, Bool)]
      let horizontalButtons: Bool
      let buttonsHeight: CGFloat
      let height: CGFloat
    }

    private func measure(width: CGFloat) -> Layout {
      let pad: CGFloat = 24
      let contentWidth = max(1, width - 2 * pad)
      let titleHeight = ceil(
        textHeight(titleLabel.stringValue, font: HaruTypography.inlineTitle, width: contentWidth))
      let messageHeight = ceil(
        textHeight(messageLabel.stringValue, font: HaruTypography.input, width: contentWidth))
      let cancelSize = cancelButton.intrinsicContentSize
      let confirmSize = confirmButton.intrinsicContentSize
      let sizes = [(cancelSize, false), (confirmSize, true)]
      let gap: CGFloat = 8
      let horizontalWidth = cancelSize.width + gap + confirmSize.width
      let horizontal = horizontalWidth <= contentWidth
      let buttonsHeight: CGFloat
      if horizontal {
        buttonsHeight = max(cancelSize.height, confirmSize.height)
      } else {
        buttonsHeight = cancelSize.height + gap + confirmSize.height
      }
      let spacing: CGFloat = 16
      let height = pad + titleHeight + spacing + messageHeight + spacing + buttonsHeight + pad
      return Layout(
        titleHeight: titleHeight,
        messageHeight: messageHeight,
        buttonSizes: sizes,
        horizontalButtons: horizontal,
        buttonsHeight: buttonsHeight,
        height: height
      )
    }

    private func applyLayout(width: CGFloat) {
      guard width > 0 else { return }
      lastWidth = width
      let metrics = measure(width: width)
      let pad: CGFloat = 24
      let contentWidth = max(1, width - 2 * pad)
      var y = pad
      titleLabel.frame = CGRect(x: pad, y: y, width: contentWidth, height: metrics.titleHeight)
      y += metrics.titleHeight + 16
      messageLabel.frame = CGRect(x: pad, y: y, width: contentWidth, height: metrics.messageHeight)
      y += metrics.messageHeight + 16
      let gap: CGFloat = 8
      let cancelSize = metrics.buttonSizes[0].0
      let confirmSize = metrics.buttonSizes[1].0
      if metrics.horizontalButtons {
        let total = cancelSize.width + gap + confirmSize.width
        var x = width - pad - total
        cancelButton.frame = CGRect(x: x, y: y, width: cancelSize.width, height: cancelSize.height)
        x += cancelSize.width + gap
        confirmButton.frame = CGRect(x: x, y: y, width: confirmSize.width, height: confirmSize.height)
      } else {
        cancelButton.frame = CGRect(
          x: width - pad - cancelSize.width, y: y, width: cancelSize.width, height: cancelSize.height)
        confirmButton.frame = CGRect(
          x: width - pad - confirmSize.width, y: y + cancelSize.height + gap,
          width: confirmSize.width, height: confirmSize.height)
      }
    }

    private func textHeight(_ value: String, font: NSFont, width: CGFloat) -> CGFloat {
      let attributes: [NSAttributedString.Key: Any] = [.font: font]
      let rect = (value as NSString).boundingRect(
        with: CGSize(width: width, height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading],
        attributes: attributes)
      return max(ceil(font.ascender - font.descender + font.leading), ceil(rect.height))
    }
  }
#endif

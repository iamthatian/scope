import Foundation
#if os(macOS)
  import AppKit
#elseif os(iOS)
  import UIKit
#endif

/// Native confirmation dialog helper.
/// Runs the confirmed action after dismissal so it can safely present another sheet or file panel.
@MainActor
enum HaruConfirmation {
  #if os(macOS)
    private static var activeSessions: [UUID: HaruConfirmationSession] = [:]

    static func present(
      _ title: LocalizedStringResource,
      message: LocalizedStringResource,
      confirm: LocalizedStringResource,
      destructive: Bool = false,
      in window: NSWindow? = nil,
      action: @escaping @MainActor () -> Void
    ) {
      let target =
        window?.attachedSheet ?? window
        ?? NSApp?.keyWindow?.attachedSheet ?? NSApp?.keyWindow ?? NSApp?.mainWindow
      guard let target else {
        fallbackPresent(
          title: title, message: message, confirm: confirm, destructive: destructive,
          action: action)
        return
      }
      let id = UUID()
      let session = HaruConfirmationSession(
        id: id,
        title: String(localized: title),
        message: String(localized: message),
        confirm: String(localized: confirm),
        destructive: destructive,
        action: action
      )
      activeSessions[id] = session
      session.start(in: target)
    }

    fileprivate static func release(_ id: UUID) {
      activeSessions.removeValue(forKey: id)
    }

    private static func fallbackPresent(
      title: LocalizedStringResource,
      message: LocalizedStringResource,
      confirm: LocalizedStringResource,
      destructive: Bool,
      action: @escaping @MainActor () -> Void
    ) {
      let alert = NSAlert()
      alert.alertStyle = destructive ? .critical : .informational
      alert.messageText = String(localized: title)
      alert.informativeText = String(localized: message)
      let confirmButton = alert.addButton(withTitle: String(localized: confirm))
      confirmButton.hasDestructiveAction = destructive
      let cancelButton = alert.addButton(withTitle: String(localized: "Cancel"))
      cancelButton.keyEquivalent = "\u{1b}"
      if alert.runModal() == .alertFirstButtonReturn {
        action()
      }
    }
  #elseif os(iOS)
    static func present(
      _ title: LocalizedStringResource,
      message: LocalizedStringResource,
      confirm: LocalizedStringResource,
      destructive: Bool = false,
      from presenter: UIViewController,
      action: @escaping @MainActor () -> Void
    ) {
      let alert = UIAlertController(
        title: String(localized: title),
        message: String(localized: message),
        preferredStyle: .alert
      )
      alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
      alert.addAction(
        UIAlertAction(
          title: String(localized: confirm),
          style: destructive ? .destructive : .default
        ) { _ in
          DispatchQueue.main.async { action() }
        }
      )
      presenter.present(alert, animated: true)
    }
  #endif
}

#if os(macOS)
  @MainActor private final class HaruConfirmationSession {
    private let id: UUID
    private let title: String
    private let message: String
    private let confirmTitle: String
    private let destructive: Bool
    private let action: @MainActor () -> Void
    private let host = NativeModalHost()
    private var view: HaruConfirmationView?
    private var isFinished = false
    private var pendingAction: (@MainActor () -> Void)?

    init(
      id: UUID,
      title: String,
      message: String,
      confirm: String,
      destructive: Bool,
      action: @escaping @MainActor () -> Void
    ) {
      self.id = id
      self.title = title
      self.message = message
      self.confirmTitle = confirm
      self.destructive = destructive
      self.action = action
    }

    func start(in window: NSWindow) {
      let view = HaruConfirmationView(
        title: title,
        message: message,
        confirm: confirmTitle,
        destructive: destructive,
        onCancel: { [weak self] in self?.cancel() },
        onConfirm: { [weak self] in self?.confirm() }
      )
      self.view = view
      host.presentOverlay(
        view,
        in: window,
        configuration: .confirmation,
        onDismiss: { [weak self] in self?.finished() },
        onEscape: { [weak self] in self?.cancel() },
        onOutsideClick: { [weak self] in self?.cancel() }
      )
      if let focus = view.initialFocusView, focus.window === window {
        window.makeFirstResponder(focus)
      }
    }

    private func cancel() {
      guard !isFinished else { return }
      pendingAction = nil
      host.dismissOverlay()
    }

    private func confirm() {
      guard !isFinished else { return }
      pendingAction = action
      host.dismissOverlay()
    }

    private func finished() {
      guard !isFinished else { return }
      isFinished = true
      let run = pendingAction
      pendingAction = nil
      view = nil
      HaruConfirmation.release(id)
      if let run {
        // Mirror sheet dismissal: run the confirmed action after the surface is gone.
        DispatchQueue.main.async { run() }
      }
    }
  }

  @MainActor private final class HaruConfirmationView: NSView, NativePresentationSized {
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
      let titleHeight = ceil(textHeight(titleLabel.stringValue, font: HaruTypography.inlineTitle, width: contentWidth))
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

import Foundation
#if os(macOS)
  import AppKit
#elseif os(iOS)
  import UIKit
#endif

/// Native confirmation dialog presenter.
/// Runs the confirmed action after dismissal so it can safely present another sheet or file panel.
@MainActor
enum ConfirmationPresenter {
  #if os(macOS)
    private static var activeSessions: [UUID: ConfirmationSession] = [:]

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
      let session = ConfirmationSession(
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
  @MainActor private final class ConfirmationSession {
    private let id: UUID
    private let title: String
    private let message: String
    private let confirmTitle: String
    private let destructive: Bool
    private let action: @MainActor () -> Void
    private let host = NativeModalHost()
    private var view: ConfirmationView?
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
      let view = ConfirmationView(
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
      ConfirmationPresenter.release(id)
      if let run {
        // Mirror sheet dismissal: run the confirmed action after the surface is gone.
        DispatchQueue.main.async { run() }
      }
    }
  }
#endif

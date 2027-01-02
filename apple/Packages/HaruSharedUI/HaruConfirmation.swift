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
    static func present(
      _ title: LocalizedStringResource,
      message: LocalizedStringResource,
      confirm: LocalizedStringResource,
      destructive: Bool = false,
      in window: NSWindow? = nil,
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

      if let window {
        alert.beginSheetModal(for: window) { response in
          guard response == .alertFirstButtonReturn else { return }
          DispatchQueue.main.async { action() }
        }
      } else {
        if alert.runModal() == .alertFirstButtonReturn {
          action()
        }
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

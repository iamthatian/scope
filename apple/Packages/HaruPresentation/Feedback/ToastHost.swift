import Combine
import Observation
#if os(macOS)
  import AppKit

  @MainActor
  func installHaruFeedback(
    _ center: FeedbackCenter,
    in window: NSWindow,
    bottomOffset: @escaping () -> CGFloat
  ) {
    guard let content = window.contentView else {
      preconditionFailure("Install feedback after setting window content")
    }
    if let existing = content.subviews.compactMap({ $0 as? FeedbackOverlay }).first {
      existing.configure(center: center, bottomOffset: bottomOffset)
      return
    }
    let overlay = FeedbackOverlay(center: center, bottomOffset: bottomOffset, frame: content.bounds)
    overlay.autoresizingMask = [.width, .height]
    content.addSubview(overlay, positioned: .above, relativeTo: nil)
    overlay.start()
  }

  private final class FeedbackOverlay: NSView {
    private var center: FeedbackCenter
    private var bottomOffset: () -> CGFloat
    private let stack = NSStackView()
    private var bottomConstraint: NSLayoutConstraint?
    private var events = Set<AnyCancellable>()
    private var hoverArea: NSTrackingArea?
    private var focusedToastIDs: Set<UUID> = []
    private var presentedAlertID: UUID?
    private var presentedConfirmationID: UUID?
    private var lastToastSignature: [ToastSignature] = []

    private struct ToastSignature: Equatable {
      let id: UUID
      let title: String
      let description: String?
      let duplicateCount: Int
      let progress: ToastProgressState?
      let dismissible: Bool
      let actionTitle: String?
    }

    init(center: FeedbackCenter, bottomOffset: @escaping () -> CGFloat, frame: CGRect) {
      self.center = center
      self.bottomOffset = bottomOffset
      super.init(frame: frame)
      stack.orientation = .vertical
      stack.alignment = .trailing
      stack.spacing = ToastStyle.itemGap
      stack.translatesAutoresizingMaskIntoConstraints = false
      addSubview(stack)
      let bottom = stack.bottomAnchor.constraint(
        equalTo: bottomAnchor,
        constant: -(ToastStyle.windowInset + bottomOffset())
      )
      bottomConstraint = bottom
      NSLayoutConstraint.activate([
        stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -ToastStyle.windowInset),
        stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: ToastStyle.windowInset),
        bottom,
      ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(center: FeedbackCenter, bottomOffset: @escaping () -> CGFloat) {
      let centerChanged = self.center !== center
      self.center = center
      self.bottomOffset = bottomOffset
      if centerChanged {
        lastToastSignature.removeAll()
        focusedToastIDs.removeAll()
        presentedAlertID = nil
        presentedConfirmationID = nil
        observe()
      } else {
        updateBottomOffset()
        render()
      }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
      let hit = super.hitTest(point)
      return (hit === self || hit === stack) ? nil : hit
    }

    override func layout() {
      super.layout()
      updateBottomOffset()
      updateHoverTracking()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      if window != nil, newWindow == nil {
        focusedToastIDs.removeAll()
        center.setInteraction(.hovered, active: false)
        center.setInteraction(.focused, active: false)
      }
      super.viewWillMove(toWindow: newWindow)
    }

    override func mouseEntered(with event: NSEvent) {
      center.setInteraction(.hovered, active: true)
    }

    override func mouseExited(with event: NSEvent) {
      center.setInteraction(.hovered, active: false)
    }

    func start() {
      let notifications = NotificationCenter.default
      notifications.publisher(for: NSApplication.didResignActiveNotification)
        .sink { [weak self] _ in self?.center.setInteraction(.windowInactive, active: true) }
        .store(in: &events)
      notifications.publisher(for: NSApplication.didBecomeActiveNotification)
        .sink { [weak self] _ in self?.center.setInteraction(.windowInactive, active: false) }
        .store(in: &events)
      if let window {
        notifications.publisher(for: NSWindow.didResignKeyNotification, object: window)
          .sink { [weak self] _ in self?.center.setInteraction(.windowInactive, active: true) }
          .store(in: &events)
        notifications.publisher(for: NSWindow.didBecomeKeyNotification, object: window)
          .sink { [weak self] _ in self?.center.setInteraction(.windowInactive, active: false) }
          .store(in: &events)
      }
      observe()
    }

    private func observe() {
      withObservationTracking {
        _ = center.displayedToasts
        _ = center.activeAlert?.id
        _ = center.confirmation?.id
      } onChange: { [weak self] in
        Task { @MainActor [weak self] in self?.observe() }
      }
      render()
    }

    private func updateBottomOffset() {
      let target = -(ToastStyle.windowInset + bottomOffset())
      if bottomConstraint?.constant != target {
        bottomConstraint?.constant = target
      }
    }

    private func updateHoverTracking() {
      if let hoverArea {
        removeTrackingArea(hoverArea)
        self.hoverArea = nil
      }
      guard !stack.arrangedSubviews.isEmpty, !stack.frame.isEmpty else {
        center.setInteraction(.hovered, active: false)
        return
      }
      let area = NSTrackingArea(
        rect: stack.frame,
        options: [.activeInKeyWindow, .mouseEnteredAndExited],
        owner: self,
        userInfo: nil
      )
      addTrackingArea(area)
      hoverArea = area
    }

    private func render() {
      updateBottomOffset()
      let toasts = center.displayedToasts
      let signature = toasts.map {
        ToastSignature(
          id: $0.id,
          title: $0.displayTitle,
          description: $0.description,
          duplicateCount: $0.duplicateCount,
          progress: $0.progress,
          dismissible: $0.dismissible,
          actionTitle: $0.action?.title
        )
      }
      if signature != lastToastSignature {
        lastToastSignature = signature
        for view in stack.arrangedSubviews {
          stack.removeArrangedSubview(view)
          view.removeFromSuperview()
        }
        let activeIDs = Set(toasts.map(\.id))
        focusedToastIDs = focusedToastIDs.intersection(activeIDs)
        center.setInteraction(.focused, active: !focusedToastIDs.isEmpty)
        for toast in toasts {
          let card = ToastCard(
            toast: toast,
            onAction: { [weak self] action in
              self?.center.performAction(action, for: toast)
            },
            onDismiss: { [weak self] in
              self?.center.dismissToast(id: toast.id)
            },
            onFocusChanged: { [weak self] focused in
              self?.handleFocusChanged(focused, for: toast.id)
            }
          )
          stack.addArrangedSubview(card)
        }
        if !toasts.isEmpty, let superview {
          superview.addSubview(self, positioned: .above, relativeTo: nil)
        }
        needsLayout = true
      }

      presentAlertIfNeeded()
      presentConfirmationIfNeeded()
    }

    private func handleFocusChanged(_ focused: Bool, for id: UUID) {
      if focused {
        focusedToastIDs.insert(id)
      } else {
        focusedToastIDs.remove(id)
      }
      center.setInteraction(.focused, active: !focusedToastIDs.isEmpty)
    }

    private func presentAlertIfNeeded() {
      guard let alert = center.activeAlert else {
        presentedAlertID = nil
        return
      }
      guard presentedAlertID != alert.id, let window else { return }
      presentedAlertID = alert.id

      let panel = NSAlert()
      panel.messageText = alert.title
      panel.informativeText = alert.message
      let primary = panel.addButton(withTitle: alert.primaryAction.title)
      if alert.primaryAction.role == .destructive {
        primary.hasDestructiveAction = true
      }
      panel.addButton(withTitle: alert.cancelTitle)
      panel.beginSheetModal(for: window) { [weak self] response in
        Task { @MainActor [weak self] in
          guard let self else { return }
          if self.center.activeAlert?.id == alert.id {
            self.center.activeAlert = nil
          }
          if self.presentedAlertID == alert.id {
            self.presentedAlertID = nil
          }
          if response == .alertFirstButtonReturn {
            alert.primaryAction.handler()
          }
        }
      }
    }

    private func presentConfirmationIfNeeded() {
      guard let confirmation = center.confirmation else {
        presentedConfirmationID = nil
        return
      }
      guard presentedConfirmationID != confirmation.id, let window else { return }
      presentedConfirmationID = confirmation.id

      let panel = NSAlert()
      panel.messageText = confirmation.title
      panel.informativeText = confirmation.message
      let primary = panel.addButton(withTitle: confirmation.primaryAction.title)
      if confirmation.primaryAction.role == .destructive {
        primary.hasDestructiveAction = true
      }
      if let secondary = confirmation.secondaryAction {
        let secondaryButton = panel.addButton(withTitle: secondary.title)
        if secondary.role == .destructive {
          secondaryButton.hasDestructiveAction = true
        }
      }
      panel.addButton(withTitle: confirmation.cancelTitle)
      panel.beginSheetModal(for: window) { [weak self] response in
        Task { @MainActor [weak self] in
          guard let self else { return }
          if self.center.confirmation?.id == confirmation.id {
            self.center.confirmation = nil
          }
          if self.presentedConfirmationID == confirmation.id {
            self.presentedConfirmationID = nil
          }
          if response == .alertFirstButtonReturn {
            confirmation.primaryAction.handler()
          } else if response == .alertSecondButtonReturn, let secondary = confirmation.secondaryAction {
            secondary.handler()
          }
        }
      }
    }
  }
#else
  import UIKit

  @MainActor
  func installHaruFeedback(
    _ center: FeedbackCenter,
    in window: UIWindow,
    bottomOffset: @escaping () -> CGFloat
  ) {
    if let existing = window.subviews.compactMap({ $0 as? FeedbackOverlay }).first {
      existing.configure(center: center, bottomOffset: bottomOffset)
      return
    }
    let overlay = FeedbackOverlay(center: center, bottomOffset: bottomOffset, frame: window.bounds)
    overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    window.addSubview(overlay)
    overlay.start()
  }

  private final class FeedbackOverlay: UIView {
    private var hub: FeedbackCenter
    private var bottomOffset: () -> CGFloat
    private let stack = UIStackView()
    private var bottomConstraint: NSLayoutConstraint?
    private var events = Set<AnyCancellable>()
    private var focusedToastIDs: Set<UUID> = []
    private var presentedAlertID: UUID?
    private var presentedConfirmationID: UUID?
    private var lastToastSignature: [ToastSignature] = []

    private struct ToastSignature: Equatable {
      let id: UUID
      let title: String
      let description: String?
      let duplicateCount: Int
      let progress: ToastProgressState?
      let dismissible: Bool
      let actionTitle: String?
    }

    init(center: FeedbackCenter, bottomOffset: @escaping () -> CGFloat, frame: CGRect) {
      self.hub = center
      self.bottomOffset = bottomOffset
      super.init(frame: frame)
      backgroundColor = .clear
      isOpaque = false
      stack.axis = .vertical
      stack.alignment = .center
      stack.spacing = ToastStyle.itemGap
      stack.translatesAutoresizingMaskIntoConstraints = false
      addSubview(stack)
      let bottom = stack.bottomAnchor.constraint(
        equalTo: safeAreaLayoutGuide.bottomAnchor,
        constant: -(12 + bottomOffset())
      )
      bottomConstraint = bottom
      NSLayoutConstraint.activate([
        stack.centerXAnchor.constraint(equalTo: centerXAnchor),
        stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: ToastStyle.windowInset),
        stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -ToastStyle.windowInset),
        bottom,
      ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(center: FeedbackCenter, bottomOffset: @escaping () -> CGFloat) {
      let centerChanged = self.hub !== center
      self.hub = center
      self.bottomOffset = bottomOffset
      if centerChanged {
        lastToastSignature.removeAll()
        focusedToastIDs.removeAll()
        presentedAlertID = nil
        presentedConfirmationID = nil
        observe()
      } else {
        updateBottomOffset()
        render()
      }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
      let hit = super.hitTest(point, with: event)
      return (hit === self || hit === stack) ? nil : hit
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      updateBottomOffset()
    }

    override func willMove(toWindow newWindow: UIWindow?) {
      if window != nil, newWindow == nil {
        focusedToastIDs.removeAll()
        hub.setInteraction(.focused, active: false)
      }
      super.willMove(toWindow: newWindow)
    }

    func start() {
      let notifications = NotificationCenter.default
      notifications.publisher(for: UIApplication.willResignActiveNotification)
        .sink { [weak self] _ in self?.hub.setInteraction(.windowInactive, active: true) }
        .store(in: &events)
      notifications.publisher(for: UIApplication.didBecomeActiveNotification)
        .sink { [weak self] _ in self?.hub.setInteraction(.windowInactive, active: false) }
        .store(in: &events)
      observe()
    }

    private func observe() {
      withObservationTracking {
        _ = hub.displayedToasts
        _ = hub.activeAlert?.id
        _ = hub.confirmation?.id
      } onChange: { [weak self] in
        Task { @MainActor [weak self] in self?.observe() }
      }
      render()
    }

    private func updateBottomOffset() {
      let target = -(12 + bottomOffset())
      if bottomConstraint?.constant != target {
        bottomConstraint?.constant = target
      }
    }

    private func render() {
      updateBottomOffset()
      let toasts = hub.displayedToasts
      let signature = toasts.map {
        ToastSignature(
          id: $0.id,
          title: $0.displayTitle,
          description: $0.description,
          duplicateCount: $0.duplicateCount,
          progress: $0.progress,
          dismissible: $0.dismissible,
          actionTitle: $0.action?.title
        )
      }
      if signature != lastToastSignature {
        lastToastSignature = signature
        for view in stack.arrangedSubviews {
          stack.removeArrangedSubview(view)
          view.removeFromSuperview()
        }
        let activeIDs = Set(toasts.map(\.id))
        focusedToastIDs = focusedToastIDs.intersection(activeIDs)
        hub.setInteraction(.focused, active: !focusedToastIDs.isEmpty)
        for toast in toasts {
          let card = ToastCard(
            toast: toast,
            onAction: { [weak self] action in
              self?.hub.performAction(action, for: toast)
            },
            onDismiss: { [weak self] in
              self?.hub.dismissToast(id: toast.id)
            },
            onFocusChanged: { [weak self] focused in
              self?.handleFocusChanged(focused, for: toast.id)
            }
          )
          stack.addArrangedSubview(card)
        }
        if !toasts.isEmpty {
          superview?.bringSubviewToFront(self)
        }
      }

      presentAlertIfNeeded()
      presentConfirmationIfNeeded()
    }

    private func handleFocusChanged(_ focused: Bool, for id: UUID) {
      if focused {
        focusedToastIDs.insert(id)
      } else {
        focusedToastIDs.remove(id)
      }
      hub.setInteraction(.focused, active: !focusedToastIDs.isEmpty)
    }

    private func topPresenter() -> UIViewController? {
      var presenter = window?.rootViewController
      while let next = presenter?.presentedViewController {
        presenter = next
      }
      return presenter
    }

    private func actionStyle(for role: FeedbackAction.Role) -> UIAlertAction.Style {
      switch role {
      case .normal: .default
      case .destructive: .destructive
      case .cancel: .cancel
      }
    }

    private func presentAlertIfNeeded() {
      guard let alert = hub.activeAlert else {
        presentedAlertID = nil
        return
      }
      guard presentedAlertID != alert.id, let presenter = topPresenter() else { return }
      presentedAlertID = alert.id

      let controller = UIAlertController(title: alert.title, message: alert.message, preferredStyle: .alert)
      controller.addAction(
        UIAlertAction(title: alert.primaryAction.title, style: actionStyle(for: alert.primaryAction.role)) { [weak self] _ in
          guard let self else { return }
          if self.hub.activeAlert?.id == alert.id {
            self.hub.activeAlert = nil
          }
          if self.presentedAlertID == alert.id {
            self.presentedAlertID = nil
          }
          alert.primaryAction.handler()
        }
      )
      controller.addAction(
        UIAlertAction(title: alert.cancelTitle, style: .cancel) { [weak self] _ in
          guard let self else { return }
          if self.hub.activeAlert?.id == alert.id {
            self.hub.activeAlert = nil
          }
          if self.presentedAlertID == alert.id {
            self.presentedAlertID = nil
          }
        }
      )
      presenter.present(controller, animated: true)
    }

    private func presentConfirmationIfNeeded() {
      guard let confirmation = hub.confirmation else {
        presentedConfirmationID = nil
        return
      }
      guard presentedConfirmationID != confirmation.id, let presenter = topPresenter() else { return }
      presentedConfirmationID = confirmation.id

      let controller = UIAlertController(
        title: confirmation.title,
        message: confirmation.message,
        preferredStyle: .actionSheet
      )
      controller.addAction(
        UIAlertAction(title: confirmation.primaryAction.title, style: actionStyle(for: confirmation.primaryAction.role)) { [weak self] _ in
          guard let self else { return }
          if self.hub.confirmation?.id == confirmation.id {
            self.hub.confirmation = nil
          }
          if self.presentedConfirmationID == confirmation.id {
            self.presentedConfirmationID = nil
          }
          confirmation.primaryAction.handler()
        }
      )
      if let secondary = confirmation.secondaryAction {
        controller.addAction(
          UIAlertAction(title: secondary.title, style: actionStyle(for: secondary.role)) { [weak self] _ in
            guard let self else { return }
            if self.hub.confirmation?.id == confirmation.id {
              self.hub.confirmation = nil
            }
            if self.presentedConfirmationID == confirmation.id {
              self.presentedConfirmationID = nil
            }
            secondary.handler()
          }
        )
      }
      controller.addAction(
        UIAlertAction(title: confirmation.cancelTitle, style: .cancel) { [weak self] _ in
          guard let self else { return }
          if self.hub.confirmation?.id == confirmation.id {
            self.hub.confirmation = nil
          }
          if self.presentedConfirmationID == confirmation.id {
            self.presentedConfirmationID = nil
          }
        }
      )
      if let popover = controller.popoverPresentationController, let window {
        popover.sourceView = window
        popover.sourceRect = CGRect(x: window.bounds.midX, y: window.bounds.maxY - 40, width: 1, height: 1)
        popover.permittedArrowDirections = []
      }
      presenter.present(controller, animated: true)
    }
  }
#endif

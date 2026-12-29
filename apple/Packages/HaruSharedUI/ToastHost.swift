import SwiftUI

/// Compact, window-scoped toast host.
/// - Displays at most one transient toast plus any independent active operation feedback.
/// - macOS: bottom-right window overlay, pauses expiration timers on hover/focus/window-inactive.
/// - iOS: bottom-center overlay above navigation & keyboard safe areas.
/// - No expandable stack, no pending-message counter, no collapse controls.
struct ToastHost: View {
  let center: FeedbackCenter
  var bottomOffset: CGFloat = 0

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.scenePhase) private var scenePhase
  @SwiftUI.State private var focusedToastIDs: Set<UUID> = []

  private var toasts: [ToastModel] {
    center.displayedToasts
  }

  private var cardTransition: AnyTransition {
    if reduceMotion {
      return .opacity
    }
    return .asymmetric(
      insertion: .opacity.combined(with: .offset(y: 6)),
      removal: .opacity
    )
  }

  var body: some View {
    if !toasts.isEmpty {
      VStack(alignment: horizontalAlignment, spacing: ToastStyle.itemGap) {
        ForEach(toasts) { toast in
          ToastCard(
            toast: toast,
            onAction: { action in
              center.performAction(action, for: toast)
            },
            onDismiss: {
              withAnimation(ToastStyle.exitAnimation(reduceMotion: reduceMotion)) {
                center.dismissToast(id: toast.id)
              }
            },
            onFocusChanged: { focused in
              handleFocusChanged(focused, for: toast.id)
            }
          )
          .transition(cardTransition)
        }
      }
      #if os(macOS)
        .onHover { hovering in
          center.setInteraction(.hovered, active: hovering)
        }
      #endif
      .padding(hostEdgeInsets)
      .animation(
        ToastStyle.enterAnimation(reduceMotion: reduceMotion),
        value: toasts.map(\.id)
      )
      .onChange(of: scenePhase) { _, phase in
        center.setInteraction(.windowInactive, active: phase != .active)
      }
      #if os(macOS)
        .onReceive(
          NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)
        ) { _ in
          center.setInteraction(.windowInactive, active: true)
        }
        .onReceive(
          NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
        ) { _ in
          center.setInteraction(.windowInactive, active: false)
        }
      #endif
      .onDisappear {
        focusedToastIDs.removeAll()
        center.setInteraction(.hovered, active: false)
        center.setInteraction(.focused, active: false)
      }
    }
  }

  private var horizontalAlignment: HorizontalAlignment {
    #if os(macOS)
      .trailing
    #else
      .center
    #endif
  }

  private var hostEdgeInsets: EdgeInsets {
    #if os(macOS)
      EdgeInsets(
        top: 0,
        leading: ToastStyle.windowInset,
        bottom: ToastStyle.windowInset + bottomOffset,
        trailing: ToastStyle.windowInset
      )
    #else
      EdgeInsets(
        top: 0,
        leading: ToastStyle.windowInset,
        bottom: 12 + bottomOffset,
        trailing: ToastStyle.windowInset
      )
    #endif
  }

  private func handleFocusChanged(_ focused: Bool, for id: UUID) {
    if focused {
      focusedToastIDs.insert(id)
    } else {
      focusedToastIDs.remove(id)
    }
    center.setInteraction(.focused, active: !focusedToastIDs.isEmpty)
  }
}

// MARK: - Window-Scoped Host Modifier

struct ToastHostModifier: ViewModifier {
  let center: FeedbackCenter
  var bottomOffset: CGFloat = 0

  @SwiftUI.State private var pendingConfirmationAction: (@MainActor () -> Void)?

  private var hostAlignment: Alignment {
    #if os(macOS)
      .bottomTrailing
    #else
      .bottom
    #endif
  }

  func body(content: Content) -> some View {
    content
      .overlay(alignment: hostAlignment) {
        ToastHost(center: center, bottomOffset: bottomOffset)
      }
      .alert(
        center.activeAlert?.title ?? "",
        isPresented: Binding(
          get: { center.activeAlert != nil },
          set: { if !$0 { center.activeAlert = nil } }
        ),
        presenting: center.activeAlert
      ) { alert in
        Button(
          alert.primaryAction.title,
          role: alert.primaryAction.role == .destructive ? .destructive : nil
        ) {
          alert.primaryAction.handler()
        }
        Button(alert.cancelTitle, role: .cancel) {}
      } message: { alert in
        Text(alert.message)
      }
      #if os(macOS)
        .sheet(
          item: Binding(
            get: { center.confirmation },
            set: { center.confirmation = $0 }
          ),
          onDismiss: {
            let run = pendingConfirmationAction
            pendingConfirmationAction = nil
            run?()
          }
        ) { confirmation in
          FeedbackConfirmationSheet(confirmation: confirmation) { action in
            pendingConfirmationAction = action.handler
            center.confirmation = nil
          } onCancel: {
            center.confirmation = nil
          }
        }
      #else
        .confirmationDialog(
          center.confirmation?.title ?? "",
          isPresented: Binding(
            get: { center.confirmation != nil },
            set: { if !$0 { center.confirmation = nil } }
          ),
          titleVisibility: .visible,
          presenting: center.confirmation
        ) { confirmation in
          Button(
            confirmation.primaryAction.title,
            role: confirmation.primaryAction.role == .destructive ? .destructive : nil
          ) {
            confirmation.primaryAction.handler()
          }
          if let secondary = confirmation.secondaryAction {
            Button(
              secondary.title,
              role: secondary.role == .destructive ? .destructive : nil
            ) {
              secondary.handler()
            }
          }
          Button(confirmation.cancelTitle, role: .cancel) {}
        } message: { confirmation in
          Text(confirmation.message)
        }
      #endif
  }
}

#if os(macOS)
  private struct FeedbackConfirmationSheet: View {
    let confirmation: FeedbackConfirmation
    let onChoose: (FeedbackAction) -> Void
    let onCancel: () -> Void

    var body: some View {
      VStack(alignment: .leading, spacing: 14) {
        Text(confirmation.title)
          .font(HaruTypography.inlineTitle)
          .accessibilityAddTraits(.isHeader)
        Text(confirmation.message)
          .font(HaruTypography.input)
          .foregroundStyle(HaruColors.textSecondary)
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 8) {
            Spacer(minLength: 0)
            buttons
          }
          VStack(alignment: .trailing, spacing: 8) {
            buttons
          }
          .frame(maxWidth: .infinity, alignment: .trailing)
        }
      }
      .padding(20)
      .frame(width: 400)
      .fixedSize(horizontal: false, vertical: true)
      .background(Paper())
      .haruTooltipHost()
    }

    @ViewBuilder
    private var buttons: some View {
      HaruButton(verbatim: confirmation.cancelTitle, role: .cancel) {
        onCancel()
      }
      .buttonStyle(.haru(.secondary, scale: .compact))
      .keyboardShortcut(.cancelAction)

      if let secondary = confirmation.secondaryAction {
        HaruButton(
          verbatim: secondary.title,
          role: secondary.role == .destructive ? .destructive : nil
        ) {
          onChoose(secondary)
        }
        .buttonStyle(.haru(secondary.role == .destructive ? .destructive : .secondary, scale: .compact))
      }

      HaruButton(
        verbatim: confirmation.primaryAction.title,
        role: confirmation.primaryAction.role == .destructive ? .destructive : nil
      ) {
        onChoose(confirmation.primaryAction)
      }
      .buttonStyle(.haru(confirmation.primaryAction.role == .destructive ? .destructive : .primary, scale: .compact))
      .keyboardShortcut(.defaultAction)
    }
  }
#endif

extension View {
  /// Hosts Haru's compact toast overlay, confirmation dialogs, and native modal alerts
  /// at the window root without displacing layout or intercepting unrelated pointer/scroll events.
  func haruFeedbackHost(_ center: FeedbackCenter, bottomOffset: CGFloat = 0) -> some View {
    modifier(ToastHostModifier(center: center, bottomOffset: bottomOffset))
  }
}

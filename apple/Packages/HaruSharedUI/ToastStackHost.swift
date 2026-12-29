import SwiftUI

/// Window-scoped collapsible toast stack overlay host.
/// - macOS: bottom-right window overlay, expands on hover with flicker-free delayed collapse.
/// - iOS: bottom-center overlay above navigation & keyboard safe areas, expands on tap affordance.
/// - Transparent overlay regions never intercept clicks or scrolling.
/// - Pauses timers when the window/scene becomes inactive.
struct ToastStackHost: View {
  let center: FeedbackCenter
  var bottomOffset: CGFloat = 0

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.scenePhase) private var scenePhase
  @SwiftUI.State private var collapseTask: Task<Void, Never>?
  @SwiftUI.State private var focusedToastIDs: Set<UUID> = []

  private var visible: [ToastModel] {
    center.visibleToasts
  }

  private var isExpanded: Bool {
    center.isExpanded && visible.count > 1
  }

  private var hiddenCount: Int {
    let behindFront = max(0, visible.count - 1)
    return behindFront + center.pendingToastCount
  }

  private var cardTransition: AnyTransition {
    if reduceMotion {
      return .opacity
    }
    return .asymmetric(
      insertion: .opacity
        .combined(with: .offset(y: 12))
        .combined(with: .scale(scale: 0.96, anchor: .bottom)),
      removal: .opacity
        .combined(with: .offset(x: 16))
    )
  }

  var body: some View {
    if !visible.isEmpty {
      VStack(alignment: stackHorizontalAlignment, spacing: 6) {
        if isExpanded {
          expandedControlsBar
            .transition(.opacity)
        } else if hiddenCount > 0 {
          collapsedAffordancePill
            .transition(.opacity)
        }

        ToastStackLayout(isExpanded: isExpanded) {
          ForEach(Array(visible.enumerated()), id: \.element.id) { index, toast in
            ToastCard(
              toast: toast,
              index: index,
              isExpanded: isExpanded,
              reduceMotion: reduceMotion,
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
              },
              onDragStateChanged: { dragging in
                center.setInteraction(.dragging, active: dragging)
              },
              onTapCollapsed: {
                if visible.count > 1 {
                  withAnimation(ToastStyle.expandAnimation(reduceMotion: reduceMotion)) {
                    center.isExpanded = true
                  }
                }
              }
            )
            .zIndex(Double(visible.count - index))
            .transition(cardTransition)
          }
        }
      }
      #if os(macOS)
        .frame(maxWidth: ToastStyle.desktopWidth)
      #else
        .frame(maxWidth: ToastStyle.mobileMaxWidth)
      #endif
      .contentShape(Rectangle())
      #if os(macOS)
        .onHover { hovering in
          handleHover(hovering)
        }
      #endif
      .padding(hostEdgeInsets)
      .animation(
        ToastStyle.enterAnimation(reduceMotion: reduceMotion),
        value: visible.map(\.id)
      )
      .animation(
        ToastStyle.expandAnimation(reduceMotion: reduceMotion),
        value: isExpanded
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
        collapseTask?.cancel()
        collapseTask = nil
      }
    }
  }

  private var stackHorizontalAlignment: HorizontalAlignment {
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

  // MARK: - Stack Affordances

  private var collapsedAffordancePill: some View {
    Button {
      if visible.count > 1 {
        withAnimation(ToastStyle.expandAnimation(reduceMotion: reduceMotion)) {
          center.isExpanded = true
        }
      }
    } label: {
      HStack(spacing: 4) {
        Text(hiddenCount == 1 ? "1 more message" : "\(hiddenCount) more messages")
          .font(.caption.weight(.medium))
          .foregroundStyle(.secondary)
        if visible.count > 1 {
          Image(systemName: "chevron.up")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(.tertiary)
        }
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 4)
      .background(ToastStyle.pillBackground, in: Capsule())
      .overlay(Capsule().stroke(HaruSemantic.divider, lineWidth: 0.75))
      .shadow(color: HaruColors.blackOverlay(opacity: 0.06), radius: 4, x: 0, y: 2)
    }
    .buttonStyle(.plain)
    .haruTooltip(String(localized: "Show more messages"))
    .accessibilityLabel(
      hiddenCount == 1
        ? "Expand stack, 1 more message"
        : "Expand stack, \(hiddenCount) more messages"
    )
  }

  private var expandedControlsBar: some View {
    HStack(spacing: 8) {
      if center.pendingToastCount > 0 {
        Text("+\(center.pendingToastCount) queued")
          .font(.caption.weight(.medium))
          .foregroundStyle(.secondary)
      }

      Spacer(minLength: 0)

      Button {
        withAnimation(ToastStyle.expandAnimation(reduceMotion: reduceMotion)) {
          center.isExpanded = false
        }
      } label: {
        Label("Collapse", systemImage: "chevron.down")
          .font(.caption.weight(.medium))
          .foregroundStyle(.secondary)
          .padding(.horizontal, 9)
          .padding(.vertical, 4)
          .background(ToastStyle.pillBackground, in: Capsule())
          .overlay(Capsule().stroke(HaruSemantic.divider, lineWidth: 0.75))
      }
      .buttonStyle(.plain)
      .haruTooltip(String(localized: "Collapse"))

      Button {
        withAnimation(ToastStyle.exitAnimation(reduceMotion: reduceMotion)) {
          center.dismissAllToasts()
        }
      } label: {
        Text("Clear all")
          .font(.caption.weight(.medium))
          .foregroundStyle(.secondary)
          .padding(.horizontal, 9)
          .padding(.vertical, 4)
          .background(ToastStyle.pillBackground, in: Capsule())
          .overlay(Capsule().stroke(HaruSemantic.divider, lineWidth: 0.75))
      }
      .buttonStyle(.plain)
      .haruTooltip(String(localized: "Clear all"))
    }
  }

  // MARK: - Interaction Handlers

  #if os(macOS)
    private func handleHover(_ hovering: Bool) {
      collapseTask?.cancel()
      collapseTask = nil

      if hovering {
        center.setInteraction(.hovered, active: true)
        if visible.count > 1 && !center.isExpanded {
          withAnimation(ToastStyle.expandAnimation(reduceMotion: reduceMotion)) {
            center.isExpanded = true
          }
        }
      } else {
        collapseTask = Task { @MainActor in
          try? await Task.sleep(for: ToastStyle.hoverCollapseDelay)
          guard !Task.isCancelled else { return }
          if center.isExpanded && focusedToastIDs.isEmpty {
            withAnimation(ToastStyle.expandAnimation(reduceMotion: reduceMotion)) {
              center.isExpanded = false
            }
          }
          center.setInteraction(.hovered, active: false)
        }
      }
    }
  #endif

  private func handleFocusChanged(_ focused: Bool, for id: UUID) {
    if focused {
      focusedToastIDs.insert(id)
    } else {
      focusedToastIDs.remove(id)
    }
    let anyFocused = !focusedToastIDs.isEmpty
    center.setInteraction(.focused, active: anyFocused)
    if anyFocused && visible.count > 1 && !center.isExpanded {
      withAnimation(ToastStyle.expandAnimation(reduceMotion: reduceMotion)) {
        center.isExpanded = true
      }
    }
  }
}

// MARK: - Window-Scoped Host Modifier

struct ToastHostModifier: ViewModifier {
  let center: FeedbackCenter
  var bottomOffset: CGFloat = 0

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var hostAlignment: Alignment {
    #if os(macOS)
      .bottomTrailing
    #else
      .bottom
    #endif
  }

  func body(content: Content) -> some View {
    content
      // Collapse expanded stack when tapping outside without consuming unrelated actions.
      .simultaneousGesture(
        TapGesture().onEnded {
          if center.isExpanded {
            withAnimation(ToastStyle.expandAnimation(reduceMotion: reduceMotion)) {
              center.isExpanded = false
            }
          }
        }
      )
      .overlay(alignment: hostAlignment) {
        ToastStackHost(center: center, bottomOffset: bottomOffset)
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
  }
}

extension View {
  /// Hosts Haru's collapsible toast stack and native modal alert presenter at the window root
  /// without displacing layout or intercepting unrelated pointer/scroll events.
  func haruFeedbackHost(_ center: FeedbackCenter, bottomOffset: CGFloat = 0) -> some View {
    modifier(ToastHostModifier(center: center, bottomOffset: bottomOffset))
  }
}

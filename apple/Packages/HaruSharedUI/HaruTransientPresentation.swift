import SwiftUI

/// Window- or scene-scoped coordinator for transient selection popovers.
/// Opening a peer selector closes the currently open peer in the same window
/// without interfering with other open windows or legitimate nested presentations.
@MainActor
final class HaruPresentationCoordinator: ObservableObject {
  struct Peer: Equatable {
    let id: String
    let lifetime = UUID()
  }

  @Published private(set) var activePeer: Peer?
  var activePeerID: String? { activePeer?.id }

  @discardableResult
  func open(peerID: String, allowNesting: Bool = false) -> Peer? {
    guard !allowNesting else { return nil }
    let peer = Peer(id: peerID)
    activePeer = peer
    return peer
  }

  func close(_ peer: Peer?) {
    if let peer, peer == activePeer { activePeer = nil }
  }

  func closeAll() { activePeer = nil }

  func isPeerActive(_ peerID: String) -> Bool {
    activePeerID == peerID
  }
}

private struct HaruPresentationCoordinatorKey: EnvironmentKey {
  static let defaultValue: HaruPresentationCoordinator? = nil
}

extension EnvironmentValues {
  /// Optional scene/window-scoped transient presentation coordinator.
  var haruPresentationCoordinator: HaruPresentationCoordinator? {
    get { self[HaruPresentationCoordinatorKey.self] }
    set { self[HaruPresentationCoordinatorKey.self] = newValue }
  }
}

/// Installs a dedicated `HaruPresentationCoordinator` for a window, scene, or inspector scope.
struct HaruPresentationScope: ViewModifier {
  @StateObject private var coordinator = HaruPresentationCoordinator()

  func body(content: Content) -> some View {
    content.environment(\.haruPresentationCoordinator, coordinator)
  }
}

/// Anchored transient popover modifier that coordinates peer dismissal within a window,
/// adapts to sheets on compact iOS widths, dismisses when the anchor disappears,
/// and invokes an optional focus-restoration callback on dismissal.
struct HaruAnchoredPopoverModifier<PopoverContent: View>: ViewModifier {
  var native = false
  let id: String
  @Binding var isPresented: Bool
  var edge: Edge = .bottom
  var anchor: PopoverAttachmentAnchor = .rect(.bounds)
  var allowNesting: Bool = false
  var onDismiss: (() -> Void)? = nil
  @ViewBuilder let popoverContent: () -> PopoverContent

  @SwiftUI.State private var peer: HaruPresentationCoordinator.Peer?
  @Environment(\.haruPresentationCoordinator) private var coordinator
  @Environment(\.haruTooltipCoordinator) private var tooltipCoordinator

  func body(content: Content) -> some View {
    Group {
      if native {
        content.background {
          NativePopoverAnchor(shown: $isPresented) {
            AnyView(popoverContent().background(HaruColors.surfacePopover).haruTooltipHost())
          }
        }
      } else {
        content
          .popover(
            isPresented: $isPresented,
            attachmentAnchor: anchor,
            arrowEdge: edge
          ) {
            popoverContent()
              .background(HaruColors.surfacePopover)
              #if !os(macOS)
                .presentationCompactAdaptation(.sheet)
              #endif
              .haruTooltipHost()
          }
          #if os(macOS) && TASKS
            // Skip the system reveal for transient menus without affecting sheet or content updates.
            .transaction(value: isPresented) { transaction in
              transaction.disablesAnimations = true
            }
          #endif
      }
    }
      .onChange(of: isPresented) { wasPresented, nowPresented in
        if nowPresented {
          tooltipCoordinator?.dismiss(reason: .competingPresentation)
          peer = coordinator?.open(peerID: id, allowNesting: allowNesting)
        } else {
          coordinator?.close(peer)
          peer = nil
          if wasPresented {
            onDismiss?()
          }
        }
      }
      .onChange(of: coordinator?.activePeer) { _, active in
        guard !allowNesting, isPresented, let peer, active != peer else { return }
        isPresented = false
      }
      .onDisappear {
        if isPresented {
          isPresented = false
          coordinator?.close(peer)
          peer = nil
        }
      }
  }
}

extension View {
  /// Creates a scene- or window-scoped transient presentation boundary.
  func haruPresentationScope() -> some View {
    modifier(HaruPresentationScope())
  }

  /// Presents an anchored transient popover with peer coordination, compact iOS adaptation,
  /// anchor-removal dismissal, and optional focus restoration.
  func haruAnchoredPopover<Content: View>(
    native: Bool = false,
    id: String,
    isPresented: Binding<Bool>,
    edge: Edge = .bottom,
    anchor: PopoverAttachmentAnchor = .rect(.bounds),
    allowNesting: Bool = false,
    onDismiss: (() -> Void)? = nil,
    @ViewBuilder content: @escaping () -> Content
  ) -> some View {
    modifier(
      HaruAnchoredPopoverModifier(
        native: native,
        id: id,
        isPresented: isPresented,
        edge: edge,
        anchor: anchor,
        allowNesting: allowNesting,
        onDismiss: onDismiss,
        popoverContent: content
      )
    )
  }
}

#if os(macOS) && (TASKS || NOTES)
// Keep the trigger mounted for hit testing and accessibility. Only the active
// row needs a popover host, peer observation and dismissal handlers.
private struct HaruRowPopover<Panel: View>: View {
  @Binding var requested: Bool
  let anchor: PopoverAttachmentAnchor
  let allowNesting: Bool
  @ViewBuilder let panel: (Binding<Bool>) -> Panel
  @SwiftUI.State private var presented = false
  @SwiftUI.State private var id = UUID().uuidString

  var body: some View {
    Color.clear
      .haruAnchoredPopover(id: id, isPresented: $presented, anchor: anchor,
        allowNesting: allowNesting, onDismiss: { requested = false }) {
        panel($presented)
      }
      .onAppear { presented = true }
      .onDisappear { requested = false }
  }
}

extension View {
  func haruRowPopover<Panel: View>(
    requested: Binding<Bool>, anchor: PopoverAttachmentAnchor = .rect(.bounds),
    allowNesting: Bool = false, @ViewBuilder panel: @escaping (Binding<Bool>) -> Panel
  ) -> some View {
    background {
      if requested.wrappedValue {
        HaruRowPopover(requested: requested, anchor: anchor, allowNesting: allowNesting, panel: panel)
      }
    }
  }
}
#endif

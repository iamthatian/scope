import SwiftUI

// A reused hosting view has its own SwiftUI global coordinate space.
// Retain a stable converter per host so unrelated row updates don't
// invalidate every tooltip's environment.
final class HaruTooltipAnchor {
  let convert: @MainActor (CGRect) -> CGRect
  let tracking: @MainActor () -> Bool

  init(tracking: @escaping @MainActor () -> Bool = { true }, _ convert: @escaping @MainActor (CGRect) -> CGRect) {
    self.convert = convert
    self.tracking = tracking
  }
}

extension EnvironmentValues {
  @Entry var haruTooltipAnchor: HaruTooltipAnchor? = nil
}

/// Attaches a coordinated custom tooltip to a trigger view.
/// - Desktop (macOS) and iPad with pointer: hover triggers the window-scoped `TooltipCoordinator`.
/// - Touch-only iPhone: no fake long-press tooltip is attached.
/// - Never attaches a competing native `.help()` when a `TooltipCoordinator` is present.
struct HaruTooltipModifier: ViewModifier {
  let content: HaruTooltipContent
  let groupID: String?
  let isEnabled: Bool

  @Environment(\.haruTooltipAnchor) private var anchor
  @Environment(\.haruTooltipCoordinator) private var coordinator
  @Environment(\.haruCommandRegistry) private var registry
  // A lazily materialized row may disappear without ever receiving hover.
  // Allocate its coordinator identity only when it can register an anchor.
  @SwiftUI.State private var triggerID: UUID?
  @SwiftUI.State private var isHovering = false

  private var shouldShow: Bool {
    isEnabled && !content.isEmpty
  }

  func body(content view: Content) -> some View {
    if coordinator != nil {
      coordinated(view)
    } else {
      #if os(macOS)
        let resolved = content.resolved(using: registry ?? .shared)
        view.help(shouldShow ? resolved.nativeHelp : "")
      #else
        view
      #endif
    }
  }

  private func coordinated(_ view: Content) -> some View {
    view
      .haruHover(tracking: anchor?.tracking() ?? true, cancel: {
        isHovering = false
        if let triggerID { coordinator?.invalidateTrigger(id: triggerID) }
      }) { hovering in
        guard isHovering != hovering, !hovering || shouldShow else { return }
        isHovering = hovering
        if hovering {
          if triggerID == nil { triggerID = UUID() }
        } else if let triggerID {
          coordinator?.pointerExited(id: triggerID)
        }
      }
      .background {
        // Most controls in a scrolling list never receive a pointer.
        // Install cleanup after first hover and keep it through exit grace.
        if let triggerID {
          Color.clear
            .allowsHitTesting(false)
            .onChange(of: shouldShow) { _, enabled in
              if !enabled {
                isHovering = false
                coordinator?.invalidateTrigger(id: triggerID)
              }
            }
            .onDisappear {
              isHovering = false
              coordinator?.invalidateTrigger(id: triggerID)
            }
          if isHovering && shouldShow {
            GeometryReader { proxy in
              let frame = proxy.frame(in: .global)
              let rect = anchor?.convert(frame) ?? frame
              Color.clear
                .onChange(of: content, initial: true) { previous, current in
                  #if os(macOS)
                    guard previous == current else {
                      isHovering = false
                      coordinator?.invalidateTrigger(id: triggerID)
                      return
                    }
                  #endif
                  guard isHovering, shouldShow else { return }
                  coordinator?.request(id: triggerID, content: content, anchorRect: rect, groupID: groupID)
                }
                .onChange(of: rect) {
                  guard isHovering && shouldShow else { return }
                  #if os(macOS)
                    isHovering = false
                    coordinator?.invalidateTrigger(id: triggerID)
                  #else
                    coordinator?.updateAnchor(id: triggerID, rect: rect)
                  #endif
                }
            }.allowsHitTesting(false)
          }
        }
      }
      .simultaneousGesture(
        triggerID == nil ? nil : TapGesture().onEnded {
          if let triggerID, coordinator?.phase.activeRequest?.id == AnyHashable(triggerID) {
            coordinator?.dismiss(reason: .activated)
          }
        }
      )
  }
}

// MARK: - Public View API

extension View {
  /// Attaches a single-line or shortcut tooltip to this control.
  func haruTooltip(
    _ title: String,
    description: String? = nil,
    shortcut: HaruKeyboardShortcut? = nil,
    placement: TooltipPlacement = .automatic,
    group: String? = nil,
    when condition: Bool = true
  ) -> some View {
    modifier(
      HaruTooltipModifier(
        content: HaruTooltipContent(
          title: title,
          description: description,
          shortcut: shortcut,
          preferredPlacement: placement
        ),
        groupID: group,
        isEnabled: condition
      )
    )
  }

  /// Attaches a title + description tooltip (e.g., for unfamiliar properties or concepts).
  func haruTooltip(
    title: String,
    description: String?,
    shortcut: HaruKeyboardShortcut? = nil,
    placement: TooltipPlacement = .automatic,
    group: String? = nil,
    when condition: Bool = true
  ) -> some View {
    modifier(
      HaruTooltipModifier(
        content: HaruTooltipContent(
          title: title,
          description: description,
          shortcut: shortcut,
          preferredPlacement: placement
        ),
        groupID: group,
        isEnabled: condition
      )
    )
  }

  /// Attaches a command-registry-backed tooltip whose keyboard shortcut updates automatically
  /// whenever the command is remapped.
  func haruTooltip(
    command: HaruCommandID,
    title: String? = nil,
    description: String? = nil,
    placement: TooltipPlacement = .automatic,
    group: String? = nil,
    when condition: Bool = true
  ) -> some View {
    modifier(
      HaruTooltipModifier(
        content: .command(
          command,
          titleOverride: title,
          description: description,
          preferredPlacement: placement
        ),
        groupID: group,
        isEnabled: condition
      )
    )
  }

  /// Attaches a prebuilt `HaruTooltipContent` descriptor.
  func haruTooltip(
    _ content: HaruTooltipContent,
    group: String? = nil,
    when condition: Bool = true
  ) -> some View {
    modifier(
      HaruTooltipModifier(
        content: content,
        groupID: group,
        isEnabled: condition
      )
    )
  }
}

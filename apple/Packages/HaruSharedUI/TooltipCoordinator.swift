import CoreGraphics
import Foundation
import SwiftUI

/// Snapshot of a pending or visible tooltip presentation request.
struct TooltipRequest: Equatable {
  let id: AnyHashable
  var content: HaruTooltipContent
  var anchorRect: CGRect
  var groupID: String?
  var isKeyboardFocus: Bool

  init(
    id: AnyHashable,
    content: HaruTooltipContent,
    anchorRect: CGRect,
    groupID: String? = nil,
    isKeyboardFocus: Bool = false
  ) {
    self.id = id
    self.content = content
    self.anchorRect = anchorRect
    self.groupID = groupID
    self.isKeyboardFocus = isKeyboardFocus
  }
}

/// Lifecycle state machine for a window-scoped tooltip coordinator.
enum TooltipPhase: Equatable {
  case idle
  case pending(TooltipRequest)
  case visible(TooltipRequest)

  var activeRequest: TooltipRequest? {
    switch self {
    case .idle: nil
    case .pending(let request), .visible(let request): request
    }
  }

  var visibleRequest: TooltipRequest? {
    if case .visible(let request) = self { return request }
    return nil
  }

  var isVisible: Bool {
    if case .visible = self { return true }
    return false
  }
}

/// Window-scoped, cancellable state machine that coordinates tooltip timing,
/// single-tooltip exclusivity, grace periods, Escape suppression, and anchor validity.
///
/// Each window owns its own `TooltipCoordinator` instance via `.haruTooltipHost()`
/// so multiple application windows maintain completely independent tooltip state.
@MainActor
@Observable
final class TooltipCoordinator {
  typealias NowProvider = @MainActor () -> ContinuousClock.Instant
  typealias SleepProvider = @MainActor (Duration) async throws -> Void

  private(set) var phase: TooltipPhase = .idle
  private(set) var containerBounds: CGRect = .zero
  private(set) var lastDismissReason: TooltipDismissReason?

  let policy: TooltipTimingPolicy

  @ObservationIgnored private var pendingTask: Task<Void, Never>?
  @ObservationIgnored private var exitGraceTask: Task<Void, Never>?
  @ObservationIgnored private var lastDismissedAt: ContinuousClock.Instant?
  @ObservationIgnored private var lastVisibleGroupID: String?
  @ObservationIgnored private var isBubbleHovered: Bool = false
  @ObservationIgnored private var hoveredTriggerID: AnyHashable?
  @ObservationIgnored private var suppressedTriggerID: AnyHashable?
  @ObservationIgnored private var liveAnchors: [AnyHashable: CGRect] = [:]
  @ObservationIgnored var eligible: () -> Bool = { true }
  @ObservationIgnored private var generation: UInt64 = 0

  @ObservationIgnored private let now: NowProvider
  @ObservationIgnored private let sleep: SleepProvider

  init(
    policy: TooltipTimingPolicy = .default,
    now: @escaping NowProvider = { ContinuousClock.now },
    sleep: @escaping SleepProvider = { try await Task.sleep(for: $0) }
  ) {
    self.policy = policy
    self.now = now
    self.sleep = sleep
  }

  deinit {
    pendingTask?.cancel()
    exitGraceTask?.cancel()
  }

  // MARK: - Container & Anchor Tracking

  func updateContainerBounds(_ bounds: CGRect) {
    containerBounds = bounds
    if let request = phase.activeRequest,
      !TooltipPlacementSolver.isAnchorValid(request.anchorRect, in: bounds)
    {
      dismiss(reason: .anchorInvalidated)
    }
  }

  func updateAnchor(id: AnyHashable, rect: CGRect) {
    liveAnchors[id] = rect

    switch phase {
    case .pending(var request) where request.id == id:
      if !TooltipPlacementSolver.isAnchorValid(rect, in: containerBounds) {
        dismiss(reason: .anchorInvalidated)
      } else {
        request.anchorRect = rect
        phase = .pending(request)
      }
    case .visible(var request) where request.id == id:
      if !TooltipPlacementSolver.isAnchorValid(rect, in: containerBounds) {
        dismiss(reason: .anchorInvalidated)
      } else if abs(request.anchorRect.minX - rect.minX) > 24
        || abs(request.anchorRect.minY - rect.minY) > 24
      {
        // Large sudden jump typically indicates container scrolling — dismiss cleanly.
        dismiss(reason: .scroll)
      } else {
        request.anchorRect = rect
        phase = .visible(request)
      }
    default:
      break
    }
  }

  /// Called when a trigger view disappears from the hierarchy so a pending or visible tooltip
  /// can never appear or linger after its anchor is deleted.
  func invalidateTrigger(id: AnyHashable) {
    liveAnchors.removeValue(forKey: id)
    if hoveredTriggerID == id {
      hoveredTriggerID = nil
    }
    if suppressedTriggerID == id {
      suppressedTriggerID = nil
    }
    if phase.activeRequest?.id == id {
      dismiss(reason: .anchorDisappeared)
    }
  }

  // MARK: - Request & Hover Lifecycle

  func request(
    id: AnyHashable,
    content: HaruTooltipContent,
    anchorRect: CGRect,
    groupID: String? = nil,
    isKeyboardFocus: Bool = false
  ) {
    guard eligible(), !content.isEmpty else {
      if phase.activeRequest?.id == id {
        dismiss(reason: .anchorInvalidated)
      }
      return
    }

    let effectiveRect = TooltipPlacementSolver.isAnchorValid(anchorRect, in: containerBounds)
      ? anchorRect
      : (liveAnchors[id] ?? anchorRect)
    guard TooltipPlacementSolver.isAnchorValid(effectiveRect, in: containerBounds) else {
      return
    }
    liveAnchors[id] = effectiveRect

    if !isKeyboardFocus {
      hoveredTriggerID = id
    }

    // After Escape dismissal, suppress immediate reopening until the trigger is exited or another trigger is entered.
    if suppressedTriggerID == id {
      return
    }
    if suppressedTriggerID != nil && suppressedTriggerID != id {
      suppressedTriggerID = nil
    }

    // Cancel any pending exit grace timer since the pointer is back on a valid trigger.
    exitGraceTask?.cancel()
    exitGraceTask = nil

    // Repeated hover notifications for the same active trigger should not restart timers.
    switch phase {
    case .visible(var existing) where existing.id == id:
      guard existing.content != content || existing.anchorRect != effectiveRect || existing.groupID != groupID else { return }
      existing.content = content
      existing.anchorRect = effectiveRect
      existing.groupID = groupID
      phase = .visible(existing)
      return
    case .pending(var existing) where existing.id == id:
      guard existing.content != content || existing.anchorRect != effectiveRect || existing.groupID != groupID else { return }
      existing.content = content
      existing.anchorRect = effectiveRect
      existing.groupID = groupID
      phase = .pending(existing)
      return
    default:
      break
    }

    // A new trigger cancels any previously pending tooltip immediately.
    pendingTask?.cancel()
    pendingTask = nil

    let newRequest = TooltipRequest(
      id: id,
      content: content,
      anchorRect: effectiveRect,
      groupID: groupID,
      isKeyboardFocus: isKeyboardFocus
    )

    let delay = computedHoverDelay(for: groupID)
    let hadVisibleTooltip = phase.isVisible

    if hadVisibleTooltip {
      // Transition cleanly from an already-visible tooltip using the reduced subsequent delay.
      lastDismissedAt = now()
      lastVisibleGroupID = phase.visibleRequest?.groupID
    }

    phase = .pending(newRequest)
    generation &+= 1
    let currentGen = generation

    if delay <= .zero {
      presentIfValid(request: newRequest, expectedGeneration: currentGen)
      return
    }

    pendingTask = Task { @MainActor [weak self] in
      guard let self else { return }
      do {
        try await self.sleep(delay)
      } catch {
        return
      }
      guard !Task.isCancelled else { return }
      self.presentIfValid(request: newRequest, expectedGeneration: currentGen)
    }
  }

  func pointerExited(id: AnyHashable) {
    if hoveredTriggerID == id {
      hoveredTriggerID = nil
    }
    // Exiting the suppressed trigger clears Escape suppression so explicit re-entry works again.
    if suppressedTriggerID == id {
      suppressedTriggerID = nil
    }

    switch phase {
    case .pending(let request) where request.id == id:
      // Pending requests are cancelled immediately on pointer exit.
      pendingTask?.cancel()
      pendingTask = nil
      phase = .idle
      lastDismissReason = .pointerExit
    case .visible(let request) where request.id == id:
      scheduleExitGrace(for: id)
    default:
      break
    }
  }

  /// Called by `TooltipBubble` when the pointer enters or leaves the visible tooltip surface,
  /// satisfying WCAG 1.4.13 (hoverable content).
  func setBubbleHovered(_ hovered: Bool) {
    isBubbleHovered = hovered
    if hovered {
      exitGraceTask?.cancel()
      exitGraceTask = nil
    } else if case .visible(let request) = phase, hoveredTriggerID != request.id {
      scheduleExitGrace(for: request.id)
    }
  }

  /// Dismisses any pending or visible tooltip immediately.
  func dismiss(reason: TooltipDismissReason) {
    let previousID = phase.activeRequest?.id
    let wasVisible = phase.isVisible
    let previousGroup = phase.visibleRequest?.groupID

    pendingTask?.cancel()
    pendingTask = nil
    exitGraceTask?.cancel()
    exitGraceTask = nil
    isBubbleHovered = false

    if wasVisible {
      lastDismissedAt = now()
      lastVisibleGroupID = previousGroup
    }

    generation &+= 1
    if (reason == .escape || reason == .activated), let previousID {
      suppressedTriggerID = previousID
    }

    if phase != .idle {
      phase = .idle
    }
    lastDismissReason = reason
  }

  /// Computes the delay for the next tooltip based on whether a tooltip is currently visible
  /// or was dismissed within `recentTooltipGracePeriod`.
  func computedHoverDelay(for groupID: String?) -> Duration {
    if phase.isVisible {
      return policy.subsequentHoverDelay
    }
    if let lastDismissedAt {
      let elapsed = lastDismissedAt.duration(to: now())
      if elapsed >= .zero && elapsed <= policy.recentTooltipGracePeriod {
        if groupID == nil || lastVisibleGroupID == nil || groupID == lastVisibleGroupID {
          return policy.subsequentHoverDelay
        }
      }
    }
    return policy.initialHoverDelay
  }

  // MARK: - Private Helpers

  private func presentIfValid(request: TooltipRequest, expectedGeneration: UInt64) {
    guard generation == expectedGeneration else { return }
    guard case .pending(let pendingRequest) = phase, pendingRequest.id == request.id else { return }

    guard eligible() else { dismiss(reason: .competingPresentation); return }

    // Ensure the anchor still exists and is valid when the delay completes.
    guard let latestRect = liveAnchors[request.id],
      TooltipPlacementSolver.isAnchorValid(latestRect, in: containerBounds)
    else {
      phase = .idle
      lastDismissReason = .anchorInvalidated
      return
    }

    var finalRequest = pendingRequest
    finalRequest.anchorRect = latestRect
    pendingTask = nil
    phase = .visible(finalRequest)
  }

  private func scheduleExitGrace(for triggerID: AnyHashable) {
    exitGraceTask?.cancel()
    let grace = policy.pointerExitGracePeriod
    if grace <= .zero {
      if !isBubbleHovered && hoveredTriggerID != triggerID {
        dismiss(reason: .pointerExit)
      }
      return
    }

    exitGraceTask = Task { @MainActor [weak self] in
      guard let self else { return }
      do {
        try await self.sleep(grace)
      } catch {
        return
      }
      guard !Task.isCancelled else { return }
      guard !self.isBubbleHovered, self.hoveredTriggerID != triggerID else { return }
      if case .visible(let active) = self.phase, active.id == triggerID {
        self.dismiss(reason: .pointerExit)
      }
    }
  }
}

private struct TooltipCoordinatorKey: EnvironmentKey {
  static let defaultValue: TooltipCoordinator? = nil
}

extension EnvironmentValues {
  var haruTooltipCoordinator: TooltipCoordinator? {
    get { self[TooltipCoordinatorKey.self] }
    set { self[TooltipCoordinatorKey.self] = newValue }
  }
}

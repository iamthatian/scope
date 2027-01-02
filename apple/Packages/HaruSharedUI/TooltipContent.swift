import Foundation

/// Preferred side relative to the anchor control where a tooltip should be placed.
enum TooltipPlacement: Hashable, Sendable {
  case automatic
  case top
  case bottom
  case leading
  case trailing
}

/// A compact, labeled fact shown in a contextual tooltip.
struct HaruTooltipDetail: Equatable, Sendable, Identifiable {
  let label: String
  let value: String
  let systemImage: String
  var isWarning = false

  var id: String { "\(label):\(value):\(systemImage)" }
}

/// Shared descriptor for all Haru tooltip variants (action, shortcut, description, value,
/// overflow, disabled reason, and contextual data).
/// Keeps tooltip presentation visually consistent by avoiding arbitrary interactive SwiftUI views.
struct HaruTooltipContent: Equatable, Sendable {
  var title: String
  var description: String?
  var details: [HaruTooltipDetail]
  var shortcut: HaruKeyboardShortcut?
  var preferredPlacement: TooltipPlacement
  /// Optional command registry identifier. When present, the tooltip resolves its live shortcut
  /// (and fallback title/description) from `HaruCommandRegistry` so remapped shortcuts update immediately.
  var commandID: HaruCommandID?

  init(
    title: String,
    description: String? = nil,
    details: [HaruTooltipDetail] = [],
    shortcut: HaruKeyboardShortcut? = nil,
    preferredPlacement: TooltipPlacement = .automatic,
    commandID: HaruCommandID? = nil
  ) {
    self.title = title
    self.description = description
    self.details = details
    self.shortcut = shortcut
    self.preferredPlacement = preferredPlacement
    self.commandID = commandID
  }

  /// Creates a tooltip descriptor bound to a command in `HaruCommandRegistry`.
  static func command(
    _ id: HaruCommandID,
    titleOverride: String? = nil,
    description: String? = nil,
    preferredPlacement: TooltipPlacement = .automatic
  ) -> HaruTooltipContent {
    HaruTooltipContent(
      title: titleOverride ?? "",
      description: description,
      details: [],
      shortcut: nil,
      preferredPlacement: preferredPlacement,
      commandID: id
    )
  }

  var isEmpty: Bool {
    title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && (description?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
      && commandID == nil
  }

  /// Plain text for isolated AppKit hosting views without room for a bubble.
  var nativeHelp: String {
    var text = title
    if let shortcut, !shortcut.isEmpty {
      text += " (\(shortcut.compactString))"
    }
    if let description, !description.isEmpty {
      text += text.isEmpty ? description : "\n" + description
    }
    for detail in details {
      let line = "\(detail.label): \(detail.value)"
      text += text.isEmpty ? line : "\n" + line
    }
    return text
  }

  /// Resolves dynamic title, description, and keyboard shortcut against a command registry.
  @MainActor
  func resolved(using registry: HaruCommandRegistry) -> HaruTooltipContent {
    guard let commandID else { return self }
    let descriptor = registry.descriptor(for: commandID)
    let resolvedTitle = title.isEmpty ? (descriptor?.title ?? commandID.rawValue) : title
    let resolvedDescription = description ?? descriptor?.description
    let resolvedShortcut = shortcut ?? descriptor?.shortcut
    return HaruTooltipContent(
      title: resolvedTitle,
      description: resolvedDescription,
      details: details,
      shortcut: resolvedShortcut,
      preferredPlacement: preferredPlacement,
      commandID: commandID
    )
  }
}

/// Centralized hover timing and animation durations for Haru's tooltip system.
struct TooltipTimingPolicy: Equatable, Sendable {
  /// Delay before showing the first tooltip after deliberate hover.
  var initialHoverDelay: Duration
  /// Reduced delay when moving between controls in the same group or within the grace period.
  var subsequentHoverDelay: Duration
  /// Window after a tooltip closes during which adjacent tooltips open with the reduced delay.
  var recentTooltipGracePeriod: Duration
  /// Grace period after leaving a trigger so the pointer can move onto the tooltip or a neighbor.
  var pointerExitGracePeriod: Duration
  /// Fade-in animation duration in seconds.
  var fadeInDuration: Double
  /// Fade-out animation duration in seconds.
  var fadeOutDuration: Double

  static let `default` = TooltipTimingPolicy(
    initialHoverDelay: .milliseconds(500),
    subsequentHoverDelay: .milliseconds(100),
    recentTooltipGracePeriod: .milliseconds(600),
    pointerExitGracePeriod: .milliseconds(120),
    fadeInDuration: 0.10,
    fadeOutDuration: 0.07
  )
}

/// Reason a tooltip was dismissed, used for suppression and diagnostic policies.
enum TooltipDismissReason: Equatable, Sendable {
  case pointerExit
  case activated
  case escape
  case anchorInvalidated
  case anchorDisappeared
  case windowInactive
  case competingPresentation
  case dragStarted
  case scroll
}

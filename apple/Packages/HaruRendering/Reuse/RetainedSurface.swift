import Foundation

/// Lifecycle contract for cached native surfaces that stay mounted while hidden.
/// Retaining a surface preserves its views and scroll state; deactivation stops
/// model subscriptions, presentation ownership and expensive layout work until
/// the owning workspace activates it again.
@MainActor protocol RetainedSurface: AnyObject {
  func activate()
  func deactivate()
}

extension RetainedSurface {
  func activate() {}
  func deactivate() {}
}

import Foundation
#if TASKS && os(macOS)
  import AppKit
#endif

/// Typed invalidation categories for the native Tasks workspace.
///
/// Each category names a boundary that can be refreshed without reconciling
/// unrelated surfaces. Geometry and drag projection in particular must never
/// escalate to a full workspace refresh or a navigation-tree reload.
struct WorkspaceInvalidation: OptionSet, Hashable, Sendable {
  let rawValue: UInt32

  static let navigation = Self(rawValue: 1 << 0)
  static let taskRows = Self(rawValue: 1 << 1)
  static let selection = Self(rawValue: 1 << 2)
  static let inspector = Self(rawValue: 1 << 3)
  static let presentation = Self(rawValue: 1 << 4)
  static let geometry = Self(rawValue: 1 << 5)
  static let appearance = Self(rawValue: 1 << 6)
  static let dragProjection = Self(rawValue: 1 << 7)
  static let navigationSelection = Self(rawValue: 1 << 8)
  /// Presentation-only section disclosure. Reconciles the owning list
  /// renderer without touching storage, navigation or workspace chrome.
  static let disclosure = Self(rawValue: 1 << 9)

  static let all: Self = [
    .navigation, .navigationSelection, .taskRows, .selection, .inspector, .presentation, .geometry, .appearance, .dragProjection,
    .disclosure,
  ]

  /// Categories that can change a pane's model-facing surface identity.
  static let content: Self = [.navigation, .navigationSelection, .taskRows, .selection, .inspector, .presentation]

  /// Rendering categories that never need workspace or navigation reconciliation.
  static let surfaceOnly: Self = [.geometry, .dragProjection, .appearance, .disclosure]

  func intersects(_ other: Self) -> Bool {
    !intersection(other).isEmpty
  }
}

#if TASKS && os(macOS)
  extension TaskWorkspace {
    /// Scoped workspace reconciliation. Navigation, rows and appearance still
    /// use the full pane lifecycle; selection and inspector updates only touch
    /// the panes that own the view and the contextual sidebar.
    func applyInvalidation(_ invalidation: WorkspaceInvalidation, for w: TaskList) {
      if invalidation.intersects([.navigation, .navigationSelection, .taskRows, .appearance]) {
        update(w)
        return
      }
      if invalidation.contains(.selection) {
        for pane in subviews.compactMap({ $0 as? TaskPane })
        where pane.w === w || pane.w === w.secondPane {
          pane.refresh()
        }
      }
      if invalidation.intersects([.selection, .inspector]), !w.showsTaskDetail,
        let sidebar = descendantSidebar(in: self)
      {
        sidebar.refresh()
      }
      needsLayout = true
    }

    private func descendantSidebar(in view: NSView) -> TaskAccessorySidebar? {
      if let sidebar = view as? TaskAccessorySidebar { return sidebar }
      for child in view.subviews {
        if let sidebar = descendantSidebar(in: child) { return sidebar }
      }
      return nil
    }
  }
#endif

import Foundation
#if TASKS && os(macOS)
  import AppKit
#endif

/// Typed invalidation categories for the native Tasks workspace.
///
/// Each category names a boundary that can be refreshed without reconciling
/// unrelated surfaces. Selection and pointer updates never escalate to header
/// or page reconciliation; a page transition is represented by `.route`.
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
  /// The resolved page destination of a pane changed.
  static let route = Self(rawValue: 1 << 10)
  /// Navigation bar content (breadcrumbs, title, contextual actions) changed.
  static let chrome = Self(rawValue: 1 << 11)

  static let all: Self = [
    .navigation, .navigationSelection, .route, .chrome, .taskRows, .selection, .inspector, .presentation, .geometry,
    .appearance, .dragProjection, .disclosure,
  ]

  /// Categories that can change a pane's model-facing surface identity.
  static let content: Self = [
    .navigation, .navigationSelection, .route, .chrome, .taskRows, .selection, .inspector, .presentation,
  ]

  /// Rendering categories that never need workspace or navigation reconciliation.
  static let surfaceOnly: Self = [.geometry, .dragProjection, .appearance, .disclosure]

  func intersects(_ other: Self) -> Bool {
    !intersection(other).isEmpty
  }
}

#if TASKS && os(macOS)
  extension TaskWorkspace {
    /// Scoped workspace reconciliation. Route, navigation, row and appearance
    /// updates refresh pane chrome and pages; selection, inspector, disclosure
    /// and pointer updates only reach the affected panes and contextual sidebar.
    func applyInvalidation(_ invalidation: WorkspaceInvalidation, for w: TaskList) {
      if invalidation.intersects([
        .route, .chrome, .navigation, .navigationSelection, .taskRows, .presentation, .appearance, .geometry,
      ]) {
        if w.sourceLibrary == nil {
          update(w, invalidated: invalidation)
        } else {
          pane(for: w)?.refresh(invalidation)
          needsLayout = true
        }
        return
      }
      for pane in paneViews where pane.w === w || (w.sourceLibrary == nil && pane.w === w.secondPane) {
        pane.apply(invalidation)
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

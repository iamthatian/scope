import AppKit
import SwiftUI

/// Keep the document controller alive when navigation is hidden or resized.
struct DesktopWorkspace<Sidebar: View, Content: View>: NSViewControllerRepresentable {
  let visible: Bool
  let width: Binding<Double>
  let limits: ClosedRange<CGFloat>
  var animateDivider = true
  var proportional = false
  @ViewBuilder var sidebar: () -> Sidebar
  @ViewBuilder var content: () -> Content

  func makeNSViewController(context: Context) -> DesktopSplitController {
    DesktopSplitController(width: width, limits: limits)
  }

  func updateNSViewController(_ controller: DesktopSplitController, context: Context) {
    if proportional { controller.constrain(width: width, limits: limits) }
    controller.update(visible: visible, reduceMotion: !animateDivider || context.environment.accessibilityReduceMotion,
      sidebar: AnyView(sidebar().environment(\.self, context.environment)),
      content: AnyView(content().environment(\.self, context.environment)))
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsViewController: DesktopSplitController,
                     context: Context) -> CGSize? {
    guard let width = proposal.width, let height = proposal.height,
      width.isFinite, height.isFinite else { return nil }
    return CGSize(width: width, height: height)
  }
}

final class DesktopSplitController: NSSplitViewController {
  private let navigation = NSHostingController(rootView: AnyView(EmptyView()))
  private let document = NSHostingController(rootView: AnyView(EmptyView()))
  private var width: Binding<Double>
  private var lastVisibility: Bool?
  private var preferredWidth: NSLayoutConstraint!

  init(width: Binding<Double>, limits: ClosedRange<CGFloat>) {
    self.width = width
    super.init(nibName: nil, bundle: nil)
    splitView.isVertical = true
    splitView.dividerStyle = .thin
    // Both headers draw in the full-size title bar. A new hosting controller
    // otherwise adds the window's top inset again inside each split item.
    navigation.safeAreaRegions = []
    document.safeAreaRegions = []
    navigation.sizingOptions = []
    document.sizingOptions = []
    let item = NSSplitViewItem(viewController: navigation)
    item.minimumThickness = limits.lowerBound
    item.maximumThickness = limits.upperBound
    item.holdingPriority = .defaultLow
    addSplitViewItem(item)
    addSplitViewItem(NSSplitViewItem(viewController: document))
    preferredWidth = navigation.view.widthAnchor.constraint(equalToConstant: width.wrappedValue)
    preferredWidth.priority = .init(500)
    preferredWidth.isActive = true
  }

  required init?(coder: NSCoder) { fatalError("Programmatic workspace") }

  func constrain(width: Binding<Double>, limits: ClosedRange<CGFloat>) {
    self.width = width
    splitViewItems[0].maximumThickness = limits.upperBound
    splitViewItems[1].minimumThickness = limits.lowerBound
    if NSApp.currentEvent?.type != .leftMouseDragged { preferredWidth.constant = width.wrappedValue }
  }

  func update(visible: Bool, reduceMotion: Bool = false, sidebar: AnyView, content: AnyView) {
    document.rootView = content
    navigation.rootView = sidebar
    guard lastVisibility != visible else { return }
    let animate = lastVisibility != nil && view.window?.isVisible == true && !reduceMotion
    lastVisibility = visible
    let item = splitViewItems[0]
    if animate {
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0.2
        context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        item.animator().isCollapsed = !visible
      }
    } else {
      item.isCollapsed = !visible
    }
  }

  override func splitViewDidResizeSubviews(_ notification: Notification) {
    super.splitViewDidResizeSubviews(notification)
    guard preferredWidth != nil, splitViewItems.count == 2, !splitViewItems[0].isCollapsed,
      NSApp.currentEvent?.type == .leftMouseDragged else { return }
    let value = navigation.view.frame.width
    preferredWidth.constant = value
    if value != width.wrappedValue { width.wrappedValue = value }
  }
}

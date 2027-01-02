import UIKit

/// Keep the same page instances when the window changes width. UIKit owns the
/// interactive pop; only a completed transition changes the model's route.
final class PhoneWorkspace: UIViewController, UINavigationControllerDelegate {
  enum Route: Equatable {
    case record(UUID)
    #if TASKS
    case habit(String)
    #endif
  }

  let collection: UIViewController
  private let stack = UINavigationController()
  private var split: UISplitViewController?
  private var inspector: UINavigationController?
  private var pages = [UIViewController]()
  private var routes = [Route]()
  private var transitioning = false
  private var pending: [Route]?
  private let makePage: (Route) -> UIViewController
  private let didPop: (Int) -> Void

  init(collection: UIViewController, makePage: @escaping (Route) -> UIViewController,
       didPop: @escaping (Int) -> Void) {
    self.collection = collection
    self.makePage = makePage
    self.didPop = didPop
    super.init(nibName: nil, bundle: nil)
    stack.delegate = self
  }

  required init?(coder: NSCoder) { nil }

  override func viewDidLoad() {
    super.viewDidLoad()
    registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (controller: PhoneWorkspace, _) in
      controller.display(controller.routes)
    }
    display(routes)
  }

  func display(_ next: [Route]) {
    guard !transitioning else { pending = next; return }
    let prefix = zip(routes, next).prefix { $0 == $1 }.count
    let animate = viewIfLoaded?.window != nil && !UIAccessibility.isReduceMotionEnabled &&
      prefix == min(routes.count, next.count) && routes != next
    pages.removeLast(pages.count - prefix)
    pages += next.dropFirst(prefix).map(makePage)
    routes = next
    guard isViewLoaded else { return }
    let wide = traitCollection.horizontalSizeClass == .regular
    if wide != (split != nil) || children.isEmpty {
      for child in children {
        child.willMove(toParent: nil)
        child.view.removeFromSuperview()
        child.removeFromParent()
      }
      inspector?.setViewControllers([], animated: false)
      split?.setViewController(nil, for: .secondary)
      split = nil
      inspector = nil
      stack.setViewControllers([collection], animated: false)
      if wide {
        let columns = UISplitViewController(style: .doubleColumn)
        columns.primaryEdge = .trailing
        columns.preferredSplitBehavior = .tile
        columns.preferredPrimaryColumnWidthFraction = 0.48
        columns.minimumPrimaryColumnWidth = 320
        columns.maximumPrimaryColumnWidth = 650
        columns.presentsWithGesture = false
        columns.displayModeButtonVisibility = .never
        let detail = UINavigationController()
        columns.setViewController(detail, for: .primary)
        columns.setViewController(stack, for: .secondary)
        split = columns
        inspector = detail
      }
      let child: UIViewController = split ?? stack
      addChild(child)
      child.view.frame = view.bounds
      child.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      view.addSubview(child.view)
      child.didMove(toParent: self)
    }
    if let split, let inspector {
      if inspector.topViewController !== pages.last {
        inspector.setViewControllers(Array(pages.suffix(1)), animated: false)
      }
      let mode: UISplitViewController.DisplayMode = pages.isEmpty ? .secondaryOnly : .oneBesideSecondary
      if split.preferredDisplayMode != mode { split.preferredDisplayMode = mode }
    } else if stack.viewControllers != [collection] + pages {
      stack.setViewControllers([collection] + pages, animated: animate)
    }
    (pages.last as? PhoneDetail)?.refresh()
  }

  func navigationController(_ navigationController: UINavigationController,
                            willShow viewController: UIViewController, animated: Bool) {
    transitioning = split == nil && animated
  }

  func navigationController(_ navigationController: UINavigationController,
                            didShow viewController: UIViewController, animated: Bool) {
    transitioning = false
    guard split == nil else {
      pending = nil
      return
    }
    let depth = stack.viewControllers.count - 1
    if depth >= 0 && depth < routes.count && (pending == nil || pending == routes) {
      pending = nil
      pages.removeLast(pages.count - depth)
      routes.removeLast(routes.count - depth)
      didPop(depth)
    } else if let next = pending {
      pending = nil
      display(next)
    }
  }
}

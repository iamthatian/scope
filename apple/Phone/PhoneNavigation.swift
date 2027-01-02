import SwiftUI
import UIKit

/// A sheet and its tab content share this scene's UIKit window even when
/// another iPad window is active alongside it.
final class PhoneWindowSource {
  weak var controller: UIViewController?
  @MainActor var window: UIWindow? { controller?.viewIfLoaded?.window }
}

private enum PhoneWindowKey: EnvironmentKey {
  static let defaultValue: PhoneWindowSource? = nil
}

extension EnvironmentValues {
  var phoneWindowSource: PhoneWindowSource? {
    get { self[PhoneWindowKey.self] }
    set { self[PhoneWindowKey.self] = newValue }
  }
}

struct PhoneTab<ID: Hashable> {
  let id: ID
  let title: String
  let symbol: String
  let content: () -> AnyView

  init<Content: View>(_ id: ID, _ title: String, _ symbol: String,
                      @ViewBuilder content: @escaping () -> Content) {
    self.id = id
    self.title = title
    self.symbol = symbol
    self.content = { AnyView(content()) }
  }
}

struct PhoneTabs<ID: Hashable>: UIViewControllerRepresentable {
  @Binding var selection: ID
  let tabs: [PhoneTab<ID>]
  let hideBar: Bool

  func makeUIViewController(context: Context) -> UITabBarController {
    let controller = UITabBarController()
    context.environment.phoneWindowSource?.controller = controller
    controller.delegate = context.coordinator
    return controller
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  func updateUIViewController(_ controller: UITabBarController, context: Context) {
    context.coordinator.apply(self, to: controller, environment: context.environment)
  }

  @MainActor final class Coordinator: NSObject, UITabBarControllerDelegate {
    private var hosts: [ID: UIHostingController<AnyView>] = [:]
    private var order = [ID]()
    private var selection: Binding<ID>?
    private var hidden = false

    func apply(_ value: PhoneTabs, to controller: UITabBarController, environment: EnvironmentValues) {
      selection = value.$selection
      let ids = value.tabs.map(\.id)
      let controllers = value.tabs.map { tab in
        let host = hosts[tab.id] ?? UIHostingController(rootView: AnyView(EmptyView()))
        hosts[tab.id] = host
        host.rootView = AnyView(tab.content().environment(\.self, environment))
        if host.tabBarItem.title != tab.title || host.tabBarItem.image == nil {
          host.tabBarItem = UITabBarItem(title: tab.title, image: UIImage(systemName: tab.symbol), tag: 0)
          host.title = tab.title
        }
        return host
      }
      if order != ids {
        order = ids
        hosts = hosts.filter { ids.contains($0.key) }
        controller.setViewControllers(controllers, animated: false)
        controller.customizableViewControllers = []
      }
      if let selected = hosts[value.selection] {
        if controller.selectedViewController !== selected { controller.selectedViewController = selected }
      } else if let fallback = ids.first {
        DispatchQueue.main.async { [weak self] in
          guard let self, let selection = self.selection, self.hosts[selection.wrappedValue] == nil else { return }
          selection.wrappedValue = fallback
        }
      }
      if hidden != value.hideBar {
        hidden = value.hideBar
        if #available(iOS 18, *) {
          controller.setTabBarHidden(hidden, animated: controller.viewIfLoaded?.window != nil && !environment.accessibilityReduceMotion)
        } else {
          controller.tabBar.isHidden = hidden
        }
      }
    }

    func tabBarController(_ tabBarController: UITabBarController, didSelect viewController: UIViewController) {
      if let id = order.first(where: { hosts[$0] === viewController }) {
        selection?.wrappedValue = id
      }
    }
  }
}

/// UIKit owns the controller stack. Each hosted page keeps its local toolbar.
struct PhoneCompactStack<Route: Equatable, Root: View, Detail: View>: UIViewControllerRepresentable {
  @Binding var path: [Route]
  @ViewBuilder let root: () -> Root
  @ViewBuilder let detail: (Route) -> Detail

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeUIViewController(context: Context) -> UINavigationController {
    let controller = UINavigationController(rootViewController: context.coordinator.library)
    controller.setNavigationBarHidden(true, animated: false)
    controller.delegate = context.coordinator
    controller.interactivePopGestureRecognizer?.delegate = context.coordinator
    return controller
  }

  func updateUIViewController(_ controller: UINavigationController, context: Context) {
    context.coordinator.apply(self, to: controller, environment: context.environment)
  }

  @MainActor final class Coordinator: NSObject, UINavigationControllerDelegate, UIGestureRecognizerDelegate {
    let library = UIHostingController(rootView: AnyView(EmptyView()))
    private var pages: [UIHostingController<AnyView>] = []
    private var ids = [Route]()
    private var binding: Binding<[Route]>?
    private var pending: (PhoneCompactStack, EnvironmentValues)?
    private var transitioning = false

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
      !transitioning && !pages.isEmpty
    }

    func apply(_ value: PhoneCompactStack, to controller: UINavigationController, environment: EnvironmentValues) {
      binding = value.$path
      if transitioning {
        pending = (value, environment)
        return
      }
      library.rootView = AnyView(value.root().environment(\.self, environment))
      let next = value.path
      let prefix = zip(ids, next).prefix { $0 == $1 }.count
      pages.removeLast(pages.count - prefix)
      while pages.count < next.count {
        pages.append(UIHostingController(rootView: AnyView(EmptyView())))
      }
      for (page, id) in zip(pages, next) {
        page.rootView = AnyView(value.detail(id).environment(\.self, environment))
      }
      guard ids != next else { return }
      let animate = controller.viewIfLoaded?.window != nil && !environment.accessibilityReduceMotion
        && prefix == min(ids.count, next.count)
      ids = next
      controller.setViewControllers([library] + pages, animated: animate)
    }

    func navigationController(_ navigationController: UINavigationController,
                              willShow viewController: UIViewController, animated: Bool) {
      transitioning = animated
    }

    func navigationController(_ navigationController: UINavigationController,
                              didShow viewController: UIViewController, animated: Bool) {
      transitioning = false
      // Only commit a completed UIKit pop. A cancelled swipe still has the old depth.
      let depth = navigationController.viewControllers.count - 1
      if depth >= 0, depth < ids.count, binding?.wrappedValue == ids {
        ids.removeLast(ids.count - depth)
        pages.removeLast(pages.count - depth)
        binding?.wrappedValue = ids
      }
      if let (value, environment) = pending {
        pending = nil
        apply(value, to: navigationController, environment: environment)
      }
    }
  }
}

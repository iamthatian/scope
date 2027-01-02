import SwiftUI
import UIKit

// The isolated suggestion fixture supplies symbol-only rows. No task model is linked.
struct TaskPriorityGlyph: Equatable {
  let symbol: String
  let color: Color
  func image(size: CGFloat) -> UIImage {
    UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: size))!
  }
}

// Exercise the production controllers and collection layouts without opening a library.
final class AppModel: ObservableObject {
  func item(_ id: UUID) -> UUID? { id }
  var selectedHabit: String? = "Walk"
  weak var presentationController: UIViewController?
}

struct HabitPhonePage: View {
  let w: AppModel
  let record: String
  var body: some View { Text(record) }
}

struct PhoneDetail: View {
  let w: AppModel
  let id: UUID
  let closePane: (() -> Void)?
  let open: (UUID) -> Void
  var body: some View { Text(id.uuidString) }
}

@main
struct PhoneWorkspaceSmoke: App {
  @StateObject private var model = AppModel()
  @SwiftUI.State private var path = [UUID]()
  @SwiftUI.State private var tab = 0
  @SwiftUI.State private var habit: String?
  @SwiftUI.State private var compact = false

  var body: some Scene {
    WindowGroup {
      PhoneTabs(selection: $tab, tabs: [
        PhoneTab(0, "Library", "book") {
          PhoneWorkspace(w: model, path: $path, habitID: $habit) {
            Text("Library").navigationTitle("Library")
          }
        },
        PhoneTab(1, "Calendar", "calendar") { Text("Calendar") },
      ], hideBar: compact && !path.isEmpty) { [weak model = model] in model?.presentationController = $0 }
        .environment(\.horizontalSizeClass, compact ? .compact : .regular)
        .task {
          let id = UUID()
          try? await Task.sleep(for: .seconds(1))
          guard let window = model.presentationController?.viewIfLoaded?.window, let tabs = find(UITabBarController.self),
            tabs.view.window === window, window.windowScene != nil else { return finish("FAIL scene ownership") }
          if ProcessInfo.processInfo.arguments.contains("--popover-only") {
            guard let tabs = find(UITabBarController.self), await checkGraphPopover(in: tabs) else {
              return finish("FAIL graph popover")
            }
            return finish("PASS")
          }
          guard let split = splitController(), split.displayMode == .secondaryOnly else {
            return finish("FAIL initial collection")
          }
          path = [id]
          try? await Task.sleep(for: .seconds(1))
          guard splitController() === split, split.displayMode == .oneBesideSecondary,
                let primary = split.viewController(for: .primary),
                let secondary = split.viewController(for: .secondary),
                primary.view.bounds.width >= 320, secondary.view.bounds.width >= 320 else {
            return finish("FAIL split layout")
          }
          compact = true
          try? await Task.sleep(for: .seconds(1))
          guard splitController() == nil, path == [id] else { return finish("FAIL compact") }
          guard let stack = find(UINavigationController.self, matching: { $0.viewControllers.count == 2 }),
                let tabs = find(UITabBarController.self), tabs.selectedIndex == 0 else {
            return finish("FAIL native stack")
          }
          let pushed = UUID()
          path.append(pushed)
          try? await Task.sleep(for: .seconds(1))
          guard stack.viewControllers.count == 3 else { return finish("FAIL push") }
          stack.popViewController(animated: true)
          try? await Task.sleep(for: .seconds(1))
          guard path == [id] else { return finish("FAIL pop") }
          habit = "Walk"
          try? await Task.sleep(for: .seconds(1))
          guard stack.viewControllers.count == 3 else { return finish("FAIL habit push") }
          stack.popViewController(animated: true)
          try? await Task.sleep(for: .seconds(1))
          guard habit == nil, path == [id] else { return finish("FAIL habit pop") }
          compact = false
          try? await Task.sleep(for: .seconds(1))
          guard splitController()?.displayMode == .oneBesideSecondary, path == [id] else {
            return finish("FAIL expanded")
          }
          path = []
          try? await Task.sleep(for: .seconds(1))
          guard splitController()?.displayMode == .secondaryOnly else { return finish("FAIL close") }
          tab = 1
          try? await Task.sleep(for: .seconds(1))
          guard tabs.selectedIndex == 1, let first = tabs.viewControllers?.first else {
            return finish("FAIL programmatic tab")
          }
          tabs.selectedIndex = 0
          tabs.delegate?.tabBarController?(tabs, didSelect: first)
          try? await Task.sleep(for: .seconds(1))
          guard tab == 0 else { return finish("FAIL tab selection") }
          let viewport = TaskViewportController()
          viewport.view.frame = CGRect(x: 0, y: 0, width: 440, height: 320)
          viewport.update(Text("Inspector").frame(height: 900), environment: EnvironmentValues(), timeline: nil)
          guard viewport.scroll.contentSize.height == 900 else { return finish("FAIL inspector height") }
          let panel = TaskViewportController()
          panel.view.frame = viewport.view.frame
          tabs.view.addSubview(panel.view)
          let checkPanel = mountNativePanel(in: panel)
          try? await Task.sleep(for: .milliseconds(300))
          guard checkPanel() else { return finish("FAIL inspector controls") }
          guard await checkGraphPopover(in: tabs) else { return finish("FAIL graph popover") }
          guard checkSuggestionSurface() else { return finish("FAIL editor suggestions") }
          panel.view.removeFromSuperview()
          let grid = CalendarGridController()
          grid.configure([(.weekday(6), 6, AnyView(Text("S").frame(height: 14))),
                          (.date(Date()), 7, AnyView(Text("1").frame(height: 44)))],
                         columns: 7, gap: CGSize(width: 2, height: 3), environment: EnvironmentValues())
          guard grid.measure(362)?.height == 61 else { return finish("FAIL calendar rows") }
          let proxy = ScheduleScrollProxy()
          var origin = CGPoint.zero
          let extent = TimelineExtent(size: CGSize(width: 200440, height: 1300),
            slice: CGRect(x: 100000, y: 0, width: 440, height: 320), proxy: proxy, dragging: false) { origin = $0 }
          viewport.update(Text("Schedule"), environment: EnvironmentValues(), timeline: extent)
          guard viewport.scroll.contentOffset.x == 100000 else { return finish("FAIL initial timeline") }
          proxy.move?(CGPoint(x: 100220, y: 380))
          try? await Task.sleep(for: .milliseconds(100))
          guard origin == CGPoint(x: 100220, y: 380) else { return finish("FAIL timeline reveal") }
          let body = ScheduleTracking.Surface()
          body.install(ScheduleTracking(tap: { _ in }, open: {}) { _, _ in })
          let recognizers = body.gestureRecognizers ?? []
          guard recognizers.compactMap({ $0 as? UITapGestureRecognizer }).count == 2,
            recognizers.contains(where: { $0 is UILongPressGestureRecognizer })
          else { return finish("FAIL timeline taps or press") }
          body.frame = CGRect(x: 0, y: 0, width: 200, height: 40)
          body.model = ScheduleTracking(insertionTint: .blue) { _, _ in }
          let point = CGPoint(x: 137, y: 18)
          body.indicate(point)
          guard let hint = body.indicator, hint.center == point, !hint.isHidden,
            !hint.isUserInteractionEnabled, body.gestureRecognizers?.contains(where: { $0 is UIHoverGestureRecognizer }) == true
          else { return finish("FAIL timeline hover alignment") }
          body.indicate(nil)
          guard hint.isHidden else { return finish("FAIL timeline hover exit") }
          body.indicate(point)
          body.model?.enabled = false
          guard hint.isHidden else { return finish("FAIL timeline hover suppression") }
          let handle = ScheduleTracking.Surface()
          handle.install(ScheduleTracking(mode: .vertical) { _, _ in })
          guard handle.gestureRecognizers?.first is UIPanGestureRecognizer else { return finish("FAIL resize pan") }
          finish(checkMatrix())
        }
    }
  }

  private func checkMatrix() -> String {
    let layout = PhoneMatrixLayout()
    let collection = UICollectionView(frame: CGRect(x: 0, y: 0, width: 720, height: 520), collectionViewLayout: layout)
    let cells = PhoneTaskCells<Int>()
    cells.install(in: collection)
    let sections = [Array(0..<500), [500, 501], [502], [503]]
    cells.update(collection, sections: sections) { id, reused in
      let row = reused as? PhoneTaskGap ?? PhoneTaskGap()
      row.height = id == 0 ? 112 : 48
      return row
    }
    collection.layoutIfNeeded()
    collection.layoutIfNeeded()
    guard layout.quadrants.count == 4, layout.quadrants[1].minY == layout.quadrants[0].minY,
          layout.quadrants[2].minY > layout.quadrants[0].maxY,
          let first = layout.layoutAttributesForItem(at: IndexPath(item: 0, section: 0)),
          first.frame.height == 112, collection.visibleCells.count < 40 else {
      return "FAIL matrix geometry \(layout.quadrants) \(String(describing: layout.layoutAttributesForItem(at: IndexPath(item: 0, section: 0))?.frame))"
    }
    layout.columns = 1
    layout.resetMeasurements()
    collection.layoutIfNeeded()
    guard layout.quadrants[1].minY > layout.quadrants[0].maxY else { return "FAIL single column" }
    collection.scrollToItem(at: IndexPath(item: 499, section: 0), at: .centeredVertically, animated: false)
    collection.layoutIfNeeded()
    guard collection.visibleCells.count < 40, collection.contentOffset.y > 10000 else { return "FAIL reuse" }
    return "PASS"
  }

  private func splitController() -> UISplitViewController? {
    find(UISplitViewController.self) { $0.primaryEdge == .trailing }
  }

  private func find<T: UIViewController>(_ type: T.Type, matching: (T) -> Bool = { _ in true }) -> T? {
    var queue = [model.presentationController?.viewIfLoaded?.window?.rootViewController].compactMap { $0 }
    while let current = queue.popLast() {
      if let item = current as? T, matching(item) { return item }
      queue.append(contentsOf: current.children)
    }
    return nil
  }

  private func finish(_ message: String) {
    try? message.write(to: URL.documentsDirectory.appending(path: "result"), atomically: true, encoding: .utf8)
  }
}

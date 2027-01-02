import SwiftUI
import UIKit

/// One route history survives changes in available window space. Only one
/// navigation owner may write it at a time.
struct PhoneWorkspace<Collection: View>: View {
  @ObservedObject var w: AppModel
  @Binding var path: [UUID]
  var appendLinks = false
  @Environment(\.horizontalSizeClass) private var sizeClass

  #if TASKS
    var habitID: Binding<String?> = .constant(nil)
  #endif
  @ViewBuilder var collection: () -> Collection

  private enum Route: Equatable {
    case record(UUID)
    #if TASKS
      case habit(String)
    #endif
  }

  private var routes: Binding<[Route]> {
    Binding(get: {
      var result = path.map(Route.record)
      #if TASKS
        if let id = habitID.wrappedValue { result.append(.habit(id)) }
      #endif
      return result
    }, set: { value in
      // The UIKit back gesture can only shorten this stack.
      #if TASKS
        if case .habit = value.last { return }
        if habitID.wrappedValue != nil { habitID.wrappedValue = nil }
      #endif
      if value.count < path.count { path.removeLast(path.count - value.count) }
    })
  }

  private func page(_ route: Route) -> some View {
    NavigationStack {
      switch route {
      case .record(let id):
        if w.item(id) != nil {
          PhoneDetail(w: w, id: id, closePane: {
            if path.last == id { path.removeLast() }
          }) { destination in
            if appendLinks { path.append(destination) } else { path = [destination] }
          }.id(id)
        } else {
          ContentUnavailableView {
            Label("Item unavailable", systemImage: "doc.questionmark")
          } actions: {
            Button("Back") { path.removeAll() }
          }
        }
      #if TASKS
        case .habit(let id):
          if let habit = w.selectedHabit {
            HabitPhonePage(w: w, record: habit).id(id)
              .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                  Button { habitID.wrappedValue = nil } label: { Label("Back", systemImage: "chevron.backward") }
                }
              }
          }
      #endif
      }
    }
  }

  var body: some View {
    if sizeClass == .regular {
      PhoneSplitWorkspace(hasDetail: !routes.wrappedValue.isEmpty) {
        NavigationStack { collection() }
      } inspector: {
        if let route = routes.wrappedValue.last {
          page(route)
        }
      }
    } else {
      PhoneCompactStack(path: routes) {
        NavigationStack { collection() }
      } detail: { id in
        page(id)
      }
    }
  }
}

private struct PhoneSplitWorkspace<Main: View, Inspector: View>: UIViewControllerRepresentable {
  let hasDetail: Bool
  @ViewBuilder var main: () -> Main
  @ViewBuilder var inspector: () -> Inspector

  func makeUIViewController(context: Context) -> PhoneSplitController {
    PhoneSplitController()
  }

  func updateUIViewController(_ controller: PhoneSplitController, context: Context) {
    controller.collection.rootView = AnyView(main().environment(\.self, context.environment))
    controller.detail.rootView = AnyView(inspector().environment(\.self, context.environment))
    controller.setDetailVisible(hasDetail)
  }
}

private final class PhoneSplitController: UISplitViewController {
  let collection = UIHostingController(rootView: AnyView(EmptyView()))
  let detail = UIHostingController(rootView: AnyView(EmptyView()))

  init() {
    super.init(style: .doubleColumn)
    // The collection gets the full window until a record opens on the trailing edge.
    primaryEdge = .trailing
    preferredSplitBehavior = .tile
    preferredPrimaryColumnWidthFraction = 0.48
    minimumPrimaryColumnWidth = 320
    maximumPrimaryColumnWidth = 650
    presentsWithGesture = false
    displayModeButtonVisibility = .never
    for (host, column) in [(collection, Column.secondary), (detail, Column.primary)] {
      let navigation = UINavigationController(rootViewController: host)
      navigation.setNavigationBarHidden(true, animated: false)
      setViewController(navigation, for: column)
    }
  }

  required init?(coder: NSCoder) { fatalError("Programmatic workspace") }

  func setDetailVisible(_ visible: Bool) {
    let mode: DisplayMode = visible ? .oneBesideSecondary : .secondaryOnly
    if preferredDisplayMode != mode { preferredDisplayMode = mode }
  }
}

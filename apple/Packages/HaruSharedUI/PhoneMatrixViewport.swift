#if TASKS && os(iOS)
import SwiftUI
import UIKit

struct PhoneMatrixViewport: UIViewRepresentable {
  enum Item: Hashable, Sendable {
    case header(Int), task(UUID), gap(Int)
  }

  let sections: [[Item]]
  let columns: Int
  let compact: Bool
  let highlighted: Int?
  let content: PhoneTaskCells<Item>.Content
  let hover: (Int?) -> Bool
  let drop: (Int, [String]) -> Bool

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeUIView(context: Context) -> UICollectionView {
    let view = UICollectionView(frame: .zero, collectionViewLayout: PhoneMatrixLayout())
    context.coordinator.cells.install(in: view)
    view.alwaysBounceVertical = true
    view.addInteraction(UIDropInteraction(delegate: context.coordinator))
    return view
  }

  func updateUIView(_ view: UICollectionView, context: Context) {
    context.coordinator.update(self, in: view)
  }

  @MainActor final class Coordinator: NSObject, UIDropInteractionDelegate {
    let cells = PhoneTaskCells<Item>()
    private var current: PhoneMatrixViewport?
    private var typeSize: UIContentSizeCategory?
    private var style: UIUserInterfaceStyle?

    func update(_ next: PhoneMatrixViewport, in view: UICollectionView) {
      guard let layout = view.collectionViewLayout as? PhoneMatrixLayout else { return }
      let changed = current?.sections != next.sections
      let resized = layout.columns != next.columns || layout.compact != next.compact
        || typeSize != view.traitCollection.preferredContentSizeCategory
      let restyle = layout.highlighted != next.highlighted || style != view.traitCollection.userInterfaceStyle
      layout.columns = next.columns
      layout.compact = next.compact
      layout.highlighted = next.highlighted
      layout.paperColor = .systemBackground
      layout.borderColor = UIColor.label.withAlphaComponent(0.07)
      layout.accent = HaruColors.nativeAccent
      typeSize = view.traitCollection.preferredContentSizeCategory
      style = view.traitCollection.userInterfaceStyle
      current = next
      if resized || changed { layout.resetMeasurements() }
      if restyle {
        for case let decoration as UICollectionReusableView in view.subviews where !(decoration is UICollectionViewCell) {
          decoration.setNeedsLayout()
        }
      }
      cells.update(view, sections: next.sections, content: next.content)
    }

    private func target(_ interaction: UIDropInteraction, _ session: UIDropSession) -> Int? {
      guard let view = interaction.view as? UICollectionView,
        let layout = view.collectionViewLayout as? PhoneMatrixLayout else { return nil }
      let point = session.location(in: view)
      return layout.quadrants.firstIndex { $0.contains(point) }
    }

    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
      session.canLoadObjects(ofClass: NSString.self) || session.canLoadObjects(ofClass: NSURL.self)
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
      let eligible = current?.hover(target(interaction, session)) == true
      return UIDropProposal(operation: eligible ? (session.localDragSession == nil ? .copy : .move) : .forbidden)
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidExit session: UIDropSession) {
      _ = current?.hover(nil)
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnd session: UIDropSession) {
      _ = current?.hover(nil)
    }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
      guard let section = target(interaction, session), let current else { return }
      if let payload = DragSessionCoordinator.shared.localPayload {
        _ = current.drop(section, [payload])
      } else {
        SpatialStringDropDelegate.load(session.items.map(\.itemProvider)) { strings in
          _ = current.drop(section, strings)
        }
      }
    }
  }
}
#endif

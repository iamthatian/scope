#if TASKS && os(iOS)
import Combine
import UIKit

@MainActor struct PhoneMatrixViewport {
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

  static func makeCollection(_ source: Coordinator) -> UICollectionView {
    let view = UICollectionView(frame: .zero, collectionViewLayout: PhoneMatrixLayout())
    source.cells.install(in: view)
    view.alwaysBounceVertical = true
    view.addInteraction(UIDropInteraction(delegate: source))
    return view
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

final class PriorityMatrix: UIViewController {
    let w: TaskList
    let open: (Todo) -> Void
    let margin: CGFloat
    private let source = PhoneMatrixViewport.Coordinator()
    private lazy var collection = PhoneMatrixViewport.makeCollection(source)
    private var observations = Set<AnyCancellable>()
    private var queued = false
    private var pendingMatrix: (target: Int, ids: [UUID])? { didSet { schedule() } }
    private var hovered: Int? { didSet { if oldValue != hovered { schedule() } } }
    private var suppressed = Set<UUID>()
    private var drag: DragSessionCoordinator { .shared }
    private var dragScope: DropPresentationID {
      DropPresentationID(paneID: ObjectIdentifier(w), surface: "matrix")
    }

    private let headings = ["Do first", "Schedule", "Delegate", "Reconsider"]
    private let rules = [
      "Important · Due today or earlier", "Important · Later or undated",
      "Lower priority · Due today or earlier", "Lower priority · Later or undated",
    ]
    private let colors: [UIColor] = [
      HaruColors.priorityHigh, HaruColors.priorityLow,
      HaruColors.priorityMedium, HaruColors.statusNeutral,
    ]

    init(w: TaskList, open: @escaping (Todo) -> Void, margin: CGFloat = 0) {
      self.w = w
      self.open = open
      self.margin = margin
      super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { nil }
    override func viewDidLoad() {
      super.viewDidLoad()
      view.backgroundColor = HaruColors.surfaceBase
      view.addSubview(collection)
      w.objectWillChange.sink { [weak self] _ in self?.schedule() }.store(in: &observations)
      drag.$stateRevision.sink { [weak self] _ in self?.schedule() }.store(in: &observations)
      registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitUserInterfaceStyle.self]) {
        (controller: PriorityMatrix, _) in controller.schedule()
      }
    }
    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      let frame = view.bounds.insetBy(dx: 2 + margin, dy: 2)
      if collection.frame != frame { collection.frame = frame; update() }
    }
    private func schedule() {
      guard !queued else { return }
      queued = true
      DispatchQueue.main.async { [weak self] in self?.queued = false; self?.update() }
    }
    private func update() {
      guard isViewLoaded, collection.bounds.width > 0 else { return }
      suppressed = drag.suppressedSourceTaskIDs(in: dragScope)
      if !drag.isDragging { hovered = nil }
      let base = w.matrixRows()
      let quadrants = pendingMatrix.map { w.projectedMatrix(base, target: $0.target, ids: $0.ids) } ?? base
      let width = view.bounds.width - margin * 2
      let count = width < 310 || traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 1 : 2
      let values = viewport(quadrants, columns: count, compact: count == 2 && width < 520)
      source.update(values, in: collection)
    }

    private func viewport(_ quadrants: [[Todo]], columns: Int, compact: Bool) -> PhoneMatrixViewport {
      typealias Item = PhoneMatrixViewport.Item
      let hidden = pendingMatrix == nil ? suppressed : []
      let incoming = pendingMatrix == nil ? drag.activeTaskIDs : []
      var sections = [[Item]]()
      var records = [UUID: (Int, Todo)]()
      var counts = [Int]()
      for (index, tasks) in quadrants.enumerated() {
        var items = [Item.header(index)]
        var count = 0
        for task in tasks {
          records[task.id] = (index, task)
          items.append(.task(task.id))
          if !hidden.contains(task.id) { count += 1 }
        }
        if hovered == index && !incoming.isEmpty {
          let position = w.matrixInsertionIndex(for: incoming, into: tasks)
          items.insert(.gap(index), at: position + 1)
          count += incoming.count
        }
        sections.append(items)
        counts.append(count)
      }
      return PhoneMatrixViewport(sections: sections, columns: columns, compact: compact,
        highlighted: hovered, content: { [weak self] item, reused in
          guard let self else { return UIView() }
          let w = self.w
          switch item {
          case .header(let index):
            let header = reused as? PhoneTaskHeader ?? PhoneTaskHeader()
            header.title.text = headings[index]
            header.title.font = .preferredFont(forTextStyle: compact ? .subheadline : .headline)
            let color = colors[index]
            header.title.textColor = compact ? color : .label
            header.icon.isHidden = compact
            header.icon.image = UIImage(systemName: "circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 9))
            header.icon.tintColor = color
            header.count.text = counts[index].formatted()
            header.subtitle.isHidden = false
            header.subtitle.text = compact
              ? ["Important · Due", "Important · Later", "Low priority · Due", "Low priority · Later"][index]
              : rules[index]
            header.empty.isHidden = counts[index] != 0
            header.add.isHidden = !w.canCapture
            header.add.accessibilityLabel = "Add to " + headings[index]
            header.addAction = {
              w.openComposer(TaskCreationContext(origin: .listGroup,
                projectId: w.group.isEmpty ? nil : w.group, priority: index < 2 ? 2 : 1))
              if index.isMultiple(of: 2) { w.composer.setTaskDate(TaskDate(.now)) }
            }
            return header
          case .task(let id):
            guard let (index, task) = records[id] else { return UIView() }
            let row = reused as? PhoneMatrixRow ?? PhoneMatrixRow()
            row.menu = { [weak self] in self?.taskActions(task, in: index) ?? UIMenu() }
            row.dragRows = { [weak self] in self?.dragRows(task) ?? [] }
            row.scope = dragScope
            row.suppressed = hidden.contains(id)
            row.update(w: w, task: task, compact: compact, open: open)
            return row
          case .gap:
            let gap = reused as? PhoneTaskGap ?? PhoneTaskGap()
            gap.height = max(compact ? 28 : 40, drag.draggedItemHeight ?? (compact ? 36 : 52))
            return gap
          }
        }, hover: { [weak self] index in
          guard let self else { return false }
          if let index, hovered == index { return true }
          if let previous = hovered {
            drag.clearProposalIfMatching(from: dragScope) { $0 == .containerHighlight(targetID: "matrix-\(previous)") }
            hovered = nil
          }
          guard let index, !drag.isDragging || w.canMoveToMatrix(drag.activeTaskIDs, to: index) else { return false }
          drag.updateProposal(.containerHighlight(targetID: "matrix-\(index)"), from: dragScope)
          hovered = index
          return true
        }, drop: { [weak self] index, values in
          guard let self else { return false }
          let committed = move(w.droppedTasks(from: values), to: index)
          if drag.localPayload == nil { drag.endDrag(committed: committed) }
          return committed
        })
    }

    private func dragRows(_ task: Todo) -> [Todo] {
      guard w.selecting, w.selection.contains(task.id) else { return [task] }
      return normalizeTaskSelection(w.visible.filter { w.selection.contains($0.id) }, all: w.tasksByID)
    }

    private func taskActions(_ task: Todo, in i: Int) -> UIMenu {
      let w = self.w
      let destinations = headings.indices.filter { $0 != i }.map { j in
        UIAction(title: headings[j]) { [weak self] _ in _ = self?.move([task], to: j) }
      }
      return UIMenu(children: [
        UIAction(title: task.pinned ? String(localized: "Unpin") : String(localized: "Pin")) { _ in
          w.update(task.id) { $0.pinned.toggle() }
        },
        UIAction(title: String(localized: "Due today")) { _ in w.change([task], "deadline", .date(.now)) },
        UIAction(title: String(localized: "Clear deadline")) { _ in w.change([task], "deadline") },
        UIMenu(title: String(localized: "Move to"), children: destinations),
      ])
    }
    @discardableResult
    func move(_ tasks: [Todo], to i: Int) -> Bool {
      guard headings.indices.contains(i), w.plan.matrix.indices.contains(i) else { return false }
      let moving = tasks
      guard w.canMoveToMatrix(moving.map(\.id), to: i),
        let end = Calendar.current.dateInterval(of: .day, for: .now)?.end
      else { return false }
      var spec = TaskMoveSpec()
      spec.matrix = .init(quadrant: i, dayEnd: end)
      guard w.commitTaskDrop(moving, spec: spec, toastDestination: headings[i],
        finish: { [weak self] _ in self?.pendingMatrix = nil }) else { return false }
      pendingMatrix = (i, moving.map(\.id))
      return true
    }
  }
#endif

#if os(macOS)
import AppKit

@MainActor struct SidebarItem {
  enum Style: Equatable {
    case note, journal, task, project, compose, caption, journalHeading, create
  }
  struct Editor {
    let initial: String
    let placeholder: String
    let finish: (String?) -> Void
  }
  struct Accessory {
    let label: String
    let perform: () -> Void
  }
  struct Drag {
    let id: String
  }

  let id: String
  let title: String
  let icon: String?
  let style: Style
  let tint: NSColor
  var selected: Bool
  let count: Int
  let depth: Int
  let children: [SidebarItem]
  let expanded: Bool
  let height: CGFloat
  let activate: () -> Void
  var tooltip: (() -> HaruTooltipContent)?
  var iconTint: NSColor?
  var isFooter = false
  var add: Accessory?
  var editIcon: (() -> Void)?
  var toggle: (() -> Void)?
  var editor: Editor?
  var menu: ((@escaping () -> Void) -> NSViewController)?
  var canDrop: (([String]) -> Bool)?
  var drop: (([String]) -> Bool)?
  var targeted: ((Bool) -> Void)?
  var drag: Drag?

  init(_ id: String, _ title: String, icon: String? = nil, style: Style,
    tint: NSColor = .controlAccentColor, selected: Bool = false, count: Int = 0,
    depth: Int = 0, children: [SidebarItem] = [], expanded: Bool = false,
    height: CGFloat? = nil, activate: @escaping () -> Void = {}
  ) {
    self.id = id
    self.title = title
    self.icon = icon
    self.style = style
    self.tint = tint
    self.selected = selected
    self.count = count
    self.depth = depth
    self.children = children
    self.expanded = expanded
    self.activate = activate
    let standard: CGFloat = switch style {
    case .note: 32
    case .journal: 28
    case .task: 29
    case .project: 27
    case .compose: 37
    case .caption: 29
    case .journalHeading: 24
    case .create: 28
    }
    self.height = height ?? standard
  }
}

/// The bottom destinations use the same cell outside the scrolling outline.
final class SidebarFooter: SidebarCell {
  private var model: SidebarItem

  init(_ title: String, icon: String, style: SidebarItem.Style, tint: NSColor,
    iconTint: NSColor? = nil, tooltip: String? = nil, selected: Bool, drop: @escaping ([String]) -> Bool,
    activate: @escaping () -> Void
  ) {
    var model = SidebarItem(icon, title, icon: icon, style: style, tint: tint, selected: selected,
      height: style == .note ? 31 : style == .journal ? 28 : 27, activate: activate)
    model.iconTint = iconTint
    if let tooltip { model.tooltip = { .init(title: tooltip) } }
    model.isFooter = true
    model.drop = drop
    self.model = model
    super.init(frame: .zero)
    configure(model, inset: 0)
  }
  required init?(coder: NSCoder) { nil }
  override var intrinsicContentSize: NSSize { CGSize(width: NSView.noIntrinsicMetric, height: model.height) }
  func update(selected: Bool) {
    model.selected = selected
    configure(model, inset: 0)
  }
}

@MainActor final class SidebarNode: NSObject {
  var item: SidebarItem
  var children: [SidebarNode] = []
  init(_ item: SidebarItem) { self.item = item }
}

final class SidebarOutline: NSScrollView, NSOutlineViewDataSource, NSOutlineViewDelegate {
  private let spacing: CGFloat
  private let inset: CGFloat
  private let outline = Outline()

  private final class Outline: NSOutlineView {
    override var acceptsFirstResponder: Bool { false }
    override func frameOfOutlineCell(atRow row: Int) -> NSRect { .zero }
    override func mouseDown(with event: NSEvent) {}
  }

  init(items: [SidebarItem], spacing: CGFloat, inset: CGFloat = 0) {
    self.spacing = spacing
    self.inset = inset
    super.init(frame: .zero)
    hasVerticalScroller = true
    autohidesScrollers = true
    drawsBackground = false
    outline.style = .plain
    outline.headerView = nil
    outline.backgroundColor = .clear
    outline.intercellSpacing = .zero
    outline.selectionHighlightStyle = .none
    outline.indentationPerLevel = 0
    outline.indentationMarkerFollowsCell = false
    outline.autoresizesOutlineColumn = false
    outline.autoresizingMask = .width
    outline.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
    let column = NSTableColumn(identifier: .init("sidebar"))
    column.resizingMask = .autoresizingMask
    outline.addTableColumn(column)
    outline.outlineTableColumn = column
    outline.dataSource = self
    outline.delegate = self
    documentView = outline
    update(items: items)
  }
  required init?(coder: NSCoder) { nil }

  /// The projection separates structure, row appearance, selection and
  /// expansion so an unrelated refresh does not reload or reconfigure the tree.
  /// Hover lives on the mounted cell and is never routed through this update.
  @MainActor private struct Projection: Equatable {
    struct Entry: Equatable {
      let id: String
      let depth: Int
    }
    struct ColorValue: Equatable {
      let color: NSColor
      static func == (lhs: ColorValue, rhs: ColorValue) -> Bool {
        if lhs.color == rhs.color { return true }
        // Adaptive colors are recreated on each read; resolve once to compare.
        return lhs.color.cgColor == rhs.color.cgColor
      }
    }
    struct Appearance: Equatable {
      let title: String
      let icon: String?
      let style: SidebarItem.Style
      let tint: ColorValue
      let iconTint: ColorValue?
      let count: Int
      let depth: Int
      let height: CGFloat
      let isFooter: Bool
      let addLabel: String?
      let controls: UInt16

      @MainActor init(_ item: SidebarItem) {
        title = item.title
        icon = item.icon
        style = item.style
        tint = ColorValue(color: item.tint)
        iconTint = item.iconTint.map { ColorValue(color: $0) }
        count = item.count
        depth = item.depth
        height = item.height
        isFooter = item.isFooter
        addLabel = item.add?.label
        var flags: UInt16 = 0
        if item.editIcon != nil { flags |= 1 << 0 }
        if item.menu != nil { flags |= 1 << 1 }
        if item.drop != nil { flags |= 1 << 2 }
        if item.drag != nil { flags |= 1 << 3 }
        if item.editor != nil { flags |= 1 << 4 }
        if item.toggle != nil { flags |= 1 << 5 }
        if item.add != nil { flags |= 1 << 6 }
        controls = flags
      }
    }

    let structure: [Entry]
    let rows: [String: Appearance]
    let selected: Set<String>
    let expanded: Set<String>
  }

  private var roots: [SidebarNode] = []
  private var nodes: [String: SidebarNode] = [:]
  private var lastProjection: Projection?
  #if HARU_BENCH
  private(set) var reloadCount = 0
  private(set) var reconfiguredRowCount = 0
  func resetBenchCounters() {
    reloadCount = 0
    reconfiguredRowCount = 0
  }
  #endif

  /// Updates only the cells whose selection state changed without rebuilding
  /// the navigation tree or reloading the outline.
  func updateSelection(_ selectedIDs: Set<String>) {
    guard let previous = lastProjection, previous.selected != selectedIDs else { return }
    let changed = previous.selected.symmetricDifference(selectedIDs)
    lastProjection = Projection(
      structure: previous.structure,
      rows: previous.rows,
      selected: selectedIDs,
      expanded: previous.expanded)
    for id in changed {
      guard let node = nodes[id] else { continue }
      node.item.selected = selectedIDs.contains(id)
      let row = outline.row(forItem: node)
      guard row >= 0,
        let cell = outline.rowView(atRow: row, makeIfNecessary: false)?
          .view(atColumn: 0) as? SidebarCell else { continue }
      cell.configure(node, inset: inset)
      #if HARU_BENCH
      reconfiguredRowCount += 1
      #endif
    }
  }

  func update(items: [SidebarItem]) {
    var nextNodes = [String: SidebarNode]()
    var structure = [Projection.Entry]()
    var rows = [String: Projection.Appearance]()
    var selected = Set<String>()
    var expanded = Set<String>()
    func reconcile(_ items: [SidebarItem], depth: Int) -> [SidebarNode] {
      items.map { item in
        structure.append(.init(id: item.id, depth: depth))
        rows[item.id] = .init(item)
        if item.selected { selected.insert(item.id) }
        if item.expanded { expanded.insert(item.id) }
        let node = nodes[item.id] ?? SidebarNode(item)
        node.item = item
        nextNodes[item.id] = node
        node.children = reconcile(item.children, depth: depth + 1)
        return node
      }
    }
    roots = reconcile(items, depth: 0)
    nodes = nextNodes
    let projection = Projection(structure: structure, rows: rows, selected: selected, expanded: expanded)
    let previous = lastProjection
    lastProjection = projection
    guard let previous else {
      #if HARU_BENCH
      reloadCount += 1
      #endif
      outline.reloadData()
      syncExpansion(animate: false)
      return
    }
    if previous.structure != projection.structure {
      #if HARU_BENCH
      reloadCount += 1
      #endif
      outline.reloadData()
      syncExpansion(animate: false)
      return
    }
    var appearanceChanged = Set<String>()
    for (id, row) in rows where previous.rows[id] != row { appearanceChanged.insert(id) }
    let selectionChanged = previous.selected.symmetricDifference(selected)
    let expansionChanged = previous.expanded.symmetricDifference(expanded)
    let resized = appearanceChanged.filter { id in
      guard let before = previous.rows[id], let after = rows[id] else { return false }
      return before.height != after.height
    }
    if !expansionChanged.isEmpty {
      let animate = outline.window?.isVisible == true
        && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      syncExpansion(animate: animate)
    }
    if !resized.isEmpty {
      let indexes = IndexSet(resized.compactMap { id -> Int? in
        guard let node = nodes[id] else { return nil }
        let row = outline.row(forItem: node)
        return row >= 0 ? row : nil
      })
      if !indexes.isEmpty { outline.noteHeightOfRows(withIndexesChanged: indexes) }
    }
    let affected = appearanceChanged.union(selectionChanged).union(expansionChanged)
    guard !affected.isEmpty else { return }
    for id in affected {
      guard let node = nodes[id] else { continue }
      let row = outline.row(forItem: node)
      guard row >= 0,
        let cell = outline.rowView(atRow: row, makeIfNecessary: false)?
          .view(atColumn: 0) as? SidebarCell else { continue }
      cell.configure(node, inset: inset)
      #if HARU_BENCH
      reconfiguredRowCount += 1
      #endif
    }
  }

  private func syncExpansion(animate: Bool) {
    func expand(_ rows: [SidebarNode]) {
      for node in rows where !node.children.isEmpty {
        if node.item.expanded {
          if !outline.isItemExpanded(node) { (animate ? outline.animator() : outline).expandItem(node) }
          expand(node.children)
        } else if outline.isItemExpanded(node) {
          (animate ? outline.animator() : outline).collapseItem(node)
        }
      }
    }
    NSAnimationContext.runAnimationGroup { context in
      context.duration = animate ? 0.16 : 0
      expand(roots)
    }
  }

  func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
    ((item as? SidebarNode)?.children ?? roots).count
  }
  func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
    ((item as? SidebarNode)?.children ?? roots)[index]
  }
  func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
    (item as? SidebarNode)?.children.isEmpty == false
  }
  func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool { false }
  func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
    let node = item as! SidebarNode
    return node.item.height + spacing
  }
  func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
    let id = NSUserInterfaceItemIdentifier("sidebar-item")
    let cell = outlineView.makeView(withIdentifier: id, owner: self) as? SidebarCell ?? SidebarCell()
    cell.identifier = id
    guard let node = item as? SidebarNode else { return cell }
    cell.configure(node, inset: inset)
    return cell
  }
}
#endif

import AppKit
import SwiftUI

@MainActor struct SidebarItem {
  enum Style {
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
    let preview: () -> AnyView
  }

  let id: String
  let title: String
  let icon: String?
  let style: Style
  let tint: Color
  let selected: Bool
  let count: Int
  let depth: Int
  let children: [SidebarItem]
  let expanded: Bool
  let height: CGFloat
  let activate: () -> Void
  var tooltip: (() -> HaruTooltipContent)?
  var iconTint: Color?
  var isFooter = false
  var add: Accessory?
  var editIcon: (() -> Void)?
  var toggle: (() -> Void)?
  var editor: Editor?
  var menu: ((@escaping () -> Void) -> AnyView)?
  var canDrop: (([String]) -> Bool)?
  var drop: (([String]) -> Bool)?
  var targeted: ((Bool) -> Void)?
  var drag: Drag?

  init(_ id: String, _ title: String, icon: String? = nil, style: Style,
    tint: Color = .accentColor, selected: Bool = false, count: Int = 0,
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
struct SidebarFooter: NSViewRepresentable {
  private let item: SidebarItem
  init(_ title: String, icon: String, style: SidebarItem.Style, tint: Color,
    iconTint: Color? = nil, tooltip: String? = nil, selected: Bool, drop: @escaping ([String]) -> Bool,
    activate: @escaping () -> Void
  ) {
    var model = SidebarItem(icon, title, icon: icon, style: style, tint: tint, selected: selected,
      height: style == .note ? 31 : style == .journal ? 28 : 27, activate: activate)
    model.iconTint = iconTint
    if let tooltip { model.tooltip = { .init(title: tooltip) } }
    model.isFooter = true
    model.drop = drop
    item = model
  }
  func makeNSView(context: Context) -> SidebarCell { SidebarCell() }
  func updateNSView(_ view: SidebarCell, context: Context) {
    view.configure(item, inset: 0, environment: context.environment)
  }
  func sizeThatFits(_ proposal: ProposedViewSize, nsView: SidebarCell, context: Context) -> CGSize? {
    CGSize(width: proposal.width ?? 150, height: item.height)
  }
}

struct SidebarOutline: NSViewRepresentable {
  let items: [SidebarItem]
  let spacing: CGFloat
  var inset: CGFloat = 0

  private final class Outline: NSOutlineView {
    override var acceptsFirstResponder: Bool { false }
    override func frameOfOutlineCell(atRow row: Int) -> NSRect { .zero }
    override func mouseDown(with event: NSEvent) {}
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSScrollView()
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.drawsBackground = false
    let outline = Outline()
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
    outline.dataSource = context.coordinator
    outline.delegate = context.coordinator
    scroll.documentView = outline
    context.coordinator.outline = outline
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    context.coordinator.update(self, environment: context.environment)
  }

  static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
    coordinator.outline?.delegate = nil
    coordinator.outline?.dataSource = nil
    coordinator.outline = nil
  }

  @MainActor final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
    private final class Node: NSObject {
      var item: SidebarItem
      var children: [Node] = []
      init(_ item: SidebarItem) { self.item = item }
    }

    weak var outline: NSOutlineView?
    private var roots: [Node] = []
    private var nodes: [String: Node] = [:]
    private var environment = EnvironmentValues()
    private var spacing: CGFloat = 0
    private var inset: CGFloat = 0

    func update(_ model: SidebarOutline, environment: EnvironmentValues) {
      guard let outline else { return }
      self.environment = environment
      spacing = model.spacing
      inset = model.inset
      var next: [String: Node] = [:]
      var structureChanged = false
      var resized = [Node]()
      func reconcile(_ items: [SidebarItem], previous: [Node]) -> [Node] {
        if items.count != previous.count || !zip(items, previous).allSatisfy({ $0.id == $1.item.id }) {
          structureChanged = true
        }
        return items.map { item in
          let node = nodes[item.id] ?? Node(item)
          if node.item.height != item.height { resized.append(node) }
          node.item = item
          next[item.id] = node
          node.children = reconcile(item.children, previous: node.children)
          return node
        }
      }
      roots = reconcile(model.items, previous: roots)
      nodes = next
      if structureChanged { outline.reloadData() }
      let animate = !structureChanged && outline.window?.isVisible == true && !environment.accessibilityReduceMotion
      func expand(_ rows: [Node]) {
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
      if !structureChanged {
        if !resized.isEmpty {
          outline.noteHeightOfRows(withIndexesChanged: IndexSet(resized.map { outline.row(forItem: $0) }.filter { $0 >= 0 }))
        }
        outline.enumerateAvailableRowViews { rowView, index in
          guard let node = outline.item(atRow: index) as? Node,
            let cell = rowView.view(atColumn: 0) as? SidebarCell else { return }
          cell.configure(node.item, inset: self.inset, environment: environment)
        }
      }
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
      ((item as? Node)?.children ?? roots).count
    }
    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
      ((item as? Node)?.children ?? roots)[index]
    }
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
      (item as? Node)?.children.isEmpty == false
    }
    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool { false }
    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
      let node = item as! Node
      return node.item.height + spacing
    }
    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
      let id = NSUserInterfaceItemIdentifier("sidebar-item")
      let cell = outlineView.makeView(withIdentifier: id, owner: self) as? SidebarCell ?? SidebarCell()
      cell.identifier = id
      cell.configure((item as! Node).item, inset: inset, environment: environment)
      return cell
    }
  }
}

#if TASKS || NOTES || JOURNAL
extension SidebarItem {
  /// Only create the existing nested actions editor in a separate popover.
  mutating func actions<Content: View>(@ViewBuilder _ build: @escaping () -> Content) {
    menu = { close in
      AnyView(HaruActionList(close: close, content: build)
        .background(HaruColors.surfacePopover).haruTooltipHost())
    }
  }
}
#endif

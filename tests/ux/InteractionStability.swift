import AppKit

@main @MainActor struct InteractionStability {
  static func main() {
    _ = NSApplication.shared
    let origin = CGPoint(x: 200, y: 100)
    for direction: CGFloat in [-1, 1] {
      let panel = CGRect(x: direction == 1 ? 300 : -100, y: 0, width: 200, height: 240)
      func protected(_ dx: CGFloat, _ y: CGFloat) -> Bool {
        MenuCorridor.contains(.init(x: origin.x + dx * direction, y: y), from: origin, toward: panel)
      }
      precondition(protected(50, 145) && protected(80, 32))
      precondition(!protected(0, 110) && !protected(-5, 101) && !protected(8, 170))
    }
    print("Menu corridor passed for left and right popovers")
    let fixture = TableFixture()
    fixture.check()
  }
}

@MainActor final class TableFixture: NSObject, NSTableViewDataSource {
  enum Item: Equatable { case task(Int, UUID), footer }
  struct Section { let id: String }
  let parent = (sections: [Section(id: "inbox")], other: false)
  var items = (0..<10_000).map { _ in Item.task(0, UUID()) }
  var editing: UUID?
  var destination: Proposal = .none
  func scopedProposal() -> Proposal { destination }
  func numberOfRows(in tableView: NSTableView) -> Int { items.count }

  func check() {
    let scroll = NSScrollView(frame: CGRect(x: 0, y: 0, width: 400, height: 480))
    let table = NSTableView()
    table.headerView = nil
    table.rowHeight = 34
    table.intercellSpacing = .zero
    table.addTableColumn(NSTableColumn(identifier: .init("test")))
    table.dataSource = self
    scroll.documentView = table
    table.reloadData()
    scroll.layoutSubtreeIfNeeded()
    table.scroll(NSPoint(x: 0, y: 3407))
    precondition(table.visibleRect.minY > 3000)
    for phase in ["insert", "delete", "edit", "drag"] {
      let top = table.rows(in: table.visibleRect).location
      let index = top + (phase == "delete" ? 1 : phase == "edit" ? 4 : phase == "drag" ? 6 : 0)
      let reference = items[index]
      if phase == "edit", case .task(_, let id) = reference { editing = id }
      if phase == "drag", case .task(_, let id) = reference {
        destination = .taskDestination(Destination(containerID: "inbox", anchorID: id))
      }
      let offset = table.rect(ofRow: index).minY - table.visibleRect.minY
      #if !BASELINE
      let anchors = viewportAnchors(table)
      #endif
      switch phase {
      case "insert": items.insert(contentsOf: (0..<5).map { _ in Item.task(0, UUID()) }, at: 0)
      case "delete": items.remove(at: top)
      default: items.insert(.task(0, UUID()), at: index)
      }
      table.reloadData()
      #if !BASELINE
      restoreViewport(anchors, table: table)
      #endif
      let drift = table.rect(ofRow: items.firstIndex(of: reference)!).minY - table.visibleRect.minY - offset
      print(phase, "drift pt", drift)
      #if !BASELINE
      precondition(abs(drift) < 1)
      #endif
    }
  }
}

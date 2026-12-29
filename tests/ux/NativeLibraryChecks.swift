#if HARU_LIBRARY_CHECKS && (NOTES || JOURNAL)
import AppKit
import SwiftUI

#if HARU_LIBRARY_MODULE
@testable import HaruBench

// Standalone runner for a testable macOS benchmark module. The standard
// InteractionBench executable can also call verify directly.
@main @MainActor struct NativeLibraryRunner {
  static func main() throws {
    precondition(ProcessInfo.processInfo.environment["HARU_TEST_DIR"]?.hasPrefix("/tmp/haru-interactions.") == true)
    if CommandLine.arguments.last == "seed" {
      try UXWorkload.seed()
      return
    }
    NSApplication.shared.setActivationPolicy(.accessory)
    NSApp.finishLaunching()
    let w = AppModel()
    precondition(w.ready && w.items.count == UXWorkload.count)
    #if JOURNAL
      w.chooseMode(.timeline)
    #else
      w.gallery = false
    #endif
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Product.width, height: 730),
      styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: Root(w: w))
    window.orderBack(nil)
    NativeLibraryChecks.verify(w, window: window)
    window.orderOut(nil)
    window.contentView = nil
    window.close()
  }
}
#endif

@MainActor enum NativeLibraryChecks {
  static func verify(_ w: AppModel, window: NSWindow) {
    func settle() {
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.35))
      window.contentView?.layoutSubtreeIfNeeded()
      window.displayIfNeeded()
    }
    func find<T: NSView>(_ root: NSView, _ type: T.Type, where matches: (T) -> Bool) -> T? {
      guard !root.isHiddenOrHasHiddenAncestor else { return nil }
      if let found = root as? T, matches(found) { return found }
      for child in root.subviews {
        if let result = find(child, type, where: matches) { return result }
      }
      return nil
    }
    func libraryTable() -> NSTableView {
      guard let table = find(window.contentView!, NSTableView.self, where: {
        $0.tableColumns.first?.identifier.rawValue == "library"
      }) else { fatalError("Missing native library table") }
      return table
    }
    settle()
    let list = libraryTable()
    let rows = w.visible
    precondition(rows.count >= 100 && list.numberOfRows >= rows.count)
    let visible = list.rows(in: list.visibleRect)
    precondition(visible.length > 1 && visible.length < rows.count)
    precondition(list.view(atColumn: 0, row: visible.location, makeIfNecessary: false) != nil)
    w.selected = rows.first!.id
    settle()
    list.scroll(.zero)
    settle()
    func firstRecord() -> LibraryCell {
      for index in 0..<min(3, list.numberOfRows) {
        if let cell = list.view(atColumn: 0, row: index, makeIfNecessary: false) as? LibraryCell,
          let child = cell.accessibilityChildren()?.last as? NSAccessibilityElement,
          child.accessibilityRole() == .button {
          precondition(cell.subviews.isEmpty && child.accessibilityLabel()?.isEmpty == false)
          return cell
        }
      }
      fatalError("Missing native record")
    }
    let firstCell = firstRecord()
    w.toggleSelection(rows.first!.id, in: rows)
    settle()
    guard let toggle = firstRecord().accessibilityChildren()?.first as? NSAccessibilityElement,
      toggle.accessibilityRole() == .checkBox else { fatalError("Missing selection control") }
    precondition(toggle.accessibilityPerformPress())
    settle()
    precondition(!w.selecting && w.selection.isEmpty)
    let center = firstCell.convert(NSPoint(x: 25, y: 22), to: nil)
    let target = window.contentView!.hitTest(center)
    precondition(target is LibraryCell, "Record does not receive pointer events")
    firstCell.movePointer(to: center)
    precondition(firstCell.hovered)
    firstCell.clearHover()
    precondition(!firstCell.hovered)
    guard let button = firstCell.accessibilityChildren()?.last as? NSAccessibilityElement else {
      fatalError("Missing record button")
    }
    precondition(button.accessibilityPerformShowMenu())
    settle()
    guard let popover = firstCell.panel, popover.isShown, popover.contentSize.width > 0 else {
      fatalError("Missing record menu")
    }
    popover.close()
    settle()
    precondition(firstCell.panel == nil)
    print("Native record, accessibility selection, menu and pointer routing passed")
    list.scroll(NSPoint(x: 0, y: 480))
    settle()
    let recorded = w.readListOffset?() ?? 0
    precondition(recorded > 300 && abs(recorded - list.visibleRect.minY) < 2)
    #if JOURNAL
      let last = w.timelineMonths.last!.entries.last!
    #else
      let last = rows.last!
    #endif
    w.selected = last.id
    settle()
    let tail = list.rect(ofRow: list.numberOfRows - 1)
    precondition(list.visibleRect.intersects(tail), "Keyboard reveal missed the last row")
    precondition(w.canGoBack)
    w.travel(back: true, in: rows)
    settle()
    precondition(abs(libraryTable().visibleRect.minY - recorded) < 2, "History lost its scroll position")
    precondition(w.selected == rows.first!.id)
    print("Native library reveal and history passed", rows.count, "items", recorded, "points")

    #if NOTES
      w.gallery = true
      settle()
      guard let gallery = find(window.contentView!, NSCollectionView.self, where: {
        $0.numberOfSections > 0 && $0.numberOfItems(inSection: 0) == rows.count
      }) else { fatalError("Missing native gallery") }
      precondition(gallery.visibleItems().allSatisfy { $0.view is LibraryCell })
      let first = IndexPath(item: 0, section: 0)
      let second = IndexPath(item: 1, section: 0)
      let layout = gallery.collectionViewLayout!
      let card = layout.layoutAttributesForItem(at: first)!.frame
      let neighbor = layout.layoutAttributesForItem(at: second)!.frame
      precondition(card.width >= 138 && abs(neighbor.minX - card.maxX - 10) < 1)
      precondition(!gallery.visibleItems().isEmpty && gallery.visibleItems().count < rows.count)
      w.selected = last.id
      settle()
      let destination = IndexPath(item: rows.count - 1, section: 0)
      precondition(gallery.visibleRect.intersects(layout.layoutAttributesForItem(at: destination)!.frame))
      window.setContentSize(NSSize(width: 900, height: 730))
      settle()
      guard let narrow = find(window.contentView!, NSCollectionView.self, where: {
        $0.numberOfSections > 0 && $0.numberOfItems(inSection: 0) == rows.count
      }) else { fatalError("Missing gallery after resize") }
      let resized = narrow.collectionViewLayout!
      precondition(resized.layoutAttributesForItem(at: second)!.frame.minY >= resized.layoutAttributesForItem(at: first)!.frame.maxY)
      print("Native gallery reuse, reveal and adaptive width passed")
      window.setContentSize(NSSize(width: Product.width, height: 730))
      w.gallery = false
      settle()
      precondition(libraryTable().numberOfRows >= rows.count)
    #endif
    precondition(w.error == nil, w.error ?? "")
  }
}
#endif

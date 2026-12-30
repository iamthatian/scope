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
  static func checkChoiceReuse() {
    var called = 0
    let first = NativeChoice(label: "Edit", title: "Edit", symbol: "pencil", action: { called = 1 })
    let button = first.makeButton()
    first.configure(button, enabled: true)
    button.activate()
    precondition(called == 1)
    var second = first
    second.action = { called = 2 }
    second.configure(button, enabled: false)
    button.activate()
    precondition(called == 1)
    second.configure(button, enabled: true)
    button.activate()
    precondition(called == 2, "Identical titles must still replace the record action")
    second.action = nil
    second.items = [.init(title: "New", perform: { called = 3 })]
    second.configure(button, enabled: true)
    precondition(button.accessibilityRole() == .popUpButton)
    let menu = button.choice!.makeMenu()
    menu.performActionForItem(at: 0)
    precondition(called == 3)
  }

  static func verify(_ w: AppModel, window: NSWindow) {
    checkChoiceReuse()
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
    #if NOTES
      func exercise(_ document: NSView, cells: () -> [LibraryCell]) {
        let pool = NSHashTable<LibraryCell>.weakObjects()
        var seen = [ObjectIdentifier: String]()
        var reused = 0
        let top = document.visibleRect.origin
        for pass in 0..<3 {
          for i in 0..<16 {
            autoreleasepool {
              let maxY = max(0, document.bounds.height - document.visibleRect.height)
              document.scroll(CGPoint(x: 0, y: maxY * CGFloat((i * 7) % 16) / 16))
              RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.035))
              window.displayIfNeeded()
              let faces = cells()
              for cell in faces {
                pool.add(cell)
                if let child = cell.accessibilityChildren()?.last as? NSAccessibilityElement,
                   let label = child.accessibilityLabel(),
                   let old = seen.updateValue(label, forKey: ObjectIdentifier(cell)), old != label {
                  reused += 1
                }
              }
              if i == 8 {
                guard let cell = faces.first, let item = cell.makeReferenceItem(),
                      let text = item.item as? String, let ref = EntityRef.parse(text),
                      let note = w.item(ref.id),
                      let child = cell.accessibilityChildren()?.last as? NSAccessibilityElement else {
                  fatalError("No drag preview after reuse")
                }
                precondition(child.accessibilityLabel()?.contains(note.name) == true)
                precondition(item.draggingFrame.width >= cell.bounds.width - 1)
              }
            }
          }
          let live = pool.allObjects
          precondition(live.count < rows.count)
          print("Notes", type(of: document), "pass", pass + 1, "live", live.count,
            "rebound", reused, "MiB", InteractionBench.footprint())
          fflush(stdout)
        }
        precondition(reused > 0)
        document.scroll(top)
        settle()
      }
      exercise(list) {
        let range = list.rows(in: list.visibleRect)
        return (range.location..<NSMaxRange(range)).compactMap {
          list.view(atColumn: 0, row: $0, makeIfNecessary: false) as? LibraryCell
        }
      }
    #endif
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
      exercise(gallery) { gallery.visibleItems().compactMap { $0.view as? LibraryCell } }
      let visibleTiles = gallery.visibleItems().filter { !$0.view.visibleRect.isEmpty }
      guard let tile = visibleTiles.min(by: { $0.view.visibleRect.height < $1.view.visibleRect.height }),
            let path = gallery.indexPath(for: tile),
            let face = tile.view as? LibraryCell,
            let action = face.accessibilityChildren()?.last as? NSAccessibilityElement else {
        fatalError("Missing gallery actions")
      }
      precondition(action.accessibilityPerformShowMenu())
      settle()
      precondition(face.panel?.isShown == true)
      face.panel?.close()
      let id = rows[path.item].id
      w.toggleSelection(id, in: rows)
      settle()
      guard let check = face.accessibilityChildren()?.first as? NSAccessibilityElement,
            check.accessibilityRole() == .checkBox else { fatalError("Missing gallery checkbox") }
      precondition(check.accessibilityPerformPress())
      settle()
      precondition(!w.selecting && w.selection.isEmpty)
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
    #if JOURNAL
      let entry = rows[0]
      let host = NSHostingView(rootView: EntryTitleField(w: w, row: entry))
      host.frame = CGRect(x: 8, y: 8, width: 320, height: 64)
      window.contentView?.addSubview(host)
      settle()
      guard let title = find(host, NSTextField.self, where: { $0.isEditable }),
        window.makeFirstResponder(title), let editor = title.currentEditor() as? NSTextView
      else { fatalError("Cannot edit Journal title") }
      let original = title.stringValue
      editor.insertText("Journal test", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
      precondition(w.item(entry.id)?.title == "Journal test")
      editor.insertText("", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
      precondition(w.item(entry.id)?.title == nil && title.placeholderString?.isEmpty == false)
      editor.insertText(original, replacementRange: NSRange(location: 0, length: 0))
      window.makeFirstResponder(nil)
      host.removeFromSuperview()
      print("Native Journal title editing and placeholder passed")
      let bar = NSHostingView(rootView: EntryMetadataBar(w: w, row: entry))
      bar.frame = CGRect(x: 8, y: 8, width: 360, height: 40)
      window.contentView?.addSubview(bar)
      settle()
      guard let strip = find(bar, JournalControls.Surface.self, where: { _ in true }),
            let mood = find(strip, NativeChoice.Button.self, where: { $0.choice?.label == String(localized: "Mood") }),
            let location = find(strip, NativeChoice.Button.self, where: { $0.choice?.label == String(localized: "Location") })
      else { fatalError("Missing metadata controls") }
      precondition(mood.frame.width > 0 && !mood.frame.intersects(location.frame))
      bar.frame.size.width = 140
      settle()
      precondition(strip.documentView!.frame.width > strip.contentSize.width)
      bar.removeFromSuperview()
      let placePanel = NSHostingView(rootView: PlacePicker(w: w, row: entry))
      placePanel.frame = CGRect(x: 8, y: 8, width: 330, height: 500)
      window.contentView?.addSubview(placePanel)
      settle()
      func action(_ label: String) -> NativeChoice.Button {
        guard let button = find(placePanel, NativeChoice.Button.self, where: { $0.choice?.label == label })
        else { fatalError("Missing Journal action \(label)") }
        return button
      }
      action(String(localized: "Paste map link")).performClick(nil)
      settle()
      guard let url = find(placePanel, NSTextField.self, where: { !($0 is NSSearchField) && $0.isEditable }),
        window.makeFirstResponder(url), let input = url.currentEditor() as? NSTextView
      else { fatalError("Missing map URL field") }
      input.insertText("https://maps.apple.com/?ll=12.5,23.5&q=Fixture", replacementRange: .init(location: 0, length: 0))
      settle()
      action(String(localized: "Add")).performClick(nil)
      settle()
      precondition(w.item(entry.id)?.resolvedPlaces.contains { $0.name == "Fixture" && $0.latitude == 12.5 } == true)
      let other = rows[1]
      let recent = PlaceEntry(name: "Recent fixture", recordedAt: Date())
      w.setPlaces([recent], for: other)
      settle()
      action("Recent fixture").performClick(nil)
      settle()
      let copy = w.item(entry.id)?.resolvedPlaces.last
      precondition(copy?.name == recent.name && copy?.id != recent.id)
      action(String(localized: "Remove location")).performClick(nil)
      settle()
      precondition(w.item(entry.id)?.resolvedPlaces.count == 1)
      w.setPlaces(other.resolvedPlaces, for: other)
      action(String(localized: "Clear")).performClick(nil)
      settle()
      precondition(w.item(entry.id)?.resolvedPlaces.isEmpty == true)
      w.setPlaces(entry.resolvedPlaces, for: entry)
      placePanel.removeFromSuperview()
      print("Native Journal map link and clear passed")
    #endif
    precondition(w.error == nil, w.error ?? "")
  }
}
#endif

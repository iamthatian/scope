import AppKit

@MainActor final class WritingMenuItem: NSMenuItem, NSMenuItemValidation {
  private var run: (() -> Void)?
  private var available: (() -> Bool)?

  convenience init(_ title: String, symbol: String, run: @escaping () -> Void) {
    self.init(title: title, action: #selector(invoke), keyEquivalent: "")
    target = self
    image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    self.run = run
  }

  @objc private func invoke() {
    if validateMenuItem(self) { run?() }
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { available?() ?? true }

  static func styles(_ actions: [WritingAction], shortcuts: Bool = false,
    enabled: (() -> Bool)? = nil, perform: @escaping (WritingAction) -> Void) -> [NSMenuItem] {
    actions.map { action in
      let item = WritingMenuItem(action.title, symbol: action.symbol) { perform(action) }
      if let shade = HighlightShade(rawValue: action.marker) {
        item.image = item.image?.withSymbolConfiguration(.init(paletteColors: [shade.color]))
      }
      if shortcuts, !action.key.isEmpty {
        item.keyEquivalent = action.key
        item.keyEquivalentModifierMask = action.key == "k" ? [.option, .command]
          : action.shifted ? [.shift, .command] : .command
      }
      item.available = enabled
      return item
    }
  }

  static func group(_ title: String, symbol: String, items: [NSMenuItem]) -> NSMenuItem {
    let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
    item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    let menu = NSMenu(title: title)
    items.forEach { menu.addItem($0) }
    item.submenu = menu
    return item
  }
}

/// Resolve the command target at dispatch, including after a key-window change.
@MainActor enum WritingCommands {
  private static var editor: ListTextView? {
    guard let window = NSApp.keyWindow, !window.interaction.blocked,
      window.parent?.interaction.blocked != true, !Privacy.shared.locked,
      let editor = window.firstResponder as? ListTextView, editor.isEditable, !editor.hasMarkedText()
    else { return nil }
    return editor
  }

  static func makeMenuItem() -> NSMenuItem {
    func items(_ actions: [WritingAction]) -> [NSMenuItem] {
      WritingMenuItem.styles(actions, shortcuts: true, enabled: { editor != nil }) { editor?.applyStyle($0) }
    }
    let menu = NSMenu(title: "Format")
    items(WritingAction.inline).forEach { menu.addItem($0) }
    menu.addItem(WritingMenuItem.group("Highlight color", symbol: "highlighter", items: items(WritingAction.colors)))
    for group in [WritingAction.paragraphs, WritingAction.lists] {
      menu.addItem(.separator())
      items(group).forEach { menu.addItem($0) }
    }
    let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
    item.submenu = menu
    return item
  }
}

extension ListTextView {
  func writingMenu(including commands: NSMenu?) -> NSMenu? {
    window?.makeFirstResponder(self)
    linkPopover?.close()
    var items: [NSMenuItem] = []
    if richEditing, isEditable, !sourceMode, attach != nil, !hasMarkedText() {
      if let raw = NSPasteboard.general.string(forType: .string), let url = WebBookmark.url(raw) {
        items.append(WritingMenuItem("Paste as bookmark", symbol: "rectangle.and.paperclip") { [weak self] in
          self?.insertBookmark(url, label: "")
        })
      }
      if let storage = textStorage, selectedRange().length > 0,
        let url = WebBookmark.url((storage.string as NSString).substring(with: selectedRange())) {
        items.append(WritingMenuItem("Show as bookmark", symbol: "bookmark") { [weak self] in
          self?.insertBookmark(url, label: "")
        })
      }
    }
    if copyParagraphLink != nil {
      items.append(WritingMenuItem("Copy paragraph link", symbol: "link") { [weak self] in self?.copyParagraphLink?() })
    }
    if !sourceMode, isEditable, !hasMarkedText() {
      for (title, symbol, group) in [("Highlight color", "highlighter", WritingAction.colors),
        ("Text styles", "bold.italic.underline", WritingAction.inline)] {
        items.append(WritingMenuItem.group(title, symbol: symbol,
          items: WritingMenuItem.styles(group) { [weak self] in self?.applyStyle($0) }))
      }
    }
    guard !items.isEmpty else { return commands }
    let menu = commands ?? NSMenu()
    if menu.numberOfItems > 0 { items.append(.separator()) }
    for item in items.reversed() { menu.insertItem(item, at: 0) }
    return menu
  }
}

@MainActor final class EditorDropdown {
  private(set) var isShown = false

  func show(_ menu: NSMenu, from button: NSButton, onDismiss: (() -> Void)? = nil) {
    defer { onDismiss?() }
    guard button.window != nil, !isShown else { return }
    isShown = true
    defer { isShown = false }
    menu.autoenablesItems = false
    let y = button.isFlipped ? button.bounds.maxY : button.bounds.minY
    menu.popUp(positioning: nil, at: NSPoint(x: button.bounds.minX, y: y), in: button)
  }
}

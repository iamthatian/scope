import AppKit

@MainActor final class WritingMenuItem: NSMenuItem, NSMenuItemValidation {
  private var run: (() -> Void)?
  var available: (() -> Bool)?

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

  static func action(_ title: String, symbol: String, key: String = "",
    modifiers: NSEvent.ModifierFlags = .command, available: (() -> Bool)? = nil,
    run: @escaping () -> Void) -> WritingMenuItem {
    let item = WritingMenuItem(title, symbol: symbol, run: run)
    if !key.isEmpty {
      item.keyEquivalent = key
      item.keyEquivalentModifierMask = modifiers
    }
    item.available = available
    return item
  }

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

  static func dynamicGroup(_ title: String, symbol: String,
    items: @escaping () -> [NSMenuItem]) -> NSMenuItem {
    let item = WritingDynamicMenuItem(title: title, action: nil, keyEquivalent: "")
    item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    let menu = NSMenu(title: title)
    let provider = WritingMenuProvider(items: items)
    menu.delegate = provider
    item.provider = provider
    item.submenu = menu
    return item
  }
}

@MainActor private final class WritingMenuProvider: NSObject, NSMenuDelegate {
  let items: () -> [NSMenuItem]
  init(items: @escaping () -> [NSMenuItem]) { self.items = items }

  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()
    for item in items() { menu.addItem(item) }
  }
}

@MainActor private final class WritingDynamicMenuItem: NSMenuItem {
  var provider: WritingMenuProvider?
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

  private static var document: DocumentPane? { editor?.writingDocument }

  private static func menuAction(_ title: String, symbol: String, key: String = "",
    modifiers: NSEvent.ModifierFlags = .command,
    available: (() -> Bool)? = nil,
    run: @escaping (DocumentPane) -> Void) -> NSMenuItem {
    WritingMenuItem.action(title, symbol: symbol, key: key, modifiers: modifiers, available: {
      (available?() ?? true) && editor != nil && document != nil
    }) {
      guard let document = document else { return }
      run(document)
    }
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
    menu.addItem(.separator())
    menu.addItem(WritingMenuItem.group("Insert", symbol: "plus", items: insertItems()))
    menu.addItem(.separator())
    menu.addItem(WritingMenuItem.group("Document", symbol: "doc.text", items: documentItems()))
    let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
    item.submenu = menu
    return item
  }

  private static func insertItems() -> [NSMenuItem] {
    let blockAvailable: () -> Bool = {
      guard let editor else { return false }
      return editor.isEditable && !editor.sourceMode
    }
    let items: [NSMenuItem] = [
      WritingMenuItem.action(String(localized: "Table"), symbol: "tablecells",
        available: blockAvailable) { editor?.applyStyle(WritingAction.table) },
      WritingMenuItem.action(String(localized: "Code block"),
        symbol: "chevron.left.forwardslash.chevron.right", available: blockAvailable) {
          editor?.applyStyle(WritingAction.code)
        },
      WritingMenuItem.action(String(localized: "Divider"), symbol: "minus",
        available: blockAvailable) { editor?.applyStyle(WritingAction.divider) },
      .separator(),
      menuAction(String(localized: "Insert display equation"), symbol: "function",
        available: { blockAvailable() && document?.canModifyDocument == true }) {
          $0.insertDisplayEquation()
        },
      menuAction(String(localized: "Insert footnote"), symbol: "text.append",
        available: { blockAvailable() && document?.canModifyDocument == true }) {
          $0.insertFootnote()
        },
      menuAction(String(localized: "Convert selection to Unicode math"), symbol: "function",
        available: { document?.canConvertSelectionToUnicodeMath == true }) {
          $0.convertSelectionToUnicodeMath()
        },
      .separator(),
      menuAction(String(localized: "Add row"), symbol: "plus.rectangle.on.rectangle",
        available: { document?.canEditTable == true }) { $0.insertTableRow() },
      menuAction(String(localized: "Add column"), symbol: "plus.rectangle.split.3x1",
        available: { document?.canEditTable == true }) { $0.insertTableColumn() },
      menuAction(String(localized: "Embed note…"), symbol: "doc.text",
        available: { blockAvailable() && document != nil }) { $0.embedItem(.notes) },
      WritingMenuItem.dynamicGroup(String(localized: "Templates"), symbol: "doc.on.doc") {
        guard let document else { return [] }
        var items: [NSMenuItem] = document.templates.map { template in
          WritingMenuItem(template.name, symbol: "doc.on.doc") { [weak document] in
            document?.applyTemplate(template)
          }
        }
        if !items.isEmpty { items.append(.separator()) }
        items.append(WritingMenuItem(String(localized: "Manage templates…"),
          symbol: "gearshape") { [weak document] in document?.manageTemplates() })
        return items
      },
    ]
    return items
  }

  private static func documentItems() -> [NSMenuItem] {
    var items: [NSMenuItem] = [
      menuAction(String(localized: "Copy paragraph link"), symbol: "link",
        available: { document?.canCopyParagraphLink == true }) { $0.copyParagraphLink() },
    ]
    #if NOTES
      items.append(menuAction(String(localized: "Extract selection into a note"),
        symbol: "arrow.up.right.square", available: { document?.canExtractSelection == true }) {
          $0.extractSelection()
        })
    #endif
    items.append(.separator())
    items.append(menuAction(String(localized: "Toggle Markdown source"), symbol: "chevron.left.forwardslash.chevron.right",
      available: { editor?.hasMarkedText() == false && document != nil }) {
        $0.toggleMarkdownSource()
      })
    items.append(menuAction(String(localized: "Paste plain text"), symbol: "doc.on.clipboard",
      available: { document?.canPastePlainText == true }) { $0.pastePlainText() })
    items.append(menuAction(String(localized: "Fold or unfold section"),
      symbol: "chevron.up.chevron.down", key: "[", modifiers: [.command, .option],
      available: { document?.canFoldOrUnfoldSection == true }) { $0.foldOrUnfoldSection() })
    items.append(menuAction(String(localized: "Expand all sections"), symbol: "chevron.up.chevron.down",
      available: { document?.hasFoldedSections == true }) { $0.expandAllSections() })
    items.append(WritingMenuItem.action(String(localized: "Find and replace…"), symbol: "magnifyingglass",
      available: { editor != nil }) {
        editor?.showReplace()
      })
    items.append(WritingMenuItem.dynamicGroup(String(localized: "Outline"), symbol: "list.bullet.indent") {
      guard let document else { return [] }
      return document.outlineHeadings.map { heading in
        let title = String(repeating: "  ", count: max(0, heading.level - 1)) + heading.title
        return WritingMenuItem(title, symbol: heading.level == 1 ? "textformat.size" : "textformat") {
          [weak document] in document?.jumpToOutlineHeading(heading.offset)
        }
      }
    })
    return items
  }
}

extension ListTextView {
  var writingDocument: DocumentPane? {
    var view: NSView? = superview
    while let current = view {
      if let pane = current as? DocumentPane { return pane }
      view = current.superview
    }
    return nil
  }

  var hasFolds: Bool { !folds.isEmpty }

  /// Toggle the disclosure section containing the caret. Explicit `▾` blocks
  /// are the editor's native section state; outline headings retain their
  /// semantic anchors.
  @discardableResult func toggleFoldAtCaret() -> Bool {
    guard !sourceMode, !hasMarkedText(), textLayoutManager?.textContentManager != nil,
      let storage = textStorage else { return false }
    let text = string as NSString
    guard text.length > 0 else { return false }
    let caret = min(max(0, selectedRange().location), text.length)
    let line = caret >= text.length
      ? NSRange(location: text.length, length: 0)
      : text.lineRange(for: NSRange(location: caret, length: 0))
    if line.length > 0, let ref = SectionEditing.lineRef(in: storage, line: line), !ref.id.isEmpty {
      return toggleDisclosure(at: line.location)
    }
    var probe = line.location
    while probe > 0 {
      let previous = text.lineRange(for: NSRange(location: probe - 1, length: 0))
      if let ref = SectionEditing.lineRef(in: storage, line: previous), !ref.id.isEmpty {
        return toggleDisclosure(at: previous.location)
      }
      let content = text.substring(with: previous).trimmingCharacters(in: .whitespacesAndNewlines)
      if content.isEmpty { break }
      probe = previous.location
    }
    return false
  }

  private func advancedMenuItems() -> [NSMenuItem] {
    let pane = writingDocument
    var items: [NSMenuItem] = []
    if let pane {
      let insertItems: [NSMenuItem] = [
        WritingMenuItem.action(String(localized: "Table"), symbol: "tablecells",
          available: { pane.canModifyDocument && pane.owner.view.isEditable }) { [weak pane] in
            pane?.insertTable()
          },
        WritingMenuItem.action(String(localized: "Code block"),
          symbol: "chevron.left.forwardslash.chevron.right",
          available: { pane.canModifyDocument && pane.owner.view.isEditable }) { [weak pane] in
            pane?.owner.view.applyStyle(WritingAction.code)
          },
        WritingMenuItem.action(String(localized: "Divider"), symbol: "minus",
          available: { pane.canModifyDocument && pane.owner.view.isEditable }) { [weak pane] in
            pane?.owner.view.applyStyle(WritingAction.divider)
          },
        .separator(),
        WritingMenuItem.action(String(localized: "Add row"), symbol: "plus.rectangle.on.rectangle",
          available: { pane.canEditTable }) { [weak pane] in pane?.insertTableRow() },
        WritingMenuItem.action(String(localized: "Add column"), symbol: "plus.rectangle.split.3x1",
          available: { pane.canEditTable }) { [weak pane] in pane?.insertTableColumn() },
        WritingMenuItem.action(String(localized: "Insert display equation"), symbol: "function",
          available: { pane.canModifyDocument && pane.owner.view.isEditable }) { [weak pane] in
            pane?.insertDisplayEquation()
          },
        WritingMenuItem.action(String(localized: "Insert footnote"), symbol: "text.append",
          available: { pane.canModifyDocument && pane.owner.view.isEditable }) { [weak pane] in
            pane?.insertFootnote()
          },
        WritingMenuItem.action(String(localized: "Convert selection to Unicode math"), symbol: "function",
          available: { pane.canConvertSelectionToUnicodeMath }) { [weak pane] in
            pane?.convertSelectionToUnicodeMath()
          },
        WritingMenuItem.action(String(localized: "Embed note…"), symbol: "doc.text",
          available: { pane.canModifyDocument && pane.owner.view.isEditable }) {
            [weak pane] in pane?.embedItem(.notes)
          },
      ]
      var templates: [NSMenuItem] = pane.templates.map { template in
        WritingMenuItem(template.name, symbol: "doc.on.doc") { [weak pane] in
          pane?.applyTemplate(template)
        }
      }
      templates.append(WritingMenuItem(String(localized: "Manage templates…"),
        symbol: "gearshape") { [weak pane] in pane?.manageTemplates() })
      let insertWithTemplates = insertItems + [
        WritingMenuItem.group(String(localized: "Templates"), symbol: "doc.on.doc", items: templates)
      ]
      items.append(WritingMenuItem.group(String(localized: "Insert"), symbol: "plus",
        items: insertWithTemplates))
    }
    if copyParagraphLink != nil {
      items.append(WritingMenuItem(String(localized: "Copy paragraph link"), symbol: "link") { [weak self] in
        self?.copyParagraphLink?()
      })
    }
    #if NOTES
      if let pane {
        items.append(WritingMenuItem.action(String(localized: "Extract selection into a note"),
          symbol: "arrow.up.right.square", available: { pane.canExtractSelection }) { [weak pane] in
            pane?.extractSelection()
          })
      }
    #endif
    if let pane {
      var document: [NSMenuItem] = [
        WritingMenuItem.action(String(localized: "Toggle Markdown source"),
          symbol: "chevron.left.forwardslash.chevron.right",
          available: { !pane.owner.view.hasMarkedText() }) { [weak pane] in
            pane?.toggleMarkdownSource()
          },
        WritingMenuItem.action(String(localized: "Paste plain text"), symbol: "doc.on.clipboard",
          available: { pane.canPastePlainText }) { [weak pane] in pane?.pastePlainText() },
        .separator(),
        WritingMenuItem.action(String(localized: "Fold or unfold section"),
          symbol: "chevron.up.chevron.down", key: "[", modifiers: [.command, .option],
          available: { pane.canFoldOrUnfoldSection }) { [weak pane] in pane?.foldOrUnfoldSection() },
        WritingMenuItem.action(String(localized: "Expand all sections"), symbol: "chevron.up.chevron.down",
          available: { pane.hasFoldedSections }) { [weak pane] in pane?.expandAllSections() },
        WritingMenuItem(String(localized: "Find and replace…"), symbol: "magnifyingglass") { [weak self] in
          self?.showReplace()
        },
      ]
      let headings = pane.outlineHeadings
      if !headings.isEmpty {
        document.append(WritingMenuItem.group(String(localized: "Outline"), symbol: "list.bullet.indent",
          items: headings.map { heading in
            let title = String(repeating: "  ", count: max(0, heading.level - 1)) + heading.title
            return WritingMenuItem(title, symbol: heading.level == 1 ? "textformat.size" : "textformat") {
              [weak pane] in pane?.jumpToOutlineHeading(heading.offset)
            }
          }))
      }
      items.append(WritingMenuItem.group(String(localized: "Document"), symbol: "doc.text", items: document))
    }
    return items
  }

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
    items.append(contentsOf: advancedMenuItems())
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

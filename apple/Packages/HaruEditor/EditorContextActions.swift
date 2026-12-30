import SwiftUI

extension ListTextView {
  func presentContextActions(at point: NSPoint, commands: NSMenu?) {
    guard let window else { return }
    window.makeFirstResponder(self)
    linkPopover?.close()
    let popover = NSPopover()
    popover.behavior = .transient
    let actions = HaruActionList(close: { [weak popover] in popover?.close() }) {
      if self.richEditing, self.isEditable, !self.sourceMode, self.attach != nil, !self.hasMarkedText() {
        if let raw = NSPasteboard.general.string(forType: .string), let url = WebBookmark.url(raw) {
          HaruButton("Paste as bookmark", systemImage: "rectangle.and.paperclip") {
            self.insertBookmark(url, label: "")
          }
        }
        if let storage = self.textStorage, self.selectedRange().length > 0,
          let url = WebBookmark.url((storage.string as NSString).substring(with: self.selectedRange())) {
          HaruButton("Show as bookmark", systemImage: "bookmark") {
            self.insertBookmark(url, label: "")
          }
        }
      }
      if self.copyParagraphLink != nil {
        HaruButton("Copy paragraph link", systemImage: "link") { self.copyParagraphLink?() }
      }
      if !self.sourceMode && self.isEditable && !self.hasMarkedText() {
        HaruActionGroup("Highlight color", systemImage: "highlighter") {
          ForEach(WritingAction.colors) { action in
            HaruButton(verbatim: action.title, systemImage: action.symbol) { self.applyStyle(action) }
          }
        }
        HaruActionGroup("Text styles", systemImage: "bold.italic.underline") {
          ForEach(WritingAction.inline) { action in
            HaruButton(verbatim: action.title, systemImage: action.symbol) { self.applyStyle(action) }
          }
        }
      }
      if let commands {
        Divider()
        EditorSystemActions(commands: commands)
      }
    }
    popover.contentViewController = NSHostingController(rootView: actions.background(HaruColors.surfacePopover).haruTooltipHost())
    popover.show(relativeTo: NSRect(origin: point, size: NSSize(width: 1, height: 1)), of: self, preferredEdge: .maxY)
  }
}

/// Render editor dropdown commands in the same list as context actions.
/// AppKit still owns the selectors, checked state and represented objects.
@MainActor final class EditorDropdown: NSObject, NSPopoverDelegate {
  private let panel = NSPopover()
  var isShown: Bool { panel.isShown }
  private var dismissed: (() -> Void)?

  func show(_ menu: NSMenu, from button: NSButton, onDismiss: (() -> Void)? = nil) {
    if panel.isShown { panel.close(); return }
    guard button.window != nil else { onDismiss?(); return }
    dismissed = onDismiss
    menu.autoenablesItems = false
    let actions = HaruActionList(close: { [weak self] in self?.panel.close() }) {
      EditorSystemActions(commands: menu)
    }
    let host = NSHostingController(rootView: actions.background(HaruColors.surfacePopover).haruTooltipHost())
    panel.delegate = self
    panel.behavior = .transient
    panel.animates = false
    panel.contentViewController = host
    panel.contentSize = host.view.fittingSize
    panel.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
  }

  func popoverDidClose(_ notification: Notification) {
    let callback = dismissed
    dismissed = nil
    callback?()
  }
}

/// Keep AppKit's validation, target and represented object for text services.
private struct EditorSystemActions: View {
  let commands: NSMenu

  var body: some View {
    ForEach(commands.items, id: \.self) { item in
      if !item.isHidden && !item.isAlternate {
        if item.isSeparatorItem {
          Divider()
        } else if let submenu = item.submenu {
          HaruActionGroup(item.title) {
            AnyView(EditorSystemActions(commands: submenu))
          }
          .disabled(!item.isEnabled)
        } else if !item.title.isEmpty {
          Button {
            let index = commands.index(of: item)
            if index >= 0 { commands.performActionForItem(at: index) }
          } label: {
            if item.state == .on {
              Label(item.title, systemImage: "checkmark")
            } else {
              Text(item.title)
            }
          }
          .disabled(!item.isEnabled || item.action == nil)
        }
      }
    }
  }
}

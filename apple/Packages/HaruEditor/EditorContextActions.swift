import SwiftUI

extension ListTextView {
  func presentContextActions(at point: NSPoint, commands: NSMenu?) {
    guard let window else { return }
    window.makeFirstResponder(self)
    linkPopover?.close()
    let popover = NSPopover()
    popover.behavior = .transient
    let actions = HaruActionList(close: { [weak popover] in popover?.close() }) {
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
        } else if item.action != nil && !item.title.isEmpty {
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
          .haruTooltip(item.title)
          .disabled(!item.isEnabled)
        }
      }
    }
  }
}

import Combine
import Foundation
#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Provider-local state. No selection state is stored on an attachment, which
/// can be shared by multiple occurrences or windows.
@MainActor final class AttachmentPresentation: ObservableObject {
  @Published private(set) var selected = false
  #if os(macOS)
  weak var editor: NSTextView?
  weak var host: NSView?
  weak var capture: InteractionContext?
  weak var attachment: NSTextAttachment?
  var offset = -1
  weak var owner: AttachmentMembership?

  func bind(to owner: AttachmentMembership, editor: NSTextView, attachment: NSTextAttachment,
    offset: Int) {
    self.owner?.unbind(self)
    self.editor = editor
    self.attachment = attachment
    self.offset = offset
    self.owner = owner
    owner.bind(self)
  }

  func setSelected(_ value: Bool) {
    if value != selected { selected = value }
  }

  func select() {
    guard let editor, let storage = editor.textStorage, let attachment,
      offset >= 0, offset < storage.length, !editor.hasMarkedText(),
      storage.attribute(.attachment, at: offset, effectiveRange: nil) as? NSTextAttachment === attachment,
      let window = editor.window, window.interaction.permits(.activate, editor) else { return }
    window.makeFirstResponder(editor)
    editor.setSelectedRange(NSRange(location: offset, length: 1))
  }

  var editable: Bool { editor?.isEditable == true && editor?.hasMarkedText() == false }

  var permitsHover: Bool {
    guard let host, let window = host.window, window.interaction.permits(.hover, host),
      host.visibleRect.contains(host.convert(window.mouseLocationOutsideOfEventStream, from: nil)) else { return false }
    return true
  }
  #else
  var editable: Bool { true }
  var permitsHover: Bool { true }
  #endif
}

#if os(macOS)
@MainActor protocol AttachmentSelectionOwner: NSTextView {
  var attachmentMembership: AttachmentMembership { get }
}

@MainActor final class AttachmentMembership {
  private let mounts = NSHashTable<AttachmentPresentation>.weakObjects()
  private(set) var ranges: [NSRange] = []
  func bind(_ mount: AttachmentPresentation) {
    mounts.add(mount)
    mount.setSelected(contains(mount.offset))
  }
  func unbind(_ mount: AttachmentPresentation) { mounts.remove(mount) }
  func contains(_ offset: Int) -> Bool { ranges.contains { NSLocationInRange(offset, $0) } }

  func update(_ ranges: [NSRange]) {
    guard ranges != self.ranges else { return }
    self.ranges = ranges
    for mount in mounts.allObjects { mount.setSelected(contains(mount.offset)) }
  }
}
#endif

import AppKit

extension EditorGeometry {
  /// Read through the live mount. A detached provider may still be retained
  /// for a layout turn, but its frames no longer describe this editor.
  func attachmentFrames(for attachment: NSTextAttachment) -> AttachmentMeasurement? {
    if let table = attachment as? HaruTableAttachment, let host = table.hostView,
      host.isDescendant(of: editor), let grid = host.measurement {
      return AttachmentMeasurement(
        reserved: editor.convert(host.bounds, from: host),
        content: editor.convert(grid.content, from: host),
        interaction: editor.convert(grid.interaction, from: host),
        controls: editor.convert(grid.controls, from: host))
    }
    guard let embed = attachment as? HaruEmbedAttachment, let host = embed.mediaHost,
      host.isDescendant(of: editor) else { return nil }
    if let container = host.superview as? MediaPreviewContainer {
      return .media(in: editor.convert(container.bounds, from: container), fraction: embed.displayFraction)
    }
    let frame = editor.convert(host.bounds, from: host)
    return AttachmentMeasurement(reserved: frame, content: frame, interaction: frame, controls: frame)
  }
}

#if os(macOS)
import AppKit
  // TextKit replaces the provider when an edit shifts its character offset.
  // Give each provider a distinct shell so late removal of the old provider
  // cannot detach the live player. Retain the content across one layout turn.
  private final class AttachmentShell: NSView {
    override func viewWillMove(toSuperview newSuperview: NSView?) {
      if newSuperview == nil, let content = subviews.first {
        DispatchQueue.main.async { withExtendedLifetime(content) {} }
      }
      super.viewWillMove(toSuperview: newSuperview)
    }

    func install(_ content: NSView) {
      frame.size = content.frame.size
      content.autoresizingMask = [.width, .height]
      addSubview(content)
    }
  }

#else
import UIKit
#endif

/// Frames share one coordinate space. TextKit supplies the reserved origin,
/// including any baseline adjustment, when projecting into editor coordinates.
struct AttachmentMeasurement: Equatable {
  let reserved: CGRect
  let content: CGRect
  let interaction: CGRect
  let controls: CGRect

  static func media(in rect: CGRect, fraction: CGFloat) -> Self {
    let layout = MediaPreviewLayout(lineWidth: rect.width, fraction: fraction)
    let card = layout.frame(in: rect)
    let image = card.insetBy(dx: min(6, card.width / 2), dy: min(6, card.height / 2))
    return Self(reserved: rect, content: image, interaction: card,
      controls: card.insetBy(dx: -6, dy: 0).intersection(rect))
  }

  static func box(width: CGFloat, height: CGFloat, baseline: CGFloat = 0) -> Self {
    let rect = CGRect(x: 0, y: baseline, width: width, height: height)
    return Self(reserved: rect, content: rect, interaction: rect, controls: rect)
  }
}

struct AttachmentProposal {
  let lineWidth: CGFloat
  let font: EditorFont
}

@MainActor protocol NativeAttachmentMeasurer: NSTextAttachment {
  func measureAttachment(_ proposal: AttachmentProposal) -> AttachmentMeasurement
}

@MainActor protocol AttachmentLayoutOwner: AnyObject {
  func measuredAttachment(_ attachment: NSTextAttachment, proposal: AttachmentProposal,
    measurement: AttachmentMeasurement)
}

/// TextKit may pass an internal content view. Resolve its owning editor
/// without storing editor state on a shared or replayed attachment.
@MainActor protocol AttachmentRendererHost: AnyObject {
  var attachmentPreviews: Set<ExtensionRegistry.Preview> { get }
}

@MainActor
class NativeAttachmentViewProvider: NSTextAttachmentViewProvider {
  static func make(for kind: ExtensionRegistry.Preview, attachment: NSTextAttachment,
                   parent: PlatformView?, container: NSTextContainer?, location: any NSTextLocation,
                   fallback: @autoclosure () -> String,
                   renderer: () -> NativeAttachmentViewProvider) -> NativeAttachmentViewProvider {
    var ancestor = parent
    while let view = ancestor, !(view is any AttachmentRendererHost) { ancestor = view.superview }
    #if os(macOS)
    if ancestor == nil { ancestor = container?.textView }
    #endif
    guard let host = ancestor as? any AttachmentRendererHost, !host.attachmentPreviews.contains(kind) else {
      return renderer()
    }
    let provider = AttachmentFallbackProvider(textAttachment: attachment, parentView: parent,
      textLayoutManager: container?.textLayoutManager, location: location)
    provider.label = fallback()
    return provider
  }

  #if os(macOS)
  private(set) weak var editor: (any AttachmentSelectionOwner)?
  private(set) var occurrence = -1
  #endif

  override init(
    textAttachment: NSTextAttachment,
    parentView: PlatformView?,
    textLayoutManager: NSTextLayoutManager?,
    location: any NSTextLocation
  ) {
    super.init(
      textAttachment: textAttachment,
      parentView: parentView,
      textLayoutManager: textLayoutManager,
      location: location)
    #if os(macOS)
    editor = (parentView as? any AttachmentSelectionOwner)
      ?? (textLayoutManager?.textContainer?.textView as? any AttachmentSelectionOwner)
    if let manager = textLayoutManager?.textContentManager {
      occurrence = manager.offset(from: manager.documentRange.location, to: location)
    }
    #endif
    tracksTextAttachmentViewBounds = true
  }

  #if os(macOS)
  func mount(_ content: NSView) {
    let shell = AttachmentShell()
    shell.install(content)
    view = shell
  }
  #endif

  override func attachmentBounds(
    for attributes: [NSAttributedString.Key: Any],
    location: any NSTextLocation,
    textContainer: NSTextContainer?,
    proposedLineFragment: CGRect,
    position: CGPoint
  ) -> CGRect {
    guard let renderer = textAttachment as? any NativeAttachmentMeasurer else {
      return super.attachmentBounds(
        for: attributes, location: location, textContainer: textContainer,
        proposedLineFragment: proposedLineFragment, position: position)
    }
    let container = textContainer?.size.width ?? proposedLineFragment.width
    let width = proposedLineFragment.width > 0 ? min(proposedLineFragment.width, container) : container
    let proposal = AttachmentProposal(lineWidth: width,
      font: (attributes[.font] as? EditorFont) ?? EditorFont.systemFont(ofSize: 16))
    let measurement = renderer.measureAttachment(proposal)
    #if os(macOS)
    (editor as? any AttachmentLayoutOwner)?.measuredAttachment(renderer, proposal: proposal,
      measurement: measurement)
    #endif
    return measurement.reserved
  }
}

/// Keep the reserved geometry and original object. No resource loader,
/// controller, edit action or playback subscription is created for fallback.
private final class AttachmentFallbackProvider: NativeAttachmentViewProvider {
  var label = ""
  override func loadView() {
    #if os(macOS)
    view = NSTextField(wrappingLabelWithString: label)
    #else
    let text = UILabel()
    text.numberOfLines = 0
    text.text = label
    view = text
    #endif
  }
}

extension HaruEmbedAttachment: NativeAttachmentMeasurer {
  func measureAttachment(_ proposal: AttachmentProposal) -> AttachmentMeasurement {
    let input = descriptor
    let available = max(1, proposal.lineWidth - 4)
    switch kindRaw {
    case "image", "video":
      let layout = MediaPreviewLayout(lineWidth: available, fraction: input.displayFraction)
      let ratio = kindRaw == "video" ? 16.0 / 9 : max(0.1, input.aspectRatio ?? 1.5)
      let rect = CGRect(x: 0, y: 0, width: available, height: layout.height(aspect: ratio))
      return .media(in: rect, fraction: input.displayFraction)
    case "audio":
      return .box(width: min(available, 380), height: input.transcript?.isEmpty == false ? 114 : 82)
    case "bookmark":
      return .box(width: available, height: expanded ? 440 : 92)
    case "pdf":
      return .box(width: expanded ? available : min(available, 380), height: expanded ? 480 : 78)
    case "entity":
      let font = proposal.font
      fontSize = font.pointSize
      let title = EntityRef.fromEmbedID(input.embedID).map {
        EntityEmbedStore.shared.snapshot(for: $0).title
      } ?? input.title
      let textWidth = ceil((title as NSString).size(withAttributes: [.font: font]).width)
      let iconAndPadding = ceil(font.pointSize * 1.35) + 12
      let width = min(max(120, available), max(48, textWidth + iconAndPadding))
      return .box(width: width, height: ceil(font.ascender - font.descender), baseline: font.descender)
    default:
      return .box(width: min(available, 360), height: 60)
    }
  }
}

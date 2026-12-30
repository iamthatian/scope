import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Stable native controls for the destination, optional status and unlink action.
/// The caller owns the relationship and decides whether removal is allowed.
struct RelationshipRow {
  let destination: NativeChoice
  var available = true
  var badge: String?
  var remove: NativeChoice?
  var revealRemoval = true

  @MainActor final class Controls {
    let open: NativeChoice.Button
    let unlink: NativeChoice.Button
    #if os(macOS)
    let stack = NSStackView()
    let status = NSTextField(labelWithString: "")
    #else
    let stack = UIStackView()
    let status = UILabel()
    #endif

    init(_ row: RelationshipRow) {
      open = row.destination.makeButton()
      unlink = (row.remove ?? NativeChoice(label: "", title: "")).makeButton()
      #if os(macOS)
      stack.orientation = .horizontal
      stack.alignment = .centerY
      stack.detachesHiddenViews = true
      status.font = .systemFont(ofSize: 10)
      status.lineBreakMode = .byTruncatingTail
      unlink.widthAnchor.constraint(equalToConstant: 24).isActive = true
      #else
      stack.axis = .horizontal
      stack.alignment = .fill
      status.font = .preferredFont(forTextStyle: .caption2)
      status.adjustsFontForContentSizeCategory = true
      let width = unlink.widthAnchor.constraint(equalToConstant: 44)
      width.priority = .defaultHigh
      width.isActive = true
      #endif
      stack.spacing = 6
      open.setContentHuggingPriority(.defaultLow, for: .horizontal)
      status.setContentHuggingPriority(.defaultHigh, for: .horizontal)
      stack.addArrangedSubview(open)
      stack.addArrangedSubview(status)
      stack.addArrangedSubview(unlink)
    }

    func update(_ row: RelationshipRow, enabled: Bool) {
      row.destination.configure(open, enabled: enabled && row.available)
      status.isHidden = row.badge == nil
      unlink.isHidden = row.remove == nil
      // Keep the reserved space during hover so long titles stay still.
      #if os(macOS)
      let visible = row.revealRemoval && row.remove != nil
      #else
      let visible = row.remove != nil
      #endif
      row.remove?.configure(unlink, enabled: enabled && visible)
      #if os(macOS)
      open.toolTip = row.destination.label
      status.stringValue = row.badge ?? ""
      status.textColor = row.badge == "Cycle" ? NSColor(HaruColors.statusOverdue) : .secondaryLabelColor
      unlink.alphaValue = visible ? 1 : 0
      unlink.toolTip = row.remove?.label
      if row.remove == nil { unlink.choice = nil }
      #else
      status.text = row.badge
      status.textColor = row.badge == "Cycle" ? UIColor(HaruColors.statusOverdue) : .secondaryLabel
      if row.remove == nil { unlink.invoke = nil }
      #endif
    }
  }

  @MainActor func makeCoordinator() -> Controls { Controls(self) }
}

#if os(macOS)
extension RelationshipRow: NSViewRepresentable {
  func makeNSView(context: Context) -> NSStackView { context.coordinator.stack }
  func updateNSView(_ view: NSStackView, context: Context) {
    context.coordinator.update(self, enabled: context.environment.isEnabled)
  }
  func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSStackView, context: Context) -> CGSize? {
    let size = nsView.fittingSize
    return CGSize(width: proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? size.width, height: max(24, size.height))
  }
}
#else
extension RelationshipRow: UIViewRepresentable {
  func makeUIView(context: Context) -> UIStackView { context.coordinator.stack }
  func updateUIView(_ view: UIStackView, context: Context) {
    context.coordinator.update(self, enabled: context.environment.isEnabled)
  }
  func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIStackView, context: Context) -> CGSize? {
    let size = uiView.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
    return CGSize(width: proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? size.width, height: max(44, size.height))
  }
}
#endif

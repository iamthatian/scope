#if TASKS || NOTES
import SwiftUI

/// Compact record choices appear in review, scheduling and split-view pickers.
/// Keep their native button keyboard and accessibility behavior across reuse.
struct RecordAction {
  let title: String
  var lines = 1
  var callout = false
  var symbol: String?
  let action: () -> Void
}

#if os(macOS)
import AppKit
extension RecordAction: NSViewRepresentable {
  final class Control: NSButton {
    var invoke: (() -> Void)?
    @objc func activate() { invoke?() }
  }
  func makeNSView(context: Context) -> Control {
    let button = Control(frame: .zero)
    button.target = button
    button.action = #selector(Control.activate)
    button.isBordered = false
    button.alignment = .natural
    button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return button
  }
  func updateNSView(_ button: Control, context: Context) {
    button.invoke = action
    button.title = title
    button.setAccessibilityLabel(title)
    button.font = .systemFont(ofSize: callout ? 12 : 13)
    button.isEnabled = context.environment.isEnabled
    button.cell?.wraps = lines > 1
    button.lineBreakMode = .byTruncatingTail
    button.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
    button.imagePosition = symbol == nil ? .noImage : .imageLeading
  }
  func sizeThatFits(_ proposal: ProposedViewSize, nsView: Control, context: Context) -> CGSize? {
    guard let width = proposal.width, width.isFinite, let font = nsView.font else { return nil }
    let inset = nsView.image.map { $0.size.width + 6 } ?? 0
    let line = ceil(font.ascender - font.descender + font.leading)
    let size = (title as NSString).boundingRect(with: CGSize(width: max(1, width - inset), height: .greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font]).size
    return CGSize(width: width, height: min(line * CGFloat(lines), max(line, ceil(size.height))))
  }
}
#elseif os(iOS)
import UIKit
extension RecordAction: UIViewRepresentable {
  final class Control: UIButton {
    var invoke: (() -> Void)?
    @objc func activate() { invoke?() }
  }
  func makeUIView(context: Context) -> Control {
    let control = Control(frame: .zero)
    control.contentHorizontalAlignment = .leading
    control.addTarget(control, action: #selector(Control.activate), for: .touchUpInside)
    control.setTitleColor(.label, for: .normal)
    control.setTitleColor(.secondaryLabel, for: .highlighted)
    control.titleLabel?.adjustsFontForContentSizeCategory = true
    return control
  }
  func updateUIView(_ control: Control, context: Context) {
    control.invoke = action
    control.isEnabled = context.environment.isEnabled
    control.setTitle(title, for: .normal)
    control.titleLabel?.font = .preferredFont(forTextStyle: callout ? .callout : .body, compatibleWith: control.traitCollection)
    control.titleLabel?.numberOfLines = lines
    control.titleLabel?.lineBreakMode = .byTruncatingTail
  }
  func sizeThatFits(_ proposal: ProposedViewSize, uiView: Control, context: Context) -> CGSize? {
    guard let width = proposal.width, width.isFinite, let label = uiView.titleLabel else { return nil }
    return CGSize(width: width, height: ceil(label.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height))
  }
}
#endif
#endif

import SwiftUI

/// Only the displayed thumbnail changes. Keep the decoded image across size changes.
struct PreviewSizeButton {
  let image: CGImage
  let title: String
  let captured: String?
  @Binding var width: CGFloat

  static func toggled(_ width: CGFloat) -> CGFloat { width == 100 ? 300 : 100 }
  static func adjusted(_ width: CGFloat, increment: Bool) -> CGFloat {
    min(600, max(80, width + (increment ? 40 : -40)))
  }

  func size(_ proposal: ProposedViewSize) -> CGSize {
    let w = CGFloat(image.width), h = CGFloat(image.height)
    let scale = max(0, min(min(width, proposal.width ?? width) / w,
                           min(width * 0.7, proposal.height ?? width * 0.7) / h))
    return CGSize(width: w * scale, height: h * scale)
  }

  private var choices: NativeChoice {
    let group = captured.map { String(localized: "Captured \($0)") }
    return NativeChoice(label: title, title: "", items: [100, 200, 300, 450, 600].map { value in
      .init(title: String(localized: "Preview at \(value) pt"), checked: width == CGFloat(value),
        group: group) { width = CGFloat(value) }
    })
  }
}

#if os(macOS)
import AppKit
extension PreviewSizeButton: NSViewRepresentable {
  final class Button: NSButton {
    var toggle: (() -> Void)?
    @objc func activate() { toggle?() }
  }
  func makeNSView(context: Context) -> Button {
    let button = Button()
    button.isBordered = false
    button.imagePosition = .imageOnly
    button.imageScaling = .scaleProportionallyUpOrDown
    button.wantsLayer = true
    button.layer?.cornerRadius = 6
    button.layer?.masksToBounds = true
    button.target = button
    button.action = #selector(Button.activate)
    return button
  }
  func updateNSView(_ button: Button, context: Context) {
    button.image = NSImage(cgImage: image, size: .zero)
    button.toggle = { width = Self.toggled(width) }
    button.menu = choices.makeMenu()
    button.isEnabled = context.environment.isEnabled
    button.setAccessibilityLabel(title)
  }
  func sizeThatFits(_ proposal: ProposedViewSize, nsView: Button, context: Context) -> CGSize? { size(proposal) }
}
#else
import UIKit
extension PreviewSizeButton: UIViewRepresentable {
  func makeUIView(context: Context) -> NativeChoice.Button {
    let button = NativeChoice.Button(frame: .zero)
    button.addTarget(button, action: #selector(NativeChoice.Button.activate), for: .touchUpInside)
    button.contentHorizontalAlignment = .fill
    button.contentVerticalAlignment = .fill
    button.imageView?.contentMode = .scaleAspectFit
    button.layer.cornerRadius = 6
    button.clipsToBounds = true
    return button
  }
  func updateUIView(_ button: NativeChoice.Button, context: Context) {
    button.setImage(UIImage(cgImage: image).withRenderingMode(.alwaysOriginal), for: .normal)
    button.invoke = { width = Self.toggled(width) }
    button.setPrimaryChoices(choices.menuSections(), primary: false)
    button.isEnabled = context.environment.isEnabled
    button.accessibilityLabel = title
  }
  func sizeThatFits(_ proposal: ProposedViewSize, uiView: NativeChoice.Button, context: Context) -> CGSize? { size(proposal) }
}
#endif

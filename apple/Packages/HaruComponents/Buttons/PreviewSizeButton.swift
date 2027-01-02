import CoreGraphics
import Foundation
#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Only the displayed thumbnail changes. Keep the decoded image across size changes.
@MainActor
final class PreviewSizeButton: MediaButtonBase {
  private static let presetWidths: [Int] = [100, 200, 300, 450, 600]

  private var cgImage: CGImage
  private var itemTitle: String
  private var capturedText: String?
  var previewWidth: CGFloat {
    didSet {
      guard previewWidth != oldValue else { return }
      updatePresentation()
      invalidateIntrinsicContentSize()
      onWidthChange?(previewWidth)
    }
  }
  var onWidthChange: ((CGFloat) -> Void)?

  static func toggled(_ width: CGFloat) -> CGFloat { width == 100 ? 300 : 100 }
  static func adjusted(_ width: CGFloat, increment: Bool) -> CGFloat {
    min(600, max(80, width + (increment ? 40 : -40)))
  }

  static func fittedSize(image: CGImage, width: CGFloat, maxWidth: CGFloat? = nil, maxHeight: CGFloat? = nil) -> CGSize {
    let w = max(1, CGFloat(image.width))
    let h = max(1, CGFloat(image.height))
    let boundW = min(width, maxWidth ?? width)
    let boundH = min(width * 0.7, maxHeight ?? width * 0.7)
    let scale = max(0, min(boundW / w, boundH / h))
    return CGSize(width: w * scale, height: h * scale)
  }

  init(
    image: CGImage,
    title: String,
    captured: String? = nil,
    width: CGFloat = 100,
    onWidthChange: ((CGFloat) -> Void)? = nil
  ) {
    self.cgImage = image
    self.itemTitle = title
    self.capturedText = captured
    self.previewWidth = width
    self.onWidthChange = onWidthChange
    super.init(frame: .zero)
    setup()
    updatePresentation()
  }

  required init?(coder: NSCoder) { nil }

  func configure(image: CGImage, title: String, captured: String?, width: CGFloat) {
    self.cgImage = image
    self.itemTitle = title
    self.capturedText = captured
    self.previewWidth = width
    updatePresentation()
    invalidateIntrinsicContentSize()
  }

  private func setup() {
    #if os(macOS)
      isBordered = false
      imagePosition = .imageOnly
      imageScaling = .scaleProportionallyUpOrDown
      wantsLayer = true
      layer?.cornerRadius = 6
      layer?.masksToBounds = true
      target = self
      action = #selector(toggleSize)
    #else
      contentHorizontalAlignment = .fill
      contentVerticalAlignment = .fill
      imageView?.contentMode = .scaleAspectFit
      layer.cornerRadius = 6
      clipsToBounds = true
      addTarget(self, action: #selector(toggleSize), for: .touchUpInside)
      accessibilityTraits = [.button, .adjustable]
    #endif
  }

  private func updatePresentation() {
    #if os(macOS)
      image = NSImage(cgImage: cgImage, size: .zero)
      toolTip = capturedText ?? String(localized: "Resize preview")
      setAccessibilityLabel(itemTitle)
      setAccessibilityValue("\(Int(previewWidth)) points")
      menu = buildMenu()
    #else
      setImage(UIImage(cgImage: cgImage).withRenderingMode(.alwaysOriginal), for: .normal)
      accessibilityLabel = itemTitle
      accessibilityValue = "\(Int(previewWidth)) points"
      menu = buildMenu()
      showsMenuAsPrimaryAction = false
    #endif
  }

  @objc private func toggleSize() {
    previewWidth = Self.toggled(previewWidth)
  }

  override var intrinsicContentSize: CGSize {
    Self.fittedSize(image: cgImage, width: previewWidth)
  }

  #if os(macOS)
    private func buildMenu() -> NSMenu {
      let menu = NSMenu()
      if let capturedText, !capturedText.isEmpty {
        let header = NSMenuItem(title: String(localized: "Captured \(capturedText)"), action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())
      }
      for value in Self.presetWidths {
        let item = NSMenuItem(
          title: String(localized: "Preview at \(value) pt"),
          action: #selector(selectPreset(_:)),
          keyEquivalent: ""
        )
        item.target = self
        item.tag = value
        item.state = previewWidth == CGFloat(value) ? .on : .off
        menu.addItem(item)
      }
      return menu
    }

    @objc private func selectPreset(_ sender: NSMenuItem) {
      previewWidth = CGFloat(sender.tag)
    }

    override func accessibilityPerformIncrement() -> Bool {
      previewWidth = Self.adjusted(previewWidth, increment: true)
      return true
    }

    override func accessibilityPerformDecrement() -> Bool {
      previewWidth = Self.adjusted(previewWidth, increment: false)
      return true
    }
  #else
    private func buildMenu() -> UIMenu {
      let title = capturedText.map { String(localized: "Captured \($0)") } ?? ""
      let actions = Self.presetWidths.map { value in
        UIAction(
          title: String(localized: "Preview at \(value) pt"),
          state: previewWidth == CGFloat(value) ? .on : .off
        ) { [weak self] _ in
          self?.previewWidth = CGFloat(value)
        }
      }
      return UIMenu(title: title, children: actions)
    }

    override func accessibilityIncrement() {
      previewWidth = Self.adjusted(previewWidth, increment: true)
    }

    override func accessibilityDecrement() {
      previewWidth = Self.adjusted(previewWidth, increment: false)
    }
  #endif
}

import AppKit
import SwiftUI

enum Kind: String, CaseIterable {
  case tasks = "Tasks"
  case notes = "Notes"
  case journal = "Journal"
}

@main
@MainActor
struct GallerySnapshot {
  static func main() throws {
    _ = NSApplication.shared
    let dir = URL(fileURLWithPath: "build/showcase", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

    try render(
      HaruControlGallery().preferredColorScheme(.light),
      appearance: .aqua,
      width: 780,
      height: 1180,
      output: dir.appendingPathComponent("HaruControlGallery-Light.png")
    )
    try render(
      HaruControlGallery().preferredColorScheme(.dark),
      appearance: .darkAqua,
      width: 780,
      height: 1180,
      output: dir.appendingPathComponent("HaruControlGallery-Dark.png")
    )
    print("PASS GallerySnapshot")
  }

  static func render<Content: View>(
    _ content: Content,
    appearance: NSAppearance.Name,
    width: CGFloat,
    height: CGFloat,
    output: URL
  ) throws {
    let host = NSHostingView(rootView: content)
    let rect = CGRect(x: 0, y: 0, width: width, height: height)
    let window = NSWindow(
      contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false
    )
    window.appearance = NSAppearance(named: appearance)
    window.contentView = host
    window.display()
    RunLoop.main.run(until: Date().addingTimeInterval(0.35))
    host.layoutSubtreeIfNeeded()
    let bitmap = NSBitmapImageRep(
      bitmapDataPlanes: nil,
      pixelsWide: Int(host.bounds.width) * 2,
      pixelsHigh: Int(host.bounds.height) * 2,
      bitsPerSample: 8,
      samplesPerPixel: 4,
      hasAlpha: true,
      isPlanar: false,
      colorSpaceName: .deviceRGB,
      bytesPerRow: 0,
      bitsPerPixel: 0
    )!
    bitmap.size = host.bounds.size
    host.cacheDisplay(in: host.bounds, to: bitmap)
    try bitmap.representation(using: .png, properties: [:])!.write(to: output)
  }
}

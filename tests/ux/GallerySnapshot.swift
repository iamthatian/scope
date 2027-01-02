import AppKit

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
      HaruControlGallery(),
      appearance: .aqua,
      width: 780,
      height: 1180,
      output: dir.appendingPathComponent("HaruControlGallery-Light.png")
    )
    try render(
      HaruControlGallery(),
      appearance: .darkAqua,
      width: 780,
      height: 1180,
      output: dir.appendingPathComponent("HaruControlGallery-Dark.png")
    )
    print("PASS GallerySnapshot")
  }

  static func render(
    _ content: NSView,
    appearance: NSAppearance.Name,
    width: CGFloat,
    height: CGFloat,
    output: URL
  ) throws {
    let rect = CGRect(x: 0, y: 0, width: width, height: height)
    content.frame = rect
    let window = NSWindow(
      contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false
    )
    window.appearance = NSAppearance(named: appearance)
    window.contentView = content
    window.display()
    RunLoop.main.run(until: Date().addingTimeInterval(0.35))
    content.layoutSubtreeIfNeeded()
    let bitmap = NSBitmapImageRep(
      bitmapDataPlanes: nil,
      pixelsWide: Int(content.bounds.width) * 2,
      pixelsHigh: Int(content.bounds.height) * 2,
      bitsPerSample: 8,
      samplesPerPixel: 4,
      hasAlpha: true,
      isPlanar: false,
      colorSpaceName: .deviceRGB,
      bytesPerRow: 0,
      bitsPerPixel: 0
    )!
    bitmap.size = content.bounds.size
    content.cacheDisplay(in: content.bounds, to: bitmap)
    try bitmap.representation(using: .png, properties: [:])!.write(to: output)
  }
}

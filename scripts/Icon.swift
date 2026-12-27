import AppKit

for size in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let n = size * scale
    let bitmap = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4,
      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.current = context
    let c = context.cgContext
    c.scaleBy(x: CGFloat(n) / 100, y: CGFloat(n) / 100)
    let product = CommandLine.arguments[2]
    let colors: [String: NSColor] = [
      "Tasks": NSColor(srgbRed: 0.36, green: 0.42, blue: 0.30, alpha: 1),
      "Notes": NSColor(srgbRed: 0.29, green: 0.37, blue: 0.51, alpha: 1),
      "Journal": NSColor(srgbRed: 0.69, green: 0.29, blue: 0.21, alpha: 1),
    ]
    let accent = colors[product]!
    let paper = NSColor(srgbRed: 1, green: 0.96, blue: 0.87, alpha: 1)
    let phone = CommandLine.arguments.count == 4 && n == 1024
    let tile =
      phone
      ? NSBezierPath(rect: NSRect(x: 0, y: 0, width: 100, height: 100))
      : NSBezierPath(
        roundedRect: NSRect(x: 6, y: 6, width: 88, height: 88), xRadius: 21, yRadius: 21)
    c.saveGState()
    tile.addClip()
    NSGradient(starting: accent.blended(withFraction: 0.13, of: .white)!, ending: accent)!.draw(
      in: tile, angle: -90)
    paper.setFill()
    c.move(to: CGPoint(x: 30, y: 0))
    func curve(_ a: CGFloat, _ b: CGFloat, _ d: CGFloat, _ e: CGFloat, _ x: CGFloat, _ y: CGFloat) {
      c.addCurve(
        to: CGPoint(x: x, y: y), control1: CGPoint(x: a, y: b), control2: CGPoint(x: d, y: e))
    }
    curve(32, 19, 14, 16, 16, 27)
    curve(18, 36, 28, 46, 37, 50)
    curve(38, 64, 49, 81, 57, 81)
    curve(62, 79, 56, 66, 51, 59)
    curve(60, 70, 73, 82, 80, 79)
    curve(83, 71, 69, 59, 55, 50)
    curve(66, 43, 63, 33, 60, 29)
    curve(56, 20, 65, 13, 69, 0)
    c.closePath()
    c.fillPath()
    accent.setFill()
    c.fillEllipse(in: CGRect(x: 29, y: 31, width: 5, height: 6))
    c.setLineCap(.round)
    c.setLineJoin(.round)
    let badge = NSBezierPath(
      roundedRect: NSRect(x: 54, y: 17, width: 28, height: 28), xRadius: 7, yRadius: 7)
    badge.lineWidth = 3
    accent.setStroke()
    badge.stroke()
    paper.setFill()
    badge.fill()
    c.setLineWidth(3)
    if product == "Tasks" {
      c.move(to: CGPoint(x: 60, y: 31))
      c.addLine(to: CGPoint(x: 66, y: 25))
      c.addLine(to: CGPoint(x: 76, y: 37))
      c.strokePath()
    } else if product == "Notes" {
      c.setLineWidth(2)
      for y in [25, 31, 37] {
        c.move(to: CGPoint(x: 61, y: y))
        c.addLine(to: CGPoint(x: y == 25 ? 70 : 75, y: y))
        c.strokePath()
      }
    } else {
      accent.setFill()
      for i in 0..<5 {
        let angle = CGFloat(i) * .pi * 0.4
        c.fillEllipse(
          in: CGRect(x: 64 + 6 * sin(angle), y: 27 + 6 * cos(angle), width: 8, height: 8))
      }
      paper.setFill()
      c.fillEllipse(in: CGRect(x: 66, y: 29, width: 4, height: 4))
    }
    c.restoreGState()
    if phone {
      try bitmap.representation(using: .png, properties: [:])!.write(
        to: URL(fileURLWithPath: CommandLine.arguments[3]))
      exit(0)
    }
    let suffix = scale == 1 ? "" : "@2x"
    try bitmap.representation(using: .png, properties: [:])!.write(
      to: URL(fileURLWithPath: "build/Haru.iconset/icon_\(size)x\(size)\(suffix).png"))
  }
}

func chunk(_ name: String, _ data: Data) -> Data {
  var length = UInt32(data.count + 8).bigEndian
  return Data(name.utf8) + withUnsafeBytes(of: &length) { Data($0) } + data
}
var icons = Data()
for (size, code) in [
  (16, "icp4"), (32, "icp5"), (64, "icp6"), (128, "ic07"), (256, "ic08"), (512, "ic09"),
  (1024, "ic10"),
] {
  let file = size == 1024 ? "512x512@2x" : size == 64 ? "32x32@2x" : "\(size)x\(size)"
  icons += chunk(
    code, try Data(contentsOf: URL(fileURLWithPath: "build/Haru.iconset/icon_\(file).png")))
}
try chunk("icns", icons).write(to: URL(fileURLWithPath: CommandLine.arguments[1]))

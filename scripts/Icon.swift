import AppKit
import ImageIO

let args = CommandLine.arguments
guard args.count >= 3 else {
  fputs("usage: icon <output.icns> <Tasks|Notes|Journal|Scope> [phone-1024.png]\n", stderr)
  exit(2)
}

let product = args[2]
let assetName: String
switch product.lowercased() {
case "tasks": assetName = "tasks.png"
case "notes": assetName = "notes.png"
case "journal": assetName = "journal.png"
case "scope": assetName = "scope.png"
default:
  fputs("unknown product: \(product)\n", stderr)
  exit(2)
}

func resolveAssetURL(_ name: String) -> URL? {
  let fm = FileManager.default
  var candidates: [URL] = []
  if let srcRoot = ProcessInfo.processInfo.environment["SRCROOT"], !srcRoot.isEmpty {
    candidates.append(
      URL(fileURLWithPath: srcRoot).deletingLastPathComponent()
        .appendingPathComponent("assets").appendingPathComponent(name))
  }
  let filePath = #filePath
  if filePath.hasPrefix("/") {
    candidates.append(
      URL(fileURLWithPath: filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("assets").appendingPathComponent(name))
  }
  let exeURL = URL(fileURLWithPath: args[0]).standardizedFileURL
  candidates.append(
    exeURL.deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("assets").appendingPathComponent(name))
  candidates.append(
    URL(fileURLWithPath: fm.currentDirectoryPath)
      .appendingPathComponent("assets").appendingPathComponent(name))
  return candidates.first { fm.fileExists(atPath: $0.path) }
}

guard
  let assetURL = resolveAssetURL(assetName),
  let sourceData = try? Data(contentsOf: assetURL),
  let sourceRep = NSBitmapImageRep(data: sourceData),
  let sourceCG = sourceRep.cgImage
else {
  fputs("failed to load asset \(assetName)\n", stderr)
  exit(1)
}

// Convert source to predictable 8-bit RGBA sRGB buffer for geometry detection and corner extension.
let srcW = sourceCG.width
let srcH = sourceCG.height
var rgba = [UInt8](repeating: 0, count: srcW * srcH * 4)
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
guard
  let srcCtx = CGContext(
    data: &rgba, width: srcW, height: srcH, bitsPerComponent: 8, bytesPerRow: srcW * 4,
    space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
else {
  fputs("failed to create source bitmap context\n", stderr)
  exit(1)
}
srcCtx.draw(sourceCG, in: CGRect(x: 0, y: 0, width: srcW, height: srcH))

@inline(__always)
func pixel(_ x: Int, _ y: Int) -> (Int, Int, Int) {
  let cx = min(max(x, 0), srcW - 1)
  let cy = min(max(y, 0), srcH - 1)
  let i = (cy * srcW + cx) * 4
  return (Int(rgba[i]), Int(rgba[i + 1]), Int(rgba[i + 2]))
}

// Detect the squircle bounding box by scanning centerlines against the outer backdrop color.
let bg = pixel(10, 10)
func diffFromBg(_ x: Int, _ y: Int) -> Int {
  let p = pixel(x, y)
  return max(abs(p.0 - bg.0), abs(p.1 - bg.1), abs(p.2 - bg.2))
}

let midX = srcW / 2
let midY = srcH / 2
var x0 = 0
while x0 < midX && diffFromBg(x0, midY) <= 12 { x0 += 1 }
var x1 = srcW - 1
while x1 > midX && diffFromBg(x1, midY) <= 12 { x1 -= 1 }
var y0 = 0
while y0 < midY && diffFromBg(midX, y0) <= 12 { y0 += 1 }
var y1 = srcH - 1
while y1 > midY && diffFromBg(midX, y1) <= 12 { y1 -= 1 }

// Crop a centered square inset past the outer rim highlight of the artwork.
let side = min(x1 - x0, y1 - y0)
let inset = max(28, Int(Double(side) * 0.024))
let cropSide = side - inset * 2
let cropX = (x0 + x1) / 2 - cropSide / 2
let cropY = (y0 + y1) / 2 - cropSide / 2

// Build a seamless full-bleed square image (cropSide x cropSide) by clamping pixels outside the
// artwork's safe inner rounded rect onto its nearest interior boundary pixel (averaged locally).
var fullBytes = [UInt8](repeating: 255, count: cropSide * cropSide * 4)
let half = Double(cropSide) * 0.5
let safeR = Double(cropSide) * 0.28
let boxHalf = half - safeR
let safeMargin = Double(cropSide) * 0.015

@inline(__always)
func sampleBlurred(_ sx: Double, _ sy: Double) -> (UInt8, UInt8, UInt8) {
  let ix = Int(sx.rounded())
  let iy = Int(sy.rounded())
  var r = 0, g = 0, b = 0
  for dy in -2...2 {
    for dx in -2...2 {
      let p = pixel(ix + dx, iy + dy)
      r += p.0
      g += p.1
      b += p.2
    }
  }
  return (UInt8(r / 25), UInt8(g / 25), UInt8(b / 25))
}

for y in 0..<cropSide {
  let py = Double(y) + 0.5 - half
  let ay = abs(py)
  let dy = ay - boxHalf
  for x in 0..<cropSide {
    let px = Double(x) + 0.5 - half
    let ax = abs(px)
    let dx = ax - boxHalf

    let dstIdx = (y * cropSide + x) * 4
    let qx = max(dx, 0.0)
    let qy = max(dy, 0.0)
    let dist = hypot(qx, qy)
    let limit = safeR - safeMargin

    if dx > 0.0 && dy > 0.0 && dist > limit {
      // Project radially back onto the safe inner corner arc so local charcoal tone continues seamlessly.
      let scale = limit / dist
      let clampedX = (px >= 0 ? 1.0 : -1.0) * (boxHalf + qx * scale) + half
      let clampedY = (py >= 0 ? 1.0 : -1.0) * (boxHalf + qy * scale) + half
      let (r, g, b) = sampleBlurred(Double(cropX) + clampedX, Double(cropY) + clampedY)
      fullBytes[dstIdx] = r
      fullBytes[dstIdx + 1] = g
      fullBytes[dstIdx + 2] = b
      fullBytes[dstIdx + 3] = 255
    } else {
      let srcIdx = ((cropY + y) * srcW + (cropX + x)) * 4
      fullBytes[dstIdx] = rgba[srcIdx]
      fullBytes[dstIdx + 1] = rgba[srcIdx + 1]
      fullBytes[dstIdx + 2] = rgba[srcIdx + 2]
      fullBytes[dstIdx + 3] = 255
    }
  }
}

guard
  let fullProvider = CGDataProvider(data: Data(fullBytes) as CFData),
  let fullCG = CGImage(
    width: cropSide, height: cropSide, bitsPerComponent: 8, bitsPerPixel: 32,
    bytesPerRow: cropSide * 4, space: srgb,
    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
    provider: fullProvider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
else {
  fputs("failed to create seamless full-bleed CGImage\n", stderr)
  exit(1)
}

func pngData(from cgImage: CGImage) -> Data {
  let data = NSMutableData()
  let dest = CGImageDestinationCreateWithData(data as CFMutableData, "public.png" as CFString, 1, nil)!
  CGImageDestinationAddImage(dest, cgImage, nil)
  CGImageDestinationFinalize(dest)
  return data as Data
}

// iOS / watchOS mode: write opaque 1024x1024 full-bleed PNG and exit.
if args.count == 4 {
  let n = 1024
  let ctx = CGContext(
    data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0,
    space: srgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
  ctx.interpolationQuality = .high
  ctx.draw(fullCG, in: CGRect(x: 0, y: 0, width: n, height: n))
  let outCG = ctx.makeImage()!
  try pngData(from: outCG).write(to: URL(fileURLWithPath: args[3]))
  exit(0)
}

// macOS mode: render Apple macOS squircle iconset and pack into .icns.
for size in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let n = size * scale
    let bitmap = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4,
      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.current = context
    let c = context.cgContext
    c.interpolationQuality = .high

    let s = CGFloat(n)
    // Apple macOS icon grid: 824x824 squircle centered in 1024x1024 canvas.
    let tileSize = s * (824.0 / 1024.0)
    let origin = (s - tileSize) * 0.5
    let tileRect = CGRect(x: origin, y: origin, width: tileSize, height: tileSize)
    let radius = tileSize * 0.2237
    let tilePath = CGPath(roundedRect: tileRect, cornerWidth: radius, cornerHeight: radius, transform: nil)

    // Subtle native macOS drop shadow.
    c.saveGState()
    c.setShadow(
      offset: CGSize(width: 0, height: -s * (10.0 / 1024.0)),
      blur: s * (22.0 / 1024.0),
      color: CGColor(colorSpace: srgb, components: [0, 0, 0, 0.36])!)
    c.addPath(tilePath)
    c.setFillColor(CGColor(colorSpace: srgb, components: [0.1, 0.1, 0.12, 1])!)
    c.fillPath()
    c.restoreGState()

    // Draw clipped full-bleed artwork.
    c.saveGState()
    c.addPath(tilePath)
    c.clip()
    c.draw(fullCG, in: tileRect)
    c.restoreGState()

    // Crisp subtle inner edge sheen so dark icons remain defined on dark wallpapers/Dock.
    c.saveGState()
    c.addPath(tilePath)
    c.clip()
    let strokeWidth = max(1.0, s * (2.5 / 1024.0))
    c.addPath(tilePath)
    c.setStrokeColor(CGColor(colorSpace: srgb, components: [1, 1, 1, 0.14])!)
    c.setLineWidth(strokeWidth)
    c.strokePath()
    c.restoreGState()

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
try chunk("icns", icons).write(to: URL(fileURLWithPath: args[1]))

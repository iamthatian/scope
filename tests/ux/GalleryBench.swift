import SwiftUI
import ImageIO

protocol Entity {}
struct Fixture: Entity {}
@MainActor final class Library<Record: Entity> {
  var reads = 0
  var paused = false
  let bytes: Data
  init() {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2048, pixelsHigh: 1536,
      bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false,
      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    memset(bitmap.bitmapData!, 128, bitmap.bytesPerRow * bitmap.pixelsHigh)
    bytes = bitmap.representation(using: .jpeg, properties: [:])!
  }
  func previewBytes(_ key: String, for row: UUID) async throws -> Data {
    reads += 1
    await Task.yield()
    while paused { try Task.checkCancellation(); await Task.yield() }
    return bytes
  }
}

@main @MainActor struct GalleryBench {
  static func main() async {
    let library = Library<Fixture>()
    let row = UUID()
    #if !BASELINE
    let shared = GalleryThumbnails()
    library.paused = true
    let first = Task { await shared.thumbnail("same", row: row, library: library) }
    let second = Task { await shared.thumbnail("same", row: row, library: library) }
    while library.reads == 0 { await Task.yield() }
    first.cancel()
    library.paused = false
    let cancelled = await first.value
    let retained = await second.value
    precondition(cancelled == nil && retained?.width == 600 && library.reads == 1)
    let cached = await shared.thumbnail("same", row: row, library: library)
    precondition(cached != nil && library.reads == 1)
    #endif
    for keys in [1, 4, 24] {
      var times = [Double]()
      var counts = [Int]()
      for _ in 0..<9 {
        let cache = GalleryThumbnails()
        library.reads = 0
        let start = CACurrentMediaTime()
        let jobs = (0..<24).map { index in
          Task { await cache.thumbnail(String(index % keys), row: row, library: library) }
        }
        for job in jobs {
          let image = await job.value
          precondition(image?.width == 600)
        }
        times.append((CACurrentMediaTime() - start) * 1000)
        counts.append(library.reads)
        #if !BASELINE
        precondition(library.reads == keys)
        #endif
      }
      print(keys, "distinct keys, 24 requests, median reads", counts.sorted()[4], "median ms", times.sorted()[4])
    }
  }
}

#if JOURNAL
import ImageIO
import Foundation

/// Decode only the pixels used by the timeline. No full-size fallback or
/// process-wide cache retains private media after a cell leaves the window.
enum EntryThumbnail {
  @MainActor static func load(_ key: String, id: UUID, from diary: Diary, scale: CGFloat) async -> CGImage? {
    guard !Task.isCancelled, let bytes = try? await diary.previewBytes(key, for: id),
      !Task.isCancelled else { return nil }
    return await decode(bytes, pixels: Int(ceil(44 * max(1, scale))))
  }

  nonisolated private static func decode(_ bytes: Data, pixels: Int) async -> CGImage? {
    guard !Task.isCancelled, let source = CGImageSourceCreateWithData(bytes as CFData, nil) else { return nil }
    return CGImageSourceCreateThumbnailAtIndex(source, 0, [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceShouldCacheImmediately: true,
      kCGImageSourceThumbnailMaxPixelSize: pixels,
    ] as CFDictionary)
  }
}
#endif

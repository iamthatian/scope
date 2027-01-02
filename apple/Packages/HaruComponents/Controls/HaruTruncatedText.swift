import CoreGraphics

/// Pure truncation comparator based on measured layout dimensions rather than character counts.
/// Works accurately across proportional fonts, Unicode, Korean/CJK glyphs, sidebar resizing,
/// and single- or multi-line limits.
enum HaruTruncationDetector {
  static func isTruncated(
    renderedSize: CGSize,
    idealSize: CGSize,
    lineLimit: Int,
    tolerance: CGFloat = 1.0
  ) -> Bool {
    guard renderedSize.width > 0, renderedSize.height > 0,
      idealSize.width > 0, idealSize.height > 0
    else {
      return false
    }
    if lineLimit <= 1 {
      return idealSize.width > renderedSize.width + tolerance
        || idealSize.height > renderedSize.height + tolerance
    }
    return idealSize.height > renderedSize.height + tolerance
  }
}

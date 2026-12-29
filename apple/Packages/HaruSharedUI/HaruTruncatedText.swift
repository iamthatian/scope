import SwiftUI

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

/// Reusable text component that applies a line limit, detects actual rendered truncation
/// via layout measurement, and conditionally reveals the full text in a Haru tooltip only
/// when clipped.
struct HaruTruncatedText: View {
  let text: String
  var lineLimit: Int = 1
  var font: Font? = nil
  var placement: TooltipPlacement = .automatic

  @SwiftUI.State private var renderedSize: CGSize = .zero
  @SwiftUI.State private var idealSize: CGSize = .zero

  private var isTruncated: Bool {
    HaruTruncationDetector.isTruncated(
      renderedSize: renderedSize,
      idealSize: idealSize,
      lineLimit: lineLimit
    )
  }

  init(
    _ text: String,
    lineLimit: Int = 1,
    font: Font? = nil,
    placement: TooltipPlacement = .automatic
  ) {
    self.text = text
    self.lineLimit = max(1, lineLimit)
    self.font = font
    self.placement = placement
  }

  var body: some View {
    styledText
      .lineLimit(lineLimit)
      .truncationMode(.tail)
      .onGeometryChange(for: CGSize.self) { $0.size } action: { renderedSize = $0 }
      .background(
        ZStack {
          if lineLimit == 1 {
            styledText
              .lineLimit(1)
              .fixedSize(horizontal: true, vertical: false)
              .onGeometryChange(for: CGSize.self) { $0.size } action: { idealSize = $0 }
          } else {
            styledText
              .lineLimit(nil)
              .fixedSize(horizontal: false, vertical: true)
              .frame(width: renderedSize.width > 0 ? renderedSize.width : nil, alignment: .leading)
              .onGeometryChange(for: CGSize.self) { $0.size } action: { idealSize = $0 }
          }
        }
        .hidden()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
      )
      .haruTooltip(text, placement: placement, when: isTruncated)
  }

  @ViewBuilder
  private var styledText: some View {
    if let font {
      Text(text).font(font)
    } else {
      Text(text)
    }
  }
}

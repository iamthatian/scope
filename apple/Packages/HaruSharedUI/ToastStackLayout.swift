import SwiftUI

/// Custom SwiftUI Layout for Haru's collapsible toast stack.
/// - Stacks upward from the bottom edge (index 0 is front/newest at bottom).
/// - In collapsed mode, background cards adopt the front card's visual height
///   and peek out behind it by `collapsedOffset` (8 pt per card).
/// - In expanded mode, every card restores its intrinsic height with `expandedGap` (8 pt) spacing.
struct ToastStackLayout: Layout {
  var isExpanded: Bool
  var collapsedOffset: CGFloat = ToastStyle.collapsedOffset
  var expandedGap: CGFloat = ToastStyle.expandedGap

  func sizeThatFits(
    proposal: ProposedViewSize,
    subviews: Subviews,
    cache: inout ()
  ) -> CGSize {
    guard !subviews.isEmpty else { return .zero }

    let cardProposal = ProposedViewSize(width: proposal.width, height: nil)
    let frontSize = subviews[0].sizeThatFits(cardProposal)
    let resolvedWidth = proposal.width ?? frontSize.width

    if isExpanded {
      var totalHeight: CGFloat = 0
      var maxWidth: CGFloat = resolvedWidth
      for (index, subview) in subviews.enumerated() {
        let size = subview.sizeThatFits(ProposedViewSize(width: resolvedWidth, height: nil))
        totalHeight += size.height
        maxWidth = max(maxWidth, size.width)
        if index > 0 {
          totalHeight += expandedGap
        }
      }
      return CGSize(width: maxWidth, height: totalHeight)
    } else {
      let extraPeek = CGFloat(max(0, subviews.count - 1)) * collapsedOffset
      return CGSize(width: resolvedWidth, height: frontSize.height + extraPeek)
    }
  }

  func placeSubviews(
    in bounds: CGRect,
    proposal: ProposedViewSize,
    subviews: Subviews,
    cache: inout ()
  ) {
    guard !subviews.isEmpty else { return }

    let width = bounds.width

    if isExpanded {
      var currentBottom = bounds.maxY
      for subview in subviews {
        let size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
        subview.place(
          at: CGPoint(x: bounds.midX, y: currentBottom),
          anchor: .bottom,
          proposal: ProposedViewSize(width: width, height: size.height)
        )
        currentBottom -= (size.height + expandedGap)
      }
    } else {
      let frontSize = subviews[0].sizeThatFits(ProposedViewSize(width: width, height: nil))
      let clampedProposal = ProposedViewSize(width: width, height: frontSize.height)

      for (index, subview) in subviews.enumerated() {
        let bottomY = bounds.maxY - CGFloat(index) * collapsedOffset
        subview.place(
          at: CGPoint(x: bounds.midX, y: bottomY),
          anchor: .bottom,
          proposal: clampedProposal
        )
      }
    }
  }
}

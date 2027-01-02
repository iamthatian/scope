import CoreGraphics

/// Pure horizontal geometry for the task detail surface, restored from the
/// pre-migration task detail layout: a centered document capped at
/// `HaruMetrics.documentWidth`, a trailing fixed inspector column, and the
/// compact threshold where the inspector becomes a popover.
struct TaskDetailLayout: Equatable {
  let compact: Bool
  let pageLeading: CGFloat
  let pageWidth: CGFloat
  let contentLeading: CGFloat
  let contentWidth: CGFloat
  let inspectorLeading: CGFloat
  let inspectorWidth: CGFloat
  let topPadding: CGFloat
  let columnGap: CGFloat

  static var minimumTwoColumnWidth: CGFloat {
    HaruMetrics.TaskDetail.compactThreshold
  }

  static func resolve(availableWidth: CGFloat) -> TaskDetailLayout {
    typealias Metrics = HaruMetrics.TaskDetail
    let width = max(0, availableWidth)
    let compact = width < Metrics.compactThreshold
    let padding = width < 960 ? Metrics.minimumPadding : Metrics.outerPadding
    let gap: CGFloat = compact ? 0 : (width < 960 ? Metrics.minimumGap : Metrics.columnGap)
    let columnWidth: CGFloat = compact ? 0 : Metrics.columnWidth
    let total = HaruMetrics.documentWidth + gap + columnWidth
    let margin = max(0, width - total - padding * 2) / 2 + padding
    let trailingSpace = margin + gap + columnWidth
    let documentWidth = max(0, width - margin - trailingSpace)
    let titleGutter = Metrics.titleGutter
    let contentLeading = margin + titleGutter
    let contentWidth = max(1, documentWidth - titleGutter)
    let inspectorLeading = compact ? 0 : width - margin - columnWidth
    return TaskDetailLayout(
      compact: compact,
      pageLeading: margin,
      pageWidth: compact ? documentWidth : documentWidth + gap + columnWidth,
      contentLeading: contentLeading,
      contentWidth: contentWidth,
      inspectorLeading: inspectorLeading,
      inspectorWidth: columnWidth,
      topPadding: compact ? Metrics.compactTopPadding : Metrics.topPadding,
      columnGap: gap)
  }
}

import SwiftUI

// MARK: - Contextual Inline Notice

/// Persistent condition displayed inside the affected feature (e.g. Focus or reminder settings).
/// Neutral surface, no global banner, no layout-jarring red bar.
struct InlineNotice: View {
  let item: FeedbackItem
  var onAction: ((FeedbackAction) -> Void)? = nil

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .top, spacing: 9) {
        Image(systemName: item.symbol)
          .font(.system(size: 15, weight: .medium))
          .foregroundStyle(ToastStyle.iconColor(for: item.severity))
          .padding(.top, 1)
          .accessibilityHidden(true)

        VStack(alignment: .leading, spacing: 3) {
          Text(item.title)
            #if os(macOS)
              .font(.system(size: 13, weight: .medium))
            #else
              .font(.subheadline.weight(.medium))
            #endif
            .foregroundStyle(.primary)

          if let detail = item.detail, !detail.isEmpty {
            Text(detail)
              #if os(macOS)
                .font(.system(size: 12))
              #else
                .font(.footnote)
              #endif
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }

      if let action = item.action {
        HaruButton(verbatim: action.title) {
          if let onAction {
            onAction(action)
          } else {
            action.handler()
          }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .padding(.leading, 24)
      }
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      ToastStyle.noticeBackground,
      in: RoundedRectangle(cornerRadius: 10, style: .continuous)
    )
    .overlay(
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .stroke(HaruSemantic.divider, lineWidth: 1)
    )
    .accessibilityElement(children: .contain)
  }
}

// MARK: - Passive Status Indicator

/// Quiet background status indicator (Offline / Syncing / Synced) that never interrupts.
struct StatusIndicator: View {
  let status: FeedbackStatus

  var body: some View {
    if status != .idle {
      HStack(spacing: 5) {
        Image(systemName: status.symbol)
          .font(.system(size: 11, weight: .medium))
          .foregroundStyle(status == .offline ? HaruSemantic.waiting : .secondary)
        Text(status.title)
          #if os(macOS)
            .font(.system(size: 11, weight: .medium))
          #else
            .font(.caption.weight(.medium))
          #endif
          .foregroundStyle(.secondary)
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 4)
      .background(ToastStyle.noticeBackground, in: Capsule())
      .overlay(Capsule().stroke(HaruSemantic.divider, lineWidth: 0.75))
      .accessibilityElement(children: .combine)
      .accessibilityLabel(status.title)
    }
  }
}

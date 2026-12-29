#if TASKS
  import SwiftUI

  /// Wraps a drag source while measuring its real laid-out size. The preview
  /// builder receives that size so the drag representation keeps the source's
  /// typography, properties and point dimensions instead of shrinking to a
  /// generic title pill.
  struct SourceSizedDragSource<Content: View, Preview: View>: View {
    @SwiftUI.State private var size = CGSize.zero
    let payload: () -> String
    let onBegin: (CGSize) -> Void
    let onEnd: (Bool) -> Void
    let preview: (CGSize) -> Preview
    @ViewBuilder let content: () -> Content

    init(
      payload: @escaping () -> String,
      onBegin: @escaping (CGSize) -> Void = { _ in },
      onEnd: @escaping (Bool) -> Void = { _ in },
      @ViewBuilder preview: @escaping (CGSize) -> Preview,
      @ViewBuilder content: @escaping () -> Content
    ) {
      self.payload = payload
      self.onBegin = onBegin
      self.onEnd = onEnd
      self.preview = preview
      self.content = content
    }

    var body: some View {
      content()
        .background {
          GeometryReader { proxy in
            Color.clear
              .onAppear {
                if proxy.size != size { size = proxy.size }
              }
              .onChange(of: proxy.size) { _, next in
                if next != size { size = next }
              }
          }
        }
        .haruDraggable(
          payload: payload,
          onBegin: { onBegin(size) },
          onEnd: onEnd
        ) {
          preview(size)
        }
    }
  }

  extension View {
    /// Attach a drag source to an already-styled item without restructuring
    /// its layout. The item's measured size is passed to `onBegin` and to the
    /// preview builder so both the placeholder and the floating image match
    /// the source presentation.
    func sourceDragSource<Preview: View>(
      payload: @escaping () -> String,
      onBegin: @escaping (CGSize) -> Void = { _ in },
      onEnd: @escaping (Bool) -> Void = { _ in },
      @ViewBuilder preview: @escaping (CGSize) -> Preview
    ) -> some View {
      SourceSizedDragSource(payload: payload, onBegin: onBegin, onEnd: onEnd,
        preview: preview) { self }
    }
  }

  private func dragPreviewSize(_ measured: CGSize, fallback: CGSize) -> CGSize {
    CGSize(width: measured.width > 1 ? measured.width : fallback.width,
      height: measured.height > 1 ? measured.height : fallback.height)
  }

  // MARK: - Calendar agenda

  /// Mirrors the day agenda's task row (`dayTaskRow`).
  struct CalendarAgendaTaskPreview: View {
    let name: String
    let current: Bool
    let due: Bool
    let showsBlockButton: Bool
    let measured: CGSize

    var body: some View {
      let size = dragPreviewSize(measured, fallback: CGSize(width: 240, height: 30))
      HStack(spacing: 8) {
        Image(systemName: "circle")
          .font(.system(size: 12, weight: .regular))
          .foregroundStyle(current ? Kind.tasks.tint : Color.secondary)
        HStack(spacing: 5) {
          Text(name)
            .font(.system(size: 12.5, weight: current ? .semibold : .regular))
            .foregroundStyle(.primary)
            .lineLimit(1)
          if due {
            Text(String(localized: "Due"))
              .font(.system(size: 10, weight: .semibold))
              .foregroundStyle(HaruColors.statusWaiting)
              .padding(.horizontal, 5)
              .padding(.vertical, 1)
              .background(HaruColors.statusWaiting.opacity(0.12), in: Capsule())
          }
        }
        Spacer(minLength: 4)
        if showsBlockButton {
          Image(systemName: "calendar.badge.plus")
            .font(.system(size: 11))
            .foregroundStyle(current ? Kind.tasks.tint : HaruColors.secondaryTone(opacity: 0.6))
        }
      }
      .padding(.vertical, 4)
      .padding(.horizontal, 6)
      .frame(width: size.width, height: size.height, alignment: .leading)
      .background {
        if current {
          RoundedRectangle(cornerRadius: 6)
            .fill(Kind.tasks.tint.opacity(0.11))
            .stroke(Kind.tasks.tint.opacity(0.45), lineWidth: 1)
        }
      }
      .clipped()
    }
  }

  /// Mirrors the day agenda's Apple Calendar event row.
  struct CalendarAgendaEventPreview: View {
    let title: String
    let calendarName: String
    let startText: String
    let endText: String
    let allDay: Bool
    let accent: Color
    let selected: Bool
    let measured: CGSize

    var body: some View {
      let size = dragPreviewSize(measured, fallback: CGSize(width: 240, height: 44))
      HStack(alignment: .top, spacing: 8) {
        VStack(alignment: .trailing, spacing: 1) {
          if allDay {
            Text("All day")
              .font(.system(size: 10.5, weight: .medium))
              .foregroundStyle(.secondary)
          } else {
            Text(startText)
              .font(.system(size: 11, weight: .medium).monospacedDigit())
              .foregroundStyle(.secondary)
            Text(endText)
              .font(.system(size: 10).monospacedDigit())
              .foregroundStyle(.tertiary)
          }
        }
        .frame(width: 52, alignment: .trailing)
        RoundedRectangle(cornerRadius: 1.5)
          .fill(accent.opacity(0.8))
          .frame(width: 2.5)
          .padding(.vertical, 1)
        VStack(alignment: .leading, spacing: 2) {
          Text(title)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(.primary)
            .multilineTextAlignment(.leading)
            .lineLimit(2)
          Text(calendarName)
            .font(.system(size: 10.5))
            .foregroundStyle(.tertiary)
            .lineLimit(1)
        }
        Spacer(minLength: 0)
      }
      .padding(.vertical, 4)
      .padding(.horizontal, 4)
      .frame(width: size.width, height: size.height, alignment: .topLeading)
      .background(selected ? Kind.tasks.tint.opacity(0.14) : accent.opacity(0.055),
        in: .rect(cornerRadius: 6))
      .overlay(
        RoundedRectangle(cornerRadius: 6)
          .stroke(selected ? Kind.tasks.tint.opacity(0.55) : Color.clear, lineWidth: 1)
      )
      .clipped()
    }
  }

  // MARK: - Calendar time grid

  /// Mirrors a timed event block in the hourly timeline, including its
  /// duration-derived height so the preview never collapses to a one-line pill.
  struct CalendarTimeBlockPreview: View {
    let title: String
    let timeMinutes: String
    let accent: Color
    let measured: CGSize

    var body: some View {
      let size = dragPreviewSize(measured, fallback: CGSize(width: 180, height: 30))
      HStack(alignment: .top, spacing: 6) {
        RoundedRectangle(cornerRadius: 1.5)
          .fill(accent)
          .frame(width: 3)
        VStack(alignment: .leading, spacing: 1) {
          Text(title)
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(.primary)
            .lineLimit(1)
          if size.height >= 34 {
            Text(timeMinutes)
              .font(.system(size: 10).monospacedDigit())
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
        }
        Spacer(minLength: 2)
      }
      .padding(.horizontal, 6)
      .padding(.vertical, 4)
      .frame(width: size.width, height: size.height, alignment: .topLeading)
      .background(accent.opacity(0.14), in: .rect(cornerRadius: 6))
      .overlay(
        RoundedRectangle(cornerRadius: 6)
          .stroke(accent.opacity(0.4), lineWidth: 0.8)
      )
      .clipped()
    }
  }

  // MARK: - Compact calendar cells and chips

  struct CalendarEventChipPreview: View {
    let title: String
    let startText: String
    let showsTime: Bool
    let accent: Color
    let measured: CGSize

    var body: some View {
      let size = dragPreviewSize(measured, fallback: CGSize(width: 120, height: 28))
      HStack(spacing: 4) {
        RoundedRectangle(cornerRadius: 1.5).fill(accent).frame(width: 2)
        VStack(alignment: .leading, spacing: 1) {
          if showsTime {
            Text(startText)
              .font(.system(size: 9.5).monospacedDigit())
              .foregroundStyle(.secondary)
          }
          Text(title)
            .font(.system(size: 11, weight: .medium))
            .lineLimit(2)
        }
      }
      .padding(4)
      .frame(width: size.width, height: size.height, alignment: .leading)
      .background(accent.opacity(0.1), in: .rect(cornerRadius: 5))
      .clipped()
    }
  }

  /// Mirrors a task chip in the expanded week/month grid.
  struct CalendarTaskChipPreview: View {
    let name: String
    let measured: CGSize

    var body: some View {
      let size = dragPreviewSize(measured, fallback: CGSize(width: 140, height: 20))
      HStack(spacing: 4) {
        Image(systemName: "circle")
          .font(.system(size: 10.5))
          .foregroundStyle(.secondary)
        Text(name)
          .font(.system(size: 11))
          .foregroundStyle(.primary)
          .lineLimit(1)
          .truncationMode(.tail)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 4)
      .padding(.vertical, 3)
      .frame(width: size.width, height: size.height, alignment: .leading)
      .background(HaruColors.primaryTone(opacity: 0.035), in: .rect(cornerRadius: 5))
      .clipped()
    }
  }

  /// Mirrors an unscheduled task row in the calendar's unscheduled section.
  struct CalendarUnscheduledTaskPreview: View {
    let name: String
    let showsBlockButton: Bool
    let measured: CGSize

    var body: some View {
      let size = dragPreviewSize(measured, fallback: CGSize(width: 160, height: 26))
      HStack(spacing: 6) {
        Circle()
          .stroke(HaruColors.secondaryTone(opacity: 0.5), lineWidth: 1.2)
          .frame(width: 10, height: 10)
        Text(name)
          .font(.system(size: 12))
          .foregroundStyle(.primary)
          .lineLimit(1)
        Spacer(minLength: 4)
        if showsBlockButton {
          Image(systemName: "calendar.badge.plus")
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
        }
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 5)
      .frame(width: size.width, height: size.height, alignment: .leading)
      .background(HaruColors.primaryTone(opacity: 0.035), in: .rect(cornerRadius: 6))
      .clipped()
    }
  }

  struct CalendarEventLinePreview: View {
    let title: String
    let accent: Color
    let measured: CGSize

    var body: some View {
      let size = dragPreviewSize(measured, fallback: CGSize(width: 90, height: 16))
      Text(title)
        .font(.system(size: 10))
        .lineLimit(1)
        .padding(.horizontal, 3.5)
        .padding(.vertical, 1.5)
        .frame(width: size.width, height: size.height, alignment: .leading)
        .background(accent.opacity(0.13), in: .rect(cornerRadius: 3.5))
        .clipped()
    }
  }

  struct CalendarTaskLinePreview: View {
    let name: String
    let measured: CGSize

    var body: some View {
      let size = dragPreviewSize(measured, fallback: CGSize(width: 90, height: 14))
      Text(name)
        .font(.system(size: 10))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .frame(width: size.width, height: size.height, alignment: .leading)
        .clipped()
    }
  }

  // MARK: - Matrix

  /// Mirrors a matrix row for SwiftUI/UIKit surfaces where an AppKit snapshot
  /// is unavailable.
  struct MatrixTaskRowPreview: View {
    let name: String
    let summary: String
    let summaryOverdue: Bool
    let project: String?
    let compact: Bool
    let showsMenu: Bool
    let measured: CGSize

    var body: some View {
      let size = dragPreviewSize(measured, fallback: CGSize(width: 240, height: compact ? 26 : 40))
      HStack(alignment: .firstTextBaseline, spacing: compact ? 5 : 8) {
        Image(systemName: "circle")
          .font(.system(size: 16, weight: .regular))
          .foregroundStyle(HaruColors.secondaryTone(opacity: 0.65))
        VStack(alignment: .leading, spacing: 0) {
          Text(name)
            .font(compact ? .subheadline : .body)
            .foregroundStyle(.primary)
            .lineLimit(2)
          if !compact, !summary.isEmpty {
            Text(summary)
              .font(.callout)
              .foregroundStyle(summaryOverdue ? HaruColors.statusOverdue : Color.secondary)
              .lineLimit(1)
          }
          if let project, !project.isEmpty {
            Text(project)
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
        }
        Spacer(minLength: 4)
        if showsMenu {
          Image(systemName: "ellipsis")
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
        }
      }
      .padding(.vertical, 4)
      .frame(width: size.width, height: size.height, alignment: .leading)
      .clipped()
    }
  }
#endif

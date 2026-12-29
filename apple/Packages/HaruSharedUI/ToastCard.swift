import SwiftUI

/// Individual card inside Haru's collapsible toast stack.
/// Supports variable-height content, determinate/indeterminate progress morphing,
/// contextual action buttons, swipe-to-dismiss toward the window edge,
/// and non-intrusive keyboard focus tracking.
struct ToastCard: View {
  let toast: ToastModel
  let index: Int
  let isExpanded: Bool
  let reduceMotion: Bool
  let onAction: (FeedbackAction) -> Void
  let onDismiss: () -> Void
  let onFocusChanged: (Bool) -> Void
  let onDragStateChanged: (Bool) -> Void
  let onTapCollapsed: () -> Void

  @SwiftUI.State private var dragOffset: CGSize = .zero
  @SwiftUI.State private var isDragging = false
  @FocusState private var isFocused: Bool

  private var isBackgroundCollapsed: Bool {
    !isExpanded && index > 0
  }

  private var cardScale: CGFloat {
    if isExpanded || reduceMotion { return 1.0 }
    return ToastStyle.scale(for: index)
  }

  private var cardOpacity: Double {
    let base = isExpanded ? 1.0 : ToastStyle.collapsedCardOpacity(for: index)
    let dragProgress = min(1, abs(dragOffset.width) / 140)
    return base * (1.0 - dragProgress * 0.55)
  }

  private var innerContentOpacity: Double {
    isExpanded ? 1.0 : ToastStyle.collapsedContentOpacity(for: index)
  }

  var body: some View {
    cardSurface
      .opacity(cardOpacity)
      .scaleEffect(cardScale, anchor: .bottom)
      .offset(x: dragOffset.width, y: dragOffset.height)
      .allowsHitTesting(!isBackgroundCollapsed)
      .gesture(dismissGesture, including: isBackgroundCollapsed ? .none : .gesture)
      .focused($isFocused)
      .onChange(of: isFocused) { _, focused in
        onFocusChanged(focused)
      }
      .accessibilityElement(children: .contain)
      .accessibilityHidden(isBackgroundCollapsed)
  }

  private var cardSurface: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: toast.description == nil ? .center : .top, spacing: 10) {
        leadingIndicator
          .padding(.top, toast.description == nil ? 0 : 1)

        VStack(alignment: .leading, spacing: 2) {
          Text(toast.displayTitle)
            #if os(macOS)
              .font(.system(size: 13, weight: .medium))
            #else
              .font(.subheadline.weight(.medium))
            #endif
            .foregroundStyle(.primary)
            .lineLimit(isBackgroundCollapsed ? 1 : 2)
            .fixedSize(horizontal: false, vertical: true)

          if !isBackgroundCollapsed, let description = toast.description, !description.isEmpty {
            Text(description)
              #if os(macOS)
                .font(.system(size: 12))
              #else
                .font(.footnote)
              #endif
              .foregroundStyle(.secondary)
              .lineLimit(3)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        if !isBackgroundCollapsed {
          HStack(spacing: 6) {
            if toast.secondaryAction == nil, let action = toast.action {
              actionButton(action)
            }

            if toast.dismissible {
              Button {
                onDismiss()
              } label: {
                Image(systemName: "xmark")
                  .font(.system(size: 11, weight: .semibold))
                  .foregroundStyle(.secondary)
                  .frame(width: 22, height: 22)
                  .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              .haruTooltip(String(localized: "Dismiss"))
              .accessibilityLabel("Dismiss")
            }
          }
        }
      }

      if !isBackgroundCollapsed, let secondary = toast.secondaryAction {
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 6) { actions(with: secondary) }
          VStack(alignment: .leading, spacing: 6) { actions(with: secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
      }

      if !isBackgroundCollapsed, case .determinate(let fraction) = toast.progress {
        ProgressView(value: fraction)
          .progressViewStyle(.linear)
          .tint(ToastStyle.iconColor(for: toast.severity))
          .accessibilityValue("\(Int(fraction * 100)) percent")
      }
    }
    .opacity(innerContentOpacity)
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
    .clipped()
    .background(
      ToastStyle.cardBackground,
      in: RoundedRectangle(cornerRadius: ToastStyle.cornerRadius, style: .continuous)
    )
    .overlay(
      RoundedRectangle(cornerRadius: ToastStyle.cornerRadius, style: .continuous)
        .stroke(HaruSemantic.divider, lineWidth: 1)
    )
    .shadow(
      color: HaruColors.blackOverlay(opacity: index == 0 || isExpanded ? 0.10 : 0.05),
      radius: index == 0 || isExpanded ? 12 : 6,
      x: 0,
      y: index == 0 || isExpanded ? 4 : 2
    )
    .contentShape(RoundedRectangle(cornerRadius: ToastStyle.cornerRadius, style: .continuous))
    #if !os(macOS)
      .onTapGesture {
        if !isExpanded {
          onTapCollapsed()
        }
      }
    #endif
  }

  @ViewBuilder
  private func actions(with secondary: FeedbackAction) -> some View {
    if let action = toast.action { actionButton(action) }
    actionButton(secondary)
  }

  private func actionButton(_ action: FeedbackAction) -> some View {
    HaruButton(verbatim: action.title) { onAction(action) }
      .buttonStyle(.bordered)
      .controlSize(.small)
      .fixedSize()
  }

  @ViewBuilder
  private var leadingIndicator: some View {
    if toast.progress != nil {
      ProgressView()
        .controlSize(.small)
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    } else {
      Image(systemName: toast.symbol)
        .font(.system(size: 16, weight: .medium))
        .foregroundStyle(ToastStyle.iconColor(for: toast.severity))
        .frame(width: 18, height: 18)
        .accessibilityHidden(true)
    }
  }

  private var dismissGesture: some Gesture {
    DragGesture(minimumDistance: 10, coordinateSpace: .local)
      .onChanged { value in
        guard toast.dismissible else { return }
        if !isDragging {
          isDragging = true
          onDragStateChanged(true)
        }
        let dx = value.translation.width
        #if os(macOS)
          // Swipe toward the right window edge; light resistance if pulled left.
          let adjustedX = dx >= 0 ? dx : dx * 0.22
          dragOffset = CGSize(width: adjustedX, height: 0)
        #else
          let dy = value.translation.height
          if abs(dx) >= abs(dy) {
            dragOffset = CGSize(width: dx, height: 0)
          } else {
            let adjustedY = dy >= 0 ? dy : dy * 0.20
            dragOffset = CGSize(width: 0, height: adjustedY)
          }
        #endif
      }
      .onEnded { value in
        defer {
          isDragging = false
          onDragStateChanged(false)
        }
        guard toast.dismissible else {
          dragOffset = .zero
          return
        }

        let shouldDismiss: Bool
        #if os(macOS)
          shouldDismiss =
            value.translation.width > 72 || value.predictedEndTranslation.width > 120
        #else
          let horizontalDismiss =
            abs(value.translation.width) > 76 || abs(value.predictedEndTranslation.width) > 130
          let verticalDismiss =
            value.translation.height > 44 || value.predictedEndTranslation.height > 88
          shouldDismiss = horizontalDismiss || verticalDismiss
        #endif

        if shouldDismiss {
          withAnimation(ToastStyle.exitAnimation(reduceMotion: reduceMotion)) {
            #if os(macOS)
              dragOffset = CGSize(width: 180, height: 0)
            #else
              if abs(value.translation.width) >= abs(value.translation.height) {
                dragOffset = CGSize(width: value.translation.width >= 0 ? 220 : -220, height: 0)
              } else {
                dragOffset = CGSize(width: 0, height: 90)
              }
            #endif
          }
          onDismiss()
        } else {
          withAnimation(ToastStyle.expandAnimation(reduceMotion: reduceMotion)) {
            dragOffset = .zero
          }
        }
      }
  }
}

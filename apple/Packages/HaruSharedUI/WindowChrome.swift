import SwiftUI

// MARK: - Lightweight Edge-Anchored Chrome Controls

/// Minimal chrome button for window-edge controls: no enclosing background or border at rest,
/// revealing a quiet hover/active surface so the content area stays uninterrupted.
struct ChromeIconButton: View {
  let systemImage: String
  let label: String
  var helpText: String? = nil
  var shortcut: HaruKeyboardShortcut? = nil
  var command: HaruCommandID? = nil
  var tooltipPlacement: TooltipPlacement = .bottom
  var tooltipGroup: String? = "window-chrome"
  var active: Bool = false
  var tint: Color = .accentColor
  var disabled: Bool = false
  var fontSize: CGFloat = 13
  var weight: Font.Weight = .regular
  let action: () -> Void

  @SwiftUI.State private var hovering = false

  private var tooltipContent: HaruTooltipContent {
    if let command {
      return .command(
        command,
        titleOverride: label,
        preferredPlacement: tooltipPlacement
      )
    }
    return HaruTooltipContent(
      title: helpText ?? label,
      shortcut: shortcut,
      preferredPlacement: tooltipPlacement
    )
  }

  var body: some View {
    Button(action: action) {
      Image(systemName: systemImage)
        .font(.system(size: fontSize, weight: weight))
        .foregroundStyle(foregroundColor)
        .frame(width: 28, height: 28)
        .background(backgroundColor, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
    .buttonStyle(.plain)
    .disabled(disabled)
    .accessibilityLabel(label)
    .haruTooltip(tooltipContent, group: tooltipGroup)
    #if os(macOS)
      .onHover { hovering = $0 }
    #endif
  }

  private var foregroundColor: Color {
    if disabled { return HaruColors.secondaryTone(opacity: 0.35) }
    if active { return tint }
    return hovering ? .primary : .secondary
  }

  private var backgroundColor: Color {
    if disabled { return .clear }
    if active { return tint.opacity(0.12) }
    return hovering ? HaruColors.primaryTone(opacity: 0.06) : .clear
  }
}

// MARK: - 1. WindowChrome (Persistent Edge-Anchored Navigation & Sidebar Toggles)

/// Window-edge navigation and sidebar controls with no enclosing bar, background, or divider.
/// Leading controls stay anchored to the leading window edge (inside the left sidebar header
/// when open, or clearing traffic lights when collapsed); the trailing sidebar toggle stays
/// anchored to the trailing edge whenever the right sidebar is collapsed.
enum WindowChrome {
  static let barHeight: CGFloat = HaruMetrics.windowHeader
  static let trafficLightClearance: CGFloat = 76
  static let edgePadding: CGFloat = 14

  struct LeadingGroup: View {
    let sidebarVisible: Bool
    let onToggleSidebar: () -> Void
    var canGoBack: Bool = false
    var canGoForward: Bool = false
    var onBack: (() -> Void)? = nil
    var onForward: (() -> Void)? = nil
    var searchActive: Bool = false
    var searchLabel: String = "Search"
    var tint: Color = .accentColor
    var onSearch: (() -> Void)? = nil

    var body: some View {
      HStack(spacing: 2) {
        ChromeIconButton(
          systemImage: "sidebar.left",
          label: sidebarVisible ? "Hide sidebar" : "Show sidebar",
          command: .toggleSidebar,
          action: onToggleSidebar
        )
        .keyboardShortcut("s", modifiers: [.command, .control])

        if let onBack, let onForward {
          HStack(spacing: 0) {
            ChromeIconButton(
              systemImage: "chevron.left",
              label: "Back",
              command: .navigateBack,
              disabled: !canGoBack,
              fontSize: 11.5,
              weight: .semibold,
              action: onBack
            )
            ChromeIconButton(
              systemImage: "chevron.right",
              label: "Forward",
              command: .navigateForward,
              disabled: !canGoForward,
              fontSize: 11.5,
              weight: .semibold,
              action: onForward
            )
          }
        }

        if let onSearch {
          ChromeIconButton(
            systemImage: "magnifyingglass",
            label: searchLabel,
            command: .search,
            active: searchActive,
            tint: tint,
            fontSize: 12.5,
            action: onSearch
          )
        }
      }
    }
  }

  struct TrailingGroup: View {
    let rightSidebarVisible: Bool
    let onToggleRightSidebar: () -> Void

    var body: some View {
      ChromeIconButton(
        systemImage: "sidebar.right",
        label: rightSidebarVisible ? "Hide details" : "Show details",
        command: .toggleInspector,
        action: onToggleRightSidebar
      )
      .keyboardShortcut("i", modifiers: [.command, .control])
    }
  }

  /// Minimal top-edge strip for the main content pane that anchors collapsed leading/trailing
  /// window controls without introducing a toolbar background or horizontal divider.
  struct EdgeRow<Leading: View, Center: View, Trailing: View>: View {
    let leadingCollapsed: Bool
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let center: () -> Center
    @ViewBuilder let trailing: () -> Trailing

    init(
      leadingCollapsed: Bool,
      @ViewBuilder leading: @escaping () -> Leading = { EmptyView() },
      @ViewBuilder center: @escaping () -> Center = { EmptyView() },
      @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }
    ) {
      self.leadingCollapsed = leadingCollapsed
      self.leading = leading
      self.center = center
      self.trailing = trailing
    }

    var body: some View {
      HStack(spacing: 8) {
        leading()
        center()
        Spacer(minLength: 8)
        trailing()
      }
      .padding(.leading, leadingCollapsed ? WindowChrome.trafficLightClearance : 16)
      .padding(.trailing, WindowChrome.edgePadding)
      .frame(height: WindowChrome.barHeight)
    }
  }
}

// MARK: - 2. ContentHeader (Contextual Document / View Header)

/// Lightweight contextual header embedded directly in document or view content.
/// Carries no separate background or horizontal divider.
struct ContentHeader<Leading: View, Trailing: View>: View {
  @ViewBuilder let leading: () -> Leading
  @ViewBuilder let trailing: () -> Trailing

  var body: some View {
    HStack(alignment: .center, spacing: 8) {
      leading()
      Spacer(minLength: 8)
      trailing()
    }
  }
}

// MARK: - 3. ContextHeader (Right-Sidebar Context Switcher)

/// Unified header for the right context sidebar across Tasks, Notes, and Journal.
struct ContextHeader<Tab: Hashable>: View {
  let items: [HaruSegmentedTabs<Tab>.Item]
  @Binding var selection: Tab
  let tint: Color
  let onClose: () -> Void

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        HaruSegmentedTabs(
          items: items,
          selection: $selection,
          tint: tint,
          expand: false
        )
        Spacer(minLength: 0)
        ChromeIconButton(
          systemImage: "sidebar.right",
          label: "Hide details",
          command: .toggleInspector,
          action: onClose
        )
      }
      .padding(.horizontal, 12)
      .frame(height: WindowChrome.barHeight)


    }
  }
}

// MARK: - 4. Shared Floating-Control Design System

/// Shared surface styling for all active-state floating bars (`FloatingActivityBar`,
/// `FloatingSelectionBar`, `FloatingEditorToolbar`): restrained translucency, subtle border,
/// and minimal shadow without exaggerated glass effects.
struct FloatingControlSurface: ViewModifier {
  var cornerRadius: CGFloat = 14
  var liveMaterial = true

  func body(content: Content) -> some View {
    content
      .background {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if liveMaterial {
          shape.fill(.regularMaterial)
        } else {
          // Scrolling content behind the selection bar should not require
          // a fresh backdrop blur and a shadow of every button each frame.
          shape.fill(HaruColors.surfacePopover)
            .shadow(color: HaruColors.blackOverlay(opacity: 0.08), radius: 10, x: 0, y: 4)
        }
      }
      .overlay(
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
          .stroke(HaruColors.primaryTone(opacity: 0.10), lineWidth: 0.75)
      )
      .shadow(color: liveMaterial ? HaruColors.blackOverlay(opacity: 0.08) : .clear, radius: 10, x: 0, y: 4)
  }
}

extension View {
  func floatingControlSurface(cornerRadius: CGFloat = 14) -> some View {
    modifier(FloatingControlSurface(cornerRadius: cornerRadius))
  }
}

// MARK: - 5. FloatingActivityBar (Active Focus Sessions & Ongoing Operations)

/// Floating bar representing an active ongoing state (such as a running focus session).
struct FloatingActivityBar<Trailing: View>: View {
  let title: String
  let tint: Color
  let tooltip: HaruTooltipContent
  let onTap: () -> Void
  @ViewBuilder let timerContent: () -> Trailing

  @SwiftUI.State private var hovering = false

  var body: some View {
    Button(action: onTap) {
      HStack(spacing: 10) {
        Circle()
          .fill(tint)
          .frame(width: 7, height: 7)

        Text(title)
          .font(.callout.weight(.medium))
          .foregroundStyle(.primary)
          .lineLimit(1)
          .truncationMode(.tail)
          .frame(maxWidth: 200, alignment: .leading)

        Divider()
          .frame(height: 14)
          .opacity(0.45)

        timerContent()
          .font(.callout.weight(.semibold).monospacedDigit())
          .foregroundStyle(tint)
      }
      .padding(.horizontal, 14)
      .frame(height: FloatingDockMetrics.activityHeight)
      .floatingControlSurface(cornerRadius: 14)
      .opacity(hovering ? 0.94 : 1)
      .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
    .buttonStyle(.plain)
    .haruTooltip(tooltip)
    .accessibilityLabel("\(title) active")
    #if os(macOS)
      .onHover { hovering = $0 }
    #endif
    .transition(.move(edge: .bottom).combined(with: .opacity))
  }
}

// MARK: - 6. FloatingPaneDock

private enum FloatingDockMetrics {
  static let activityHeight: CGFloat = 42
  static let selectionOffset = activityHeight + 8
}

/// Each bar has a fixed bottom anchor, even when the other bar is hidden.
struct FloatingPaneDock<SelectionContent: View, ActivityContent: View>: View {
  let selectionActive: Bool
  let activityActive: Bool
  @ViewBuilder let selectionBar: () -> SelectionContent
  @ViewBuilder let activityBar: () -> ActivityContent

  var body: some View {
    if selectionActive || activityActive {
      ZStack(alignment: .bottom) {
        if selectionActive {
          selectionBar()
            .padding(.bottom, FloatingDockMetrics.selectionOffset)
        }
        if activityActive {
          activityBar()
        }
      }
      #if os(macOS)
        .padding(.bottom, 18)
      #else
        .padding(.horizontal, 14)
        .padding(.bottom, 12)
      #endif
      .animation(.snappy(duration: 0.22), value: selectionActive)
      .animation(.snappy(duration: 0.22), value: activityActive)
    }
  }
}

struct FloatingPaneInset: ViewModifier {
  let activityActive: Bool
  let selectionActive: Bool

  private var active: Bool { activityActive || selectionActive }

  func body(content: Content) -> some View {
    #if os(macOS)
      content.safeAreaInset(edge: .bottom, spacing: 0) {
        let extra = selectionActive ? FloatingDockMetrics.selectionOffset : 0
        Color.clear.frame(height: active ? 72 + extra : 0)
      }
    #else
      content.safeAreaInset(edge: .bottom, spacing: 0) {
        Color.clear.frame(height: active ? 116 : 0)
      }
    #endif
  }
}

extension View {
  func floatingPaneInset(_ activityActive: Bool, selectionActive: Bool = false) -> some View {
    modifier(FloatingPaneInset(activityActive: activityActive, selectionActive: selectionActive))
  }
}

// MARK: - 7. ToastPresenter (Transient Feedback & Undo)

/// Shared suite boundary for transient feedback and undo notifications.
typealias ToastPresenter = ToastStackHost


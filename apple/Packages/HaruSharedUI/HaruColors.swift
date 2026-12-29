import SwiftUI

#if os(macOS)
  import AppKit
  #if TASKS
    func boardColor(_ color: Color) -> NSColor { NSColor(color) }
  #endif
#else
  import UIKit
#endif

/// Semantic color tokens for Haru's unified input and control system.
/// All surfaces and borders adapt automatically to light/dark appearances
/// without hardcoding mode checks inside individual controls.
enum HaruColors {
  /// Neutral ink and paper used by exported sketches and renderer masks.
  static var canvasInk: Color { .black }
  static var canvasPaper: Color { .white }

  /// Adaptive neutral fills and strokes based on the platform's primary text color.
  static func primaryTone(opacity: Double) -> Color { Color.primary.opacity(opacity) }

  /// Adaptive supporting text and neutral accents.
  static func secondaryTone(opacity: Double) -> Color { Color.secondary.opacity(opacity) }

  /// Black overlay or shadow tint at a component-selected opacity.
  static func blackOverlay(opacity: Double) -> Color { Color.black.opacity(opacity) }

  // MARK: - Dynamic Color Helper

  #if os(macOS)
    private static func dynamic(light: NSColor, dark: NSColor) -> Color {
      Color(
        nsColor: NSColor(name: nil) { appearance in
          appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
      )
    }

    private static func dynamic(
      light: (CGFloat, CGFloat, CGFloat, CGFloat),
      dark: (CGFloat, CGFloat, CGFloat, CGFloat)
    ) -> Color {
      dynamic(
        light: NSColor(srgbRed: light.0, green: light.1, blue: light.2, alpha: light.3),
        dark: NSColor(srgbRed: dark.0, green: dark.1, blue: dark.2, alpha: dark.3)
      )
    }
  #else
    private static func dynamic(light: UIColor, dark: UIColor) -> Color {
      Color(
        uiColor: UIColor { traits in
          traits.userInterfaceStyle == .dark ? dark : light
        }
      )
    }

    private static func dynamic(
      light: (CGFloat, CGFloat, CGFloat, CGFloat),
      dark: (CGFloat, CGFloat, CGFloat, CGFloat)
    ) -> Color {
      dynamic(
        light: UIColor(red: light.0, green: light.1, blue: light.2, alpha: light.3),
        dark: UIColor(red: dark.0, green: dark.1, blue: dark.2, alpha: dark.3)
      )
    }
  #endif

  // MARK: - Text

  /// Entered values and primary content.
  static var textPrimary: Color { Color.primary }

  /// Labels and supporting information.
  static var textSecondary: Color { Color.secondary }

  /// Placeholders and inactive metadata.
  static var textTertiary: Color {
    #if os(macOS)
      Color(nsColor: .tertiaryLabelColor)
    #else
      Color(uiColor: .tertiaryLabel)
    #endif
  }

  // MARK: - Surfaces

  /// Primary document/content background (matches Paper).
  static var surfaceBase: Color {
    #if os(macOS)
      dynamic(
        light: NSColor(red: 0.988, green: 0.988, blue: 0.980, alpha: 1),
        dark: .textBackgroundColor
      )
    #else
      Color(uiColor: .systemBackground)
    #endif
  }

  /// Sidebar and secondary container background.
  static var surfaceSidebar: Color {
    #if os(macOS)
      dynamic(
        light: NSColor(red: 0.945, green: 0.949, blue: 0.933, alpha: 1),
        dark: .windowBackgroundColor
      )
    #else
      Color(uiColor: .secondarySystemBackground)
    #endif
  }

  /// Subtle filled input background (search, quick capture, popovers, compact editors).
  static var surfaceInput: Color {
    dynamic(
      light: (0.12, 0.12, 0.12, 0.048),
      dark: (1.0, 1.0, 1.0, 0.068)
    )
  }

  /// Pointer hover highlight on inline controls, triggers, and option rows.
  static var surfaceHover: Color {
    dynamic(
      light: (0.12, 0.12, 0.12, 0.065),
      dark: (1.0, 1.0, 1.0, 0.085)
    )
  }

  /// Active press surface.
  static var surfacePressed: Color {
    dynamic(
      light: (0.12, 0.12, 0.12, 0.11),
      dark: (1.0, 1.0, 1.0, 0.13)
    )
  }

  /// Neutral selected option, segment, or highlighted row surface.
  static var surfaceSelected: Color {
    dynamic(
      light: (0.12, 0.12, 0.12, 0.095),
      dark: (1.0, 1.0, 1.0, 0.12)
    )
  }

  /// Transient selection surface (popovers, dropdown menus, contextual editors).
  static var surfacePopover: Color {
    #if os(macOS)
      dynamic(
        light: NSColor(red: 0.996, green: 0.996, blue: 0.992, alpha: 0.985),
        dark: NSColor(red: 0.155, green: 0.158, blue: 0.165, alpha: 0.985)
      )
    #else
      Color(uiColor: .secondarySystemBackground)
    #endif
  }

  // MARK: - Borders & Focus

  /// Form outlines and subtle separators.
  static var borderSubtle: Color {
    #if os(macOS)
      dynamic(
        light: NSColor(white: 0.86, alpha: 1),
        dark: NSColor(white: 1.0, alpha: 0.12)
      )
    #else
      Color(uiColor: .separator)
    #endif
  }

  /// Higher-contrast border for hovered form fields and Increased Contrast mode.
  static var borderStrong: Color {
    dynamic(
      light: (0.15, 0.15, 0.15, 0.24),
      dark: (1.0, 1.0, 1.0, 0.26)
    )
  }

  /// Keyboard focus ring for a given accent.
  static func focusRing(accent: Color = Self.accent) -> Color {
    accent.opacity(0.62)
  }

  /// Default keyboard focus ring.
  static var focusRing: Color {
    focusRing(accent: accent)
  }

  // MARK: - Accent & Semantic Status

  /// Shared interactive accent for selection, controls, and navigation.
  static var accent: Color {
    dynamic(light: (0.25, 0.26, 0.25, 1), dark: (0.72, 0.73, 0.72, 1))
  }

  /// Neutral fill for primary actions with white labels.
  static var primaryAction: Color {
    dynamic(light: (0.25, 0.26, 0.25, 1), dark: (0.40, 0.41, 0.40, 1))
  }

  /// Domain accents and stamp fills remain defined here so each app shares the same palette source.
  static func domainStamp(for kind: Kind) -> Color {
    switch kind {
    case .tasks: primaryAction
    case .notes: Color(red: 0.18, green: 0.36, blue: 0.78)
    case .journal: Color(red: 0.73, green: 0.25, blue: 0.30)
    }
  }

  static func domainAccent(for kind: Kind) -> Color {
    switch kind {
    case .tasks: accent
    case .notes:
      dynamic(
        light: (0.18, 0.36, 0.78, 1),
        dark: (0.65, 0.77, 0.95, 1)
      )
    case .journal:
      dynamic(
        light: (0.73, 0.25, 0.30, 1),
        dark: (1, 0.64, 0.52, 1)
      )
    }
  }

  #if os(macOS)
    static func domainEditorColor(for kind: Kind) -> NSColor {
      let day = NSColor(domainStamp(for: kind))
      let night: NSColor
      switch kind {
      case .tasks: night = NSColor(primaryAction)
      case .notes: night = NSColor(srgbRed: 0.65, green: 0.77, blue: 0.95, alpha: 1)
      case .journal: night = NSColor(srgbRed: 1, green: 0.64, blue: 0.52, alpha: 1)
      }
      return NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? night : day
      }
    }
  #else
    static func domainEditorColor(for kind: Kind) -> UIColor {
      let day = UIColor(domainStamp(for: kind))
      let night: UIColor
      switch kind {
      case .tasks: night = UIColor(primaryAction)
      case .notes: night = UIColor(red: 0.65, green: 0.77, blue: 0.95, alpha: 1)
      case .journal: night = UIColor(red: 1, green: 0.64, blue: 0.52, alpha: 1)
      }
      return UIColor { $0.userInterfaceStyle == .dark ? night : day }
    }
  #endif

  /// Foreground for primary action buttons.
  static var onPrimaryAction: Color { .white }

  /// Text and glyphs rendered over dark overlay surfaces.
  static var onDarkSurface: Color { .white }

  /// Secondary glyphs rendered over dark overlay surfaces.
  static var onDarkSurfaceSecondary: Color { Color.white.opacity(0.88) }

  /// Tertiary text and strokes rendered over dark media surfaces.
  static var onDarkSurfaceMuted: Color { Color.white.opacity(0.62) }
  static var onDarkSurfaceSubtleText: Color { Color.white.opacity(0.60) }
  static var onDarkSurfaceStrongText: Color { Color.white.opacity(0.85) }
  static var onDarkSurfaceFullText: Color { Color.white.opacity(0.90) }
  static var onDarkSurfaceIcon: Color { Color.white.opacity(0.92) }
  static var onDarkSurfaceBorder: Color { Color.white.opacity(0.14) }

  /// Translucent controls rendered over dark media surfaces.
  static var darkSurfaceControl: Color { Color.white.opacity(0.10) }

  /// Crop guides and borders rendered over media.
  static var mediaGuide: Color { Color.white.opacity(0.32) }

  /// Dimmed backing used by image preview and crop overlays.
  static var mediaBackdrop: Color { Color.black.opacity(0.94) }
  static var mediaCropBackdrop: Color { Color.black.opacity(0.55) }
  static var mediaToastSurface: Color { Color.black.opacity(0.82) }

  /// Elevated surface used by the shared tooltip bubble.
  static var tooltipSurface: Color {
    #if os(macOS)
      dynamic(
        light: NSColor(srgbRed: 0.996, green: 0.996, blue: 0.992, alpha: 0.985),
        dark: NSColor(srgbRed: 0.195, green: 0.200, blue: 0.212, alpha: 0.985)
      )
    #else
      Color(uiColor: .secondarySystemBackground)
    #endif
  }

  /// Soft shadow behind floating tooltip surfaces.
  static func tooltipShadow(colorScheme: ColorScheme) -> Color {
    Color.black.opacity(colorScheme == .dark ? 0.18 : 0.11)
  }

  /// Ink-safe accent background for white foreground text (e.g., primary buttons).
  static func primaryFill(for kind: Kind) -> Color { kind.stamp }

  /// Destructive operations.
  static var destructive: Color {
    dynamic(
      light: (0.78, 0.18, 0.20, 1.0),
      dark: (1.0, 0.41, 0.38, 1.0)
    )
  }

  /// Invalid input feedback.
  static var validationError: Color { destructive }

  /// Non-blocking warnings.
  static var validationWarning: Color {
    dynamic(
      light: (0.76, 0.45, 0.05, 1.0),
      dark: (1.0, 0.68, 0.25, 1.0)
    )
  }

  /// Status colors kept distinct from the interactive accent.
  static var statusActive: Color { .blue }
  static var statusWaiting: Color { .orange }
  static var statusDone: Color { accent }
  static var statusOverdue: Color { .red }
  static var statusNeutral: Color { .secondary }
  static var priorityHigh: Color { statusOverdue }
  static var priorityMedium: Color { statusWaiting }
  static var priorityLow: Color { statusActive }
  static var recording: Color { statusOverdue }

  /// Named data colors for labels, lists, stages, and note ink.
  static func namedColor(_ name: String) -> Color? {
    switch name.lowercased() {
    case "gray": .secondary
    case "red": .red
    case "orange": .orange
    case "yellow": .yellow
    case "green": .green
    case "mint": .mint
    case "teal": .teal
    case "blue": .blue
    case "indigo": .indigo
    case "purple": .purple
    case "pink": .pink
    default: nil
    }
  }

  /// Shared divider line color.
  static var divider: Color {
    #if os(macOS)
      dynamic(
        light: NSColor(white: 0.86, alpha: 1),
        dark: .separatorColor
      )
    #else
      Color(uiColor: .separator)
    #endif
  }

  static var surfaceKeycap: Color {
    #if os(macOS)
      dynamic(
        light: (0.11, 0.11, 0.11, 0.06),
        dark: (1, 1, 1, 0.085)
      )
    #else
      Color(uiColor: .tertiarySystemFill)
    #endif
  }

  static var toastCard: Color {
    dynamic(
      light: (0.996, 0.996, 0.992, 0.985),
      dark: (0.155, 0.158, 0.165, 0.985)
    )
  }

  static var toastNotice: Color {
    dynamic(
      light: (0.965, 0.968, 0.958, 1),
      dark: (0.145, 0.148, 0.155, 1)
    )
  }

  static var toastPill: Color {
    dynamic(
      light: (0.965, 0.968, 0.958, 0.96),
      dark: (0.175, 0.178, 0.188, 0.96)
    )
  }

  static var graphSurface: Color {
    dynamic(light: (1, 1, 1, 1), dark: (0.165, 0.165, 0.165, 1))
  }
}

// MARK: - Environment Accent & Domain Propagation

private struct HaruAccentKey: EnvironmentKey {
  static let defaultValue: Color = HaruColors.accent
}

private struct HaruPrimaryFillKey: EnvironmentKey {
  static let defaultValue: Color = HaruColors.primaryAction
}

extension EnvironmentValues {
  /// Semantic interactive accent for the current Haru app (Tasks, Notes, or Journal).
  var haruAccent: Color {
    get { self[HaruAccentKey.self] }
    set { self[HaruAccentKey.self] = newValue }
  }

  /// High-contrast fill behind white text on primary action buttons.
  var haruPrimaryFill: Color {
    get { self[HaruPrimaryFillKey.self] }
    set { self[HaruPrimaryFillKey.self] = newValue }
  }
}

extension View {
  #if os(macOS)
    func haruKeyboardFocus() -> some View {
      #if NOTES
        haruKeyboardFocus(accent: Kind.notes.tint)
      #elseif JOURNAL
        haruKeyboardFocus(accent: Kind.journal.tint)
      #else
        haruKeyboardFocus(accent: Kind.tasks.tint)
      #endif
    }
  #endif

  /// Configures the semantic accent tokens for a Haru app subtree.
  func haruDomainTheme(_ kind: Kind) -> some View {
    environment(\.haruAccent, kind.tint)
      .environment(\.haruPrimaryFill, kind.stamp)
  }
}

struct HaruDivider: View {
  var body: some View {
    HaruSemantic.divider.frame(height: HaruMetrics.borderWidth).accessibilityHidden(true)
  }
}

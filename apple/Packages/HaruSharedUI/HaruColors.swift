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

  static func dynamicHex(light: UInt32, dark: UInt32, alpha: CGFloat = 1) -> Color {
    func components(_ hex: UInt32) -> (CGFloat, CGFloat, CGFloat, CGFloat) {
      (
        CGFloat((hex >> 16) & 0xFF) / 255.0,
        CGFloat((hex >> 8) & 0xFF) / 255.0,
        CGFloat(hex & 0xFF) / 255.0,
        alpha
      )
    }
    return dynamic(light: components(light), dark: components(dark))
  }

  // MARK: - Text

  /// Entered values and primary content.
  static var textPrimary: Color {
    #if os(macOS)
      dynamic(
        light: NSColor(srgbRed: 0x16 / 255.0, green: 0x17 / 255.0, blue: 0x19 / 255.0, alpha: 1),
        dark: .labelColor
      )
    #else
      dynamic(
        light: UIColor(red: 0x16 / 255.0, green: 0x17 / 255.0, blue: 0x19 / 255.0, alpha: 1),
        dark: .label
      )
    #endif
  }

  /// Labels and supporting information.
  static var textSecondary: Color {
    #if os(macOS)
      dynamic(
        light: NSColor(srgbRed: 0x65 / 255.0, green: 0x6A / 255.0, blue: 0x71 / 255.0, alpha: 1),
        dark: .secondaryLabelColor
      )
    #else
      dynamic(
        light: UIColor(red: 0x65 / 255.0, green: 0x6A / 255.0, blue: 0x71 / 255.0, alpha: 1),
        dark: .secondaryLabel
      )
    #endif
  }

  /// Placeholders and inactive metadata.
  static var textTertiary: Color {
    #if os(macOS)
      dynamic(
        light: NSColor(srgbRed: 0x73 / 255.0, green: 0x77 / 255.0, blue: 0x7D / 255.0, alpha: 1),
        dark: NSColor(white: 1.0, alpha: 0.48)
      )
    #else
      dynamic(
        light: UIColor(red: 0x73 / 255.0, green: 0x77 / 255.0, blue: 0x7D / 255.0, alpha: 1),
        dark: UIColor(white: 1.0, alpha: 0.48)
      )
    #endif
  }

  /// Low-weight decorative controls (disclosure chevrons, subtle chrome glyphs, resting handles).
  static var decorativeControl: Color {
    #if os(macOS)
      dynamic(
        light: NSColor(srgbRed: 0x8B / 255.0, green: 0x90 / 255.0, blue: 0x98 / 255.0, alpha: 1),
        dark: NSColor(white: 1.0, alpha: 0.46)
      )
    #else
      dynamic(
        light: UIColor(red: 0x8B / 255.0, green: 0x90 / 255.0, blue: 0x98 / 255.0, alpha: 1),
        dark: UIColor(white: 1.0, alpha: 0.46)
      )
    #endif
  }

  // MARK: - Surfaces

  /// Primary document/content background (matches Paper).
  static var surfaceBase: Color {
    #if os(macOS)
      dynamic(
        light: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1),
        dark: NSColor(srgbRed: 0x1E / 255.0, green: 0x1F / 255.0, blue: 0x22 / 255.0, alpha: 1)
      )
    #else
      Color(uiColor: .systemBackground)
    #endif
  }

  /// Sidebar and secondary container background.
  static var surfaceSidebar: Color {
    #if os(macOS)
      dynamic(
        light: NSColor(srgbRed: 0xF9 / 255.0, green: 0xF9 / 255.0, blue: 0xF9 / 255.0, alpha: 1),
        dark: NSColor(srgbRed: 0x25 / 255.0, green: 0x26 / 255.0, blue: 0x29 / 255.0, alpha: 1)
      )
    #else
      Color(uiColor: .secondarySystemBackground)
    #endif
  }

  /// Gentle secondary surface (calendar strips, recessed panels, tinted sections).
  static var surfaceSecondary: Color {
    #if os(macOS)
      dynamic(
        light: NSColor(srgbRed: 0xF5 / 255.0, green: 0xF7 / 255.0, blue: 0xF9 / 255.0, alpha: 1),
        dark: NSColor(srgbRed: 0x25 / 255.0, green: 0x26 / 255.0, blue: 0x29 / 255.0, alpha: 1)
      )
    #else
      Color(uiColor: .secondarySystemBackground)
    #endif
  }

  /// Elevated solid surface for movable objects such as board cards.
  static var surfaceCard: Color {
    #if os(macOS)
      dynamic(
        light: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1),
        dark: NSColor(srgbRed: 0x2A / 255.0, green: 0x2C / 255.0, blue: 0x30 / 255.0, alpha: 1)
      )
    #else
      Color(uiColor: .secondarySystemGroupedBackground)
    #endif
  }

  /// Raised selection on a lightly tinted segmented track.
  static var segmentSelection: Color { dynamicHex(light: 0xFFFFFF, dark: 0x505155) }

  /// Subtle filled input background (search, quick capture, popovers, compact editors).
  static var surfaceInput: Color {
    dynamic(
      light: (0xF5 / 255.0, 0xF7 / 255.0, 0xF9 / 255.0, 1.0),
      dark: (1.0, 1.0, 1.0, 0.068)
    )
  }

  /// Pointer hover highlight on inline controls, triggers, and option rows.
  static var surfaceHover: Color {
    dynamic(
      light: (0xF1 / 255.0, 0xF2 / 255.0, 0xF4 / 255.0, 1.0),
      dark: (0x30 / 255.0, 0x32 / 255.0, 0x37 / 255.0, 0.85)
    )
  }

  /// Active press surface.
  static var surfacePressed: Color {
    dynamic(
      light: (0xE7 / 255.0, 0xE9 / 255.0, 0xED / 255.0, 1.0),
      dark: (1.0, 1.0, 1.0, 0.13)
    )
  }

  /// Neutral selected option, segment, or highlighted row surface.
  static var surfaceSelected: Color {
    dynamic(
      light: (0xE1 / 255.0, 0xE3 / 255.0, 0xE7 / 255.0, 1.0),
      dark: (1.0, 1.0, 1.0, 0.12)
    )
  }

  /// Transient selection surface (popovers, dropdown menus, contextual editors).
  static var surfacePopover: Color {
    #if os(macOS)
      dynamic(
        light: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.99),
        dark: NSColor(srgbRed: 0.155, green: 0.158, blue: 0.165, alpha: 0.985)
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
        light: NSColor(srgbRed: 0xF0 / 255.0, green: 0xF0 / 255.0, blue: 0xF2 / 255.0, alpha: 1),
        dark: NSColor(white: 1.0, alpha: 0.12)
      )
    #else
      Color(uiColor: .separator)
    #endif
  }

  /// Higher-contrast border for hovered form fields and Increased Contrast mode.
  static var borderStrong: Color {
    dynamic(
      light: (0xD8 / 255.0, 0xDB / 255.0, 0xE0 / 255.0, 1.0),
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
  static let accent = dynamicHex(light: 0x5193ED, dark: 0xB8BAB8)

  /// Ink-safe fill for primary actions with white labels (stronger contrast variant of accent in light mode).
  static var primaryAction: Color {
    dynamicHex(light: 0x306EC4, dark: 0x666966)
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
        light: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.99),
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

  // MARK: - Stationery Data Palette

  /// Cohesive warm, solid stationery data colors (adaptive across light and dark appearances).
  static var dataCornflower: Color {
    dynamic(
      light: (0.23, 0.43, 0.78, 1.0),
      dark: (0x83 / 255.0, 0xA9 / 255.0, 0xE9 / 255.0, 1.0)
    )
  }

  static var dataLavender: Color {
    dynamic(
      light: (0.45, 0.34, 0.72, 1.0),
      dark: (0xB9 / 255.0, 0xA0 / 255.0, 0xE8 / 255.0, 1.0)
    )
  }

  static var dataSage: Color {
    dynamic(
      light: (0.24, 0.54, 0.35, 1.0),
      dark: (0x8A / 255.0, 0xC4 / 255.0, 0x9B / 255.0, 1.0)
    )
  }

  static var dataCoral: Color {
    dynamic(
      light: (0.79, 0.28, 0.27, 1.0),
      dark: (0xF1 / 255.0, 0x7F / 255.0, 0x7D / 255.0, 1.0)
    )
  }

  static var dataButter: Color {
    dynamic(
      light: (0.72, 0.52, 0.10, 1.0),
      dark: (0xEA / 255.0, 0xC5 / 255.0, 0x6F / 255.0, 1.0)
    )
  }

  static var dataApricot: Color {
    dynamic(
      light: (0.77, 0.42, 0.18, 1.0),
      dark: (0xE5 / 255.0, 0xAA / 255.0, 0x85 / 255.0, 1.0)
    )
  }

  static var dataRose: Color {
    dynamic(
      light: (0.72, 0.31, 0.44, 1.0),
      dark: (0xE5 / 255.0, 0xA0 / 255.0, 0xB4 / 255.0, 1.0)
    )
  }

  static var dataSeaGlass: Color {
    dynamic(
      light: (0.18, 0.53, 0.50, 1.0),
      dark: (0x86 / 255.0, 0xC9 / 255.0, 0xC4 / 255.0, 1.0)
    )
  }

  static var dataIndigo: Color {
    dynamic(
      light: (0.31, 0.37, 0.76, 1.0),
      dark: (0x9B / 255.0, 0xA6 / 255.0, 0xEA / 255.0, 1.0)
    )
  }

  /// Independent semantic tokens for workflow, dependency, schedule, and priority.
  static var statusActive: Color { dataCornflower }
  static var statusWaiting: Color { dataApricot }
  static var statusBlocked: Color { dataApricot }
  static var statusDone: Color { dataSage }
  static var statusOverdue: Color { dataCoral }
  static var statusNeutral: Color { .secondary }
  static var priorityHigh: Color { dataCoral }
  static var priorityMedium: Color { dataButter }
  static var priorityLow: Color { dataCornflower }
  static var recording: Color { dataCoral }

  // MARK: - Navigation Destination Palette

  /// Dedicated adaptive colors for built-in sidebar destinations (separate from semantic and user palettes).
  static var navInbox: Color { dynamicHex(light: 0x28A3DB, dark: 0x75BDF0) }
  static var navToday: Color { dynamicHex(light: 0xF2C200, dark: 0xF2CF5E) }
  static var navUpcoming: Color { dynamicHex(light: 0x3BA89A, dark: 0x7BCAC2) }
  static var navCalendar: Color { dynamicHex(light: 0xE85B63, dark: 0xEF7D82) }
  static var navAllTasks: Color { dynamicHex(light: 0x8C939E, dark: 0x9EA3AD) }
  static var navProjects: Color { dynamicHex(light: 0x9C84E6, dark: 0xB6A6EA) }
  static var navHabits: Color { dynamicHex(light: 0x49B66D, dark: 0x7AC994) }
  static var navHistory: Color { dynamicHex(light: 0xA98A6E, dark: 0xB99E85) }
  static var navTrash: Color { dynamicHex(light: 0x8C939E, dark: 0x9EA3AD) }

  /// Named data colors for labels, lists, stages, and note ink.
  static func namedColor(_ name: String) -> Color? {
    HaruPaletteColor(rawValue: name.lowercased())?.color
  }

  /// Shared divider line color.
  static var divider: Color {
    #if os(macOS)
      dynamic(
        light: NSColor(srgbRed: 0xF0 / 255.0, green: 0xF0 / 255.0, blue: 0xF2 / 255.0, alpha: 1),
        dark: .separatorColor
      )
    #else
      Color(uiColor: .separator)
    #endif
  }

  static var surfaceKeycap: Color {
    #if os(macOS)
      dynamic(
        light: (0xF1 / 255.0, 0xF2 / 255.0, 0xF4 / 255.0, 1.0),
        dark: (1, 1, 1, 0.085)
      )
    #else
      Color(uiColor: .tertiarySystemFill)
    #endif
  }

  static var toastCard: Color {
    dynamic(
      light: (1.0, 1.0, 1.0, 0.99),
      dark: (0.155, 0.158, 0.165, 0.985)
    )
  }

  static var toastNotice: Color {
    dynamic(
      light: (0xF5 / 255.0, 0xF7 / 255.0, 0xF9 / 255.0, 1.0),
      dark: (0.145, 0.148, 0.155, 1)
    )
  }

  static var toastPill: Color {
    dynamic(
      light: (0xF5 / 255.0, 0xF7 / 255.0, 0xF9 / 255.0, 0.96),
      dark: (0.175, 0.178, 0.188, 0.96)
    )
  }

  static var graphSurface: Color {
    dynamic(light: (1, 1, 1, 1), dark: (0.165, 0.165, 0.165, 1))
  }
}

// MARK: - Expanded User Organization Palette

/// Curated 24-color adaptive palette for user-created lists, projects, and tags.
/// Stable raw values preserve compatibility with previously stored color identifiers.
enum HaruPaletteColor: String, CaseIterable, Identifiable {
  case red, coral, terracotta, orange, peach, gold
  case yellow, olive, lime, sage, green, forest
  case mint, teal, cyan, sky, blue, indigo
  case lavender, purple, mauve, pink, brown, gray

  var id: String { rawValue }

  var localizedName: String {
    switch self {
    case .red: String(localized: "Red")
    case .coral: String(localized: "Coral")
    case .terracotta: String(localized: "Terracotta")
    case .orange: String(localized: "Orange")
    case .peach: String(localized: "Peach")
    case .gold: String(localized: "Gold")
    case .yellow: String(localized: "Yellow")
    case .olive: String(localized: "Olive")
    case .lime: String(localized: "Lime")
    case .sage: String(localized: "Sage")
    case .green: String(localized: "Green")
    case .forest: String(localized: "Forest")
    case .mint: String(localized: "Mint")
    case .teal: String(localized: "Teal")
    case .cyan: String(localized: "Cyan")
    case .sky: String(localized: "Sky")
    case .blue: String(localized: "Blue")
    case .indigo: String(localized: "Indigo")
    case .lavender: String(localized: "Lavender")
    case .purple: String(localized: "Purple")
    case .mauve: String(localized: "Mauve")
    case .pink: String(localized: "Pink")
    case .brown: String(localized: "Brown")
    case .gray: String(localized: "Gray")
    }
  }

  /// Adaptive solid color calibrated for both light and dark Scope surfaces.
  var color: Color {
    switch self {
    case .red: HaruColors.dynamicHex(light: 0xEF5760, dark: 0xED7779)
    case .coral: HaruColors.dynamicHex(light: 0xF47D70, dark: 0xF18F87)
    case .terracotta: HaruColors.dynamicHex(light: 0xD88560, dark: 0xCC8B72)
    case .orange: HaruColors.dynamicHex(light: 0xFFAA48, dark: 0xEDA66C)
    case .peach: HaruColors.dynamicHex(light: 0xFFB594, dark: 0xF0BD9E)
    case .gold: HaruColors.dynamicHex(light: 0xEAB84A, dark: 0xD8AA58)
    case .yellow: HaruColors.dynamicHex(light: 0xF6D426, dark: 0xEACB73)
    case .olive: HaruColors.dynamicHex(light: 0xB6BB68, dark: 0xB6BC78)
    case .lime: HaruColors.dynamicHex(light: 0xA4CA50, dark: 0xB3CF83)
    case .sage: HaruColors.dynamicHex(light: 0x91B99A, dark: 0xA2BD9B)
    case .green: HaruColors.dynamicHex(light: 0x55BF79, dark: 0x7CC695)
    case .forest: HaruColors.dynamicHex(light: 0x459B74, dark: 0x629D80)
    case .mint: HaruColors.dynamicHex(light: 0x66CDB0, dark: 0x9DDCC3)
    case .teal: HaruColors.dynamicHex(light: 0x42B7A9, dark: 0x75C7BF)
    case .cyan: HaruColors.dynamicHex(light: 0x42B9D9, dark: 0x80C7DE)
    case .sky: HaruColors.dynamicHex(light: 0x62B8F2, dark: 0x91C4EF)
    case .blue: HaruColors.dynamicHex(light: 0x5193ED, dark: 0x83A9E9)
    case .indigo: HaruColors.dynamicHex(light: 0x7779D9, dark: 0x9296DF)
    case .lavender: HaruColors.dynamicHex(light: 0xAF9BE9, dark: 0xBAAFE7)
    case .purple: HaruColors.dynamicHex(light: 0xA87BD9, dark: 0xBC93DA)
    case .mauve: HaruColors.dynamicHex(light: 0xC58FB8, dark: 0xC49EBC)
    case .pink: HaruColors.dynamicHex(light: 0xEF8BB4, dark: 0xE6A4C5)
    case .brown: HaruColors.dynamicHex(light: 0xB8997D, dark: 0xB59A82)
    case .gray: HaruColors.dynamicHex(light: 0xA0A5AF, dark: 0xA4A6AE)
    }
  }

  /// Solid icon tint for filled list/project/tag glyphs.
  var iconTint: Color { color }

  /// Subtle tinted background for active pills, badges, and highlights.
  var subtleBackground: Color { color.opacity(0.14) }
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
        haruKeyboardFocus(accent: Kind.notes.tint) { $0.window?.interaction.permits(.keyboardFocus, $0) == true }
      #elseif JOURNAL
        haruKeyboardFocus(accent: Kind.journal.tint) { $0.window?.interaction.permits(.keyboardFocus, $0) == true }
      #else
        haruKeyboardFocus(accent: Kind.tasks.tint) { $0.window?.interaction.permits(.keyboardFocus, $0) == true }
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

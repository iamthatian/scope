import SwiftUI

/// Platform-appropriate sizing, spacing, and corner-radius tokens for Haru controls.
enum HaruMetrics {
  static let windowHeader: CGFloat = 44
  static let navigationWidth = 224.0
  static let inspectorWidth = 256.0
  static let calendarWidth = 464.0
  static let documentWidth: CGFloat = 680
  static let documentTitle: CGFloat = 23
  static let sectionGap: CGFloat = 22
  static let surfaceInset: CGFloat = 5
  static let surfaceRadius: CGFloat = 8

  // MARK: - Control Heights & Hit Areas

  /// Compact control height (28 pt on macOS; 44 pt minimum touch target on iOS).
  static var compactControlHeight: CGFloat {
    #if os(macOS)
      28
    #else
      44
    #endif
  }

  /// Standard control height (32 pt on macOS; 44 pt minimum touch target on iOS).
  static var controlHeight: CGFloat {
    #if os(macOS)
      32
    #else
      44
    #endif
  }

  /// Large control height (36 pt on macOS; 48 pt on iOS).
  static var largeControlHeight: CGFloat {
    #if os(macOS)
      36
    #else
      48
    #endif
  }

  /// Minimum interactive hit target (decoupled from visible glyph size).
  static var minHitTarget: CGFloat {
    #if os(macOS)
      26
    #else
      44
    #endif
  }

  // MARK: - Icons & Spacing

  /// Standard icon point size inside controls.
  static var iconSize: CGFloat {
    #if os(macOS)
      13.5
    #else
      18
    #endif
  }

  /// Secondary/chevron/indicator icon point size.
  static var smallIconSize: CGFloat {
    #if os(macOS)
      11
    #else
      13
    #endif
  }

  /// Gap between a leading/trailing icon and its text label.
  static var iconTextSpacing: CGFloat {
    #if os(macOS)
      6
    #else
      8
    #endif
  }

  /// Horizontal internal padding for inputs and buttons.
  static var inputHorizontalPadding: CGFloat {
    #if os(macOS)
      9
    #else
      12
    #endif
  }

  /// Vertical internal padding for multiline inputs.
  static var inputVerticalPadding: CGFloat {
    #if os(macOS)
      6
    #else
      9
    #endif
  }

  /// Padding inside popovers and transient selection lists.
  static var popoverPadding: CGFloat {
    #if os(macOS)
      6
    #else
      10
    #endif
  }

  /// Standard inspector label column width.
  static var propertyLabelWidth: CGFloat {
    #if os(macOS)
      80
    #else
      96
    #endif
  }

  // MARK: - Radii

  /// Control corner radius (6-8 pt on macOS, 8-10 pt on iOS).
  static var cornerRadius: CGFloat {
    #if os(macOS)
      7
    #else
      9
    #endif
  }

  /// Popover and dropdown surface corner radius.
  static var popoverCornerRadius: CGFloat {
    #if os(macOS)
      10
    #else
      12
    #endif
  }

  /// Hairline stroke width for borders and focus rings.
  static let borderWidth: CGFloat = 1
  static let focusRingWidth: CGFloat = 1.5
}

/// Shared motion curves that respect Reduce Motion.
enum HaruMotion {
  static func taskFeedback(reduceMotion: Bool) -> Animation? {
    reduceMotion ? nil : .easeOut(duration: 0.09)
  }

  static func taskChange(reduceMotion: Bool) -> Animation? {
    reduceMotion ? nil : .smooth(duration: 0.16)
  }

  static func interactive(reduceMotion: Bool) -> Animation {
    reduceMotion ? .easeOut(duration: 0.08) : .easeOut(duration: 0.14)
  }

  static func selection(reduceMotion: Bool) -> Animation {
    reduceMotion ? .easeInOut(duration: 0.12) : .snappy(duration: 0.18)
  }
}

#if os(macOS)
import AppKit
#else
import UIKit
#endif


/// Platform-adaptive layout and typography metrics for Haru's custom calendar grid and date picker.
enum HaruCalendarMetrics {
  /// Full popover content width on macOS; iOS expands to available sheet/container width.
  static var popoverWidth: CGFloat {
    #if os(macOS)
      292
    #else
      328
    #endif
  }

  /// Horizontal outer padding inside the date picker popover.
  static var horizontalPadding: CGFloat {
    #if os(macOS)
      12
    #else
      16
    #endif
  }

  /// Vertical outer padding inside the date picker popover.
  static var verticalPadding: CGFloat {
    #if os(macOS)
      12
    #else
      14
    #endif
  }

  /// Height of each day button cell in the 7-column grid.
  static var dayCellHeight: CGFloat {
    #if os(macOS)
      32
    #else
      44
    #endif
  }

  /// Spacing between cells in the 7-column calendar grid.
  static var cellSpacing: CGFloat {
    #if os(macOS)
      2
    #else
      4
    #endif
  }

  /// Corner radius for selected, hovered, focused, and today day cells.
  static var selectionRadius: CGFloat {
    #if os(macOS)
      8
    #else
      10
    #endif
  }

  /// Height of each quick-date preset row.
  static var presetRowHeight: CGFloat {
    #if os(macOS)
      28
    #else
      40
    #endif
  }

  /// Height of navigation icon buttons in the month header.
  static var headerButtonSize: CGFloat {
    #if os(macOS)
      26
    #else
      36
    #endif
  }

  /// Day number font (monospaced digits for crisp 7-column alignment).
  static var dayFont: DateFont {
    #if os(macOS)
      .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
    #else
      .monospacedDigitSystemFont(ofSize: 16, weight: .regular)
    #endif
  }

  /// Emphasized day number font for Today and Selected states.
  static var dayFontMedium: DateFont {
    #if os(macOS)
      .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
    #else
      .monospacedDigitSystemFont(ofSize: 16, weight: .semibold)
    #endif
  }

  /// Weekday column header font (`M T W T F S S`).
  static var weekdayFont: DateFont {
    #if os(macOS)
      .systemFont(ofSize: 11, weight: .medium)
    #else
      .systemFont(ofSize: 12.5, weight: .medium)
    #endif
  }

  /// Month & year header title font (`December 2026`).
  static var monthTitleFont: DateFont {
    #if os(macOS)
      .systemFont(ofSize: 14, weight: .medium)
    #else
      .systemFont(ofSize: 17, weight: .semibold)
    #endif
  }

  /// Size of the optional workload / journal-entry indicator dot below a day number.
  static var decorationDotSize: CGFloat {
    #if os(macOS)
      3.5
    #else
      4.5
    #endif
  }
}

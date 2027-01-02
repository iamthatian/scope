import QuartzCore

/// Platform-appropriate sizing, spacing, and corner-radius tokens for Haru controls.
enum HaruMetrics {
  enum AccessorySidebar {
    static let horizontalPadding: CGFloat = 16
    static let contentTopPadding: CGFloat = 12
    static let switcherInset: CGFloat = 3
    static let segmentWidth: CGFloat = 38
    static let segmentHeight: CGFloat = 24
    static let headerHeight: CGFloat = 28
    static let controlSize: CGFloat = 24
    static let sectionSpacing: CGFloat = 12
    static let rowSpacing: CGFloat = 4
    static let allDayLimit: CGFloat = 108
  }

  enum Display {
    static let width: CGFloat = 316
    static let padding: CGFloat = 15
    static let rowHeight: CGFloat = 28
    static let chipHeight: CGFloat = 24
    static let chipSpacing: CGFloat = 5
    static let selectorInset: CGFloat = 3
    static let rowSpacing: CGFloat = 3
    static let sectionSpacing: CGFloat = 16
  }

  /// Shared geometry for transient selection menus and dropdowns.
  /// Keep picker implementations on these tokens so menu density stays coherent.
  enum Menu {
    static let width: CGFloat = 276
    static var rowHeight: CGFloat {
      #if os(macOS)
        28
      #else
        44
      #endif
    }
    static let iconSize: CGFloat = 16
    static let textSize: CGFloat = 13
    static let iconTextSpacing: CGFloat = 8
    static let hierarchyIndent: CGFloat = 18
    static let padding: CGFloat = 6
    static var cornerRadius: CGFloat {
      #if os(macOS)
        12
      #else
        12
      #endif
    }
    static let maxHeight: CGFloat = 360
    static let rowSpacing: CGFloat = 0
    static let sectionSpacing: CGFloat = 10
    static var rowInset: CGFloat {
      #if os(macOS)
        8
      #else
        HaruMetrics.inputHorizontalPadding
      #endif
    }
    static var rowRadius: CGFloat { min(cornerRadius - padding, rowHeight / 2) }
    static let accessorySize: CGFloat = 12
    static let searchGap: CGFloat = 4
    static let compactWidth: CGFloat = 196
    static var searchHeight: CGFloat { max(32, rowHeight) }
    static var listHeight: CGFloat { maxHeight - 2 * padding - searchHeight - searchGap }
    static var iconColumn: CGFloat { iconSize + iconTextSpacing }
  }
  enum Settings {
    static let pageSectionSpacing: CGFloat = 26
    static let sectionContentSpacing: CGFloat = 8
    static let rowSpacing: CGFloat = 10
    static let cardPadding: CGFloat = 16
    static let rowHeight: CGFloat = 38
    static let controlGap: CGFloat = 12
  }
  static let windowHeader: CGFloat = 44
  static let navigationWidth = 224.0
  static let inspectorWidth = 288.0
  static let inspectorLimits = 256.0...380.0
  static let calendarWidth = 464.0
  static let documentWidth: CGFloat = 680

  enum TaskDetail {
    // Page geometry (pre-migration task detail layout)
    static let compactThreshold: CGFloat = 720
    static let outerPadding: CGFloat = 40
    static let minimumPadding: CGFloat = 24
    static let topPadding: CGFloat = 36
    static let compactTopPadding: CGFloat = 28
    static let bottomPadding: CGFloat = 64

    // Columns
    static let columnWidth: CGFloat = 248
    static let columnGap: CGFloat = 40
    static let minimumGap: CGFloat = 24

    // Title and completion
    static let completionSlotWidth: CGFloat = 24
    static let completionIconSize: CGFloat = 20
    static let completionGap: CGFloat = 12
    static let minimumTitleHeight: CGFloat = 30

    // Vertical rhythm
    static let titleToDescription: CGFloat = 16
    static let descriptionToSubtasks: CGFloat = 24
    static let subtasksToComments: CGFloat = 32
    static let noticeToTitle: CGFloat = 24

    // Subtasks
    static let subtaskRowHeight: CGFloat = 32
    static let subtaskIndent: CGFloat = 24
    static let subtaskAccessoryWidth: CGFloat = 24
    static let subtaskAccessoryGap: CGFloat = 8

    // Properties
    static let rowHeight: CGFloat = 30
    static let iconWidth: CGFloat = 16
    static let propertyIconGap: CGFloat = 8
    static let metadataSpacing: CGFloat = 22

    static var titleGutter: CGFloat {
      completionSlotWidth + completionGap
    }
  }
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
      20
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
  private static func timed(_ duration: CFTimeInterval, _ curve: CAMediaTimingFunctionName) -> CABasicAnimation {
    let animation = CABasicAnimation()
    animation.duration = duration
    animation.timingFunction = CAMediaTimingFunction(name: curve)
    return animation
  }

  private static func spring(_ duration: CFTimeInterval, bounce: CGFloat) -> CASpringAnimation {
    let animation = CASpringAnimation(perceptualDuration: duration, bounce: bounce)
    animation.duration = animation.settlingDuration
    return animation
  }

  static func sidebar(reduceMotion: Bool) -> CABasicAnimation? {
    reduceMotion ? nil : timed(0.2, .easeInEaseOut)
  }

  static func taskFeedback(reduceMotion: Bool) -> CABasicAnimation? {
    reduceMotion ? nil : timed(0.09, .easeOut)
  }

  static func taskChange(reduceMotion: Bool) -> CABasicAnimation? {
    reduceMotion ? nil : spring(0.16, bounce: 0)
  }

  static func interactive(reduceMotion: Bool) -> CABasicAnimation {
    timed(reduceMotion ? 0.08 : 0.14, .easeOut)
  }

  static func selection(reduceMotion: Bool) -> CABasicAnimation {
    reduceMotion ? timed(0.12, .easeInEaseOut) : spring(0.18, bounce: 0.15)
  }
}

#if HARU_BENCH
  @MainActor enum SidebarLayoutProbe {
    static var frames = [String: CGRect]()
  }
#endif

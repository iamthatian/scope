import SwiftUI

/// Visual tokens, geometry, and motion defaults for Haru's collapsible toast stack.
enum ToastStyle {
  // MARK: - Geometry & Stacking Specification
  static let maxVisibleCards = 3
  static let frontScale: CGFloat = 1.0
  static let secondScale: CGFloat = 0.96
  static let thirdScale: CGFloat = 0.92
  static let collapsedOffset: CGFloat = 8
  static let expandedGap: CGFloat = 8
  static let desktopWidth: CGFloat = 320
  static let mobileMaxWidth: CGFloat = 390
  static let cornerRadius: CGFloat = 12
  static let windowInset: CGFloat = 16
  static let hoverCollapseDelay: Duration = .milliseconds(220)

  // MARK: - Motion
  static func enterAnimation(reduceMotion: Bool) -> Animation {
    reduceMotion ? .easeOut(duration: 0.16) : .spring(duration: 0.30, bounce: 0.12)
  }

  static func exitAnimation(reduceMotion: Bool) -> Animation {
    .easeOut(duration: reduceMotion ? 0.14 : 0.18)
  }

  static func expandAnimation(reduceMotion: Bool) -> Animation {
    reduceMotion ? .easeInOut(duration: 0.16) : .spring(duration: 0.32, bounce: 0.08)
  }

  // MARK: - Depth Helpers
  static func scale(for index: Int) -> CGFloat {
    switch index {
    case 0: frontScale
    case 1: secondScale
    case 2: thirdScale
    default: max(0.88, 1.0 - CGFloat(index) * 0.04)
    }
  }

  static func collapsedContentOpacity(for index: Int) -> Double {
    switch index {
    case 0: 1.0
    case 1: 0.55
    default: 0.30
    }
  }

  static func collapsedCardOpacity(for index: Int) -> Double {
    switch index {
    case 0: 1.0
    case 1: 0.96
    default: 0.90
    }
  }

  // MARK: - Surfaces & Semantic Colors
  static var cardBackground: Color { HaruColors.toastCard }

  static var noticeBackground: Color { HaruColors.toastNotice }

  static var pillBackground: Color { HaruColors.toastPill }

  static func iconColor(for severity: FeedbackSeverity) -> Color {
    switch severity {
    case .neutral: HaruColors.statusNeutral
    case .info: HaruColors.accent
    case .success: HaruColors.statusDone
    case .warning: HaruColors.statusWaiting
    case .error: HaruColors.statusOverdue
    }
  }
}

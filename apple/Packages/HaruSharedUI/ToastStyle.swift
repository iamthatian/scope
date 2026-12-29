import SwiftUI

/// Visual tokens and motion defaults for Haru's compact toast and notice surfaces.
enum ToastStyle {
  // MARK: - Geometry
  static let desktopMaxWidth: CGFloat = 320
  static let mobileMaxWidth: CGFloat = 360
  static let minHeight: CGFloat = 38
  static let cornerRadius: CGFloat = 9
  static let horizontalPadding: CGFloat = 12
  static let verticalPadding: CGFloat = 8
  static let windowInset: CGFloat = 16
  static let itemGap: CGFloat = 8

  // MARK: - Motion
  static func enterAnimation(reduceMotion: Bool) -> Animation {
    .easeOut(duration: 0.16)
  }

  static func exitAnimation(reduceMotion: Bool) -> Animation {
    .easeOut(duration: 0.12)
  }

  // MARK: - Surfaces & Semantic Colors
  static var cardBackground: Color { HaruColors.toastCard }

  static var noticeBackground: Color { HaruColors.toastNotice }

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

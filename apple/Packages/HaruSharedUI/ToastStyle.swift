import QuartzCore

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
  static let noticeCornerRadius: CGFloat = 10
  static let noticeHorizontalPadding: CGFloat = 12
  static let noticeVerticalPadding: CGFloat = 10
  static let statusHorizontalPadding: CGFloat = 8
  static let statusVerticalPadding: CGFloat = 4

  // MARK: - Motion
  static func enterAnimation(reduceMotion: Bool) -> CABasicAnimation {
    let animation = CABasicAnimation()
    animation.duration = 0.16
    animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
    return animation
  }

  static func exitAnimation(reduceMotion: Bool) -> CABasicAnimation {
    let animation = CABasicAnimation()
    animation.duration = 0.12
    animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
    return animation
  }

  // MARK: - Surfaces & Semantic Colors
  static var cardBackground: HaruColors.Native { HaruColors.toastCard }

  static var noticeBackground: HaruColors.Native { HaruColors.toastNotice }

  static func iconColor(for severity: FeedbackSeverity) -> HaruColors.Native {
    switch severity {
    case .neutral: HaruColors.statusNeutral
    case .info: HaruColors.accent
    case .success: HaruColors.statusDone
    case .warning: HaruColors.statusWaiting
    case .error: HaruColors.statusOverdue
    }
  }
}

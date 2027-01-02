import SwiftUI

/// SF Pro typography tokens shared across macOS and iOS.
/// iOS tokens use semantic text styles so they scale automatically with Dynamic Type.
enum HaruTypography {
  static let compactControlSize: CGFloat = 12.5

  static var pageTitle: Font {
    #if os(macOS)
      .system(size: 25, weight: .semibold)
    #else
      .title.weight(.semibold)
    #endif
  }

  /// Compact control text (12-13 pt on macOS, ~15 pt Dynamic Type on iOS).
  static var compactControl: Font {
    #if os(macOS)
      .system(size: compactControlSize, weight: .regular)
    #else
      .subheadline
    #endif
  }

  /// Compact control text with medium emphasis (active segments, compact buttons).
  static var compactControlMedium: Font {
    #if os(macOS)
      .system(size: compactControlSize, weight: .medium)
    #else
      .subheadline.weight(.medium)
    #endif
  }

  /// Standard control and input text (13-14 pt on macOS, ~16 pt Dynamic Type on iOS).
  static var input: Font {
    #if os(macOS)
      .system(size: 13, weight: .regular)
    #else
      .callout
    #endif
  }

  /// Standard control label with medium emphasis (buttons, active triggers).
  static var controlMedium: Font {
    #if os(macOS)
      .system(size: 13, weight: .medium)
    #else
      .callout.weight(.medium)
    #endif
  }

  /// Supporting text: captions, field errors, shortcuts, metadata hints.
  static var supporting: Font {
    #if os(macOS)
      .system(size: 11.5, weight: .regular)
    #else
      .footnote
    #endif
  }

  /// Property row labels in inspectors.
  static var propertyLabel: Font {
    #if os(macOS)
      .system(size: 12.5, weight: .regular)
    #else
      .subheadline
    #endif
  }

  /// Section labels inside popovers and inspectors.
  static var sectionCaption: Font {
    #if os(macOS)
      .system(size: 12, weight: .medium)
    #else
      .footnote.weight(.medium)
    #endif
  }

  /// Multiline body text inside text areas and quick capture.
  static var body: Font {
    #if os(macOS)
      .system(size: 13.5, weight: .regular)
    #else
      .body
    #endif
  }

  /// Inline editable document / project / task titles.
  static var inlineTitle: Font {
    #if os(macOS)
      .system(size: 15, weight: .semibold)
    #else
      .title3.weight(.semibold)
    #endif
  }
}

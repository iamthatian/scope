#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// SF Pro typography tokens shared across macOS and iOS.
/// iOS tokens use semantic text styles so they scale automatically with Dynamic Type.
enum HaruTypography {
  static let compactControlSize: CGFloat = 12.5

  #if os(macOS)
    static var pageTitle: NSFont { .systemFont(ofSize: 25, weight: .semibold) }
    static var compactControl: NSFont { .systemFont(ofSize: compactControlSize, weight: .regular) }
    static var compactControlMedium: NSFont { .systemFont(ofSize: compactControlSize, weight: .medium) }
    static var input: NSFont { .systemFont(ofSize: 13, weight: .regular) }
    static var controlMedium: NSFont { .systemFont(ofSize: 13, weight: .medium) }
    static var supporting: NSFont { .systemFont(ofSize: 11.5, weight: .regular) }
    static var propertyLabel: NSFont { .systemFont(ofSize: 12.5, weight: .regular) }
    static var sectionCaption: NSFont { .systemFont(ofSize: 12, weight: .medium) }
    static var body: NSFont { .systemFont(ofSize: 13.5, weight: .regular) }
    static var inlineTitle: NSFont { .systemFont(ofSize: 15, weight: .semibold) }
  #else
    private static func preferred(_ style: UIFont.TextStyle, weight: UIFont.Weight) -> UIFont {
      let descriptor = UIFontDescriptor.preferredFontDescriptor(withTextStyle: style)
        .addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: weight]])
      return UIFont(descriptor: descriptor, size: 0)
    }

    static var pageTitle: UIFont { preferred(.title1, weight: .semibold) }
    static var compactControl: UIFont { .preferredFont(forTextStyle: .subheadline) }
    static var compactControlMedium: UIFont { preferred(.subheadline, weight: .medium) }
    static var input: UIFont { .preferredFont(forTextStyle: .callout) }
    static var controlMedium: UIFont { preferred(.callout, weight: .medium) }
    static var supporting: UIFont { .preferredFont(forTextStyle: .footnote) }
    static var propertyLabel: UIFont { .preferredFont(forTextStyle: .subheadline) }
    static var sectionCaption: UIFont { preferred(.footnote, weight: .medium) }
    static var body: UIFont { .preferredFont(forTextStyle: .body) }
    static var inlineTitle: UIFont { preferred(.title3, weight: .semibold) }
  #endif
}

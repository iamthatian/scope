import SwiftUI

extension Kind {
  // Keep the ink dark behind white glyphs, even when foreground accents brighten.
  var stamp: Color {
    switch self {
    case .tasks: Color(red: 0.34, green: 0.41, blue: 0.28)
    case .notes: Color(red: 0.29, green: 0.37, blue: 0.51)
    case .journal: Color(red: 0.69, green: 0.29, blue: 0.21)
    }
  }

  var tint: Color {
    let light = stamp
    let dark: Color
    switch self {
    case .tasks: dark = Color(red: 0.72, green: 0.81, blue: 0.62)
    case .notes: dark = Color(red: 0.65, green: 0.77, blue: 0.95)
    case .journal: dark = Color(red: 1, green: 0.64, blue: 0.52)
    }
    #if os(macOS)
      let day = NSColor(light)
      let night = NSColor(dark)
      return Color(
        nsColor: NSColor(name: nil) { appearance in
          appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? night : day
        })
    #else
      let day = UIColor(light)
      let night = UIColor(dark)
      return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? night : day })
    #endif
  }

  var koreanName: String {
    switch self {
    case .tasks: "할 일"
    case .notes: "노트"
    case .journal: "저널"
    }
  }
}

struct Paper: View {
  @Environment(\.colorScheme) private var scheme
  var sidebar = false
  var body: some View {
    if scheme == .dark {
      Color(white: sidebar ? 0.115 : 0.145)
    } else {
      sidebar
        ? Color(red: 0.96, green: 0.937, blue: 0.902)
        : Color(red: 0.995, green: 0.983, blue: 0.961)
    }
  }
}

struct HaruSignature: View {
  let kind: Kind
  var body: some View {
    HStack(spacing: 9) {
      Text("日").font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
        .frame(width: 23, height: 25).background(kind.stamp, in: .rect(cornerRadius: 5))
      Text(
        Locale.current.language.languageCode == "ko"
          ? "하루 " + kind.koreanName : "Haru " + kind.rawValue
      ).font(.headline)
    }.accessibilityHidden(true)
  }
}

// Each target bundles only its own illustration.
struct HaruLandscape: View {
  @Environment(\.colorScheme) private var scheme
  #if os(macOS)
    static let illustration: NSImage? = {
      let url =
        Bundle.main.url(forResource: "HaruScene", withExtension: "png")
        ?? Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent(
          "HaruScene.png")
      return url.flatMap { NSImage(contentsOf: $0) }
    }()
  #endif
  private var scene: Image {
    #if os(macOS)
      if let art = Self.illustration { return Image(nsImage: art) }
    #endif
    return Image("HaruScene")
  }
  var body: some View {
    scene.resizable().scaledToFit()
      .clipShape(.rect(cornerRadius: 16, style: .continuous))
      .opacity(scheme == .dark ? 0.82 : 1)
      .accessibilityHidden(true).allowsHitTesting(false)
  }
}

struct SectionCaption: View {
  let name: String
  var body: some View {
    Text(name.uppercased()).font(.caption.weight(.semibold)).tracking(1.3)
      .foregroundStyle(.secondary).padding(.leading, 8).padding(.top, 10)
  }
}

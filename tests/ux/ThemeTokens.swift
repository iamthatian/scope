// swiftc apple/Packages/HaruSharedUI/{HaruColors,HaruMetrics,HaruTypography,Tint}.swift tests/ux/ThemeTokens.swift -o /tmp/haru-theme && /tmp/haru-theme
import AppKit

enum Kind { case tasks, notes, journal }

@main enum ThemeTokens {
  static func main() {
    let colors: [(NSColor, Int, Int)] = [
      (HaruColors.surfaceBase, 0xFFFFFF, 0x1E1F22),
      (HaruColors.surfaceSidebar, 0xF9F9F9, 0x252629),
      (HaruColors.surfaceCard, 0xFFFFFF, 0x2A2C30),
      (Kind.tasks.tint, 0x5193ED, 0xB8BAB8),
      (Kind.tasks.stamp, 0x306EC4, 0x666966),
      (Kind.notes.tint, 0x2E5CC7, 0xA6C4F2),
      (Kind.journal.tint, 0xBA404D, 0xFFA385),
      (HaruPaletteColor.blue.color, 0x5193ED, 0x83A9E9),
    ]
    for appearance in [NSAppearance.Name.aqua, .darkAqua] {
      NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
        for (token, light, dark) in colors {
          let resolved = token.usingColorSpace(.sRGB)!
          let expected = appearance == .aqua ? light : dark
          for (channel, shift) in zip([resolved.redComponent, resolved.greenComponent, resolved.blueComponent], [16, 8, 0]) {
            precondition(abs(channel * 255 - CGFloat(expected >> shift & 255)) <= 0.501)
          }
          precondition(resolved.alphaComponent == 1)
        }
      }
    }
    precondition(HaruTypography.pageTitle == NSFont.systemFont(ofSize: 25, weight: .semibold))
    precondition(HaruTypography.compactControl.pointSize == 12.5)
    precondition(HaruMetrics.Menu.rowHeight == 28)
    precondition(HaruMotion.taskChange(reduceMotion: true) == nil)
  }
}

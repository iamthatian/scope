import SwiftUI

// Standalone fixtures don't link application themes.
enum HaruColors {
  static let destructive = Color.red
  static func secondaryTone(opacity: Double) -> Color { .secondary.opacity(opacity) }
  static func namedColor(_ name: String) -> Color? {
    ["blue": Color.blue, "red": .red, "green": .green][name]
  }
}

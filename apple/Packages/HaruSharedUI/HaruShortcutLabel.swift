import SwiftUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

// MARK: - Keyboard Shortcut Model

/// Structured keyboard shortcut representation shared across tooltips, command palettes,
/// shortcut settings, and custom menus.
struct HaruKeyboardShortcut: Hashable, Sendable {
  /// Ordered keycap tokens, e.g. `["⌘", "N"]`, `["⇧", "⌘", "Z"]`, or `["M", "then", "R"]`.
  let tokens: [String]

  init(_ tokens: [String]) {
    self.tokens = tokens.filter { !$0.isEmpty }
  }

  init(_ key: String, modifiers: [String] = []) {
    self.tokens = (modifiers + [key]).filter { !$0.isEmpty }
  }

  /// Parses compact or space-separated shortcut strings (such as `"⌘K"`, `"⇧⌘F"`, `"⌘ ⇧ O"`,
  /// `"⌃⌘S"`, `"Esc"`, or `"M then R"`) into individual keycap tokens.
  init(parsing raw: String) {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      self.tokens = []
      return
    }
    let modifierSymbols: Set<Character> = ["⌘", "⇧", "⌥", "⌃", "🌐"]
    var result: [String] = []
    for segment in trimmed.split(whereSeparator: \.isWhitespace) {
      let piece = String(segment)
      if piece.lowercased() == "then" || piece == "/" {
        result.append(piece)
        continue
      }
      var buffer = ""
      for char in piece {
        if modifierSymbols.contains(char) {
          if !buffer.isEmpty {
            result.append(buffer)
            buffer = ""
          }
          result.append(String(char))
        } else {
          buffer.append(char)
        }
      }
      if !buffer.isEmpty {
        result.append(buffer)
      }
    }
    self.tokens = result
  }

  var isEmpty: Bool { tokens.isEmpty }

  /// Compact display string (e.g. `"⌘N"` or `"⇧⌘F"`).
  var compactString: String {
    tokens.joined()
  }

  /// Accessibility-friendly spoken description of the shortcut.
  var accessibilityDescription: String {
    tokens.map { token in
      switch token {
      case "⌘": "Command"
      case "⇧": "Shift"
      case "⌥": "Option"
      case "⌃": "Control"
      case "↩", "Return": "Return"
      case "⌫": "Delete"
      case "Esc": "Escape"
      case "↑": "Up Arrow"
      case "↓": "Down Arrow"
      case "←": "Left Arrow"
      case "→": "Right Arrow"
      default: token
      }
    }.joined(separator: " ")
  }

  // MARK: - Common Shortcuts

  static let newTask = HaruKeyboardShortcut("N", modifiers: ["⌘"])
  static let newNote = HaruKeyboardShortcut("N", modifiers: ["⌘"])
  static let commandPalette = HaruKeyboardShortcut("K", modifiers: ["⌘"])
  static let search = HaruKeyboardShortcut("F", modifiers: ["⇧", "⌘"])
  static let find = HaruKeyboardShortcut("F", modifiers: ["⌘"])
  static let toggleSidebar = HaruKeyboardShortcut("S", modifiers: ["⌃", "⌘"])
  static let toggleInspector = HaruKeyboardShortcut("I", modifiers: ["⌃", "⌘"])
  static let back = HaruKeyboardShortcut("[", modifiers: ["⌘"])
  static let forward = HaruKeyboardShortcut("]", modifiers: ["⌘"])
  static let undo = HaruKeyboardShortcut("Z", modifiers: ["⌘"])
  static let redo = HaruKeyboardShortcut("Z", modifiers: ["⇧", "⌘"])
  static let bold = HaruKeyboardShortcut("B", modifiers: ["⌘"])
  static let italic = HaruKeyboardShortcut("I", modifiers: ["⌘"])
  static let escape = HaruKeyboardShortcut(["Esc"])
}

// MARK: - Command Registry

/// Stable identifier for a Haru UI command so tooltips, icon buttons, and command palettes
/// resolve titles and keyboard shortcuts from a single source of truth.
struct HaruCommandID: Hashable, Sendable, RawRepresentable {
  let rawValue: String

  init(rawValue: String) {
    self.rawValue = rawValue
  }

  static let newTask = HaruCommandID(rawValue: "haru.newTask")
  static let newNote = HaruCommandID(rawValue: "haru.newNote")
  static let newJournalEntry = HaruCommandID(rawValue: "haru.newJournalEntry")
  static let commandPalette = HaruCommandID(rawValue: "haru.commandPalette")
  static let search = HaruCommandID(rawValue: "haru.search")
  static let find = HaruCommandID(rawValue: "haru.find")
  static let toggleSidebar = HaruCommandID(rawValue: "haru.toggleSidebar")
  static let toggleInspector = HaruCommandID(rawValue: "haru.toggleInspector")
  static let navigateBack = HaruCommandID(rawValue: "haru.navigateBack")
  static let navigateForward = HaruCommandID(rawValue: "haru.navigateForward")
  static let filter = HaruCommandID(rawValue: "haru.filter")
  static let display = HaruCommandID(rawValue: "haru.display")
  static let undo = HaruCommandID(rawValue: "haru.undo")
  static let redo = HaruCommandID(rawValue: "haru.redo")
  static let bold = HaruCommandID(rawValue: "haru.bold")
  static let italic = HaruCommandID(rawValue: "haru.italic")
  static let previousMonth = HaruCommandID(rawValue: "haru.previousMonth")
  static let nextMonth = HaruCommandID(rawValue: "haru.nextMonth")
  static let returnToToday = HaruCommandID(rawValue: "haru.returnToToday")
}

/// Metadata registered for a command in `HaruCommandRegistry`.
struct HaruCommandDescriptor: Equatable, Sendable {
  let id: HaruCommandID
  var title: String
  var description: String?
  var shortcut: HaruKeyboardShortcut?

  init(
    id: HaruCommandID,
    title: String,
    description: String? = nil,
    shortcut: HaruKeyboardShortcut? = nil
  ) {
    self.id = id
    self.title = title
    self.description = description
    self.shortcut = shortcut
  }
}

/// Observable registry mapping `HaruCommandID` to its localized title, optional description,
/// and current keyboard shortcut. Remapping a command immediately updates every tooltip
/// and shortcut label referencing it.
@MainActor
@Observable
final class HaruCommandRegistry {
  static let shared = HaruCommandRegistry()

  private(set) var descriptors: [HaruCommandID: HaruCommandDescriptor]

  init(descriptors: [HaruCommandID: HaruCommandDescriptor]? = nil) {
    self.descriptors = descriptors ?? Self.defaultDescriptors()
  }

  func descriptor(for id: HaruCommandID) -> HaruCommandDescriptor? {
    descriptors[id]
  }

  func title(for id: HaruCommandID) -> String {
    descriptors[id]?.title ?? id.rawValue
  }

  func shortcut(for id: HaruCommandID) -> HaruKeyboardShortcut? {
    descriptors[id]?.shortcut
  }

  func register(_ descriptor: HaruCommandDescriptor) {
    descriptors[descriptor.id] = descriptor
  }

  /// Updates the keyboard shortcut bound to a command. Pass `nil` to unbind.
  func remap(_ id: HaruCommandID, to shortcut: HaruKeyboardShortcut?) {
    if var existing = descriptors[id] {
      existing.shortcut = shortcut
      descriptors[id] = existing
    } else {
      descriptors[id] = HaruCommandDescriptor(id: id, title: id.rawValue, shortcut: shortcut)
    }
  }

  /// Updates the dynamic title of a command (e.g., `"Hide sidebar"` vs `"Show sidebar"`).
  func updateTitle(_ id: HaruCommandID, to title: String) {
    if var existing = descriptors[id] {
      existing.title = title
      descriptors[id] = existing
    } else {
      descriptors[id] = HaruCommandDescriptor(id: id, title: title)
    }
  }

  static func defaultDescriptors() -> [HaruCommandID: HaruCommandDescriptor] {
    let entries: [HaruCommandDescriptor] = [
      HaruCommandDescriptor(id: .newTask, title: "New task", shortcut: .newTask),
      HaruCommandDescriptor(id: .newNote, title: "New note", shortcut: .newNote),
      HaruCommandDescriptor(id: .newJournalEntry, title: "New entry", shortcut: .newNote),
      HaruCommandDescriptor(id: .commandPalette, title: "Command palette", shortcut: .commandPalette),
      HaruCommandDescriptor(id: .search, title: "Search", shortcut: .search),
      HaruCommandDescriptor(id: .find, title: "Find", shortcut: .find),
      HaruCommandDescriptor(id: .toggleSidebar, title: "Toggle sidebar", shortcut: .toggleSidebar),
      HaruCommandDescriptor(id: .toggleInspector, title: "Toggle details", shortcut: .toggleInspector),
      HaruCommandDescriptor(id: .navigateBack, title: "Back", shortcut: .back),
      HaruCommandDescriptor(id: .navigateForward, title: "Forward", shortcut: .forward),
      HaruCommandDescriptor(id: .filter, title: "Filter tasks"),
      HaruCommandDescriptor(id: .display, title: "Display"),
      HaruCommandDescriptor(id: .undo, title: "Undo", shortcut: .undo),
      HaruCommandDescriptor(id: .redo, title: "Redo", shortcut: .redo),
      HaruCommandDescriptor(id: .bold, title: "Bold", shortcut: .bold),
      HaruCommandDescriptor(id: .italic, title: "Italic", shortcut: .italic),
      HaruCommandDescriptor(id: .previousMonth, title: "Previous month"),
      HaruCommandDescriptor(id: .nextMonth, title: "Next month"),
      HaruCommandDescriptor(id: .returnToToday, title: "Return to today"),
    ]
    return Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
  }
}

private struct HaruCommandRegistryKey: EnvironmentKey {
  static let defaultValue: HaruCommandRegistry? = nil
}

extension EnvironmentValues {
  var haruCommandRegistry: HaruCommandRegistry? {
    get { self[HaruCommandRegistryKey.self] }
    set { self[HaruCommandRegistryKey.self] = newValue }
  }
}

// MARK: - Shared Keycap Component

/// Reusable keyboard shortcut keycap view shared between tooltips, command palettes,
/// shortcut settings, and custom menus.
struct HaruShortcutLabel: View {
  let shortcut: HaruKeyboardShortcut
  var compact: Bool = false

  @Environment(\.colorSchemeContrast) private var contrast

  init(_ shortcut: HaruKeyboardShortcut, compact: Bool = false) {
    self.shortcut = shortcut
    self.compact = compact
  }

  init(parsing raw: String, compact: Bool = false) {
    self.shortcut = HaruKeyboardShortcut(parsing: raw)
    self.compact = compact
  }

  var body: some View {
    if !shortcut.isEmpty {
      HStack(spacing: compact ? 2 : 3) {
        ForEach(Array(shortcut.tokens.enumerated()), id: \.offset) { _, token in
          if token.lowercased() == "then" || token == "/" {
            Text(token)
              .font(.system(size: 10.5, weight: .regular))
              .foregroundStyle(HaruColors.textTertiary)
              .padding(.horizontal, 1)
          } else {
            Text(token)
              .font(.system(size: 11, weight: .medium))
              .foregroundStyle(HaruColors.textSecondary)
              .padding(.horizontal, token.count == 1 ? 4.5 : 5.5)
              .padding(.vertical, 1.5)
              .frame(minWidth: 18, minHeight: 17)
              .background(
                RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                  .fill(keycapFill)
              )
              .overlay(
                RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                  .strokeBorder(keycapBorder, lineWidth: contrast == .increased ? 1 : 0.75)
              )
          }
        }
      }
      .fixedSize()
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(shortcut.accessibilityDescription)
    }
  }

  private var keycapFill: Color {
    HaruColors.surfaceKeycap
  }

  private var keycapBorder: Color {
    contrast == .increased ? HaruColors.borderStrong : HaruColors.borderSubtle
  }
}

import Foundation

/// Typed, domain-identity-backed selection option shared across Haru selectors,
/// multi-selects, option grids, reference pickers, and autocomplete surfaces.
struct HaruSelectionOption<ID: Hashable>: Identifiable {
  let id: ID
  let title: String
  var subtitle: String? = nil
  var systemImage: String? = nil
  var taskPriorityGlyph: TaskPriorityGlyph? = nil
  var color: HaruColors.Native? = nil
  var section: String? = nil
  /// Optional parent identity for browse-mode hierarchical menus.
  var parentID: ID? = nil
  var keywords: [String] = []
  var isEnabled: Bool = true
  var disabledReason: String? = nil

  init(
    id: ID,
    title: String,
    subtitle: String? = nil,
    systemImage: String? = nil,
    taskPriorityGlyph: TaskPriorityGlyph? = nil,
    color: HaruColors.Native? = nil,
    section: String? = nil,
    parentID: ID? = nil,
    keywords: [String] = [],
    isEnabled: Bool = true,
    disabledReason: String? = nil
  ) {
    self.id = id
    self.title = title
    self.subtitle = subtitle
    self.systemImage = systemImage
    self.taskPriorityGlyph = taskPriorityGlyph
    self.color = color
    self.section = section
    self.parentID = parentID
    self.keywords = keywords
    self.isEnabled = isEnabled
    self.disabledReason = disabledReason
  }
}

/// Pure selection session state that keeps keyboard highlight, pointer hover,
/// search query, and committed domain selection strictly separate.
struct HaruSelectionState<ID: Hashable>: Equatable {
  var query: String = ""
  var committedIDs: Set<ID> = []
  var highlightedID: ID? = nil
  var source: NavigationSource = .keyboard
  var isPresented: Bool = false

  init(
    query: String = "",
    committedIDs: Set<ID> = [],
    highlightedID: ID? = nil,
    isPresented: Bool = false
  ) {
    self.query = query
    self.committedIDs = committedIDs
    self.highlightedID = highlightedID
    self.isPresented = isPresented
  }

  /// Filters options against `query` using case- and diacritic-insensitive matching
  /// across title, subtitle, and keywords while preserving stable input ordering.
  func filteredOptions(from options: [HaruSelectionOption<ID>]) -> [HaruSelectionOption<ID>] {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return options }
    return options.filter { option in
      if option.title.localizedStandardContains(trimmed) { return true }
      if let subtitle = option.subtitle, subtitle.localizedStandardContains(trimmed) { return true }
      return option.keywords.contains { $0.localizedStandardContains(trimmed) }
    }
  }

  /// Ensures `highlightedID` points to a currently visible, enabled option.
  /// Preserves the existing highlight if still eligible; otherwise prefers the first
  /// committed visible option, then the first enabled visible option.
  mutating func reconcileHighlight(in visibleOptions: [HaruSelectionOption<ID>]) {
    source = .keyboard
    let enabled = visibleOptions.filter(\.isEnabled)
    guard !enabled.isEmpty else {
      highlightedID = nil
      return
    }
    if let current = highlightedID, enabled.contains(where: { $0.id == current }) {
      return
    }
    if let committed = enabled.first(where: { committedIDs.contains($0.id) }) {
      highlightedID = committed.id
      return
    }
    highlightedID = enabled.first?.id
  }

  /// Moves keyboard highlight by `delta` (+1 down, -1 up), skipping disabled options
  /// and wrapping cleanly at the boundaries of the enabled list.
  mutating func moveHighlight(by delta: Int, in visibleOptions: [HaruSelectionOption<ID>]) {
    source = .keyboard
    let enabled = visibleOptions.filter(\.isEnabled)
    guard !enabled.isEmpty else {
      highlightedID = nil
      return
    }
    guard let current = highlightedID,
      let index = enabled.firstIndex(where: { $0.id == current })
    else {
      highlightedID = delta >= 0 ? enabled.first?.id : enabled.last?.id
      return
    }
    let count = enabled.count
    let nextIndex = ((index + delta) % count + count) % count
    highlightedID = enabled[nextIndex].id
  }

  /// Jumps highlight to the first enabled option.
  mutating func highlightFirst(in visibleOptions: [HaruSelectionOption<ID>]) {
    source = .keyboard
    highlightedID = visibleOptions.first(where: \.isEnabled)?.id
  }

  /// Jumps highlight to the last enabled option.
  mutating func highlightLast(in visibleOptions: [HaruSelectionOption<ID>]) {
    source = .keyboard
    highlightedID = visibleOptions.last(where: \.isEnabled)?.id
  }

  /// Commits a single option if it exists and is enabled. Returns the committed ID.
  @discardableResult
  mutating func commitSingle(
    id: ID, in options: [HaruSelectionOption<ID>]
  ) -> ID? {
    guard let option = options.first(where: { $0.id == id && $0.isEnabled }) else {
      return nil
    }
    committedIDs = [option.id]
    highlightedID = option.id
    isPresented = false
    return option.id
  }

  /// Toggles an option in multi-select mode without dismissing the presentation.
  /// Returns the updated committed ID set if the option was enabled, or `nil` if ineligible.
  @discardableResult
  mutating func toggleMultiple(
    id: ID, in options: [HaruSelectionOption<ID>]
  ) -> Set<ID>? {
    guard options.contains(where: { $0.id == id && $0.isEnabled }) else {
      return nil
    }
    if committedIDs.contains(id) {
      committedIDs.remove(id)
    } else {
      committedIDs.insert(id)
    }
    highlightedID = id
    return committedIDs
  }

  /// Commits or toggles whichever option is currently highlighted.
  @discardableResult
  mutating func commitHighlighted(
    multiSelect: Bool, in visibleOptions: [HaruSelectionOption<ID>]
  ) -> ID? {
    guard let target = highlightedID else { return nil }
    if multiSelect {
      return toggleMultiple(id: target, in: visibleOptions) != nil ? target : nil
    } else {
      return commitSingle(id: target, in: visibleOptions)
    }
  }
}

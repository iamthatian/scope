import SwiftUI
#if os(macOS)
  import AppKit
#endif

// MARK: - Core Palette Architecture

enum PaletteMode: String, Identifiable, Equatable {
  case command
  case search

  var id: String { rawValue }

  var placeholder: String {
    switch self {
    case .command: "Search or type a command…"
    case .search: "Search…"
    }
  }

  var shortcutBadge: String {
    switch self {
    case .command: "⌘K"
    case .search: "⇧⌘F"
    }
  }
}

enum PaletteItemKind: Equatable, Sendable {
  case action
  case navigation
  case item
  case contentMatch
  case showAllSearch
}

struct PaletteItem: Identifiable {
  let id: String
  let title: String
  var subtitle: String? = nil
  var detail: String? = nil
  var icon: String? = nil
  var shortcut: String? = nil
  var isDestructive: Bool = false
  var kind: PaletteItemKind = .action
  var keywords: [String] = []
  var identifiers: [String] = []
  var isContextual: Bool = false
  let action: PaletteAction
  var splitAction: (() -> Void)? = nil

  var tooltip: HaruTooltipContent {
    HaruTooltipContent(title: title, description: subtitle ?? detail, shortcut: shortcut.map(HaruKeyboardShortcut.init(parsing:)))
  }
}

enum PaletteAction {
  case execute(() -> Void)
  case drillIn(PaletteStep)
}

struct PaletteSection: Identifiable {
  let id: String
  let title: String
  let items: [PaletteItem]
}

struct PaletteStep {
  enum Kind {
    case list((_ query: String) -> [PaletteSection])
    case prompt(submitLabel: String, initialValue: String = "", onSubmit: (String) -> Void)
  }

  let title: String
  let placeholder: String
  let kind: Kind

  static func list(
    title: String,
    placeholder: String,
    sections: @escaping (_ query: String) -> [PaletteSection]
  ) -> PaletteStep {
    PaletteStep(title: title, placeholder: placeholder, kind: .list(sections))
  }

  static func prompt(
    title: String,
    placeholder: String,
    submitLabel: String = "Create",
    initialValue: String = "",
    onSubmit: @escaping (String) -> Void
  ) -> PaletteStep {
    PaletteStep(
      title: title,
      placeholder: placeholder,
      kind: .prompt(submitLabel: submitLabel, initialValue: initialValue, onSubmit: onSubmit)
    )
  }
}

@MainActor
protocol CommandProvider {
  var placeholder: String { get }
  func sections(for query: String) -> [PaletteSection]
}

extension CommandProvider {
  var placeholder: String { "Search or type a command…" }
}

@MainActor
protocol SearchProvider {
  var placeholder: String { get }
  /// Synchronous instant lookup (recent items when query is empty; in-memory titles/groups when non-empty).
  func sections(for query: String) -> [PaletteSection]
  /// Asynchronous deep/full-text search (e.g., Rust-backed search index).
  func asyncSections(for query: String) async -> [PaletteSection]
  /// Optional action to expand full search results in the app's main content view.
  func showAllAction(for query: String) -> (() -> Void)?
}

extension SearchProvider {
  var placeholder: String { "Search…" }
  func asyncSections(for query: String) async -> [PaletteSection] { [] }
  func showAllAction(for query: String) -> (() -> Void)? { nil }
}

// MARK: - Matching & 6-Tier Ranking Engine

enum PaletteTextMatch: Equatable, Comparable {
  case exact
  case prefix
  case wordPrefix
  case substring
  case fuzzy(gapPenalty: Int)

  var score: Int {
    switch self {
    case .exact: return 0
    case .prefix: return 1
    case .wordPrefix: return 2
    case .substring: return 3
    case .fuzzy(let gapPenalty): return 10 + min(gapPenalty, 90)
    }
  }

  static func < (lhs: PaletteTextMatch, rhs: PaletteTextMatch) -> Bool {
    lhs.score < rhs.score
  }
}

enum PaletteMatcher {
  static func normalize(_ text: String) -> String {
    text
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
  }

  static func match(query rawQuery: String, candidate rawCandidate: String) -> PaletteTextMatch? {
    let query = normalize(rawQuery)
    guard !query.isEmpty else { return .exact }
    let candidate = normalize(rawCandidate)
    guard !candidate.isEmpty else { return nil }

    if candidate == query { return .exact }
    if candidate.hasPrefix(query) { return .prefix }

    let words = candidate.split { $0.isWhitespace || $0 == "-" || $0 == "_" || $0 == "/" }
    if words.contains(where: { $0.hasPrefix(query) }) {
      return .wordPrefix
    }

    if candidate.contains(query) {
      return .substring
    }

    // Fuzzy subsequence match for queries of length >= 2
    guard query.count >= 2 else { return nil }
    var searchStart = candidate.startIndex
    var lastMatchEnd: String.Index?
    var totalGap = 0
    var maxGap = 0

    for ch in query {
      guard let found = candidate[searchStart...].firstIndex(of: ch) else {
        return nil
      }
      if let prev = lastMatchEnd {
        let gap = candidate.distance(from: prev, to: found)
        totalGap += gap
        if gap > maxGap { maxGap = gap }
      }
      lastMatchEnd = candidate.index(after: found)
      searchStart = candidate.index(after: found)
    }

    // Reject overly scattered fuzzy matches
    let maxAllowedGap = max(6, query.count * 3)
    guard totalGap <= maxAllowedGap else { return nil }
    return .fuzzy(gapPenalty: totalGap)
  }

  static func matches(_ query: String, _ candidates: String...) -> Bool {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return true }
    return candidates.contains { match(query: trimmed, candidate: $0) != nil }
  }

  static func matches(_ query: String, candidates: [String]) -> Bool {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return true }
    return candidates.contains { match(query: trimmed, candidate: $0) != nil }
  }
}

struct PaletteRank: Comparable, Equatable {
  /// Priority ladder:
  /// 1 = Exact matching command
  /// 2 = Exact item title or identifier
  /// 3 = Relevant contextual command
  /// 4 = Fuzzy title and navigation matches
  /// 5 = Full-text content matches
  /// 6 = Show all search results
  let tier: Int
  let subscore: Int
  let order: Int

  static func < (lhs: PaletteRank, rhs: PaletteRank) -> Bool {
    if lhs.tier != rhs.tier { return lhs.tier < rhs.tier }
    if lhs.subscore != rhs.subscore { return lhs.subscore < rhs.subscore }
    return lhs.order < rhs.order
  }
}

enum PaletteRanker {
  static func rank(item: PaletteItem, query rawQuery: String, order: Int) -> PaletteRank {
    let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else {
      return PaletteRank(tier: 3, subscore: 0, order: order)
    }

    switch item.kind {
    case .showAllSearch:
      return PaletteRank(tier: 6, subscore: 0, order: order)

    case .contentMatch:
      return PaletteRank(tier: 5, subscore: 0, order: order)

    case .action:
      let titleMatch = PaletteMatcher.match(query: query, candidate: item.title)
      if titleMatch == .exact {
        return PaletteRank(tier: 1, subscore: 0, order: order)
      }
      let bestKeyword = item.keywords.compactMap { PaletteMatcher.match(query: query, candidate: $0) }.min()
      let contextualOffset = item.isContextual ? 0 : 10
      if let titleMatch {
        switch titleMatch {
        case .exact:
          return PaletteRank(tier: 1, subscore: 0, order: order)
        case .prefix, .wordPrefix, .substring:
          return PaletteRank(tier: 3, subscore: contextualOffset + titleMatch.score, order: order)
        case .fuzzy(let gap):
          return PaletteRank(tier: 4, subscore: 20 + contextualOffset + gap, order: order)
        }
      }
      if let bestKeyword {
        switch bestKeyword {
        case .exact, .prefix, .wordPrefix, .substring:
          return PaletteRank(tier: 3, subscore: contextualOffset + 4 + bestKeyword.score, order: order)
        case .fuzzy(let gap):
          return PaletteRank(tier: 4, subscore: 25 + contextualOffset + gap, order: order)
        }
      }
      return PaletteRank(tier: 4, subscore: 90, order: order)

    case .navigation:
      let titleMatch = PaletteMatcher.match(query: query, candidate: item.title)
      if titleMatch == .exact {
        return PaletteRank(tier: 1, subscore: 1, order: order)
      }
      let bestKeyword = item.keywords.compactMap { PaletteMatcher.match(query: query, candidate: $0) }.min()
      let best = [titleMatch, bestKeyword].compactMap { $0 }.min()
      return PaletteRank(tier: 4, subscore: (best?.score ?? 50) + 5, order: order)

    case .item:
      let titleMatch = PaletteMatcher.match(query: query, candidate: item.title)
      let idMatch = item.identifiers.compactMap { PaletteMatcher.match(query: query, candidate: $0) }.min()
      if titleMatch == .exact || idMatch == .exact {
        return PaletteRank(tier: 2, subscore: titleMatch == .exact ? 0 : 1, order: order)
      }
      let bestTitleOrID = [titleMatch, idMatch].compactMap { $0 }.min()
      if let bestTitleOrID {
        return PaletteRank(tier: 4, subscore: bestTitleOrID.score, order: order)
      }
      // Item returned without a title/identifier match (e.g. body/snippet match)
      return PaletteRank(tier: 5, subscore: 1, order: order)
    }
  }
}

enum PaletteMerger {
  static let showAllSectionID = "palette.footer"
  static let showAllItemID = "palette.showAllSearch"

  static func merge(
    mode: PaletteMode,
    query rawQuery: String,
    commandSections: [PaletteSection],
    syncSearchSections: [PaletteSection],
    asyncSearchSections: [PaletteSection],
    showAllAction: (() -> Void)?
  ) -> [PaletteSection] {
    let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)

    // Empty query:
    // State A for .command -> actions & navigation only (no recent items/clutter).
    // .search -> recent items only.
    if trimmed.isEmpty {
      switch mode {
      case .command:
        return commandSections.filter { !$0.items.isEmpty }
      case .search:
        return syncSearchSections.filter { !$0.items.isEmpty }
      }
    }

    // Non-empty query:
    // .command -> unified commands + navigation + content (State B & State C).
    // .search -> content only, without commands.
    let activeCommands = mode == .command ? commandSections.filter { !$0.items.isEmpty } : []
    let hasCommands = !activeCommands.isEmpty

    // Merge sync + async search sections, deduplicating items by id (preserving richer snippet/title match).
    var mergedSections: [PaletteSection] = []
    var sectionIndexByID: [String: Int] = [:]
    var seenItemLocation: [String: (sectionIndex: Int, itemIndex: Int)] = [:]

    func ingest(_ incoming: [PaletteSection]) {
      for section in incoming where !section.items.isEmpty {
        let secIdx: Int
        if let existing = sectionIndexByID[section.id] {
          secIdx = existing
        } else {
          secIdx = mergedSections.count
          sectionIndexByID[section.id] = secIdx
          mergedSections.append(PaletteSection(id: section.id, title: section.title, items: []))
        }
        for item in section.items {
          if let existingLoc = seenItemLocation[item.id] {
            // Upgrade existing item's subtitle if the incoming async result provides a snippet
            let existingItem = mergedSections[existingLoc.sectionIndex].items[existingLoc.itemIndex]
            if (existingItem.subtitle == nil || existingItem.subtitle?.isEmpty == true),
              let newSubtitle = item.subtitle, !newSubtitle.isEmpty
            {
              var updated = existingItem
              updated.subtitle = newSubtitle
              var itemsCopy = mergedSections[existingLoc.sectionIndex].items
              itemsCopy[existingLoc.itemIndex] = updated
              mergedSections[existingLoc.sectionIndex] = PaletteSection(
                id: mergedSections[existingLoc.sectionIndex].id,
                title: mergedSections[existingLoc.sectionIndex].title,
                items: itemsCopy
              )
            }
            continue
          }
          var itemsCopy = mergedSections[secIdx].items
          seenItemLocation[item.id] = (secIdx, itemsCopy.count)
          itemsCopy.append(item)
          mergedSections[secIdx] = PaletteSection(
            id: mergedSections[secIdx].id, title: mergedSections[secIdx].title, items: itemsCopy)
        }
      }
    }

    ingest(activeCommands)
    ingest(syncSearchSections)
    ingest(asyncSearchSections)

    // Rank items within each section and rank sections by their best item.
    var orderCounter = 0
    struct RankedSection {
      let section: PaletteSection
      let bestRank: PaletteRank
      let originalIndex: Int
    }

    var rankedSections: [RankedSection] = []
    for (secOffset, section) in mergedSections.enumerated() where !section.items.isEmpty {
      let rankedItems = section.items.map { item -> (PaletteItem, PaletteRank) in
        defer { orderCounter += 1 }
        return (item, PaletteRanker.rank(item: item, query: trimmed, order: orderCounter))
      }
      .sorted { $0.1 < $1.1 }

      if let best = rankedItems.first?.1 {
        rankedSections.append(
          RankedSection(
            section: PaletteSection(
              id: section.id,
              title: section.title,
              items: rankedItems.map(\.0)
            ),
            bestRank: best,
            originalIndex: secOffset
          )
        )
      }
    }

    rankedSections.sort { lhs, rhs in
      if lhs.bestRank != rhs.bestRank { return lhs.bestRank < rhs.bestRank }
      return lhs.originalIndex < rhs.originalIndex
    }

    var finalSections = rankedSections.map(\.section)

    // Tier 6: "Search all content for …" / "Show all search results"
    if let showAllAction {
      let label = hasCommands
        ? "Search all content for “\(trimmed)”"
        : "Show all search results"
      let footerItem = PaletteItem(
        id: showAllItemID,
        title: label,
        icon: "magnifyingglass",
        kind: .showAllSearch,
        action: .execute(showAllAction)
      )
      finalSections.append(PaletteSection(id: showAllSectionID, title: "", items: [footerItem]))
    }

    return finalSections
  }
}

// MARK: - Stable Keyboard Selection State

struct PaletteSelectionState: Equatable {
  var selectedID: String?
  var userMovedSelection: Bool = false
  var source: NavigationSource = .keyboard

  mutating func reset(for items: [PaletteItem]) {
    source = .keyboard
    userMovedSelection = false
    selectedID = items.first?.id
  }

  mutating func move(by delta: Int, in items: [PaletteItem]) {
    guard !items.isEmpty else {
      selectedID = nil
      return
    }
    source = .keyboard
    userMovedSelection = true
    let currentIndex = selectedID.flatMap { id in items.firstIndex { $0.id == id } } ?? 0
    let nextIndex = (currentIndex + delta + items.count) % items.count
    selectedID = items[nextIndex].id
  }

  mutating func hover(_ id: String) {
    guard source != .pointer || selectedID != id else { return }
    source = .pointer
    userMovedSelection = true
    if selectedID != id {
      selectedID = id
    }
  }

  mutating func reconcileAfterAsyncUpdate(items: [PaletteItem]) {
    guard !items.isEmpty else {
      selectedID = nil
      return
    }
    if let currentID = selectedID,
      let currentItem = items.first(where: { $0.id == currentID })
    {
      if !userMovedSelection,
        currentItem.kind == .showAllSearch,
        let firstReal = items.first(where: { $0.kind != .showAllSearch })
      {
        selectedID = firstReal.id
      }
      return
    }
    selectedID = items.first?.id
  }
}

// MARK: - Shared PaletteView

struct PaletteView: View {
  let mode: PaletteMode
  let commandProvider: any CommandProvider
  let searchProvider: any SearchProvider
  let dismiss: () -> Void

  @SwiftUI.State private var query = ""
  @SwiftUI.State private var stepStack: [PaletteStep] = []
  @SwiftUI.State private var resultRevision = 0
  @SwiftUI.State private var displayedSections: [PaletteSection] = []
  @SwiftUI.State private var selection = PaletteSelectionState()
  @SwiftUI.State private var focusNonce = 0
  @SwiftUI.State private var asyncSearchTask: Task<Void, Never>?
  #if os(iOS)
    @SwiftUI.State private var searchPresented = false
  #endif

  @Environment(\.displayScale) private var displayScale
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var activeStep: PaletteStep? { stepStack.last }

  private var currentPlaceholder: String {
    if let activeStep { return activeStep.placeholder }
    switch mode {
    case .command: return commandProvider.placeholder
    case .search: return searchProvider.placeholder
    }
  }

  private var flatItems: [PaletteItem] {
    displayedSections.flatMap(\.items)
  }

  private var isPromptStep: Bool {
    if case .prompt = activeStep?.kind { return true }
    return false
  }

  private var hasCommandResults: Bool {
    displayedSections.contains { section in
      section.items.contains { $0.kind == .action || $0.kind == .navigation }
    }
  }

  private var leadingIconName: String {
    if activeStep != nil {
      return isPromptStep ? "pencil" : "magnifyingglass"
    }
    if mode == .search {
      return "magnifyingglass"
    }
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmed.isEmpty && !hasCommandResults {
      return "magnifyingglass"
    }
    return "command"
  }

  var body: some View {
    #if os(macOS)
      macBody
    #else
      iosBody
    #endif
  }

  // MARK: - Result Loading (Sync + Async)

  private func reloadResults() {
    resultRevision &+= 1
    asyncSearchTask?.cancel()
    asyncSearchTask = nil

    if let activeStep {
      switch activeStep.kind {
      case .list(let builder):
        displayedSections = builder(query).filter { !$0.items.isEmpty }
      case .prompt:
        displayedSections = []
      }
      selection.reset(for: flatItems)
      return
    }

    let currentQuery = query
    let trimmed = currentQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    let cmdSections = mode == .command ? commandProvider.sections(for: currentQuery) : []
    let syncSearch = (mode == .search || !trimmed.isEmpty) ? searchProvider.sections(for: currentQuery) : []
    let showAll = trimmed.isEmpty ? nil : searchProvider.showAllAction(for: trimmed)

    displayedSections = PaletteMerger.merge(
      mode: mode,
      query: currentQuery,
      commandSections: cmdSections,
      syncSearchSections: syncSearch,
      asyncSearchSections: [],
      showAllAction: showAll
    )
    selection.reset(for: flatItems)

    guard !trimmed.isEmpty else { return }

    let capturedMode = mode
    let provider = searchProvider
    asyncSearchTask = Task {
      try? await Task.sleep(nanoseconds: 45_000_000)
      guard !Task.isCancelled else { return }
      let asyncSections = await provider.asyncSections(for: currentQuery)
      guard !Task.isCancelled, self.query == currentQuery, self.activeStep == nil,
        self.mode == capturedMode
      else { return }

      let merged = PaletteMerger.merge(
        mode: capturedMode,
        query: currentQuery,
        commandSections: cmdSections,
        syncSearchSections: syncSearch,
        asyncSearchSections: asyncSections,
        showAllAction: showAll
      )
      self.resultRevision &+= 1
      self.displayedSections = merged
      self.selection.reconcileAfterAsyncUpdate(items: merged.flatMap(\.items))
    }
  }

  // MARK: - Activation & Navigation

  private func moveSelection(_ delta: Int) {
    selection.move(by: delta, in: flatItems)
  }

  private func activateCurrent(inSplit: Bool = false) {
    if let activeStep, case .prompt(_, _, let onSubmit) = activeStep.kind {
      let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { return }
      dismiss()
      DispatchQueue.main.async { onSubmit(trimmed) }
      return
    }
    let items = flatItems
    guard !items.isEmpty else { return }
    let target = selection.selectedID.flatMap { id in items.first { $0.id == id } } ?? items[0]
    if inSplit, let splitAction = target.splitAction {
      asyncSearchTask?.cancel()
      dismiss()
      DispatchQueue.main.async { splitAction() }
      return
    }
    activate(target)
  }

  private func activate(_ item: PaletteItem) {
    switch item.action {
    case .execute(let run):
      asyncSearchTask?.cancel()
      dismiss()
      DispatchQueue.main.async { run() }
    case .drillIn(let step):
      asyncSearchTask?.cancel()
      stepStack.append(step)
      if case .prompt(_, let initial, _) = step.kind {
        query = initial
      } else {
        query = ""
      }
      focusNonce += 1
      reloadResults()
    }
  }

  private func handleEscape() {
    if !stepStack.isEmpty {
      stepStack.removeLast()
      query = ""
      focusNonce += 1
      reloadResults()
    } else {
      asyncSearchTask?.cancel()
      dismiss()
    }
  }

  // MARK: - macOS Floating Panel

  #if os(macOS)
    private var macBody: some View {
      let sections = displayedSections
      let items = flatItems
      let pixelWidth = 1.0 / max(1.0, displayScale)

      return VStack(spacing: 0) {
        if let activeStep {
          HStack(spacing: 8) {
            Button {
              handleEscape()
            } label: {
              Image(systemName: "chevron.left")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .haruTooltip(String(localized: "Back"))
            .accessibilityLabel("Back")

            Text(activeStep.title)
              .font(.system(size: 12, weight: .medium))
              .foregroundStyle(.secondary)
              .lineLimit(1)

            Spacer(minLength: 8)

            keycap("Esc")
          }
          .padding(.horizontal, 16)
          .padding(.top, 10)
          .padding(.bottom, 4)
        }

        // Fixed 52 pt input bar
        HStack(spacing: 10) {
          Image(systemName: leadingIconName)
            .font(.system(size: 15, weight: .regular))
            .foregroundStyle(.secondary)
            .frame(width: 18)

          PaletteSearchField(
            text: $query,
            placeholder: currentPlaceholder,
            focusNonce: focusNonce,
            onMoveUp: { moveSelection(-1) },
            onMoveDown: { moveSelection(1) },
            onSubmit: { activateCurrent(inSplit: false) },
            onSubmitInSplit: { activateCurrent(inSplit: true) },
            onEscape: handleEscape
          )
          .frame(maxWidth: .infinity)

          if !query.isEmpty {
            Button {
              query = ""
            } label: {
              Image(systemName: "xmark.circle.fill")
                .font(.system(size: 13))
                .foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
            .haruTooltip(String(localized: "Clear"))
            .accessibilityLabel("Clear")
          }

          if let activeStep, case .prompt(let submitLabel, _, _) = activeStep.kind {
            HaruButton(verbatim: submitLabel, action: { activateCurrent(inSplit: false) })
              .buttonStyle(.borderedProminent)
              .controlSize(.small)
              .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          } else if activeStep == nil {
            keycap(mode.shortcutBadge)
          }
        }
        .padding(.horizontal, 16)
        .frame(height: 52)

        if !isPromptStep {
          Divider().opacity(0.6)

          if items.isEmpty {
            HStack {
              Text(emptyMessage)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
              Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 18)
          } else {
            PaletteTable(sections: sections, revision: resultRevision, selection: selection,
              activate: activate, hover: { id in
                if selection.source != .pointer || selection.selectedID != id { selection.hover(id) }
              })
            .frame(maxHeight: 388)
            .fixedSize(horizontal: false, vertical: true)
          }
        }
      }
      .frame(width: 600)
      .background {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
          .fill(.thickMaterial)
          .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
              .fill(Paper().opacity(0.76))
          }
      }
      .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
      .overlay {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
          .strokeBorder(HaruColors.primaryTone(opacity: 0.14), lineWidth: pixelWidth)
      }
      .shadow(color: HaruColors.blackOverlay(opacity: 0.18), radius: 26, x: 0, y: 12)
      .shadow(color: HaruColors.blackOverlay(opacity: 0.06), radius: 4, x: 0, y: 1)
      .onAppear {
        reloadResults()
      }
      .onDisappear {
        asyncSearchTask?.cancel()
      }
      .onChange(of: query) { _, _ in
        reloadResults()
      }
      .onChange(of: mode) { _, _ in
        stepStack.removeAll()
        query = ""
        focusNonce += 1
        reloadResults()
      }
    }

    private func keycap(_ text: String) -> some View {
      HaruShortcutLabel(parsing: text)
    }
  #endif

  // MARK: - iOS Native Searchable Sheet

  #if os(iOS)
    private var iosBody: some View {
      NavigationStack {
        Group {
          if let activeStep, case .prompt(let submitLabel, _, _) = activeStep.kind {
            Form {
              Section {
                TextField(activeStep.placeholder, text: $query)
                  .submitLabel(.done)
                  .onSubmit { activateCurrent(inSplit: false) }
              }
              Section {
                HaruButton(verbatim: submitLabel, action: { activateCurrent(inSplit: false) })
                  .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
              }
            }
          } else {
            let sections = displayedSections
            Group {
              if sections.isEmpty {
                ContentUnavailableView(emptyMessage, systemImage: leadingIconName)
              } else {
                PaletteTable(sections: sections, revision: resultRevision, activate: activate)
              }
            }
            .searchable(
              text: $query,
              isPresented: $searchPresented,
              placement: .navigationBarDrawer(displayMode: .always),
              prompt: currentPlaceholder
            )
            .onSubmit(of: .search) {
              activateCurrent()
            }
          }
        }
        .navigationTitle(activeStep?.title ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          if !stepStack.isEmpty {
            ToolbarItem(placement: .topBarLeading) {
              HaruButton("Back") { handleEscape() }
            }
          }
          ToolbarItem(placement: .cancellationAction) {
            HaruButton("Done") { dismiss() }
          }
        }
      }
      .onAppear {
        reloadResults()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
          searchPresented = true
        }
      }
      .onDisappear {
        asyncSearchTask?.cancel()
      }
      .onChange(of: query) { _, _ in
        reloadResults()
      }
      .onChange(of: focusNonce) { _, _ in
        if !isPromptStep {
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            searchPresented = true
          }
        }
      }
    }

  #endif

  private var emptyMessage: String {
    if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      return mode == .search ? "No recent items" : "No available commands"
    }
    return "No matching results"
  }
}

// MARK: - macOS NSTextField with Korean IME Composition Support

#if os(macOS)
  private struct PaletteSearchField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let focusNonce: Int
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onSubmit: () -> Void
    let onSubmitInSplit: () -> Void
    let onEscape: () -> Void

    func makeCoordinator() -> Coordinator {
      Coordinator(self)
    }

    func makeNSView(context: Context) -> NSTextField {
      let field = NSTextField(string: text)
      field.delegate = context.coordinator
      field.isBordered = false
      field.isBezeled = false
      field.drawsBackground = false
      field.focusRingType = .none
      field.font = .systemFont(ofSize: 16, weight: .regular)
      field.textColor = .labelColor
      field.placeholderString = placeholder
      field.lineBreakMode = .byTruncatingTail
      field.usesSingleLineMode = true
      field.cell?.isScrollable = true
      field.cell?.wraps = false
      context.coordinator.lastFocusNonce = focusNonce
      DispatchQueue.main.async {
        field.window?.makeFirstResponder(field)
      }
      return field
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
      context.coordinator.parent = self
      if nsView.placeholderString != placeholder {
        nsView.placeholderString = placeholder
      }
      let editor = nsView.currentEditor() as? NSTextView
      let composing = editor?.hasMarkedText() == true
      if !composing && nsView.stringValue != text {
        nsView.stringValue = text
      }
      if context.coordinator.lastFocusNonce != focusNonce {
        context.coordinator.lastFocusNonce = focusNonce
        DispatchQueue.main.async {
          nsView.window?.makeFirstResponder(nsView)
          nsView.currentEditor()?.selectedRange = NSRange(
            location: (nsView.stringValue as NSString).length, length: 0)
        }
      }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
      var parent: PaletteSearchField
      var lastFocusNonce: Int = -1

      init(_ parent: PaletteSearchField) {
        self.parent = parent
      }

      func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSTextField else { return }
        if parent.text != field.stringValue {
          parent.text = field.stringValue
        }
      }

      func control(
        _ control: NSControl,
        textView: NSTextView,
        doCommandBy commandSelector: Selector
      ) -> Bool {
        // Never intercept Return, Escape, or arrows while Korean/CJK IME is composing.
        if textView.hasMarkedText() {
          return false
        }
        switch commandSelector {
        case #selector(NSResponder.moveUp(_:)):
          parent.onMoveUp()
          return true
        case #selector(NSResponder.moveDown(_:)):
          parent.onMoveDown()
          return true
        case #selector(NSResponder.insertNewline(_:)),
          #selector(NSResponder.insertLineBreak(_:)):
          let flags = NSApp.currentEvent?.modifierFlags.intersection(.deviceIndependentFlagsMask) ?? []
          if flags.contains(.command) {
            parent.onSubmitInSplit()
          } else {
            parent.onSubmit()
          }
          return true
        case #selector(NSResponder.cancelOperation(_:)):
          parent.onEscape()
          return true
        default:
          return false
        }
      }
    }
  }
#endif

// MARK: - Platform Presentation Host

struct PaletteHostModifier: ViewModifier {
  @Binding var mode: PaletteMode?
  let commandProvider: () -> any CommandProvider
  let searchProvider: () -> any SearchProvider
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func body(content: Content) -> some View {
    #if os(macOS)
      content
        .overlay {
          if let activeMode = mode {
            ZStack(alignment: .top) {
              HaruColors.blackOverlay(opacity: 0.04)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                  withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
                    mode = nil
                  }
                }

              PaletteView(
                mode: activeMode,
                commandProvider: commandProvider(),
                searchProvider: searchProvider(),
                dismiss: {
                  withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
                    mode = nil
                  }
                }
              )
              .padding(.top, 76)
              .padding(.horizontal, 24)
              .transition(
                reduceMotion
                  ? .opacity
                  : .opacity.combined(with: .offset(y: -8))
              )
            }
            .zIndex(1000)
          }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: mode)
    #else
      content
        .sheet(item: $mode) { activeMode in
          PaletteView(
            mode: activeMode,
            commandProvider: commandProvider(),
            searchProvider: searchProvider(),
            dismiss: { mode = nil }
          ).haruTooltipHost()
        }
    #endif
  }
}

extension View {
  func paletteHost(
    mode: Binding<PaletteMode?>,
    commandProvider: @escaping () -> any CommandProvider,
    searchProvider: @escaping () -> any SearchProvider
  ) -> some View {
    modifier(
      PaletteHostModifier(
        mode: mode,
        commandProvider: commandProvider,
        searchProvider: searchProvider
      )
    )
  }
}

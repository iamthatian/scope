import Foundation
#if os(macOS)
  import AppKit
#else
  import UIKit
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
  var taskPriorityGlyph: TaskPriorityGlyph? = nil
  var shortcut: String? = nil
  var isDestructive: Bool = false
  var kind: PaletteItemKind = .action
  var keywords: [String] = []
  var identifiers: [String] = []
  var isContextual: Bool = false
  let action: PaletteAction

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

// MARK: - Native PaletteView

#if os(macOS)
  /// Layout-bearing container whose coordinate system stays top-down so manual
  /// frame math matches the palette's visual order. `isFlipped` is not inherited
  /// from a superview.
  private final class PaletteFlippedView: NSView {
    override var isFlipped: Bool { true }
  }

  /// Full-bounds decorative chrome that must not intercept clicks intended for the
  /// input field, buttons, or result rows beneath it.
  private final class PaletteOverlayView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }

  private final class PaletteKeycapView: NSView {
    override var isFlipped: Bool { true }
    private var tokens: [String] = []
    private var cachedWidth: CGFloat = 0

    init(shortcut: String) {
      super.init(frame: .zero)
      wantsLayer = true
      set(shortcut: shortcut)
    }
    required init?(coder: NSCoder) { nil }

    func set(shortcut: String) {
      let shortcut = HaruKeyboardShortcut(parsing: shortcut)
      tokens = shortcut.tokens
      setAccessibilityElement(true)
      setAccessibilityRole(.staticText)
      setAccessibilityLabel(shortcut.accessibilityDescription)
      var total: CGFloat = 0
      for (index, token) in tokens.enumerated() {
        let joiner = token.lowercased() == "then" || token == "/"
        let attrs: [NSAttributedString.Key: Any] = [
          .font: NSFont.systemFont(ofSize: joiner ? 10.5 : 11, weight: joiner ? .regular : .medium)
        ]
        let textW = (token as NSString).size(withAttributes: attrs).width
        total += joiner ? textW + 2 : max(18, textW + (token.count == 1 ? 9 : 11))
        if index + 1 < tokens.count { total += 2 }
      }
      cachedWidth = ceil(total)
      invalidateIntrinsicContentSize()
      needsDisplay = true
    }

    override var intrinsicContentSize: NSSize {
      NSSize(width: cachedWidth, height: 17)
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
      let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
      var x: CGFloat = 0
      for token in tokens {
        let joiner = token.lowercased() == "then" || token == "/"
        let color = joiner ? HaruColors.textTertiary : HaruColors.textSecondary
        let title = NSAttributedString(
          string: token,
          attributes: [
            .font: NSFont.systemFont(ofSize: joiner ? 10.5 : 11, weight: joiner ? .regular : .medium),
            .foregroundColor: color
          ]
        )
        let size = title.size()
        let width = joiner ? size.width + 2 : max(18, size.width + (token.count == 1 ? 9 : 11))
        if !joiner {
          let rect = CGRect(x: x, y: (bounds.height - 17) / 2, width: width, height: 17).insetBy(dx: 0.4, dy: 0.4)
          let path = NSBezierPath(roundedRect: rect, xRadius: 3.5, yRadius: 3.5)
          HaruColors.surfaceKeycap.setFill()
          path.fill()
          path.lineWidth = contrast ? 1 : 0.75
          (contrast ? HaruColors.borderStrong : HaruColors.borderSubtle).setStroke()
          path.stroke()
        }
        title.draw(at: NSPoint(x: x + (width - size.width) / 2, y: (bounds.height - size.height) / 2))
        x += width + 2
      }
    }
  }

  private final class PaletteInputField: NSTextField, NSTextFieldDelegate {
    var onTextChanged: ((String) -> Void)?
    var onMoveUp: (() -> Void)?
    var onMoveDown: (() -> Void)?
    var onSubmit: (() -> Void)?
    var onEscape: (() -> Void)?

    override init(frame frameRect: NSRect) {
      super.init(frame: frameRect)
      isBordered = false
      isBezeled = false
      drawsBackground = false
      focusRingType = .none
      font = .systemFont(ofSize: 16, weight: .regular)
      textColor = .labelColor
      lineBreakMode = .byTruncatingTail
      usesSingleLineMode = true
      cell?.isScrollable = true
      cell?.wraps = false
      delegate = self
    }
    required init?(coder: NSCoder) { nil }

    func controlTextDidChange(_ obj: Notification) {
      onTextChanged?(stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
      // Never intercept Return, Escape, or arrows while Korean/CJK IME is composing.
      if textView.hasMarkedText() { return false }
      switch commandSelector {
      case #selector(NSResponder.moveUp(_:)):
        onMoveUp?()
        return true
      case #selector(NSResponder.moveDown(_:)):
        onMoveDown?()
        return true
      case #selector(NSResponder.insertNewline(_:)),
        #selector(NSResponder.insertLineBreak(_:)):
        onSubmit?()
        return true
      case #selector(NSResponder.cancelOperation(_:)):
        onEscape?()
        return true
      default:
        return false
      }
    }
  }

  private final class PalettePanelView: NSView {
    override var isFlipped: Bool { true }
    let clipView = PaletteFlippedView()
    let material = NSVisualEffectView()
    let tintOverlay = PaletteOverlayView()
    let borderOverlay = PaletteOverlayView()
    let stepHeader = PaletteFlippedView()
    let inputBar = PaletteFlippedView()
    let divider = NSView()
    var onLayout: (() -> Void)?

    override init(frame frameRect: NSRect) {
      super.init(frame: frameRect)
      wantsLayer = true
      layer?.masksToBounds = false
      layer?.shadowColor = NSColor.black.cgColor
      layer?.shadowOpacity = 0.18
      layer?.shadowRadius = 26
      // Flipped backing layers use top-down geometry, so a positive height casts the
      // shadow downward to match the pre-migration palette.
      layer?.shadowOffset = CGSize(width: 0, height: 12)

      clipView.wantsLayer = true
      clipView.layer?.cornerRadius = 14
      clipView.layer?.cornerCurve = .continuous
      clipView.layer?.masksToBounds = true
      addSubview(clipView)

      material.material = .popover
      material.blendingMode = .withinWindow
      material.state = .active
      clipView.addSubview(material)

      tintOverlay.wantsLayer = true
      clipView.addSubview(tintOverlay)

      divider.wantsLayer = true
      clipView.addSubview(divider)

      clipView.addSubview(stepHeader)
      clipView.addSubview(inputBar)

      borderOverlay.wantsLayer = true
      borderOverlay.layer?.cornerRadius = 14
      borderOverlay.layer?.cornerCurve = .continuous
      clipView.addSubview(borderOverlay)
      updateAppearance()
    }
    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      updateAppearance()
    }

    func updateAppearance() {
      let scale = max(1.0, window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0)
      effectiveAppearance.performAsCurrentDrawingAppearance {
        tintOverlay.layer?.backgroundColor = HaruColors.surfaceBase.withAlphaComponent(0.76).cgColor
        borderOverlay.layer?.borderWidth = 1.0 / scale
        borderOverlay.layer?.borderColor = HaruColors.primaryTone(opacity: 0.14).cgColor
        divider.layer?.backgroundColor = HaruColors.divider.withAlphaComponent(0.6).cgColor
      }
    }

    override func layout() {
      super.layout()
      clipView.frame = bounds
      material.frame = bounds
      tintOverlay.frame = bounds
      borderOverlay.frame = bounds
      onLayout?()
    }
  }

  @MainActor
  final class PaletteView: NSViewController {
    let mode: PaletteMode
    let commandProvider: any CommandProvider
    let searchProvider: any SearchProvider
    let close: () -> Void

    private var query = ""
    private var stepStack: [PaletteStep] = []
    private var resultRevision = 0
    private var displayedSections: [PaletteSection] = []
    private var selection = PaletteSelectionState()
    private var asyncSearchTask: Task<Void, Never>?

    private let panel = PalettePanelView()
    private let backButton = HaruTooltipNSButton(frame: .zero)
    private let stepTitleLabel = NSTextField(labelWithString: "")
    private let escKeycap = PaletteKeycapView(shortcut: "Esc")
    private let leadingIcon = NSImageView()
    private let inputField = PaletteInputField()
    private let clearButton = HaruTooltipNSButton(frame: .zero)
    private let submitButton = NSButton(title: "", target: nil, action: nil)
    private let modeKeycap: PaletteKeycapView
    private let emptyLabel = NSTextField(labelWithString: "")
    private let table = PaletteTable()

    init(
      mode: PaletteMode,
      commandProvider: any CommandProvider,
      searchProvider: any SearchProvider,
      close: @escaping () -> Void
    ) {
      self.mode = mode
      self.commandProvider = commandProvider
      self.searchProvider = searchProvider
      self.close = close
      self.modeKeycap = PaletteKeycapView(shortcut: mode.shortcutBadge)
      super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    deinit {
      asyncSearchTask?.cancel()
    }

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

    private var emptyMessage: String {
      if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        return mode == .search ? "No recent items" : "No available commands"
      }
      return "No matching results"
    }

    override func loadView() {
      view = panel

      backButton.isBordered = false
      backButton.image = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Back")?
        .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
      backButton.contentTintColor = .secondaryLabelColor
      backButton.target = self
      backButton.action = #selector(handleBackClick)
      backButton.haruTip = HaruTooltipContent(title: String(localized: "Back"))
      backButton.setAccessibilityLabel("Back")
      panel.stepHeader.addSubview(backButton)

      stepTitleLabel.font = .systemFont(ofSize: 12, weight: .medium)
      stepTitleLabel.textColor = .secondaryLabelColor
      stepTitleLabel.lineBreakMode = .byTruncatingTail
      panel.stepHeader.addSubview(stepTitleLabel)
      panel.stepHeader.addSubview(escKeycap)

      leadingIcon.contentTintColor = .secondaryLabelColor
      panel.inputBar.addSubview(leadingIcon)

      inputField.onTextChanged = { [weak self] text in
        guard let self else { return }
        if self.query != text {
          self.query = text
          self.reloadResults()
        }
      }
      inputField.onMoveUp = { [weak self] in self?.moveSelection(-1) }
      inputField.onMoveDown = { [weak self] in self?.moveSelection(1) }
      inputField.onSubmit = { [weak self] in self?.activateCurrent() }
      inputField.onEscape = { [weak self] in self?.handleEscape() }
      panel.inputBar.addSubview(inputField)

      clearButton.isBordered = false
      clearButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Clear")?
        .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
      clearButton.contentTintColor = .tertiaryLabelColor
      clearButton.target = self
      clearButton.action = #selector(handleClearClick)
      clearButton.haruTip = HaruTooltipContent(title: String(localized: "Clear"))
      clearButton.setAccessibilityLabel("Clear")
      panel.inputBar.addSubview(clearButton)

      submitButton.bezelStyle = .rounded
      submitButton.controlSize = .small
      submitButton.bezelColor = .controlAccentColor
      submitButton.contentTintColor = HaruColors.onPrimaryAction
      submitButton.target = self
      submitButton.action = #selector(handleSubmitClick)
      panel.inputBar.addSubview(submitButton)

      panel.inputBar.addSubview(modeKeycap)

      emptyLabel.font = .systemFont(ofSize: 13, weight: .regular)
      emptyLabel.textColor = .secondaryLabelColor
      panel.clipView.addSubview(emptyLabel)

      table.activate = { [weak self] item in self?.activate(item) }
      table.hover = { [weak self] id in
        guard let self else { return }
        if self.selection.source != .pointer || self.selection.selectedID != id {
          self.selection.hover(id)
          self.syncTable()
        }
      }
      panel.clipView.addSubview(table)
      panel.clipView.addSubview(panel.borderOverlay, positioned: .above, relativeTo: nil)

      panel.onLayout = { [weak self] in self?.layoutSubviews() }
      reloadResults()
    }

    override func viewDidAppear() {
      super.viewDidAppear()
      panel.updateAppearance()
      focusInput(moveToEnd: false)
    }

    override func viewWillDisappear() {
      super.viewWillDisappear()
      asyncSearchTask?.cancel()
    }

    override func cancelOperation(_ sender: Any?) {
      handleEscape()
    }

    @objc private func handleBackClick() { handleEscape() }
    @objc private func handleClearClick() {
      query = ""
      inputField.stringValue = ""
      reloadResults()
      focusInput(moveToEnd: true)
    }
    @objc private func handleSubmitClick() { activateCurrent() }

    private func focusInput(moveToEnd: Bool) {
      DispatchQueue.main.async { [weak self] in
        guard let self, let window = self.inputField.window else { return }
        window.makeFirstResponder(self.inputField)
        if moveToEnd {
          self.inputField.currentEditor()?.selectedRange = NSRange(
            location: (self.inputField.stringValue as NSString).length,
            length: 0
          )
        }
      }
    }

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
        syncUI()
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
      syncUI()

      guard !trimmed.isEmpty else { return }

      let capturedMode = mode
      let provider = searchProvider
      asyncSearchTask = Task { [weak self] in
        try? await Task.sleep(nanoseconds: 45_000_000)
        guard !Task.isCancelled else { return }
        let asyncSections = await provider.asyncSections(for: currentQuery)
        guard let self, !Task.isCancelled, self.query == currentQuery, self.activeStep == nil,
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
        self.syncUI()
      }
    }

    private func syncTable() {
      table.update(sections: displayedSections, revision: resultRevision, selection: selection)
    }

    private func syncUI() {
      panel.stepHeader.isHidden = activeStep == nil
      stepTitleLabel.stringValue = activeStep?.title ?? ""

      leadingIcon.image = NSImage(systemSymbolName: leadingIconName, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 15, weight: .regular))
      inputField.placeholderString = currentPlaceholder
      inputField.setAccessibilityLabel(currentPlaceholder)
      let composing = (inputField.currentEditor() as? NSTextView)?.hasMarkedText() == true
      if !composing && inputField.stringValue != query {
        inputField.stringValue = query
      }

      clearButton.isHidden = query.isEmpty
      if let activeStep, case .prompt(let submitLabel, _, _) = activeStep.kind {
        submitButton.title = submitLabel
        submitButton.isHidden = false
        submitButton.isEnabled = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        modeKeycap.isHidden = true
      } else {
        submitButton.isHidden = true
        modeKeycap.isHidden = activeStep != nil
      }

      let prompt = isPromptStep
      let items = flatItems
      panel.divider.isHidden = prompt
      emptyLabel.stringValue = emptyMessage
      emptyLabel.isHidden = prompt || !items.isEmpty
      table.isHidden = prompt || items.isEmpty
      if !prompt && !items.isEmpty {
        syncTable()
      }

      let headerH: CGFloat = activeStep != nil ? 30 : 0
      let inputH: CGFloat = 52
      let bodyH: CGFloat
      if prompt {
        bodyH = 0
      } else if items.isEmpty {
        bodyH = 1 + 52
      } else {
        bodyH = 1 + table.preferredHeight(max: 388)
      }
      let nextSize = CGSize(width: 600, height: headerH + inputH + bodyH)
      if preferredContentSize != nextSize {
        preferredContentSize = nextSize
        panel.superview?.needsLayout = true
      }
      panel.needsLayout = true
    }

    private func layoutSubviews() {
      let w = panel.bounds.width
      var y: CGFloat = 0

      if !panel.stepHeader.isHidden {
        panel.stepHeader.frame = CGRect(x: 0, y: y, width: w, height: 30)
        backButton.frame = CGRect(x: 16, y: 8, width: 18, height: 18)
        let escW = escKeycap.intrinsicContentSize.width
        escKeycap.frame = CGRect(x: w - 16 - escW, y: 9, width: escW, height: 17)
        stepTitleLabel.frame = CGRect(x: 40, y: 9, width: max(0, escKeycap.frame.minX - 48), height: 16)
        y += 30
      }

      panel.inputBar.frame = CGRect(x: 0, y: y, width: w, height: 52)
      leadingIcon.frame = CGRect(x: 16, y: 17, width: 18, height: 18)

      var rightX = w - 16
      if !submitButton.isHidden {
        let size = submitButton.intrinsicContentSize
        let bw = max(60, ceil(size.width) + 8)
        submitButton.frame = CGRect(x: rightX - bw, y: (52 - size.height) / 2, width: bw, height: size.height)
        rightX = submitButton.frame.minX - 10
      } else if !modeKeycap.isHidden {
        let kw = modeKeycap.intrinsicContentSize.width
        modeKeycap.frame = CGRect(x: rightX - kw, y: (52 - 17) / 2, width: kw, height: 17)
        rightX = modeKeycap.frame.minX - 10
      }
      if !clearButton.isHidden {
        clearButton.frame = CGRect(x: rightX - 18, y: 17, width: 18, height: 18)
        rightX = clearButton.frame.minX - 8
      }
      inputField.frame = CGRect(x: 44, y: 15, width: max(20, rightX - 44), height: 22)
      y += 52

      if !panel.divider.isHidden {
        let hairline = 1.0 / max(1.0, panel.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0)
        panel.divider.frame = CGRect(x: 0, y: y, width: w, height: hairline)
        y += 1
      }

      let remainingH = max(0, panel.bounds.height - y)
      if !emptyLabel.isHidden {
        emptyLabel.frame = CGRect(x: 16, y: y + 18, width: max(0, w - 32), height: 18)
      }
      if !table.isHidden {
        table.frame = CGRect(x: 0, y: y, width: w, height: remainingH)
      }
    }

    private func moveSelection(_ delta: Int) {
      selection.move(by: delta, in: flatItems)
      syncTable()
    }

    private func activateCurrent() {
      if let activeStep, case .prompt(_, _, let onSubmit) = activeStep.kind {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        close()
        DispatchQueue.main.async { onSubmit(trimmed) }
        return
      }
      let items = flatItems
      guard !items.isEmpty else { return }
      let target = selection.selectedID.flatMap { id in items.first { $0.id == id } } ?? items[0]
      activate(target)
    }

    private func activate(_ item: PaletteItem) {
      switch item.action {
      case .execute(let run):
        asyncSearchTask?.cancel()
        close()
        DispatchQueue.main.async { run() }
      case .drillIn(let step):
        asyncSearchTask?.cancel()
        stepStack.append(step)
        if case .prompt(_, let initial, _) = step.kind {
          query = initial
        } else {
          query = ""
        }
        reloadResults()
        focusInput(moveToEnd: true)
      }
    }

    private func handleEscape() {
      if !stepStack.isEmpty {
        stepStack.removeLast()
        query = ""
        reloadResults()
        focusInput(moveToEnd: true)
      } else {
        asyncSearchTask?.cancel()
        close()
      }
    }
  }

#elseif os(iOS)
  @MainActor
  final class PaletteView: UIViewController, UITextFieldDelegate {
    let mode: PaletteMode
    let commandProvider: any CommandProvider
    let searchProvider: any SearchProvider
    let close: () -> Void

    private var query = ""
    private var stepStack: [PaletteStep] = []
    private var resultRevision = 0
    private var displayedSections: [PaletteSection] = []
    private var selection = PaletteSelectionState()
    private var asyncSearchTask: Task<Void, Never>?

    private let searchContainer = UIView()
    private let leadingIcon = UIImageView()
    private let inputField = UITextField()
    private let table = PaletteTable()
    private let emptyStack = UIStackView()
    private let emptyIcon = UIImageView()
    private let emptyLabel = UILabel()
    private let promptSubmit = UIButton(type: .system)

    init(
      mode: PaletteMode,
      commandProvider: any CommandProvider,
      searchProvider: any SearchProvider,
      close: @escaping () -> Void
    ) {
      self.mode = mode
      self.commandProvider = commandProvider
      self.searchProvider = searchProvider
      self.close = close
      super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    deinit {
      asyncSearchTask?.cancel()
    }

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

    private var emptyMessage: String {
      if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        return mode == .search ? "No recent items" : "No available commands"
      }
      return "No matching results"
    }

    override var keyCommands: [UIKeyCommand]? {
      [
        UIKeyCommand(input: UIKeyCommand.inputUpArrow, modifierFlags: [], action: #selector(moveUp)),
        UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: [], action: #selector(moveDown)),
        UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(escapePressed))
      ]
    }

    override func viewDidLoad() {
      super.viewDidLoad()
      view.backgroundColor = HaruColors.surfaceBase
      navigationItem.largeTitleDisplayMode = .never
      navigationItem.rightBarButtonItem = UIBarButtonItem(
        barButtonSystemItem: .done,
        target: self,
        action: #selector(donePressed)
      )

      searchContainer.backgroundColor = HaruColors.surfaceInput
      searchContainer.layer.cornerRadius = 10
      searchContainer.layer.cornerCurve = .continuous
      searchContainer.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(searchContainer)

      leadingIcon.tintColor = .secondaryLabel
      leadingIcon.contentMode = .scaleAspectFit
      leadingIcon.translatesAutoresizingMaskIntoConstraints = false
      searchContainer.addSubview(leadingIcon)

      inputField.font = HaruTypography.body
      inputField.adjustsFontForContentSizeCategory = true
      inputField.textColor = HaruColors.textPrimary
      inputField.clearButtonMode = .whileEditing
      inputField.autocorrectionType = .no
      inputField.returnKeyType = .go
      inputField.delegate = self
      inputField.addTarget(self, action: #selector(queryDidChange), for: .editingChanged)
      inputField.translatesAutoresizingMaskIntoConstraints = false
      searchContainer.addSubview(inputField)

      var submitConfig = UIButton.Configuration.filled()
      submitConfig.cornerStyle = .medium
      submitConfig.baseBackgroundColor = HaruColors.primaryAction
      submitConfig.baseForegroundColor = HaruColors.onPrimaryAction
      promptSubmit.configuration = submitConfig
      promptSubmit.addTarget(self, action: #selector(submitPressed), for: .touchUpInside)
      promptSubmit.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(promptSubmit)

      table.activate = { [weak self] item in self?.activate(item) }
      table.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(table)

      emptyStack.axis = .vertical
      emptyStack.alignment = .center
      emptyStack.spacing = 10
      emptyStack.translatesAutoresizingMaskIntoConstraints = false
      emptyIcon.tintColor = .tertiaryLabel
      emptyIcon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 32, weight: .regular)
      emptyLabel.font = HaruTypography.body
      emptyLabel.adjustsFontForContentSizeCategory = true
      emptyLabel.textColor = .secondaryLabel
      emptyStack.addArrangedSubview(emptyIcon)
      emptyStack.addArrangedSubview(emptyLabel)
      view.addSubview(emptyStack)

      let safe = view.safeAreaLayoutGuide
      NSLayoutConstraint.activate([
        searchContainer.topAnchor.constraint(equalTo: safe.topAnchor, constant: 8),
        searchContainer.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 16),
        searchContainer.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -16),
        searchContainer.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),

        leadingIcon.leadingAnchor.constraint(equalTo: searchContainer.leadingAnchor, constant: 12),
        leadingIcon.centerYAnchor.constraint(equalTo: searchContainer.centerYAnchor),
        leadingIcon.widthAnchor.constraint(equalToConstant: 18),
        leadingIcon.heightAnchor.constraint(equalToConstant: 18),

        inputField.leadingAnchor.constraint(equalTo: leadingIcon.trailingAnchor, constant: 8),
        inputField.trailingAnchor.constraint(equalTo: searchContainer.trailingAnchor, constant: -10),
        inputField.topAnchor.constraint(equalTo: searchContainer.topAnchor, constant: 8),
        inputField.bottomAnchor.constraint(equalTo: searchContainer.bottomAnchor, constant: -8),

        promptSubmit.topAnchor.constraint(equalTo: searchContainer.bottomAnchor, constant: 16),
        promptSubmit.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 16),
        promptSubmit.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -16),
        promptSubmit.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),

        table.topAnchor.constraint(equalTo: searchContainer.bottomAnchor, constant: 6),
        table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
        table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        table.bottomAnchor.constraint(equalTo: view.bottomAnchor),

        emptyStack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
        emptyStack.centerYAnchor.constraint(equalTo: view.centerYAnchor)
      ])

      reloadResults()
    }

    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      inputField.becomeFirstResponder()
    }

    override func viewWillDisappear(_ animated: Bool) {
      super.viewWillDisappear(animated)
      asyncSearchTask?.cancel()
    }

    @objc private func donePressed() {
      asyncSearchTask?.cancel()
      close()
    }

    @objc private func escapePressed() { handleEscape() }
    @objc private func moveUp() { moveSelection(-1) }
    @objc private func moveDown() { moveSelection(1) }
    @objc private func submitPressed() { activateCurrent() }

    @objc private func queryDidChange() {
      guard inputField.markedTextRange == nil else { return }
      let next = inputField.text ?? ""
      if query != next {
        query = next
        reloadResults()
      }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
      guard textField.markedTextRange == nil else { return false }
      activateCurrent()
      return true
    }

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
        syncUI()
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
      syncUI()

      guard !trimmed.isEmpty else { return }

      let capturedMode = mode
      let provider = searchProvider
      asyncSearchTask = Task { [weak self] in
        try? await Task.sleep(nanoseconds: 45_000_000)
        guard !Task.isCancelled else { return }
        let asyncSections = await provider.asyncSections(for: currentQuery)
        guard let self, !Task.isCancelled, self.query == currentQuery, self.activeStep == nil,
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
        self.syncUI()
      }
    }

    private func syncUI() {
      navigationItem.title = activeStep?.title ?? ""
      navigationItem.leftBarButtonItem = stepStack.isEmpty
        ? nil
        : UIBarButtonItem(title: String(localized: "Back"), style: .plain, target: self, action: #selector(escapePressed))

      leadingIcon.image = UIImage(systemName: leadingIconName)
      inputField.placeholder = currentPlaceholder
      if inputField.markedTextRange == nil && inputField.text != query {
        inputField.text = query
      }

      if let activeStep, case .prompt(let submitLabel, _, _) = activeStep.kind {
        promptSubmit.isHidden = false
        promptSubmit.configuration?.title = submitLabel
        promptSubmit.isEnabled = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        table.isHidden = true
        emptyStack.isHidden = true
      } else {
        promptSubmit.isHidden = true
        let empty = displayedSections.isEmpty
        table.isHidden = empty
        emptyStack.isHidden = !empty
        emptyIcon.image = UIImage(systemName: leadingIconName)
        emptyLabel.text = emptyMessage
        if !empty {
          table.update(sections: displayedSections, revision: resultRevision, highlighted: selection.selectedID)
        }
      }
    }

    private func moveSelection(_ delta: Int) {
      selection.move(by: delta, in: flatItems)
      table.update(sections: displayedSections, revision: resultRevision, highlighted: selection.selectedID)
    }

    private func activateCurrent() {
      if let activeStep, case .prompt(_, _, let onSubmit) = activeStep.kind {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        close()
        DispatchQueue.main.async { onSubmit(trimmed) }
        return
      }
      let items = flatItems
      guard !items.isEmpty else { return }
      let target = selection.selectedID.flatMap { id in items.first { $0.id == id } } ?? items[0]
      activate(target)
    }

    private func activate(_ item: PaletteItem) {
      switch item.action {
      case .execute(let run):
        asyncSearchTask?.cancel()
        close()
        DispatchQueue.main.async { run() }
      case .drillIn(let step):
        asyncSearchTask?.cancel()
        stepStack.append(step)
        if case .prompt(_, let initial, _) = step.kind {
          query = initial
        } else {
          query = ""
        }
        reloadResults()
        inputField.becomeFirstResponder()
      }
    }

    private func handleEscape() {
      if !stepStack.isEmpty {
        stepStack.removeLast()
        query = ""
        reloadResults()
        inputField.becomeFirstResponder()
      } else {
        asyncSearchTask?.cancel()
        close()
      }
    }
  }
#endif

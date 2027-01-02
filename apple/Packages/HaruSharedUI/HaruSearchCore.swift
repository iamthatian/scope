import Foundation
import SwiftUI
#if os(macOS)
  import AppKit
#endif

// MARK: - Search Contracts

enum SearchMode: Equatable, Sendable {
  case global
  case collection
  case document
}

enum SearchScope: Hashable, Sendable {
  case application
  case collection(String)
  case document(UUID)
}

struct SearchOptions: Equatable, Hashable, Sendable {
  var caseSensitive = false
  var wholeWord = false
  var regularExpression = false
  var diacriticSensitive = false
}

struct SearchCapabilities: Equatable, Sendable {
  let supportsReplace: Bool
  let supportsRegex: Bool
  let supportsMatchNavigation: Bool
  let supportsDeepContent: Bool

  static let documentEditable = SearchCapabilities(
    supportsReplace: true,
    supportsRegex: true,
    supportsMatchNavigation: true,
    supportsDeepContent: false
  )

  static let documentReadOnly = SearchCapabilities(
    supportsReplace: false,
    supportsRegex: true,
    supportsMatchNavigation: true,
    supportsDeepContent: false
  )

  static let collection = SearchCapabilities(
    supportsReplace: false,
    supportsRegex: false,
    supportsMatchNavigation: false,
    supportsDeepContent: false
  )
}

enum SearchAction: Equatable, Sendable {
  case next
  case previous
  case submit
  case submitInSplit
  case dismiss
  case refocus
}

struct DocumentMatch: Hashable, Sendable {
  let documentID: UUID?
  let utf16Range: NSRange
  let revision: UInt64
}

struct DocumentMatchResult: Equatable, Sendable {
  let matches: [NSRange]
  let error: String?
  let truncated: Bool
}

// MARK: - Theme-Aware Highlight Colors

enum HaruSearchHighlights {
  #if os(macOS)
    static var ordinaryMatchNSColor: NSColor {
      NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
          return NSColor(srgbRed: 0.95, green: 0.75, blue: 0.22, alpha: 0.26)
        }
        return NSColor(srgbRed: 0.98, green: 0.82, blue: 0.22, alpha: 0.34)
      }
    }

    static var activeMatchNSColor: NSColor {
      NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
          return NSColor(srgbRed: 0.98, green: 0.68, blue: 0.14, alpha: 0.58)
        }
        return NSColor(srgbRed: 0.98, green: 0.68, blue: 0.12, alpha: 0.62)
      }
    }

    static var scrollbarTickNSColor: NSColor {
      NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
          return NSColor(srgbRed: 0.98, green: 0.76, blue: 0.24, alpha: 0.78)
        }
        return NSColor(srgbRed: 0.86, green: 0.58, blue: 0.06, alpha: 0.72)
      }
    }

    static var activeScrollbarTickNSColor: NSColor {
      NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
          return NSColor(srgbRed: 1.0, green: 0.78, blue: 0.20, alpha: 1.0)
        }
        return NSColor(srgbRed: 0.82, green: 0.45, blue: 0.0, alpha: 0.95)
      }
    }
  #endif
}

// MARK: - Unicode-Safe Document Text Matcher

enum HaruSearchMatcher {
  static let maxMatchCount = 10_000

  /// Finds all UTF-16 source ranges in `text` matching `query` with `options`.
  /// Preserves exact source ranges under Unicode canonical equivalence (e.g. composed vs decomposed
  /// Hangul or accented characters), never computing match length from `query.utf16.count`.
  static func findMatches(
    query: String,
    in text: String,
    options: SearchOptions = SearchOptions(),
    limit: Int = maxMatchCount
  ) -> DocumentMatchResult {
    guard !query.isEmpty, !text.isEmpty else {
      return DocumentMatchResult(matches: [], error: nil, truncated: false)
    }

    let nsText = text as NSString
    let totalLength = nsText.length
    guard totalLength > 0 else {
      return DocumentMatchResult(matches: [], error: nil, truncated: false)
    }

    if options.regularExpression {
      return findRegexMatches(
        pattern: query,
        in: nsText,
        totalLength: totalLength,
        options: options,
        limit: limit
      )
    }

    var compareOptions: NSString.CompareOptions = []
    if !options.caseSensitive {
      compareOptions.insert(.caseInsensitive)
    }
    if !options.diacriticSensitive {
      compareOptions.insert(.diacriticInsensitive)
    }
    compareOptions.insert(.widthInsensitive)

    var results: [NSRange] = []
    var searchStart = 0
    var truncated = false

    while searchStart < totalLength {
      let remaining = NSRange(location: searchStart, length: totalLength - searchStart)
      let found = nsText.range(of: query, options: compareOptions, range: remaining)
      guard found.location != NSNotFound, found.length > 0 else { break }

      let passesWholeWord = !options.wholeWord || isWholeWord(found, in: nsText, totalLength: totalLength)
      if passesWholeWord {
        if results.count >= limit {
          truncated = true
          break
        }
        results.append(found)
      }

      let nextStart = found.location + max(1, found.length)
      if nextStart <= searchStart { break }
      searchStart = nextStart
    }

    return DocumentMatchResult(matches: results, error: nil, truncated: truncated)
  }

  private static func findRegexMatches(
    pattern: String,
    in nsText: NSString,
    totalLength: Int,
    options: SearchOptions,
    limit: Int
  ) -> DocumentMatchResult {
    let effectivePattern = options.wholeWord ? "\\b(?:\(pattern))\\b" : pattern
    var regexOptions: NSRegularExpression.Options = [.anchorsMatchLines]
    if !options.caseSensitive {
      regexOptions.insert(.caseInsensitive)
    }
    let regex: NSRegularExpression
    do {
      regex = try NSRegularExpression(pattern: effectivePattern, options: regexOptions)
    } catch {
      return DocumentMatchResult(
        matches: [],
        error: "Invalid regular expression",
        truncated: false
      )
    }

    var results: [NSRange] = []
    var truncated = false
    let fullRange = NSRange(location: 0, length: totalLength)
    regex.enumerateMatches(in: nsText as String, options: [], range: fullRange) { match, _, stop in
      guard let match, match.range.location != NSNotFound, match.range.length > 0 else { return }
      if results.count >= limit {
        truncated = true
        stop.pointee = true
        return
      }
      results.append(match.range)
    }
    return DocumentMatchResult(matches: results, error: nil, truncated: truncated)
  }

  private static func isWholeWord(_ range: NSRange, in text: NSString, totalLength: Int) -> Bool {
    if range.location > 0 {
      let prevRange = text.rangeOfComposedCharacterSequence(at: range.location - 1)
      let prev = text.substring(with: prevRange)
      if prev.unicodeScalars.contains(where: isWordScalar) {
        return false
      }
    }
    let end = NSMaxRange(range)
    if end < totalLength {
      let nextRange = text.rangeOfComposedCharacterSequence(at: end)
      let next = text.substring(with: nextRange)
      if next.unicodeScalars.contains(where: isWordScalar) {
        return false
      }
    }
    return true
  }

  private static func isWordScalar(_ scalar: Unicode.Scalar) -> Bool {
    CharacterSet.alphanumerics.contains(scalar) || scalar == "_"
  }

  /// Picks the match index closest to `preferredCursor` (first match at or after cursor, wrapping to 0).
  static func initialMatchIndex(in matches: [NSRange], preferredCursor: Int?) -> Int {
    guard !matches.isEmpty else { return 0 }
    guard let cursor = preferredCursor else { return 0 }
    if let firstAtOrAfter = matches.firstIndex(where: { NSMaxRange($0) >= cursor }) {
      return firstAtOrAfter
    }
    return 0
  }

  /// Computes whether a collection candidate string matches a find-in-view query
  /// using Unicode-aware case/diacritic/width-insensitive comparison.
  static func collectionMatches(query rawQuery: String, candidate: String) -> Bool {
    let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return true }
    guard !candidate.isEmpty else { return false }
    let ns = candidate as NSString
    let range = ns.range(
      of: query,
      options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
    )
    return range.location != NSNotFound
  }
}

// MARK: - Document Find Session

@MainActor
final class DocumentFindSession: ObservableObject {
  @Published var isPresented = false
  @Published var isReplacePresented = false
  @Published var query = ""
  @Published var replacement = ""
  @Published var options = SearchOptions()
  @Published private(set) var matches: [NSRange] = []
  @Published private(set) var activeIndex: Int = 0
  @Published private(set) var regexError: String? = nil
  @Published private(set) var truncated = false
  @Published private(set) var replacementError: String?
  @Published var focusNonce: Int = 0
  @Published var canReplace = true

  private(set) var revision: UInt64 = 0
  private(set) var hasNavigated = false
  private var lastTextSnapshot = ""
  private var pendingWork: Task<Void, Never>?
  private var generation: UInt64 = 0

  struct DocumentIdentity: Equatable {
    let record: UUID
    let revision: Int?
  }

  private struct Request {
    let generation: UInt64
    let identity: DocumentIdentity?
    let revision: UInt64
    let query: String
    let options: SearchOptions
    let text: String
  }

  private var completed: Request?
  var currentIdentity: (() -> DocumentIdentity?)?
  var onMatchesUpdated: (() -> Void)?
  var onNavigateToMatch: ((NSRange) -> Void)?
  var onReplaceCurrent: ((NSRange, String, UInt64) -> Bool)?
  var onReplaceAll: (([NSRange], String, UInt64) -> Bool)?
  var onDismiss: ((_ navigatedRange: NSRange?) -> Void)?
  var currentTextProvider: (() -> (text: String, revision: UInt64, cursor: Int?))?

  var activeMatch: NSRange? {
    guard matches.indices.contains(activeIndex) else { return nil }
    return matches[activeIndex]
  }

  var countDisplay: String {
    if query.isEmpty { return "" }
    if regexError != nil { return "Invalid" }
    if matches.isEmpty { return "0 matches" }
    let suffix = truncated ? "+" : ""
    return "\(activeIndex + 1) of \(matches.count)\(suffix)"
  }

  func open(initialQuery: String? = nil, showReplace: Bool = false) {
    let wasPresented = isPresented
    if let initialQuery, !initialQuery.isEmpty {
      query = initialQuery
    }
    if showReplace && canReplace {
      isReplacePresented = true
    } else if !wasPresented {
      isReplacePresented = false
    }
    isPresented = true
    focusNonce &+= 1
    refreshMatches(immediate: true, preserveIndex: wasPresented)
  }

  func toggleReplace() {
    guard canReplace else { return }
    if !isPresented {
      open(showReplace: true)
    } else {
      isReplacePresented.toggle()
      focusNonce &+= 1
    }
  }

  private func isCurrent(_ request: Request) -> Bool {
    guard isPresented, request.generation == generation, request.identity == currentIdentity?(),
      request.options == options, request.query.utf8.elementsEqual(query.utf8)
    else { return false }
    // Native storage can change before the host publishes its next revision.
    let live = currentTextProvider?()
    return request.revision == (live?.revision ?? revision)
      && request.text.utf8.elementsEqual((live?.text ?? lastTextSnapshot).utf8)
  }

  var canNavigate: Bool {
    guard let completed, activeMatch != nil else { return false }
    return isCurrent(completed)
  }

  var message: String? {
    if let regexError { return regexError }
    guard isReplacePresented, canReplace else { return nil }
    if let replacementError { return replacementError }
    return truncated ? String(localized: "Too many matches for Replace All. Narrow your search.") : nil
  }

  private func invalidate() {
    generation &+= 1
    pendingWork?.cancel()
    pendingWork = nil
    completed = nil
    matches = []
    activeIndex = 0
    regexError = nil
    replacementError = nil
    truncated = false
    hasNavigated = false
    onMatchesUpdated?()
  }

  func close() {
    let navigated = hasNavigated && canNavigate ? activeMatch : nil
    isPresented = false
    isReplacePresented = false
    invalidate()
    onDismiss?(navigated)
  }

  func queryChanged() {
    refreshMatches(immediate: false, preserveIndex: false)
  }

  func optionsChanged() {
    refreshMatches(immediate: true, preserveIndex: false)
  }

  func documentDidChange(text: String, revision: UInt64) {
    self.revision = revision
    self.lastTextSnapshot = text
    guard isPresented, !query.isEmpty else { return }
    refreshMatches(immediate: false, preserveIndex: true)
  }

  func refreshMatches(immediate: Bool, preserveIndex: Bool) {
    let previousRange = preserveIndex ? activeMatch : nil
    let previousIndex = activeIndex
    invalidate()
    guard isPresented, !query.isEmpty else { return }

    let snapshot = currentTextProvider?()
    let text = snapshot?.text ?? lastTextSnapshot
    let cursor = snapshot?.cursor
    lastTextSnapshot = text
    revision = snapshot?.revision ?? revision
    let request = Request(generation: generation, identity: currentIdentity?(), revision: revision,
      query: query, options: options, text: text)

    let apply: (DocumentMatchResult) -> Void = { [weak self] result in
      guard let self, self.isCurrent(request) else { return }
      self.pendingWork = nil
      self.matches = result.matches
      self.regexError = result.error
      self.truncated = result.truncated
      if let previousRange, let exact = result.matches.firstIndex(of: previousRange) {
        self.activeIndex = exact
      } else if previousRange != nil, result.matches.indices.contains(previousIndex) {
        self.activeIndex = previousIndex
      } else {
        self.activeIndex = HaruSearchMatcher.initialMatchIndex(in: result.matches, preferredCursor: cursor)
      }
      self.completed = request
      self.onMatchesUpdated?()
      if let match = self.activeMatch { self.onNavigateToMatch?(match) }
    }

    let q = query, opts = options
    if immediate || (text.utf16.count <= 64_000 && !opts.regularExpression) {
      apply(HaruSearchMatcher.findMatches(query: q, in: text, options: opts))
      return
    }

    let delayNs: UInt64 = opts.regularExpression ? 120_000_000 : 40_000_000
    pendingWork = Task {
      try? await Task.sleep(nanoseconds: delayNs)
      guard !Task.isCancelled else { return }
      let result = await Task.detached(priority: .userInitiated) {
        HaruSearchMatcher.findMatches(query: q, in: text, options: opts)
      }.value
      guard !Task.isCancelled else { return }
      apply(result)
    }
  }

  func step(_ delta: Int) {
    guard canNavigate else { return }
    let count = matches.count
    activeIndex = ((activeIndex + delta) % count + count) % count
    hasNavigated = true
    replacementError = nil
    onMatchesUpdated?()
    if let match = activeMatch { onNavigateToMatch?(match) }
  }

  func replaceCurrent() {
    guard canReplace, canNavigate, let match = activeMatch, let onReplaceCurrent else { return }
    finishReplacement(onReplaceCurrent(match, replacement, revision), preserveIndex: true)
  }

  func replaceAll() {
    guard canReplace, canNavigate, !truncated, let onReplaceAll else { return }
    finishReplacement(onReplaceAll(matches, replacement, revision), preserveIndex: false)
  }

  private func finishReplacement(_ success: Bool, preserveIndex: Bool) {
    if success {
      refreshMatches(immediate: true, preserveIndex: preserveIndex)
    } else {
      replacementError = String(localized: "Nothing replaced. Check for attachments, protected list markers or read-only text.")
    }
  }

  @discardableResult
  func handle(_ action: SearchAction) -> Bool {
    switch action {
    case .next, .submit:
      step(1)
      return true
    case .previous:
      step(-1)
      return true
    case .dismiss:
      close()
      return true
    case .refocus:
      focusNonce &+= 1
      return true
    case .submitInSplit:
      return false
    }
  }
}

// MARK: - Search Command Router

/// Central responder-chain-friendly command router for Haru Search.
/// Active panes register lightweight handlers; `⌘F`, `⌘⌥F`, `⌘G`, `⌘⇧G`, and `⌘E`
/// dispatch to whichever document or collection is focused in the key window.
@MainActor
final class HaruSearchRouter {
  static let shared = HaruSearchRouter()

  final class Registration {
    let id = UUID()
    let priority: Int
    let isActive: () -> Bool
    let openFind: (_ initialQuery: String?, _ showReplace: Bool) -> Bool
    let stepMatch: (_ backward: Bool) -> Bool
    let useSelectionForFind: () -> Bool

    init(
      priority: Int,
      isActive: @escaping () -> Bool,
      openFind: @escaping (_ initialQuery: String?, _ showReplace: Bool) -> Bool,
      stepMatch: @escaping (_ backward: Bool) -> Bool,
      useSelectionForFind: @escaping () -> Bool
    ) {
      self.priority = priority
      self.isActive = isActive
      self.openFind = openFind
      self.stepMatch = stepMatch
      self.useSelectionForFind = useSelectionForFind
    }
  }

  private var registrations: [Registration] = []

  func register(_ registration: Registration) {
    registrations.removeAll { $0.id == registration.id }
    registrations.append(registration)
  }

  func unregister(_ id: UUID) {
    registrations.removeAll { $0.id == id }
  }

  private func orderedCandidates() -> [Registration] {
    registrations
      .filter { $0.isActive() }
      .sorted { $0.priority > $1.priority }
  }

  @discardableResult
  func openFind(initialQuery: String? = nil, showReplace: Bool = false) -> Bool {
    for candidate in orderedCandidates() {
      if candidate.openFind(initialQuery, showReplace) {
        return true
      }
    }
    return false
  }

  @discardableResult
  func stepMatch(backward: Bool) -> Bool {
    for candidate in orderedCandidates() {
      if candidate.stepMatch(backward) {
        return true
      }
    }
    return false
  }

  @discardableResult
  func useSelectionForFind() -> Bool {
    for candidate in orderedCandidates() {
      if candidate.useSelectionForFind() {
        return true
      }
    }
    return false
  }
}

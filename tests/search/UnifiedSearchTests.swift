import AppKit
import Foundation

@main
struct UnifiedSearchTests {
  static func main() {
    MainActor.assumeIsolated {
      runAll()
    }
  }

  private static func assertTrue(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
      fputs("FAIL: \(message)\n", stderr)
      exit(1)
    }
  }

  private static func assertEqual<T: Equatable>(_ a: T, _ b: T, _ message: String) {
    if a != b {
      fputs("FAIL: \(message) (got \(a), expected \(b))\n", stderr)
      exit(1)
    }
  }

  @MainActor
  private static func runAll() {
    testUnicodeAndKoreanMatching()
    testOptionsAndInvalidRegex()
    testDocumentFindSessionWrapAroundAndCursor()
    testTextKit2HighlightsAndSingleUndoReplaceAll()
    testSearchRouterPriority()
    print("PASS: UnifiedSearchTests (all 5 suites passed)")
  }

  private static func testUnicodeAndKoreanMatching() {
    // 1. Case-insensitive and diacritic-insensitive
    let accentText = "Visit Café and cafe in Paris."
    let accentResult = HaruSearchMatcher.findMatches(query: "cafe", in: accentText)
    assertEqual(accentResult.matches.count, 2, "cafe should match Café and cafe")
    assertEqual((accentText as NSString).substring(with: accentResult.matches[0]), "Café", "Exact source range preserved for Café")

    // 2. Composed vs Decomposed Hangul (canonical equivalence — source range length differs from query!)
    let decomposed = "한글 문서" // NFD Hangul (6 UTF-16 code units for 한글)
    let composedQuery = "한글"      // NFC Hangul (2 UTF-16 code units)
    let hangulResult = HaruSearchMatcher.findMatches(query: composedQuery, in: decomposed)
    assertEqual(hangulResult.matches.count, 1, "Composed Hangul query must match decomposed Hangul text")
    assertEqual(hangulResult.matches[0].location, 0, "Decomposed Hangul match starts at 0")
    assertEqual(hangulResult.matches[0].length, 6, "Source UTF-16 range must be 6 (not query length 2)")

    // 3. Korean substring matching
    let koreanText = "주간일정관리 및 월간일정"
    let subResult = HaruSearchMatcher.findMatches(query: "일정", in: koreanText)
    assertEqual(subResult.matches.count, 2, "일정 should match twice in 주간일정관리 및 월간일정")

    // 4. Width-insensitive matching
    let wideText = "Ｃａｌｅｎｄａｒ view"
    let wideResult = HaruSearchMatcher.findMatches(query: "calendar", in: wideText)
    assertEqual(wideResult.matches.count, 1, "Width-insensitive match for full-width Calendar")
  }

  private static func testOptionsAndInvalidRegex() {
    let text = "search Search searching SEARCH"

    var caseOpts = SearchOptions()
    caseOpts.caseSensitive = true
    assertEqual(
      HaruSearchMatcher.findMatches(query: "Search", in: text, options: caseOpts).matches.count,
      1,
      "Case-sensitive search matches only 'Search'"
    )

    var wordOpts = SearchOptions()
    wordOpts.wholeWord = true
    assertEqual(
      HaruSearchMatcher.findMatches(query: "search", in: text, options: wordOpts).matches.count,
      3,
      "Whole-word search excludes 'searching'"
    )

    var regexOpts = SearchOptions()
    regexOpts.regularExpression = true
    let bad = HaruSearchMatcher.findMatches(query: "[abc", in: text, options: regexOpts)
    assertTrue(bad.matches.isEmpty, "Invalid regex returns empty matches")
    assertTrue(bad.error != nil, "Invalid regex surfaces inline error message")

    let good = HaruSearchMatcher.findMatches(query: "search(ing)?", in: text, options: regexOpts)
    assertEqual(good.matches.count, 4, "Valid regex matches all 4 occurrences")
  }

  @MainActor
  private static func testDocumentFindSessionWrapAroundAndCursor() {
    let session = DocumentFindSession()
    let doc = "alpha beta alpha gamma alpha"
    session.currentTextProvider = { (doc, 1, 12) } // cursor near second "alpha"
    session.open(initialQuery: "alpha")
    assertEqual(session.matches.count, 3, "Should find 3 matches of alpha")
    assertEqual(session.activeIndex, 1, "Initial active match starts from caret position (index 1)")
    assertEqual(session.countDisplay, "2 of 3", "Count display shows 2 of 3")

    // Return / next wraps 3 of 3 -> 1 of 3
    session.handle(.submit)
    assertEqual(session.activeIndex, 2, "Submit advances to index 2")
    session.handle(.next)
    assertEqual(session.activeIndex, 0, "Next wraps from last match to index 0")

    // Shift+Return / previous wraps 1 of 3 -> 3 of 3
    session.handle(.previous)
    assertEqual(session.activeIndex, 2, "Previous wraps from 0 to last match")

    // Dismiss clears matches and closes
    session.handle(.dismiss)
    assertTrue(!session.isPresented, "Dismiss closes session")
    assertTrue(session.matches.isEmpty, "Dismiss clears matches")
  }

  @MainActor
  private static func testTextKit2HighlightsAndSingleUndoReplaceAll() {
    #if HARU_FULL_TEST
      let textView = ListTextView(usingTextLayoutManager: true)
      textView.allowsUndo = true
      textView.isEditable = true
      textView.usesFindBar = false
      textView.usesFindPanel = false
      textView.string = "The calendar needs a faster calendar pipeline for calendar views."
      textView.bumpDocumentRevision()

      assertTrue(!textView.usesFindBar, "Native AppKit find bar must be disabled")
      assertTrue(!textView.usesFindPanel, "Native AppKit find panel must be disabled")

      let originalSelection = NSRange(location: 4, length: 8)
      textView.setSelectedRange(originalSelection)
      let beforeUndo = textView.undoManager?.canUndo ?? false

      let result = HaruSearchMatcher.findMatches(query: "calendar", in: textView.string)
      assertEqual(result.matches.count, 3, "Found 3 matches in ListTextView")

      textView.applySearchHighlights(result.matches, activeIndex: 1)
      assertEqual(textView.selectedRange(), originalSelection, "Highlighting must never alter text selection")
      assertEqual(textView.undoManager?.canUndo ?? false, beforeUndo, "Highlighting must never create undo entries")

      let rev = textView.documentRevision
      let replaced = textView.replaceAllSearchMatches(result.matches, with: "planner", expectedRevision: rev)
      assertTrue(replaced, "Replace All succeeds when revision matches")
      assertEqual(
        textView.string,
        "The planner needs a faster planner pipeline for planner views.",
        "Replace All replaces every match accurately"
      )

      let staleAttempt = textView.replaceAllSearchMatches(result.matches, with: "broken", expectedRevision: rev + 99)
      assertTrue(!staleAttempt, "Replace All rejects stale document revision")

      textView.undoManager?.undo()
      assertEqual(
        textView.string,
        "The calendar needs a faster calendar pipeline for calendar views.",
        "Single ⌘Z restores entire Replace All transaction"
      )
    #else
      // Standalone TextKit 2 verification: transient rendering attributes & single-undo backward Replace All.
      let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [], backing: .buffered, defer: false)
      let textView = NSTextView(usingTextLayoutManager: true)
      window.contentView = textView
      textView.allowsUndo = true
      textView.isEditable = true
      textView.usesFindBar = false
      textView.usesFindPanel = false
      textView.string = "The calendar needs a faster calendar pipeline for calendar views."
      textView.undoManager?.removeAllActions()
      let originalSelection = NSRange(location: 4, length: 8)
      textView.setSelectedRange(originalSelection)

      let result = HaruSearchMatcher.findMatches(query: "calendar", in: textView.string)
      assertEqual(result.matches.count, 3, "Found 3 matches in NSTextView")

      if let lm = textView.textLayoutManager, let cm = lm.textContentManager {
        for r in result.matches {
          if let s = cm.location(cm.documentRange.location, offsetBy: r.location),
            let e = cm.location(s, offsetBy: r.length),
            let tr = NSTextRange(location: s, end: e)
          {
            lm.addRenderingAttribute(.backgroundColor, value: HaruSearchHighlights.ordinaryMatchNSColor, for: tr)
          }
        }
      }
      assertEqual(textView.selectedRange(), originalSelection, "TextKit 2 rendering attributes must not alter selection")
      assertTrue(!(textView.undoManager?.canUndo ?? false), "TextKit 2 rendering attributes must not add undo entries")

      // Backward Replace All via shouldChangeText(inRanges:replacementStrings:) in one undoable transaction
      let sorted = result.matches.sorted(by: { $0.location > $1.location })
      let values = sorted.map { NSValue(range: $0) }
      let replacements = Array(repeating: "planner", count: sorted.count)
      assertTrue(textView.shouldChangeText(inRanges: values, replacementStrings: replacements), "shouldChangeText(inRanges:) allowed")
      textView.textStorage?.beginEditing()
      for r in sorted {
        textView.textStorage?.replaceCharacters(in: r, with: "planner")
      }
      textView.textStorage?.endEditing()
      textView.didChangeText()
      assertEqual(
        textView.string,
        "The planner needs a faster planner pipeline for planner views.",
        "Backward Replace All replaces every match accurately"
      )
      textView.undoManager?.undo()
      assertEqual(
        textView.string,
        "The calendar needs a faster calendar pipeline for calendar views.",
        "Single ⌘Z restores entire Replace All transaction"
      )
    #endif
  }

  @MainActor
  private static func testSearchRouterPriority() {
    var log: [String] = []
    let low = HaruSearchRouter.Registration(
      priority: 50,
      isActive: { true },
      openFind: { _, _ in log.append("collection"); return true },
      stepMatch: { _ in false },
      useSelectionForFind: { false }
    )
    let high = HaruSearchRouter.Registration(
      priority: 100,
      isActive: { true },
      openFind: { _, _ in log.append("document"); return true },
      stepMatch: { _ in true },
      useSelectionForFind: { true }
    )
    HaruSearchRouter.shared.register(low)
    HaruSearchRouter.shared.register(high)
    defer {
      HaruSearchRouter.shared.unregister(low.id)
      HaruSearchRouter.shared.unregister(high.id)
    }

    assertTrue(HaruSearchRouter.shared.openFind(), "Router dispatches openFind")
    assertEqual(log, ["document"], "Higher-priority document registration wins over collection")
  }
}

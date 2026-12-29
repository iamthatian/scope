import Foundation
import SwiftUI

enum Kind: String, CaseIterable {
  case tasks = "Tasks"
  case notes = "Notes"
  case journal = "Journal"
}

private func check(
  _ condition: Bool, _ message: String, file: StaticString = #file, line: UInt = #line
) {
  if !condition {
    fputs("FAIL \(file):\(line): \(message)\n", stderr)
    exit(1)
  }
}

@main
@MainActor
struct FoundationSystemTests {
  static func main() {
    testValidationStates()
    testControlScaleOrdering()
    testMetricsSanity()
    testInputVariants()
    print("PASS FoundationSystemTests")
  }

  static func testValidationStates() {
    let valid = HaruFieldValidation.valid
    check(!valid.isError && !valid.isWarning, "valid state should not be error or warning")
    check(valid.message == nil && valid.borderColor == nil && valid.iconName == nil, "valid has no message/icon")

    let warn = HaruFieldValidation.warning("Check year")
    check(warn.isWarning && !warn.isError, "warning flags")
    check(warn.message == "Check year", "warning message")
    check(warn.borderColor != nil && warn.iconName != nil, "warning has non-color icon indicator")

    let err = HaruFieldValidation.error("Title required")
    check(err.isError && !err.isWarning, "error flags")
    check(err.message == "Title required", "error message")
    check(err.borderColor != nil && err.iconName != nil, "error has non-color icon indicator")
  }

  static func testControlScaleOrdering() {
    check(
      HaruControlScale.compact.minHeight <= HaruControlScale.regular.minHeight,
      "compact <= regular height"
    )
    check(
      HaruControlScale.regular.minHeight <= HaruControlScale.large.minHeight,
      "regular <= large height"
    )
    #if os(macOS)
      check(HaruMetrics.compactControlHeight == 28, "macOS compact height 28")
      check(HaruMetrics.controlHeight == 32, "macOS regular height 32")
      check(HaruMetrics.largeControlHeight == 36, "macOS large height 36")
    #else
      check(HaruMetrics.compactControlHeight >= 44, "iOS hit target >= 44")
      check(HaruMetrics.controlHeight >= 44, "iOS hit target >= 44")
      check(HaruMetrics.minHitTarget >= 44, "iOS min hit target >= 44")
    #endif
  }

  static func testMetricsSanity() {
    check(HaruMetrics.cornerRadius > 0 && HaruMetrics.popoverCornerRadius >= HaruMetrics.cornerRadius, "radii")
    check(HaruMetrics.focusRingWidth >= HaruMetrics.borderWidth, "focus ring at least border width")
    check(HaruMetrics.propertyLabelWidth > 0, "property label width positive")
  }

  static func testInputVariants() {
    check(HaruInputVariant.allCases == [.inline, .subtle, .form], "three input prominence levels")
  }
}

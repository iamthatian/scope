import Foundation
import SwiftUI

// MARK: - HaruNumericParser

/// Pure, locale-aware numeric parsing, clamping, and formatting.
enum HaruNumericParser {
  enum Result: Equatable {
    case valid(Double)
    case empty
    case invalid(String)
    case outOfRange(Double, ClosedRange<Double>)
  }

  static func parse(
    _ raw: String,
    locale: Locale = .current,
    range: ClosedRange<Double>? = nil,
    allowsDecimals: Bool = true
  ) -> Result {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return .empty }

    let formatter = NumberFormatter()
    formatter.locale = locale
    formatter.numberStyle = .decimal
    formatter.allowsFloats = allowsDecimals

    let parsed: Double?
    if let number = formatter.number(from: trimmed) {
      parsed = number.doubleValue
    } else if allowsDecimals, let fallback = Double(trimmed.replacingOccurrences(of: ",", with: ".")) {
      parsed = fallback
    } else if !allowsDecimals, let fallback = Int(trimmed) {
      parsed = Double(fallback)
    } else {
      parsed = nil
    }

    guard let value = parsed, value.isFinite else {
      return .invalid("Enter a valid number.")
    }
    if !allowsDecimals && value.rounded() != value {
      return .invalid("Enter a whole number.")
    }
    if let range, !range.contains(value) {
      return .outOfRange(value, range)
    }
    return .valid(value)
  }

  static func format(
    _ value: Double,
    locale: Locale = .current,
    maxFractionDigits: Int = 2
  ) -> String {
    let formatter = NumberFormatter()
    formatter.locale = locale
    formatter.numberStyle = .decimal
    formatter.minimumFractionDigits = 0
    formatter.maximumFractionDigits = maxFractionDigits
    return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
  }
}

// MARK: - HaruNumberField

/// Plain numeric input with unit suffix, optional steppers, and a separate editing buffer
/// so intermediate empty/partial drafts are allowed before Parse -> Normalize -> Validate -> Commit.
struct HaruNumberField: View {
  let title: String
  let value: Double
  var range: ClosedRange<Double>? = nil
  var step: Double = 1
  var allowsDecimals: Bool = false
  var unit: String? = nil
  var showSteppers: Bool = false
  var variant: HaruInputVariant = .subtle
  var scale: HaruControlScale = .compact
  let onCommit: (Double) -> Void

  @SwiftUI.State private var draft: String
  @SwiftUI.State private var validation: HaruFieldValidation = .valid
  @SwiftUI.State private var isHovered = false
  @FocusState private var isFocused: Bool
  @Environment(\.locale) private var locale

  init(
    title: String,
    value: Double,
    range: ClosedRange<Double>? = nil,
    step: Double = 1,
    allowsDecimals: Bool = false,
    unit: String? = nil,
    showSteppers: Bool = false,
    variant: HaruInputVariant = .subtle,
    scale: HaruControlScale = .compact,
    onCommit: @escaping (Double) -> Void
  ) {
    self.title = title
    self.value = value
    self.range = range
    self.step = step
    self.allowsDecimals = allowsDecimals
    self.unit = unit
    self.showSteppers = showSteppers
    self.variant = variant
    self.scale = scale
    self.onCommit = onCommit
    _draft = SwiftUI.State(
      initialValue: HaruNumericParser.format(value, maxFractionDigits: allowsDecimals ? 2 : 0)
    )
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 4) {
        TextField(title, text: $draft)
          .textFieldStyle(.plain)
          .font(scale.font.monospacedDigit())
          .foregroundStyle(HaruColors.textPrimary)
          .focused($isFocused)
          #if !os(macOS)
            .keyboardType(allowsDecimals ? .decimalPad : .numberPad)
          #endif
          .onSubmit {
            guard !HaruIMEState.hasMarkedText else { return }
            commitDraft(endEditing: true)
          }
          .onKeyPress(.escape) {
            guard !HaruIMEState.hasMarkedText else { return .ignored }
            revertDraft()
            return .handled
          }

        if let unit {
          Text(unit)
            .font(HaruTypography.supporting)
            .foregroundStyle(HaruColors.textSecondary)
        }

        if showSteppers {
          HStack(spacing: 2) {
            HaruIconButton(systemImage: "minus", label: "Decrease \(title)", scale: .compact) {
              stepValue(by: -step)
            }
            HaruIconButton(systemImage: "plus", label: "Increase \(title)", scale: .compact) {
              stepValue(by: step)
            }
          }
        }
      }
      .haruInputChrome(
        variant: variant,
        scale: scale,
        isFocused: isFocused,
        isHovered: isHovered,
        validation: validation
      )
      .onChange(of: isFocused) { _, focused in
        if !focused {
          commitDraft(endEditing: false)
        }
      }
      .onChange(of: value) { _, newValue in
        if !isFocused {
          draft = HaruNumericParser.format(
            newValue, locale: locale, maxFractionDigits: allowsDecimals ? 2 : 0
          )
          validation = .valid
        }
      }
      #if os(macOS)
        .onHover { isHovered = $0 }
      #endif

      HaruFieldMessage(validation: validation)
    }
  }

  private func commitDraft(endEditing: Bool) {
    let result = HaruNumericParser.parse(
      draft,
      locale: locale,
      range: range,
      allowsDecimals: allowsDecimals
    )
    switch result {
    case .valid(let parsed):
      let normalized = allowsDecimals ? parsed : parsed.rounded()
      validation = .valid
      draft = HaruNumericParser.format(
        normalized, locale: locale, maxFractionDigits: allowsDecimals ? 2 : 0
      )
      if normalized != value {
        onCommit(normalized)
      }
      if endEditing { isFocused = false }
    case .empty:
      validation = .error("Enter a value.")
    case .invalid(let reason):
      validation = .error(reason)
    case .outOfRange(_, let bounds):
      let lo = HaruNumericParser.format(bounds.lowerBound, locale: locale, maxFractionDigits: allowsDecimals ? 2 : 0)
      let hi = HaruNumericParser.format(bounds.upperBound, locale: locale, maxFractionDigits: allowsDecimals ? 2 : 0)
      validation = .error("Must be between \(lo) and \(hi).")
    }
  }

  private func revertDraft() {
    draft = HaruNumericParser.format(
      value, locale: locale, maxFractionDigits: allowsDecimals ? 2 : 0
    )
    validation = .valid
    isFocused = false
  }

  private func stepValue(by delta: Double) {
    var next = value + delta
    if let range {
      next = min(max(next, range.lowerBound), range.upperBound)
    }
    if !allowsDecimals { next = next.rounded() }
    validation = .valid
    draft = HaruNumericParser.format(
      next, locale: locale, maxFractionDigits: allowsDecimals ? 2 : 0
    )
    onCommit(next)
  }
}

// MARK: - HaruSlider

/// Native SwiftUI `Slider` with live preview separated from final persistence on commit,
/// formatted readout, and optional reset action.
struct HaruSlider: View {
  let title: String
  let value: Double
  let range: ClosedRange<Double>
  var step: Double? = nil
  var unit: String = ""
  var defaultValue: Double? = nil
  var showsHeader: Bool = true
  var onPreview: ((Double) -> Void)? = nil
  let onCommit: (Double) -> Void

  @SwiftUI.State private var liveValue: Double
  @SwiftUI.State private var isDragging = false
  @Environment(\.haruAccent) private var accent

  init(
    title: String,
    value: Double,
    in range: ClosedRange<Double>,
    step: Double? = nil,
    unit: String = "",
    defaultValue: Double? = nil,
    showsHeader: Bool = true,
    onPreview: ((Double) -> Void)? = nil,
    onCommit: @escaping (Double) -> Void
  ) {
    self.title = title
    self.value = value
    self.range = range
    self.step = step
    self.unit = unit
    self.defaultValue = defaultValue
    self.showsHeader = showsHeader
    self.onPreview = onPreview
    self.onCommit = onCommit
    _liveValue = SwiftUI.State(initialValue: value)
  }

  private var formattedValue: String {
    let digits = (step ?? 1) < 1 ? 1 : 0
    let text = HaruNumericParser.format(liveValue, maxFractionDigits: digits)
    return unit.isEmpty ? text : "\(text) \(unit)"
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      if showsHeader {
        HStack {
          Text(title)
            .font(HaruTypography.controlMedium)
            .foregroundStyle(HaruColors.textPrimary)
          Spacer()
          Text(formattedValue)
            .font(HaruTypography.supporting.monospacedDigit())
            .foregroundStyle(HaruColors.textSecondary)
          if let defaultValue, abs(liveValue - defaultValue) > 0.0001 {
            HaruButton("Reset") {
              liveValue = defaultValue
              onPreview?(defaultValue)
              onCommit(defaultValue)
            }
            .buttonStyle(.haru(.ghost, scale: .compact))
          }
        }
      }

      if let step {
        Slider(
          value: $liveValue,
          in: range,
          step: step,
          onEditingChanged: handleEditingChanged
        )
        .tint(accent)
        .accessibilityLabel(title)
        .accessibilityValue(formattedValue)
      } else {
        Slider(
          value: $liveValue,
          in: range,
          onEditingChanged: handleEditingChanged
        )
        .tint(accent)
        .accessibilityLabel(title)
        .accessibilityValue(formattedValue)
      }
    }
    .onChange(of: liveValue) { _, updated in
      if isDragging {
        onPreview?(updated)
      }
    }
    .onChange(of: value) { _, authoritative in
      if !isDragging {
        liveValue = authoritative
      }
    }
  }

  private func handleEditingChanged(_ editing: Bool) {
    isDragging = editing
    if !editing {
      onCommit(liveValue)
    }
  }
}

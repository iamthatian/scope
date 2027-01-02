import Foundation

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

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

// MARK: - HaruSlider

#if os(macOS)
  /// Native AppKit slider with live preview separated from final persistence on commit,
  /// formatted readout, and optional reset action.
  final class HaruSlider: NSView {
    var value: Double {
      didSet {
        if !isDragging {
          slider.doubleValue = value
          updateReadout()
        }
      }
    }
    var onPreview: ((Double) -> Void)?
    var onCommit: (Double) -> Void

    private let range: ClosedRange<Double>
    private let step: Double?
    private let unit: String
    private let defaultValue: Double?
    private var isDragging = false

    private let titleLabel = NSTextField(labelWithString: "")
    private let readoutLabel = NSTextField(labelWithString: "")
    private var resetButton: HaruButton?
    private let slider = NSSlider()

    init(
      title: String,
      value: Double,
      in range: ClosedRange<Double>,
      step: Double? = nil,
      unit: String = "",
      defaultValue: Double? = nil,
      showsHeader: Bool = true,
      accent: NSColor = HaruColors.accent,
      onPreview: ((Double) -> Void)? = nil,
      onCommit: @escaping (Double) -> Void
    ) {
      self.value = value
      self.range = range
      self.step = step
      self.unit = unit
      self.defaultValue = defaultValue
      self.onPreview = onPreview
      self.onCommit = onCommit
      super.init(frame: .zero)

      let root = NSStackView()
      root.orientation = .vertical
      root.alignment = .leading
      root.spacing = 6
      root.translatesAutoresizingMaskIntoConstraints = false

      if showsHeader {
        let header = NSStackView()
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 6
        header.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.stringValue = title
        titleLabel.font = HaruTypography.controlMedium
        titleLabel.textColor = HaruColors.textPrimary

        readoutLabel.font = .monospacedDigitSystemFont(ofSize: HaruTypography.supporting.pointSize, weight: .regular)
        readoutLabel.textColor = HaruColors.textSecondary

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        header.addArrangedSubview(titleLabel)
        header.addArrangedSubview(spacer)
        header.addArrangedSubview(readoutLabel)

        if let defaultValue {
          let button = HaruButton("Reset", variant: .ghost, scale: .compact) { [weak self] in
            guard let self else { return }
            self.slider.doubleValue = defaultValue
            self.value = defaultValue
            self.updateReadout()
            self.onPreview?(defaultValue)
            self.onCommit(defaultValue)
          }
          header.addArrangedSubview(button)
          self.resetButton = button
        }
        root.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
      }

      slider.minValue = range.lowerBound
      slider.maxValue = range.upperBound
      slider.doubleValue = value
      slider.isContinuous = true
      slider.trackFillColor = accent
      slider.target = self
      slider.action = #selector(handleSlider(_:))
      slider.setAccessibilityLabel(title)
      root.addArrangedSubview(slider)
      slider.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

      addSubview(root)
      NSLayoutConstraint.activate([
        root.leadingAnchor.constraint(equalTo: leadingAnchor),
        root.trailingAnchor.constraint(equalTo: trailingAnchor),
        root.topAnchor.constraint(equalTo: topAnchor),
        root.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
      updateReadout()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func handleSlider(_ sender: NSSlider) {
      var next = sender.doubleValue
      if let step, step > 0 {
        next = (next / step).rounded() * step
        next = min(max(next, range.lowerBound), range.upperBound)
        sender.doubleValue = next
      }
      let eventType = NSApp.currentEvent?.type
      let finished = eventType == .leftMouseUp || eventType == .keyUp || eventType == nil
      isDragging = !finished
      updateReadout()
      if finished {
        value = next
        onCommit(next)
      } else {
        onPreview?(next)
      }
    }

    private func updateReadout() {
      let current = slider.doubleValue
      let digits = (step ?? 1) < 1 ? 1 : 0
      let text = HaruNumericParser.format(current, maxFractionDigits: digits)
      let formatted = unit.isEmpty ? text : "\(text) \(unit)"
      readoutLabel.stringValue = formatted
      slider.setAccessibilityValue(formatted)
      if let defaultValue {
        resetButton?.isHidden = abs(current - defaultValue) <= 0.0001
      }
    }
  }
#else
  /// Native UIKit slider with live preview separated from final persistence on commit,
  /// formatted readout, and optional reset action.
  final class HaruSlider: UIView {
    var value: Double {
      didSet {
        if !isDragging {
          slider.value = Float(value)
          updateReadout()
        }
      }
    }
    var onPreview: ((Double) -> Void)?
    var onCommit: (Double) -> Void

    private let range: ClosedRange<Double>
    private let step: Double?
    private let unit: String
    private let defaultValue: Double?
    private var isDragging = false

    private let titleLabel = UILabel()
    private let readoutLabel = UILabel()
    private var resetButton: HaruButton?
    private let slider = UISlider()

    init(
      title: String,
      value: Double,
      in range: ClosedRange<Double>,
      step: Double? = nil,
      unit: String = "",
      defaultValue: Double? = nil,
      showsHeader: Bool = true,
      accent: UIColor = HaruColors.accent,
      onPreview: ((Double) -> Void)? = nil,
      onCommit: @escaping (Double) -> Void
    ) {
      self.value = value
      self.range = range
      self.step = step
      self.unit = unit
      self.defaultValue = defaultValue
      self.onPreview = onPreview
      self.onCommit = onCommit
      super.init(frame: .zero)

      let root = UIStackView()
      root.axis = .vertical
      root.spacing = 6
      root.translatesAutoresizingMaskIntoConstraints = false

      if showsHeader {
        let header = UIStackView()
        header.axis = .horizontal
        header.alignment = .center
        header.spacing = 6

        titleLabel.text = title
        titleLabel.font = HaruTypography.controlMedium
        titleLabel.textColor = HaruColors.textPrimary

        readoutLabel.font = .monospacedDigitSystemFont(ofSize: HaruTypography.supporting.pointSize, weight: .regular)
        readoutLabel.textColor = HaruColors.textSecondary

        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        header.addArrangedSubview(titleLabel)
        header.addArrangedSubview(spacer)
        header.addArrangedSubview(readoutLabel)

        if let defaultValue {
          let button = HaruButton("Reset", variant: .ghost, scale: .compact) { [weak self] in
            guard let self else { return }
            self.slider.value = Float(defaultValue)
            self.value = defaultValue
            self.updateReadout()
            self.onPreview?(defaultValue)
            self.onCommit(defaultValue)
          }
          header.addArrangedSubview(button)
          self.resetButton = button
        }
        root.addArrangedSubview(header)
      }

      slider.minimumValue = Float(range.lowerBound)
      slider.maximumValue = Float(range.upperBound)
      slider.value = Float(value)
      slider.minimumTrackTintColor = accent
      slider.accessibilityLabel = title
      slider.addTarget(self, action: #selector(handleChanged), for: .valueChanged)
      slider.addTarget(self, action: #selector(handleTouchUp), for: [.touchUpInside, .touchUpOutside, .touchCancel])
      root.addArrangedSubview(slider)

      addSubview(root)
      NSLayoutConstraint.activate([
        root.leadingAnchor.constraint(equalTo: leadingAnchor),
        root.trailingAnchor.constraint(equalTo: trailingAnchor),
        root.topAnchor.constraint(equalTo: topAnchor),
        root.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
      updateReadout()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func handleChanged() {
      isDragging = true
      let next = snappedValue(Double(slider.value))
      slider.value = Float(next)
      updateReadout()
      onPreview?(next)
    }

    @objc private func handleTouchUp() {
      isDragging = false
      let next = snappedValue(Double(slider.value))
      slider.value = Float(next)
      value = next
      updateReadout()
      onCommit(next)
    }

    private func snappedValue(_ raw: Double) -> Double {
      guard let step, step > 0 else { return raw }
      let snapped = (raw / step).rounded() * step
      return min(max(snapped, range.lowerBound), range.upperBound)
    }

    private func updateReadout() {
      let current = Double(slider.value)
      let digits = (step ?? 1) < 1 ? 1 : 0
      let text = HaruNumericParser.format(current, maxFractionDigits: digits)
      let formatted = unit.isEmpty ? text : "\(text) \(unit)"
      readoutLabel.text = formatted
      slider.accessibilityValue = formatted
      if let defaultValue {
        resetButton?.isHidden = abs(current - defaultValue) <= 0.0001
      }
    }
  }
#endif

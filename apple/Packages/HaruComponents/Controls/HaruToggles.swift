#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

// MARK: - HaruCheckbox

#if os(macOS)
  /// Native AppKit checkbox control for checklists and item selection.
  final class HaruCheckbox: NSButton {
    var isOn: Bool {
      get { state == .on }
      set {
        state = newValue ? .on : .off
        refreshAppearance()
      }
    }
    var accent: NSColor = HaruColors.accent { didSet { refreshAppearance() } }
    var onChange: ((Bool) -> Void)?

    private let scale: HaruControlScale
    private var tracking: NSTrackingArea?
    private var isHovered = false

    init(
      title: String,
      isOn: Bool = false,
      scale: HaruControlScale = .compact,
      accent: NSColor = HaruColors.accent,
      onChange: ((Bool) -> Void)? = nil
    ) {
      self.scale = scale
      self.accent = accent
      self.onChange = onChange
      super.init(frame: .zero)
      setButtonType(.toggle)
      self.title = title
      self.state = isOn ? .on : .off
      self.isBordered = false
      self.imagePosition = .imageLeading
      self.alignment = .left
      self.target = self
      self.action = #selector(handleToggle)
      self.setAccessibilityRole(.checkBox)
      self.translatesAutoresizingMaskIntoConstraints = false
      heightAnchor.constraint(greaterThanOrEqualToConstant: scale.minHeight).isActive = true
      refreshAppearance()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func handleToggle() {
      refreshAppearance()
      onChange?(isOn)
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      let area = NSTrackingArea(
        rect: .zero,
        options: [.inVisibleRect, .mouseEnteredAndExited, .activeInKeyWindow],
        owner: self,
        userInfo: nil
      )
      addTrackingArea(area)
      tracking = area
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true; refreshAppearance() }
    override func mouseExited(with event: NSEvent) { isHovered = false; refreshAppearance() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); refreshAppearance() }

    private func refreshAppearance() {
      let symbol = isOn ? "checkmark.square.fill" : "square"
      image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      contentTintColor = isOn ? accent : (isHovered ? HaruColors.textSecondary : HaruColors.textTertiary)
      toolTip = isOn ? "Uncheck" : "Check"
      attributedTitle = NSAttributedString(
        string: title,
        attributes: [
          .font: scale.font,
          .foregroundColor: HaruColors.textPrimary,
        ]
      )
      alphaValue = isEnabled ? 1.0 : 0.45
    }
  }
#else
  /// Native UIKit checkbox control for checklists and item selection.
  final class HaruCheckbox: UIButton {
    var isOn: Bool {
      didSet { refreshAppearance() }
    }
    var accent: UIColor = HaruColors.accent { didSet { refreshAppearance() } }
    var onChange: ((Bool) -> Void)?

    private let scale: HaruControlScale

    init(
      title: String,
      isOn: Bool = false,
      scale: HaruControlScale = .compact,
      accent: UIColor = HaruColors.accent,
      onChange: ((Bool) -> Void)? = nil
    ) {
      self.isOn = isOn
      self.scale = scale
      self.accent = accent
      self.onChange = onChange
      super.init(frame: .zero)
      setTitle(title, for: .normal)
      contentHorizontalAlignment = .leading
      translatesAutoresizingMaskIntoConstraints = false
      heightAnchor.constraint(greaterThanOrEqualToConstant: scale.minHeight).isActive = true
      addAction(UIAction { [weak self] _ in
        guard let self else { return }
        self.isOn.toggle()
        self.onChange?(self.isOn)
      }, for: .touchUpInside)
      refreshAppearance()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func refreshAppearance() {
      let symbol = isOn ? "checkmark.square.fill" : "square"
      let config = UIImage.SymbolConfiguration(pointSize: HaruMetrics.iconSize + 2, weight: .medium)
      setImage(UIImage(systemName: symbol, withConfiguration: config), for: .normal)
      tintColor = isOn ? accent : HaruColors.textTertiary
      titleLabel?.font = scale.font
      setTitleColor(HaruColors.textPrimary, for: .normal)
      accessibilityValue = isOn ? "Checked" : "Unchecked"
      alpha = isEnabled ? 1.0 : 0.45
    }
  }
#endif

// MARK: - HaruSegmentedControl

#if os(macOS)
  /// Token-backed native AppKit segmented control for switching between peer modes.
  final class HaruSegmentedControl<Option: Hashable>: NSView {
    struct Segment: Identifiable {
      let value: Option
      let title: String
      let systemImage: String?
      let help: String?
      var id: Option { value }

      init(_ value: Option, title: String, systemImage: String? = nil, help: String? = nil) {
        self.value = value
        self.title = title
        self.systemImage = systemImage
        self.help = help
      }
    }

    var selection: Option { didSet { refreshSegments() } }
    var accent: NSColor = HaruColors.accent { didSet { refreshSegments() } }
    var onSelect: (Option) -> Void

    private let segments: [Segment]
    private let scale: HaruControlScale
    private let expand: Bool
    private let iconOnly: Bool
    private let stack = NSStackView()
    private var buttons: [(Option, NSButton)] = []

    init(
      segments: [Segment],
      selection: Option,
      scale: HaruControlScale = .compact,
      expand: Bool = false,
      iconOnly: Bool = false,
      accent: NSColor = HaruColors.accent,
      onSelect: @escaping (Option) -> Void
    ) {
      self.segments = segments
      self.selection = selection
      self.scale = scale
      self.expand = expand
      self.iconOnly = iconOnly
      self.accent = accent
      self.onSelect = onSelect
      super.init(frame: .zero)

      wantsLayer = true
      translatesAutoresizingMaskIntoConstraints = false

      stack.orientation = .horizontal
      stack.alignment = .centerY
      stack.spacing = 2
      stack.distribution = expand ? .fillEqually : .gravityAreas
      stack.translatesAutoresizingMaskIntoConstraints = false
      addSubview(stack)

      NSLayoutConstraint.activate([
        stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 3),
        stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -3),
        stack.topAnchor.constraint(equalTo: topAnchor, constant: 3),
        stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
      ])

      for (index, segment) in segments.enumerated() {
        let btn = HaruTooltipNSButton(title: iconOnly && segment.systemImage != nil ? "" : segment.title, target: self, action: #selector(handlePress(_:)))
        btn.tag = index
        btn.isBordered = false
        btn.wantsLayer = true
        btn.haruTip = segment.help.map { HaruTooltipContent(title: $0) }
        btn.setAccessibilityLabel(segment.title)
        if let icon = segment.systemImage {
          btn.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
          btn.imagePosition = (iconOnly || segment.title.isEmpty) ? .imageOnly : .imageLeading
        }
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.heightAnchor.constraint(greaterThanOrEqualToConstant: max(24, scale.minHeight - 4)).isActive = true
        stack.addArrangedSubview(btn)
        buttons.append((segment.value, btn))
      }

      refreshSegments()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize {
      let fitted = stack.fittingSize
      return NSSize(
        width: ceil(fitted.width) + 6,
        height: max(scale.minHeight, ceil(fitted.height) + 6))
    }

    @objc private func handlePress(_ sender: NSButton) {
      guard segments.indices.contains(sender.tag) else { return }
      let next = segments[sender.tag].value
      selection = next
      onSelect(next)
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      refreshSegments()
    }

    private func refreshSegments() {
      let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
      effectiveAppearance.performAsCurrentDrawingAppearance {
        layer?.backgroundColor = HaruColors.surfaceInput.cgColor
        layer?.cornerRadius = HaruMetrics.cornerRadius + 2
        layer?.borderColor = HaruColors.borderSubtle.cgColor
        layer?.borderWidth = 0.75
      }

      for (value, btn) in buttons {
        let active = value == selection
        effectiveAppearance.performAsCurrentDrawingAppearance {
          btn.layer?.backgroundColor = active ? HaruColors.surfaceBase.cgColor : NSColor.clear.cgColor
          btn.layer?.cornerRadius = HaruMetrics.cornerRadius
          btn.layer?.borderColor = active
            ? (contrast ? HaruColors.borderStrong : HaruColors.borderSubtle).cgColor
            : NSColor.clear.cgColor
          btn.layer?.borderWidth = active ? 0.75 : 0
        }
        btn.contentTintColor = active ? accent : HaruColors.textSecondary
        if !btn.title.isEmpty {
          btn.attributedTitle = NSAttributedString(
            string: btn.title,
            attributes: [
              .font: active ? scale.mediumFont : scale.font,
              .foregroundColor: active ? HaruColors.textPrimary : HaruColors.textSecondary,
            ]
          )
        }
        btn.setAccessibilitySelected(active)
      }
      invalidateIntrinsicContentSize()
      superview?.needsLayout = true
    }
  }
#else
  /// Token-backed native UIKit segmented control for switching between peer modes.
  final class HaruSegmentedControl<Option: Hashable>: UIView {
    struct Segment: Identifiable {
      let value: Option
      let title: String
      let systemImage: String?
      let help: String?
      var id: Option { value }

      init(_ value: Option, title: String, systemImage: String? = nil, help: String? = nil) {
        self.value = value
        self.title = title
        self.systemImage = systemImage
        self.help = help
      }
    }

    var selection: Option { didSet { refreshSegments() } }
    var accent: UIColor = HaruColors.accent { didSet { refreshSegments() } }
    var onSelect: (Option) -> Void

    private let segments: [Segment]
    private let scale: HaruControlScale
    private let iconOnly: Bool
    private let stack = UIStackView()
    private var buttons: [(Option, UIButton)] = []

    init(
      segments: [Segment],
      selection: Option,
      scale: HaruControlScale = .compact,
      expand: Bool = false,
      iconOnly: Bool = false,
      accent: UIColor = HaruColors.accent,
      onSelect: @escaping (Option) -> Void
    ) {
      self.segments = segments
      self.selection = selection
      self.scale = scale
      self.iconOnly = iconOnly
      self.accent = accent
      self.onSelect = onSelect
      super.init(frame: .zero)

      backgroundColor = HaruColors.surfaceInput
      layer.cornerRadius = HaruMetrics.cornerRadius + 2
      layer.cornerCurve = .continuous
      layer.borderColor = HaruColors.borderSubtle.cgColor
      layer.borderWidth = 0.75
      translatesAutoresizingMaskIntoConstraints = false

      stack.axis = .horizontal
      stack.alignment = .fill
      stack.spacing = 2
      stack.distribution = expand ? .fillEqually : .fillProportionally
      stack.translatesAutoresizingMaskIntoConstraints = false
      addSubview(stack)

      NSLayoutConstraint.activate([
        stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 3),
        stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -3),
        stack.topAnchor.constraint(equalTo: topAnchor, constant: 3),
        stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
      ])

      for segment in segments {
        let btn = UIButton(type: .system)
        if !iconOnly || segment.systemImage == nil {
          btn.setTitle(segment.title, for: .normal)
        }
        if let icon = segment.systemImage {
          let config = UIImage.SymbolConfiguration(pointSize: HaruMetrics.iconSize - 1, weight: .medium)
          btn.setImage(UIImage(systemName: icon, withConfiguration: config), for: .normal)
        }
        btn.accessibilityLabel = segment.title
        btn.layer.cornerRadius = HaruMetrics.cornerRadius
        btn.layer.cornerCurve = .continuous
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.heightAnchor.constraint(greaterThanOrEqualToConstant: max(24, scale.minHeight - 4)).isActive = true
        btn.addAction(UIAction { [weak self] _ in
          self?.selection = segment.value
          self?.onSelect(segment.value)
        }, for: .touchUpInside)
        stack.addArrangedSubview(btn)
        buttons.append((segment.value, btn))
      }

      refreshSegments()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func refreshSegments() {
      let contrast = traitCollection.accessibilityContrast == .high
      for (value, btn) in buttons {
        let active = value == selection
        btn.backgroundColor = active ? HaruColors.surfaceBase : .clear
        btn.layer.borderColor = active
          ? (contrast ? HaruColors.borderStrong : HaruColors.borderSubtle).cgColor
          : UIColor.clear.cgColor
        btn.layer.borderWidth = active ? 0.75 : 0
        btn.tintColor = active ? accent : HaruColors.textSecondary
        btn.setTitleColor(active ? HaruColors.textPrimary : HaruColors.textSecondary, for: .normal)
        btn.titleLabel?.font = active ? scale.mediumFont : scale.font
        btn.isSelected = active
      }
    }
  }
#endif

// MARK: - HaruSwitch

#if os(macOS)
  /// Native AppKit binary preference row with domain-tinted switch track.
  final class HaruSwitch: NSView {
    var isOn: Bool {
      get { control.state == .on }
      set {
        control.state = newValue ? .on : .off
        control.refresh(animated: false)
      }
    }
    var isEnabled: Bool {
      get { control.isEnabled }
      set {
        control.isEnabled = newValue
        alphaValue = newValue ? 1 : 0.45
      }
    }
    var onChange: ((Bool) -> Void)?

    private let control: HaruNativeSwitch
    private let scale: HaruControlScale

    init(
      title: String,
      isOn: Bool = false,
      scale: HaruControlScale = .regular,
      accent: NSColor = HaruColors.accent,
      onChange: ((Bool) -> Void)? = nil
    ) {
      self.control = HaruNativeSwitch(label: title, accent: accent)
      self.scale = scale
      self.onChange = onChange
      super.init(frame: .zero)
      control.state = isOn ? .on : .off
      control.target = self
      control.action = #selector(handleToggle)
      control.translatesAutoresizingMaskIntoConstraints = false
      addSubview(control)
      NSLayoutConstraint.activate([
        heightAnchor.constraint(greaterThanOrEqualToConstant: scale.minHeight),
        control.leadingAnchor.constraint(equalTo: leadingAnchor),
        control.trailingAnchor.constraint(equalTo: trailingAnchor),
        control.topAnchor.constraint(equalTo: topAnchor),
        control.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
      control.refresh(animated: false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize {
      let fitted = control.intrinsicContentSize
      return NSSize(width: fitted.width, height: max(scale.minHeight, fitted.height))
    }

    @objc private func handleToggle() {
      control.refresh(animated: true)
      onChange?(control.state == .on)
    }
  }
#else
  /// Native UIKit binary preference row with domain-tinted UISwitch.
  final class HaruSwitch: UIView {
    var isOn: Bool {
      get { toggle.isOn }
      set { toggle.setOn(newValue, animated: false) }
    }
    var onChange: ((Bool) -> Void)?

    private let label = UILabel()
    private let toggle = UISwitch()

    init(
      title: String,
      isOn: Bool = false,
      scale: HaruControlScale = .regular,
      accent: UIColor = HaruColors.accent,
      onChange: ((Bool) -> Void)? = nil
    ) {
      self.onChange = onChange
      super.init(frame: .zero)

      label.text = title
      label.font = scale.font
      label.textColor = HaruColors.textPrimary
      label.numberOfLines = 0

      toggle.isOn = isOn
      toggle.onTintColor = accent
      toggle.accessibilityLabel = title
      toggle.addTarget(self, action: #selector(handleToggle), for: .valueChanged)

      let row = UIStackView(arrangedSubviews: [label, toggle])
      row.axis = .horizontal
      row.alignment = .center
      row.spacing = HaruMetrics.iconTextSpacing + 2
      row.translatesAutoresizingMaskIntoConstraints = false

      addSubview(row)
      NSLayoutConstraint.activate([
        heightAnchor.constraint(greaterThanOrEqualToConstant: scale.minHeight),
        row.leadingAnchor.constraint(equalTo: leadingAnchor),
        row.trailingAnchor.constraint(equalTo: trailingAnchor),
        row.topAnchor.constraint(equalTo: topAnchor),
        row.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func handleToggle() {
      onChange?(toggle.isOn)
    }
  }
#endif

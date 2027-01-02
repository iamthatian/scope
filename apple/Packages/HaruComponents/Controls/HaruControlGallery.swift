#if DEBUG && os(macOS)
  import AppKit

  /// Development-only Control Gallery for evaluating Haru's shared input and control tokens
  /// across domain themes and appearance modes outside feature screens.
  @MainActor
  final class HaruControlGallery: NSView {
    private var domain: Kind = .tasks
    private var swatchLayers: [(CALayer, CALayer, () -> HaruColors.Native)] = []

    override init(frame frameRect: NSRect) {
      super.init(frame: frameRect)
      wantsLayer = true
      buildUI()
      updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      updateColors()
    }

    private func updateColors() {
      effectiveAppearance.performAsCurrentDrawingAppearance {
        layer?.backgroundColor = HaruColors.surfaceBase.cgColor
        for (fillLayer, borderLayer, colorProvider) in swatchLayers {
          fillLayer.backgroundColor = colorProvider().cgColor
          borderLayer.borderColor = HaruColors.borderSubtle.cgColor
        }
      }
    }

    private func buildUI() {
      let stack = NSStackView()
      stack.orientation = .vertical
      stack.alignment = .leading
      stack.spacing = 20
      stack.translatesAutoresizingMaskIntoConstraints = false

      stack.addArrangedSubview(headerSection())
      stack.addArrangedSubview(divider())
      stack.addArrangedSubview(colorsSection())
      stack.addArrangedSubview(divider())
      stack.addArrangedSubview(buttonsSection())
      stack.addArrangedSubview(divider())
      stack.addArrangedSubview(inputsSection())
      stack.addArrangedSubview(divider())
      stack.addArrangedSubview(specializedSection())

      addSubview(stack)
      NSLayoutConstraint.activate([
        stack.topAnchor.constraint(equalTo: topAnchor, constant: 20),
        stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
        stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
        stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -20),
      ])

      for subview in stack.arrangedSubviews {
        subview.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
      }
    }

    private func divider() -> NSView {
      let line = NSView()
      line.wantsLayer = true
      line.layer?.backgroundColor = HaruColors.borderSubtle.cgColor
      line.heightAnchor.constraint(equalToConstant: 1).isActive = true
      return line
    }

    private func sectionHeading(_ text: String) -> NSTextField {
      let label = NSTextField(labelWithString: text)
      label.font = HaruTypography.sectionCaption
      label.textColor = HaruColors.textSecondary
      return label
    }

    private func headerSection() -> NSView {
      let box = NSStackView()
      box.orientation = .vertical
      box.alignment = .leading
      box.spacing = 8

      let title = NSTextField(labelWithString: "Haru Control Gallery")
      title.font = HaruTypography.pageTitle
      title.textColor = HaruColors.textPrimary

      let subtitle = NSTextField(
        labelWithString: "Shared native macOS & iOS input primitives, tokens, and interaction states.")
      subtitle.font = HaruTypography.supporting
      subtitle.textColor = HaruColors.textSecondary

      let segmented = NSSegmentedControl(
        labels: ["Tasks", "Notes", "Journal"],
        trackingMode: .selectOne,
        target: nil,
        action: nil
      )
      segmented.selectedSegment = 0

      box.addArrangedSubview(title)
      box.addArrangedSubview(subtitle)
      box.addArrangedSubview(segmented)
      return box
    }

    private func colorsSection() -> NSView {
      let box = NSStackView()
      box.orientation = .vertical
      box.alignment = .leading
      box.spacing = 10
      box.addArrangedSubview(sectionHeading("SEMANTIC COLORS"))

      let items: [(String, () -> HaruColors.Native)] = [
        ("surfaceInput", { HaruColors.surfaceInput }),
        ("surfaceHover", { HaruColors.surfaceHover }),
        ("surfacePressed", { HaruColors.surfacePressed }),
        ("surfaceSelected", { HaruColors.surfaceSelected }),
        ("surfacePopover", { HaruColors.surfacePopover }),
        ("borderSubtle", { HaruColors.borderSubtle }),
        ("accent", { self.domain.tint }),
        ("destructive", { HaruColors.destructive }),
        ("warning", { HaruColors.validationWarning }),
      ]

      let grid = NSGridView()
      grid.rowSpacing = 8
      grid.columnSpacing = 8
      let columns = 3
      var rowViews: [NSView] = []
      for (index, item) in items.enumerated() {
        rowViews.append(swatchView(name: item.0, colorProvider: item.1))
        if rowViews.count == columns || index == items.count - 1 {
          grid.addRow(with: rowViews)
          rowViews.removeAll()
        }
      }
      box.addArrangedSubview(grid)
      return box
    }

    private func swatchView(name: String, colorProvider: @escaping () -> HaruColors.Native) -> NSView {
      let container = NSView()
      container.wantsLayer = true
      container.layer?.backgroundColor = HaruColors.surfacePopover.cgColor
      container.layer?.cornerRadius = 7
      container.layer?.borderWidth = 0.75
      container.layer?.borderColor = HaruColors.borderSubtle.cgColor

      let chip = NSView()
      chip.wantsLayer = true
      chip.layer?.cornerRadius = 5
      chip.layer?.borderWidth = 0.75
      chip.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        chip.widthAnchor.constraint(equalToConstant: 22),
        chip.heightAnchor.constraint(equalToConstant: 22),
      ])
      if let chipLayer = chip.layer, let containerLayer = container.layer {
        swatchLayers.append((chipLayer, containerLayer, colorProvider))
      }

      let label = NSTextField(labelWithString: name)
      label.font = HaruTypography.supporting
      label.textColor = HaruColors.textPrimary
      label.lineBreakMode = .byTruncatingTail

      let row = NSStackView(views: [chip, label])
      row.orientation = .horizontal
      row.alignment = .centerY
      row.spacing = 8
      row.translatesAutoresizingMaskIntoConstraints = false
      container.addSubview(row)
      NSLayoutConstraint.activate([
        row.topAnchor.constraint(equalTo: container.topAnchor, constant: 6),
        row.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -6),
        row.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 6),
        row.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -8),
        container.widthAnchor.constraint(greaterThanOrEqualToConstant: 160),
      ])
      return container
    }

    private func buttonsSection() -> NSView {
      let box = NSStackView()
      box.orientation = .vertical
      box.alignment = .leading
      box.spacing = 10
      box.addArrangedSubview(sectionHeading("BUTTON ROLES"))

      let primary = NSButton(title: "Primary", target: nil, action: nil)
      primary.bezelStyle = .rounded
      primary.keyEquivalent = "\r"

      let secondary = NSButton(title: "Secondary", target: nil, action: nil)
      secondary.bezelStyle = .rounded

      let disabled = NSButton(title: "Disabled", target: nil, action: nil)
      disabled.bezelStyle = .rounded
      disabled.isEnabled = false

      let chip = NSButton(title: "Filter: Active", target: nil, action: nil)
      chip.bezelStyle = .accessoryBarAction
      chip.state = .on

      let row = NSStackView(views: [primary, secondary, disabled, chip])
      row.orientation = .horizontal
      row.alignment = .centerY
      row.spacing = 8
      box.addArrangedSubview(row)
      return box
    }

    private func inputsSection() -> NSView {
      let box = NSStackView()
      box.orientation = .vertical
      box.alignment = .leading
      box.spacing = 10
      box.addArrangedSubview(sectionHeading("TEXT & SEARCH INPUTS"))

      let search = NSSearchField()
      search.placeholderString = "Search tasks, notes, or commands…"
      search.translatesAutoresizingMaskIntoConstraints = false
      search.widthAnchor.constraint(equalToConstant: 420).isActive = true

      let textField = NSTextField(string: "Haru Unified Input System")
      textField.font = HaruTypography.input
      textField.translatesAutoresizingMaskIntoConstraints = false
      textField.widthAnchor.constraint(equalToConstant: 420).isActive = true

      let secure = NSSecureTextField()
      secure.placeholderString = "Enter encryption passphrase"
      secure.translatesAutoresizingMaskIntoConstraints = false
      secure.widthAnchor.constraint(equalToConstant: 420).isActive = true

      box.addArrangedSubview(search)
      box.addArrangedSubview(textField)
      box.addArrangedSubview(secure)
      return box
    }

    private func specializedSection() -> NSView {
      let box = NSStackView()
      box.orientation = .vertical
      box.alignment = .leading
      box.spacing = 10
      box.addArrangedSubview(sectionHeading("SPECIALIZED INPUTS"))

      let toggleRow = NSStackView()
      toggleRow.orientation = .horizontal
      toggleRow.alignment = .centerY
      toggleRow.spacing = 8
      let toggle = NSSwitch()
      toggle.state = .on
      let toggleLabel = NSTextField(labelWithString: "Automatic updates")
      toggleLabel.font = HaruTypography.compactControl
      toggleLabel.textColor = HaruColors.textPrimary
      toggleRow.addArrangedSubview(toggle)
      toggleRow.addArrangedSubview(toggleLabel)

      let checkbox = NSButton(checkboxWithTitle: "Checklist item", target: nil, action: nil)
      checkbox.state = .on

      let slider = NSSlider(value: 16, minValue: 12, maxValue: 24, target: nil, action: nil)
      slider.translatesAutoresizingMaskIntoConstraints = false
      slider.widthAnchor.constraint(equalToConstant: 240).isActive = true

      box.addArrangedSubview(toggleRow)
      box.addArrangedSubview(checkbox)
      box.addArrangedSubview(slider)
      return box
    }
  }
#endif

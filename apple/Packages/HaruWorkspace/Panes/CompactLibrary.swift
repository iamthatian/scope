#if os(macOS)
  import AppKit

  @MainActor
  final class CompactHeading: NSView {
    init(w: AppModel, title: String) {
      super.init(frame: .zero)
      translatesAutoresizingMaskIntoConstraints = false

      let root = NSStackView()
      root.orientation = .vertical
      root.alignment = .leading
      root.spacing = 6
      root.translatesAutoresizingMaskIntoConstraints = false

      let headerRow = NSStackView()
      headerRow.orientation = .horizontal
      headerRow.alignment = .firstBaseline
      headerRow.spacing = 8

      let titleLabel = NSTextField(labelWithString: title)
      titleLabel.font = .systemFont(ofSize: 28, weight: .bold)
      titleLabel.textColor = HaruColors.textPrimary
      titleLabel.setAccessibilityRole(.staticText)

      let spacer = NSView()
      spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

      let trailingText: String
      #if JOURNAL
        if !w.history && w.scope == .all {
          trailingText = w.day.formatted(date: .abbreviated, time: .omitted)
        } else {
          trailingText = w.visible.count == 1 ? "1 entry" : "\(w.visible.count) entries"
        }
      #elseif TASKS
        if w.scope == .today {
          trailingText = Date().formatted(.dateTime.weekday().month().day())
        } else {
          trailingText = ""
        }
      #else
        trailingText = w.visible.count == 1 ? "1 note" : "\(w.visible.count) notes"
      #endif

      let detailLabel = NSTextField(labelWithString: trailingText)
      detailLabel.font = .systemFont(ofSize: 13)
      detailLabel.textColor = HaruColors.textSecondary
      detailLabel.isHidden = trailingText.isEmpty

      headerRow.addArrangedSubview(titleLabel)
      headerRow.addArrangedSubview(spacer)
      headerRow.addArrangedSubview(detailLabel)
      root.addArrangedSubview(headerRow)
      headerRow.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

      #if TASKS
        if let progress = w.plan.progress[w.group], progress.count == 2 {
          let bar = NSProgressIndicator()
          bar.style = .bar
          bar.isIndeterminate = false
          bar.minValue = 0
          bar.maxValue = Double(max(1, progress[1]))
          bar.doubleValue = Double(progress[0])

          let caption = NSTextField(labelWithString: "\(progress[0]) of \(progress[1]) done")
          caption.font = .systemFont(ofSize: 11)
          caption.textColor = HaruColors.textSecondary

          root.addArrangedSubview(bar)
          root.addArrangedSubview(caption)
          bar.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        }
      #endif

      addSubview(root)
      NSLayoutConstraint.activate([
        root.topAnchor.constraint(equalTo: topAnchor, constant: 6),
        root.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
        root.leadingAnchor.constraint(equalTo: leadingAnchor),
        root.trailingAnchor.constraint(equalTo: trailingAnchor),
      ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
  }

  @MainActor
  final class CompactItem: NSView {
    init(w: AppModel, row: Row, inlineTaskProperties: Bool = false) {
      super.init(frame: .zero)
      translatesAutoresizingMaskIntoConstraints = false

      let root = NSStackView()
      root.orientation = .vertical
      root.alignment = .leading
      root.spacing = 6
      root.translatesAutoresizingMaskIntoConstraints = false

      let titleRow = NSStackView()
      titleRow.orientation = .horizontal
      titleRow.alignment = .centerY
      titleRow.spacing = 6

      #if !JOURNAL
        if row.pinned, let symbol = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "Pinned") {
          let pin = NSImageView(image: symbol)
          pin.contentTintColor = w.kind.tint
          pin.setContentHuggingPriority(.required, for: .horizontal)
          titleRow.addArrangedSubview(pin)
        }
        #if TASKS
          if !inlineTaskProperties || w.listProperties.contains(.identifier),
            let identifier = w.catalog.identifier(for: row, inList: true)
          {
            let idLabel = NSTextField(labelWithString: identifier)
            idLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            idLabel.textColor = HaruColors.textSecondary
            idLabel.setContentHuggingPriority(.required, for: .horizontal)
            titleRow.addArrangedSubview(idLabel)
          }
        #endif
      #endif

      let titleField = NSTextField(wrappingLabelWithString: row.name)
      #if TASKS
        titleField.font = .systemFont(ofSize: 13.5)
        titleField.maximumNumberOfLines = 0
        if row.completed != nil {
          titleField.attributedStringValue = NSAttributedString(
            string: row.name,
            attributes: [.strikethroughStyle: NSUnderlineStyle.single.rawValue]
          )
        }
      #else
        titleField.font = .systemFont(ofSize: 14, weight: .semibold)
        titleField.maximumNumberOfLines = w.kind == .journal ? 1 : 2
      #endif
      titleField.textColor = HaruColors.textPrimary
      titleRow.addArrangedSubview(titleField)

      let spacer = NSView()
      spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
      titleRow.addArrangedSubview(spacer)

      #if TASKS
        if !inlineTaskProperties, let duration = row.estimate {
          let estimate = NSTextField(labelWithString: "\(duration) min")
          estimate.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
          estimate.textColor = HaruColors.textSecondary
          estimate.setContentHuggingPriority(.required, for: .horizontal)
          titleRow.addArrangedSubview(estimate)
        }
      #endif

      root.addArrangedSubview(titleRow)
      titleRow.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

      let previewText: String?
      if let excerpt = w.excerpt(row.id) {
        previewText = String(excerpt.characters)
      } else {
        #if NOTES
          previewText = row.listPreview(matching: w.query)
        #else
          previewText = row.body.isEmpty ? nil : row.body.passage(matching: w.query)
        #endif
      }
      if let previewText, !previewText.isEmpty {
        let preview = NSTextField(wrappingLabelWithString: previewText)
        preview.font = .systemFont(ofSize: 12.5)
        preview.textColor = HaruColors.textSecondary
        preview.maximumNumberOfLines = w.kind == .journal ? 3 : (w.kind == .tasks ? 1 : 2)
        root.addArrangedSubview(preview)
        preview.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
      }

      if !inlineTaskProperties {
        let metaRow = NSStackView()
        metaRow.orientation = .horizontal
        metaRow.alignment = .centerY
        metaRow.spacing = 6

        if let id = row.collectionID {
          if let folderImage = NSImage(systemSymbolName: "folder", accessibilityDescription: nil) {
            let icon = NSImageView(image: folderImage)
            icon.contentTintColor = HaruColors.textSecondary
            metaRow.addArrangedSubview(icon)
          }
          let folderLabel = NSTextField(labelWithString: w.catalog.label(id))
          folderLabel.font = .systemFont(ofSize: 11)
          folderLabel.textColor = HaruColors.textSecondary
          metaRow.addArrangedSubview(folderLabel)
        }

        let dateString: String?
        #if TASKS
          dateString = row.scheduledStart?.formatted(.dateTime.month().day())
        #elseif JOURNAL
          dateString = (w.history || w.scope == .trash) ? row.date.formatted(date: .omitted, time: .shortened) : nil
        #else
          dateString = row.modified.formatted(.dateTime.month().day())
        #endif

        if let dateString {
          let dateLabel = NSTextField(labelWithString: dateString)
          dateLabel.font = .systemFont(ofSize: 11)
          dateLabel.textColor = HaruColors.textSecondary
          metaRow.addArrangedSubview(dateLabel)
        }

        if !metaRow.arrangedSubviews.isEmpty {
          root.addArrangedSubview(metaRow)
        }
      }

      let verticalPadding: CGFloat = w.kind == .tasks ? 2 : 4
      addSubview(root)
      NSLayoutConstraint.activate([
        root.topAnchor.constraint(equalTo: topAnchor, constant: verticalPadding),
        root.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -verticalPadding),
        root.leadingAnchor.constraint(equalTo: leadingAnchor),
        root.trailingAnchor.constraint(equalTo: trailingAnchor),
      ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
  }
#endif

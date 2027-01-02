#if os(macOS)
  import AppKit

  /// Compact, Sonner-inspired toast card supporting Haru's four feedback variants:
  /// informational, reversible (Undo), asynchronous progress, and recoverable failure.
  @MainActor
  final class ToastCard: NSView {
    private let toast: ToastModel
    private let onAction: (FeedbackAction) -> Void
    private let onDismiss: () -> Void
    private let onFocusChanged: (Bool) -> Void

    init(
      toast: ToastModel,
      onAction: @escaping (FeedbackAction) -> Void,
      onDismiss: @escaping () -> Void,
      onFocusChanged: @escaping (Bool) -> Void
    ) {
      self.toast = toast
      self.onAction = onAction
      self.onDismiss = onDismiss
      self.onFocusChanged = onFocusChanged
      super.init(frame: .zero)
      translatesAutoresizingMaskIntoConstraints = false
      wantsLayer = true
      shadow = {
        let s = NSShadow()
        s.shadowBlurRadius = 10
        s.shadowOffset = NSSize(width: 0, height: -3)
        s.shadowColor = HaruColors.blackOverlay(opacity: 0.08)
        return s
      }()
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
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
        layer?.backgroundColor = ToastStyle.cardBackground.cgColor
        layer?.cornerRadius = ToastStyle.cornerRadius
        layer?.borderWidth = 1
        layer?.borderColor = HaruSemantic.divider.cgColor
      }
    }

    private var hasDescription: Bool {
      guard let description = toast.description else { return false }
      return !description.isEmpty
    }

    private func buildUI() {
      let outer = NSStackView()
      outer.orientation = .vertical
      outer.alignment = .leading
      outer.spacing = 6
      outer.translatesAutoresizingMaskIntoConstraints = false

      let mainRow = NSStackView()
      mainRow.orientation = .horizontal
      mainRow.alignment = hasDescription ? .top : .centerY
      mainRow.spacing = 8

      let leading = makeLeadingIndicator()
      mainRow.addArrangedSubview(leading)

      let textColumn = NSStackView()
      textColumn.orientation = .vertical
      textColumn.alignment = .leading
      textColumn.spacing = 2

      let titleLabel = NSTextField(wrappingLabelWithString: toast.displayTitle)
      titleLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
      titleLabel.textColor = HaruColors.textPrimary
      titleLabel.maximumNumberOfLines = 3
      textColumn.addArrangedSubview(titleLabel)

      if hasDescription, let description = toast.description {
        let descLabel = NSTextField(wrappingLabelWithString: description)
        descLabel.font = .systemFont(ofSize: 12)
        descLabel.textColor = HaruColors.textSecondary
        descLabel.maximumNumberOfLines = 2
        textColumn.addArrangedSubview(descLabel)
      }

      mainRow.addArrangedSubview(textColumn)

      if let action = toast.action {
        let button = NSButton(title: action.title, target: self, action: #selector(handleAction))
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.setContentHuggingPriority(.required, for: .horizontal)
        mainRow.addArrangedSubview(button)
      } else if case .determinate(let fraction) = toast.progress {
        let pct = NSTextField(labelWithString: "\(Int(fraction * 100))%")
        pct.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        pct.textColor = HaruColors.textSecondary
        pct.setContentHuggingPriority(.required, for: .horizontal)
        mainRow.addArrangedSubview(pct)
      }

      if toast.dismissible {
        let dismiss = NSButton(frame: .zero)
        dismiss.isBordered = false
        dismiss.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Dismiss")
        dismiss.contentTintColor = HaruColors.textSecondary
        dismiss.target = self
        dismiss.action = #selector(handleDismiss)
        dismiss.setAccessibilityLabel("Dismiss")
        dismiss.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
          dismiss.widthAnchor.constraint(equalToConstant: 20),
          dismiss.heightAnchor.constraint(equalToConstant: 20),
        ])
        mainRow.addArrangedSubview(dismiss)
      }

      outer.addArrangedSubview(mainRow)
      mainRow.widthAnchor.constraint(equalTo: outer.widthAnchor).isActive = true

      if case .determinate(let fraction) = toast.progress {
        let bar = NSProgressIndicator()
        bar.style = .bar
        bar.isIndeterminate = false
        bar.minValue = 0
        bar.maxValue = 1
        bar.doubleValue = fraction
        bar.setAccessibilityValue("\(Int(fraction * 100)) percent")
        outer.addArrangedSubview(bar)
        bar.widthAnchor.constraint(equalTo: outer.widthAnchor).isActive = true
      }

      addSubview(outer)
      NSLayoutConstraint.activate([
        outer.centerYAnchor.constraint(equalTo: centerYAnchor),
        outer.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: ToastStyle.verticalPadding),
        outer.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -ToastStyle.verticalPadding),
        outer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: ToastStyle.horizontalPadding),
        outer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -ToastStyle.horizontalPadding),
        heightAnchor.constraint(greaterThanOrEqualToConstant: ToastStyle.minHeight),
        widthAnchor.constraint(lessThanOrEqualToConstant: ToastStyle.desktopMaxWidth),
      ])
    }

    private func makeLeadingIndicator() -> NSView {
      if toast.progress != nil {
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.startAnimation(nil)
        spinner.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
          spinner.widthAnchor.constraint(equalToConstant: 14),
          spinner.heightAnchor.constraint(equalToConstant: 14),
        ])
        return spinner
      }

      let imageView = NSImageView()
      imageView.image = NSImage(systemSymbolName: toast.symbol, accessibilityDescription: nil)
      imageView.contentTintColor = ToastStyle.iconColor(for: toast.severity)
      imageView.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        imageView.widthAnchor.constraint(equalToConstant: 16),
        imageView.heightAnchor.constraint(equalToConstant: 16),
      ])
      return imageView
    }

    @objc private func handleAction() {
      guard let action = toast.action else { return }
      onAction(action)
    }

    @objc private func handleDismiss() {
      onDismiss()
    }
  }
#else
  import UIKit

  /// Compact, Sonner-inspired toast card supporting Haru's four feedback variants:
  /// informational, reversible (Undo), asynchronous progress, and recoverable failure.
  @MainActor
  final class ToastCard: UIView {
    private let toast: ToastModel
    private let onAction: (FeedbackAction) -> Void
    private let onDismiss: () -> Void
    private let onFocusChanged: (Bool) -> Void

    init(
      toast: ToastModel,
      onAction: @escaping (FeedbackAction) -> Void,
      onDismiss: @escaping () -> Void,
      onFocusChanged: @escaping (Bool) -> Void
    ) {
      self.toast = toast
      self.onAction = onAction
      self.onDismiss = onDismiss
      self.onFocusChanged = onFocusChanged
      super.init(frame: .zero)
      translatesAutoresizingMaskIntoConstraints = false
      backgroundColor = ToastStyle.cardBackground
      layer.cornerRadius = ToastStyle.cornerRadius
      layer.cornerCurve = .continuous
      layer.borderWidth = 1
      layer.borderColor = HaruSemantic.divider.cgColor
      layer.shadowColor = HaruColors.blackOverlay(opacity: 0.08).cgColor
      layer.shadowRadius = 10
      layer.shadowOffset = CGSize(width: 0, height: 3)
      layer.shadowOpacity = 1
      buildUI()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private var hasDescription: Bool {
      guard let description = toast.description else { return false }
      return !description.isEmpty
    }

    private func buildUI() {
      let outer = UIStackView()
      outer.axis = .vertical
      outer.alignment = .fill
      outer.spacing = 6
      outer.translatesAutoresizingMaskIntoConstraints = false

      let mainRow = UIStackView()
      mainRow.axis = .horizontal
      mainRow.alignment = hasDescription ? .top : .center
      mainRow.spacing = 8

      if toast.progress != nil {
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.startAnimating()
        mainRow.addArrangedSubview(spinner)
      } else {
        let icon = UIImageView(image: UIImage(systemName: toast.symbol))
        icon.tintColor = ToastStyle.iconColor(for: toast.severity)
        icon.contentMode = .scaleAspectFit
        icon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
          icon.widthAnchor.constraint(equalToConstant: 16),
          icon.heightAnchor.constraint(equalToConstant: 16),
        ])
        mainRow.addArrangedSubview(icon)
      }

      let textColumn = UIStackView()
      textColumn.axis = .vertical
      textColumn.spacing = 2

      let titleLabel = UILabel()
      titleLabel.text = toast.displayTitle
      titleLabel.font = .preferredFont(forTextStyle: .subheadline)
      titleLabel.textColor = HaruColors.textPrimary
      titleLabel.numberOfLines = 3
      textColumn.addArrangedSubview(titleLabel)

      if hasDescription, let description = toast.description {
        let descLabel = UILabel()
        descLabel.text = description
        descLabel.font = .preferredFont(forTextStyle: .footnote)
        descLabel.textColor = HaruColors.textSecondary
        descLabel.numberOfLines = 2
        textColumn.addArrangedSubview(descLabel)
      }

      mainRow.addArrangedSubview(textColumn)

      if let action = toast.action {
        var config = UIButton.Configuration.bordered()
        config.title = action.title
        config.buttonSize = .small
        let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
          self?.onAction(action)
        })
        mainRow.addArrangedSubview(button)
      } else if case .determinate(let fraction) = toast.progress {
        let pct = UILabel()
        pct.text = "\(Int(fraction * 100))%"
        pct.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        pct.textColor = HaruColors.textSecondary
        mainRow.addArrangedSubview(pct)
      }

      if toast.dismissible {
        let dismiss = UIButton(type: .system, primaryAction: UIAction { [weak self] _ in
          self?.onDismiss()
        })
        dismiss.setImage(UIImage(systemName: "xmark"), for: .normal)
        dismiss.tintColor = HaruColors.textSecondary
        dismiss.accessibilityLabel = "Dismiss"
        mainRow.addArrangedSubview(dismiss)
      }

      outer.addArrangedSubview(mainRow)

      if case .determinate(let fraction) = toast.progress {
        let bar = UIProgressView(progressViewStyle: .default)
        bar.progress = Float(fraction)
        bar.progressTintColor = ToastStyle.iconColor(for: toast.severity)
        outer.addArrangedSubview(bar)
      }

      addSubview(outer)
      NSLayoutConstraint.activate([
        outer.centerYAnchor.constraint(equalTo: centerYAnchor),
        outer.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: ToastStyle.verticalPadding),
        outer.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -ToastStyle.verticalPadding),
        outer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: ToastStyle.horizontalPadding),
        outer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -ToastStyle.horizontalPadding),
        heightAnchor.constraint(greaterThanOrEqualToConstant: ToastStyle.minHeight),
        widthAnchor.constraint(lessThanOrEqualToConstant: ToastStyle.mobileMaxWidth),
      ])
    }
  }
#endif

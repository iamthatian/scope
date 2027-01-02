import Foundation

#if os(macOS)
  import AppKit

  private struct NoticeSignature: Equatable {
    let title: String
    let detail: String?
    let symbol: String
    let severity: FeedbackSeverity
    let actionTitle: String?

    init(_ item: FeedbackItem) {
      title = item.title
      detail = item.detail
      symbol = item.symbol
      severity = item.severity
      actionTitle = item.action?.title
    }
  }

  // MARK: - Contextual Inline Notice

  /// Persistent condition displayed inside the affected feature (e.g. Focus or reminder settings).
  /// Neutral surface, no global banner, no layout-jarring red bar.
  @MainActor
  final class InlineNotice: NSView {
    private var item: FeedbackItem
    private let onAction: ((FeedbackAction) -> Void)?
    private var signature: NoticeSignature?
    private var content: NSStackView?

    init(item: FeedbackItem, onAction: ((FeedbackAction) -> Void)? = nil) {
      self.item = item
      self.onAction = onAction
      super.init(frame: .zero)
      wantsLayer = true
      layer?.cornerRadius = ToastStyle.noticeCornerRadius
      layer?.cornerCurve = .continuous
      layer?.borderWidth = 1
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      rebuild()
      updateColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Programmatic feedback notice") }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      updateColors()
    }

    func update(_ item: FeedbackItem) {
      self.item = item
      refreshContentIfNeeded()
    }

    private func updateColors() {
      effectiveAppearance.performAsCurrentDrawingAppearance {
        layer?.backgroundColor = ToastStyle.noticeBackground.cgColor
        layer?.borderColor = HaruColors.divider.cgColor
      }
    }

    private func refreshContentIfNeeded() {
      let next = NoticeSignature(item)
      guard next != signature else { return }
      rebuild()
    }

    private func rebuild() {
      let next = NoticeSignature(item)
      signature = next
      content?.removeFromSuperview()

      let outer = NSStackView()
      outer.orientation = .vertical
      outer.alignment = .leading
      outer.spacing = 8
      outer.translatesAutoresizingMaskIntoConstraints = false

      let top = NSStackView()
      top.orientation = .horizontal
      top.alignment = .top
      top.spacing = 9
      top.translatesAutoresizingMaskIntoConstraints = false

      let icon = NSImageView()
      icon.image = NSImage(systemSymbolName: item.symbol, accessibilityDescription: nil)
      icon.contentTintColor = ToastStyle.iconColor(for: item.severity)
      icon.setAccessibilityElement(false)
      icon.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        icon.widthAnchor.constraint(equalToConstant: 16),
        icon.heightAnchor.constraint(equalToConstant: 16),
      ])

      let text = NSStackView()
      text.orientation = .vertical
      text.alignment = .leading
      text.spacing = 3
      text.setContentHuggingPriority(.defaultLow, for: .horizontal)

      let title = NSTextField(wrappingLabelWithString: item.title)
      title.font = .systemFont(ofSize: 13, weight: .medium)
      title.textColor = HaruColors.textPrimary
      title.maximumNumberOfLines = 0
      text.addArrangedSubview(title)

      if let detail = item.detail?.trimmingCharacters(in: .whitespacesAndNewlines),
        !detail.isEmpty
      {
        let label = NSTextField(wrappingLabelWithString: detail)
        label.font = .systemFont(ofSize: 12)
        label.textColor = HaruColors.textSecondary
        label.maximumNumberOfLines = 0
        text.addArrangedSubview(label)
      }

      top.addArrangedSubview(icon)
      top.addArrangedSubview(text)
      outer.addArrangedSubview(top)
      top.widthAnchor.constraint(equalTo: outer.widthAnchor).isActive = true

      if item.action != nil {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        let leading = NSView()
        leading.translatesAutoresizingMaskIntoConstraints = false
        leading.widthAnchor.constraint(equalToConstant: 24).isActive = true
        row.addArrangedSubview(leading)
        let button = HaruButton(
          item.action?.title ?? "",
          variant: .secondary,
          scale: .compact
        ) { [weak self] in
          self?.performAction()
        }
        row.addArrangedSubview(button)
        outer.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: outer.widthAnchor).isActive = true
      }

      addSubview(outer)
      NSLayoutConstraint.activate([
        outer.topAnchor.constraint(equalTo: topAnchor, constant: ToastStyle.noticeVerticalPadding),
        outer.bottomAnchor.constraint(
          equalTo: bottomAnchor, constant: -ToastStyle.noticeVerticalPadding),
        outer.leadingAnchor.constraint(
          equalTo: leadingAnchor, constant: ToastStyle.noticeHorizontalPadding),
        outer.trailingAnchor.constraint(
          equalTo: trailingAnchor, constant: -ToastStyle.noticeHorizontalPadding),
      ])
      content = outer
    }

    private func performAction() {
      guard let action = item.action else { return }
      if let onAction {
        onAction(action)
      } else {
        action.handler()
      }
    }
  }

  // MARK: - Passive Status Indicator

  /// Quiet background status indicator (Offline / Syncing / Synced) that never interrupts.
  @MainActor
  final class StatusIndicator: NSView {
    private var title = ""
    private var detail: String?
    private var symbol = ""
    private var tint = HaruColors.textSecondary
    private var content: NSStackView?

    init(status: FeedbackStatus) {
      super.init(frame: .zero)
      configure()
      apply(status: status)
    }

    init(item: FeedbackItem) {
      super.init(frame: .zero)
      configure()
      apply(item: item)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Programmatic status indicator") }

    private func configure() {
      wantsLayer = true
      layer?.cornerCurve = .continuous
      layer?.borderWidth = 0.75
      setAccessibilityElement(true)
      setAccessibilityRole(.staticText)
      updateColors()
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      updateColors()
    }

    override func layout() {
      super.layout()
      layer?.cornerRadius = bounds.height / 2
    }

    func update(status: FeedbackStatus) {
      apply(status: status)
    }

    func update(item: FeedbackItem) {
      apply(item: item)
    }

    private func apply(status: FeedbackStatus) {
      isHidden = status == .idle
      title = status.title
      detail = nil
      symbol = status.symbol
      tint =
        status == .offline
        ? HaruColors.statusWaiting
        : HaruColors.textSecondary
      rebuild()
      updateAccessibility()
    }

    private func apply(item: FeedbackItem) {
      isHidden = item.presentation == .none
      title = item.title
      detail = item.detail
      symbol = item.symbol
      tint =
        item.severity == .neutral
        ? HaruColors.textSecondary
        : ToastStyle.iconColor(for: item.severity)
      rebuild()
      updateAccessibility()
    }

    private func updateColors() {
      effectiveAppearance.performAsCurrentDrawingAppearance {
        layer?.backgroundColor = ToastStyle.noticeBackground.cgColor
        layer?.borderColor = HaruColors.divider.cgColor
      }
    }

    private func updateAccessibility() {
      setAccessibilityLabel(title)
      setAccessibilityHelp(detail)
    }

    private func rebuild() {
      content?.removeFromSuperview()
      content = nil
      guard !isHidden else { return }

      let row = NSStackView()
      row.orientation = .horizontal
      row.alignment = .centerY
      row.spacing = 5
      row.translatesAutoresizingMaskIntoConstraints = false

      let icon = NSImageView()
      icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      icon.contentTintColor = tint
      icon.setAccessibilityElement(false)
      icon.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        icon.widthAnchor.constraint(equalToConstant: 12),
        icon.heightAnchor.constraint(equalToConstant: 12),
      ])

      let label = NSTextField(labelWithString: title)
      label.font = .systemFont(ofSize: 11, weight: .medium)
      label.textColor = HaruColors.textSecondary
      label.lineBreakMode = .byTruncatingTail

      row.addArrangedSubview(icon)
      row.addArrangedSubview(label)
      addSubview(row)
      NSLayoutConstraint.activate([
        row.topAnchor.constraint(equalTo: topAnchor, constant: ToastStyle.statusVerticalPadding),
        row.bottomAnchor.constraint(
          equalTo: bottomAnchor, constant: -ToastStyle.statusVerticalPadding),
        row.leadingAnchor.constraint(
          equalTo: leadingAnchor, constant: ToastStyle.statusHorizontalPadding),
        row.trailingAnchor.constraint(
          equalTo: trailingAnchor, constant: -ToastStyle.statusHorizontalPadding),
      ])
      content = row
      needsLayout = true
    }
  }
#else
  import UIKit

  private struct NoticeSignature: Equatable {
    let title: String
    let detail: String?
    let symbol: String
    let severity: FeedbackSeverity
    let actionTitle: String?

    init(_ item: FeedbackItem) {
      title = item.title
      detail = item.detail
      symbol = item.symbol
      severity = item.severity
      actionTitle = item.action?.title
    }
  }

  // MARK: - Contextual Inline Notice

  /// Persistent condition displayed inside the affected feature (e.g. Focus or reminder settings).
  /// Neutral surface, no global banner, no layout-jarring red bar.
  @MainActor
  final class InlineNotice: UIView {
    private var item: FeedbackItem
    private let onAction: ((FeedbackAction) -> Void)?
    private var signature: NoticeSignature?
    private var content: UIStackView?

    init(item: FeedbackItem, onAction: ((FeedbackAction) -> Void)? = nil) {
      self.item = item
      self.onAction = onAction
      super.init(frame: .zero)
      backgroundColor = ToastStyle.noticeBackground
      layer.cornerRadius = ToastStyle.noticeCornerRadius
      layer.cornerCurve = .continuous
      layer.borderWidth = 1
      layer.borderColor = HaruColors.divider.cgColor
      rebuild()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Programmatic feedback notice") }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
      super.traitCollectionDidChange(previousTraitCollection)
      backgroundColor = ToastStyle.noticeBackground
      layer.borderColor = HaruColors.divider.cgColor
    }

    func update(_ item: FeedbackItem) {
      self.item = item
      let next = NoticeSignature(item)
      guard next != signature else { return }
      rebuild()
    }

    private func rebuild() {
      signature = NoticeSignature(item)
      content?.removeFromSuperview()

      let outer = UIStackView()
      outer.axis = .vertical
      outer.alignment = .fill
      outer.spacing = 8
      outer.translatesAutoresizingMaskIntoConstraints = false

      let top = UIStackView()
      top.axis = .horizontal
      top.alignment = .top
      top.spacing = 9

      let icon = UIImageView(image: UIImage(systemName: item.symbol))
      icon.tintColor = ToastStyle.iconColor(for: item.severity)
      icon.contentMode = .scaleAspectFit
      icon.isAccessibilityElement = false
      icon.setContentHuggingPriority(.required, for: .horizontal)
      icon.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        icon.widthAnchor.constraint(equalToConstant: 16),
        icon.heightAnchor.constraint(equalToConstant: 16),
      ])

      let text = UIStackView()
      text.axis = .vertical
      text.alignment = .fill
      text.spacing = 3

      let title = UILabel()
      title.text = item.title
      title.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(
        for: .systemFont(ofSize: 15, weight: .medium))
      title.adjustsFontForContentSizeCategory = true
      title.textColor = HaruColors.textPrimary
      title.numberOfLines = 0
      text.addArrangedSubview(title)

      if let detail = item.detail?.trimmingCharacters(in: .whitespacesAndNewlines),
        !detail.isEmpty
      {
        let label = UILabel()
        label.text = detail
        label.font = .preferredFont(forTextStyle: .footnote)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = HaruColors.textSecondary
        label.numberOfLines = 0
        text.addArrangedSubview(label)
      }

      top.addArrangedSubview(icon)
      top.addArrangedSubview(text)
      outer.addArrangedSubview(top)

      if item.action != nil {
        let row = UIStackView()
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 0
        let leading = UIView()
        leading.translatesAutoresizingMaskIntoConstraints = false
        leading.widthAnchor.constraint(equalToConstant: 24).isActive = true
        row.addArrangedSubview(leading)
        let button = HaruButton(
          item.action?.title ?? "",
          variant: .secondary,
          scale: .compact
        ) { [weak self] in
          self?.performAction()
        }
        row.addArrangedSubview(button)
        let filler = UIView()
        filler.setContentHuggingPriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(filler)
        outer.addArrangedSubview(row)
      }

      addSubview(outer)
      NSLayoutConstraint.activate([
        outer.topAnchor.constraint(equalTo: topAnchor, constant: ToastStyle.noticeVerticalPadding),
        outer.bottomAnchor.constraint(
          equalTo: bottomAnchor, constant: -ToastStyle.noticeVerticalPadding),
        outer.leadingAnchor.constraint(
          equalTo: leadingAnchor, constant: ToastStyle.noticeHorizontalPadding),
        outer.trailingAnchor.constraint(
          equalTo: trailingAnchor, constant: -ToastStyle.noticeHorizontalPadding),
      ])
      content = outer
    }

    private func performAction() {
      guard let action = item.action else { return }
      if let onAction {
        onAction(action)
      } else {
        action.handler()
      }
    }
  }

  // MARK: - Passive Status Indicator

  /// Quiet background status indicator (Offline / Syncing / Synced) that never interrupts.
  @MainActor
  final class StatusIndicator: UIView {
    private var title = ""
    private var detail: String?
    private var symbol = ""
    private var tint = HaruColors.textSecondary
    private var content: UIStackView?

    init(status: FeedbackStatus) {
      super.init(frame: .zero)
      configure()
      apply(status: status)
    }

    init(item: FeedbackItem) {
      super.init(frame: .zero)
      configure()
      apply(item: item)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Programmatic status indicator") }

    private func configure() {
      backgroundColor = ToastStyle.noticeBackground
      layer.cornerCurve = .continuous
      layer.borderWidth = 0.75
      layer.borderColor = HaruColors.divider.cgColor
      isAccessibilityElement = true
      accessibilityTraits = .staticText
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
      super.traitCollectionDidChange(previousTraitCollection)
      backgroundColor = ToastStyle.noticeBackground
      layer.borderColor = HaruColors.divider.cgColor
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      layer.cornerRadius = bounds.height / 2
    }

    func update(status: FeedbackStatus) {
      apply(status: status)
    }

    func update(item: FeedbackItem) {
      apply(item: item)
    }

    private func apply(status: FeedbackStatus) {
      isHidden = status == .idle
      title = status.title
      detail = nil
      symbol = status.symbol
      tint =
        status == .offline
        ? HaruColors.statusWaiting
        : HaruColors.textSecondary
      rebuild()
      updateAccessibility()
    }

    private func apply(item: FeedbackItem) {
      isHidden = item.presentation == .none
      title = item.title
      detail = item.detail
      symbol = item.symbol
      tint =
        item.severity == .neutral
        ? HaruColors.textSecondary
        : ToastStyle.iconColor(for: item.severity)
      rebuild()
      updateAccessibility()
    }

    private func updateAccessibility() {
      accessibilityLabel = title
      accessibilityHint = detail
    }

    private func rebuild() {
      content?.removeFromSuperview()
      content = nil
      guard !isHidden else { return }

      let row = UIStackView()
      row.axis = .horizontal
      row.alignment = .center
      row.spacing = 5
      row.translatesAutoresizingMaskIntoConstraints = false

      let icon = UIImageView(image: UIImage(systemName: symbol))
      icon.tintColor = tint
      icon.contentMode = .scaleAspectFit
      icon.isAccessibilityElement = false
      icon.setContentHuggingPriority(.required, for: .horizontal)
      icon.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        icon.widthAnchor.constraint(equalToConstant: 12),
        icon.heightAnchor.constraint(equalToConstant: 12),
      ])

      let label = UILabel()
      label.text = title
      label.font = UIFontMetrics(forTextStyle: .caption2).scaledFont(
        for: .systemFont(ofSize: 11, weight: .medium))
      label.adjustsFontForContentSizeCategory = true
      label.textColor = HaruColors.textSecondary
      label.lineBreakMode = .byTruncatingTail

      row.addArrangedSubview(icon)
      row.addArrangedSubview(label)
      addSubview(row)
      NSLayoutConstraint.activate([
        row.topAnchor.constraint(equalTo: topAnchor, constant: ToastStyle.statusVerticalPadding),
        row.bottomAnchor.constraint(
          equalTo: bottomAnchor, constant: -ToastStyle.statusVerticalPadding),
        row.leadingAnchor.constraint(
          equalTo: leadingAnchor, constant: ToastStyle.statusHorizontalPadding),
        row.trailingAnchor.constraint(
          equalTo: trailingAnchor, constant: -ToastStyle.statusHorizontalPadding),
      ])
      content = row
      setNeedsLayout()
    }
  }
#endif

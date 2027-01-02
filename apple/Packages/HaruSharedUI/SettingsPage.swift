import Foundation
import UniformTypeIdentifiers

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

// MARK: - Native Settings UI Primitives

enum SettingsButtonStyle {
  case primary
  case secondary
  case destructive
  case navigation
}

#if os(macOS)
  final class SettingsFlippedView: NSView {
    override var isFlipped: Bool { true }
  }

  final class SettingsSurfaceView: NSView {
    var fillColor: NSColor { didSet { needsDisplay = true } }
    var borderColor: NSColor? { didSet { needsDisplay = true } }
    var cornerRadius: CGFloat { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }

    init(
      fill: NSColor = .clear,
      border: NSColor? = nil,
      cornerRadius: CGFloat = 0
    ) {
      self.fillColor = fill
      self.borderColor = border
      self.cornerRadius = cornerRadius
      super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
      let path = NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius)
      fillColor.setFill()
      path.fill()
      if let borderColor {
        let inset = bounds.insetBy(dx: 0.5, dy: 0.5)
        let strokePath = NSBezierPath(
          roundedRect: inset, xRadius: max(0, cornerRadius - 0.5),
          yRadius: max(0, cornerRadius - 0.5))
        borderColor.setStroke()
        strokePath.lineWidth = 1
        strokePath.stroke()
      }
    }
  }

  final class SettingsActionButton: NSButton {
    private var handler: () -> Void

    init(
      title: String,
      systemImage: String? = nil,
      style: SettingsButtonStyle = .secondary,
      tint: NSColor? = nil,
      action: @escaping () -> Void
    ) {
      self.handler = action
      super.init(frame: .zero)
      self.title = title
      self.target = self
      self.action = #selector(invoke)
      self.font = HaruTypography.compactControlMedium
      if let systemImage, let img = NSImage(systemSymbolName: systemImage, accessibilityDescription: title) {
        self.image = img
        self.imagePosition = .imageLeading
      }
      switch style {
      case .primary:
        bezelStyle = .rounded
        keyEquivalent = ""
        bezelColor = tint ?? HaruColors.primaryAction
        contentTintColor = HaruColors.onPrimaryAction
      case .secondary:
        bezelStyle = .rounded
        controlSize = .regular
      case .destructive:
        bezelStyle = .rounded
        contentTintColor = HaruColors.destructive
      case .navigation:
        bezelStyle = .rounded
        alignment = .left
        if let chevron = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil) {
          self.image = self.image ?? chevron
        }
      }
      translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { nil }

    func updateHandler(_ next: @escaping () -> Void) {
      handler = next
    }

    @objc private func invoke() {
      handler()
    }
  }

  final class SettingsNavigationRow: NSButton {
    private var handler: () -> Void
    private let iconView = NSImageView()
    private let labelField: NSTextField
    private let chevronView = NSImageView()
    private var hovered = false
    private var tracking: NSTrackingArea?

    init(title: String, systemImage: String, action: @escaping () -> Void) {
      self.handler = action
      self.labelField = NSTextField(labelWithString: title)
      super.init(frame: .zero)
      isBordered = false
      self.title = ""
      setAccessibilityLabel(title)
      target = self
      self.action = #selector(invoke)
      wantsLayer = true
      layer?.cornerRadius = HaruMetrics.surfaceRadius
      translatesAutoresizingMaskIntoConstraints = false

      iconView.image = NSImage(systemSymbolName: systemImage, accessibilityDescription: nil)
      iconView.contentTintColor = HaruColors.textSecondary
      iconView.translatesAutoresizingMaskIntoConstraints = false

      labelField.font = HaruTypography.input
      labelField.textColor = HaruColors.textPrimary
      labelField.lineBreakMode = .byTruncatingTail
      labelField.translatesAutoresizingMaskIntoConstraints = false

      chevronView.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)
      chevronView.contentTintColor = HaruColors.decorativeControl
      chevronView.translatesAutoresizingMaskIntoConstraints = false

      addSubview(iconView)
      addSubview(labelField)
      addSubview(chevronView)

      NSLayoutConstraint.activate([
        heightAnchor.constraint(greaterThanOrEqualToConstant: HaruMetrics.Settings.rowHeight),
        iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
        iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
        iconView.widthAnchor.constraint(equalToConstant: 16),
        iconView.heightAnchor.constraint(equalToConstant: 16),
        labelField.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
        labelField.centerYAnchor.constraint(equalTo: centerYAnchor),
        labelField.trailingAnchor.constraint(lessThanOrEqualTo: chevronView.leadingAnchor, constant: -8),
        chevronView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
        chevronView.centerYAnchor.constraint(equalTo: centerYAnchor),
        chevronView.widthAnchor.constraint(equalToConstant: 12),
        chevronView.heightAnchor.constraint(equalToConstant: 12),
      ])
    }

    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      let area = NSTrackingArea(
        rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeInKeyWindow],
        owner: self, userInfo: nil)
      addTrackingArea(area)
      tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
      hovered = true
      updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
      hovered = false
      updateAppearance()
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      updateAppearance()
    }

    private func updateAppearance() {
      effectiveAppearance.performAsCurrentDrawingAppearance {
        layer?.backgroundColor = (hovered ? HaruColors.surfaceHover : .clear).cgColor
      }
    }

    @objc private func invoke() {
      handler()
    }
  }

  final class SettingsDivider: NSView {
    override init(frame: NSRect) {
      super.init(frame: frame)
      translatesAutoresizingMaskIntoConstraints = false
      heightAnchor.constraint(equalToConstant: 1).isActive = true
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
      HaruColors.divider.setFill()
      bounds.fill()
    }
  }

  final class SettingsPage: NSScrollView {
    let stack = NSStackView()
    private let documentContainer = SettingsFlippedView()

    init(title: String, content: [NSView] = []) {
      super.init(frame: .zero)
      drawsBackground = true
      backgroundColor = HaruColors.surfaceBase
      hasVerticalScroller = true
      hasHorizontalScroller = false
      borderType = .noBorder
      translatesAutoresizingMaskIntoConstraints = false

      stack.orientation = .vertical
      stack.alignment = .leading
      stack.spacing = HaruMetrics.Settings.pageSectionSpacing
      stack.edgeInsets = NSEdgeInsets(top: 36, left: 36, bottom: 36, right: 36)
      stack.translatesAutoresizingMaskIntoConstraints = false

      let heading = NSTextField(labelWithString: title)
      heading.font = .systemFont(ofSize: 23, weight: .semibold)
      heading.textColor = HaruColors.textPrimary
      heading.setAccessibilityRole(.staticText)
      stack.addArrangedSubview(heading)

      for view in content {
        addContentView(view)
      }

      documentContainer.translatesAutoresizingMaskIntoConstraints = false
      documentContainer.addSubview(stack)
      documentView = documentContainer

      NSLayoutConstraint.activate([
        documentContainer.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
        documentContainer.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
        documentContainer.topAnchor.constraint(equalTo: contentView.topAnchor),
        documentContainer.widthAnchor.constraint(equalTo: contentView.widthAnchor),
        stack.leadingAnchor.constraint(equalTo: documentContainer.leadingAnchor),
        stack.trailingAnchor.constraint(equalTo: documentContainer.trailingAnchor),
        stack.topAnchor.constraint(equalTo: documentContainer.topAnchor),
        stack.bottomAnchor.constraint(equalTo: documentContainer.bottomAnchor),
      ])
    }

    required init?(coder: NSCoder) { nil }

    func addContentView(_ view: NSView) {
      view.translatesAutoresizingMaskIntoConstraints = false
      stack.addArrangedSubview(view)
      view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -72).isActive = true
    }
  }

  final class SettingsSection: NSStackView {
    init(title: String, content: [NSView] = []) {
      super.init(frame: .zero)
      orientation = .vertical
      alignment = .leading
      spacing = HaruMetrics.Settings.sectionContentSpacing
      translatesAutoresizingMaskIntoConstraints = false

      let heading = NSTextField(labelWithString: title)
      heading.font = .systemFont(ofSize: 13, weight: .semibold)
      heading.textColor = HaruColors.textPrimary
      addArrangedSubview(heading)

      let divider = SettingsDivider()
      addArrangedSubview(divider)
      divider.widthAnchor.constraint(equalTo: widthAnchor).isActive = true

      for view in content {
        addSectionItem(view)
      }
    }

    required init?(coder: NSCoder) { nil }

    func addSectionItem(_ view: NSView) {
      view.translatesAutoresizingMaskIntoConstraints = false
      addArrangedSubview(view)
      if view is SettingsRow || view is SettingsNavigationRow || view is SettingsSection
        || view is SettingsDivider || view is NSStackView || view is SettingsSurfaceView
      {
        view.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
      }
    }
  }

  final class SettingsRow: NSView {
    init(title: String, control: NSView) {
      super.init(frame: .zero)
      translatesAutoresizingMaskIntoConstraints = false

      let label = NSTextField(labelWithString: title)
      label.font = HaruTypography.input
      label.textColor = HaruColors.textPrimary
      label.setContentHuggingPriority(.required, for: .horizontal)
      label.setContentCompressionResistancePriority(.required, for: .horizontal)
      label.translatesAutoresizingMaskIntoConstraints = false

      control.translatesAutoresizingMaskIntoConstraints = false

      addSubview(label)
      addSubview(control)

      NSLayoutConstraint.activate([
        heightAnchor.constraint(greaterThanOrEqualToConstant: HaruMetrics.Settings.rowHeight),
        label.leadingAnchor.constraint(equalTo: leadingAnchor),
        label.centerYAnchor.constraint(equalTo: centerYAnchor),
        control.leadingAnchor.constraint(
          greaterThanOrEqualTo: label.trailingAnchor, constant: HaruMetrics.Settings.controlGap),
        control.trailingAnchor.constraint(equalTo: trailingAnchor),
        control.centerYAnchor.constraint(equalTo: centerYAnchor),
        control.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 4),
        control.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -4),
      ])
    }

    required init?(coder: NSCoder) { nil }
  }

  final class SettingsSheet: NSViewController {
    private let sheetTitle: String
    private let contentViews: [NSView]
    private let size: CGSize
    var onDismiss: (() -> Void)?

    init(
      title: String,
      size: CGSize = CGSize(width: 500, height: 440),
      content: [NSView]
    ) {
      self.sheetTitle = title
      self.size = size
      self.contentViews = content
      super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
      let root = SettingsSurfaceView(fill: HaruColors.surfaceBase)
      preferredContentSize = size
      root.frame = NSRect(origin: .zero, size: size)

      let bodyStack = NSStackView()
      bodyStack.orientation = .vertical
      bodyStack.alignment = .leading
      bodyStack.spacing = 14
      bodyStack.translatesAutoresizingMaskIntoConstraints = false
      for item in contentViews {
        item.translatesAutoresizingMaskIntoConstraints = false
        bodyStack.addArrangedSubview(item)
        item.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true
      }

      let page = SettingsPage(title: sheetTitle, content: [bodyStack])
      let divider = SettingsDivider()

      let footer = NSView()
      footer.translatesAutoresizingMaskIntoConstraints = false
      let done = SettingsActionButton(title: String(localized: "Done"), style: .primary) { [weak self] in
        self?.closeSheet()
      }
      done.keyEquivalent = "\u{1b}"
      footer.addSubview(done)

      root.addSubview(page)
      root.addSubview(divider)
      root.addSubview(footer)

      NSLayoutConstraint.activate([
        page.topAnchor.constraint(equalTo: root.topAnchor),
        page.leadingAnchor.constraint(equalTo: root.leadingAnchor),
        page.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        divider.topAnchor.constraint(equalTo: page.bottomAnchor),
        divider.leadingAnchor.constraint(equalTo: root.leadingAnchor),
        divider.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        footer.topAnchor.constraint(equalTo: divider.bottomAnchor),
        footer.leadingAnchor.constraint(equalTo: root.leadingAnchor),
        footer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        footer.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        footer.heightAnchor.constraint(equalToConstant: 48),
        done.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -18),
        done.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
      ])

      view = root
    }

    override func viewDidDisappear() {
      super.viewDidDisappear()
      onDismiss?()
    }

    private func closeSheet() {
      SettingsUI.dismissSheet(from: self)
    }
  }
#else
  final class SettingsDivider: UIView {
    override init(frame: CGRect) {
      super.init(frame: frame)
      backgroundColor = HaruColors.divider
      translatesAutoresizingMaskIntoConstraints = false
      heightAnchor.constraint(equalToConstant: 1.0 / UIScreen.main.scale).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("Programmatic divider") }
  }

  final class SettingsPage: UIViewController {
    private let pageTitle: String
    private let contentViews: [UIView]
    let scrollView = UIScrollView()
    let stack = UIStackView()

    init(title: String, content: [UIView] = []) {
      self.pageTitle = title
      self.contentViews = content
      super.init(nibName: nil, bundle: nil)
      self.title = title
    }

    required init?(coder: NSCoder) { fatalError("Programmatic settings page") }

    override func viewDidLoad() {
      super.viewDidLoad()
      view.backgroundColor = HaruColors.surfaceBase
      navigationItem.largeTitleDisplayMode = .never

      scrollView.translatesAutoresizingMaskIntoConstraints = false
      scrollView.alwaysBounceVertical = true
      view.addSubview(scrollView)

      stack.axis = .vertical
      stack.alignment = .fill
      stack.spacing = HaruMetrics.Settings.pageSectionSpacing
      stack.translatesAutoresizingMaskIntoConstraints = false
      scrollView.addSubview(stack)

      for item in contentViews {
        stack.addArrangedSubview(item)
      }

      NSLayoutConstraint.activate([
        scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
        scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
        scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 20),
        stack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 20),
        stack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -20),
        stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -24),
        stack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -40),
      ])
    }
  }

  final class SettingsSection: UIStackView {
    init(title: String, content: [UIView] = []) {
      super.init(frame: .zero)
      axis = .vertical
      alignment = .fill
      spacing = HaruMetrics.Settings.sectionContentSpacing
      translatesAutoresizingMaskIntoConstraints = false

      let heading = UILabel()
      heading.text = title
      heading.font = HaruTypography.controlMedium
      heading.textColor = HaruColors.textPrimary
      heading.accessibilityTraits.insert(.header)
      addArrangedSubview(heading)

      addArrangedSubview(SettingsDivider())

      for item in content {
        addArrangedSubview(item)
      }
    }

    required init(coder: NSCoder) { fatalError("Programmatic settings section") }
  }

  final class SettingsRow: UIStackView {
    init(title: String, control: UIView) {
      super.init(frame: .zero)
      axis = .horizontal
      alignment = .center
      spacing = HaruMetrics.Settings.controlGap
      translatesAutoresizingMaskIntoConstraints = false

      let label = UILabel()
      label.text = title
      label.font = HaruTypography.input
      label.textColor = HaruColors.textPrimary
      label.numberOfLines = 0
      label.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

      control.setContentHuggingPriority(.required, for: .horizontal)
      control.setContentCompressionResistancePriority(.required, for: .horizontal)

      addArrangedSubview(label)
      addArrangedSubview(control)
      heightAnchor.constraint(greaterThanOrEqualToConstant: HaruMetrics.Settings.rowHeight).isActive = true
    }

    required init(coder: NSCoder) { fatalError("Programmatic settings row") }
  }

  final class SettingsSheet: UIViewController {
    private let sheetTitle: String
    private let contentViews: [UIView]
    var onDismiss: (() -> Void)?

    init(title: String, content: [UIView]) {
      self.sheetTitle = title
      self.contentViews = content
      super.init(nibName: nil, bundle: nil)
      self.title = title
    }

    required init?(coder: NSCoder) { fatalError("Programmatic settings sheet") }

    override func viewDidLoad() {
      super.viewDidLoad()
      view.backgroundColor = HaruColors.surfaceBase
      navigationItem.rightBarButtonItem = UIBarButtonItem(
        systemItem: .done,
        primaryAction: UIAction { [weak self] _ in
          self?.dismiss(animated: true)
        }
      )

      let scroll = UIScrollView()
      scroll.translatesAutoresizingMaskIntoConstraints = false
      scroll.alwaysBounceVertical = true
      view.addSubview(scroll)

      let stack = UIStackView()
      stack.axis = .vertical
      stack.alignment = .fill
      stack.spacing = 14
      stack.translatesAutoresizingMaskIntoConstraints = false
      scroll.addSubview(stack)

      for item in contentViews {
        stack.addArrangedSubview(item)
      }

      NSLayoutConstraint.activate([
        scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
        scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
        scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 20),
        stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 20),
        stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -20),
        stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
        stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -40),
      ])
    }

    override func viewDidDisappear(_ animated: Bool) {
      super.viewDidDisappear(animated)
      if isBeingDismissed || navigationController?.isBeingDismissed == true {
        onDismiss?()
      }
    }
  }
#endif

// MARK: - Shared Native Helpers

@MainActor
enum SettingsUI {
  #if os(macOS)
    static func label(
      _ text: String,
      font: NSFont = HaruTypography.input,
      color: NSColor = HaruColors.textPrimary,
      wrapping: Bool = true,
      selectable: Bool = false
    ) -> NSTextField {
      let field = wrapping ? NSTextField(wrappingLabelWithString: text) : NSTextField(labelWithString: text)
      field.font = font
      field.textColor = color
      field.isSelectable = selectable
      field.translatesAutoresizingMaskIntoConstraints = false
      return field
    }

    static func button(
      _ title: String,
      systemImage: String? = nil,
      style: SettingsButtonStyle = .secondary,
      tint: NSColor? = nil,
      action: @escaping () -> Void
    ) -> SettingsActionButton {
      SettingsActionButton(title: title, systemImage: systemImage, style: style, tint: tint, action: action)
    }

    static func navigationRow(
      _ title: String,
      systemImage: String,
      action: @escaping () -> Void
    ) -> SettingsNavigationRow {
      SettingsNavigationRow(title: title, systemImage: systemImage, action: action)
    }

    static func presentSheet(_ controller: NSViewController, from view: NSView) {
      guard let window = view.window else { return }
      let sheet = NSWindow(contentViewController: controller)
      sheet.styleMask = [.titled, .closable, .resizable]
      sheet.title = controller.title ?? ""
      if controller.preferredContentSize != .zero {
        sheet.setContentSize(controller.preferredContentSize)
      }
      window.beginSheet(sheet)
    }

    static func dismissSheet(from controller: NSViewController) {
      if let window = controller.view.window, let parent = window.sheetParent {
        parent.endSheet(window)
      } else {
        controller.dismiss(nil)
      }
    }

    static func confirm(
      from view: NSView,
      title: String,
      message: String,
      confirmTitle: String,
      destructive: Bool = false,
      onConfirm: @escaping () -> Void
    ) {
      let alert = NSAlert()
      alert.messageText = title
      alert.informativeText = message
      alert.alertStyle = destructive ? .critical : .informational
      let primary = alert.addButton(withTitle: confirmTitle)
      if destructive { primary.hasDestructiveAction = true }
      alert.addButton(withTitle: String(localized: "Cancel"))
      if let window = view.window {
        alert.beginSheetModal(for: window) { response in
          if response == .alertFirstButtonReturn { onConfirm() }
        }
      } else if alert.runModal() == .alertFirstButtonReturn {
        onConfirm()
      }
    }

    static func pickFiles(
      from view: NSView,
      types: [UTType],
      allowsMultiple: Bool = false,
      canChooseDirectories: Bool = false,
      completion: @escaping (Result<[URL], Error>) -> Void
    ) {
      let panel = NSOpenPanel()
      panel.allowedContentTypes = types
      panel.allowsMultipleSelection = allowsMultiple
      panel.canChooseDirectories = canChooseDirectories || types.contains(.folder)
      panel.canChooseFiles = true
      let handle: (NSApplication.ModalResponse) -> Void = { response in
        if response == .OK {
          completion(.success(panel.urls))
        }
      }
      if let window = view.window {
        panel.beginSheetModal(for: window, completionHandler: handle)
      } else {
        handle(panel.runModal())
      }
    }

    static func exportData(
      from view: NSView,
      data: Data,
      filename: String,
      type: UTType,
      completion: @escaping (Result<URL, Error>) -> Void
    ) {
      let panel = NSSavePanel()
      panel.allowedContentTypes = [type]
      panel.nameFieldStringValue = filename
      panel.canCreateDirectories = true
      let write: (NSApplication.ModalResponse) -> Void = { response in
        guard response == .OK, let url = panel.url else { return }
        do {
          try data.write(to: url, options: .atomic)
          completion(.success(url))
        } catch {
          completion(.failure(error))
        }
      }
      if let window = view.window {
        panel.beginSheetModal(for: window, completionHandler: write)
      } else {
        write(panel.runModal())
      }
    }
  #else
    static func label(
      _ text: String,
      font: UIFont = HaruTypography.input,
      color: UIColor = HaruColors.textPrimary,
      wrapping: Bool = true
    ) -> UILabel {
      let label = UILabel()
      label.text = text
      label.font = font
      label.textColor = color
      label.numberOfLines = wrapping ? 0 : 1
      label.translatesAutoresizingMaskIntoConstraints = false
      return label
    }

    static func button(
      _ title: String,
      systemImage: String? = nil,
      style: SettingsButtonStyle = .secondary,
      tint: UIColor? = nil,
      action: @escaping () -> Void
    ) -> UIButton {
      var config: UIButton.Configuration
      switch style {
      case .primary:
        config = .filled()
        config.baseBackgroundColor = tint ?? HaruColors.primaryAction
        config.baseForegroundColor = HaruColors.onPrimaryAction
      case .secondary:
        config = .tinted()
      case .destructive:
        config = .tinted()
        config.baseForegroundColor = HaruColors.destructive
        config.baseBackgroundColor = HaruColors.destructive.withAlphaComponent(0.14)
      case .navigation:
        config = .plain()
        config.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12)
      }
      config.title = title
      if let systemImage {
        config.image = UIImage(systemName: systemImage)
        config.imagePadding = 8
      }
      let button = UIButton(configuration: config, primaryAction: UIAction { _ in action() })
      button.translatesAutoresizingMaskIntoConstraints = false
      return button
    }

    static func navigationRow(
      _ title: String,
      systemImage: String,
      action: @escaping () -> Void
    ) -> UIButton {
      var config = UIButton.Configuration.filled()
      config.baseBackgroundColor = HaruColors.surfaceInput
      config.baseForegroundColor = HaruColors.textPrimary
      config.title = title
      config.image = UIImage(systemName: systemImage)
      config.imagePadding = 10
      config.cornerStyle = .medium
      config.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14)
      let button = UIButton(configuration: config, primaryAction: UIAction { _ in action() })
      button.contentHorizontalAlignment = .leading
      button.translatesAutoresizingMaskIntoConstraints = false
      button.heightAnchor.constraint(greaterThanOrEqualToConstant: HaruMetrics.controlHeight).isActive = true
      return button
    }

    static func presenter(for view: UIView) -> UIViewController? {
      var responder: UIResponder? = view
      while let next = responder {
        if let vc = next as? UIViewController {
          var top = vc
          while let presented = top.presentedViewController, !presented.isBeingDismissed {
            top = presented
          }
          return top
        }
        responder = next.next
      }
      return nil
    }

    static func presentSheet(_ controller: UIViewController, from view: UIView) {
      guard let host = presenter(for: view) else { return }
      let nav = UINavigationController(rootViewController: controller)
      host.present(nav, animated: true)
    }

    static func confirm(
      from view: UIView,
      title: String,
      message: String,
      confirmTitle: String,
      destructive: Bool = false,
      onConfirm: @escaping () -> Void
    ) {
      guard let host = presenter(for: view) else { return }
      let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
      alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
      alert.addAction(
        UIAlertAction(title: confirmTitle, style: destructive ? .destructive : .default) { _ in
          onConfirm()
        })
      host.present(alert, animated: true)
    }

    private static var activeBridge: DocumentPickerBridge?

    static func pickFiles(
      from view: UIView,
      types: [UTType],
      allowsMultiple: Bool = false,
      completion: @escaping (Result<[URL], Error>) -> Void
    ) {
      guard let host = presenter(for: view) else { return }
      let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: false)
      picker.allowsMultipleSelection = allowsMultiple
      let bridge = DocumentPickerBridge { urls in
        activeBridge = nil
        if !urls.isEmpty { completion(.success(urls)) }
      }
      activeBridge = bridge
      picker.delegate = bridge
      host.present(picker, animated: true)
    }

    static func exportData(
      from view: UIView,
      data: Data,
      filename: String,
      type: UTType,
      completion: @escaping (Result<URL, Error>) -> Void
    ) {
      guard let host = presenter(for: view) else { return }
      let tempURL = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString)
        .appendingPathComponent(filename)
      do {
        try FileManager.default.createDirectory(
          at: tempURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: tempURL, options: .atomic)
      } catch {
        completion(.failure(error))
        return
      }
      let picker = UIDocumentPickerViewController(forExporting: [tempURL], asCopy: true)
      let bridge = DocumentPickerBridge { urls in
        activeBridge = nil
        try? FileManager.default.removeItem(at: tempURL.deletingLastPathComponent())
        if let first = urls.first { completion(.success(first)) }
      }
      activeBridge = bridge
      picker.delegate = bridge
      host.present(picker, animated: true)
    }
  #endif
}

#if !os(macOS)
  @MainActor
  private final class DocumentPickerBridge: NSObject, UIDocumentPickerDelegate {
    private let onFinish: ([URL]) -> Void

    init(onFinish: @escaping ([URL]) -> Void) {
      self.onFinish = onFinish
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
      onFinish(urls)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
      onFinish([])
    }
  }
#endif

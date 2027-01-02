#if TASKS
  import Combine
  import Foundation
  #if os(macOS)
    import AppKit
    typealias ProjectOverviewCanvasBase = NSView
  #else
    import UIKit
    typealias ProjectOverviewCanvasBase = UIViewController
  #endif

  extension ProjectPlan {
    static let statuses = ["Planned", "Active", "Paused", "Completed", "Canceled"]
    static let healths = ["On track", "At risk", "Off track"]
    static let priorityNames = ["None", "Low", "Medium", "High"]

    static func healthTint(for health: String?) -> HaruColors.Native {
      switch health {
      case "At risk": HaruColors.statusWaiting
      case "Off track": HaruColors.statusOverdue
      case "On track": Kind.tasks.tint
      default: HaruColors.textSecondary
      }
    }

    var statusIcon: String {
      switch status {
      case "Planned": "circle.dotted"
      case "Active": "circle.lefthalf.filled"
      case "Paused": "pause.circle"
      case "Completed": "checkmark.circle.fill"
      case "Canceled": "xmark.circle"
      default: "circle"
      }
    }
    var statusColor: HaruColors.Native {
      switch status {
      case "Active", "Completed": Kind.tasks.tint
      case "Paused": HaruColors.statusWaiting
      default: HaruColors.textSecondary
      }
    }
    var healthColor: HaruColors.Native { Self.healthTint(for: health) }
    var resolvedPriority: Int { priority ?? 0 }
    var priorityLabel: String {
      Self.priorityNames.indices.contains(resolvedPriority)
        ? Self.priorityNames[resolvedPriority]
        : "None"
    }
    var priorityColor: HaruColors.Native {
      switch resolvedPriority {
      case 1: HaruColors.textSecondary
      case 2: HaruColors.priorityMedium
      case 3: HaruColors.priorityHigh
      default: HaruColors.textSecondary
      }
    }
  }

  private struct WeeklyActivityBucket: Identifiable, Equatable {
    let weekStart: Date
    let completed: Int
    var id: Date { weekStart }
  }

  #if os(macOS)
    /// Native progress bar drawn with project semantic colors instead of the
    /// system accent, shared by the Projects portfolio and Overview metrics.
    final class ProjectProgressBar: NSView {
      var progress: Double = 0 {
        didSet {
          guard oldValue != progress else { return }
          needsDisplay = true
        }
      }
      var tint: HaruColors.Native = Kind.tasks.tint {
        didSet { needsDisplay = true }
      }

      override var isFlipped: Bool { true }
      override var isOpaque: Bool { false }

      override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
        setAccessibilityMinValue(NSNumber(value: 0))
        setAccessibilityMaxValue(NSNumber(value: 1))
        setAccessibilityLabel(String(localized: "Progress"))
      }

      required init?(coder: NSCoder) { fatalError("Programmatic ProjectProgressBar") }

      override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
      }

      override func draw(_ dirtyRect: NSRect) {
        guard bounds.height > 0, bounds.width > 0 else { return }
        let radius = bounds.height / 2
        HaruColors.borderSubtle.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        let clamped = min(1, max(0, progress))
        guard clamped > 0 else { return }
        let width = min(bounds.width, max(bounds.height, bounds.width * clamped))
        tint.setFill()
        NSBezierPath(
          roundedRect: CGRect(x: 0, y: 0, width: width, height: bounds.height),
          xRadius: radius, yRadius: radius
        ).fill()
      }
    }
  #endif

  #if os(macOS)
    /// Native AppKit 8-week interactive bar chart for project activity.
    private final class WeeklyActivityChartView: NSView {
      var buckets: [WeeklyActivityBucket] = [] {
        didSet {
          guard oldValue != buckets else { return }
          needsDisplay = true
        }
      }
      var selectedWeek: Date? { didSet { needsDisplay = true } }
      var onSelect: ((Date?) -> Void)?

      override var isFlipped: Bool { true }

      override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard !buckets.isEmpty else { return }
        let chartWidth = max(1, bounds.width)
        let slotWidth = chartWidth / CGFloat(buckets.count)
        let index = Int(point.x / slotWidth)
        guard buckets.indices.contains(index) else { return }
        let tapped = buckets[index].weekStart
        if let selectedWeek, Calendar.current.isDate(selectedWeek, equalTo: tapped, toGranularity: .weekOfYear) {
          self.selectedWeek = nil
        } else {
          self.selectedWeek = tapped
        }
        onSelect?(self.selectedWeek)
      }

      override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
      }

      override func draw(_ dirtyRect: NSRect) {
        guard !buckets.isEmpty else { return }
        let labelHeight: CGFloat = 18
        let plotHeight = max(10, bounds.height - labelHeight - 6)
        let maxCount = max(1, buckets.map(\.completed).max() ?? 1)
        let slotWidth = bounds.width / CGFloat(buckets.count)
        let barWidth = max(8, min(36, slotWidth * 0.58))

        let labelAttrs: [NSAttributedString.Key: Any] = [
          .font: NSFont.systemFont(ofSize: 10),
          .foregroundColor: HaruColors.textSecondary,
        ]
        let hasSelection = selectedWeek.map { week in
          buckets.contains {
            Calendar.current.isDate($0.weekStart, equalTo: week, toGranularity: .weekOfYear)
          }
        } ?? false

        for (i, bucket) in buckets.enumerated() {
          let ratio = CGFloat(bucket.completed) / CGFloat(maxCount)
          let barHeight = max(bucket.completed > 0 ? 4 : 1, plotHeight * ratio)
          let x = CGFloat(i) * slotWidth + (slotWidth - barWidth) / 2
          let y = plotHeight - barHeight
          let rect = CGRect(x: x, y: y, width: barWidth, height: barHeight)

          let isSelected = !hasSelection || (selectedWeek.map {
            Calendar.current.isDate(bucket.weekStart, equalTo: $0, toGranularity: .weekOfYear)
          } ?? false)
          let alpha: CGFloat = isSelected ? 0.85 : 0.30
          Kind.tasks.tint.withAlphaComponent(alpha).setFill()
          NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3).fill()

          if i % 2 == 0 {
            let text = bucket.weekStart.formatted(.dateTime.month(.abbreviated).day()) as NSString
            let size = text.size(withAttributes: labelAttrs)
            text.draw(
              at: CGPoint(x: max(0, x + (barWidth - size.width) / 2), y: plotHeight + 4),
              withAttributes: labelAttrs
            )
          }
        }
      }
    }

    // MARK: - Overview section data

    private struct OverviewMetricsData: Equatable {
      var completedCount = 0
      var totalCount = 0
      var openCount = 0
      var progress: Double?
      var target: Date?
      var derivedTarget: Date?
      var childHealthCounts: [String: Int] = [:]
    }

    private struct OverviewLinkData: Equatable {
      let id: String
      let name: String
      let icon: String
      let colorKey: String?
    }

    private struct OverviewSublistData: Equatable {
      let id: String
      let name: String
      let icon: String
      let colorKey: String?
      let health: String?
      let progress: Double?
      let completed: Int
      let total: Int
    }

    private struct OverviewMilestoneData: Equatable {
      let milestone: Milestone
      let completed: Int?
      let total: Int?
    }

    private struct OverviewEstimatesData: Equatable {
      var estimatedOpenCount = 0
      var openDuration = 0
      var openEffort = 0
      var completedEffort = 0
      var unestimatedOpenCount = 0
    }

    private struct OverviewActivityData: Equatable {
      let buckets: [WeeklyActivityBucket]
      let selectedWeek: Date?
    }

    // MARK: - Section views

    private final class OverviewDotView: NSView {
      var color: HaruColors.Native = HaruColors.textSecondary {
        didSet { needsDisplay = true }
      }

      override var isOpaque: Bool { false }

      override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 6).isActive = true
        heightAnchor.constraint(equalToConstant: 6).isActive = true
      }

      required init?(coder: NSCoder) { fatalError("Programmatic OverviewDotView") }

      override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
      }

      override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        NSBezierPath(ovalIn: bounds).fill()
      }
    }

    private final class OverviewMetricColumn: NSStackView {
      private let captionLabel = NSTextField(labelWithString: "")
      private let valueLabel = NSTextField(labelWithString: "")

      init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 2
        translatesAutoresizingMaskIntoConstraints = false
        captionLabel.font = HaruTypography.supporting
        captionLabel.textColor = HaruColors.textSecondary
        valueLabel.font = .monospacedDigitSystemFont(ofSize: 20, weight: .semibold)
        valueLabel.textColor = HaruColors.textPrimary
        addArrangedSubview(captionLabel)
        addArrangedSubview(valueLabel)
      }

      required init?(coder: NSCoder) { fatalError("Programmatic OverviewMetricColumn") }

      func configure(title: String, value: String, secondary: Bool = false) {
        captionLabel.stringValue = title
        valueLabel.stringValue = value
        valueLabel.font = secondary
          ? .monospacedDigitSystemFont(ofSize: 16, weight: .medium)
          : .monospacedDigitSystemFont(ofSize: 20, weight: .semibold)
        valueLabel.textColor = secondary ? HaruColors.textSecondary : HaruColors.textPrimary
        valueLabel.setAccessibilityLabel("\(title), \(value)")
      }
    }

    private final class OverviewHealthItem: NSStackView {
      private let dot = OverviewDotView()
      private let label = NSTextField(labelWithString: "")

      init() {
        super.init(frame: .zero)
        orientation = .horizontal
        alignment = .centerY
        spacing = 5
        translatesAutoresizingMaskIntoConstraints = false
        label.font = HaruTypography.supporting
        label.textColor = HaruColors.textSecondary
        addArrangedSubview(dot)
        addArrangedSubview(label)
      }

      required init?(coder: NSCoder) { fatalError("Programmatic OverviewHealthItem") }

      func configure(count: Int, key: String, tint: HaruColors.Native) {
        dot.color = tint
        label.stringValue = "\(count) \(key.lowercased())"
        setAccessibilityLabel("\(count) \(key.lowercased())")
      }
    }

    private final class OverviewMetricsSection: NSStackView {
      private let completedColumn = OverviewMetricColumn()
      private let openColumn = OverviewMetricColumn()
      private let targetColumn = OverviewMetricColumn()
      private let numbers = NSStackView()
      private let progressBar = ProjectProgressBar()
      private let healthRow = NSStackView()
      private let healthItems = ProjectPlan.healths.map { ($0, OverviewHealthItem()) }
      private var lastData: OverviewMetricsData?

      init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 12
        translatesAutoresizingMaskIntoConstraints = false
        numbers.orientation = .horizontal
        numbers.alignment = .top
        numbers.spacing = 32
        numbers.detachesHiddenViews = true
        numbers.translatesAutoresizingMaskIntoConstraints = false
        numbers.addArrangedSubview(completedColumn)
        numbers.addArrangedSubview(openColumn)
        numbers.addArrangedSubview(targetColumn)
        addArrangedSubview(numbers)
        progressBar.translatesAutoresizingMaskIntoConstraints = false
        progressBar.heightAnchor.constraint(equalToConstant: 6).isActive = true
        let preferredBarWidth = progressBar.widthAnchor.constraint(equalToConstant: 420)
        preferredBarWidth.priority = .defaultHigh
        preferredBarWidth.isActive = true
        addArrangedSubview(progressBar)
        progressBar.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor).isActive = true
        healthRow.orientation = .horizontal
        healthRow.alignment = .centerY
        healthRow.spacing = 12
        healthRow.detachesHiddenViews = true
        healthRow.translatesAutoresizingMaskIntoConstraints = false
        for (_, item) in healthItems { healthRow.addArrangedSubview(item) }
        addArrangedSubview(healthRow)
        detachesHiddenViews = true
      }

      required init?(coder: NSCoder) { fatalError("Programmatic OverviewMetricsSection") }

      func update(_ data: OverviewMetricsData) {
        guard lastData != data else { return }
        lastData = data
        completedColumn.configure(
          title: String(localized: "Completed"),
          value: "\(data.completedCount) / \(data.totalCount)"
        )
        completedColumn.isHidden = data.totalCount == 0
        openColumn.configure(title: String(localized: "Open tasks"), value: "\(data.openCount)")
        openColumn.isHidden = data.totalCount == 0
        if let target = data.target {
          targetColumn.configure(
            title: String(localized: "Target"),
            value: target.formatted(.dateTime.month(.abbreviated).day())
          )
          targetColumn.isHidden = false
        } else if let derived = data.derivedTarget {
          targetColumn.configure(
            title: String(localized: "Latest scheduled"),
            value: derived.formatted(.dateTime.month(.abbreviated).day()),
            secondary: true
          )
          targetColumn.isHidden = false
        } else {
          targetColumn.isHidden = true
        }
        numbers.isHidden = data.totalCount == 0 && data.target == nil
        if let progress = data.progress {
          progressBar.progress = progress
          progressBar.setAccessibilityLabel(
            String(localized: "\(data.completedCount) of \(data.totalCount) tasks complete"))
          progressBar.setAccessibilityValue(NSNumber(value: progress))
          progressBar.isHidden = false
        } else {
          progressBar.isHidden = true
        }
        var anyHealth = false
        for (key, item) in healthItems {
          if let count = data.childHealthCounts[key], count > 0 {
            item.configure(count: count, key: key, tint: ProjectPlan.healthTint(for: key))
            item.isHidden = false
            anyHealth = true
          } else {
            item.isHidden = true
          }
        }
        healthRow.isHidden = !anyHealth
      }
    }

    private func configureLinkButton(
      _ button: BoardButton, item: OverviewLinkData, symbol: String?,
      onOpen: @escaping () -> Void
    ) {
      button.title = item.name
      if let symbol {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      }
      button.imagePosition = .imageLeading
      button.contentTintColor = ListAppearancePalette.color(for: item.colorKey)
      button.font = HaruTypography.compactControl
      button.setAccessibilityLabel(item.name)
      button.haruTip = .init(title: item.name)
      button.click = onOpen
    }

    private final class OverviewHabitsSection: NSStackView {
      private let heading = NSTextField(labelWithString: String(localized: "Related habits"))
      private let listStack = NSStackView()
      private var rows = [String: BoardButton]()
      private var order: [String] = []
      private var lastItems: [OverviewLinkData]?
      var onOpen: ((String) -> Void)?

      init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 6
        translatesAutoresizingMaskIntoConstraints = false
        heading.font = .systemFont(ofSize: 13.5, weight: .semibold)
        listStack.orientation = .vertical
        listStack.alignment = .leading
        listStack.spacing = 6
        listStack.translatesAutoresizingMaskIntoConstraints = false
        addArrangedSubview(heading)
        addArrangedSubview(listStack)
        detachesHiddenViews = true
      }

      required init?(coder: NSCoder) { fatalError("Programmatic OverviewHabitsSection") }

      func update(_ items: [OverviewLinkData]) {
        guard lastItems != items else { return }
        lastItems = items
        let ids = items.map(\.id)
        let stale = rows.keys.filter { !ids.contains($0) }
        for id in stale {
          if let view = rows.removeValue(forKey: id) { view.removeFromSuperview() }
        }
        for item in items {
          let button: BoardButton
          if let existing = rows[item.id] {
            button = existing
          } else {
            button = BoardButton(item.name, symbol: "repeat.circle") {}
            button.font = HaruTypography.compactControl
            rows[item.id] = button
          }
          configureLinkButton(button, item: item, symbol: "repeat.circle") { [weak self] in
            self?.onOpen?(item.id)
          }
        }
        if order != ids {
          for view in rows.values { view.removeFromSuperview() }
          for id in ids {
            if let row = rows[id] { listStack.addArrangedSubview(row) }
          }
          order = ids
        }
      }
    }

    private final class OverviewSublistRow: NSStackView {
      private let iconView = NSImageView()
      private let nameButton = BoardButton("") {}
      private let spacer = NSView()
      private let healthDot = OverviewDotView()
      private let progressBar = ProjectProgressBar()
      private let countLabel = NSTextField(labelWithString: "")

      init() {
        super.init(frame: .zero)
        orientation = .horizontal
        alignment = .centerY
        spacing = 10
        translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown
        iconView.widthAnchor.constraint(equalToConstant: 18).isActive = true
        iconView.heightAnchor.constraint(equalToConstant: 18).isActive = true
        nameButton.font = HaruTypography.compactControl
        nameButton.imagePosition = .noImage
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        healthDot.isHidden = true
        progressBar.translatesAutoresizingMaskIntoConstraints = false
        progressBar.widthAnchor.constraint(equalToConstant: 90).isActive = true
        progressBar.heightAnchor.constraint(equalToConstant: 6).isActive = true
        countLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        countLabel.textColor = HaruColors.textSecondary
        for view in [iconView, nameButton, spacer, healthDot, progressBar, countLabel] {
          addArrangedSubview(view)
        }
        detachesHiddenViews = true
      }

      required init?(coder: NSCoder) { fatalError("Programmatic OverviewSublistRow") }

      func configure(_ item: OverviewSublistData, open: @escaping () -> Void) {
        iconView.image = NSImage(systemSymbolName: item.icon, accessibilityDescription: nil)?
          .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
        iconView.contentTintColor = ListAppearancePalette.color(for: item.colorKey)
        nameButton.title = item.name
        nameButton.font = HaruTypography.compactControl
        nameButton.setAccessibilityLabel(item.name)
        nameButton.haruTip = .init(title: item.name)
        nameButton.click = open
        if let health = item.health, !health.isEmpty {
          healthDot.color = ProjectPlan.healthTint(for: health)
          healthDot.isHidden = false
          healthDot.setAccessibilityElement(true)
          healthDot.setAccessibilityLabel(health)
        } else {
          healthDot.isHidden = true
          healthDot.setAccessibilityElement(false)
        }
        if let progress = item.progress {
          progressBar.progress = progress
          progressBar.setAccessibilityLabel(
            String(localized: "\(item.completed) of \(item.total) tasks complete"))
          progressBar.setAccessibilityValue(NSNumber(value: progress))
          progressBar.isHidden = false
          countLabel.stringValue = "\(item.completed)/\(item.total)"
          countLabel.isHidden = false
        } else {
          progressBar.isHidden = true
          countLabel.isHidden = true
        }
      }
    }

    private final class OverviewSublistsSection: NSStackView {
      private let heading = NSTextField(labelWithString: String(localized: "Sublists"))
      private let listStack = NSStackView()
      private var rows = [String: OverviewSublistRow]()
      private var order: [String] = []
      private var lastItems: [OverviewSublistData]?
      var onOpen: ((String) -> Void)?

      init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 8
        translatesAutoresizingMaskIntoConstraints = false
        heading.font = .systemFont(ofSize: 13.5, weight: .semibold)
        listStack.orientation = .vertical
        listStack.alignment = .leading
        listStack.spacing = 2
        listStack.translatesAutoresizingMaskIntoConstraints = false
        addArrangedSubview(heading)
        addArrangedSubview(listStack)
        listStack.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        detachesHiddenViews = true
      }

      required init?(coder: NSCoder) { fatalError("Programmatic OverviewSublistsSection") }

      func update(_ items: [OverviewSublistData]) {
        guard lastItems != items else { return }
        lastItems = items
        let ids = items.map(\.id)
        let stale = rows.keys.filter { !ids.contains($0) }
        for id in stale {
          if let view = rows.removeValue(forKey: id) { view.removeFromSuperview() }
        }
        for item in items {
          let row: OverviewSublistRow
          if let existing = rows[item.id] {
            row = existing
          } else {
            row = OverviewSublistRow()
            rows[item.id] = row
          }
          row.configure(item) { [weak self] in self?.onOpen?(item.id) }
        }
        if order != ids {
          for view in rows.values { view.removeFromSuperview() }
          for id in ids {
            if let row = rows[id] {
              listStack.addArrangedSubview(row)
              row.translatesAutoresizingMaskIntoConstraints = false
              row.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
            }
          }
          order = ids
        }
      }
    }

    private final class OverviewMilestoneRow: NSStackView {
      private let iconView = NSImageView()
      private let nameLabel = NSTextField(labelWithString: "")
      private let spacer = NSView()
      private let countLabel = NSTextField(labelWithString: "")
      private let targetLabel = NSTextField(labelWithString: "")
      private let removeButton = BoardButton("", symbol: "xmark") {}

      init() {
        super.init(frame: .zero)
        orientation = .horizontal
        alignment = .centerY
        spacing = 8
        edgeInsets = NSEdgeInsets(top: 4, left: 0, bottom: 4, right: 0)
        translatesAutoresizingMaskIntoConstraints = false
        iconView.image = NSImage(systemSymbolName: "diamond", accessibilityDescription: nil)?
          .withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
        iconView.contentTintColor = Kind.tasks.tint
        iconView.widthAnchor.constraint(equalToConstant: 14).isActive = true
        iconView.heightAnchor.constraint(equalToConstant: 14).isActive = true
        nameLabel.font = HaruTypography.compactControl
        nameLabel.lineBreakMode = .byTruncatingTail
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        countLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        countLabel.textColor = HaruColors.textSecondary
        targetLabel.font = HaruTypography.supporting
        targetLabel.textColor = HaruColors.textSecondary
        removeButton.contentTintColor = HaruColors.textTertiary
        for view in [iconView, nameLabel, spacer, countLabel, targetLabel, removeButton] {
          addArrangedSubview(view)
        }
        detachesHiddenViews = true
      }

      required init?(coder: NSCoder) { fatalError("Programmatic OverviewMilestoneRow") }

      func configure(_ item: OverviewMilestoneData, remove: @escaping () -> Void) {
        nameLabel.stringValue = item.milestone.name
        nameLabel.setAccessibilityLabel(item.milestone.name)
        if let completed = item.completed, let total = item.total, total > 0 {
          countLabel.stringValue = "\(completed)/\(total)"
          countLabel.isHidden = false
        } else {
          countLabel.isHidden = true
        }
        if let target = item.milestone.target {
          targetLabel.stringValue = target.formatted(.dateTime.month(.abbreviated).day())
          targetLabel.isHidden = false
        } else {
          targetLabel.isHidden = true
        }
        let removeLabel = String(localized: "Remove milestone \(item.milestone.name)")
        removeButton.haruTip = .init(title: removeLabel)
        removeButton.setAccessibilityLabel(removeLabel)
        removeButton.click = remove
      }
    }

    private final class OverviewMilestoneForm: NSStackView {
      private let nameField = HaruTextField(
        title: String(localized: "Milestone name"),
        text: "",
        placeholder: String(localized: "Milestone name"),
        variant: .subtle,
        scale: .compact
      )
      private let dateCheck = HaruCheckbox(
        title: String(localized: "Date"), isOn: false, scale: .compact)
      private let datePicker = HaruDatePicker(
        label: String(localized: "Milestone date"),
        date: Date(),
        placeholder: String(localized: "Set date"),
        variant: .subtle,
        scale: .compact
      ) { _ in }
      private lazy var addButton = HaruButton(
        String(localized: "Add"), variant: .primary, scale: .compact
      ) { [weak self] in
        self?.submit()
      }
      private lazy var cancelButton = HaruButton(
        String(localized: "Cancel"), variant: .ghost, scale: .compact
      ) { [weak self] in
        self?.onCancel?()
      }
      private var hasTarget = false
      var onCommit: ((String, Date?) -> Void)?
      var onCancel: (() -> Void)?

      init() {
        super.init(frame: .zero)
        orientation = .horizontal
        alignment = .centerY
        spacing = 8
        translatesAutoresizingMaskIntoConstraints = false
        nameField.setAccessibilityLabel(String(localized: "Milestone name"))
        nameField.onChange = { [weak self] text in
          self?.addButton.isEnabled = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        nameField.onSubmit = { [weak self] in self?.submit() }
        dateCheck.onChange = { [weak self] isOn in
          guard let self else { return }
          self.hasTarget = isOn
          self.datePicker.isHidden = !isOn
        }
        datePicker.onSelect = { [weak self] date in
          self?.datePicker.date = date
        }
        datePicker.isHidden = true
        addButton.isEnabled = false
        for view in [nameField, dateCheck, datePicker, addButton, cancelButton] as [NSView] {
          addArrangedSubview(view)
        }
        detachesHiddenViews = true
      }

      required init?(coder: NSCoder) { fatalError("Programmatic OverviewMilestoneForm") }

      var textField: NSTextField? {
        func find(_ view: NSView) -> NSTextField? {
          if let field = view as? NSTextField { return field }
          for sub in view.subviews {
            if let found = find(sub) { return found }
          }
          return nil
        }
        return find(nameField)
      }

      func begin() {
        nameField.text = ""
        hasTarget = false
        dateCheck.isOn = false
        datePicker.date = Date()
        datePicker.isHidden = true
        addButton.isEnabled = false
        DispatchQueue.main.async { [weak self] in
          guard let self, let window = self.window, let field = self.textField else { return }
          window.makeFirstResponder(field)
        }
      }

      func clear() {
        nameField.text = ""
        hasTarget = false
        dateCheck.isOn = false
        datePicker.isHidden = true
        addButton.isEnabled = false
      }

      private func submit() {
        let trimmed = nameField.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let target = hasTarget ? datePicker.date : nil
        onCommit?(trimmed, target)
      }
    }

    private final class OverviewMilestonesSection: NSStackView {
      private let heading = NSTextField(labelWithString: String(localized: "Milestones"))
      private let listStack = NSStackView()
      private let form = OverviewMilestoneForm()
      private var rows = [String: OverviewMilestoneRow]()
      private var order: [String] = []
      private var lastItems: [OverviewMilestoneData]?
      var onRemove: ((String) -> Void)?
      var onCommit: ((String, Date?) -> Void)?
      var onEditingChanged: (() -> Void)?
      private var adding = false

      var isEditing: Bool { adding }

      init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 8
        translatesAutoresizingMaskIntoConstraints = false
        heading.font = .systemFont(ofSize: 13.5, weight: .semibold)
        listStack.orientation = .vertical
        listStack.alignment = .leading
        listStack.spacing = 4
        listStack.translatesAutoresizingMaskIntoConstraints = false
        listStack.detachesHiddenViews = true
        addArrangedSubview(heading)
        addArrangedSubview(listStack)
        listStack.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        form.isHidden = true
        listStack.addArrangedSubview(form)
        form.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
        form.onCancel = { [weak self] in self?.endAdding() }
        form.onCommit = { [weak self] name, target in
          guard let self else { return }
          self.endAdding()
          self.onCommit?(name, target)
        }
        detachesHiddenViews = true
      }

      required init?(coder: NSCoder) { fatalError("Programmatic OverviewMilestonesSection") }

      func beginAdding() {
        guard !adding else { return }
        adding = true
        form.begin()
        form.isHidden = false
        onEditingChanged?()
      }

      private func endAdding() {
        guard adding else { return }
        adding = false
        form.isHidden = true
        form.clear()
        onEditingChanged?()
      }

      func update(_ items: [OverviewMilestoneData]) {
        guard lastItems != items else { return }
        lastItems = items
        let ids = items.map(\.milestone.id)
        let stale = rows.keys.filter { !ids.contains($0) }
        for id in stale {
          if let view = rows.removeValue(forKey: id) { view.removeFromSuperview() }
        }
        for item in items {
          let row: OverviewMilestoneRow
          if let existing = rows[item.milestone.id] {
            row = existing
          } else {
            row = OverviewMilestoneRow()
            rows[item.milestone.id] = row
          }
          row.configure(item) { [weak self] in self?.onRemove?(item.milestone.id) }
        }
        if order != ids {
          for view in rows.values { view.removeFromSuperview() }
          for (index, id) in ids.enumerated() {
            if let row = rows[id] {
              listStack.insertArrangedSubview(row, at: index)
              row.translatesAutoresizingMaskIntoConstraints = false
              row.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
            }
          }
          order = ids
        }
      }
    }

    private final class OverviewEstimatesSection: NSStackView {
      private let heading = NSTextField(labelWithString: String(localized: "Estimates"))
      private let row = NSStackView()
      private let durationColumn = OverviewMetricColumn()
      private let effortColumn = OverviewMetricColumn()
      private let unestimatedColumn = OverviewMetricColumn()
      private var lastData: OverviewEstimatesData?

      init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 6
        translatesAutoresizingMaskIntoConstraints = false
        heading.font = .systemFont(ofSize: 13.5, weight: .semibold)
        row.orientation = .horizontal
        row.alignment = .top
        row.spacing = 20
        row.detachesHiddenViews = true
        row.translatesAutoresizingMaskIntoConstraints = false
        row.addArrangedSubview(durationColumn)
        row.addArrangedSubview(effortColumn)
        row.addArrangedSubview(unestimatedColumn)
        addArrangedSubview(heading)
        addArrangedSubview(row)
        detachesHiddenViews = true
      }

      required init?(coder: NSCoder) { fatalError("Programmatic OverviewEstimatesSection") }

      func update(_ data: OverviewEstimatesData) {
        guard lastData != data else { return }
        lastData = data
        if data.estimatedOpenCount > 0 {
          let hours = data.openDuration / 60
          let minutes = data.openDuration % 60
          let formatted = hours > 0 ? "\(hours)h \(minutes)m" : "\(minutes)m"
          durationColumn.configure(
            title: String(localized: "Open duration"), value: formatted, secondary: true)
          durationColumn.isHidden = false
        } else {
          durationColumn.isHidden = true
        }
        if data.openEffort > 0 || data.completedEffort > 0 {
          effortColumn.configure(
            title: String(localized: "Effort"),
            value: "\(data.completedEffort) / \(data.completedEffort + data.openEffort) pts",
            secondary: true
          )
          effortColumn.isHidden = false
        } else {
          effortColumn.isHidden = true
        }
        if data.unestimatedOpenCount > 0 {
          unestimatedColumn.configure(
            title: String(localized: "Unestimated"),
            value: String(localized: "\(data.unestimatedOpenCount) open"),
            secondary: true
          )
          unestimatedColumn.isHidden = false
        } else {
          unestimatedColumn.isHidden = true
        }
      }
    }

    private final class OverviewActivitySection: NSStackView {
      private let heading = NSTextField(labelWithString: String(localized: "Activity"))
      private let subtitle = NSTextField(labelWithString: "")
      private let chart = WeeklyActivityChartView()
      private var lastData: OverviewActivityData?
      var onSelect: ((Date?) -> Void)?

      init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 8
        translatesAutoresizingMaskIntoConstraints = false
        heading.font = .systemFont(ofSize: 13.5, weight: .semibold)
        subtitle.font = HaruTypography.supporting
        subtitle.textColor = HaruColors.textSecondary
        chart.translatesAutoresizingMaskIntoConstraints = false
        let preferredChartWidth = chart.widthAnchor.constraint(equalToConstant: 460)
        preferredChartWidth.priority = .defaultHigh
        preferredChartWidth.isActive = true
        chart.heightAnchor.constraint(equalToConstant: 110).isActive = true
        chart.onSelect = { [weak self] week in self?.onSelect?(week) }
        addArrangedSubview(heading)
        addArrangedSubview(subtitle)
        addArrangedSubview(chart)
        chart.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor).isActive = true
        detachesHiddenViews = true
      }

      required init?(coder: NSCoder) { fatalError("Programmatic OverviewActivitySection") }

      func update(_ data: OverviewActivityData) {
        guard lastData != data else { return }
        lastData = data
        let selected = data.buckets.first { bucket in
          guard let selectedWeek = data.selectedWeek else { return false }
          return Calendar.current.isDate(
            bucket.weekStart, equalTo: selectedWeek, toGranularity: .weekOfYear)
        }
        let subtitleText = selected.map {
          String(localized: "Week of \($0.weekStart.formatted(.dateTime.month().day())) · \($0.completed) completed")
        } ?? String(localized: "Tasks completed over the last eight weeks")
        subtitle.stringValue = subtitleText
        chart.buckets = data.buckets
        chart.selectedWeek = data.selectedWeek
      }
    }

    private final class OverviewDependencyRow: NSStackView {
      private let iconView = NSImageView()
      private let nameButton = BoardButton("") {}
      private let spacer = NSView()
      private let removeButton = BoardButton("", symbol: "xmark") {}

      init() {
        super.init(frame: .zero)
        orientation = .horizontal
        alignment = .centerY
        spacing = 8
        edgeInsets = NSEdgeInsets(top: 3, left: 0, bottom: 3, right: 0)
        translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown
        iconView.widthAnchor.constraint(equalToConstant: 16).isActive = true
        iconView.heightAnchor.constraint(equalToConstant: 16).isActive = true
        nameButton.font = HaruTypography.compactControl
        nameButton.imagePosition = .noImage
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        removeButton.contentTintColor = HaruColors.textTertiary
        for view in [iconView, nameButton, spacer, removeButton] {
          addArrangedSubview(view)
        }
      }

      required init?(coder: NSCoder) { fatalError("Programmatic OverviewDependencyRow") }

      func configure(_ item: OverviewLinkData, open: @escaping () -> Void, remove: @escaping () -> Void) {
        iconView.image = NSImage(systemSymbolName: item.icon, accessibilityDescription: nil)?
          .withSymbolConfiguration(.init(pointSize: 12, weight: .regular))
        iconView.contentTintColor = ListAppearancePalette.color(for: item.colorKey)
        nameButton.title = item.name
        nameButton.font = HaruTypography.compactControl
        nameButton.setAccessibilityLabel(item.name)
        nameButton.haruTip = .init(title: item.name)
        nameButton.click = open
        removeButton.haruTip = .init(title: String(localized: "Remove dependency"))
        removeButton.setAccessibilityLabel(String(localized: "Remove dependency"))
        removeButton.click = remove
      }
    }

    private final class OverviewDependenciesSection: NSStackView {
      private let heading = NSTextField(labelWithString: String(localized: "Dependencies"))
      private let listStack = NSStackView()
      private var rows = [String: OverviewDependencyRow]()
      private var order: [String] = []
      private var lastItems: [OverviewLinkData]?
      var onOpen: ((String) -> Void)?
      var onRemove: ((String) -> Void)?

      init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 6
        translatesAutoresizingMaskIntoConstraints = false
        heading.font = .systemFont(ofSize: 13.5, weight: .semibold)
        listStack.orientation = .vertical
        listStack.alignment = .leading
        listStack.spacing = 0
        listStack.translatesAutoresizingMaskIntoConstraints = false
        addArrangedSubview(heading)
        addArrangedSubview(listStack)
        listStack.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        detachesHiddenViews = true
      }

      required init?(coder: NSCoder) { fatalError("Programmatic OverviewDependenciesSection") }

      func update(_ items: [OverviewLinkData]) {
        guard lastItems != items else { return }
        lastItems = items
        let ids = items.map(\.id)
        let stale = rows.keys.filter { !ids.contains($0) }
        for id in stale {
          if let view = rows.removeValue(forKey: id) { view.removeFromSuperview() }
        }
        for item in items {
          let row: OverviewDependencyRow
          if let existing = rows[item.id] {
            row = existing
          } else {
            row = OverviewDependencyRow()
            rows[item.id] = row
          }
          row.configure(item) { [weak self] in self?.onOpen?(item.id) } remove: { [weak self] in
            self?.onRemove?(item.id)
          }
        }
        if order != ids {
          for view in rows.values { view.removeFromSuperview() }
          for id in ids {
            if let row = rows[id] {
              listStack.addArrangedSubview(row)
              row.translatesAutoresizingMaskIntoConstraints = false
              row.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
            }
          }
          order = ids
        }
      }
    }

    private final class OverviewLinkedNotesSection: NSStackView {
      private let heading = NSTextField(labelWithString: String(localized: "Linked notes"))
      private let row = NSStackView()
      private let iconView = NSImageView()
      private let noteLabel = NSTextField(wrappingLabelWithString: "")
      private var lastNote: String?

      init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 6
        translatesAutoresizingMaskIntoConstraints = false
        heading.font = .systemFont(ofSize: 13.5, weight: .semibold)
        row.orientation = .horizontal
        row.alignment = .top
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        iconView.image = NSImage(systemSymbolName: "doc.text", accessibilityDescription: nil)?
          .withSymbolConfiguration(.init(pointSize: 12, weight: .regular))
        iconView.contentTintColor = HaruColors.textSecondary
        iconView.widthAnchor.constraint(equalToConstant: 14).isActive = true
        iconView.heightAnchor.constraint(equalToConstant: 14).isActive = true
        noteLabel.font = HaruTypography.body
        noteLabel.textColor = HaruColors.textPrimary
        noteLabel.maximumNumberOfLines = 0
        noteLabel.lineBreakMode = .byWordWrapping
        noteLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        noteLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(iconView)
        row.addArrangedSubview(noteLabel)
        addArrangedSubview(heading)
        addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        detachesHiddenViews = true
      }

      required init?(coder: NSCoder) { fatalError("Programmatic OverviewLinkedNotesSection") }

      func update(note: String) {
        guard lastNote != note else { return }
        lastNote = note
        noteLabel.stringValue = note
      }
    }
  #else
    /// Native UIKit 8-week interactive bar chart for project activity.
    private final class WeeklyActivityChartView: UIView {
      var buckets: [WeeklyActivityBucket] = [] {
        didSet {
          guard oldValue != buckets else { return }
          setNeedsDisplay()
        }
      }
      var selectedWeek: Date? { didSet { setNeedsDisplay() } }
      var onSelect: ((Date?) -> Void)?

      override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        addGestureRecognizer(tap)
      }

      required init?(coder: NSCoder) { fatalError("Programmatic WeeklyActivityChartView") }

      @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        guard !buckets.isEmpty else { return }
        let point = gesture.location(in: self)
        let slotWidth = max(1, bounds.width) / CGFloat(buckets.count)
        let index = Int(point.x / slotWidth)
        guard buckets.indices.contains(index) else { return }
        let tapped = buckets[index].weekStart
        if let selectedWeek, Calendar.current.isDate(selectedWeek, equalTo: tapped, toGranularity: .weekOfYear) {
          self.selectedWeek = nil
        } else {
          self.selectedWeek = tapped
        }
        onSelect?(self.selectedWeek)
      }

      override func draw(_ rect: CGRect) {
        guard !buckets.isEmpty else { return }
        let labelHeight: CGFloat = 18
        let plotHeight = max(10, bounds.height - labelHeight - 6)
        let maxCount = max(1, buckets.map(\.completed).max() ?? 1)
        let slotWidth = bounds.width / CGFloat(buckets.count)
        let barWidth = max(8, min(32, slotWidth * 0.58))

        let labelAttrs: [NSAttributedString.Key: Any] = [
          .font: UIFont.systemFont(ofSize: 10),
          .foregroundColor: HaruColors.textSecondary,
        ]
        let hasSelection = selectedWeek.map { week in
          buckets.contains {
            Calendar.current.isDate($0.weekStart, equalTo: week, toGranularity: .weekOfYear)
          }
        } ?? false

        for (i, bucket) in buckets.enumerated() {
          let ratio = CGFloat(bucket.completed) / CGFloat(maxCount)
          let barHeight = max(bucket.completed > 0 ? 4 : 1, plotHeight * ratio)
          let x = CGFloat(i) * slotWidth + (slotWidth - barWidth) / 2
          let y = plotHeight - barHeight
          let barRect = CGRect(x: x, y: y, width: barWidth, height: barHeight)

          let isSelected = !hasSelection || (selectedWeek.map {
            Calendar.current.isDate(bucket.weekStart, equalTo: $0, toGranularity: .weekOfYear)
          } ?? false)
          Kind.tasks.tint.withAlphaComponent(isSelected ? 0.85 : 0.30).setFill()
          UIBezierPath(roundedRect: barRect, cornerRadius: 3).fill()

          if i % 2 == 0 {
            let text = bucket.weekStart.formatted(.dateTime.month(.abbreviated).day()) as NSString
            let size = text.size(withAttributes: labelAttrs)
            text.draw(
              at: CGPoint(x: max(0, x + (barWidth - size.width) / 2), y: plotHeight + 4),
              withAttributes: labelAttrs
            )
          }
        }
      }
    }

    private struct IOSOverviewMetricsData: Equatable {
      var completedCount = 0
      var totalCount = 0
      var openCount = 0
      var progress: Double?
      var target: Date?
    }

    private struct IOSOverviewLinkData: Equatable {
      let id: String
      let name: String
      let icon: String
      let colorKey: String?
    }

    private final class IOSOverviewMetricsSection: UIStackView {
      private let summaryLabel = UILabel()
      private let progressBar = UIProgressView(progressViewStyle: .default)
      private var lastData: IOSOverviewMetricsData?

      init() {
        super.init(frame: .zero)
        axis = .vertical
        alignment = .fill
        spacing = 6
        summaryLabel.numberOfLines = 0
        summaryLabel.font = HaruTypography.body
        summaryLabel.textColor = HaruColors.textPrimary
        progressBar.tintColor = Kind.tasks.tint
        addArrangedSubview(summaryLabel)
        addArrangedSubview(progressBar)
      }

      required init(coder: NSCoder) { fatalError("Programmatic IOSOverviewMetricsSection") }

      func update(_ data: IOSOverviewMetricsData) {
        guard lastData != data else { return }
        lastData = data
        var parts = [String]()
        if data.totalCount > 0 {
          parts.append(String(localized: "Completed: \(data.completedCount)/\(data.totalCount)"))
          parts.append(String(localized: "Open: \(data.openCount)"))
        }
        if let target = data.target {
          parts.append(String(localized: "Target: \(target.formatted(.dateTime.month(.abbreviated).day()))"))
        }
        summaryLabel.text = parts.joined(separator: " · ")
        if let progress = data.progress {
          progressBar.progress = Float(progress)
          progressBar.isHidden = false
          progressBar.accessibilityLabel = String(
            localized: "\(data.completedCount) of \(data.totalCount) tasks complete")
        } else {
          progressBar.isHidden = true
        }
      }
    }

    private final class IOSOverviewSublistsSection: UIStackView {
      private let heading = UILabel()
      private let listStack = UIStackView()
      private var rows = [String: UIButton]()
      private var order: [String] = []
      private var lastItems: [IOSOverviewLinkData]?
      var onOpen: ((String) -> Void)?

      init() {
        super.init(frame: .zero)
        axis = .vertical
        alignment = .fill
        spacing = 8
        heading.text = String(localized: "Sublists")
        heading.font = HaruTypography.inlineTitle
        listStack.axis = .vertical
        listStack.alignment = .fill
        listStack.spacing = 4
        addArrangedSubview(heading)
        addArrangedSubview(listStack)
      }

      required init(coder: NSCoder) { fatalError("Programmatic IOSOverviewSublistsSection") }

      func update(_ items: [IOSOverviewLinkData]) {
        guard lastItems != items else { return }
        lastItems = items
        let ids = items.map(\.id)
        let stale = rows.keys.filter { !ids.contains($0) }
        for id in stale {
          if let view = rows.removeValue(forKey: id) { view.removeFromSuperview() }
        }
        for item in items {
          var config = UIButton.Configuration.plain()
          config.title = item.name
          config.image = UIImage(systemName: item.icon)
          config.imagePadding = 8
          config.baseForegroundColor = ListAppearancePalette.color(for: item.colorKey)
          if let existing = rows[item.id] {
            existing.configuration = config
            existing.accessibilityLabel = item.name
          } else {
            let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
              self?.onOpen?(item.id)
            })
            button.contentHorizontalAlignment = .leading
            rows[item.id] = button
          }
        }
        if order != ids {
          for view in rows.values { view.removeFromSuperview() }
          for id in ids {
            if let row = rows[id] { listStack.addArrangedSubview(row) }
          }
          order = ids
        }
      }
    }

    private final class IOSOverviewMilestonesSection: UIStackView {
      private let heading = UILabel()
      private let listStack = UIStackView()
      private var rows = [String: UILabel]()
      private var order: [String] = []
      private var lastItems: [Milestone]?

      init() {
        super.init(frame: .zero)
        axis = .vertical
        alignment = .fill
        spacing = 4
        heading.text = String(localized: "Milestones")
        heading.font = HaruTypography.inlineTitle
        listStack.axis = .vertical
        listStack.alignment = .fill
        listStack.spacing = 4
        addArrangedSubview(heading)
        addArrangedSubview(listStack)
      }

      required init(coder: NSCoder) { fatalError("Programmatic IOSOverviewMilestonesSection") }

      func update(_ items: [Milestone]) {
        guard lastItems != items else { return }
        lastItems = items
        let ids = items.map(\.id)
        let stale = rows.keys.filter { !ids.contains($0) }
        for id in stale {
          if let view = rows.removeValue(forKey: id) { view.removeFromSuperview() }
        }
        for item in items {
          let label: UILabel
          if let existing = rows[item.id] {
            label = existing
          } else {
            label = UILabel()
            label.font = HaruTypography.body
            label.textColor = HaruColors.textPrimary
            label.numberOfLines = 0
            rows[item.id] = label
          }
          if let target = item.target {
            label.text = "◆ " + item.name + " · "
              + target.formatted(.dateTime.month(.abbreviated).day())
          } else {
            label.text = "◆ " + item.name
          }
        }
        if order != ids {
          for view in rows.values { view.removeFromSuperview() }
          for id in ids {
            if let row = rows[id] { listStack.addArrangedSubview(row) }
          }
          order = ids
        }
      }
    }

    private final class IOSOverviewActivitySection: UIStackView {
      private let heading = UILabel()
      private let chart = WeeklyActivityChartView()
      private var lastData: (buckets: [WeeklyActivityBucket], selected: Date?)?
      var onSelect: ((Date?) -> Void)?

      init() {
        super.init(frame: .zero)
        axis = .vertical
        alignment = .fill
        spacing = 8
        heading.text = String(localized: "Activity")
        heading.font = HaruTypography.inlineTitle
        chart.heightAnchor.constraint(equalToConstant: 110).isActive = true
        chart.onSelect = { [weak self] week in self?.onSelect?(week) }
        addArrangedSubview(heading)
        addArrangedSubview(chart)
      }

      required init(coder: NSCoder) { fatalError("Programmatic IOSOverviewActivitySection") }

      func update(buckets: [WeeklyActivityBucket], selectedWeek: Date?) {
        if lastData?.buckets == buckets, lastData?.selected == selectedWeek { return }
        lastData = (buckets, selectedWeek)
        chart.buckets = buckets
        chart.selectedWeek = selectedWeek
      }
    }
  #endif

  /// Concise, intentional planning Overview (Sections 11 & 12).
  final class ProjectOverviewCanvas: ProjectOverviewCanvasBase {
    private let w: TaskList
    private let project: CollectionRecord

    private let editor = DraftEditor()
    private var draftText: String?
    private var draftMedia: DraftMedia?
    private var draftFiles: [String: Data]?
    private var saveTimer: Task<Void, Never>?
    private var subscription: AnyCancellable?

    private var selectedActivityWeek: Date?

    private var liveList: CollectionRecord {
      w.catalog.activeGroup(project.id) ?? project
    }
    private var plan: ProjectPlan {
      liveList.planning ?? ProjectPlan()
    }
    private var summary: TaskList.ListSummary {
      w.listSummary(for: project.id, includeDescendants: true)
    }
    private var immediateChildren: [CollectionRecord] {
      w.catalog.listChildren(of: project.id)
    }
    private var dependencyLists: [CollectionRecord] {
      plan.requires.compactMap { w.catalog.activeGroup($0) }
    }
    private var availableDependencies: [CollectionRecord] {
      let existing = Set(plan.requires + [project.id])
      return w.catalog.groups(.project).filter { !existing.contains($0.id) }
    }

    private var weeklyActivity: [WeeklyActivityBucket] {
      let cal = Calendar.current
      let now = Date()
      guard let currentWeek = cal.dateInterval(of: .weekOfYear, for: now)?.start else { return [] }
      let weeks: [Date] = (0..<8).reversed().compactMap {
        cal.date(byAdding: .weekOfYear, value: -$0, to: currentWeek)
      }
      let scopeIDs = w.catalog.listSubtreeIDs(of: project.id)
      var counts = Dictionary(uniqueKeysWithValues: weeks.map { ($0, 0) })
      for task in w.items where !task.trashed && task.collectionID.map(scopeIDs.contains) == true {
        if let completed = task.completed,
          let wk = cal.dateInterval(of: .weekOfYear, for: completed)?.start,
          counts[wk] != nil
        {
          counts[wk, default: 0] += 1
        }
        for occ in (task.history ?? []) where !occ.skipped {
          if let wk = cal.dateInterval(of: .weekOfYear, for: occ.at)?.start,
            counts[wk] != nil
          {
            counts[wk, default: 0] += 1
          }
        }
      }
      let result = weeks.map { WeeklyActivityBucket(weekStart: $0, completed: counts[$0] ?? 0) }
      return result.contains(where: { $0.completed > 0 }) ? result : []
    }

    private func updatePlan(_ mutate: (inout ProjectPlan) -> Void) {
      var updated = liveList
      var next = updated.planning ?? ProjectPlan()
      mutate(&next)
      updated.planning = next
      _ = w.saveGroup(updated)
      refresh(force: true)
    }

    private func scheduleDescriptionSave() {
      saveTimer?.cancel()
      saveTimer = Task { @MainActor [weak self] in
        do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
        self?.saveDescription()
      }
    }

    private func saveDescription() {
      guard let draftText, var latest = w.catalog.activeGroup(project.id) else { return }
      var nextPlan = latest.planning ?? ProjectPlan()
      let changed = latest.summaryRuns != draftMedia?.runs
        || latest.summaryEmbeds != draftMedia?.placements
        || latest.attachments != draftMedia?.records
      latest.summaryRuns = draftMedia?.runs
      latest.summaryEmbeds = draftMedia?.placements
      latest.attachments = draftMedia?.records
      var payload = [String: Data]()
      for file in (draftMedia?.records ?? [:]).values {
        if let bytes = draftFiles?[file.id] { payload[file.key] = bytes }
      }
      if nextPlan.summary != draftText || changed {
        nextPlan.summary = draftText
        latest.planning = nextPlan
        guard w.saveGroup(latest, media: payload.isEmpty ? nil : payload) else { return }
      }
      self.draftText = nil
    }

    #if os(macOS)
      private let scrollView = NSScrollView()
      private let contentStack = NSStackView()
      private let dynamicStack = NSStackView()
      private var descriptionView: DraftWritingView?
      private let metricsSection = OverviewMetricsSection()
      private let habitsSection = OverviewHabitsSection()
      private let sublistsSection = OverviewSublistsSection()
      private let milestonesSection = OverviewMilestonesSection()
      private let estimatesSection = OverviewEstimatesSection()
      private let activitySection = OverviewActivitySection()
      private let dependenciesSection = OverviewDependenciesSection()
      private let notesSection = OverviewLinkedNotesSection()
      private lazy var addButton = HaruButton(
        String(localized: "Add to overview"),
        systemImage: "plus",
        variant: .ghost,
        scale: .compact
      ) { [weak self] in
        self?.showAddMenu()
      }
      private var addPanel: BoardPanel?
      private var lastCatalog: UUID?
      private var lastLibrary: UUID?
      private var refreshScheduled = false

      override var isFlipped: Bool { true }

      init(w: TaskList, project: CollectionRecord) {
        self.w = w
        self.project = project
        super.init(frame: .zero)
        setupMac()
        subscription = w.objectWillChange.sink { [weak self] _ in
          self?.scheduleRefresh()
        }
        refresh(force: true)
      }

      required init?(coder: NSCoder) { fatalError("Programmatic ProjectOverviewCanvas") }

      deinit {
        saveTimer?.cancel()
      }

      override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
          saveTimer?.cancel()
          saveTimer = nil
          saveDescription()
          addPanel?.close()
          addPanel = nil
        }
        super.viewWillMove(toWindow: newWindow)
      }

      private func setupMac() {
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)

        let doc = BoardFlipped()
        doc.translatesAutoresizingMaskIntoConstraints = false
        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 24
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(contentStack)
        scrollView.documentView = doc

        NSLayoutConstraint.activate([
          scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
          scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
          scrollView.topAnchor.constraint(equalTo: topAnchor),
          scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
          doc.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
          contentStack.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: 28),
          contentStack.trailingAnchor.constraint(lessThanOrEqualTo: doc.trailingAnchor, constant: -28),
          contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: 780),
          contentStack.topAnchor.constraint(equalTo: doc.topAnchor, constant: 20),
          contentStack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -24),
        ])

        // Persistent description editor (never torn down during section refresh)
        let descRow = NSStackView()
        descRow.orientation = .horizontal
        descRow.alignment = .top
        descRow.spacing = 4
        let initialMedia = DraftMedia(
          records: liveList.attachments ?? [:],
          placements: liveList.summaryEmbeds ?? [],
          runs: liveList.summaryRuns
        )
        let writing = DraftWritingView(
          w: w,
          editor: editor,
          text: liveList.planning?.summary ?? "",
          media: initialMedia,
          files: nil,
          placeholder: String(localized: "Add details…")
        ) { [weak self] text, media, files in
          self?.draftText = text
          self?.draftMedia = media
          self?.draftFiles = files
          self?.scheduleDescriptionSave()
        }
        descriptionView = writing
        let clip = DraftPaperclip(w: w, editor: editor)
        descRow.addArrangedSubview(writing)
        descRow.addArrangedSubview(clip)
        contentStack.addArrangedSubview(descRow)
        descRow.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        dynamicStack.orientation = .vertical
        dynamicStack.alignment = .leading
        dynamicStack.spacing = 24
        dynamicStack.detachesHiddenViews = true
        dynamicStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(dynamicStack)
        dynamicStack.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true

        habitsSection.onOpen = { [weak self] id in
          guard let self, let habit = self.w.catalog.activeGroup(id) else { return }
          self.w.openHabit(habit)
        }
        sublistsSection.onOpen = { [weak self] id in
          self?.w.browse(group: id)
        }
        milestonesSection.onRemove = { [weak self] id in
          self?.updatePlan { $0.milestones.removeAll { $0.id == id } }
        }
        milestonesSection.onCommit = { [weak self] name, target in
          self?.updatePlan {
            $0.milestones.append(Milestone(name: name, target: target))
          }
        }
        milestonesSection.onEditingChanged = { [weak self] in
          self?.updateMilestoneVisibility()
        }
        activitySection.onSelect = { [weak self] week in
          guard let self else { return }
          self.selectedActivityWeek = week
          self.refresh(force: true)
        }
        dependenciesSection.onOpen = { [weak self] id in
          self?.w.browse(group: id)
        }
        dependenciesSection.onRemove = { [weak self] id in
          self?.updatePlan { $0.requires.removeAll { $0 == id } }
        }

        let sections: [NSView] = [
          metricsSection, habitsSection, sublistsSection, milestonesSection,
          estimatesSection, activitySection, dependenciesSection, notesSection,
        ]
        for section in sections {
          section.isHidden = true
          dynamicStack.addArrangedSubview(section)
          section.widthAnchor.constraint(equalTo: dynamicStack.widthAnchor).isActive = true
        }
        dynamicStack.addArrangedSubview(addButton)
      }

      private func scheduleRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.async { [weak self] in
          self?.refreshScheduled = false
          self?.refresh()
        }
      }

      private func refresh(force: Bool = false) {
        let catalog = w.catalogRevision
        let library = w.libraryRevision
        guard force || lastCatalog != catalog || lastLibrary != library else { return }
        lastCatalog = catalog
        lastLibrary = library
        updateSections()
      }

      private func updateMilestoneVisibility() {
        milestonesSection.isHidden = plan.milestones.isEmpty && !milestonesSection.isEditing
      }

      private func updateSections() {
        let currentPlan = plan
        let currentSummary = summary

        metricsSection.isHidden = !(currentSummary.totalCount > 0 || currentPlan.target != nil)
        if !metricsSection.isHidden {
          metricsSection.update(OverviewMetricsData(
            completedCount: currentSummary.completedCount,
            totalCount: currentSummary.totalCount,
            openCount: currentSummary.openCount,
            progress: currentSummary.progress,
            target: currentPlan.target,
            derivedTarget: currentSummary.derivedTarget,
            childHealthCounts: currentSummary.childHealthCounts
          ))
        }

        let habits = w.catalog.groups(.habit).filter {
          $0.habit?.listID == project.id && $0.habit?.stopped != true
        }.map {
          OverviewLinkData(id: $0.id, name: $0.name, icon: "repeat.circle", colorKey: $0.color)
        }
        habitsSection.isHidden = habits.isEmpty
        if !habits.isEmpty { habitsSection.update(habits) }

        let children = immediateChildren.map { child -> OverviewSublistData in
          let childSummary = w.listSummary(for: child.id, includeDescendants: true)
          let childPlan = child.planning
          return OverviewSublistData(
            id: child.id,
            name: child.name,
            icon: child.listIconName,
            colorKey: child.color,
            health: childPlan?.health.flatMap { $0.isEmpty ? nil : $0 },
            progress: childSummary.progress,
            completed: childSummary.completedCount,
            total: childSummary.totalCount
          )
        }
        sublistsSection.isHidden = children.isEmpty
        if !children.isEmpty { sublistsSection.update(children) }

        let milestones = currentPlan.milestones.map { milestone -> OverviewMilestoneData in
          let counts = w.plan.milestones?[milestone.id]
          if let counts, counts.count == 2, counts[1] > 0 {
            return OverviewMilestoneData(milestone: milestone, completed: counts[0], total: counts[1])
          }
          return OverviewMilestoneData(milestone: milestone, completed: nil, total: nil)
        }
        milestonesSection.update(milestones)
        updateMilestoneVisibility()

        let estimates = OverviewEstimatesData(
          estimatedOpenCount: currentSummary.estimatedOpenCount,
          openDuration: currentSummary.openDuration,
          openEffort: currentSummary.openEffort,
          completedEffort: currentSummary.completedEffort,
          unestimatedOpenCount: currentSummary.unestimatedOpenCount
        )
        estimatesSection.isHidden = !(
          currentSummary.estimatedOpenCount > 0 || currentSummary.openEffort > 0
            || currentSummary.completedEffort > 0
        )
        if !estimatesSection.isHidden { estimatesSection.update(estimates) }

        let weekly = weeklyActivity
        activitySection.isHidden = weekly.isEmpty
        if !weekly.isEmpty {
          activitySection.update(OverviewActivityData(
            buckets: weekly, selectedWeek: selectedActivityWeek))
        }

        let dependencies = dependencyLists.map {
          OverviewLinkData(id: $0.id, name: $0.name, icon: $0.listIconName, colorKey: $0.color)
        }
        dependenciesSection.isHidden = dependencies.isEmpty
        if !dependencies.isEmpty { dependenciesSection.update(dependencies) }

        let note = currentPlan.note.trimmingCharacters(in: .whitespacesAndNewlines)
        notesSection.isHidden = note.isEmpty
        if !note.isEmpty { notesSection.update(note: currentPlan.note) }
      }

      private func showAddMenu() {
        guard addButton.window != nil else { return }
        var actions: [BoardAction] = [
          BoardAction(String(localized: "Milestone"), "diamond") { [weak self] in
            self?.milestonesSection.beginAdding()
          }
        ]
        let available = availableDependencies
        if !available.isEmpty {
          actions.append(BoardAction(
            String(localized: "Dependency"),
            "arrow.triangle.branch",
            children: available.map { dep in
              BoardAction(dep.name, dep.listIconName, symbolTint: dep.listTintColor) { [weak self] in
                self?.updatePlan { $0.requires.append(dep.id) }
              }
            }
          ))
        }
        if plan.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          actions.append(BoardAction(String(localized: "Description"), "text.alignleft") { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self.editor.owner.view)
          })
        }
        actions.append(BoardAction(String(localized: "List settings…"), "gearshape") { [weak self] in
          guard let self else { return }
          self.w.listSettingsTarget = self.liveList
        })
        addPanel?.close()
        let panel = BoardPanel(actions: actions, width: 260)
        addPanel = panel
        panel.closed = { [weak self] in self?.addPanel = nil }
        panel.show(from: addButton, rect: addButton.bounds)
      }
    #else
      private let scrollView = UIScrollView()
      private let contentStack = UIStackView()
      private let dynamicStack = UIStackView()
      private let metricsSection = IOSOverviewMetricsSection()
      private let sublistsSection = IOSOverviewSublistsSection()
      private let milestonesSection = IOSOverviewMilestonesSection()
      private let activitySection = IOSOverviewActivitySection()
      private lazy var settingsButton: UIButton = {
        let button = UIButton(type: .system, primaryAction: UIAction(
          title: String(localized: "List settings…")
        ) { [weak self] _ in
          guard let self else { return }
          self.w.listSettingsTarget = self.liveList
        })
        button.contentHorizontalAlignment = .leading
        return button
      }()
      private var lastCatalog: UUID?
      private var lastLibrary: UUID?
      private var refreshScheduled = false

      init(w: TaskList, project: CollectionRecord) {
        self.w = w
        self.project = project
        super.init(nibName: nil, bundle: nil)
      }

      required init?(coder: NSCoder) { fatalError("Programmatic ProjectOverviewCanvas") }

      override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = HaruColors.surfaceBase
        scrollView.keyboardDismissMode = .interactive
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

        contentStack.axis = .vertical
        contentStack.spacing = 20
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentStack)

        NSLayoutConstraint.activate([
          scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
          scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
          scrollView.topAnchor.constraint(equalTo: view.topAnchor),
          scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
          contentStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 16),
          contentStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -16),
          contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 16),
          contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -24),
          contentStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -32),
        ])

        let initialMedia = DraftMedia(
          records: liveList.attachments ?? [:],
          placements: liveList.summaryEmbeds ?? [],
          runs: liveList.summaryRuns
        )
        let writing = DraftWritingView(
          w: w,
          editor: editor,
          text: liveList.planning?.summary ?? "",
          media: initialMedia,
          files: nil,
          placeholder: String(localized: "Add details…")
        ) { [weak self] text, media, files in
          self?.draftText = text
          self?.draftMedia = media
          self?.draftFiles = files
          self?.scheduleDescriptionSave()
        }
        contentStack.addArrangedSubview(writing)

        dynamicStack.axis = .vertical
        dynamicStack.spacing = 18
        contentStack.addArrangedSubview(dynamicStack)

        sublistsSection.onOpen = { [weak self] id in self?.w.browse(group: id) }
        activitySection.onSelect = { [weak self] week in
          guard let self else { return }
          self.selectedActivityWeek = week
          self.refresh(force: true)
        }
        for section in [metricsSection, sublistsSection, milestonesSection, activitySection] as [UIView] {
          section.isHidden = true
          dynamicStack.addArrangedSubview(section)
        }
        dynamicStack.addArrangedSubview(settingsButton)
        subscription = w.objectWillChange.sink { [weak self] _ in
          self?.scheduleIOSRefresh()
        }
        refresh(force: true)
      }

      override func viewWillDisappear(_ animated: Bool) {
        saveTimer?.cancel()
        saveTimer = nil
        super.viewWillDisappear(animated)
        saveDescription()
      }

      private func scheduleIOSRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.async { [weak self] in
          self?.refreshScheduled = false
          self?.refresh()
        }
      }

      private func refresh(force: Bool = false) {
        let catalog = w.catalogRevision
        let library = w.libraryRevision
        guard force || catalog != lastCatalog || library != lastLibrary else { return }
        lastCatalog = catalog
        lastLibrary = library
        let currentPlan = plan
        let currentSummary = summary

        metricsSection.isHidden = !(currentSummary.totalCount > 0 || currentPlan.target != nil)
        if !metricsSection.isHidden {
          metricsSection.update(IOSOverviewMetricsData(
            completedCount: currentSummary.completedCount,
            totalCount: currentSummary.totalCount,
            openCount: currentSummary.openCount,
            progress: currentSummary.progress,
            target: currentPlan.target
          ))
        }

        let children = immediateChildren.map {
          IOSOverviewLinkData(
            id: $0.id, name: $0.name, icon: $0.listIconName, colorKey: $0.color)
        }
        sublistsSection.isHidden = children.isEmpty
        if !children.isEmpty { sublistsSection.update(children) }

        milestonesSection.isHidden = currentPlan.milestones.isEmpty
        if !currentPlan.milestones.isEmpty {
          milestonesSection.update(currentPlan.milestones)
        }

        let activity = weeklyActivity
        activitySection.isHidden = activity.isEmpty
        if !activity.isEmpty {
          activitySection.update(buckets: activity, selectedWeek: selectedActivityWeek)
        }
      }
    #endif
  }

  /// Modal wrapper kept for sheet bindings; renders the unified `ProjectOverviewCanvas`.
  #if os(macOS)
    final class ProjectOverview: NSViewController {
      private let w: TaskList
      private let project: CollectionRecord

      init(w: TaskList, project: CollectionRecord, plan: ProjectPlan) {
        self.w = w
        self.project = project
        super.init(nibName: nil, bundle: nil)
      }

      required init?(coder: NSCoder) { fatalError("Programmatic ProjectOverview") }

      override func loadView() {
        let root = DesktopSurface(HaruColors.surfaceBase)
        preferredContentSize = CGSize(width: 560, height: 500)
        root.frame = NSRect(origin: .zero, size: preferredContentSize)
        view = root

        let header = NSStackView()
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 8
        header.edgeInsets = NSEdgeInsets(top: 12, left: 20, bottom: 12, right: 20)
        header.translatesAutoresizingMaskIntoConstraints = false
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: project.listIconName, accessibilityDescription: nil)
        icon.contentTintColor = project.listTintColor
        let titleLbl = NSTextField(labelWithString: project.name)
        titleLbl.font = .systemFont(ofSize: 15, weight: .semibold)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let doneBtn = NSButton(title: String(localized: "Done"), target: self, action: #selector(doneTapped))
        doneBtn.bezelStyle = .rounded
        doneBtn.bezelColor = HaruColors.primaryAction
        doneBtn.contentTintColor = HaruColors.onPrimaryAction
        doneBtn.controlSize = .small
        header.addArrangedSubview(icon)
        header.addArrangedSubview(titleLbl)
        header.addArrangedSubview(spacer)
        header.addArrangedSubview(doneBtn)

        let canvas = ProjectOverviewCanvas(w: w, project: project)
        canvas.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(header)
        root.addSubview(canvas)
        NSLayoutConstraint.activate([
          header.leadingAnchor.constraint(equalTo: root.leadingAnchor),
          header.trailingAnchor.constraint(equalTo: root.trailingAnchor),
          header.topAnchor.constraint(equalTo: root.topAnchor),
          canvas.leadingAnchor.constraint(equalTo: root.leadingAnchor),
          canvas.trailingAnchor.constraint(equalTo: root.trailingAnchor),
          canvas.topAnchor.constraint(equalTo: header.bottomAnchor),
          canvas.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
      }

      @objc private func doneTapped() {
        if let sheet = view.window, let parent = sheet.sheetParent {
          parent.endSheet(sheet)
        } else {
          dismiss(nil)
        }
      }
    }
  #else
    final class ProjectOverview: UIViewController {
      private let w: TaskList
      private let project: CollectionRecord

      init(w: TaskList, project: CollectionRecord, plan: ProjectPlan) {
        self.w = w
        self.project = project
        super.init(nibName: nil, bundle: nil)
        title = project.name
      }

      required init?(coder: NSCoder) { fatalError("Programmatic ProjectOverview") }

      override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = HaruColors.surfaceBase
        navigationItem.rightBarButtonItem = UIBarButtonItem(
          barButtonSystemItem: .done,
          target: self,
          action: #selector(doneTapped)
        )
        let canvas = ProjectOverviewCanvas(w: w, project: project)
        addChild(canvas)
        canvas.view.frame = view.bounds
        canvas.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(canvas.view)
        canvas.didMove(toParent: self)
      }

      @objc private func doneTapped() { dismiss(animated: true) }
    }
  #endif
#endif

#if TASKS
  import Combine
  import Foundation
  #if os(macOS)
    import AppKit
    typealias ProjectPortfolioBase = NSView
  #else
    import UIKit
    typealias ProjectPortfolioBase = UIViewController
  #endif

  extension TaskList {
    func listPreview(_ list: CollectionRecord) -> HaruTooltipContent {
      let summary = listSummary(for: list.id)
      let plan = list.planning
      var facts = [
        HaruTooltipDetail(
          label: String(localized: "Progress including sublists"),
          value: String(localized: "\(summary.completedCount) of \(summary.totalCount) tasks complete"),
          systemImage: "checklist"
        )
      ]
      if let status = plan?.status, !status.isEmpty {
        facts.append(.init(label: String(localized: "Status"), value: status, systemImage: "circle.dotted"))
      }
      if let target = plan?.target {
        facts.append(.init(
          label: String(localized: "Target"),
          value: target.formatted(date: .long, time: .omitted),
          systemImage: "calendar"
        ))
      }
      return .init(title: list.name, details: facts)
    }
  }

  #if os(macOS)
    // MARK: - Portfolio model

    private enum PortfolioMetrics {
      static let horizontalInset: CGFloat = 16
      static let verticalPadding: CGFloat = 12
      static let nameMinWidth: CGFloat = 160
      static let columnSpacing: CGFloat = 16
      static let controlSpacing: CGFloat = 12
      static let progressWidth: CGFloat = 110
      static let statusWidth: CGFloat = 110
      static let targetWidth: CGFloat = 142
      static let countMinWidth: CGFloat = 36
      static let progressCountSpacing: CGFloat = 8
      static let titleHeight: CGFloat = 16
      static let sublineHeight: CGFloat = 16
      static let stackedGap: CGFloat = 8
      static let headerHeight: CGFloat = 28
      static let nameIconSize: CGFloat = 16
      static let nameIconSpacing: CGFloat = 8
      static let chevronWidth: CGFloat = 10
      static let controlsWidth = progressWidth + controlSpacing + statusWidth + controlSpacing + targetWidth
      static let horizontalCellContentWidth = horizontalInset * 2 + nameMinWidth + columnSpacing + controlsWidth
      static let controlHeight = HaruMetrics.compactControlHeight

      struct ControlFrames {
        let progress: CGRect
        let status: CGRect
        let target: CGRect
        let totalWidth: CGFloat
      }

      static func controlFrames(in content: CGRect, y: CGFloat, height: CGFloat) -> ControlFrames {
        let available = max(0, content.width - controlSpacing * 2)
        let base: (CGFloat, CGFloat, CGFloat) = (progressWidth, statusWidth, targetWidth)
        let widths: (CGFloat, CGFloat, CGFloat)
        if available >= base.0 + base.1 + base.2 {
          widths = base
        } else {
          let scale = available / (base.0 + base.1 + base.2)
          widths = (floor(base.0 * scale), floor(base.1 * scale), floor(base.2 * scale))
        }
        let total = widths.0 + widths.1 + widths.2 + controlSpacing * 2
        var x = content.maxX - total
        let progress = CGRect(x: x, y: y, width: widths.0, height: height)
        x += widths.0 + controlSpacing
        let status = CGRect(x: x, y: y, width: widths.1, height: height)
        x += widths.1 + controlSpacing
        let target = CGRect(x: x, y: y, width: widths.2, height: height)
        return ControlFrames(progress: progress, status: status, target: target, totalWidth: total)
      }
    }

    private struct PortfolioRowModel: Equatable {
      let id: String
      let name: String
      let icon: String
      let colorKey: String?
      let health: String?
      let dependencies: String?
      let progress: Double?
      let completed: Int
      let total: Int
      let status: String?
      let target: Date?
      let depth: Int

      var nameHeight: CGFloat {
        PortfolioMetrics.titleHeight
          + (health == nil ? 0 : PortfolioMetrics.sublineHeight)
          + (dependencies == nil ? 0 : PortfolioMetrics.sublineHeight)
      }

      func isStacked(cellWidth: CGFloat) -> Bool {
        cellWidth < PortfolioMetrics.horizontalCellContentWidth
      }

      func rowHeight(cellWidth: CGFloat) -> CGFloat {
        let stacked = isStacked(cellWidth: cellWidth)
        let content = stacked
          ? nameHeight + PortfolioMetrics.stackedGap + PortfolioMetrics.controlHeight
          : max(PortfolioMetrics.controlHeight, nameHeight)
        return content + PortfolioMetrics.verticalPadding * 2
      }
    }

    private struct PortfolioCandidate: Equatable {
      let id: String
      let name: String
    }

    private struct PortfolioSnapshot {
      let projects: [String: PortfolioRowModel]
      let roots: [String]
      let children: [String: [String]]
      let candidates: [PortfolioCandidate]
      let catalog: UUID
      let library: UUID

      var isEmpty: Bool { roots.isEmpty }
    }

    private final class PortfolioNode: NSObject {
      let id: String
      var model: PortfolioRowModel
      var children: [PortfolioNode] = []
      weak var parent: PortfolioNode?

      init(model: PortfolioRowModel) {
        id = model.id
        self.model = model
      }
    }

    // MARK: - Outline view

    private final class PortfolioOutlineView: NSOutlineView {
      var onOpenSelected: ((PortfolioNode) -> Void)?

      override func keyDown(with event: NSEvent) {
        if (event.keyCode == 36 || event.keyCode == 76), selectedRow >= 0,
          let node = item(atRow: selectedRow) as? PortfolioNode
        {
          onOpenSelected?(node)
          return
        }
        super.keyDown(with: event)
      }

      override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
        true
      }
    }

    private final class PortfolioRowDecoration: NSTableRowView {
      var hovered = false {
        didSet {
          guard oldValue != hovered else { return }
          needsDisplay = true
        }
      }

      override var isFlipped: Bool { true }

      override func drawBackground(in dirtyRect: NSRect) {
        if hovered, !isSelected {
          HaruColors.surfaceHover.setFill()
          let rect = bounds.insetBy(dx: 8, dy: 1)
          NSBezierPath(
            roundedRect: rect, xRadius: HaruMetrics.cornerRadius, yRadius: HaruMetrics.cornerRadius
          ).fill()
        }
        HaruColors.borderSubtle.setFill()
        let separator = NSRect(
          x: PortfolioMetrics.horizontalInset, y: 0,
          width: max(0, bounds.width - PortfolioMetrics.horizontalInset * 2), height: 1)
        separator.fill()
      }

      override func drawSelection(in dirtyRect: NSRect) {
        HaruColors.surfaceSelected.setFill()
        let rect = bounds.insetBy(dx: 8, dy: 1)
        NSBezierPath(
          roundedRect: rect, xRadius: HaruMetrics.cornerRadius, yRadius: HaruMetrics.cornerRadius
        ).fill()
      }
    }

    private final class PortfolioHeaderView: NSView {
      private let projectLabel = NSTextField(labelWithString: String(localized: "Project"))
      private let progressLabel = NSTextField(labelWithString: String(localized: "Progress"))
      private let statusLabel = NSTextField(labelWithString: String(localized: "Status"))
      private let targetLabel = NSTextField(labelWithString: String(localized: "Target"))

      override var isFlipped: Bool { true }

      init() {
        super.init(frame: .zero)
        for label in [projectLabel, progressLabel, statusLabel, targetLabel] {
          label.font = HaruTypography.sectionCaption
          label.textColor = HaruColors.textSecondary
          label.lineBreakMode = .byTruncatingTail
          addSubview(label)
        }
      }

      required init?(coder: NSCoder) { fatalError("Programmatic PortfolioHeaderView") }

      override func layout() {
        super.layout()
        let content = bounds.insetBy(dx: PortfolioMetrics.horizontalInset, dy: 0)
        let textHeight = ceil(projectLabel.intrinsicContentSize.height)
        let y = round((bounds.height - textHeight) / 2)
        let columns = bounds.width >= PortfolioMetrics.horizontalCellContentWidth
        progressLabel.isHidden = !columns
        statusLabel.isHidden = !columns
        targetLabel.isHidden = !columns
        let frames = PortfolioMetrics.controlFrames(in: content, y: y, height: textHeight)
        projectLabel.frame = CGRect(x: content.minX, y: y, width: max(0, content.width), height: textHeight)
        progressLabel.frame = CGRect(x: frames.progress.minX, y: y, width: frames.progress.width, height: textHeight)
        statusLabel.frame = CGRect(x: frames.status.minX, y: y, width: frames.status.width, height: textHeight)
        targetLabel.frame = CGRect(x: frames.target.minX, y: y, width: frames.target.width, height: textHeight)
      }
    }

    // MARK: - Row cell

    private final class PortfolioNameControl: NSControl {
      var onClick: (() -> Void)?
      var tooltipContent: HaruTooltipContent? {
        didSet {
          if !inside { return }
          if let tooltipContent {
            _ = haruRequestTooltip(id: tooltipToken, content: tooltipContent, in: bounds)
          } else {
            haruExitTooltip(id: tooltipToken)
          }
        }
      }
      private let iconView = NSImageView()
      private let titleLabel = NSTextField(labelWithString: "")
      private let healthLabel = NSTextField(labelWithString: "")
      private let dependenciesLabel = NSTextField(labelWithString: "")
      private let chevronView = NSImageView()
      private let tooltipToken = UUID()
      private var tracking: NSTrackingArea?
      private var inside = false

      override var isFlipped: Bool { true }

      init() {
        super.init(frame: .zero)
        iconView.imageScaling = .scaleProportionallyDown
        titleLabel.font = .systemFont(ofSize: 13.5, weight: .semibold)
        titleLabel.textColor = HaruColors.textPrimary
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        healthLabel.font = HaruTypography.supporting
        healthLabel.lineBreakMode = .byTruncatingTail
        healthLabel.maximumNumberOfLines = 1
        dependenciesLabel.font = HaruTypography.supporting
        dependenciesLabel.textColor = HaruColors.textSecondary
        dependenciesLabel.lineBreakMode = .byTruncatingTail
        dependenciesLabel.maximumNumberOfLines = 1
        chevronView.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)?
          .withSymbolConfiguration(.init(pointSize: PortfolioMetrics.chevronWidth, weight: .semibold))
        chevronView.contentTintColor = HaruColors.textTertiary
        for label in [titleLabel, healthLabel, dependenciesLabel] {
          label.setAccessibilityElement(false)
          addSubview(label)
        }
        addSubview(iconView)
        addSubview(chevronView)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
      }

      required init?(coder: NSCoder) { fatalError("Programmatic PortfolioNameControl") }

      func configure(model: PortfolioRowModel) {
        iconView.image = NSImage(systemSymbolName: model.icon, accessibilityDescription: nil)?
          .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
        iconView.contentTintColor = ListAppearancePalette.color(for: model.colorKey)
        titleLabel.stringValue = model.name
        healthLabel.isHidden = model.health == nil
        healthLabel.stringValue = model.health ?? ""
        healthLabel.textColor = ProjectPlan.healthTint(for: model.health)
        dependenciesLabel.isHidden = model.dependencies == nil
        dependenciesLabel.stringValue = model.dependencies ?? ""
        var help = [String]()
        if let health = model.health { help.append(health) }
        if let dependencies = model.dependencies { help.append(dependencies) }
        setAccessibilityLabel(model.name)
        setAccessibilityHelp(help.joined(separator: ", "))
        needsLayout = true
      }

      override func layout() {
        super.layout()
        let iconSize = PortfolioMetrics.nameIconSize
        iconView.frame = CGRect(
          x: 0, y: round((bounds.height - iconSize) / 2), width: iconSize, height: iconSize)
        let chevronWidth = PortfolioMetrics.chevronWidth
        chevronView.frame = CGRect(
          x: bounds.width - chevronWidth,
          y: round((bounds.height - chevronWidth) / 2),
          width: chevronWidth,
          height: chevronWidth
        )
        let x = iconSize + PortfolioMetrics.nameIconSpacing
        let width = max(0, bounds.width - x - chevronWidth - 6)
        titleLabel.frame = CGRect(x: x, y: 0, width: width, height: PortfolioMetrics.titleHeight)
        var y = PortfolioMetrics.titleHeight
        if !healthLabel.isHidden {
          healthLabel.frame = CGRect(x: x, y: y + 2, width: width, height: PortfolioMetrics.sublineHeight - 2)
          y += PortfolioMetrics.sublineHeight
        }
        if !dependenciesLabel.isHidden {
          dependenciesLabel.frame = CGRect(x: x, y: y + 2, width: width, height: PortfolioMetrics.sublineHeight - 2)
        }
      }

      override func mouseDown(with event: NSEvent) {
        guard isEnabled, window?.interaction.permits(.activate, self) != false else { return }
        onClick?()
      }

      override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        onClick?()
        return true
      }

      override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
          rect: .zero,
          options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
          owner: self,
          userInfo: nil
        )
        tracking = area
        addTrackingArea(area)
      }

      override func mouseEntered(with event: NSEvent) {
        guard window?.interaction.permits(.hover, self) == true else { return }
        inside = true
        if let tooltipContent {
          _ = haruRequestTooltip(id: tooltipToken, content: tooltipContent, in: bounds)
        }
      }

      override func mouseExited(with event: NSEvent) {
        inside = false
        haruExitTooltip(id: tooltipToken)
      }

      override func viewWillMove(toWindow newWindow: NSWindow?) {
        if window != nil, window !== newWindow {
          inside = false
          haruInvalidateTooltip(id: tooltipToken)
        }
        super.viewWillMove(toWindow: newWindow)
      }
    }

    private final class PortfolioProgressGroup: NSView {
      let bar = ProjectProgressBar()
      private let countLabel = NSTextField(labelWithString: "")

      override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        countLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        countLabel.textColor = HaruColors.textSecondary
        countLabel.alignment = .right
        countLabel.lineBreakMode = .byTruncatingTail
        addSubview(bar)
        addSubview(countLabel)
      }

      required init?(coder: NSCoder) { fatalError("Programmatic PortfolioProgressGroup") }

      func configure(completed: Int, total: Int, progress: Double?) {
        bar.progress = progress ?? 0
        bar.setAccessibilityLabel(
          String(localized: "\(completed) of \(total) tasks complete"))
        bar.setAccessibilityValue(NSNumber(value: progress ?? 0))
        countLabel.stringValue = "\(completed)/\(total)"
        countLabel.setAccessibilityLabel(
          String(localized: "\(completed) of \(total) tasks complete"))
        needsLayout = true
      }

      override func layout() {
        super.layout()
        let countWidth = max(
          PortfolioMetrics.countMinWidth,
          ceil(countLabel.intrinsicContentSize.width) + 6
        )
        let spacing = PortfolioMetrics.progressCountSpacing
        let barWidth = max(20, bounds.width - countWidth - spacing)
        bar.frame = CGRect(x: 0, y: round((bounds.height - 6) / 2), width: barWidth, height: 6)
        let textHeight = ceil(countLabel.intrinsicContentSize.height)
        countLabel.frame = CGRect(
          x: barWidth + spacing,
          y: round((bounds.height - textHeight) / 2),
          width: countWidth,
          height: textHeight
        )
      }
    }

    private final class ProjectPortfolioCell: NSView {
      private weak var owner: ProjectPortfolio?
      private var model: PortfolioRowModel?
      private let nameControl = PortfolioNameControl()
      private let progressGroup = PortfolioProgressGroup()
      private lazy var statusSelect: HaruSelect<String> = HaruSelect<String>(
        label: String(localized: "Status"),
        selection: nil as String?,
        options: ProjectPlan.statuses.map { HaruSelectionOption(id: $0, title: $0) },
        placeholder: String(localized: "Status"),
        variant: .subtle,
        scale: .compact
      ) { [weak self] status in
        guard let self, let id = self.model?.id else { return }
        self.owner?.setProjectStatus(id, to: status)
      }
      private lazy var targetPicker: HaruDatePicker = HaruDatePicker(
        label: String(localized: "Target"),
        date: nil,
        placeholder: String(localized: "Set target"),
        variant: .subtle,
        scale: .compact,
        onClear: { [weak self] in
          guard let self, let id = self.model?.id else { return }
          self.owner?.setProjectTarget(id, to: nil)
        },
        onSelect: { [weak self] date in
          guard let self, let id = self.model?.id else { return }
          self.owner?.setProjectTarget(id, to: date)
        }
      )
      private let hoverRegion = HoverRegion()
      private lazy var secondaryClick = HaruSecondaryClickView { [weak self] point in
        self?.showContextMenu(at: point)
      }
      private var contextPanel: BoardPanel?
      private var hovered = false
      private var lastModelID: String?

      override var isFlipped: Bool { true }
      override var isOpaque: Bool { false }

      override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(false)
        addSubview(nameControl)
        addSubview(progressGroup)
        addSubview(statusSelect)
        addSubview(targetPicker)
        hoverRegion.changed = { [weak self] inside in self?.pointerChanged(inside) }
        hoverRegion.cancel = { [weak self] in self?.cancelHover() }
        addSubview(hoverRegion)
        addSubview(secondaryClick)
      }

      required init?(coder: NSCoder) { fatalError("Programmatic ProjectPortfolioCell") }

      func configure(owner: ProjectPortfolio, model: PortfolioRowModel) {
        let identityChanged = lastModelID != model.id
        if identityChanged {
          contextPanel?.close()
          contextPanel = nil
          if hovered {
            hovered = false
            setRowHover(false)
          }
        }
        self.owner = owner
        self.model = model
        lastModelID = model.id
        nameControl.configure(model: model)
        nameControl.tooltipContent = owner.preview(for: model.id)
        nameControl.onClick = { [weak owner] in owner?.openProject(model.id) }
        progressGroup.configure(completed: model.completed, total: model.total, progress: model.progress)
        statusSelect.selection = model.status
        targetPicker.date = model.target
        setAccessibilityLabel(accessibilitySummary(for: model))
        if identityChanged {
          hoverRegion.clearHover()
        }
        needsLayout = true
      }

      func resetForReload() {
        contextPanel?.close()
        contextPanel = nil
        hoverRegion.clearHover()
        cancelHover()
      }

      private func accessibilitySummary(for model: PortfolioRowModel) -> String {
        var parts = [model.name]
        if let health = model.health { parts.append(health) }
        parts.append("\(model.completed) of \(model.total)")
        if let status = model.status { parts.append(status) }
        if let target = model.target {
          parts.append(target.formatted(.dateTime.month(.abbreviated).day()))
        }
        return parts.joined(separator: ", ")
      }

      override func layout() {
        super.layout()
        guard let model else { return }
        let content = bounds.insetBy(dx: PortfolioMetrics.horizontalInset, dy: PortfolioMetrics.verticalPadding)
        let stacked = model.isStacked(cellWidth: bounds.width)
        if stacked {
          nameControl.frame = CGRect(
            x: content.minX, y: content.minY, width: content.width, height: model.nameHeight)
          let frames = PortfolioMetrics.controlFrames(
            in: content,
            y: nameControl.frame.maxY + PortfolioMetrics.stackedGap,
            height: PortfolioMetrics.controlHeight
          )
          progressGroup.frame = frames.progress
          statusSelect.frame = frames.status
          targetPicker.frame = frames.target
        } else {
          let frames = PortfolioMetrics.controlFrames(
            in: content,
            y: content.midY - PortfolioMetrics.controlHeight / 2,
            height: PortfolioMetrics.controlHeight
          )
          let controlsStart = frames.progress.minX
          let nameWidth = max(
            PortfolioMetrics.nameMinWidth,
            controlsStart - PortfolioMetrics.columnSpacing - content.minX)
          nameControl.frame = CGRect(
            x: content.minX,
            y: content.midY - model.nameHeight / 2,
            width: nameWidth,
            height: model.nameHeight
          )
          progressGroup.frame = frames.progress
          statusSelect.frame = frames.status
          targetPicker.frame = frames.target
        }
        hoverRegion.frame = bounds
        secondaryClick.frame = bounds
        owner?.recordMeasuredCellWidth(bounds.width, id: model.id)
      }

      private func pointerChanged(_ inside: Bool) {
        guard hovered != inside else { return }
        hovered = inside
        setRowHover(inside)
      }

      private func cancelHover() {
        hovered = false
        setRowHover(false)
      }

      private func setRowHover(_ inside: Bool) {
        var view: NSView? = superview
        while let current = view {
          if let row = current as? PortfolioRowDecoration {
            row.hovered = inside
            break
          }
          view = current.superview
        }
      }

      private func showContextMenu(at point: CGPoint) {
        guard let owner, let model else { return }
        owner.selectProject(model.id)
        guard owner.canShowProjectMenu, let actions = owner.menuActions(for: model.id), !actions.isEmpty else {
          return
        }
        contextPanel?.close()
        let panel = BoardPanel(actions: actions, width: 220)
        contextPanel = panel
        panel.closed = { [weak self] in self?.contextPanel = nil }
        panel.show(from: self, rect: CGRect(x: point.x, y: point.y, width: 1, height: 1))
      }

      override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
          contextPanel?.close()
          contextPanel = nil
          hoverRegion.clearHover()
        }
        super.viewWillMove(toWindow: newWindow)
      }
    }
  #endif

  final class ProjectPortfolio: ProjectPortfolioBase {
    private static let roadmapKey = "HaruProjectsRoadmap"

    private let w: TaskList
    private var subscription: AnyCancellable?

    static func isProject(_ record: CollectionRecord) -> Bool {
      guard let plan = record.planning else { return false }
      return plan.status != nil || plan.health != nil || plan.start != nil || plan.target != nil
        || !plan.milestones.isEmpty || !plan.requires.isEmpty
    }

    #if os(macOS)
      private var roadmap: Bool {
        get { UserDefaults.standard.bool(forKey: Self.roadmapKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.roadmapKey) }
      }
      private var activeOnly = false

      private let toolbarStack = NSStackView()
      private let bodyContainer = NSView()
      private let headerView = PortfolioHeaderView()
      private let outlineScroll = NSScrollView()
      private let outline = PortfolioOutlineView()
      private let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("project"))
      private let emptyView = NSStackView()
      private let emptyTitle = NSTextField(labelWithString: "")
      private lazy var modeTabs = HaruSegmentedTabs<Bool>(
        items: [
          .init(false, title: String(localized: "Overview")),
          .init(true, title: String(localized: "Roadmap")),
        ],
        selection: roadmap
      ) { [weak self] selected in
        self?.setRoadmap(selected)
      }
      private lazy var activeOnlyButton: HaruButton = {
        let button = HaruButton(
          String(localized: "Active only"),
          variant: .toggle(isOn: activeOnly),
          scale: .compact
        ) { [weak self] in
          guard let self else { return }
          self.setActiveOnly(!self.activeOnly)
        }
        button.setAccessibilityLabel(String(localized: "Active only"))
        return button
      }()
      private lazy var addProjectSelect: HaruSelect<String> = {
        let select = HaruSelect<String>(
          label: String(localized: "Add project"),
          selection: nil as String?,
          options: [],
          placeholder: String(localized: "Add a list…"),
          variant: .subtle,
          scale: .compact,
          searchable: true
        ) { [weak self] id in
          self?.addProject(from: id)
        }
        select.isHidden = true
        return select
      }()
      private var roadmapGrid: ScheduleGrid?
      private var scrollTopHeader: NSLayoutConstraint?
      private var scrollTopBody: NSLayoutConstraint?

      private var snapshot: PortfolioSnapshot?
      private var lastCatalog: UUID?
      private var lastLibrary: UUID?
      private var lastActiveOnly: Bool?
      private var refreshScheduled = false

      private var roots: [PortfolioNode] = []
      private var nodeByID: [String: PortfolioNode] = [:]
      private var collapsedIDs = Set<String>()
      private var selectedProjectID: String?
      private var isRestoringExpansion = false
      private var candidateOptions: [PortfolioCandidate] = []

      private var measuredCellWidths: [String: CGFloat] = [:]
      private var lastTableWidth: CGFloat = -1
      private var heightRefreshScheduled = false

      override var isFlipped: Bool { true }

      init(w: TaskList) {
        self.w = w
        super.init(frame: .zero)
        setupMac()
        refresh()
        subscription = w.objectWillChange.sink { [weak self] _ in
          self?.scheduleRefresh()
        }
      }

      required init?(coder: NSCoder) { fatalError("Programmatic ProjectPortfolio") }

      private func setupMac() {
        toolbarStack.orientation = .horizontal
        toolbarStack.alignment = .centerY
        toolbarStack.spacing = 8
        toolbarStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(toolbarStack)

        modeTabs.selection = roadmap
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        toolbarStack.addArrangedSubview(modeTabs)
        toolbarStack.addArrangedSubview(spacer)
        toolbarStack.addArrangedSubview(activeOnlyButton)
        toolbarStack.addArrangedSubview(addProjectSelect)

        bodyContainer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bodyContainer)

        emptyTitle.font = .systemFont(ofSize: 15, weight: .semibold)
        emptyTitle.textColor = HaruColors.textPrimary
        let emptyIcon = NSImageView()
        emptyIcon.image = NSImage(systemSymbolName: "square.stack.3d.up", accessibilityDescription: nil)?
          .withSymbolConfiguration(.init(pointSize: 28, weight: .regular))
        emptyIcon.contentTintColor = HaruColors.textTertiary
        let emptyDescription = NSTextField(wrappingLabelWithString: String(localized: "Projects appear here when a list has a status, health, dates, milestones or dependencies."))
        emptyDescription.font = HaruTypography.body
        emptyDescription.textColor = HaruColors.textSecondary
        emptyDescription.alignment = .center
        emptyView.orientation = .vertical
        emptyView.alignment = .centerX
        emptyView.spacing = 6
        emptyView.translatesAutoresizingMaskIntoConstraints = false
        emptyView.addArrangedSubview(emptyIcon)
        emptyView.addArrangedSubview(emptyTitle)
        emptyView.addArrangedSubview(emptyDescription)
        emptyView.isHidden = true
        bodyContainer.addSubview(emptyView)

        headerView.translatesAutoresizingMaskIntoConstraints = false
        bodyContainer.addSubview(headerView)

        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.backgroundColor = .clear
        outline.intercellSpacing = .zero
        outline.rowHeight = 54
        outline.style = .plain
        outline.allowsMultipleSelection = false
        outline.allowsEmptySelection = true
        outline.indentationPerLevel = 16
        outline.indentationMarkerFollowsCell = true
        outline.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        outline.autoresizingMask = [.width]
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.doubleAction = #selector(outlineDoubleClicked)
        outline.onOpenSelected = { [weak self] node in self?.openProject(node.id) }
        outline.setAccessibilityLabel(String(localized: "Projects"))

        outlineScroll.translatesAutoresizingMaskIntoConstraints = false
        outlineScroll.drawsBackground = false
        outlineScroll.hasVerticalScroller = true
        outlineScroll.autohidesScrollers = true
        outlineScroll.scrollerStyle = .overlay
        outlineScroll.documentView = outline
        bodyContainer.addSubview(outlineScroll)

        let scrollTopHeader = outlineScroll.topAnchor.constraint(equalTo: headerView.bottomAnchor)
        let scrollTopBody = outlineScroll.topAnchor.constraint(equalTo: bodyContainer.topAnchor)
        scrollTopHeader.isActive = false
        scrollTopBody.isActive = false
        self.scrollTopHeader = scrollTopHeader
        self.scrollTopBody = scrollTopBody

        NSLayoutConstraint.activate([
          toolbarStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
          toolbarStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
          toolbarStack.topAnchor.constraint(equalTo: topAnchor, constant: 10),

          bodyContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
          bodyContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
          bodyContainer.topAnchor.constraint(equalTo: toolbarStack.bottomAnchor, constant: 10),
          bodyContainer.bottomAnchor.constraint(equalTo: bottomAnchor),

          headerView.leadingAnchor.constraint(equalTo: bodyContainer.leadingAnchor),
          headerView.trailingAnchor.constraint(equalTo: bodyContainer.trailingAnchor),
          headerView.topAnchor.constraint(equalTo: bodyContainer.topAnchor),
          headerView.heightAnchor.constraint(equalToConstant: PortfolioMetrics.headerHeight),

          outlineScroll.leadingAnchor.constraint(equalTo: bodyContainer.leadingAnchor),
          outlineScroll.trailingAnchor.constraint(equalTo: bodyContainer.trailingAnchor),
          outlineScroll.bottomAnchor.constraint(equalTo: bodyContainer.bottomAnchor),

          emptyView.centerXAnchor.constraint(equalTo: bodyContainer.centerXAnchor),
          emptyView.centerYAnchor.constraint(equalTo: bodyContainer.centerYAnchor),
          emptyView.widthAnchor.constraint(lessThanOrEqualToConstant: 360),
        ])
      }

      deinit {
        // Cancellables cancel on deallocation; pending refresh hops hold weak self.
      }

      private func scheduleRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.async { [weak self] in
          self?.refreshScheduled = false
          self?.refresh()
        }
      }

      private func refresh() {
        let catalog = w.catalogRevision
        let library = w.libraryRevision
        guard snapshot == nil || catalog != lastCatalog || library != lastLibrary
          || activeOnly != lastActiveOnly
        else { return }
        lastCatalog = catalog
        lastLibrary = library
        lastActiveOnly = activeOnly
        let next = buildSnapshot()
        apply(next)
      }

      private func buildSnapshot() -> PortfolioSnapshot {
        let ordered = w.catalog.groups(.project)
        let allProjects = ordered.filter(Self.isProject)
        let activeProjects = activeOnly
          ? allProjects.filter { $0.planning?.status == "Active" }
          : allProjects
        let activeByID = Dictionary(uniqueKeysWithValues: activeProjects.map { ($0.id, $0) })
        var childrenIDs = [String: [String]]()
        var rootIDs = [String]()
        for project in activeProjects {
          if let parent = nearestActiveAncestor(of: project, active: activeByID) {
            childrenIDs[parent, default: []].append(project.id)
          } else {
            rootIDs.append(project.id)
          }
        }
        let orderIndex = Dictionary(
          uniqueKeysWithValues: ordered.enumerated().map { ($0.element.id, $0.offset) })
        func orderedSiblings(_ ids: [String]) -> [String] {
          ids.sorted { a, b in
            let ta = activeByID[a]?.planning?.target ?? .distantFuture
            let tb = activeByID[b]?.planning?.target ?? .distantFuture
            if ta != tb { return ta < tb }
            let oa = orderIndex[a] ?? Int.max
            let ob = orderIndex[b] ?? Int.max
            if oa != ob { return oa < ob }
            return a < b
          }
        }
        rootIDs = orderedSiblings(rootIDs)
        for (parent, ids) in childrenIDs {
          childrenIDs[parent] = orderedSiblings(ids)
        }
        var depths = [String: Int]()
        func assignDepth(_ id: String, _ depth: Int) {
          depths[id] = depth
          for child in childrenIDs[id] ?? [] {
            assignDepth(child, depth + 1)
          }
        }
        for root in rootIDs { assignDepth(root, 0) }

        var models = [String: PortfolioRowModel]()
        for project in activeProjects {
          let plan = project.planning ?? ProjectPlan()
          let summary = w.listSummary(for: project.id, includeDescendants: true)
          let dependencies = plan.requires.isEmpty
            ? nil
            : String(localized: "Depends on ")
              + plan.requires.map { w.catalog.label($0) }.joined(separator: ", ")
          models[project.id] = PortfolioRowModel(
            id: project.id,
            name: project.name,
            icon: project.listIconName,
            colorKey: project.color,
            health: plan.health.flatMap { $0.isEmpty ? nil : $0 },
            dependencies: dependencies,
            progress: summary.progress,
            completed: summary.completedCount,
            total: summary.totalCount,
            status: plan.status,
            target: plan.target,
            depth: depths[project.id] ?? 0
          )
        }
        let candidates = ordered.filter { !Self.isProject($0) }.map {
          PortfolioCandidate(id: $0.id, name: $0.name)
        }
        return PortfolioSnapshot(
          projects: models,
          roots: rootIDs,
          children: childrenIDs,
          candidates: candidates,
          catalog: w.catalogRevision,
          library: w.libraryRevision
        )
      }

      private func nearestActiveAncestor(
        of project: CollectionRecord, active: [String: CollectionRecord]
      ) -> String? {
        var parentID = project.parentID
        var seen = Set<String>()
        while let id = parentID, seen.insert(id).inserted {
          if active[id] != nil { return id }
          parentID = w.catalog.activeGroup(id)?.parentID
        }
        return nil
      }

      private func apply(_ next: PortfolioSnapshot) {
        let previous = snapshot
        snapshot = next
        updateToolbar(next)
        let structural: Bool
        if let previous {
          structural = previous.roots != next.roots
            || previous.children != next.children
            || Set(previous.projects.keys) != Set(next.projects.keys)
        } else {
          structural = true
        }
        if structural {
          updateStructure(next)
        } else if let previous {
          updateChangedModels(from: previous, to: next)
        }
        updateBodyVisibility()
      }

      private func updateToolbar(_ next: PortfolioSnapshot) {
        if candidateOptions != next.candidates {
          candidateOptions = next.candidates
          addProjectSelect.options = next.candidates.map {
            HaruSelectionOption(id: $0.id, title: $0.name)
          }
          addProjectSelect.selection = nil
          addProjectSelect.isHidden = next.candidates.isEmpty
        }
        emptyTitle.stringValue = activeOnly
          ? String(localized: "No active projects")
          : String(localized: "No projects yet")
      }

      private func updateStructure(_ next: PortfolioSnapshot) {
        let selected = selectedProjectID
        let scrollOrigin = outlineScroll.contentView.bounds.origin
        closeVisiblePanels()
        var updated = [String: PortfolioNode]()
        for (id, model) in next.projects {
          if let existing = nodeByID[id] {
            existing.model = model
            existing.children.removeAll()
            existing.parent = nil
            updated[id] = existing
          } else {
            updated[id] = PortfolioNode(model: model)
          }
        }
        for (parentID, childIDs) in next.children {
          guard let parent = updated[parentID] else { continue }
          parent.children = childIDs.compactMap { updated[$0] }
          for child in parent.children { child.parent = parent }
        }
        nodeByID = updated
        roots = next.roots.compactMap { updated[$0] }
        collapsedIDs.formIntersection(Set(next.projects.keys))
        measuredCellWidths.removeAll(keepingCapacity: true)
        outline.reloadData()
        restoreExpansion()
        restoreSelection(selected)
        restoreScroll(scrollOrigin)
      }

      private func closeVisiblePanels() {
        outline.enumerateAvailableRowViews { rowView, _ in
          for case let cell as ProjectPortfolioCell in rowView.subviews {
            cell.resetForReload()
          }
        }
      }

      private func updateChangedModels(
        from previous: PortfolioSnapshot, to next: PortfolioSnapshot
      ) {
        for (id, model) in next.projects {
          guard let old = previous.projects[id], old != model, let node = nodeByID[id] else {
            continue
          }
          node.model = model
          let row = outline.row(forItem: node)
          guard row >= 0 else { continue }
          if old.nameHeight != model.nameHeight {
            outline.noteHeightOfRows(withIndexesChanged: IndexSet(integer: row))
          }
          if let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false)
            as? ProjectPortfolioCell
          {
            cell.configure(owner: self, model: model)
          }
        }
      }

      private func expandVisible(_ nodes: [PortfolioNode]) {
        for node in nodes where !node.children.isEmpty && !collapsedIDs.contains(node.id) {
          outline.expandItem(node)
          expandVisible(node.children)
        }
      }

      private func restoreExpansion() {
        isRestoringExpansion = true
        expandVisible(roots)
        isRestoringExpansion = false
      }

      private func restoreSelection(_ id: String?) {
        outline.deselectAll(nil)
        guard let id, let node = nodeByID[id] else {
          selectedProjectID = nil
          return
        }
        let row = outline.row(forItem: node)
        guard row >= 0 else {
          selectedProjectID = nil
          return
        }
        outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        selectedProjectID = id
      }

      private func restoreScroll(_ origin: CGPoint) {
        outline.layoutSubtreeIfNeeded()
        let bounds = outlineScroll.contentView.bounds
        let proposed = NSRect(origin: origin, size: bounds.size)
        let clamped = outlineScroll.contentView.constrainBoundsRect(proposed).origin
        outlineScroll.contentView.scroll(to: clamped)
        outlineScroll.reflectScrolledClipView(outlineScroll.contentView)
      }

      private func updateBodyVisibility() {
        let isEmpty = snapshot?.isEmpty ?? true
        emptyView.isHidden = !isEmpty
        let showsRoadmap = !isEmpty && roadmap
        let showsOutline = !isEmpty && !roadmap
        headerView.isHidden = !showsOutline
        outlineScroll.isHidden = !showsOutline
        scrollTopHeader?.isActive = showsOutline
        scrollTopBody?.isActive = !showsOutline
        if showsRoadmap {
          ensureRoadmapGrid()
          roadmapGrid?.isHidden = false
          roadmapGrid?.needsLayout = true
          if let grid = roadmapGrid, let snapshot {
            grid.updateMarks(currentMarks(for: snapshot))
          }
        } else {
          roadmapGrid?.isHidden = true
        }
        headerView.needsLayout = true
      }

      private func ensureRoadmapGrid() {
        guard roadmapGrid == nil else { return }
        let grid = ScheduleGrid(
          w: w,
          marks: snapshot.map { currentMarks(for: $0) } ?? [],
          unscheduled: 0,
          open: { _ in },
          openProject: { [weak self] in self?.openProject($0.id) },
          initialZoom: .quarter
        )
        grid.translatesAutoresizingMaskIntoConstraints = false
        bodyContainer.addSubview(grid)
        NSLayoutConstraint.activate([
          grid.leadingAnchor.constraint(equalTo: bodyContainer.leadingAnchor),
          grid.trailingAnchor.constraint(equalTo: bodyContainer.trailingAnchor),
          grid.topAnchor.constraint(equalTo: bodyContainer.topAnchor),
          grid.bottomAnchor.constraint(equalTo: bodyContainer.bottomAnchor),
        ])
        roadmapGrid = grid
      }

      private func scheduleMarks(for projects: [CollectionRecord]) -> [ScheduleMark] {
        projects.flatMap { project -> [ScheduleMark] in
          guard let plan = project.planning else { return [] }
          var marks = plan.milestones.compactMap { milestone -> ScheduleMark? in
            guard let day = milestone.target else { return nil }
            return ScheduleMark(
              id: project.id + milestone.id,
              title: milestone.name,
              start: day,
              last: day,
              kind: .milestone,
              project: project,
              group: project.id,
              heading: project.name
            )
          }
          if let first = plan.start ?? plan.target {
            marks.append(ScheduleMark(
              id: project.id,
              title: project.name,
              start: first,
              last: plan.target ?? first,
              kind: .project,
              project: project,
              group: project.id,
              heading: project.name,
              tint: project.listTintColor
            ))
          }
          return marks
        }
      }

      private func currentMarks(for snapshot: PortfolioSnapshot) -> [ScheduleMark] {
        let projects = w.catalog.groups(.project).filter {
          snapshot.projects[$0.id] != nil
        }
        return scheduleMarks(for: projects)
      }

      fileprivate func recordMeasuredCellWidth(_ width: CGFloat, id: String) {
        guard width > 0, abs((measuredCellWidths[id] ?? -1) - width) > 0.5 else { return }
        measuredCellWidths[id] = width
        scheduleHeightRefresh()
      }

      private func scheduleHeightRefresh() {
        guard !heightRefreshScheduled else { return }
        heightRefreshScheduled = true
        DispatchQueue.main.async { [weak self] in
          guard let self else { return }
          self.heightRefreshScheduled = false
          let count = self.outline.numberOfRows
          guard count > 0 else { return }
          self.outline.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<count))
          self.outline.layoutSubtreeIfNeeded()
        }
      }

      override func layout() {
        super.layout()
        let width = outlineScroll.contentSize.width
        if width > 0, abs(width - lastTableWidth) > 0.5 {
          lastTableWidth = width
          column.width = width
          measuredCellWidths.removeAll(keepingCapacity: true)
          scheduleHeightRefresh()
        }
        headerView.needsLayout = true
      }

      private func setRoadmap(_ value: Bool) {
        guard roadmap != value else { return }
        roadmap = value
        modeTabs.selection = value
        updateBodyVisibility()
      }

      private func setActiveOnly(_ value: Bool) {
        guard activeOnly != value else { return }
        activeOnly = value
        activeOnlyButton.variant = .toggle(isOn: value)
        activeOnlyButton.setAccessibilityValue(value ? 1 : 0)
        refresh()
        updateBodyVisibility()
      }

      private func addProject(from id: String) {
        addProjectSelect.selection = nil
        guard w.catalog.activeGroup(id) != nil else { return }
        if activeOnly {
          activeOnly = false
          activeOnlyButton.variant = .toggle(isOn: false)
          activeOnlyButton.setAccessibilityValue(0)
        }
        updateProject(id) {
          if $0.status == nil { $0.status = "Planned" }
        }
      }

      fileprivate func openProject(_ id: String) {
        guard let record = w.catalog.activeGroup(id) else { return }
        w.browse(group: record.id)
      }

      fileprivate func setProjectStatus(_ id: String, to status: String) {
        updateProject(id) { $0.status = status }
      }

      fileprivate func setProjectTarget(_ id: String, to date: Date?) {
        updateProject(id) { $0.target = date }
      }

      private func updateProject(_ id: String, _ mutate: (inout ProjectPlan) -> Void) {
        guard var record = w.catalog.activeGroup(id) else { return }
        var plan = record.planning ?? ProjectPlan()
        mutate(&plan)
        record.planning = plan
        _ = w.saveGroup(record)
        refresh()
      }

      fileprivate func preview(for id: String) -> HaruTooltipContent? {
        guard let record = w.catalog.activeGroup(id) else { return nil }
        return w.listPreview(record)
      }

      fileprivate var canShowProjectMenu: Bool {
        w.canOpenBeside
      }

      fileprivate func menuActions(for id: String) -> [BoardAction]? {
        guard w.canOpenBeside else { return nil }
        return [
          BoardAction(String(localized: "Project properties"), "sidebar.right") { [weak self] in
            self?.w.inspectProject(id)
          },
          BoardAction(String(localized: "Open beside"), "rectangle.split.2x1") { [weak self] in
            self?.w.openBeside(.collection(.all, group: id))
          },
        ]
      }

      fileprivate func selectProject(_ id: String) {
        guard let node = nodeByID[id] else { return }
        let row = outline.row(forItem: node)
        guard row >= 0 else { return }
        if outline.selectedRow != row {
          outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        selectedProjectID = id
      }

      @objc private func outlineDoubleClicked() {
        let row = outline.clickedRow
        guard row >= 0, let node = outline.item(atRow: row) as? PortfolioNode else { return }
        openProject(node.id)
      }
    #else
      private var activeOnly = false
      private let stack = UIStackView()
      private let emptyLabel = UILabel()
      private var rows = [String: UIButton]()
      private var order: [String] = []
      private var lastCatalog: UUID?
      private var lastLibrary: UUID?
      private var refreshScheduled = false

      init(w: TaskList) {
        self.w = w
        super.init(nibName: nil, bundle: nil)
      }

      required init?(coder: NSCoder) { fatalError("Programmatic ProjectPortfolio") }

      override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = HaruColors.surfaceBase
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
          scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
          scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
          scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
          scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
          stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
          stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
          stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 12),
          stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
          stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32),
        ])
        emptyLabel.font = HaruTypography.body
        emptyLabel.textColor = HaruColors.textSecondary
        emptyLabel.textAlignment = .center
        emptyLabel.isHidden = true
        stack.addArrangedSubview(emptyLabel)
        subscription = w.objectWillChange.sink { [weak self] _ in
          self?.scheduleIOSRefresh()
        }
        refreshIOS(force: true)
      }

      private func open(_ id: String) {
        w.browse(group: id)
      }

      private func scheduleIOSRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.async { [weak self] in
          self?.refreshScheduled = false
          self?.refreshIOS()
        }
      }

      private func refreshIOS(force: Bool = false) {
        let catalog = w.catalogRevision
        let library = w.libraryRevision
        guard force || catalog != lastCatalog || library != lastLibrary else { return }
        lastCatalog = catalog
        lastLibrary = library
        let projects = w.catalog.groups(.project).filter(Self.isProject)
          .filter { !activeOnly || $0.planning?.status == "Active" }
          .sorted { ($0.planning?.target ?? .distantFuture) < ($1.planning?.target ?? .distantFuture) }

        if projects.isEmpty {
          for view in rows.values { view.isHidden = true }
          emptyLabel.text = activeOnly
            ? String(localized: "No active projects")
            : String(localized: "No projects yet")
          emptyLabel.isHidden = false
          return
        }
        emptyLabel.isHidden = true

        let ids = projects.map(\.id)
        let stale = rows.keys.filter { !ids.contains($0) }
        for id in stale {
          if let view = rows.removeValue(forKey: id) { view.removeFromSuperview() }
        }
        for project in projects {
          let summary = w.listSummary(for: project.id, includeDescendants: true)
          var config = UIButton.Configuration.plain()
          config.title = project.name
          config.subtitle = "\(summary.completedCount)/\(summary.totalCount)"
          config.image = UIImage(systemName: project.listIconName)
          config.imagePadding = 8
          config.baseForegroundColor = project.listTintColor
          if let existing = rows[project.id] {
            existing.configuration = config
            existing.isHidden = false
          } else {
            let id = project.id
            let btn = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
              self?.open(id)
            })
            btn.contentHorizontalAlignment = .leading
            rows[id] = btn
          }
        }
        if order != ids {
          for view in rows.values { view.removeFromSuperview() }
          for id in ids {
            if let row = rows[id] { stack.addArrangedSubview(row) }
          }
          order = ids
        }
      }
    #endif
  }

  #if os(macOS)
    extension ProjectPortfolio: NSOutlineViewDataSource, NSOutlineViewDelegate {
      func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if let node = item as? PortfolioNode { return node.children.count }
        return roots.count
      }

      func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if let node = item as? PortfolioNode { return node.children[index] }
        return roots[index]
      }

      func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? PortfolioNode)?.children.isEmpty == false
      }

      func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        guard let node = item as? PortfolioNode else { return 54 }
        let tableWidth = outlineView.bounds.width > 1 ? outlineView.bounds.width : 750
        let width = measuredCellWidths[node.id]
          ?? max(200, tableWidth - CGFloat(node.model.depth) * outlineView.indentationPerLevel - 26)
        return node.model.rowHeight(cellWidth: width)
      }

      func outlineView(
        _ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any
      ) -> NSView? {
        guard let node = item as? PortfolioNode else { return nil }
        let key = NSUserInterfaceItemIdentifier("portfolio-row")
        let cell =
          (outlineView.makeView(withIdentifier: key, owner: self) as? ProjectPortfolioCell)
          ?? ProjectPortfolioCell()
        cell.identifier = key
        cell.configure(owner: self, model: node.model)
        return cell
      }

      func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        PortfolioRowDecoration()
      }

      func outlineViewSelectionDidChange(_ notification: Notification) {
        let row = outline.selectedRow
        if row >= 0, let node = outline.item(atRow: row) as? PortfolioNode {
          selectedProjectID = node.id
        } else if !isRestoringExpansion {
          selectedProjectID = nil
        }
      }

      func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        true
      }

      func outlineViewItemDidExpand(_ notification: Notification) {
        guard !isRestoringExpansion, let node = notification.userInfo?["NSObject"] as? PortfolioNode else {
          return
        }
        collapsedIDs.remove(node.id)
        isRestoringExpansion = true
        expandVisible(node.children)
        isRestoringExpansion = false
      }

      func outlineViewItemDidCollapse(_ notification: Notification) {
        guard !isRestoringExpansion, let node = notification.userInfo?["NSObject"] as? PortfolioNode else {
          return
        }
        collapsedIDs.insert(node.id)
      }
    }
  #endif
#endif

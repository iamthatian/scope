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

  final class ProjectPortfolio: ProjectPortfolioBase {
    private static let roadmapKey = "HaruProjectsRoadmap"

    private let w: TaskList
    private var roadmap: Bool {
      get { UserDefaults.standard.bool(forKey: Self.roadmapKey) }
      set { UserDefaults.standard.set(newValue, forKey: Self.roadmapKey) }
    }
    private var activeOnly = false
    private var subscription: AnyCancellable?

    static func isProject(_ record: CollectionRecord) -> Bool {
      guard let plan = record.planning else { return false }
      return plan.status != nil || plan.health != nil || plan.start != nil || plan.target != nil
        || !plan.milestones.isEmpty || !plan.requires.isEmpty
    }

    private func open(_ project: CollectionRecord) {
      w.browse(group: project.id)
    }

    private func update(_ project: CollectionRecord, _ mutate: (inout ProjectPlan) -> Void) {
      guard var record = w.catalog.activeGroup(project.id) else { return }
      var plan = record.planning ?? ProjectPlan()
      mutate(&plan)
      record.planning = plan
      _ = w.saveGroup(record)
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

    #if os(macOS)
      private let toolbarStack = NSStackView()
      private let modeControl = NSSegmentedControl(
        labels: [String(localized: "Overview"), String(localized: "Roadmap")],
        trackingMode: .selectOne,
        target: nil,
        action: nil
      )
      private let activeOnlyButton = NSButton()
      private let addProjectPopup = NSPopUpButton(frame: .zero, pullsDown: true)
      private let bodyContainer = NSView()
      private var candidateLists: [CollectionRecord] = []

      override var isFlipped: Bool { true }

      init(w: TaskList) {
        self.w = w
        super.init(frame: .zero)
        setupMac()
        subscription = w.objectWillChange
          .receive(on: DispatchQueue.main)
          .sink { [weak self] _ in self?.refreshMac() }
        refreshMac()
      }

      required init?(coder: NSCoder) { fatalError("Programmatic ProjectPortfolio") }

      private func setupMac() {
        toolbarStack.orientation = .horizontal
        toolbarStack.alignment = .centerY
        toolbarStack.spacing = 8
        toolbarStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(toolbarStack)

        modeControl.selectedSegment = roadmap ? 1 : 0
        modeControl.target = self
        modeControl.action = #selector(modeChanged)

        activeOnlyButton.title = String(localized: "Active only")
        activeOnlyButton.setButtonType(.pushOnPushOff)
        activeOnlyButton.bezelStyle = .rounded
        activeOnlyButton.controlSize = .small
        activeOnlyButton.target = self
        activeOnlyButton.action = #selector(activeOnlyToggled)

        addProjectPopup.controlSize = .small
        addProjectPopup.target = self
        addProjectPopup.action = #selector(addProjectSelected)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        toolbarStack.addArrangedSubview(modeControl)
        toolbarStack.addArrangedSubview(spacer)
        toolbarStack.addArrangedSubview(activeOnlyButton)
        toolbarStack.addArrangedSubview(addProjectPopup)

        bodyContainer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bodyContainer)

        NSLayoutConstraint.activate([
          toolbarStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
          toolbarStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
          toolbarStack.topAnchor.constraint(equalTo: topAnchor, constant: 10),

          bodyContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
          bodyContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
          bodyContainer.topAnchor.constraint(equalTo: toolbarStack.bottomAnchor, constant: 10),
          bodyContainer.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
      }

      @objc private func modeChanged() {
        roadmap = modeControl.selectedSegment == 1
        refreshMac()
      }

      @objc private func activeOnlyToggled() {
        activeOnly = activeOnlyButton.state == .on
        refreshMac()
      }

      @objc private func addProjectSelected() {
        let idx = addProjectPopup.indexOfSelectedItem - 1
        guard candidateLists.indices.contains(idx) else { return }
        let list = candidateLists[idx]
        update(list) { $0.status = "Planned" }
        activeOnly = false
        refreshMac()
      }

      private func refreshMac() {
        let lists = w.catalog.groups(.project)
        let projects = lists.filter(Self.isProject)
        candidateLists = lists.filter { !Self.isProject($0) }
        let filtered = projects
          .filter { !activeOnly || $0.planning?.status == "Active" }
          .sorted { ($0.planning?.target ?? .distantFuture) < ($1.planning?.target ?? .distantFuture) }

        modeControl.selectedSegment = roadmap ? 1 : 0
        activeOnlyButton.state = activeOnly ? .on : .off

        addProjectPopup.removeAllItems()
        addProjectPopup.addItem(withTitle: String(localized: "Add a list…"))
        for candidate in candidateLists {
          addProjectPopup.addItem(withTitle: candidate.name)
        }
        addProjectPopup.isHidden = candidateLists.isEmpty

        bodyContainer.subviews.forEach { $0.removeFromSuperview() }

        if filtered.isEmpty {
          let empty = NSStackView()
          empty.orientation = .vertical
          empty.alignment = .centerX
          empty.spacing = 6
          empty.translatesAutoresizingMaskIntoConstraints = false
          let icon = NSImageView()
          icon.image = NSImage(systemSymbolName: "square.stack.3d.up", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 28, weight: .regular))
          icon.contentTintColor = HaruColors.textTertiary
          let title = NSTextField(labelWithString: activeOnly ? String(localized: "No active projects") : String(localized: "No projects yet"))
          title.font = .systemFont(ofSize: 15, weight: .semibold)
          title.textColor = HaruColors.textPrimary
          let desc = NSTextField(wrappingLabelWithString: String(localized: "Projects appear here when a list has a status, health, dates, milestones or dependencies."))
          desc.font = HaruTypography.body
          desc.textColor = HaruColors.textSecondary
          desc.alignment = .center
          empty.addArrangedSubview(icon)
          empty.addArrangedSubview(title)
          empty.addArrangedSubview(desc)
          bodyContainer.addSubview(empty)
          NSLayoutConstraint.activate([
            empty.centerXAnchor.constraint(equalTo: bodyContainer.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: bodyContainer.centerYAnchor),
            empty.widthAnchor.constraint(lessThanOrEqualToConstant: 360),
          ])
        } else if roadmap {
          let grid = ScheduleGrid(
            w: w,
            marks: scheduleMarks(for: filtered),
            unscheduled: 0,
            open: { _ in },
            openProject: { [weak self] in self?.open($0) },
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
        } else {
          let scroll = NSScrollView()
          scroll.drawsBackground = false
          scroll.hasVerticalScroller = true
          scroll.autohidesScrollers = true
          scroll.translatesAutoresizingMaskIntoConstraints = false
          let doc = BoardFlipped()
          doc.translatesAutoresizingMaskIntoConstraints = false
          let stack = NSStackView()
          stack.orientation = .vertical
          stack.alignment = .leading
          stack.spacing = 0
          stack.translatesAutoresizingMaskIntoConstraints = false
          doc.addSubview(stack)
          NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: doc.topAnchor),
            stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -16),
          ])
          scroll.documentView = doc
          bodyContainer.addSubview(scroll)
          NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: bodyContainer.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: bodyContainer.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: bodyContainer.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bodyContainer.bottomAnchor),
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
          ])

          for project in filtered {
            let sep = NSBox()
            sep.boxType = .separator
            stack.addArrangedSubview(sep)
            sep.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

            let row = makeProjectRow(project)
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
          }
        }
      }

      private func makeProjectRow(_ project: CollectionRecord) -> NSView {
        let plan = project.planning ?? ProjectPlan()
        let summary = w.listSummary(for: project.id, includeDescendants: true)

        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 14
        row.edgeInsets = NSEdgeInsets(top: 10, left: 4, bottom: 10, right: 4)

        let nameBtn = BoardButton(project.name, symbol: project.listIconName) { [weak self] in
          self?.open(project)
        }
        nameBtn.font = .systemFont(ofSize: 13.5, weight: .semibold)
        nameBtn.contentTintColor = project.listTintColor
        nameBtn.haruTip = w.listPreview(project)
        nameBtn.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let metaStack = NSStackView()
        metaStack.orientation = .vertical
        metaStack.alignment = .leading
        metaStack.spacing = 2
        metaStack.addArrangedSubview(nameBtn)

        if let health = plan.health {
          let healthLbl = NSTextField(labelWithString: health)
          healthLbl.font = HaruTypography.supporting
          healthLbl.textColor = plan.healthColor
          metaStack.addArrangedSubview(healthLbl)
        }
        if !plan.requires.isEmpty {
          let depText = String(localized: "Depends on ") + plan.requires.map { w.catalog.label($0) }.joined(separator: ", ")
          let depLbl = NSTextField(labelWithString: depText)
          depLbl.font = HaruTypography.supporting
          depLbl.textColor = HaruColors.textSecondary
          depLbl.lineBreakMode = .byTruncatingTail
          metaStack.addArrangedSubview(depLbl)
        }

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let progress = NSProgressIndicator()
        progress.style = .bar
        progress.isIndeterminate = false
        progress.minValue = 0
        progress.maxValue = 1
        progress.doubleValue = summary.progress ?? 0
        progress.widthAnchor.constraint(equalToConstant: 64).isActive = true

        let countLbl = NSTextField(labelWithString: "\(summary.completedCount)/\(summary.totalCount)")
        countLbl.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        countLbl.textColor = HaruColors.textSecondary
        countLbl.widthAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true

        let statusPopup = HaruBoardPopup()
        statusPopup.options = ProjectPlan.statuses
        statusPopup.selection = plan.status.flatMap { ProjectPlan.statuses.firstIndex(of: $0) } ?? 0
        statusPopup.onChange = { [weak self] idx in
          guard ProjectPlan.statuses.indices.contains(idx) else { return }
          self?.update(project) { $0.status = ProjectPlan.statuses[idx] }
        }
        statusPopup.widthAnchor.constraint(equalToConstant: 108).isActive = true

        let targetPicker = PortfolioDateButton(date: plan.target) { [weak self] next in
          self?.update(project) { $0.target = next }
        }
        targetPicker.widthAnchor.constraint(equalToConstant: 120).isActive = true

        row.addArrangedSubview(metaStack)
        row.addArrangedSubview(spacer)
        row.addArrangedSubview(progress)
        row.addArrangedSubview(countLbl)
        row.addArrangedSubview(statusPopup)
        row.addArrangedSubview(targetPicker)

        if w.canOpenBeside {
          let menu = NSMenu()
          let propsItem = PortfolioMenuItem(title: String(localized: "Project properties")) { [weak w] in
            w?.inspectProject(project.id)
          }
          let besideItem = PortfolioMenuItem(title: String(localized: "Open beside")) { [weak w] in
            w?.openBeside(.collection(.all, group: project.id))
          }
          menu.addItem(propsItem)
          menu.addItem(besideItem)
          row.menu = menu
        }

        return row
      }
    #else
      private let stack = UIStackView()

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
        subscription = w.objectWillChange
          .receive(on: DispatchQueue.main)
          .sink { [weak self] _ in self?.refreshIOS() }
        refreshIOS()
      }

      private func refreshIOS() {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let lists = w.catalog.groups(.project)
        let projects = lists.filter(Self.isProject)
          .filter { !activeOnly || $0.planning?.status == "Active" }
          .sorted { ($0.planning?.target ?? .distantFuture) < ($1.planning?.target ?? .distantFuture) }

        if projects.isEmpty {
          let empty = UILabel()
          empty.text = activeOnly ? String(localized: "No active projects") : String(localized: "No projects yet")
          empty.font = HaruTypography.body
          empty.textColor = HaruColors.textSecondary
          empty.textAlignment = .center
          stack.addArrangedSubview(empty)
          return
        }

        for project in projects {
          let summary = w.listSummary(for: project.id, includeDescendants: true)
          var config = UIButton.Configuration.plain()
          config.title = project.name
          config.subtitle = "\(summary.completedCount)/\(summary.totalCount)"
          config.image = UIImage(systemName: project.listIconName)
          config.imagePadding = 8
          config.baseForegroundColor = project.listTintColor
          let btn = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
            self?.open(project)
          })
          btn.contentHorizontalAlignment = .leading
          stack.addArrangedSubview(btn)
        }
      }
    #endif
  }

  #if os(macOS)
    private final class PortfolioMenuItem: NSMenuItem {
      private let onSelect: () -> Void
      init(title: String, onSelect: @escaping () -> Void) {
        self.onSelect = onSelect
        super.init(title: title, action: #selector(trigger), keyEquivalent: "")
        target = self
      }
      required init(coder: NSCoder) { fatalError("Programmatic PortfolioMenuItem") }
      @objc private func trigger() { onSelect() }
    }

    private final class PortfolioDateButton: NSView {
      private var date: Date?
      private let onChange: (Date?) -> Void
      private let button = NSButton()
      private var popover: NSPopover?

      init(date: Date?, onChange: @escaping (Date?) -> Void) {
        self.date = date
        self.onChange = onChange
        super.init(frame: .zero)
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.target = self
        button.action = #selector(openPicker)
        button.translatesAutoresizingMaskIntoConstraints = false
        addSubview(button)
        NSLayoutConstraint.activate([
          button.leadingAnchor.constraint(equalTo: leadingAnchor),
          button.trailingAnchor.constraint(equalTo: trailingAnchor),
          button.topAnchor.constraint(equalTo: topAnchor),
          button.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        updateTitle()
      }

      required init?(coder: NSCoder) { fatalError("Programmatic PortfolioDateButton") }

      private func updateTitle() {
        if let date {
          button.title = date.formatted(.dateTime.month(.abbreviated).day())
        } else {
          button.title = String(localized: "Set target")
        }
      }

      @objc private func openPicker() {
        if let popover, popover.isShown { popover.close(); return }
        let pop = NSPopover()
        pop.behavior = .transient
        let vc = NSViewController()
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 220, height: 180))
        let picker = NSDatePicker()
        picker.datePickerStyle = .clockAndCalendar
        picker.datePickerElements = .yearMonthDay
        picker.dateValue = date ?? Date()
        picker.translatesAutoresizingMaskIntoConstraints = false

        let applyBtn = NSButton(title: String(localized: "Set"), target: nil, action: nil)
        applyBtn.bezelStyle = .rounded
        applyBtn.controlSize = .small
        let clearBtn = NSButton(title: String(localized: "Clear"), target: nil, action: nil)
        clearBtn.bezelStyle = .rounded
        clearBtn.controlSize = .small

        let helper = PortfolioDatePopoverActions(
          apply: { [weak self, weak pop] in
            self?.date = picker.dateValue
            self?.updateTitle()
            self?.onChange(picker.dateValue)
            pop?.close()
          },
          clear: { [weak self, weak pop] in
            self?.date = nil
            self?.updateTitle()
            self?.onChange(nil)
            pop?.close()
          }
        )
        applyBtn.target = helper
        applyBtn.action = #selector(PortfolioDatePopoverActions.doApply)
        clearBtn.target = helper
        clearBtn.action = #selector(PortfolioDatePopoverActions.doClear)
        objc_setAssociatedObject(vc, "helper", helper, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)

        let row = NSStackView(views: [clearBtn, applyBtn])
        row.orientation = .horizontal
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(picker)
        root.addSubview(row)
        NSLayoutConstraint.activate([
          picker.centerXAnchor.constraint(equalTo: root.centerXAnchor),
          picker.topAnchor.constraint(equalTo: root.topAnchor, constant: 10),
          row.centerXAnchor.constraint(equalTo: root.centerXAnchor),
          row.topAnchor.constraint(equalTo: picker.bottomAnchor, constant: 8),
          row.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10),
        ])
        vc.view = root
        pop.contentViewController = vc
        popover = pop
        pop.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
      }
    }

    private final class PortfolioDatePopoverActions: NSObject {
      let apply: () -> Void
      let clear: () -> Void
      init(apply: @escaping () -> Void, clear: @escaping () -> Void) {
        self.apply = apply
        self.clear = clear
      }
      @objc func doApply() { apply() }
      @objc func doClear() { clear() }
    }
  #endif
#endif

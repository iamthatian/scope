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
    var healthColor: HaruColors.Native {
      switch health {
      case "At risk": HaruColors.statusWaiting
      case "Off track": HaruColors.statusOverdue
      case "On track": Kind.tasks.tint
      default: HaruColors.textSecondary
      }
    }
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

  private struct WeeklyActivityBucket: Identifiable {
    let weekStart: Date
    let completed: Int
    var id: Date { weekStart }
  }

  #if os(macOS)
    /// Native AppKit 8-week interactive bar chart for project activity.
    private final class WeeklyActivityChartView: NSView {
      var buckets: [WeeklyActivityBucket] = [] { didSet { needsDisplay = true } }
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

        for (i, bucket) in buckets.enumerated() {
          let ratio = CGFloat(bucket.completed) / CGFloat(maxCount)
          let barHeight = max(bucket.completed > 0 ? 4 : 1, plotHeight * ratio)
          let x = CGFloat(i) * slotWidth + (slotWidth - barWidth) / 2
          let y = plotHeight - barHeight
          let rect = CGRect(x: x, y: y, width: barWidth, height: barHeight)

          let isSelected = selectedWeek.map {
            Calendar.current.isDate(bucket.weekStart, equalTo: $0, toGranularity: .weekOfYear)
          } ?? true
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
  #else
    /// Native UIKit 8-week interactive bar chart for project activity.
    private final class WeeklyActivityChartView: UIView {
      var buckets: [WeeklyActivityBucket] = [] { didSet { setNeedsDisplay() } }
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

        for (i, bucket) in buckets.enumerated() {
          let ratio = CGFloat(bucket.completed) / CGFloat(maxCount)
          let barHeight = max(bucket.completed > 0 ? 4 : 1, plotHeight * ratio)
          let x = CGFloat(i) * slotWidth + (slotWidth - barWidth) / 2
          let y = plotHeight - barHeight
          let barRect = CGRect(x: x, y: y, width: barWidth, height: barHeight)

          let isSelected = selectedWeek.map {
            Calendar.current.isDate(bucket.weekStart, equalTo: $0, toGranularity: .weekOfYear)
          } ?? true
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

    private var addingMilestone = false
    private var newMilestoneName = ""
    private var newMilestoneHasTarget = false
    private var newMilestoneTarget = Date()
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

    private func commitMilestone() {
      let trimmed = newMilestoneName.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { return }
      updatePlan {
        $0.milestones.append(
          Milestone(name: trimmed, target: newMilestoneHasTarget ? newMilestoneTarget : nil)
        )
      }
      newMilestoneName = ""
      addingMilestone = false
    }

    #if os(macOS)
      private let scrollView = NSScrollView()
      private let contentStack = NSStackView()
      private let dynamicStack = NSStackView()
      private var descriptionView: DraftWritingView?

      override var isFlipped: Bool { true }

      init(w: TaskList, project: CollectionRecord) {
        self.w = w
        self.project = project
        super.init(frame: .zero)
        setupMac()
        subscription = w.objectWillChange
          .receive(on: DispatchQueue.main)
          .sink { [weak self] _ in self?.refreshMacSections() }
        refreshMacSections()
      }

      required init?(coder: NSCoder) { fatalError("Programmatic ProjectOverviewCanvas") }

      deinit {
        saveTimer?.cancel()
      }

      override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { saveDescription() }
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
        contentStack.addArrangedSubview(dynamicStack)
        dynamicStack.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
      }

      private func refreshMacSections() {
        dynamicStack.arrangedSubviews.forEach { $0.removeFromSuperview() }

        let currentPlan = plan
        let currentSummary = summary

        // Metrics
        if currentSummary.totalCount > 0 || currentPlan.target != nil {
          let sec = makeMetricsSectionMac(summary: currentSummary, plan: currentPlan)
          dynamicStack.addArrangedSubview(sec)
          sec.widthAnchor.constraint(equalTo: dynamicStack.widthAnchor).isActive = true
        }

        // Related habits
        let habits = w.catalog.groups(.habit).filter { $0.habit?.listID == project.id && $0.habit?.stopped != true }
        if !habits.isEmpty {
          let sec = NSStackView()
          sec.orientation = .vertical
          sec.alignment = .leading
          sec.spacing = 6
          let heading = NSTextField(labelWithString: String(localized: "Related habits"))
          heading.font = .systemFont(ofSize: 13.5, weight: .semibold)
          sec.addArrangedSubview(heading)
          for habit in habits {
            let btn = BoardButton(habit.name, symbol: "repeat.circle") { [weak w] in w?.openHabit(habit) }
            btn.font = HaruTypography.compactControl
            sec.addArrangedSubview(btn)
          }
          dynamicStack.addArrangedSubview(sec)
        }

        // Sublists
        let children = immediateChildren
        if !children.isEmpty {
          let sec = makeSublistsSectionMac(children)
          dynamicStack.addArrangedSubview(sec)
          sec.widthAnchor.constraint(equalTo: dynamicStack.widthAnchor).isActive = true
        }

        // Milestones
        if !currentPlan.milestones.isEmpty || addingMilestone {
          let sec = makeMilestonesSectionMac(currentPlan)
          dynamicStack.addArrangedSubview(sec)
          sec.widthAnchor.constraint(equalTo: dynamicStack.widthAnchor).isActive = true
        }

        // Estimates
        if currentSummary.estimatedOpenCount > 0 || currentSummary.openEffort > 0 || currentSummary.completedEffort > 0 {
          let sec = makeEstimatesSectionMac(currentSummary)
          dynamicStack.addArrangedSubview(sec)
        }

        // Weekly activity
        let activity = weeklyActivity
        if !activity.isEmpty {
          let sec = makeActivitySectionMac(activity)
          dynamicStack.addArrangedSubview(sec)
          sec.widthAnchor.constraint(equalTo: dynamicStack.widthAnchor).isActive = true
        }

        // Dependencies
        let deps = dependencyLists
        if !deps.isEmpty {
          let sec = makeDependenciesSectionMac(deps)
          dynamicStack.addArrangedSubview(sec)
          sec.widthAnchor.constraint(equalTo: dynamicStack.widthAnchor).isActive = true
        }

        // Linked notes
        if !currentPlan.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          let sec = NSStackView()
          sec.orientation = .vertical
          sec.alignment = .leading
          sec.spacing = 6
          let heading = NSTextField(labelWithString: String(localized: "Linked notes"))
          heading.font = .systemFont(ofSize: 13, weight: .semibold)
          let noteRow = NSStackView()
          noteRow.orientation = .horizontal
          noteRow.spacing = 8
          let icon = NSImageView()
          icon.image = NSImage(systemSymbolName: "doc.text", accessibilityDescription: nil)
          icon.contentTintColor = HaruColors.textSecondary
          let lbl = NSTextField(wrappingLabelWithString: currentPlan.note)
          lbl.font = HaruTypography.body
          noteRow.addArrangedSubview(icon)
          noteRow.addArrangedSubview(lbl)
          sec.addArrangedSubview(heading)
          sec.addArrangedSubview(noteRow)
          dynamicStack.addArrangedSubview(sec)
        }

        // Contextual Add button
        let addBtn = DesktopButton("plus", label: String(localized: "Add to overview"), tint: HaruColors.textSecondary) {}
        addBtn.title = String(localized: "Add to overview")
        addBtn.imagePosition = .imageLeading
        addBtn.run = { [weak self, weak addBtn] in
          guard let self, let addBtn else { return }
          addBtn.presentActions { menu in
            menu.add(String(localized: "Milestone"), "diamond") {
              self.newMilestoneName = ""
              self.newMilestoneHasTarget = false
              self.addingMilestone = true
              self.refreshMacSections()
            }
            for dep in self.availableDependencies {
              menu.add(String(localized: "Dependency: \(dep.name)"), "arrow.triangle.branch") {
                self.updatePlan { $0.requires.append(dep.id) }
              }
            }
            if self.plan.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
              menu.add(String(localized: "Description"), "text.alignleft") {
                self.window?.makeFirstResponder(self.editor.owner.view)
              }
            }
            menu.separator()
            menu.add(String(localized: "List settings…"), "gearshape") {
              self.w.listSettingsTarget = self.liveList
            }
          }
        }
        dynamicStack.addArrangedSubview(addBtn)
      }

      private func makeMetricColumn(_ title: String, value: String, secondary: Bool = false) -> NSView {
        let col = NSStackView()
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 2
        let cap = NSTextField(labelWithString: title)
        cap.font = HaruTypography.supporting
        cap.textColor = HaruColors.textSecondary
        let val = NSTextField(labelWithString: value)
        val.font = .monospacedDigitSystemFont(ofSize: secondary ? 16 : 20, weight: secondary ? .medium : .semibold)
        val.textColor = secondary ? HaruColors.textSecondary : HaruColors.textPrimary
        col.addArrangedSubview(cap)
        col.addArrangedSubview(val)
        return col
      }

      private func makeMetricsSectionMac(summary: TaskList.ListSummary, plan: ProjectPlan) -> NSView {
        let sec = NSStackView()
        sec.orientation = .vertical
        sec.alignment = .leading
        sec.spacing = 12

        let numbers = NSStackView()
        numbers.orientation = .horizontal
        numbers.spacing = 32
        if summary.totalCount > 0 {
          numbers.addArrangedSubview(makeMetricColumn(String(localized: "Completed"), value: "\(summary.completedCount) / \(summary.totalCount)"))
          numbers.addArrangedSubview(makeMetricColumn(String(localized: "Open tasks"), value: "\(summary.openCount)"))
        }
        if let target = plan.target {
          numbers.addArrangedSubview(makeMetricColumn(String(localized: "Target"), value: target.formatted(.dateTime.month(.abbreviated).day())))
        } else if let derived = summary.derivedTarget {
          numbers.addArrangedSubview(makeMetricColumn(String(localized: "Latest scheduled"), value: derived.formatted(.dateTime.month(.abbreviated).day()), secondary: true))
        }
        sec.addArrangedSubview(numbers)

        if let progress = summary.progress {
          let bar = NSProgressIndicator()
          bar.style = .bar
          bar.isIndeterminate = false
          bar.minValue = 0
          bar.maxValue = 1
          bar.doubleValue = progress
          bar.widthAnchor.constraint(equalToConstant: 420).isActive = true
          sec.addArrangedSubview(bar)
        }

        if !summary.childHealthCounts.isEmpty {
          let healthRow = NSStackView()
          healthRow.orientation = .horizontal
          healthRow.spacing = 12
          for key in ProjectPlan.healths {
            if let count = summary.childHealthCounts[key], count > 0 {
              let dot = NSView()
              dot.wantsLayer = true
              dot.layer?.cornerRadius = 3
              dot.layer?.backgroundColor = (key == "Off track" ? HaruColors.statusOverdue
                : key == "At risk" ? HaruColors.statusWaiting : Kind.tasks.tint).cgColor
              dot.widthAnchor.constraint(equalToConstant: 6).isActive = true
              dot.heightAnchor.constraint(equalToConstant: 6).isActive = true
              let lbl = NSTextField(labelWithString: "\(count) \(key.lowercased())")
              lbl.font = HaruTypography.supporting
              lbl.textColor = HaruColors.textSecondary
              let pair = NSStackView(views: [dot, lbl])
              pair.orientation = .horizontal
              pair.alignment = .centerY
              pair.spacing = 5
              healthRow.addArrangedSubview(pair)
            }
          }
          sec.addArrangedSubview(healthRow)
        }
        return sec
      }

      private func makeSublistsSectionMac(_ children: [CollectionRecord]) -> NSView {
        let sec = NSStackView()
        sec.orientation = .vertical
        sec.alignment = .leading
        sec.spacing = 8
        let heading = NSTextField(labelWithString: String(localized: "Sublists"))
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        sec.addArrangedSubview(heading)

        for child in children {
          let childSummary = w.listSummary(for: child.id, includeDescendants: true)
          let row = NSStackView()
          row.orientation = .horizontal
          row.alignment = .centerY
          row.spacing = 10
          let btn = BoardButton(child.name, symbol: child.listIconName) { [weak w] in w?.browse(group: child.id) }
          btn.contentTintColor = child.listTintColor
          btn.font = HaruTypography.compactControl
          let spacer = NSView()
          spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
          row.addArrangedSubview(btn)
          row.addArrangedSubview(spacer)
          if let progress = childSummary.progress {
            let bar = NSProgressIndicator()
            bar.style = .bar
            bar.isIndeterminate = false
            bar.minValue = 0
            bar.maxValue = 1
            bar.doubleValue = progress
            bar.widthAnchor.constraint(equalToConstant: 90).isActive = true
            let cnt = NSTextField(labelWithString: "\(childSummary.completedCount)/\(childSummary.totalCount)")
            cnt.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
            cnt.textColor = HaruColors.textSecondary
            row.addArrangedSubview(bar)
            row.addArrangedSubview(cnt)
          }
          sec.addArrangedSubview(row)
          row.widthAnchor.constraint(equalTo: sec.widthAnchor).isActive = true
        }
        return sec
      }

      private func makeMilestonesSectionMac(_ plan: ProjectPlan) -> NSView {
        let sec = NSStackView()
        sec.orientation = .vertical
        sec.alignment = .leading
        sec.spacing = 8
        let heading = NSTextField(labelWithString: String(localized: "Milestones"))
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        sec.addArrangedSubview(heading)

        for milestone in plan.milestones {
          let row = NSStackView()
          row.orientation = .horizontal
          row.alignment = .centerY
          row.spacing = 8
          let icon = NSImageView()
          icon.image = NSImage(systemSymbolName: "diamond", accessibilityDescription: nil)
          icon.contentTintColor = Kind.tasks.tint
          let name = NSTextField(labelWithString: milestone.name)
          name.font = HaruTypography.compactControl
          let spacer = NSView()
          spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
          row.addArrangedSubview(icon)
          row.addArrangedSubview(name)
          row.addArrangedSubview(spacer)
          if let counts = w.plan.milestones?[milestone.id], counts.count == 2, counts[1] > 0 {
            let cnt = NSTextField(labelWithString: "\(counts[0])/\(counts[1])")
            cnt.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
            cnt.textColor = HaruColors.textSecondary
            row.addArrangedSubview(cnt)
          }
          if let target = milestone.target {
            let dt = NSTextField(labelWithString: target.formatted(.dateTime.month(.abbreviated).day()))
            dt.font = HaruTypography.supporting
            dt.textColor = HaruColors.textSecondary
            row.addArrangedSubview(dt)
          }
          let remove = BoardButton("", symbol: "xmark") { [weak self] in
            self?.updatePlan { $0.milestones.removeAll { $0.id == milestone.id } }
          }
          remove.contentTintColor = HaruColors.textTertiary
          remove.setAccessibilityLabel(String(localized: "Remove milestone \(milestone.name)"))
          row.addArrangedSubview(remove)
          sec.addArrangedSubview(row)
          row.widthAnchor.constraint(equalTo: sec.widthAnchor).isActive = true
        }

        if addingMilestone {
          let formRow = NSStackView()
          formRow.orientation = .horizontal
          formRow.alignment = .centerY
          formRow.spacing = 8
          let tf = NSTextField(string: newMilestoneName)
          tf.placeholderString = String(localized: "Milestone name")
          tf.bezelStyle = .roundedBezel
          tf.font = HaruTypography.input
          let picker = NSDatePicker()
          picker.datePickerStyle = .textField
          picker.datePickerElements = .yearMonthDay
          picker.dateValue = newMilestoneTarget
          picker.isHidden = !newMilestoneHasTarget
          let dateToggle = BoardButton(newMilestoneHasTarget ? String(localized: "Date ✓") : String(localized: "Date")) { [weak self] in
            guard let self else { return }
            self.newMilestoneName = tf.stringValue
            self.newMilestoneHasTarget.toggle()
            self.refreshMacSections()
          }
          let addBtn = BoardButton(String(localized: "Add")) { [weak self] in
            guard let self else { return }
            self.newMilestoneName = tf.stringValue
            self.newMilestoneTarget = picker.dateValue
            self.commitMilestone()
            self.refreshMacSections()
          }
          addBtn.bezelStyle = .rounded
          addBtn.isBordered = true
          addBtn.bezelColor = HaruColors.primaryAction
          addBtn.contentTintColor = HaruColors.onPrimaryAction
          let cancelBtn = BoardButton(String(localized: "Cancel")) { [weak self] in
            self?.addingMilestone = false
            self?.refreshMacSections()
          }
          formRow.addArrangedSubview(tf)
          formRow.addArrangedSubview(dateToggle)
          formRow.addArrangedSubview(picker)
          formRow.addArrangedSubview(addBtn)
          formRow.addArrangedSubview(cancelBtn)
          sec.addArrangedSubview(formRow)
          formRow.widthAnchor.constraint(equalTo: sec.widthAnchor).isActive = true
        }
        return sec
      }

      private func makeEstimatesSectionMac(_ summary: TaskList.ListSummary) -> NSView {
        let sec = NSStackView()
        sec.orientation = .vertical
        sec.alignment = .leading
        sec.spacing = 6
        let heading = NSTextField(labelWithString: String(localized: "Estimates"))
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        sec.addArrangedSubview(heading)

        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 20
        if summary.estimatedOpenCount > 0 {
          let h = summary.openDuration / 60
          let m = summary.openDuration % 60
          let formatted = h > 0 ? "\(h)h \(m)m" : "\(m)m"
          row.addArrangedSubview(makeMetricColumn(String(localized: "Open duration"), value: formatted, secondary: true))
        }
        if summary.openEffort > 0 || summary.completedEffort > 0 {
          row.addArrangedSubview(makeMetricColumn(
            String(localized: "Effort"),
            value: "\(summary.completedEffort) / \(summary.completedEffort + summary.openEffort) pts",
            secondary: true
          ))
        }
        if summary.unestimatedOpenCount > 0 {
          row.addArrangedSubview(makeMetricColumn(String(localized: "Unestimated"), value: "\(summary.unestimatedOpenCount) open", secondary: true))
        }
        sec.addArrangedSubview(row)
        return sec
      }

      private func makeActivitySectionMac(_ activity: [WeeklyActivityBucket]) -> NSView {
        let sec = NSStackView()
        sec.orientation = .vertical
        sec.alignment = .leading
        sec.spacing = 8
        let heading = NSTextField(labelWithString: String(localized: "Activity"))
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        let selected = activity.first { bucket in
          guard let selectedActivityWeek else { return false }
          return Calendar.current.isDate(bucket.weekStart, equalTo: selectedActivityWeek, toGranularity: .weekOfYear)
        }
        let subtitleText = selected.map {
          String(localized: "Week of \($0.weekStart.formatted(.dateTime.month().day())) · \($0.completed) completed")
        } ?? String(localized: "Tasks completed over the last eight weeks")
        let sub = NSTextField(labelWithString: subtitleText)
        sub.font = HaruTypography.supporting
        sub.textColor = HaruColors.textSecondary

        let chart = WeeklyActivityChartView()
        chart.buckets = activity
        chart.selectedWeek = selectedActivityWeek
        chart.onSelect = { [weak self] week in
          self?.selectedActivityWeek = week
          self?.refreshMacSections()
        }
        chart.widthAnchor.constraint(equalToConstant: 460).isActive = true
        chart.heightAnchor.constraint(equalToConstant: 110).isActive = true

        sec.addArrangedSubview(heading)
        sec.addArrangedSubview(sub)
        sec.addArrangedSubview(chart)
        return sec
      }

      private func makeDependenciesSectionMac(_ deps: [CollectionRecord]) -> NSView {
        let sec = NSStackView()
        sec.orientation = .vertical
        sec.alignment = .leading
        sec.spacing = 6
        let heading = NSTextField(labelWithString: String(localized: "Dependencies"))
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        sec.addArrangedSubview(heading)

        for dep in deps {
          let row = NSStackView()
          row.orientation = .horizontal
          row.alignment = .centerY
          row.spacing = 8
          let btn = BoardButton(dep.name, symbol: dep.listIconName) { [weak w] in w?.browse(group: dep.id) }
          btn.contentTintColor = dep.listTintColor
          btn.font = HaruTypography.compactControl
          let spacer = NSView()
          spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
          let remove = BoardButton("", symbol: "xmark") { [weak self] in
            self?.updatePlan { $0.requires.removeAll { $0 == dep.id } }
          }
          remove.contentTintColor = HaruColors.textTertiary
          row.addArrangedSubview(btn)
          row.addArrangedSubview(spacer)
          row.addArrangedSubview(remove)
          sec.addArrangedSubview(row)
          row.widthAnchor.constraint(equalTo: sec.widthAnchor).isActive = true
        }
        return sec
      }

    #else
      private let scrollView = UIScrollView()
      private let contentStack = UIStackView()
      private let dynamicStack = UIStackView()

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

        subscription = w.objectWillChange
          .receive(on: DispatchQueue.main)
          .sink { [weak self] _ in self?.refreshIOSSections() }
        refreshIOSSections()
      }

      override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        saveDescription()
      }

      private func refreshIOSSections() {
        dynamicStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let currentPlan = plan
        let currentSummary = summary

        if currentSummary.totalCount > 0 || currentPlan.target != nil {
          let lbl = UILabel()
          lbl.numberOfLines = 0
          lbl.font = HaruTypography.body
          lbl.textColor = HaruColors.textPrimary
          var parts = [String]()
          if currentSummary.totalCount > 0 {
            parts.append(String(localized: "Completed: \(currentSummary.completedCount)/\(currentSummary.totalCount)"))
            parts.append(String(localized: "Open: \(currentSummary.openCount)"))
          }
          if let target = currentPlan.target {
            parts.append(String(localized: "Target: \(target.formatted(.dateTime.month(.abbreviated).day()))"))
          }
          lbl.text = parts.joined(separator: " · ")
          dynamicStack.addArrangedSubview(lbl)
          if let progress = currentSummary.progress {
            let bar = UIProgressView(progressViewStyle: .default)
            bar.progress = Float(progress)
            bar.tintColor = Kind.tasks.tint
            dynamicStack.addArrangedSubview(bar)
          }
        }

        let children = immediateChildren
        if !children.isEmpty {
          let h = UILabel()
          h.text = String(localized: "Sublists")
          h.font = HaruTypography.inlineTitle
          dynamicStack.addArrangedSubview(h)
          for child in children {
            var config = UIButton.Configuration.plain()
            config.title = child.name
            config.image = UIImage(systemName: child.listIconName)
            config.imagePadding = 8
            config.baseForegroundColor = child.listTintColor
            let btn = UIButton(configuration: config, primaryAction: UIAction { [weak w] _ in w?.browse(group: child.id) })
            btn.contentHorizontalAlignment = .leading
            dynamicStack.addArrangedSubview(btn)
          }
        }

        if !currentPlan.milestones.isEmpty {
          let h = UILabel()
          h.text = String(localized: "Milestones")
          h.font = HaruTypography.inlineTitle
          dynamicStack.addArrangedSubview(h)
          for milestone in currentPlan.milestones {
            let lbl = UILabel()
            lbl.text = "◆ " + milestone.name
            lbl.font = HaruTypography.body
            dynamicStack.addArrangedSubview(lbl)
          }
        }

        let activity = weeklyActivity
        if !activity.isEmpty {
          let h = UILabel()
          h.text = String(localized: "Activity")
          h.font = HaruTypography.inlineTitle
          dynamicStack.addArrangedSubview(h)
          let chart = WeeklyActivityChartView()
          chart.buckets = activity
          chart.selectedWeek = selectedActivityWeek
          chart.onSelect = { [weak self] wk in
            self?.selectedActivityWeek = wk
            self?.refreshIOSSections()
          }
          chart.heightAnchor.constraint(equalToConstant: 110).isActive = true
          dynamicStack.addArrangedSubview(chart)
        }

        let settingsBtn = UIButton(type: .system, primaryAction: UIAction(title: String(localized: "List settings…")) { [weak self] _ in
          guard let self else { return }
          self.w.listSettingsTarget = self.liveList
        })
        settingsBtn.contentHorizontalAlignment = .leading
        dynamicStack.addArrangedSubview(settingsBtn)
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

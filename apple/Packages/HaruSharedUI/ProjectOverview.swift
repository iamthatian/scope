#if TASKS
  import Charts
  import SwiftUI

  typealias ProjectOverviewState<Value> = SwiftUI.State<Value>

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
    var statusColor: Color {
      switch status {
      case "Active", "Completed": Kind.tasks.tint
      case "Paused": HaruColors.statusWaiting
      default: .secondary
      }
    }
    var healthColor: Color {
      switch health {
      case "At risk": HaruColors.statusWaiting
      case "Off track": HaruColors.statusOverdue
      case "On track": Kind.tasks.tint
      default: .secondary
      }
    }
    var resolvedPriority: Int { priority ?? 0 }
    var priorityLabel: String {
      Self.priorityNames.indices.contains(resolvedPriority)
        ? Self.priorityNames[resolvedPriority]
        : "None"
    }
    var priorityColor: Color {
      switch resolvedPriority {
      case 1: .secondary
      case 2: HaruColors.priorityMedium
      case 3: HaruColors.priorityHigh
      default: .secondary
      }
    }
  }

  struct ProjectDescriptionEditor: View {
    @ObservedObject var w: TaskList
    let project: CollectionRecord
    var focusRequest = 0
    @ProjectOverviewState private var draft: String?
    #if os(macOS)
      @StateObject private var editor = DraftEditor()
      @ProjectOverviewState private var media: DraftMedia?
      @ProjectOverviewState private var files: [String: Data]?
      private var owner: EditorOwner { editor.owner }
    #else
      @FocusState private var focused: Bool
    #endif

    var body: some View {
      let saved = w.catalog.activeGroup(project.id)?.planning?.summary ?? ""
      let text = Binding(get: { draft ?? saved }, set: { draft = $0 })
      Group {
        #if os(macOS)
          HStack(alignment: .top, spacing: 4) {
            DraftWritingView(w: w, editor: editor, text: text, media: Binding(
              get: {
                if draft != nil { return media }
                guard let live = w.catalog.activeGroup(project.id) else { return nil }
                return DraftMedia(records: live.attachments ?? [:], placements: live.summaryEmbeds ?? [], runs: live.summaryRuns)
              }, set: { media = $0 }
            ), files: $files, placeholder: String(localized: "Add details…"))
            DraftPaperclip(editor: editor)
          }
          .onChange(of: focusRequest) {
            DispatchQueue.main.async { owner.view.window?.makeFirstResponder(owner.view) }
          }
          .onReceive(owner.$focused) { if !$0 { save() } }
        #else
          TextField("Add details…", text: text, axis: .vertical)
            .textFieldStyle(.plain)
            .focused($focused)
            .onChange(of: focusRequest) { focused = true }
            .onChange(of: focused) { if !focused { save() } }
        #endif
      }
      .task(id: draft) {
        guard draft != nil else { return }
        do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
        save()
      }
      .onDisappear { save() }
    }

    private func save() {
      guard let draft, var latest = w.catalog.activeGroup(project.id) else { return }
      var plan = latest.planning ?? ProjectPlan()
      #if os(macOS)
        let changed = latest.summaryRuns != media?.runs || latest.summaryEmbeds != media?.placements || latest.attachments != media?.records
        latest.summaryRuns = media?.runs
        latest.summaryEmbeds = media?.placements
        latest.attachments = media?.records
        var payload = [String: Data]()
        for file in (media?.records ?? [:]).values {
          if let bytes = files?[file.id] { payload[file.key] = bytes }
        }
      #else
        let changed = false
        let payload = [String: Data]()
      #endif
      if plan.summary != draft || changed {
        plan.summary = draft
        latest.planning = plan
        guard w.saveGroup(latest, media: payload.isEmpty ? nil : payload) else { return }
      }
      self.draft = nil
    }
  }

  /// Concise, intentional planning Overview (Sections 11 & 12).
  /// Empty sections never render permanent dashboard cards; optional planning items
  /// can be added via the compact `Add` menu, and behavioral config lives in List Settings.
  struct ProjectOverviewCanvas: View {
    @ObservedObject var w: TaskList
    let project: CollectionRecord

    @ProjectOverviewState private var descriptionFocusRequest = 0
    @ProjectOverviewState private var addingMilestone = false
    @ProjectOverviewState private var newMilestoneName = ""
    @ProjectOverviewState private var newMilestoneHasTarget = false
    @ProjectOverviewState private var newMilestoneTarget = Date()
    @ProjectOverviewState private var showAddMenu = false
    @ProjectOverviewState private var activityDate: Date?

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

    private struct WeeklyActivity: Identifiable {
      let weekStart: Date
      let completed: Int
      var id: Date { weekStart }
    }

    private var weeklyActivity: [WeeklyActivity] {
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
      let result = weeks.map { WeeklyActivity(weekStart: $0, completed: counts[$0] ?? 0) }
      return result.contains(where: { $0.completed > 0 }) ? result : []
    }

    private func updatePlan(_ mutate: (inout ProjectPlan) -> Void) {
      var updated = liveList
      var next = updated.planning ?? ProjectPlan()
      mutate(&next)
      updated.planning = next
      _ = w.saveGroup(updated)
    }

    var body: some View {
      ScrollView {
        VStack(alignment: .leading, spacing: 24) {
          // Description (populated or subtle inline affordance)
          ProjectDescriptionEditor(w: w, project: liveList, focusRequest: descriptionFocusRequest)
            .id(project.id)

          // Progress & key planning numbers (only when countable tasks or explicit target exist)
          if summary.totalCount > 0 || plan.target != nil {
            metricsSection
          }

          let habits = w.catalog.groups(.habit).filter { $0.habit?.listID == project.id && $0.habit?.stopped != true }
          if !habits.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
              Text("Related habits").font(.headline)
              ForEach(habits) { habit in
                Button { w.openHabit(habit) } label: {
                  Label(habit.name, systemImage: "repeat.circle").lineLimit(1)
                }.buttonStyle(.plain)
              }
            }
          }

          // Sublists (only when children exist)
          if !immediateChildren.isEmpty {
            sublistsSection
          }

          // Milestones (only when populated)
          if !plan.milestones.isEmpty || addingMilestone {
            milestonesSection
          }

          // Estimates (only when tasks have explicit estimates)
          if summary.estimatedOpenCount > 0 || summary.openEffort > 0 || summary.completedEffort > 0 {
            estimatesSection
          }

          // Weekly activity (only when meaningful activity exists)
          let activity = weeklyActivity
          if !activity.isEmpty {
            activitySection(activity)
          }

          // Dependencies (only when explicit relationships exist)
          if !dependencyLists.isEmpty {
            dependenciesSection
          }

          // Linked notes (only when populated)
          if !plan.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            linkedNoteSection
          }

          // Contextual Add popover for optional planning elements
          HStack(spacing: 12) {
            Button {
              showAddMenu.toggle()
            } label: {
              Label("Add to overview", systemImage: "plus")
                .font(.callout)
                .foregroundStyle(showAddMenu ? Kind.tasks.tint : .secondary)
            }
            .buttonStyle(.plain)
            .haruTooltip(String(localized: "Add to overview"))
            .fixedSize()
            .haruAnchoredPopover(
              id: "project-overview-add-\(project.id)",
              isPresented: $showAddMenu
            ) {
              VStack(alignment: .leading, spacing: 8) {
                Button {
                  newMilestoneName = ""
                  newMilestoneHasTarget = false
                  showAddMenu = false
                  addingMilestone = true
                } label: {
                  Label("Milestone", systemImage: "diamond")
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.haru(.ghost, scale: .compact, expand: true))
                .haruTooltip(String(localized: "Milestone"))

                if !availableDependencies.isEmpty {
                  HaruPropertyRow(label: "Dependency", labelWidth: 80) {
                    HaruSelect(
                      label: "Dependency",
                      selection: nil as String?,
                      options: availableDependencies.map { other in
                        HaruSelectionOption(
                          id: Optional(other.id),
                          title: other.name,
                          systemImage: "arrow.triangle.branch"
                        )
                      },
                      placeholder: "Choose list…",
                      variant: .subtle,
                      scale: .compact,
                      searchable: availableDependencies.count > 6,
                      popoverID: "project-overview-add-dep-\(project.id)",
                      expand: true,
                      allowNesting: true
                    ) { chosen in
                      if let chosen {
                        updatePlan { $0.requires.append(chosen) }
                      }
                      showAddMenu = false
                    }
                  }
                }

                if plan.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                  Button {
                    showAddMenu = false
                    descriptionFocusRequest += 1
                  } label: {
                    Label("Description", systemImage: "text.alignleft")
                      .frame(maxWidth: .infinity, alignment: .leading)
                  }
                  .buttonStyle(.haru(.ghost, scale: .compact, expand: true))
                  .haruTooltip(String(localized: "Description"))
                }

                Divider().overlay(HaruColors.borderSubtle)

                Button {
                  showAddMenu = false
                  w.listSettingsTarget = liveList
                } label: {
                  Label("List settings…", systemImage: "gearshape")
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.haru(.ghost, scale: .compact, expand: true))
                .haruTooltip(String(localized: "List settings…"))
              }
              .padding(12)
              .frame(width: 240)
            }

            Spacer()
          }
          .padding(.top, 4)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 20)
        .frame(maxWidth: 780, alignment: .leading)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private var metricsSection: some View {
      VStack(alignment: .leading, spacing: 12) {
        HStack(alignment: .firstTextBaseline, spacing: 32) {
          if summary.totalCount > 0 {
            VStack(alignment: .leading, spacing: 2) {
              Text("Completed")
                .font(.caption)
                .foregroundStyle(.secondary)
              Text("\(summary.completedCount) / \(summary.totalCount)")
                .font(.title2.weight(.semibold).monospacedDigit())
            }
            VStack(alignment: .leading, spacing: 2) {
              Text("Open tasks")
                .font(.caption)
                .foregroundStyle(.secondary)
              Text("\(summary.openCount)")
                .font(.title2.weight(.semibold).monospacedDigit())
            }
          }
          if let target = plan.target {
            VStack(alignment: .leading, spacing: 2) {
              Text("Target")
                .font(.caption)
                .foregroundStyle(.secondary)
              Text(target, format: .dateTime.month(.abbreviated).day())
                .font(.title2.weight(.semibold))
            }
          } else if let derivedTarget = summary.derivedTarget {
            VStack(alignment: .leading, spacing: 2) {
              Text("Latest scheduled")
                .font(.caption)
                .foregroundStyle(.secondary)
              Text(derivedTarget, format: .dateTime.month(.abbreviated).day())
                .font(.title3.weight(.medium))
                .foregroundStyle(.secondary)
            }
          }
          Spacer()
        }

        if let progress = summary.progress {
          ProgressView(value: progress)
            .tint(Kind.tasks.tint)
            .frame(maxWidth: 420)
        }

        if !summary.childHealthCounts.isEmpty {
          HStack(spacing: 12) {
            ForEach(ProjectPlan.healths, id: \.self) { key in
              if let count = summary.childHealthCounts[key], count > 0 {
                HStack(spacing: 5) {
                  Circle()
                    .fill(key == "Off track" ? HaruColors.statusOverdue
                      : key == "At risk" ? HaruColors.statusWaiting : Kind.tasks.tint)
                    .frame(width: 6, height: 6)
                  Text("\(count) \(key.lowercased())")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
              }
            }
          }
        }
      }
    }

    @ViewBuilder
    private var sublistsSection: some View {
      VStack(alignment: .leading, spacing: 8) {
        Text("Sublists")
          .font(.callout.weight(.semibold))
        VStack(alignment: .leading, spacing: 2) {
          ForEach(immediateChildren) { child in
            let childSummary = w.listSummary(for: child.id, includeDescendants: true)
            Button {
              w.browse(group: child.id)
            } label: {
              HStack(spacing: 10) {
                Image(systemName: child.listIconName)
                  .font(.system(size: 13))
                  .foregroundStyle(child.listTintColor)
                  .frame(width: 18)
                Text(child.name)
                  .font(.callout)
                  .foregroundStyle(.primary)
                  .lineLimit(1)
                Spacer()
                if let health = child.planning?.health {
                  Circle()
                    .fill(
                      health == "Off track" ? HaruColors.statusOverdue
                        : health == "At risk" ? HaruColors.statusWaiting : Kind.tasks.tint
                    )
                    .frame(width: 6, height: 6)
                    .haruTooltip(health)
                }
                if let progress = childSummary.progress {
                  ProgressView(value: progress).tint(Kind.tasks.tint).frame(maxWidth: 96)
                  Text("\(childSummary.completedCount)/\(childSummary.totalCount)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
              }
              .padding(.vertical, 6)
              .padding(.horizontal, 8)
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .haruTooltip(child.name)
          }
        }
      }
    }

    @ViewBuilder
    private var milestonesSection: some View {
      VStack(alignment: .leading, spacing: 8) {
        Text("Milestones")
          .font(.callout.weight(.semibold))
        VStack(alignment: .leading, spacing: 4) {
          ForEach(plan.milestones) { milestone in
            let counts = w.plan.milestones?[milestone.id]
            HStack(spacing: 8) {
              Image(systemName: "diamond")
                .font(.caption)
                .foregroundStyle(Kind.tasks.tint)
              Text(milestone.name)
                .font(.callout)
              Spacer()
              if let counts, counts.count == 2, counts[1] > 0 {
                Text("\(counts[0])/\(counts[1])")
                  .font(.caption.monospacedDigit())
                  .foregroundStyle(.secondary)
              }
              if let target = milestone.target {
                Text(target, format: .dateTime.month(.abbreviated).day())
                  .font(.caption)
                  .foregroundStyle(.secondary)
              }
              Button {
                updatePlan { $0.milestones.removeAll { $0.id == milestone.id } }
              } label: {
                Image(systemName: "xmark")
                  .font(.caption2)
                  .foregroundStyle(.tertiary)
              }
              .buttonStyle(.plain)
              .haruTooltip(String(localized: "Remove milestone \(milestone.name)"))
              .accessibilityLabel("Remove milestone \(milestone.name)")
            }
            .padding(.vertical, 4)
          }

          if addingMilestone {
            HStack(spacing: 8) {
              HaruTextField(
                title: "Milestone name",
                text: $newMilestoneName,
                placeholder: "Milestone name",
                variant: .subtle,
                scale: .compact,
                onSubmit: { commitMilestone() }
              )
              Toggle("Date", isOn: $newMilestoneHasTarget)
                .toggleStyle(.haruCheckbox)
                .fixedSize()
              if newMilestoneHasTarget {
                HaruDatePicker(
                  label: "Milestone date",
                  date: newMilestoneTarget,
                  variant: .subtle,
                  scale: .compact,
                  popoverID: "overview-new-milestone-date"
                ) { newMilestoneTarget = $0 }
              }
              HaruButton("Add") { commitMilestone() }
                .buttonStyle(.haru(.primary, scale: .compact))
                .disabled(newMilestoneName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
              HaruButton("Cancel") { addingMilestone = false }
                .buttonStyle(.haru(.ghost, scale: .compact))
            }
            .padding(.top, 4)
            .haruDomainTheme(.tasks)
            .haruPresentationScope()
          }
        }
      }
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

    @ViewBuilder
    private var estimatesSection: some View {
      VStack(alignment: .leading, spacing: 6) {
        Text("Estimates")
          .font(.callout.weight(.semibold))
        HStack(spacing: 20) {
          if summary.estimatedOpenCount > 0 {
            let hours = summary.openDuration / 60
            let mins = summary.openDuration % 60
            let formatted = hours > 0 ? "\(hours)h \(mins)m" : "\(mins)m"
            VStack(alignment: .leading, spacing: 2) {
              Text("Open duration")
                .font(.caption)
                .foregroundStyle(.secondary)
              Text(formatted)
                .font(.callout.weight(.medium).monospacedDigit())
            }
          }
          if summary.openEffort > 0 || summary.completedEffort > 0 {
            VStack(alignment: .leading, spacing: 2) {
              Text("Effort")
                .font(.caption)
                .foregroundStyle(.secondary)
              Text("\(summary.completedEffort) / \(summary.completedEffort + summary.openEffort) pts")
                .font(.callout.weight(.medium).monospacedDigit())
            }
          }
          if summary.unestimatedOpenCount > 0 {
            VStack(alignment: .leading, spacing: 2) {
              Text("Unestimated")
                .font(.caption)
                .foregroundStyle(.secondary)
              Text("\(summary.unestimatedOpenCount) open")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
            }
          }
        }
      }
    }

    @ViewBuilder
    private func activitySection(_ activity: [WeeklyActivity]) -> some View {
      let selected = activity.first { bucket in
        guard let activityDate else { return false }
        return Calendar.current.isDate(bucket.weekStart, equalTo: activityDate, toGranularity: .weekOfYear)
      }
      VStack(alignment: .leading, spacing: 8) {
        Text("Activity")
          .font(.callout.weight(.semibold))
        HStack {
          if let selected {
            Text("Week of \(selected.weekStart, format: .dateTime.month().day()) · \(selected.completed) completed")
          } else {
            Text("Tasks completed over the last eight weeks")
          }
        }.font(.caption).foregroundStyle(.secondary)
        Chart(activity) { bucket in
          BarMark(
            x: .value("Week", bucket.weekStart, unit: .weekOfYear),
            y: .value("Completed", bucket.completed)
          )
          .foregroundStyle(Kind.tasks.tint.opacity(selected == nil || selected?.id == bucket.id ? 0.85 : 0.3))
          .cornerRadius(3)
        }
        .chartXSelection(value: $activityDate)
        .chartXAxis {
          AxisMarks(values: .stride(by: .weekOfYear, count: 2)) {
            AxisValueLabel(format: .dateTime.month(.abbreviated).day())
          }
        }
        .frame(height: 110)
        .frame(maxWidth: 460)
      }
    }

    @ViewBuilder
    private var dependenciesSection: some View {
      VStack(alignment: .leading, spacing: 6) {
        Text("Dependencies")
          .font(.callout.weight(.semibold))
        ForEach(dependencyLists) { dep in
          HStack(spacing: 8) {
            Image(systemName: dep.listIconName)
              .font(.caption)
              .foregroundStyle(dep.listTintColor)
            HaruButton(verbatim: dep.name) {
              w.browse(group: dep.id)
            }
            .buttonStyle(.plain)
            .font(.callout)
            Spacer()
            Button {
              updatePlan { $0.requires.removeAll { $0 == dep.id } }
            } label: {
              Image(systemName: "xmark")
                .font(.caption2)
                .foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
            .haruTooltip(String(localized: "Remove dependency"))
          }
          .padding(.vertical, 3)
        }
      }
    }

    @ViewBuilder
    private var linkedNoteSection: some View {
      VStack(alignment: .leading, spacing: 6) {
        Text("Linked notes")
          .font(.callout.weight(.semibold))
        HStack(spacing: 8) {
          Image(systemName: "doc.text")
            .font(.caption)
            .foregroundStyle(.secondary)
          Text(plan.note)
            .font(.callout)
            .foregroundStyle(.primary)
        }
      }
    }
  }

  /// Modal wrapper kept for legacy sheet bindings; renders the unified `ProjectOverviewCanvas`.
  struct ProjectOverview: View {
    @ObservedObject var w: TaskList
    let project: CollectionRecord
    let plan: ProjectPlan
    @Environment(\.dismiss) private var dismiss

    var body: some View {
      VStack(spacing: 0) {
        HStack {
          Image(systemName: project.listIconName)
            .foregroundStyle(project.listTintColor)
          Text(project.name)
            .font(.headline)
          Spacer()
          HaruButton("Done") { dismiss() }
            .buttonStyle(.borderedProminent)
            .tint(Kind.tasks.tint)
            .controlSize(.small)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        Divider().opacity(0.45)
        ProjectOverviewCanvas(w: w, project: project)
      }
      #if os(macOS)
        .frame(minWidth: 520, minHeight: 460)
      #endif
    }
  }
#endif

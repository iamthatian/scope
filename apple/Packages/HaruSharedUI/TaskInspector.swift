#if TASKS
  import SwiftUI

  private typealias InspectorState<T> = SwiftUI.State<T>

  @MainActor func propertyRow<Content: View>(
    _ label: String,
    icon: String,
    iconColor: Color = .secondary,
    @ViewBuilder content: () -> Content
  ) -> some View {
    HStack(alignment: .center, spacing: 8) {
      if !["Status", "Priority", "Project", "Labels"].contains(label) {
        HStack(spacing: 6) {
          Image(systemName: icon)
            .font(.system(size: 11.5))
            .foregroundStyle(iconColor)
            .frame(width: 14)
          Text(label)
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        .frame(width: 76, alignment: .leading)
      }
      content()
      Spacer(minLength: 0)
    }
    .frame(minHeight: HaruMetrics.controlHeight)
    .contentShape(Rectangle())
  }

  #if os(macOS)
    // The last child is the visible panel. Keep the editor's original size
    // proposal while the selection summary is visible, avoiding a second
    // layout of every property and a reset of its scroll position.
    private struct InspectorPanels: Layout {
      func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.last?.sizeThatFits(proposal) ?? .zero
      }

      func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for view in subviews {
          view.place(at: bounds.origin, anchor: .topLeading, proposal: proposal)
        }
      }
    }

    private struct InspectorEditor: View, Equatable {
      let w: TaskList
      let row: Todo
      static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.w === rhs.w && lhs.row == rhs.row
      }
      var body: some View { TaskPropertiesInspector(w: w, row: row) }
    }
  #endif

  /// Contextual Details sidebar content derived from the single authoritative `w.contextualSelection`.
  struct TaskDetailsSidebarContent: View {
    @ObservedObject var w: TaskList

    #if os(macOS)
      @InspectorState private var lastSingle: UUID?
      @StateObject private var presentations = HaruPresentationCoordinator()

      // Only reuse the same task during a single → multiple → single transition.
      // Never leave a popover attached to an inactive property editor.
      private func editorID(_ selection: TaskList.ContextualSelection) -> UUID? {
        switch selection {
        case .task(let id): return id
        case .tasks(let ids):
          guard w.selecting, let lastSingle, ids.contains(lastSingle),
            presentations.activePeerID == nil else { return nil }
          return lastSingle
        default: return nil
        }
      }
    #endif

    var body: some View {
      let selection = w.contextualSelection
      #if os(macOS)
        let id = editorID(selection)
        let active = id.map { selection == .task($0) } ?? false
        InspectorPanels {
          if let id, let row = w.item(id) {
            InspectorEditor(w: w, row: row)
              .equatable()
              .id(id)
              .opacity(active ? 1 : 0)
              .allowsHitTesting(active)
              .accessibilityHidden(!active)
          }
          if !active { details(selection) }
        }
        .onChange(of: selection, initial: true) {
          if lastSingle != id { lastSingle = id }
          if !active { presentations.closeAll() }
        }
        .haruDomainTheme(.tasks)
        .environment(\.haruPresentationCoordinator, presentations)
      #else
        details(selection)
          .haruDomainTheme(.tasks)
          .haruPresentationScope()
      #endif
    }

    @ViewBuilder private func details(_ selection: TaskList.ContextualSelection) -> some View {
      switch selection {
      case .habit:
        if let habit = w.selectedHabit { HabitInspector(w: w, record: habit).id(habit.id) }
      case .task(let id):
        if let row = w.item(id) {
          TaskPropertiesInspector(w: w, row: row)
            .id(row.id)
        } else {
          minimalEmptyState
        }
      case .tasks(let ids):
        minimalSelectionState(count: ids.count)
      case .project(let projectID):
        if let project = w.catalog.records.first(where: { $0.id == projectID }) {
          ProjectPropertiesInspector(w: w, project: project)
            .id(project.id)
        } else {
          minimalEmptyState
        }
      case .none:
        minimalEmptyState
      }
    }

    private var minimalEmptyState: some View {
      VStack(spacing: 8) {
        Image(systemName: "slider.horizontal.3")
          .font(.system(size: 22, weight: .light))
          .foregroundStyle(.tertiary)
        Text("No task selected")
          .font(.callout.weight(.medium))
          .foregroundStyle(.secondary)
        Text("Select a task to inspect its properties.")
          .font(.caption)
          .foregroundStyle(.tertiary)
          .multilineTextAlignment(.center)
      }
      .frame(maxWidth: .infinity)
      .padding(20)
    }

    private func minimalSelectionState(count: Int) -> some View {
      VStack(spacing: 10) {
        Text("\(count) tasks selected")
          .font(.callout.weight(.semibold))
          .foregroundStyle(.primary)
        Text("Use the selection bar to edit selected tasks.")
          .font(.caption)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
        HaruButton("Done") { w.endSelection() }
          .buttonStyle(.haru(.secondary, scale: .compact))
          .padding(.top, 2)
      }
      .frame(maxWidth: .infinity)
      .padding(20)
    }
  }

  struct TaskCreatedDate: View {
    let date: Date?
    var compact = false

    var body: some View {
      if let date {
        let short = compact && Calendar.current.isDate(date, equalTo: .now, toGranularity: .year)
        let day = short ? date.formatted(.dateTime.month().day()) : date.formatted(date: .abbreviated, time: .omitted)
        Text("Created \(day)")
          .font(.caption)
          .foregroundStyle(.secondary)
          .taskHoverTip(date.formatted(date: .long, time: .shortened))
      }
    }
  }

  /// Pure contextual property inspector shared between macOS Details sidebar and iOS Properties sheet.
  /// Contains only task properties — never title, description, attachments, subtasks, or comments.
  struct TaskPropertiesInspector: View {
    @ObservedObject var w: TaskList
    let row: Todo

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @InspectorState private var contentHeight: CGFloat?
    @InspectorState private var showTagPicker = false
    @InspectorState private var showReminderPicker = false
    @InspectorState private var showSectionEditor = false
    @InspectorState private var pendingRelationshipTool: TaskTool?
    @InspectorState private var pendingPropertyChoice: PendingPropertyChoice?
    @InspectorState private var showSeparateDates = false
    @InspectorState private var inlineRelationshipTool: TaskTool?
    @InspectorState private var showAddProperty = false
    @InspectorState private var sectionDraft = ""
    @AppStorage("taskDefaultEarlyAlert") private var defaultEarlyAlert = 0

    private enum PendingPropertyChoice {
      case estimate, effort, milestone
    }


    private var isCompleted: Bool { row.completed != nil }
    private var isCanceled: Bool { row.canceled != nil }
    private var stage: Stage { w.stage(row) }
    private var stages: [Stage] { w.availableStages(for: row) }

    private var assignedTags: [CollectionRecord] {
      guard let ids = row.tagIDs, !ids.isEmpty else { return [] }
      let byID = Dictionary(uniqueKeysWithValues: w.catalog.groups(.tag).map { ($0.id, $0) })
      return ids.compactMap { byID[$0] }
    }

    private var priorityLabel: String {
      switch row.priority {
      case 3: "High"
      case 2: "Medium"
      case 1: "Low"
      default: "None"
      }
    }

    private var priorityColor: Color {
      switch row.priority {
      case 3: HaruColors.priorityHigh
      case 2: HaruColors.priorityMedium
      case 1: HaruColors.priorityLow
      default: .secondary
      }
    }

    private var projectLabel: String {
      row.collectionID.map { w.catalog.label($0) } ?? "Inbox"
    }

    private var tomorrow: Date {
      Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date()
    }

    private var nextWeek: Date {
      Calendar.current.date(byAdding: .day, value: 7, to: Date()) ?? Date()
    }

    private func formatDay(_ date: Date) -> String {
      let cal = Calendar.current
      if cal.isDateInToday(date) { return "Today" }
      if cal.isDateInTomorrow(date) { return "Tomorrow" }
      if cal.isDateInYesterday(date) { return "Yesterday" }
      if cal.isDate(date, equalTo: Date(), toGranularity: .year) {
        return date.formatted(.dateTime.month(.abbreviated).day())
      }
      return date.formatted(.dateTime.month(.abbreviated).day().year())
    }

    private var repeatLabel: String {
      guard let rule = row.recurrence else { return "Never" }
      let n = max(1, rule.interval)
      switch rule.unit {
      case "day": return n == 1 ? "Daily" : "Every \(n) days"
      case "week": return n == 1 ? "Weekly" : "Every \(n) weeks"
      case "weekdays": return "Selected days"
      case "month": return n == 1 ? "Monthly" : "Every \(n) months"
      case "lastWeekday": return "Monthly"
      case "year": return n == 1 ? "Yearly" : "Every \(n) years"
      default: return "Repeating"
      }
    }

    private var reminderLabel: String {
      guard let at = row.reminder else { return "None" }
      let cal = Calendar.current
      if cal.isDateInToday(at) {
        return "Today, " + at.formatted(date: .omitted, time: .shortened)
      }
      if cal.isDateInTomorrow(at) {
        return "Tomorrow, " + at.formatted(date: .omitted, time: .shortened)
      }
      return at.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }

    private var effortScale: [Int] {
      let base = w.effectiveScale(for: row) == "Fibonacci" ? [1, 2, 3, 5, 8, 13] : [1, 2, 3, 4, 5]
      return Array(Set(base + [row.effort].compactMap { $0 })).sorted()
    }

    private var projectMilestones: [Milestone] {
      w.project(row)?.milestones ?? []
    }

    private var hasOptionalProperties: Bool {
      row.start != nil || row.waiting == true || row.duration != nil || row.effort != nil
        || (row.section?.isEmpty == false) || row.milestoneID != nil || row.milestone == true
        || row.placeAlert != nil || (row.githubURL?.isEmpty == false)
    }

    var body: some View {
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          if row.trashed {
            HStack(spacing: 8) {
              Text("In Trash")
                .font(HaruTypography.supporting.weight(.medium))
                .foregroundStyle(HaruColors.textSecondary)
              Spacer()
              HaruButton("Restore") { w.trash(row) }
                .buttonStyle(.haru(.primary, scale: .compact))
            }
            .padding(.bottom, 12)
          }

          // Core properties
          VStack(alignment: .leading, spacing: 2) {
            if w.hasWorkflow(for: row) {
              propertyRow("Status", icon: isCanceled ? "xmark.circle" : isCompleted ? "checkmark.circle.fill" : stage.symbol, iconColor: isCanceled ? HaruColors.statusNeutral : isCompleted ? Kind.tasks.tint : stage.tint) {
                let stageOptions: [HaruSelectionOption<String>] = stages.map { option in
                  HaruSelectionOption(
                    id: option.id,
                    title: option.name,
                    systemImage: option.symbol,
                    color: option.tint
                  )
                } + (isCanceled ? [HaruSelectionOption(id: "__reopen__", title: "Reopen", systemImage: "arrow.uturn.backward", color: Kind.tasks.tint)] : [])
                HaruSelect(
                  label: "Status",
                  selection: stage.id,
                  options: stageOptions,
                  placeholder: isCanceled ? "Canceled" : isCompleted ? "Done" : stage.name,
                  popoverID: "task-status-\(row.id)"
                ) { selectedID in
                  if selectedID == "__reopen__" {
                    _ = w.change([row], "restore")
                  } else if let option = stages.first(where: { $0.id == selectedID }) {
                    _ = w.change([row], "stage", .stage(option))
                  }
                }
              }
            }

            propertyRow("Priority", icon: row.priority != nil ? "flag.fill" : "flag", iconColor: priorityColor) {
              let priorityOptions: [HaruSelectionOption<Int>] = [
                .init(id: 0, title: "None", taskPriorityGlyph: TaskPriorityGlyph.none, color: HaruColors.statusNeutral),
                .init(id: 3, title: "High", taskPriorityGlyph: .high, color: HaruColors.priorityHigh),
                .init(id: 2, title: "Medium", taskPriorityGlyph: .medium, color: HaruColors.priorityMedium),
                .init(id: 1, title: "Low", taskPriorityGlyph: .low, color: HaruColors.priorityLow),
              ]
              HaruSelect(
                label: "Priority",
                selection: row.priority,
                options: priorityOptions,
                placeholder: "Set priority",
                popoverID: "task-priority-\(row.id)"
              ) { level in
                if level == 0 {
                  w.change([row], "priority")
                } else {
                  w.change([row], "priority", .number(level))
                }
              }
            }

            propertyRow("Project", icon: row.collectionID == nil ? "tray" : "folder", iconColor: HaruColors.textSecondary) {
              let projectOptions = w.destinationOptions()
              HaruReferencePicker(
                label: "Project",
                selection: row.collectionID ?? "__inbox__",
                options: projectOptions,
                placeholder: "Inbox",
                searchPlaceholder: "Search projects…",
                popoverID: "task-project-\(row.id)"
              ) { chosenID in
                w.assign(row, to: chosenID == "__inbox__" ? nil : chosenID)
              }
            }

            propertyRow("Labels", icon: "tag", iconColor: HaruColors.textSecondary) {
              Button {
                showTagPicker.toggle()
              } label: {
                if assignedTags.isEmpty {
                  Label("Add label", systemImage: "tag")
                    .font(HaruTypography.compactControl)
                    .foregroundStyle(HaruColors.textTertiary)
                    .haruInputChrome(variant: .inline, scale: .compact, isSelected: showTagPicker, horizontalPadding: 7)
                } else {
                  HStack(spacing: 6) {
                    ForEach(assignedTags.prefix(3)) { tag in
                      let tint = TagColor.resolved(tag.color)
                      Text(tag.name)
                        .font(HaruTypography.supporting.weight(.medium))
                        .foregroundStyle(tint ?? HaruColors.textPrimary)
                        .lineLimit(1)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background((tint ?? HaruColors.textSecondary).opacity(0.14),
                          in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                    if assignedTags.count > 3 {
                      Text("+\(assignedTags.count - 3)")
                        .font(HaruTypography.supporting)
                        .foregroundStyle(HaruColors.textSecondary)
                    }
                  }
                  .haruInputChrome(variant: .inline, scale: .compact, isSelected: showTagPicker, horizontalPadding: 7)
                }
              }
              .buttonStyle(.plain)
              .haruTooltip(String(localized: "Edit labels"))
              .haruAnchoredPopover(id: "task-labels-\(row.id)", isPresented: $showTagPicker, edge: .leading) {
                TagPickerPopover(
                  catalog: w.catalog,
                  selectedIDs: Set(row.tagIDs ?? []),
                  tint: Kind.tasks.tint,
                  onToggle: { tag in
                    let applied = row.tagIDs?.contains(tag.id) == true
                    w.organize([row], applied ? "untag" : "tag", name: tag.id)
                  },
                  onCreate: { name in
                    if let created = w.createTag(named: name) {
                      w.organize([row], "tag", name: created.id)
                    }
                  }
                )
              }
            }
          }

          // Schedule properties (unified Date entry point, keeping Planned and Due accessible)
          Text("Schedule")
            .font(HaruTypography.sectionCaption)
            .foregroundStyle(HaruColors.textSecondary)
            .padding(.top, 18)
            .padding(.bottom, 6)

          VStack(alignment: .leading, spacing: 2) {
            let datePresentation = w.taskDatePresentation(for: row)
            let bothDatesSet = row.planned != nil && row.date != nil
            if bothDatesSet || showSeparateDates {
              propertyRow("Planned", icon: "calendar", iconColor: row.planned != nil ? HaruColors.statusActive : HaruColors.textSecondary) {
                HaruDatePicker(
                  label: "Planned date",
                  date: row.planned,
                  placeholder: "Set date",
                  popoverID: "task-planned-\(row.id)",
                  onClear: { _ = w.change([row], "schedule") },
                  onSelect: { date in _ = w.change([row], "schedule", .date(date)) }
                )
              }
              .haruTooltip(
                title: "Planned date",
                description: "When you intend to work on this task.",
                placement: .leading,
                group: "task-inspector"
              )

              propertyRow("Due", icon: "flag.checkered", iconColor: dueColor) {
                HaruDatePicker(
                  label: "Due date",
                  date: row.date,
                  placeholder: "Set due date",
                  popoverID: "task-due-\(row.id)",
                  onClear: { _ = w.change([row], "deadline") },
                  onSelect: { date in _ = w.change([row], "deadline", .date(date)) }
                )
              }
              .haruTooltip(
                title: "Deadline",
                description: "When the task must be completed.",
                placement: .leading,
                group: "task-inspector"
              )
            } else {
              let activeField = datePresentation?.field ?? .planned
              let dateIcon = activeField == .due ? "flag.checkered" : "calendar"
              let dateTint: Color = activeField == .due ? dueColor : (datePresentation != nil ? HaruColors.statusActive : HaruColors.textSecondary)
              propertyRow("Date", icon: dateIcon, iconColor: dateTint) {
                HaruDatePicker(
                  label: "Date",
                  date: datePresentation?.date,
                  placeholder: "Set date",
                  popoverID: "task-date-\(row.id)",
                  onClear: {
                    _ = w.change([row], activeField == .due ? "deadline" : "schedule")
                  },
                  onSelect: { date in
                    _ = w.change([row], activeField == .due ? "deadline" : "schedule", .date(date))
                  }
                )
              }
            }

            if row.reminder != nil || row.alertMinutes?.isEmpty == false || row.snoozedUntil != nil {
              propertyRow("Reminder", icon: row.reminder != nil ? "bell.fill" : "bell", iconColor: row.reminder != nil ? Kind.tasks.tint : HaruColors.textSecondary) {
                Button {
                  showReminderPicker.toggle()
                } label: {
                  HaruSelectionTrigger(
                    accessibilityTitle: "Reminder",
                    valueTitle: reminderLabel,
                    isPlaceholder: row.reminder == nil,
                    showChevron: false
                  )
                }
                .buttonStyle(.plain)
                .haruTooltip(String(localized: "Reminder"))
              }
            }
            if row.recurrence != nil {
              propertyRow("Repeat", icon: "repeat", iconColor: row.recurrence != nil ? Kind.tasks.tint : HaruColors.textSecondary) {
                Button {
                  w.repeatTask = row
                } label: {
                  HaruSelectionTrigger(
                    accessibilityTitle: "Repeat",
                    valueTitle: repeatLabel,
                    isPlaceholder: row.recurrence == nil,
                    showChevron: false
                  )
                }
                .buttonStyle(.plain)
                .haruTooltip(String(localized: "Repeat"))
              }
            }
          }
          .haruAnchoredPopover(id: "task-reminder-\(row.id)", isPresented: $showReminderPicker, edge: .leading) {
            reminderPopover
          }

          // Optional configured properties
          if hasOptionalProperties {
            VStack(alignment: .leading, spacing: 2) {
              if row.waiting == true {
                propertyRow("Waiting", icon: "hourglass", iconColor: HaruColors.statusWaiting) {
                  HStack(spacing: 6) {
                    Text("Waiting")
                      .font(.callout)
                      .foregroundStyle(HaruColors.statusWaiting)
                    Spacer()
                    HaruButton("Clear") {
                      w.binding(row, \.waiting).wrappedValue = nil
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                  }
                }
              }

              if row.start != nil {
                propertyRow("Start", icon: "play", iconColor: HaruColors.textSecondary) {
                  HaruDatePicker(
                    label: "Start date",
                    date: row.start,
                    placeholder: "None",
                    popoverID: "task-start-\(row.id)",
                    onClear: { w.binding(row, \.start).wrappedValue = nil },
                    onSelect: { date in w.binding(row, \.start).wrappedValue = date }
                  )
                }
              }

              if let duration = row.duration {
                propertyRow("Estimate", icon: "clock", iconColor: HaruColors.textSecondary) {
                  HaruDurationField(
                    label: "Estimate",
                    minutes: duration,
                    presets: [15, 30, 45, 60, 90, 120],
                    popoverID: "task-duration-\(row.id)",
                    onClear: { w.binding(row, \.duration).wrappedValue = nil },
                    onCommit: { mins in w.binding(row, \.duration).wrappedValue = mins }
                  )
                }
              }

              if let effort = row.effort {
                propertyRow("Effort", icon: "chart.bar", iconColor: HaruColors.textSecondary) {
                  let effortOptions: [HaruSelectionOption<Int>] =
                    [HaruSelectionOption(id: 0, title: "Clear effort")]
                    + effortScale.map { value in
                      HaruSelectionOption(id: value, title: "\(value) pt")
                    }
                  HaruSelect(
                    label: "Effort",
                    selection: effort,
                    options: effortOptions,
                    popoverID: "task-effort-\(row.id)"
                  ) { chosen in
                    w.binding(row, \.effort).wrappedValue = chosen == 0 ? nil : chosen
                  }
                }
              }

              if let section = row.section, !section.isEmpty {
                propertyRow("Section", icon: "rectangle.split.3x1", iconColor: .secondary) {
                  Button {
                    sectionDraft = section
                    showSectionEditor = true
                  } label: {
                    Text(section)
                      .font(.callout)
                      .foregroundStyle(.primary)
                      .lineLimit(1)
                  }
                  .buttonStyle(.plain)
                  .haruTooltip(section)
                  .haruAnchoredPopover(id: "task-section-\(row.id)", isPresented: $showSectionEditor, edge: .leading) {
                    sectionPopover
                  }
                }
              }

              if row.milestoneID != nil || row.milestone == true {
                propertyRow("Milestone", icon: "diamond", iconColor: Kind.tasks.tint) {
                  if !projectMilestones.isEmpty {
                    let milestoneOptions: [HaruSelectionOption<String?>] =
                      [HaruSelectionOption(id: nil, title: "None")]
                      + projectMilestones.map { milestone in
                        HaruSelectionOption(
                          id: Optional(milestone.id),
                          title: milestone.name,
                          systemImage: "diamond"
                        )
                      }
                    HaruSelect(
                      label: "Milestone",
                      selection: row.milestoneID,
                      options: milestoneOptions,
                      placeholder: "Milestone",
                      variant: .inline,
                      scale: .compact,
                      searchable: milestoneOptions.count > 6,
                      popoverID: "task-milestone-\(row.id)"
                    ) { next in
                      w.binding(row, \.milestoneID).wrappedValue = next
                      if next == nil {
                        w.binding(row, \.milestone).wrappedValue = nil
                      }
                    }
                  } else {
                    HaruButton("Remove milestone") {
                      w.binding(row, \.milestone).wrappedValue = nil
                    }
                    .buttonStyle(.plain)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                  }
                }
              }

              #if os(iOS)
                if row.placeAlert != nil {
                  propertyRow("Location", icon: "location", iconColor: Kind.tasks.tint) {
                    PlaceReminderButton(w: w, row: row)
                  }
                }
              #endif

              if let github = row.githubURL, !github.isEmpty {
                propertyRow("GitHub", icon: "link", iconColor: Kind.tasks.tint) {
                  Button {
                    w.present(.github, [row])
                  } label: {
                    Text(GitHubReference(github)?.label ?? github)
                      .font(.callout)
                      .foregroundStyle(Kind.tasks.tint)
                      .lineLimit(1)
                  }
                  .buttonStyle(.plain)
                  .haruTooltip(GitHubReference(github)?.label ?? github)
                }
              }
            }
          }

          relationshipProperties

          // Add property popover for unconfigured optional properties
          if !row.trashed {
            Divider().opacity(0.45).padding(.vertical, 12)
            Button {
              pendingRelationshipTool = nil
              pendingPropertyChoice = nil
              showAddProperty.toggle()
            } label: {
              HStack(spacing: 6) {
                Image(systemName: "plus")
                  .font(.system(size: 11, weight: .medium))
                Text("Add property")
                  .font(.callout)
              }
              .foregroundStyle(showAddProperty ? Kind.tasks.tint : .secondary)
              .padding(.vertical, 4)
            }
            .buttonStyle(.plain)
            .haruTooltip(String(localized: "Add property"))
            .haruAnchoredPopover(
              id: "task-add-property-\(row.id)",
              isPresented: $showAddProperty
            ) {
              if let tool = pendingRelationshipTool {
                TaskConnectionPicker(w: w, rows: [row], tool: tool) {
                  pendingRelationshipTool = nil
                  showAddProperty = false
                }
              } else if let choice = pendingPropertyChoice {
                VStack(alignment: .leading, spacing: 4) {
                  Button {
                    pendingPropertyChoice = nil
                  } label: {
                    Label("Back", systemImage: "chevron.left")
                      .font(.caption.weight(.medium))
                      .foregroundStyle(.secondary)
                  }
                  .buttonStyle(.plain)
                  .padding(.horizontal, 6)
                  .padding(.bottom, 4)

                  switch choice {
                  case .estimate:
                    ForEach([15, 30, 45, 60, 90, 120], id: \.self) { mins in
                      Button {
                        w.binding(row, \.duration).wrappedValue = mins
                        pendingPropertyChoice = nil
                        showAddProperty = false
                      } label: {
                        Label(formatTaskDuration(mins), systemImage: "clock")
                          .frame(maxWidth: .infinity, alignment: .leading)
                      }
                      .buttonStyle(.haru(.ghost, scale: .compact, expand: true))
                    }
                  case .effort:
                    ForEach(effortScale, id: \.self) { value in
                      Button {
                        w.binding(row, \.effort).wrappedValue = value
                        pendingPropertyChoice = nil
                        showAddProperty = false
                      } label: {
                        Label("\(value) pt", systemImage: "chart.bar")
                          .frame(maxWidth: .infinity, alignment: .leading)
                      }
                      .buttonStyle(.haru(.ghost, scale: .compact, expand: true))
                    }
                  case .milestone:
                    ForEach(projectMilestones) { milestone in
                      Button {
                        w.binding(row, \.milestoneID).wrappedValue = milestone.id
                        pendingPropertyChoice = nil
                        showAddProperty = false
                      } label: {
                        Label(milestone.name, systemImage: "diamond")
                          .frame(maxWidth: .infinity, alignment: .leading)
                      }
                      .buttonStyle(.haru(.ghost, scale: .compact, expand: true))
                    }
                  }
                }
                .padding(10)
                .frame(width: 210)
              } else {
                VStack(alignment: .leading, spacing: 4) {
                  if !(row.planned != nil && row.date != nil) && !showSeparateDates {
                    Button {
                      showSeparateDates = true
                      showAddProperty = false
                    } label: {
                      Label("Separate planned & due dates", systemImage: "flag.checkered")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.haru(.ghost, scale: .compact, expand: true))
                  }
                  if row.reminder == nil {
                    Button {
                      showAddProperty = false
                      showReminderPicker = true
                    } label: {
                      Label("Reminder", systemImage: "bell").frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.haru(.ghost, scale: .compact, expand: true))
                  }
                  if row.recurrence == nil {
                    Button {
                      showAddProperty = false
                      w.repeatTask = row
                    } label: {
                      Label("Repeat", systemImage: "repeat").frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.haru(.ghost, scale: .compact, expand: true))
                  }
                  if row.waiting != true {
                    Button {
                      w.binding(row, \.waiting).wrappedValue = true
                      showAddProperty = false
                    } label: {
                      Label("Waiting", systemImage: "hourglass")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.haru(.ghost, scale: .compact, expand: true))
                    .haruTooltip(String(localized: "Mark task as waiting"))
                  }
                  if row.start == nil {
                    Button {
                      w.binding(row, \.start).wrappedValue = Date()
                      showAddProperty = false
                    } label: {
                      Label("Start date", systemImage: "play")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.haru(.ghost, scale: .compact, expand: true))
                    .haruTooltip(String(localized: "Start date"))
                  }
                  if row.duration == nil {
                    Button {
                      pendingPropertyChoice = .estimate
                    } label: {
                      Label("Estimate", systemImage: "clock")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.haru(.ghost, scale: .compact, expand: true))
                  }
                  if row.effort == nil {
                    Button {
                      pendingPropertyChoice = .effort
                    } label: {
                      Label("Effort", systemImage: "chart.bar")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.haru(.ghost, scale: .compact, expand: true))
                  }
                  if !projectMilestones.isEmpty && row.milestoneID == nil {
                    Button {
                      pendingPropertyChoice = .milestone
                    } label: {
                      Label("Milestone", systemImage: "diamond")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.haru(.ghost, scale: .compact, expand: true))
                  }
                  if row.section == nil || row.section?.isEmpty == true {
                    Button {
                      sectionDraft = row.section ?? ""
                      showAddProperty = false
                      showSectionEditor = true
                    } label: {
                      Label("Section…", systemImage: "rectangle.split.3x1")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.haru(.ghost, scale: .compact, expand: true))
                    .haruTooltip(String(localized: "Section…"))
                  }
                  if row.githubURL == nil || row.githubURL?.isEmpty == true {
                    Button {
                      showAddProperty = false
                      w.present(.github, [row])
                    } label: {
                      Label("GitHub link…", systemImage: "link")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.haru(.ghost, scale: .compact, expand: true))
                    .haruTooltip(String(localized: "GitHub link…"))
                  }

                  Divider().overlay(HaruColors.borderSubtle)
                  Text("Relationships")
                    .font(HaruTypography.sectionCaption)
                    .foregroundStyle(HaruColors.textSecondary)
                    .padding(.horizontal, 4)

                  Button { pendingRelationshipTool = .require } label: {
                    Label("Blocked by", systemImage: "hand.raised")
                      .frame(maxWidth: .infinity, alignment: .leading)
                  }
                  .buttonStyle(.haru(.ghost, scale: .compact, expand: true))

                  Button { pendingRelationshipTool = .blocks } label: {
                    Label("Blocks", systemImage: "exclamationmark.octagon")
                      .frame(maxWidth: .infinity, alignment: .leading)
                  }
                  .buttonStyle(.haru(.ghost, scale: .compact, expand: true))

                  Button { pendingRelationshipTool = .related } label: {
                    Label("Related to", systemImage: "link")
                      .frame(maxWidth: .infinity, alignment: .leading)
                  }
                  .buttonStyle(.haru(.ghost, scale: .compact, expand: true))

                  if row.parentID == nil {
                    Button { pendingRelationshipTool = .parent } label: {
                      Label("Parent task", systemImage: "arrow.up.to.line")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.haru(.ghost, scale: .compact, expand: true))
                  }

                  if row.duplicateOf == nil && row.completed == nil && row.canceled == nil {
                    Button { pendingRelationshipTool = .merge } label: {
                      Label("Duplicate of", systemImage: "doc.on.doc")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.haru(.ghost, scale: .compact, expand: true))
                  }
                }
                .padding(12)
                .frame(width: 236)
              }
            }
            .haruAnchoredPopover(id: "task-section-primary-\(row.id)", isPresented: $showSectionEditor, edge: .leading) {
              sectionPopover
            }
            #if os(iOS)
              if row.placeAlert == nil {
                PlaceReminderButton(w: w, row: row)
                  .font(.callout)
                  .foregroundStyle(.secondary)
                  .padding(.top, 4)
              }
            #endif
          }
          if row.recurrence != nil && !row.trashed && row.completed == nil && row.canceled == nil {
            HaruButton("Track as habit", systemImage: "repeat.circle") { w.trackHabit(row) }
              .padding(.top, 10)
          }
          TaskCreatedDate(date: row.created).padding(.top, 12)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .disabled(row.trashed)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
      }
      .frame(maxHeight: contentHeight, alignment: .top)
      #if os(macOS)
        .onChange(of: showSectionEditor && w.contextualSelection != .task(row.id)) {
          if showSectionEditor && w.contextualSelection != .task(row.id) { showSectionEditor = false }
        }
      #endif
    }

    private var dueColor: Color {
      guard let due = row.date else { return .secondary }
      if !isCompleted && !isCanceled && due < Calendar.current.startOfDay(for: Date()) {
        return HaruColors.statusOverdue
      }
      if !isCompleted && !isCanceled && Calendar.current.isDateInToday(due) {
        return Kind.tasks.tint
      }
      return .primary
    }

    private func formatDuration(_ mins: Int) -> String {
      if mins >= 60 && mins % 60 == 0 {
        let hours = mins / 60
        return hours == 1 ? "1 hr" : "\(hours) hr"
      }
      return "\(mins) min"
    }

    @ViewBuilder
    private func menuItem(_ title: String, selected: Bool) -> some View {
      if selected {
        Label(title, systemImage: "checkmark")
      } else {
        Text(title)
      }
    }

    private var reminderPopover: some View {
      let reminderBinding = w.binding(row, \.reminder)
      let alertsBinding = w.binding(row, \.alertMinutes)
      let snoozeBinding = w.binding(row, \.snoozedUntil)
      return VStack(alignment: .leading, spacing: 12) {
        if let current = row.reminder {
          HaruDatePicker(
            label: "Reminder",
            date: reminderBinding.wrappedValue ?? current,
            includeTime: true,
            variant: .subtle,
            scale: .compact,
            popoverID: "task-reminder-date-\(row.id)",
            onClear: {
              reminderBinding.wrappedValue = nil
              alertsBinding.wrappedValue = nil
              snoozeBinding.wrappedValue = nil
            },
            onSelect: { next in
              reminderBinding.wrappedValue = next
            }
          )

          HaruPropertyRow(label: "Early alerts", labelWidth: 76) {
            let alertOptions: [HaruSelectionOption<Int>] = [5, 10, 15, 30, 60, 120, 1440, 2880].map { minutes in
              HaruSelectionOption(
                id: minutes,
                title: minutes >= 1440
                  ? (minutes == 1440 ? "1 day before" : "2 days before") : "\(minutes) min before"
              )
            }
            HaruMultiSelect(
              label: "Early alerts",
              selectedIDs: Set(row.alertMinutes ?? []),
              options: alertOptions,
              placeholder: "None",
              variant: .subtle,
              scale: .compact,
              searchable: false,
              popoverID: "task-early-alerts-\(row.id)",
              allowNesting: true,
              onToggle: { minutes in
                var values = Set(alertsBinding.wrappedValue ?? [])
                if values.contains(minutes) { values.remove(minutes) } else { values.insert(minutes) }
                alertsBinding.wrappedValue = values.isEmpty ? nil : values.sorted()
              },
              onClear: { alertsBinding.wrappedValue = nil }
            )
          }

          if let until = row.snoozedUntil, until > Date() {
            HaruButton("Cancel snooze (\(until.formatted(date: .omitted, time: .shortened)))") {
              snoozeBinding.wrappedValue = nil
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
          }

          Divider()
          HStack {
            HaruButton("Clear reminder", role: .destructive) {
              reminderBinding.wrappedValue = nil
              alertsBinding.wrappedValue = nil
              snoozeBinding.wrappedValue = nil
              showReminderPicker = false
            }
            .buttonStyle(.plain)
            .font(.callout)
            .foregroundStyle(HaruColors.validationError)
            Spacer()
            HaruButton("Done") { showReminderPicker = false }
              .buttonStyle(.borderedProminent)
              .controlSize(.small)
              .tint(Kind.tasks.tint)
          }
        } else {
          VStack(alignment: .leading, spacing: 6) {
            HaruButton("In 1 hour") {
              setNewReminder(Date().addingTimeInterval(3600))
            }
            if let morning = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow) {
              HaruButton("Tomorrow at 9:00 AM") {
                setNewReminder(morning)
              }
            }
            HaruButton("Custom date & time…") {
              setNewReminder(Date().addingTimeInterval(3600), keepOpen: true)
            }
          }
          .buttonStyle(.plain)
          .font(.callout)
        }
      }
      .padding(12)
      .frame(minWidth: 220)
    }

    private func setNewReminder(_ date: Date, keepOpen: Bool = false) {
      w.binding(row, \.reminder).wrappedValue = date
      if defaultEarlyAlert > 0 && row.alertMinutes == nil {
        w.binding(row, \.alertMinutes).wrappedValue = [defaultEarlyAlert]
      }
      if !keepOpen { showReminderPicker = false }
    }

    private var sectionPopover: some View {
      VStack(alignment: .leading, spacing: 10) {
        HaruTextField(
          title: "Section",
          text: $sectionDraft,
          placeholder: "Section name",
          variant: .subtle,
          scale: .compact,
          showClearButton: true,
          onSubmit: { commitSection() }
        )
        HStack {
          if row.section != nil {
            HaruButton("Clear", role: .destructive) {
              w.binding(row, \.section).wrappedValue = nil
              showSectionEditor = false
            }
            .buttonStyle(.haru(.destructive, scale: .compact))
          }
          Spacer()
          HaruButton("Save") { commitSection() }
            .buttonStyle(.haru(.primary, scale: .compact))
        }
      }
      .padding(12)
      .frame(width: 232)
    }

    private func commitSection() {
      let trimmed = sectionDraft.trimmingCharacters(in: .whitespacesAndNewlines)
      w.binding(row, \.section).wrappedValue = trimmed.isEmpty ? nil : trimmed
      showSectionEditor = false
    }

    private func navigate(to target: Todo) {
      #if os(iOS)
        dismiss()
      #endif
      w.jump(target)
    }

    @ViewBuilder
    private var relationshipProperties: some View {
      let connections = w.inspectorConnections(for: row)
      let blockedByIDs = row.dependencies ?? []
      let blocksIDs = (w.plan.reverse?[row.id.uuidString] ?? []).map(\.uuidString)
      let relatedTasks = connections.filter { other in
        other.duplicateOf != row.id.uuidString
          && (row.links.contains { $0.target == other.ref && $0.relation == .related }
            || other.links.contains { $0.target == row.ref && $0.relation == .related })
      }
      let duplicateTasks = connections.filter { $0.duplicateOf == row.id.uuidString }
      let relatedIDs = Set(relatedTasks.map(\.id))
      let duplicateIDs = Set(duplicateTasks.map(\.id))
      let outboundTaskRefs = connections.filter { other in
        !relatedIDs.contains(other.id) && !duplicateIDs.contains(other.id)
          && row.body.contains(other.referenceText)
      }
      let outboundRefIDs = Set(outboundTaskRefs.map(\.id))
      let inboundBacklinks = connections.filter { other in
        !relatedIDs.contains(other.id) && !duplicateIDs.contains(other.id)
          && !outboundRefIDs.contains(other.id)
      }
      let crossDomainLinks = row.links.filter { $0.target.domain != .tasks }

      let hasAnyRelationship = row.parentID != nil
        || !blockedByIDs.isEmpty
        || !blocksIDs.isEmpty
        || !relatedTasks.isEmpty
        || row.duplicateOf != nil
        || !duplicateTasks.isEmpty
        || !outboundTaskRefs.isEmpty
        || !crossDomainLinks.isEmpty
        || !inboundBacklinks.isEmpty

      if hasAnyRelationship {
        VStack(alignment: .leading, spacing: 6) {
          if let parentID = row.parentID {
            relationshipPropertyBlock(
              label: "Parent task",
              icon: "arrow.up.to.line",
              addTool: nil
            ) {
              relationshipTaskItem(
                key: parentID,
                identity: "parent-\(parentID)",
                statusBadge: nil,
                isResolved: false
              ) {
                w.change([row], "parent")
              }
            }
          }

          if !blockedByIDs.isEmpty {
            relationshipPropertyBlock(
              label: "Blocked by",
              icon: "hand.raised",
              count: blockedByIDs.count,
              addTool: .require
            ) {
              ForEach(blockedByIDs, id: \.self) { id in
                let blocker = w.item(UUID(uuidString: id))
                let isCycle = w.plan.dependencyConflicts?[row.id.uuidString]?.contains(id) == true
                let isResolved = blocker?.completed != nil
                relationshipTaskItem(
                  key: id,
                  identity: "blockedBy-\(id)",
                  statusBadge: isCycle ? "Cycle" : isResolved ? "Resolved" : nil,
                  isResolved: isResolved
                ) {
                  if let blocker { w.change([row], "release", .project(blocker.id.uuidString)) }
                }
              }
            }
          }

          if !blocksIDs.isEmpty {
            relationshipPropertyBlock(
              label: "Blocks",
              icon: "exclamationmark.octagon",
              count: blocksIDs.count,
              addTool: .blocks
            ) {
              ForEach(blocksIDs, id: \.self) { id in
                let dependent = w.item(UUID(uuidString: id))
                let isUnblocked = row.completed != nil
                relationshipTaskItem(
                  key: id,
                  identity: "blocks-\(id)",
                  statusBadge: isUnblocked ? "Resolved" : nil,
                  isResolved: isUnblocked
                ) {
                  if let dependent { w.change([dependent], "release", .project(row.id.uuidString)) }
                }
              }
            }
          }

          if !relatedTasks.isEmpty {
            relationshipPropertyBlock(
              label: "Related to",
              icon: "link",
              count: relatedTasks.count,
              addTool: .related
            ) {
              ForEach(relatedTasks) { other in
                let direct = relatedLink(for: other)
                relationshipTaskItem(
                  key: other.id.uuidString,
                  identity: "related-\(other.id.uuidString)",
                  statusBadge: nil,
                  isResolved: false,
                  onRemove: direct.map { link in
                    {
                      w.organize([link.target == row.ref ? other : row], "unlink", name: link.id.uuidString)
                    }
                  }
                )
              }
            }
          }

          if let dupID = row.duplicateOf {
            relationshipPropertyBlock(
              label: "Duplicate of",
              icon: "doc.on.doc",
              addTool: nil
            ) {
              relationshipTaskItem(
                key: dupID,
                identity: "duplicateOf-\(dupID)",
                statusBadge: nil,
                isResolved: false,
                onRemove: nil
              )
            }
          }

          if !duplicateTasks.isEmpty {
            relationshipPropertyBlock(
              label: "Duplicates",
              icon: "doc.on.doc",
              count: duplicateTasks.count,
              addTool: nil
            ) {
              ForEach(duplicateTasks) { dup in
                relationshipTaskItem(
                  key: dup.id.uuidString,
                  identity: "duplicate-\(dup.id.uuidString)",
                  statusBadge: nil,
                  isResolved: false,
                  onRemove: nil
                )
              }
            }
          }

          if !outboundTaskRefs.isEmpty || !crossDomainLinks.isEmpty {
            let totalRefs = outboundTaskRefs.count + crossDomainLinks.count
            relationshipPropertyBlock(
              label: "References",
              icon: "arrow.up.right.square",
              count: totalRefs,
              addTool: nil
            ) {
              ForEach(outboundTaskRefs) { other in
                relationshipTaskItem(
                  key: other.id.uuidString,
                  identity: "ref-task-\(other.id.uuidString)",
                  statusBadge: nil,
                  isResolved: false,
                  onRemove: nil
                )
              }
              ForEach(crossDomainLinks) { link in
                crossDomainReferenceItem(link)
              }
            }
          }

          if !inboundBacklinks.isEmpty {
            relationshipPropertyBlock(
              label: "Referenced by",
              icon: "arrow.down.left.square",
              count: inboundBacklinks.count,
              addTool: nil
            ) {
              ForEach(inboundBacklinks) { other in
                relationshipTaskItem(
                  key: other.id.uuidString,
                  identity: "refby-\(other.id.uuidString)",
                  statusBadge: nil,
                  isResolved: false,
                  onRemove: nil
                )
              }
            }
          }
        }
        .padding(.top, 10)
      }
    }

    @ViewBuilder
    private func relationshipPropertyBlock<Content: View>(
      label: String,
      icon: String,
      count: Int? = nil,
      addTool: TaskTool?,
      @ViewBuilder content: () -> Content
    ) -> some View {
      let headerID = "rel-header-\(row.id)-\(label)"
      VStack(alignment: .leading, spacing: 3) {
        HaruHoverRow(id: headerID) { hovering in
          HStack(spacing: 6) {
            Image(systemName: icon)
              .font(.system(size: 11.5))
              .foregroundStyle(.secondary)
              .frame(width: 14)
            Text(label)
              .font(.callout)
              .foregroundStyle(.secondary)
              .lineLimit(1)
            if let count, count > 1 {
              Text("\(count)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
            if let addTool, !row.trashed {
              let isPresented = Binding(
                get: { inlineRelationshipTool == addTool },
                set: { if !$0 && inlineRelationshipTool == addTool { inlineRelationshipTool = nil } }
              )
              Button {
                inlineRelationshipTool = addTool
              } label: {
                Image(systemName: "plus")
                  .font(.system(size: 11, weight: .medium))
                  .foregroundStyle(.secondary)
                  .frame(width: 20, height: 20)
                  .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              .haruTooltip("Add \(label.lowercased())")
              .accessibilityLabel("Add \(label.lowercased())")
              #if os(macOS)
              .opacity(hovering || inlineRelationshipTool == addTool || voiceOver ? 1 : 0)
              .allowsHitTesting(hovering || inlineRelationshipTool == addTool || voiceOver)
              #endif
              .haruAnchoredPopover(
                id: "task-rel-add-\(row.id)-\(addTool.rawValue)",
                isPresented: isPresented,
                edge: .leading
              ) {
                TaskConnectionPicker(w: w, rows: [row], tool: addTool) {
                  inlineRelationshipTool = nil
                }
              }
            }
          }
          .frame(minHeight: 22)
          .contentShape(Rectangle())
        }

        VStack(alignment: .leading, spacing: 2) {
          content()
        }
        .padding(.leading, 20)
      }
    }

    @ViewBuilder
    private func relationshipTaskItem(
      key: String,
      identity: String,
      statusBadge: String?,
      isResolved: Bool,
      onRemove: (() -> Void)?
    ) -> some View {
      let task = w.item(UUID(uuidString: key))
      HaruHoverRow(id: "\(row.id)-\(identity)") { hovering in
        HStack(spacing: 6) {
          Button {
            if let task { navigate(to: task) }
          } label: {
            HStack(spacing: 5) {
              if let task {
                Image(systemName: task.completed != nil ? "checkmark.circle.fill" : w.stage(task).symbol)
                  .font(.system(size: 11))
                  .foregroundStyle(task.completed != nil ? Kind.tasks.tint : w.stage(task).tint)
              }
              Text(verbatim: task?.name ?? "Unavailable")
                .font(.callout)
                .strikethrough(isResolved)
                .foregroundStyle(isResolved || task == nil ? .secondary : .primary)
                .lineLimit(1)
                .truncationMode(.tail)
            }
          }
          .buttonStyle(.plain)
          .disabled(task == nil)

          if let statusBadge {
            Text(statusBadge)
              .font(.caption2)
              .foregroundStyle(statusBadge == "Cycle" ? HaruColors.statusOverdue : .secondary)
              .padding(.horizontal, 5)
              .padding(.vertical, 1)
              .background(HaruColors.surfaceSelected, in: Capsule())
          }

          Spacer(minLength: 0)

          if let onRemove, !row.trashed {
            Button(action: onRemove) {
              Image(systemName: "xmark")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .haruTooltip("Remove")
            .accessibilityLabel("Remove \(task?.name ?? "relationship")")
            #if os(macOS)
            .opacity(hovering || voiceOver ? 1 : 0)
            .allowsHitTesting(hovering || voiceOver)
            #endif
          }
        }
        .frame(minHeight: 24)
        .contentShape(Rectangle())
      }
      .haruContextMenu {
        if let task {
          HaruButton("Open") { navigate(to: task) }
          HaruButton("View connections") { w.showGraph(task.id) }
        }
        if let onRemove, !row.trashed {
          HaruButton("Remove", role: .destructive, action: onRemove)
        }
      }
    }

    private func relatedLink(for other: Todo) -> EntityLink? {
      if let link = row.links.first(where: { $0.target == other.ref && $0.relation == .related }) {
        return link
      }
      return other.links.first(where: { $0.target == row.ref && $0.relation == .related })
    }

    @ViewBuilder
    private func crossDomainReferenceItem(_ link: EntityLink) -> some View {
      let kind = link.target.domain
      let icon = kind == .notes ? "doc.text" : kind == .journal ? "book.closed" : "arrow.up.right"
      let title = "Haru " + kind.rawValue
      HaruHoverRow(id: "\(row.id)-cross-\(link.id.uuidString)") { hovering in
        HStack(spacing: 6) {
          Button {
            #if os(macOS)
              w.follow(link.target)
            #endif
          } label: {
            HStack(spacing: 5) {
              Image(systemName: icon)
                .font(.system(size: 11))
                .foregroundStyle(kind.tint)
              Text(title)
                .font(.callout)
                .foregroundStyle(.primary)
                .lineLimit(1)
            }
          }
          .buttonStyle(.plain)
          #if os(macOS)
          .disabled(kind.application == nil)
          #else
          .disabled(true)
          #endif

          Spacer(minLength: 0)

          if !row.trashed {
            Button {
              w.organize([row], "unlink", name: link.id.uuidString)
            } label: {
              Image(systemName: "xmark")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .haruTooltip("Remove reference")
            .accessibilityLabel("Remove reference")
            #if os(macOS)
            .opacity(hovering || voiceOver ? 1 : 0)
            .allowsHitTesting(hovering || voiceOver)
            #endif
          }
        }
        .frame(minHeight: 24)
        .contentShape(Rectangle())
      }
    }
  }

  /// Unified contextual list properties inspector (Section 10).
  /// Shows only core identity rows (Icon & color, Inside) plus any populated
  /// optional planning properties, an `Add property` menu, and `List settings`.
  struct ProjectPropertiesInspector: View {
    @InspectorState private var contentHeight: CGFloat?
    @ObservedObject var w: TaskList
    let project: CollectionRecord

    @InspectorState private var showAppearance = false
    @InspectorState private var showMove = false
    @InspectorState private var editingNote = false
    @InspectorState private var showAddProperty = false
    @InspectorState private var noteDraft = ""

    private let labelWidth: CGFloat = 82
    private var plan: ProjectPlan { project.planning ?? ProjectPlan() }

    private var parentName: String {
      guard let pid = project.parentID, let parent = w.catalog.activeGroup(pid) else {
        return "Root"
      }
      return parent.name
    }

    private func updatePlan(_ mutate: (inout ProjectPlan) -> Void) {
      guard var updated = w.catalog.activeGroup(project.id) ?? Optional(project) else { return }
      var next = updated.planning ?? ProjectPlan()
      mutate(&next)
      updated.planning = next
      _ = w.saveGroup(updated)
    }

    private var hasOptionalPlanning: Bool {
      plan.status != nil || plan.health != nil || (plan.priority ?? 0) > 0
        || plan.start != nil || plan.target != nil
        || !plan.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var hasUnsetOptionalProperties: Bool {
      plan.status == nil || plan.health == nil || (plan.priority ?? 0) == 0
        || plan.start == nil || plan.target == nil
        || plan.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
      ScrollView {
        VStack(alignment: .leading, spacing: 10) {
          Text("Properties")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .textCase(.uppercase)

          // Core list identity rows
          VStack(alignment: .leading, spacing: 2) {
            listRow("Icon & color") {
              Button {
                showAppearance = true
              } label: {
                HStack(spacing: 6) {
                  Image(systemName: project.listIconName)
                    .foregroundStyle(project.listTintColor)
                  Text(project.color?.capitalized ?? "Default")
                    .foregroundStyle(.primary)
                }
                .font(.callout)
              }
              .buttonStyle(.plain)
              .haruTooltip(String(localized: "Edit list appearance"))
            }

            listRow("Inside") {
              Button {
                showMove = true
              } label: {
                Text(parentName)
                  .font(.callout)
                  .foregroundStyle(project.parentID == nil ? .secondary : .primary)
                  .lineLimit(1)
              }
              .buttonStyle(.plain)
              .haruTooltip(parentName)
            }
          }

          if hasOptionalPlanning {
            Divider().overlay(HaruColors.borderSubtle)
            VStack(alignment: .leading, spacing: 2) {
              if let status = plan.status {
                listRow("Status") {
                  let statusOptions: [HaruSelectionOption<String>] =
                    ProjectPlan.statuses.map { value in
                      HaruSelectionOption(
                        id: value,
                        title: value,
                        systemImage: status == value ? plan.statusIcon : "circle",
                        color: status == value ? plan.statusColor : HaruColors.statusNeutral
                      )
                    } + [HaruSelectionOption(id: "__clear__", title: "Clear status")]
                  HaruSelect(
                    label: "Status",
                    selection: status,
                    options: statusOptions,
                    popoverID: "project-status-\(project.id)"
                  ) { chosen in
                    updatePlan { $0.status = chosen == "__clear__" ? nil : chosen }
                  }
                }
              }

              if let health = plan.health {
                listRow("Health") {
                  let healthOptions: [HaruSelectionOption<String>] =
                    ProjectPlan.healths.map { value in
                      let dot: Color =
                        value == "At risk" ? HaruColors.statusWaiting
                        : value == "Off track" ? HaruColors.statusOverdue
                        : HaruColors.statusDone
                      return HaruSelectionOption(id: value, title: value, color: dot)
                    } + [HaruSelectionOption(id: "__clear__", title: "Clear health")]
                  HaruSelect(
                    label: "Health",
                    selection: health,
                    options: healthOptions,
                    popoverID: "project-health-\(project.id)"
                  ) { chosen in
                    updatePlan { $0.health = chosen == "__clear__" ? nil : chosen }
                  }
                }
              }

              if let priority = plan.priority, priority > 0 {
                listRow("Priority") {
                  let priorityOptions: [HaruSelectionOption<Int>] = [
                    .init(id: 3, title: "High", taskPriorityGlyph: .high, color: HaruColors.priorityHigh),
                    .init(id: 2, title: "Medium", taskPriorityGlyph: .medium, color: HaruColors.priorityMedium),
                    .init(id: 1, title: "Low", taskPriorityGlyph: .low, color: HaruColors.priorityLow),
                    .init(id: 0, title: "Clear priority"),
                  ]
                  HaruSelect(
                    label: "Priority",
                    selection: priority,
                    options: priorityOptions,
                    popoverID: "project-priority-\(project.id)"
                  ) { chosen in
                    updatePlan { $0.priority = chosen == 0 ? nil : chosen }
                  }
                }
              }

              if let start = plan.start {
                listRow("Start date") {
                  HaruDatePicker(
                    label: "Start date",
                    date: start,
                    popoverID: "project-start-\(project.id)",
                    onClear: { updatePlan { $0.start = nil } },
                    onSelect: { next in updatePlan { $0.start = next } }
                  )
                }
              }

              if let target = plan.target {
                listRow("Target date") {
                  HaruDatePicker(
                    label: "Target date",
                    date: target,
                    popoverID: "project-target-\(project.id)",
                    onClear: { updatePlan { $0.target = nil } },
                    onSelect: { next in updatePlan { $0.target = next } }
                  )
                }
              }

              if !plan.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || editingNote {
                listRow("Linked note") {
                  HaruInlineEditor(
                    label: "Linked note",
                    value: plan.note,
                    placeholder: "Note reference",
                    font: HaruTypography.compactControl
                  ) { updated in
                    updatePlan { $0.note = updated }
                    editingNote = false
                  }
                }
              }
            }
          }

          if hasUnsetOptionalProperties {
            Divider().opacity(0.4)
            Button {
              showAddProperty.toggle()
            } label: {
              Label("Add property", systemImage: "plus")
                .font(.callout)
                .foregroundStyle(showAddProperty ? Kind.tasks.tint : .secondary)
            }
            .buttonStyle(.plain)
            .haruTooltip(String(localized: "Add property"))
            .haruAnchoredPopover(
              id: "project-add-property-\(project.id)",
              isPresented: $showAddProperty
            ) {
              VStack(alignment: .leading, spacing: 8) {
                if plan.status == nil {
                  HaruPropertyRow(label: "Status", labelWidth: 68) {
                    HaruSelect(
                      label: "Status",
                      selection: plan.status,
                      options: ProjectPlan.statuses.map { HaruSelectionOption(id: Optional($0), title: $0) },
                      placeholder: "Choose…",
                      variant: .subtle,
                      scale: .compact,
                      popoverID: "project-add-status-\(project.id)",
                      expand: true,
                      allowNesting: true
                    ) { value in
                      updatePlan { $0.status = value }
                      showAddProperty = false
                    }
                  }
                }
                if plan.health == nil {
                  HaruPropertyRow(label: "Health", labelWidth: 68) {
                    HaruSelect(
                      label: "Health",
                      selection: plan.health,
                      options: ProjectPlan.healths.map { HaruSelectionOption(id: Optional($0), title: $0) },
                      placeholder: "Choose…",
                      variant: .subtle,
                      scale: .compact,
                      popoverID: "project-add-health-\(project.id)",
                      expand: true,
                      allowNesting: true
                    ) { value in
                      updatePlan { $0.health = value }
                      showAddProperty = false
                    }
                  }
                }
                if (plan.priority ?? 0) == 0 {
                  HaruPropertyRow(label: "Priority", labelWidth: 68) {
                    HaruSelect(
                      label: "Priority",
                      selection: plan.priority,
                      options: (1...3).map { i in
                        HaruSelectionOption(id: Optional(i), title: ProjectPlan.priorityNames[i])
                      },
                      placeholder: "Choose…",
                      variant: .subtle,
                      scale: .compact,
                      popoverID: "project-add-priority-\(project.id)",
                      expand: true,
                      allowNesting: true
                    ) { value in
                      updatePlan { $0.priority = value }
                      showAddProperty = false
                    }
                  }
                }
                if plan.start == nil {
                  Button {
                    updatePlan { $0.start = Date() }
                    showAddProperty = false
                  } label: {
                    Label("Start date", systemImage: "play")
                      .frame(maxWidth: .infinity, alignment: .leading)
                  }
                  .buttonStyle(.haru(.ghost, scale: .compact, expand: true))
                  .haruTooltip(String(localized: "Start date"))
                }
                if plan.target == nil {
                  Button {
                    updatePlan {
                      $0.target = Calendar.current.date(byAdding: .day, value: 14, to: Date()) ?? Date()
                    }
                    showAddProperty = false
                  } label: {
                    Label("Target date", systemImage: "flag.checkered")
                      .frame(maxWidth: .infinity, alignment: .leading)
                  }
                  .buttonStyle(.haru(.ghost, scale: .compact, expand: true))
                  .haruTooltip(String(localized: "Target date"))
                }
                if plan.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                  Button {
                    noteDraft = ""
                    showAddProperty = false
                    editingNote = true
                  } label: {
                    Label("Linked note", systemImage: "doc.text")
                      .frame(maxWidth: .infinity, alignment: .leading)
                  }
                  .buttonStyle(.haru(.ghost, scale: .compact, expand: true))
                  .haruTooltip(String(localized: "Linked note"))
                }
              }
              .padding(12)
              .frame(width: 232)
            }
          }

          Divider().opacity(0.4)
          TaskCreatedDate(date: project.created)

        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
      }
      .frame(maxHeight: contentHeight, alignment: .top)
      .sheet(isPresented: $showAppearance) {
        ListAppearanceSheet(w: w, list: project).haruTooltipHost()
      }
      .sheet(isPresented: $showMove) {
        MoveListSheet(w: w, list: project).haruTooltipHost()
      }
    }

    @ViewBuilder
    private func listRow<Content: View>(
      _ label: String, @ViewBuilder content: @escaping () -> Content
    ) -> some View {
      HaruPropertyRow(label: label, labelWidth: labelWidth, content: content)
    }
  }

  /// Contextual Focus view shared across macOS Focus sidebar and iOS Focus sheet/tab.
  /// Automatically inherits the selected/opened task without any task selector dropdown,
  /// supports independent sessions when nothing or multiple tasks are selected,
  /// and locks the task association when a session starts.
  struct TaskFocusView: View {
    @ObservedObject var w: TaskList
    @AppStorage("taskFocusLength") private var length = 25
    @AppStorage("taskFocusMode") private var modeRaw = TaskList.FocusTimerMode.pomodoro.rawValue
    @InspectorState private var editingDuration = false
    @InspectorState private var showHistory = false

    private var mode: TaskList.FocusTimerMode {
      TaskList.FocusTimerMode(rawValue: modeRaw) ?? .pomodoro
    }

    private var prospectiveTask: Todo? {
      w.prospectiveFocusTarget.flatMap { w.item($0) }
    }

    private struct HistoryEntry: Identifiable {
      let id: String
      let title: String
      let start: Date
      let end: Date
    }

    private var recentSessions: [HistoryEntry] {
      let taskEntries = w.items
        .filter { !$0.trashed }
        .flatMap { task in
          (task.sessions ?? []).enumerated().map { index, session in
            HistoryEntry(
              id: "task-\(task.id.uuidString)-\(index)-\(session.end.timeIntervalSinceReferenceDate)",
              title: task.name,
              start: session.start,
              end: session.end
            )
          }
        }
      let standaloneEntries = w.standaloneFocusHistory.map { record in
        HistoryEntry(
          id: "standalone-\(record.id.uuidString)",
          title: "Independent session",
          start: record.start,
          end: record.end
        )
      }
      return (taskEntries + standaloneEntries).sorted { $0.end > $1.end }
    }

    private var idleTimerText: String {
      if mode == .stopwatch { return "00:00" }
      return String(format: "%02d:00", length)
    }

    var body: some View {
      ScrollView {
        VStack(alignment: .center, spacing: 18) {
          if let active = w.activeFocusTask, let start = active.focusStart {
            activeTaskSessionView(active: active, start: start)
          } else if let standalone = w.standaloneFocus {
            activeStandaloneSessionView(session: standalone)
          } else {
            idleSessionView
          }

          FocusNotificationNotice(feedback: w.feedback)

          if !recentSessions.isEmpty {
            Divider().opacity(0.45)
            DisclosureGroup("Session history", isExpanded: $showHistory) {
              VStack(alignment: .leading, spacing: 6) {
                ForEach(recentSessions.prefix(10)) { item in
                  let mins = max(1, Int(item.end.timeIntervalSince(item.start) / 60))
                  HStack(spacing: 8) {
                    Text(item.title)
                      .font(.caption)
                      .foregroundStyle(.primary)
                      .lineLimit(1)
                    Spacer()
                    Text("\(mins)m")
                      .font(.caption.monospacedDigit())
                      .foregroundStyle(.secondary)
                  }
                }
              }
              .padding(.top, 6)
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
          }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 20)
      }
      .onAppear { w.refreshNotificationAuthorization() }
      #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
          w.refreshNotificationAuthorization()
        }
      #else
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
          w.refreshNotificationAuthorization()
        }
      #endif
    }

    private var idleSessionView: some View {
      VStack(spacing: 16) {
        // Timer mode selector
        HaruSelect(
          label: "Timer mode", selection: mode,
          options: TaskList.FocusTimerMode.allCases.map { .init(id: $0, title: $0.title) },
          variant: .subtle
        ) { modeRaw = $0.rawValue }

        // Primary visual element: the timer itself (directly adjustable when timed)
        if mode == .stopwatch {
          Text(idleTimerText)
            .font(.system(size: 46, weight: .light).monospacedDigit())
            .foregroundStyle(.primary)
            .padding(.vertical, 4)
        } else {
          Button {
            editingDuration.toggle()
          } label: {
            Text(idleTimerText)
              .font(.system(size: 46, weight: .light).monospacedDigit())
              .foregroundStyle(.primary)
              .padding(.horizontal, 10)
              .padding(.vertical, 4)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .haruTooltip(String(localized: "Adjust focus duration"))
          .haruAnchoredPopover(id: "task-focus-duration", isPresented: $editingDuration, edge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
              HaruNumberField(
                title: "Focus duration", value: Double(length), range: 1...120,
                step: 5, unit: "min", showSteppers: true
              ) { length = Int($0) }
              HStack(spacing: 6) {
                ForEach([15, 25, 45, 60], id: \.self) { preset in
                  HaruButton("\(preset)m") {
                    length = preset
                    editingDuration = false
                  }
                  .buttonStyle(.bordered)
                  .controlSize(.small)
                  .tint(length == preset ? Kind.tasks.tint : nil)
                }
              }
            }
            .padding(12)
          }
        }

        if let name = prospectiveTask?.name ?? w.prospectiveHabit?.name {
          Text(name)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }

        Button {
          _ = w.startFocus(mode: mode, minutes: length)
        } label: {
          Text("Start focus")
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .haruTooltip(String(localized: "Start focus"))
        .tint(Kind.tasks.tint)
      }
    }

    private func activeTaskSessionView(active: Todo, start: Date) -> some View {
      let phases = (try? FocusPhase.plan(active)) ?? []
      let isDifferentFromSelection: Bool = {
        guard case .task(let selectedID) = w.contextualSelection else { return true }
        return selectedID != active.id
      }()

      return VStack(spacing: 16) {
        if isDifferentFromSelection {
          Button {
            w.highlighted = nil
            w.selected = active.id
          } label: {
            Text("Focusing on \(active.name)")
              .font(.caption.weight(.medium))
              .foregroundStyle(Kind.tasks.tint)
              .lineLimit(1)
              .truncationMode(.tail)
          }
          .buttonStyle(.plain)
          .haruTooltip(String(localized: "Open \(active.name)"))
        } else {
          Text("Focusing on \(active.name)")
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
        }

        sessionControls(start: start, phases: phases)
      }
    }

    private func activeStandaloneSessionView(session: TaskList.StandaloneFocusSession) -> some View {
      VStack(spacing: 16) {
        if let id = session.habitID, let habit = w.catalog.activeGroup(id) {
          Button(habit.name) { w.activePane.openHabit(habit) }.buttonStyle(.plain)
        }
        Text(session.mode.title).font(.caption.weight(.medium)).foregroundStyle(.secondary)
        sessionControls(start: session.start, phases: session.phases)
      }
    }

    @ViewBuilder private func sessionControls(start: Date, phases: [FocusPhase]) -> some View {
      TimelineView(.periodic(from: .now, by: 1)) { clock in
        let now = w.focusPausedAt ?? clock.date
        let phase = phases.first { $0.end > now }
        let end = phase?.end ?? phases.last?.end
        let seconds = max(0, Int(end?.timeIntervalSince(now).rounded(.up) ?? now.timeIntervalSince(start)))
        VStack(spacing: 4) {
          Text(String(format: "%02d:%02d", seconds / 60, seconds % 60))
            .font(.system(size: 46, weight: .light).monospacedDigit())
          if let phase, phases.count > 1 {
            Text(phase.work ? "Focus · round \(phase.round) of 4" : "Break · round \(phase.round)")
              .font(.caption).foregroundStyle(.secondary)
          }
        }
      }
      HStack {
        Button(w.focusPausedAt == nil ? "Pause" : "Resume") { w.toggleFocusPause() }
        Button("Finish session") { w.finishFocus() }.buttonStyle(.borderedProminent)
      }.tint(Kind.tasks.tint)
    }
  }

  private struct FocusNotificationNotice: View {
    let feedback: FeedbackCenter
    var body: some View {
      if let notice = feedback.notice(for: .focus) {
        InlineNotice(item: notice)
      }
    }
  }

#endif

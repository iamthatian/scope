#if TASKS
import SwiftUI

extension TaskList {
  func listPreview(_ list: CollectionRecord) -> HaruTooltipContent {
    let summary = listSummary(for: list.id)
    let plan = list.planning
    var facts = [HaruTooltipDetail(
      label: String(localized: "Progress including sublists"),
      value: String(localized: "\(summary.completedCount) of \(summary.totalCount) tasks complete"),
      systemImage: "checklist")]
    if let status = plan?.status, !status.isEmpty {
      facts.append(.init(label: String(localized: "Status"), value: status, systemImage: "circle.dotted"))
    }
    if let target = plan?.target {
      facts.append(.init(label: String(localized: "Target"), value: target.formatted(date: .long, time: .omitted),
        systemImage: "calendar"))
    }
    return .init(title: list.name, details: facts)
  }
}

struct ProjectPortfolio: View {
  @Environment(\.taskInspectorInset) private var inspectorInset
  @ObservedObject var w: TaskList
  @AppStorage("HaruProjectsRoadmap") private var roadmap = false
  @SwiftUI.State private var hover = HoverScope()
  @SwiftUI.State private var activeOnly = false

  static func isProject(_ record: CollectionRecord) -> Bool {
    guard let plan = record.planning else { return false }
    return plan.status != nil || plan.health != nil || plan.start != nil || plan.target != nil
      || !plan.milestones.isEmpty || !plan.requires.isEmpty
  }

  var body: some View {
    let lists = w.catalog.groups(.project)
    let projects = lists.filter(Self.isProject)
    let candidates = lists.filter { !Self.isProject($0) }
    let filtered = projects.filter { !activeOnly || $0.planning?.status == "Active" }.sorted {
      ($0.planning?.target ?? .distantFuture) < ($1.planning?.target ?? .distantFuture)
    }
    VStack(spacing: 10) {
      HStack {
        HaruSegmentedTabs(items: [
          .init(false, title: "Overview"),
          .init(true, title: "Roadmap")
        ], selection: $roadmap)
        Spacer()
        Toggle("Active only", isOn: $activeOnly).toggleStyle(.button).controlSize(.small)
        if !candidates.isEmpty {
          HaruSelect(label: "Add project", selection: nil as String?,
            options: candidates.map { HaruSelectionOption(id: $0.id, title: $0.name) },
            placeholder: "Add a list…", variant: .subtle, scale: .compact, searchable: true,
            popoverID: "add-project") { id in
              if let list = candidates.first(where: { $0.id == id }) {
                update(list) { $0.status = "Planned" }
                activeOnly = false
              }
            }
        }
      }
      .padding(.trailing, inspectorInset > 0 ? 20 : 0)
      .anchorPreference(key: TaskControlsBottom.self, value: .bottom) { $0 }
      if filtered.isEmpty {
        ContentUnavailableView(activeOnly ? "No active projects" : "No projects yet",
          systemImage: "square.stack.3d.up",
          description: Text("Projects appear here when a list has a status, health, dates, milestones or dependencies."))
          .padding(.trailing, inspectorInset)
      } else if roadmap {
        ScheduleGrid(w: w, marks: filtered.flatMap { project -> [ScheduleMark] in
          guard let plan = project.planning else { return [] }
          var marks = plan.milestones.compactMap { milestone -> ScheduleMark? in
            guard let day = milestone.target else { return nil }
            return ScheduleMark(id: project.id + milestone.id, title: milestone.name, start: day,
              last: day, kind: .milestone, project: project, group: project.id, heading: project.name)
          }
          if let first = plan.start ?? plan.target {
            marks.append(ScheduleMark(id: project.id, title: project.name, start: first,
              last: plan.target ?? first, kind: .project, project: project, group: project.id,
              heading: project.name, tint: project.listTintColor))
          }
          return marks
        }, unscheduled: 0, open: { _ in }, openProject: open, initialZoom: .quarter)
      } else {
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(filtered) { project in
              Divider()
              ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) {
                  name(project).frame(minWidth: 160)
                  controls(project)
                }
                VStack(alignment: .leading, spacing: 8) {
                  name(project)
                  controls(project)
                }
              }.padding(.vertical, 12).haruRowHighlight(id: project.id)
            }
          }.padding(.trailing, inspectorInset)
        }
        .environment(\.haruHoverScope, hover)
        .onChange(of: filtered.map(\.id)) { _, ids in
          hover.reconcile { id in ids.contains { AnyHashable($0) == id } }
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  private func name(_ project: CollectionRecord) -> some View {
    let plan = project.planning ?? ProjectPlan()
    return Button { open(project) } label: {
      HStack {
        Image(systemName: project.listIconName).foregroundStyle(project.listTintColor)
        VStack(alignment: .leading, spacing: 3) {
          Text(project.name).font(.headline).lineLimit(1)
          if let health = plan.health {
            Text(health).foregroundStyle(plan.healthColor).font(.caption)
          }
          if !plan.requires.isEmpty {
            Text("Depends on " + plan.requires.map { w.catalog.label($0) }.joined(separator: ", "))
              .font(.caption).foregroundStyle(.secondary).lineLimit(1)
          }
        }
        Spacer()
        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
      }.contentShape(Rectangle())
    }.buttonStyle(.plain).haruTooltip(w.listPreview(project))
    #if os(macOS)
    .haruContextMenu(enabled: w.canOpenBeside) {
      if w.canOpenBeside {
        Button("Project properties") { w.inspectProject(project.id) }
        Button("Open beside") { w.openBeside(.collection(.all, group: project.id)) }
      }
    }
    #endif
  }

  private func controls(_ project: CollectionRecord) -> some View {
    let plan = project.planning ?? ProjectPlan()
    let summary = w.listSummary(for: project.id, includeDescendants: true)
    return HStack(spacing: 12) {
      HStack {
        ProgressView(value: summary.progress ?? 0).tint(Kind.tasks.tint)
        Text("\(summary.completedCount)/\(summary.totalCount)").font(.caption.monospacedDigit())
      }.frame(width: 110)
      HaruSelect(label: "Status", selection: plan.status,
        options: ProjectPlan.statuses.map { HaruSelectionOption(id: $0, title: $0) },
        placeholder: "Status", variant: .subtle, scale: .compact,
        popoverID: "project-status-\(project.id)") { status in update(project) { $0.status = status } }
        .frame(width: 110)
      HaruDatePicker(label: "Target", date: plan.target, placeholder: "Set target",
        variant: .subtle, scale: .compact, popoverID: "project-target-\(project.id)",
        onClear: { update(project) { $0.target = nil } }
      ) { date in update(project) { $0.target = date } }
      .frame(width: 142)
    }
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
}
#endif

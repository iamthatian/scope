#if TASKS
  import SwiftUI

  struct TaskBoard: View {
    @ObservedObject var w: TaskList
    let open: (Todo) -> Void
    @PlanningState private var grouping = "Status"
    @PlanningState private var lanes = "None"
    @PlanningState private var details = true
    @PlanningState private var hidden = false
    @PlanningState private var draft = ""
    @PlanningState private var adding: String?
    @PlanningState private var rows = [Todo]()
    @FocusState private var focused: Bool
    struct Column: Identifiable {
      var id: String
      var title: String
      var stage: Stage?
    }
    var columns: [Column] {
      switch grouping {
      case "Priority":
        return (0...3).reversed().map {
          Column(id: String($0), title: ["No priority", "Low", "Medium", "High"][$0])
        }
      case "Project":
        return [Column(id: "", title: "Inbox")]
          + w.catalog.groups(.project).map { Column(id: $0.id, title: $0.name) }
      case "Milestone":
        return [Column(id: "", title: "No milestone")]
          + w.catalog.groups(.project).filter { w.group.isEmpty || w.group == $0.id }.flatMap { p in
            (p.planning?.milestones ?? []).map { m in
              Column(id: m.id, title: w.group.isEmpty ? p.name + " / " + m.name : m.name)
            }
          }
      case "Tag":
        return [Column(id: "", title: "Untagged")]
          + w.catalog.groups(.tag).map { Column(id: $0.id, title: $0.name) }
      default:
        var stages = w.currentProject?.planning?.stages ?? Stage.standard
        var known = Set(stages.map(\.id))
        for task in rows {
          let stage = w.stage(task)
          if known.insert(stage.id).inserted { stages.append(stage) }
        }
        return stages.filter { s in
          hidden || !s.hidden || (w.scope == .canceled && s.category == "canceled")
            || (w.plan.requestedStages?.contains(s.id) == true)
        }.map {
          Column(id: $0.id, title: $0.name, stage: $0)
        }
      }
    }
    func load() {
      do {
        let end = Calendar.current.dateInterval(of: .day, for: Date())!.end
        let plan = try Storage.schedule(
          w.items, scope: w.group.isEmpty ? w.scope.rawValue : "Project", until: end,
          sequential: w.catalog.groups(.project).filter { $0.sequential == true }.map(\.id),
          filter: w.filter, workflows: w.workflows, deadlineEnds: w.deadlineEnds(end),
          includeClosed: [.all, .today, .upcoming, .inbox].contains(w.scope))
        rows = w.matching(plan).filter { r in
          guard let days = w.project(r)?.archiveDays, days > 0, let date = r.completed ?? r.canceled
          else { return true }
          return hidden
            || date >= (Calendar.current.date(byAdding: .day, value: -days, to: Date()) ?? date)
        }
      } catch { w.error = error.localizedDescription }
    }
    func tasks(_ c: Column) -> [Todo] {
      let cards = rows.filter { r in
        switch grouping {
        case "Priority": String(r.priority ?? 0) == c.id
        case "Project": (r.collectionID ?? "") == c.id
        case "Milestone": (r.milestoneID ?? "") == c.id
        case "Tag": c.id.isEmpty ? (r.tagIDs ?? []).isEmpty : (r.tagIDs ?? []).contains(c.id)
        default: w.stage(r).id == c.id
        }
      }
      guard w.filter.sort == nil else { return cards }
      return cards.sorted { ($0.boardRank ?? Int.max) < ($1.boardRank ?? Int.max) }
    }
    func move(_ r: Todo, within cards: [Todo], to index: Int) -> Bool {
      guard w.filter.sort == nil, let start = cards.firstIndex(where: { $0.id == r.id }),
        cards.indices.contains(index), start != index
      else { return false }
      var reordered = cards
      reordered.insert(reordered.remove(at: start), at: index)
      return w.change(reordered, "boardRank")
    }
    func drop(_ task: Todo, _ c: Column) -> Bool {
      switch grouping {
      case "Priority":
        return w.change([task], "priority", c.id == "0" ? nil : .number(Int(c.id) ?? 0))
      case "Project": return w.change([task], "project", c.id.isEmpty ? nil : .project(c.id))
      case "Milestone":
        guard c.id.isEmpty || w.project(task)?.milestones.contains(where: { $0.id == c.id }) == true
        else {
          w.error = "Choose a milestone in this task’s project."
          return false
        }
        return w.change([task], "milestone", c.id.isEmpty ? nil : .project(c.id))
      case "Tag": return !c.id.isEmpty && w.organize([task], "tag", name: c.id)
      default:
        guard let s = c.stage, w.stage(task).id != s.id else { return false }
        if !(w.project(task)?.stages ?? Stage.standard).contains(where: { $0.id == s.id }) {
          w.error = "This stage belongs to another project."
          return false
        }
        return w.change([task], "stage", .stage(s))
      }
    }
    func add(_ c: Column) {
      let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !text.isEmpty else { return }
      var task = Todo(
        title: text, revision: 1, collectionID: w.group.isEmpty ? w.filter.collection : w.group,
        tagIDs: w.tagFilter.map { [$0] })
      if w.scope == .today { task.planned = Date() }
      if w.scope == .upcoming { task.planned = w.captureDate }
      if w.scope == .someday { task.someday = true }
      if w.scope == .waiting { task.waiting = true }
      switch grouping {
      case "Priority": task.priority = Int(c.id)
      case "Project": task.collectionID = c.id.isEmpty ? nil : c.id
      case "Milestone":
        if !c.id.isEmpty {
          guard
            let owner = w.catalog.groups(.project).first(where: {
              $0.planning?.milestones.contains(where: { $0.id == c.id }) == true
            })
          else { return }
          task.collectionID = owner.id
          task.milestoneID = c.id
        }
      case "Tag": if !c.id.isEmpty { task.tagIDs = [c.id] }
      default: task.status = c.id
      }
      do {
        w.remember(try TaskAccess.create([task]), action: "capture")
        w.reload()
        draft = ""
        adding = nil
      } catch { w.error = error.localizedDescription }
    }
    var body: some View {
      VStack(alignment: .leading, spacing: 14) {
        HStack {
          Text(w.currentProject?.name ?? w.scope.rawValue).font(
            .system(.title2, design: .serif, weight: .semibold)
          ).lineLimit(1)
          if let n = w.plan.progress[w.group], n.count == 2 {
            Text("\(n[0])/\(n[1])").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
          }
          Spacer()
          Menu {
            Picker("Columns", selection: $grouping) {
              ForEach(["Status", "Priority", "Project", "Tag", "Milestone"], id: \.self) {
                Text($0)
              }
            }
            Picker("Group cards", selection: $lanes) {
              ForEach(["None", "Priority", "Project"], id: \.self) { Text($0) }
            }
            Toggle("Show dates and estimates", isOn: $details)
            Toggle("Show hidden and archived", isOn: $hidden)
          } label: {
            Label(grouping, systemImage: "slider.horizontal.3")
          }.fixedSize()
        }
        if let e = w.error { Text(e).foregroundStyle(.red).font(.callout) }
        if ["stage", "boardRank"].contains(w.actionName ?? "") && !w.redoing {
          Button("Undo move", systemImage: "arrow.uturn.backward") { w.reverseChange() }
            .buttonStyle(.borderless)
        }
        GeometryReader { geo in
          let count = CGFloat(max(1, columns.count))
          let width =
            geo.size.width < 500
            ? max(230, geo.size.width - 32) : max(188, min(300, (geo.size.width + 12) / count - 12))
          ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 12) {
              ForEach(columns) { c in column(c).frame(width: width) }
            }.scrollTargetLayout()
          }.scrollTargetBehavior(.viewAligned)
        }
      }.padding(2).background(Paper().padding(-24)).onAppear {
        if let g = w.filter.grouping,
          ["Priority", "Project", "Status", "Tag", "Milestone"].contains(g)
        {
          grouping = g
        }
        load()
      }.onChange(of: w.items) { load() }.onChange(of: hidden) { load() }.onChange(of: grouping) {
        adding = nil
      }
    }
    func column(_ c: Column) -> some View {
      let list = tasks(c)
      let groups = Dictionary(grouping: list) { r -> String in
        switch lanes {
        case "Priority": return ["No priority", "Low", "Medium", "High"][r.priority ?? 0]
        case "Project": return r.collectionID.map { w.catalog.label($0) } ?? "Inbox"
        default: return ""
        }
      }
      return VStack(alignment: .leading, spacing: 12) {
        HStack {
          if let s = c.stage { Image(systemName: s.symbol).foregroundStyle(s.tint) }
          Text(c.title).font(.headline).lineLimit(2)
          Text("\(list.count)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
          Spacer()
          if w.canCapture && !["done", "canceled"].contains(c.stage?.category ?? "")
            && (c.stage == nil
              || (w.currentProject?.planning?.stages ?? Stage.standard).contains(where: {
                $0.id == c.id
              }))
          {
            Button {
              adding = c.id
              draft = ""
              focused = true
            } label: {
              Image(systemName: "plus").padding(6)
            }.buttonStyle(.plain).accessibilityLabel("Add to " + c.title)
          }
        }
        .frame(minHeight: 28)
        if adding == c.id {
          HStack {
            TextField("Task name", text: $draft).textFieldStyle(.plain).focused($focused).onSubmit {
              add(c)
            }
            Button {
              add(c)
            } label: {
              Image(systemName: "arrow.up.circle.fill")
            }.accessibilityLabel("Save task")
            Button {
              adding = nil
            } label: {
              Image(systemName: "xmark")
            }.accessibilityLabel("Cancel")
          }.buttonStyle(.borderless).padding(10).background(
            .background, in: .rect(cornerRadius: 10))
        }
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 9) {
            ForEach(groups.keys.sorted(), id: \.self) { group in
              if !group.isEmpty { Text(group).font(.caption.bold()).foregroundStyle(.secondary) }
              let cards = groups[group] ?? []
              ForEach(cards) { r in card(r, within: cards, column: c) }
            }
            if list.isEmpty {
              RoundedRectangle(cornerRadius: 10).strokeBorder(
                .secondary.opacity(0.2), style: StrokeStyle(lineWidth: 1, dash: [4, 4])
              ).frame(height: 56).accessibilityLabel("Empty column")
            }
          }
        }
      }.padding(10).frame(maxHeight: .infinity, alignment: .top)
        .background(Color.secondary.opacity(0.065), in: .rect(cornerRadius: 14))
        .dropDestination(for: String.self) { values, _ in
          guard let first = values.first, let id = EntityRef.taskID(first),
            let r = rows.first(where: { $0.id == id })
          else { return false }
          return drop(r, c)
        }
    }
    func card(_ r: Todo, within cards: [Todo], column c: Column) -> some View {
      Button {
        open(r)
      } label: {
        VStack(alignment: .leading, spacing: 8) {
          Text(r.name).font(.body.weight(.medium)).multilineTextAlignment(.leading).strikethrough(
            r.completed != nil)
          if details {
            if let parent = r.parentID, let title = w.item(UUID(uuidString: parent))?.name {
              Label(title, systemImage: "arrow.turn.down.right").font(.caption).foregroundStyle(
                .secondary
              ).lineLimit(1)
            }
            TaskSummary(row: r, scope: w.scope)
            HStack {
              if w.plan.blocked.contains(r.id) { Label("Blocked", systemImage: "hourglass") }
              if let duration = r.duration { Text("\(duration) min") }
              if let effort = r.effort { Text("\(effort) pt") }
              if let n = w.plan.children?[r.id.uuidString] { Text("\(n[0])/\(n[1])") }
            }.font(.caption).foregroundStyle(.secondary)
          }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(12).background(
          .background, in: .rect(cornerRadius: 10))
      }.buttonStyle(.plain).draggable(r.referenceText)
        .dropDestination(for: String.self) { values, _ in
          guard let first = values.first, let id = EntityRef.taskID(first),
            let task = rows.first(where: { $0.id == id }),
            let index = cards.firstIndex(where: { $0.id == r.id })
          else { return false }
          if cards.contains(where: { $0.id == id }) { return move(task, within: cards, to: index) }
          return drop(task, c)
        }
        .contextMenu {
          ForEach(w.project(r)?.stages ?? Stage.standard) { s in
            Button(s.name, systemImage: s.symbol) { w.change([r], "stage", .stage(s)) }
          }
          if w.filter.sort == nil, cards.count > 1,
            let index = cards.firstIndex(where: { $0.id == r.id })
          {
            Divider()
            Button("Move up", systemImage: "arrow.up") { _ = move(r, within: cards, to: index - 1) }
              .disabled(index == 0)
            Button("Move down", systemImage: "arrow.down") {
              _ = move(r, within: cards, to: index + 1)
            }.disabled(index + 1 == cards.count)
          }
        }
    }
  }
#endif

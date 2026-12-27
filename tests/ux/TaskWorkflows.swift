import AppKit
import SwiftUI

@main struct TaskWorkflows {
  @MainActor static func main() async throws {
    precondition(
      ProcessInfo.processInfo.environment["HARU_TEST_DIR"]?.hasPrefix("/tmp/haru-workflows.")
        == true)
    _ = NSApplication.shared
    checkLinks()
    let privateIssue = GitHubReference("https://github.com/Example/Project/issues/12")!
    let authenticated = try privateIssue.request(token: "disposable-test-token")
    precondition(
      authenticated.value(forHTTPHeaderField: "Authorization") == "Bearer disposable-test-token")
    precondition(privateIssue.repository == "example/project")
    precondition((try? privateIssue.request(token: "invalid\nheader")) == nil)
    let anonymous = try privateIssue.request(token: nil)
    precondition(anonymous.value(forHTTPHeaderField: "Authorization") == nil)
    let w = TaskList()
    func check(_ truth: Bool, _ description: String) {
      precondition(truth, description + " " + (w.error ?? ""))
    }
    var plan = ProjectPlan()
    plan.milestones = [Milestone(name: "First proofs", target: Date())]
    plan.stages.insert(Stage(name: "Proofreading", category: "started", color: "purple"), at: 3)
    plan.rules = [StageRule(stage: plan.stages[3].id, action: "duration", amount: 40)]
    plan.readyOnUnblock = true
    plan.startFocus = true
    plan.deadlineLead = 3
    plan.summary = "Prepare the winter collection for the print shop."
    let p = CollectionRecord(kind: .project, planning: plan, name: "Winter collection")
    check(w.saveGroup(p), "Save project")
    w.browse(group: p.id)
    let root = Todo(
      title: "Review print proofs",
      body: "Call the printer\n- [ ] Check margins\n- [x] Check stock\n- [ ] Confirm sizes",
      duration: 30, priority: 3, effort: 3, milestoneID: plan.milestones[0].id, autoFinish: true,
      revision: 1, collectionID: p.id)
    let waiting = Todo(
      title: "Send files to the print shop", dependencies: [root.id.uuidString], status: "backlog",
      revision: 1, collectionID: p.id)
    let alert = Date(timeIntervalSinceReferenceDate: 999999999)
    let extra = Todo(title: "Buy envelopes", duration: 10, reminder: alert, alertMinutes: [5, 60], revision: 1, collectionID: p.id)
    _ = try TaskAccess.create([root, waiting, extra])
    w.reload()
    check(w.visible.count == 3 && w.plan.blocked.contains(waiting.id), "Load tasks")
    check(w.plan.alerts[extra.id.uuidString] == [alert.addingTimeInterval(-3600), alert.addingTimeInterval(-300), alert], "Persisted alerts")
    var graphRequest = try Storage.Request(.tasks, "graph")
    graphRequest.projection = .dependencies
    graphRequest.focus = waiting.id.uuidString
    let dependencyGraph = try Storage.perform(graphRequest, as: GraphSnapshot.self).rows!.first!
    check(
      dependencyGraph.nodes.count == 2
        && dependencyGraph.edges.first?.source == "Tasks/" + root.id.uuidString,
      "Typed dependency graph")
    if ProcessInfo.processInfo.environment["HARU_RENDER"] != nil {
      try render(
        HaruGraphView(w: w, projection: .dependencies, focus: waiting.id).padding(),
        width: 840, height: 500, name: "dependencies")
    }
    check(w.restructure(root, "checklist"), "Convert")
    let children = w.visible.filter { $0.parentID == root.id.uuidString }
    check(children.count == 2 && w.item(root.id)!.body.contains("[x]"), "Preserve checked items")
    check(w.plan.reverse?[root.id.uuidString] == [waiting.id], "Blocks")
    w.filter.rule = TaskRule(
      op: "all",
      children: [
        TaskRule(),
        TaskRule(
          op: "any",
          children: [
            TaskRule(field: "duration", op: "max", value: "15"),
            TaskRule(field: "effort", op: "min", value: "5"),
          ]),
      ])
    check(w.visible.map(\.id) == [extra.id], "Nested query")
    check(
      w.saveGroup(CollectionRecord(kind: .search, filter: w.filter, name: "Ten minutes")),
      "Save filter")
    w.filter = SearchFilter()
    check(w.change(children, "stage", .stage(Stage.standard[3])), "Finish both")
    check(
      w.item(root.id)?.completed != nil && w.item(waiting.id)?.status == "ready"
        && w.plan.progress[p.id] == [3, 5], "Cascade")
    w.reverseChange()
    check(
      w.item(root.id)?.completed == nil && w.item(waiting.id)?.status == "backlog", "Atomic undo")
    w.reverseChange(redo: true)
    check(w.plan.effort?[p.id] == [5, 7], "Weighted progress")
    check(w.change([w.item(waiting.id)!], "stage", .stage(plan.stages[3])), "Custom stage")
    check(w.item(waiting.id)?.focusStart != nil, "Focus")
    check(w.item(waiting.id)?.duration == 40, "Apply stage rule")
    w.reverseChange()
    check(
      w.item(waiting.id)?.duration == nil && w.item(waiting.id)?.focusStart == nil,
      "Undo stage and rule")
    w.reverseChange(redo: true)
    check(TaskList().item(waiting.id)?.duration == 40, "Reopen with stage rule result")
    check(w.change([w.item(waiting.id)!], "stage", .stage(Stage.standard[3])), "Done")
    check(
      w.item(waiting.id)?.sessions?.count == 1 && w.plan.progress[p.id] == [4, 5],
      "Completed from board")
    check(w.change([w.item(waiting.id)!], "stage", .stage(Stage.standard[1])), "Reopen")
    let stale = w.item(waiting.id)!
    check(w.change([stale], "priority", .number(3)), "Edit priority")
    check(
      !w.change([extra, stale], "deadline", .date(Date())) && w.item(extra.id)?.date == nil,
      "Conflict rollback")
    w.error = nil
    check(w.restructure(w.item(root.id)!, "copyTree"), "Copy task tree")
    check(w.items.count == 8, "Clone children")
    let fresh = TaskList()
    fresh.browse(group: p.id)
    check(fresh.items.count == 8 && fresh.currentProject?.planning == plan, "Reopen")
    check(
      fresh.change([fresh.item(waiting.id)!], "stage", .stage(plan.stages[3])),
      "Move to proofreading")
    check(
      fresh.change([fresh.item(extra.id)!], "stage", .stage(Stage.standard[2])), "Move to started")
    let board = try Storage.schedule(
      fresh.items, scope: "Project", until: Date(), workflows: fresh.workflows, includeClosed: true)
    check(
      board.order.count == 8 && board.stages?[root.id.uuidString] == "done", "Closed board cards")
    let result = try TaskAccess.report(day: Date(), visible: fresh.visible.map(\.id))
    check(result.insights?[p.id]?.weeks.count == 8, "Project insights")
    if ProcessInfo.processInfo.environment["HARU_RENDER"] != nil {
      try render(TaskReview(w: fresh, mode: .board), width: 1050, height: 580, name: "board")
      try render(
        ProjectOverview(w: fresh, project: fresh.currentProject!, plan: plan), width: 520,
        height: 580, name: "project")
      try render(
        SearchFilters(library: fresh, record: fresh.catalog.groups(.search)[0]), width: 520,
        height: 630, name: "filters")
    }
    let first = fresh.item(extra.id)!
    let second = fresh.item(waiting.id)!
    check(fresh.change([first, second], "boardRank"), "Reorder board")
    check(
      fresh.item(first.id)?.boardRank == 0 && fresh.item(second.id)?.boardRank == 1
        && fresh.item(first.id)?.position == first.position, "Board order independent of project")
    fresh.reverseChange()
    check(fresh.item(first.id)?.boardRank == nil, "Undo board order")
    let invalidStage = Stage(id: "done", name: "Invalid", category: "started")
    check(
      !fresh.change([fresh.item(first.id)!], "stage", .stage(invalidStage)),
      "Reject conflicting category")
    fresh.error = nil
    let parent = CollectionRecord(kind: .tag, exclusiveChildren: true, name: "Size")
    check(fresh.saveGroup(parent), "Save exclusive group")
    let small = CollectionRecord(kind: .tag, name: "Small", parentID: parent.id)
    let large = CollectionRecord(kind: .tag, name: "Large", parentID: parent.id)
    check(fresh.saveGroup(small) && fresh.saveGroup(large), "Save labels")
    for label in [small, large] {
      check(fresh.organize([fresh.item(extra.id)!], "tag", name: label.id), "Switch label")
    }
    check(fresh.item(extra.id)?.tagIDs == [large.id], "One label per group")
    var merge = fresh.catalog.records.first { $0.id == large.id }!
    merge.mergedInto = small.id
    check(fresh.saveGroup(merge) && fresh.item(extra.id)?.tagIDs == [small.id], "Merge tags")
    fresh.projectAction(fresh.currentProject!, copy: true)
    check(
      fresh.currentProject?.planning?.milestones.first?.id != plan.milestones[0].id,
      "Distinct milestone identities")
    check(fresh.plan.progress[fresh.group] == [0, 8], "Project template starts open")
    let project = fresh.currentProject!
    check(
      fresh.template(project.id, revision: project.revision, saving: true), "Save project template")
    let snapshot = fresh.templates.first!
    check(
      fresh.template(snapshot.id, revision: snapshot.revision, saving: false), "Instantiate project"
    )
    check(
      fresh.plan.progress[fresh.group] == [0, 8] && fresh.group != project.id,
      "Independent project template")
    let copyTasks = fresh.items.filter { $0.collectionID == fresh.group }
    let remapped = copyTasks.first { $0.title == waiting.title }?.dependencies?.first
    check(
      remapped != root.id.uuidString
        && copyTasks.contains(where: {
          $0.id.uuidString == remapped
            && $0.milestoneID == fresh.currentProject?.planning?.milestones.first?.id
        }), "Internal blockers and milestones follow the copy")
    let source = fresh.item(root.id)!
    check(
      fresh.template(source.id.uuidString, revision: source.revision, saving: true),
      "Save task tree")
    let tree = fresh.templates.first { $0.projectTemplate == false }!
    let count = fresh.items.count
    check(
      fresh.template(tree.id, revision: tree.revision, saving: false)
        && fresh.items.count == count + 3, "Instantiate task tree")
    let a = Todo(title: "Confirm copy", duration: 10, completed: Date(), revision: 1)
    let b = Todo(title: "Approve artwork", duration: 20, revision: 1)
    let c = Todo(
      title: "Prepare files", body: "See [artwork](" + b.referenceText + ")",
      duration: 15, dependencies: [a.id.uuidString, b.id.uuidString], revision: 1)
    let d = Todo(
      title: "Send to printer", body: "Print [files](" + c.referenceText + ")",
      duration: 5, dependencies: [a.id.uuidString, c.id.uuidString], revision: 1)
    _ = try TaskAccess.create([a, b, c, d])
    fresh.reload()
    graphRequest.focus = d.id.uuidString
    graphRequest.flow = "vertical"
    let chain = try Storage.perform(graphRequest, as: GraphSnapshot.self).rows!.first!
    check(
      chain.criticalMinutes == 40 && chain.edges.filter(\.blocking).count == 2,
      "Blocker path stops at completed work")
    graphRequest.flow = "horizontal"
    let desktop = try Storage.perform(graphRequest, as: GraphSnapshot.self).rows!.first!
    check(desktop.order == chain.order && desktop.criticalPath == chain.criticalPath,
          "Changing flow preserves the execution plan")
    for (g, vertical) in [(chain, true), (desktop, false)] {
      let cards = Dictionary(uniqueKeysWithValues: g.nodes.map { ($0.key, $0) })
      check(g.edges.count == 4 && g.edges.contains { $0.points.count > 3 },
            "The bridge preserves long dependency routes")
      for edge in g.edges {
        let source = cards[edge.source]!
        let target = cards[edge.target]!
        check(vertical ? source.y + g.cardHeight < target.y : source.x + g.cardWidth < target.x,
              "Prerequisites precede dependent cards")
        check(edge.points.count >= 2 && edge.points.allSatisfy {
          $0.count == 2 && (0...g.width).contains($0[0]) && (0...g.height).contains($0[1])
        }, "Every waypoint fits the native viewport")
      }
    }
    graphRequest.projection = .backlinks
    graphRequest.focus = c.id.uuidString
    let network = try Storage.perform(graphRequest, as: GraphSnapshot.self).rows!.first!
    check(network.nodes.count == 3 && network.edges.count == 2, "Bidirectional task backlinks")
    if ProcessInfo.processInfo.environment["HARU_RENDER"] != nil {
      try render(
        HaruGraphView(w: fresh, projection: .dependencies, focus: d.id).padding(),
        width: 1020, height: 520, name: "graph")
      try render(
        HaruGraphView(w: fresh, projection: .backlinks, focus: c.id).padding(),
        width: 980, height: 500, name: "backlinks")
    }
    try await automationTests(fresh)
    let timer = Todo(title: "Pomodoro", date: Date(), priority: 3, revision: 1)
    _ = try TaskAccess.create([timer])
    let app = TaskList()
    check(app.plan.matrix.first?.contains(timer.id) == true, "Important and urgent task")
    check(app.change([timer], "focus", .number(25)), "Begin Pomodoro")
    let active = TaskList().item(timer.id)!
    let phases = try FocusPhase.plan(active)
    check(phases.count == 8 && phases[0].work && !phases[1].work, "Restore work and break intervals")
    if ProcessInfo.processInfo.environment["HARU_RENDER"] != nil {
      try render(TaskReview(w: app, mode: .focus), width: 700, height: 590, name: "focus")
      try render(TaskReview(w: app, mode: .matrix), width: 700, height: 590, name: "matrix")
    }
    check(app.change([active], "stop"), "Stop Pomodoro")
    check(TaskList().item(timer.id)?.pomodoro == nil, "Timer cleared")
    let raw = try JSONEncoder().encode(["action":"tickTick","zone":"UTC","body":"Title,List Name,Status,Priority\nReview,Work,0,5"])
    let preview = try JSONDecoder().decode(TickTickImport.Preview.self, from: Data(haruCommand(input: String(decoding: raw, as: UTF8.self)).utf8))
    check(preview.rows.first?.priority == 3, "Decode TickTick preview")
    var migration = try Storage.Request(.tasks, "importTickTick")
    migration.body = "Title,List Name,Status,Priority\nReview,Work,0,5"
    migration.parseZone = "UTC"
    migration.now = Date()
    _ = try Storage.perform(migration, as: String.self)
    let migrated = TaskList()
    check(migrated.items.contains { $0.title == "Review" && $0.priority == 3 && $0.collectionID != nil },
          "Reload imported TickTick project")
    app.receive(URL(string: "haru-tasks://clip?title=Read&source=https%3A%2F%2Fexample.org&text=First")!)
    let queue = CaptureQueue(kind: .tasks, name: "editing")
    let clip = try queue.read(queue.list().first!)
    check(clip.body == "Read\nFirst" && clip.url == "https://example.org", "Browser review draft")
    print("PASS priority matrix, focus restore, TickTick preview and browser draft")
    print("PASS task workflows, selection rollback, undo, filters, templates and reload")
  }
  @MainActor static func automationTests(_ w: TaskList) async throws {
    var plan = ProjectPlan()
    plan.automations = [
      ProjectRule(trigger: "githubMerged", actions: [TaskRuleAction(kind: "complete")]),
      ProjectRule(
        trigger: "unblocked",
        actions: [TaskRuleAction(kind: "pin"), TaskRuleAction(kind: "priority", priority: 3)]),
      ProjectRule(
        trigger: "priority", minimumPriority: 3, actions: [TaskRuleAction(kind: "focus")]),
      ProjectRule(trigger: "deadline", actions: [TaskRuleAction(kind: "pin")]),
    ]
    let group = CollectionRecord(kind: .project, planning: plan, name: "Release rules")
    precondition(w.saveGroup(group))
    let link = "https://github.com/example/project/pull/24"
    let pr = Todo(
      title: "Merge", githubURL: link, githubWatch: true, revision: 1, collectionID: group.id)
    let next = Todo(
      title: "Publish", dependencies: [pr.id.uuidString], revision: 1, collectionID: group.id)
    _ = try TaskAccess.create([pr, next])
    w.reload()
    let watcher = GitHubWatcher()
    let merged = GitHubReference.Result(
      title: "Ready", state: "closed", merged: true, state_reason: nil)
    await watcher.refresh(w) { ref, _ in
      precondition(ref.url.absoluteString == link)
      return (merged, "test-etag")
    }
    precondition(
      w.item(pr.id)?.completed != nil && w.item(pr.id)?.githubState == "merged",
      w.error ?? watcher.errors[pr.id] ?? "No merge")
    precondition(
      w.item(next.id)?.pinned == true && w.item(next.id)?.priority == 3
        && w.item(next.id)?.focusStart == nil)
    w.reverseChange()
    precondition(w.item(pr.id)?.completed == nil && w.item(next.id)?.pinned == false)
    precondition(w.item(pr.id)?.githubState == "merged")
    let revision = w.item(pr.id)!.revision
    let another = GitHubWatcher()
    await another.refresh(w) { _, _ in (merged, "test-etag") }
    precondition(w.item(pr.id)?.revision == revision && w.item(pr.id)?.completed == nil)
    let old = w.item(pr.id)!
    w.binding(old, \.githubURL).wrappedValue = "https://github.com/example/project/pull/25"
    precondition(!watcher.accept("merged", for: old, in: w))
    precondition(w.item(pr.id)?.githubWatch == nil && w.item(pr.id)?.githubState == nil)
    w.binding(w.item(next.id)!, \.date).wrappedValue = Date()
    precondition(w.item(next.id)?.pinned == true)
    precondition(w.change([w.item(next.id)!], "priority", .number(3)))
    precondition(w.item(next.id)?.focusStart != nil)
    print("PASS GitHub polling, action cascade, undo, replay, stale response and edited properties")
  }

  static func checkLinks() {
    let pull = GitHubReference("https://github.com/example/project/pull/16?query=hidden#comment")
    precondition(
      pull?.endpoint.absoluteString == "https://api.github.com/repos/example/project/pulls/16")
    precondition(GitHubReference("https://github.com.evil.invalid/example/project/pull/16") == nil)
    precondition(GitHubReference("https://user:token@github.com/example/project/issues/16") == nil)
    precondition(
      !GitHubReference.Result(title: "Test", state: "closed", merged: false, state_reason: nil)
        .resolved)
  }
  @MainActor static func render<V: View>(_ view: V, width: CGFloat, height: CGFloat, name: String)
    throws
  {
    let host = NSHostingView(rootView: view.background(Paper()).tint(Kind.tasks.tint))
    let rect = NSRect(x: 0, y: 0, width: width, height: height)
    let window = NSWindow(
      contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = host
    window.display()
    RunLoop.main.run(until: Date().addingTimeInterval(0.4))
    host.layoutSubtreeIfNeeded()
    let bitmap = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: Int(host.bounds.width),
      pixelsHigh: Int(host.bounds.height), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
      isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    bitmap.size = host.bounds.size
    host.cacheDisplay(in: host.bounds, to: bitmap)
    try bitmap.representation(using: .png, properties: [:])!.write(
      to: URL(fileURLWithPath: "build/workflow-" + name + ".png"))
  }
}

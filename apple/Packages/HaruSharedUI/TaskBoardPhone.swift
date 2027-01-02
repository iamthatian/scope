#if TASKS && os(iOS)
  import Combine
  import UIKit

  final class TaskBoard: UIViewController, BoardOperations {
    let w: TaskList
    let open: (Todo) -> Void
    var expandedHiddenColumns = true { didSet { schedule() } }
    var firstColumn: String? {
      didSet {
        guard oldValue != firstColumn else { return }
        if let firstColumn { w.boardColumns[w.viewPlaceKey] = firstColumn }
        schedule()
      }
    }
    let embedded: Bool
    private var observations = Set<AnyCancellable>()
    private let source = PhoneBoardColumns.Coordinator()
    private lazy var collection = PhoneBoardColumns.makeCollection(source: source)
    private let message = UILabel()
    private let empty = UIButton(type: .system)
    private var loaded: Input?
    private var lastPlace: String?
    private var lastEmpty: Bool?
    private var queued = false
    private var size = CGSize.zero
    private weak var tips: TooltipCoordinator?
    var projection = BoardProjection() { didSet { schedule() } }
    var cards: [String: [BoardSlot]] { projection.cards }
    private var suppressed = Set<UUID>()
    var dropDestination: TaskDropDestination? { didSet { schedule() } }
    init(w: TaskList, open: @escaping (Todo) -> Void, embedded: Bool = false) {
      self.w = w
      self.open = open
      self.embedded = embedded
      super.init(nibName: nil, bundle: nil)
      load()
    }
    required init?(coder: NSCoder) { nil }

    var dragScope: DropPresentationID {
      DropPresentationID(paneID: ObjectIdentifier(w), surface: "board")
    }
    private struct Input: Equatable {
      let revision: UInt64
      let grouping: String
      let hidden: Bool
      let filter: SearchFilter
      let day: Date

      @MainActor init(_ w: TaskList) {
        revision = w.rowsRevision
        grouping = w.boardGrouping
        hidden = w.boardHidden
        filter = w.filter
        day = Calendar.current.startOfDay(for: .now)
      }
    }


    func load() {
      do {
        projection = try w.boardProjection()
        loaded = Input(w)
      } catch {
        if w.error != error.localizedDescription { w.error = error.localizedDescription }
      }
    }

    override func viewDidLoad() {
      super.viewDidLoad()
      view.backgroundColor = HaruColors.surfaceBase
      message.font = .preferredFont(forTextStyle: .callout)
      message.textColor = HaruColors.validationError
      message.numberOfLines = 0
      view.addSubview(message)
      view.addSubview(collection)
      empty.configuration = .tinted()
      empty.configuration?.title = String(localized: "No matches")
      empty.configuration?.subtitle = String(localized: "Clear filters")
      empty.addAction(UIAction { [weak w] _ in w?.clearFilterCriteria() }, for: .touchUpInside)
      view.addSubview(empty)
      w.objectWillChange.sink { [weak self] _ in self?.schedule() }.store(in: &observations)
      DragSessionCoordinator.shared.$stateRevision.sink { [weak self] _ in self?.schedule() }.store(in: &observations)
      registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitUserInterfaceStyle.self]) {
        (controller: TaskBoard, _) in controller.schedule()
      }
    }
    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      if let window = view.window { tips = installHaruTooltips(in: window) }
      if w.attentionDrilldown != nil || w.filter.grouping == "Status" { load() }
      schedule()
    }
    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      let frame = view.bounds.insetBy(dx: 2, dy: 2)
      let height = message.isHidden ? 0 : message.sizeThatFits(frame.size).height
      message.frame = CGRect(origin: frame.origin, size: CGSize(width: frame.width, height: height))
      collection.frame = frame.inset(by: .init(top: height == 0 ? 0 : height + 14, left: 0, bottom: 0, right: 0))
      empty.sizeToFit()
      empty.center = collection.center
      if size != collection.bounds.size { size = collection.bounds.size; render() }
    }
    private func schedule() {
      guard !queued else { return }
      queued = true
      DispatchQueue.main.async { [weak self] in
        self?.queued = false
        self?.render()
      }
    }
    private func render() {
      guard isViewLoaded, size.width > 0, !embedded || w.layout == .board else { return }
      if loaded != Input(w) || projection.expires <= Date() { load() }
      if message.text != w.error || message.isHidden != (w.error == nil) {
        message.text = w.error
        message.isHidden = w.error == nil
        view.setNeedsLayout()
      }
      let drag = DragSessionCoordinator.shared
      suppressed = drag.suppressedSourceTaskIDs(in: dragScope)
      if !drag.isDragging && dropDestination != nil { dropDestination = nil }
      let hiddenIDs = w.hiddenBoardColumnIDs
      let visible = columns.filter { !hiddenIDs.contains($0.id) }
      let concealed = columns.filter { hiddenIDs.contains($0.id) }
      let count = CGFloat(max(1, visible.count + (concealed.isEmpty ? 0 : 1)))
      let available = size.width
      let width = available < 500 ? max(230, available - 32) : max(260, min(300, (available + 12) / count - 12))
      if lastPlace != w.viewPlaceKey || lastEmpty != projection.isEmpty {
        if let saved = w.boardColumns[w.viewPlaceKey], visible.contains(where: { $0.id == saved }) { firstColumn = saved }
        else if available < 500 && !projection.isEmpty { firstColumn = visible.first { cards[$0.id] != nil }?.id }
        else { firstColumn = visible.first?.id }
        lastPlace = w.viewPlaceKey
        lastEmpty = projection.isEmpty
      }
      let config = PhoneBoardColumns(columns: visible, concealed: concealed,
        width: width, first: firstColumn, board: self, expanded: expandedHiddenColumns,
        destination: dropDestination, suppressed: suppressed)
      source.update(config, in: collection, enabled: view.isUserInteractionEnabled, tips: tips)
      empty.isHidden = !projection.isEmpty || !w.hasActiveFilter || w.searchLoading
    }
  }

  extension TaskBoard {
    func menu(_ row: Todo, within cards: [BoardSlot], column: Column) -> UIMenu {
      let w = self.w
      let open = self.open
      func action(_ name: LocalizedStringResource, _ perform: @escaping () -> Void) -> UIAction {
        UIAction(title: String(localized: name)) { _ in perform() }
      }
      func group(_ name: LocalizedStringResource, _ actions: [UIMenuElement]) -> UIMenu {
        UIMenu(title: String(localized: name), children: actions)
      }
      func tool(_ name: LocalizedStringResource, _ tool: TaskTool) -> UIAction {
        action(name) { w.present(tool, [row]) }
      }
      if row.trashed { return UIMenu(children: [action("Restore") { w.trash(row) }]) }
      let closed = row.completed != nil || row.canceled != nil
      var items = [UIMenuElement]()
      if w.canRequestFocus(for: row.id) { items.append(action("Start focus") { w.requestFocus(for: row.id) }) }
      if row.recurrence != nil && !closed { items.append(action("Track as habit") { w.trackHabit(row) }) }
      items.append(tool("Add connection…", .related))
      let current = w.stage(row).id
      items.append(group("Status", w.availableStages(for: row).map { stage in
        UIAction(title: stage.name, image: UIImage(systemName: stage.symbol),
          state: stage.id == current ? .on : .off) { _ in w.change([row], "stage", .stage(stage)) }
      }))
      items.append(group("Priority", [TaskPriorityGlyph.high, .medium, .low, .none].map { priority in
        UIAction(title: priority.title, state: (row.priority ?? 0) == priority.rawValue ? .on : .off) { _ in
          if priority == .none { w.change([row], "priority") }
          else { w.change([row], "priority", .number(priority.rawValue)) }
        }
      }))
      let calendar = Calendar.current
      let tomorrow = calendar.date(byAdding: .day, value: 1, to: .now)
      var dates = [action("Today") { w.change([row], "schedule", .date(.now)) }]
      if let tomorrow { dates.append(action("Tomorrow") { w.change([row], "schedule", .date(tomorrow)) }) }
      if let next = calendar.date(byAdding: .day, value: 7, to: .now) {
        dates.append(action("Next week") { w.change([row], "schedule", .date(next)) })
      }
      dates.append(tool("Choose date…", .schedule))
      dates.append(action("Clear date") { w.change([row], "schedule") })
      items.append(group("Due date", dates))
      var labels = w.catalog.groups(.tag).map { tag in
        let applied = row.tagIDs?.contains(tag.id) == true
        return UIAction(title: w.catalog.label(tag.id), state: applied ? .on : .off) { _ in
          w.organize([row], applied ? "untag" : "tag", name: tag.id)
        }
      }
      labels.append(tool("Choose labels…", .tag))
      items.append(group("Labels", labels))
      let projects = w.catalog.groups(.project).map { project in
        UIAction(title: project.name) { _ in w.change([row], "project", .project(project.id)) }
      }
      items.append(group("Project", [action("Inbox") { w.change([row], "project") }] + projects))
      let notes = w.linkedNotes(for: row)
      var properties: [UIMenuElement] = [tool("Add pull request…", .github)]
      if notes.isEmpty {
        properties.append(action("Add document") { w.openNewDocumentInNotes(for: row) })
      } else {
        var documents = [action("New document in Notes") { w.openNewDocumentInNotes(for: row) }]
        for note in notes {
          documents.append(action("Open note \(note.id.uuidString.prefix(8))") { w.openNoteInNotes(note) })
        }
        properties.append(group("Document", documents))
      }
      properties.append(tool("Rename…", .rename))
      items.append(group("More properties", properties))
      let child = tool("Sub-issue…", .child)
      if !w.canAddSubtask(to: row.id) { child.attributes = .disabled }
      items.append(group("Create related", [
        tool("Issue…", .createRelated), child, tool("Parent issue…", .createParent),
        tool("Blocked issue…", .createBlocked), tool("Blocking issue…", .createBlocking),
      ]))
      var relationships = [tool("Parent of…", .parentOf), tool("Sub-issue of…", .parent)]
      if row.parentID != nil { relationships.append(action("Remove parent") { w.change([row], "parent") }) }
      relationships += [tool("Related to…", .related), tool("Blocked by…", .require),
        tool("Blocking…", .blocks), tool("Duplicate of…", .merge)]
      items.append(group("Mark as", relationships))
      var copy = [UIAction]()
      if w.catalog.identifier(for: row) != nil {
        copy.append(action("Copy identifier") { w.copyIdentifier(row) })
        copy.append(action("Copy identifier with title") { w.copyIdentifier(row, withTitle: true) })
      }
      copy += [
        action("Copy link") { w.copyLinks([row]) }, action("Copy title") { w.copyTitles([row]) },
        action("Copy as Markdown") { w.copyMarkdown([row]) }, action("Copy ID") { w.copyIDs([row]) },
      ]
      items.append(group("Copy", copy))
      items.append(group("Convert to", [
        tool("Project…", .promote),
        action("Template…") { w.template(row.id.uuidString, revision: row.revision, saving: true) },
        action("Recurring task…") { w.repeatTask = row },
      ]))
      items.append(action("Make a copy…") { w.duplicate(row) })
      var openActions = [action("Open") { open(row) }, tool("Quick preview", .preview),
        tool("Connections", .graph), tool("Activity", .history)]
      for note in notes { openActions.append(action("Open note in Notes") { w.openNoteInNotes(note) }) }
      if let ref = GitHubReference(row.githubURL ?? "") {
        openActions.append(action("Open on GitHub") { UIApplication.shared.open(ref.url) })
      }
      items.append(group("Open", openActions))
      items.append(action(row.pinned ? "Remove favorite" : "Favorite") { w.togglePinned([row]) })
      items.append(action(row.isSubscribed ? "Unsubscribe" : "Subscribe") { w.toggleSubscribed([row]) })
      var reminders = [
        action("In 1 hour") { w.setReminder([row], to: Date().addingTimeInterval(3600)) },
        action("In 3 hours") { w.setReminder([row], to: Date().addingTimeInterval(10800)) },
      ]
      if let tomorrow, let morning = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow) {
        reminders.append(action("Tomorrow at 9:00 AM") { w.setReminder([row], to: morning) })
      }
      if let monday = calendar.nextDate(after: .now, matching: DateComponents(hour: 9, minute: 0, second: 0, weekday: 2),
        matchingPolicy: .nextTime) {
        reminders.append(action("Next week (Mon 9:00 AM)") { w.setReminder([row], to: monday) })
      }
      reminders.append(tool("Choose date & time…", .reminder))
      if row.reminder != nil {
        reminders += [
          action("Snooze 10 min") { w.change([row], "snooze", .number(10)) },
          action("Snooze 1 hour") { w.change([row], "snooze", .number(60)) },
          action("Clear reminder") { w.setReminder([row], to: nil) },
        ]
      }
      items.append(group("Remind me", reminders))
      items.append(action(closed ? "Reopen" : "Complete") { w.toggle(row) })
      if w.filter.sort == nil, let index = cards.firstIndex(where: { $0.id == row.id }) {
        if index > 0 {
          items.append(action("Move up") { [weak self] in _ = self?.move(row, within: cards, column: column.id, to: index - 1) })
        }
        if index + 1 < cards.count {
          items.append(action("Move down") { [weak self] in _ = self?.move(row, within: cards, column: column.id, to: index + 1) })
        }
      }
      if row.canceled == nil { items.append(action("Cancel task") { w.change([row], "cancel") }) }
      let delete = action("Delete") { w.change([row], "trash") }
      delete.attributes = .destructive
      items.append(delete)
      return UIMenu(children: items)
    }
  }
#endif

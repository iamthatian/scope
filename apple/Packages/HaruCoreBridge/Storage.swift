import Foundation

enum Storage {
  static let autoCompleteParentKey = "HaruAutoCompleteParent"

  #if HARU_BENCH
    private static let benchQueryLock = NSLock()
    private static var benchQueryTotal = 0
    static var queryCount: Int {
      benchQueryLock.lock()
      defer { benchQueryLock.unlock() }
      return benchQueryTotal
    }
    static func resetQueryCount() {
      benchQueryLock.lock()
      benchQueryTotal = 0
      benchQueryLock.unlock()
    }
  #endif

  // Select the restored copy once per process. Switching a running window
  // could otherwise send an outstanding save to the wrong library.
  static func restoredKey(_ kind: Kind) -> String { "HaruRestoredCopy." + kind.rawValue }
  static let restoredCopies: [Kind: UUID] = Dictionary(uniqueKeysWithValues:
    Kind.allCases.compactMap { kind -> (Kind, UUID)? in
      guard let value = UserDefaults.standard.string(forKey: restoredKey(kind)),
        let id = UUID(uuidString: value) else { return nil }
      return (kind, id)
    })

  struct Request {
    let domain: String
    let path: String
    let operation: HaruOperation
    var index: String?
    let now: Date?
    let captureInbox: Bool
    var migration: Bool {
      if case .migrationSnapshot = operation { return true }
      return false
    }
    #if HARU_BENCH || (os(iOS) && DEBUG)
    init(benchmark domain: Kind, operation: HaruOperation, directory: URL) {
      self.domain = domain.rawValue
      self.path = directory.appending(path: "peer.sqlite").path
      self.operation = operation
      now = nil
      captureInbox = false
    }
    #endif
    init(_ domain: Kind, _ operation: HaruOperation, now: Date? = nil, captureInbox: Bool = false, restoring: UUID? = nil) throws {
      self.domain = domain.rawValue
      self.operation = operation
      self.now = now
      self.captureInbox = captureInbox
      if captureInbox {
        guard case .captureDraft = operation, domain == .tasks else { throw CocoaError(.fileWriteNoPermission) }
        path = try directory("Integration").appending(path: "capture.sqlite").path
        return
      }
      if let id = restoring ?? Storage.restoredCopies[domain] {
        path = try directory(domain.rawValue).appending(path: "Recovered-" + id.uuidString + ".sqlite").path
        if restoring == nil && !FileManager.default.fileExists(atPath: path) {
          throw CocoaError(.fileNoSuchFile)
        }
        switch operation {
        case .syncBind, .syncPending, .syncImport, .syncAck, .syncState:
          throw NSError(domain: "Haru", code: 1, userInfo: [NSLocalizedDescriptionKey: "Restored copies stay on this device."])
        default: return
        }
      }
      path = try directory(domain.rawValue).appending(path: domain.rawValue.lowercased() + ".sqlite").path
      #if os(macOS) && HARU_APP_GROUPS && !HARU_LIVE_TEST
        if !migration && !Kind.isTest
          && ProcessInfo.processInfo.environment["HARU_TEST_DIR"] == nil
        {
          try Storage.prepareLibrary(domain, destination: path)
        }
      #endif
      if domain != .journal {
        let cache = try directory("Integration").appending(path: "entities.sqlite").path
        #if !HARU_CIPHER_TEST && !HARU_LIVE_TEST
        if !Kind.isTest && Storage.benchmarkRoot == nil && ProcessInfo.processInfo.environment["HARU_TEST_DIR"] == nil {
          // This derived cache must never block local access to the primary store.
          do { try LibraryProtection.protectIndex(cache) }
          catch { return }
        }
        #endif
        index = cache
      }
    }
  }
  struct Packet: Codable, Equatable, Sendable {
    let name: String
    let payload: Data
  }
  struct Reply<T: Decodable>: Decodable {
    var snippets: [String: SearchExcerpt]?
    var hasMore: Bool?
    var names: [String]?
    var dataStatus: String?
    var recoveryIDs: [String]?
    var recoveryOnly: Bool?
    var media: [String: Data]?
    var name: String?
    var payload: Data?
    var records: [Packet]?
    var quarantined: Bool?
    var reason: String?
    var state: Data?
    var changed: Bool?
    var rows: [T]?
    var groups: [CollectionRecord]?
    var paths: [String: String]?
    var listTree: ListTreeSnapshot?
    var version: Int?
    var error: String?
  }
  static func perform<T: Decodable>(_ request: Request, as type: T.Type) throws -> Reply<T> {
    #if HARU_BENCH
      benchQueryLock.lock()
      benchQueryTotal += 1
      benchQueryLock.unlock()
    #endif
    let context = HaruContext(domain: request.domain, path: request.path, index: request.index,
      now: request.now?.timeIntervalSinceReferenceDate,
      autoCompleteParent: request.domain == Kind.tasks.rawValue
        ? UserDefaults.standard.bool(forKey: autoCompleteParentKey) : nil)
    var key: Data?
    if !request.migration, let kind = Kind(rawValue: request.domain) {
      key = try LibraryProtection.current(kind, captureInbox: request.captureInbox)?.databaseKey
    }
    let data: Data
    do {
      data = try haruExecute(operation: request.operation, context: context, key: key)
    } catch let failure as HaruFailure {
      switch failure {
      case .TaskDepth(_, let limit):
        throw NSError(domain: "Haru", code: 2, userInfo: [
          NSLocalizedDescriptionKey: String(localized: "Tasks can be nested up to \(limit) levels deep."),
          NSUnderlyingErrorKey: failure])
      case .Invalid(let message), .Conflict(let message), .Denied(let message), .Storage(let message):
        throw NSError(domain: "Haru", code: 1, userInfo: [NSLocalizedDescriptionKey: message,
          NSUnderlyingErrorKey: failure])
      }
    }
    let reply = try JSONDecoder().decode(Reply<T>.self, from: data)
    if let error = reply.error {
      throw NSError(domain: "Haru", code: 1, userInfo: [NSLocalizedDescriptionKey: error])
    }
    return reply
  }
  struct BoardEdit: Encodable, Sendable {
    var put: [String: BoardCard] = [:]
    var positions: [String: [CGFloat]] = [:]
    var remove: Set<String> = []

    // Only take the fast path for a pure board change. Draft saves may
    // also need to commit text, rich runs, or other note properties.
    static func between(_ old: Note, _ new: Note) -> Self? {
      var check = new
      check.board = old.board
      guard old.revision > 0, check == old, !old.trashed, old.board != new.board else { return nil }
      let prior = old.board ?? [:], next = new.board ?? [:]
      var edit = Self()
      edit.remove = Set(prior.keys).subtracting(next.keys)
      for (key, card) in next where prior[key] != card {
        if var moved = prior[key] {
          moved.x = card.x
          moved.y = card.y
          if moved == card {
            edit.positions[key] = [card.x, card.y]
            continue
          }
        }
        edit.put[key] = card
      }
      return edit
    }
  }

  static func editBoard(_ id: UUID, revision: Int, edit: BoardEdit, modified: Date,
                        media: [String: Data]? = nil, updateLinks: Bool = false) throws -> String? {
    let operation = HaruOperation.editBoard(id: id.uuidString, revision: Int64(revision),
      changes: try JSONEncoder().encode(edit), media: media?.mapValues { $0.base64EncodedString() })
    var request = try Request(.notes, operation, now: modified)
    if !updateLinks { request.index = nil }
    let reply = try perform(request, as: Note.self)
    notify_post(Kind.notes.scheme + ".changed")
    return reply.name
  }

  static func write<T: Entity>(_ row: T) throws {
    try write(row, in: T.domain)
  }
  @discardableResult static func write<T: Codable>(
    _ row: T, in domain: Kind, media: [String: Data]? = nil, properties: Bool = false,
    updateLinks: Bool = true, saved: ((T) -> Void)? = nil
  ) throws -> String? {
    let data = String(decoding: try JSONEncoder().encode(row), as: UTF8.self)
    let files = media?.mapValues { $0.base64EncodedString() }
    var request = try Request(domain, properties ? .saveProperties(data: data, media: files) : .save(data: data, media: files))
    if !updateLinks { request.index = nil }
    let reply = try perform(request, as: T.self)
    if let updated=reply.rows?.first {saved?(updated)}
    let token=reply.name
    notify_post(domain.scheme + ".changed")
    return token
  }
}

struct TaskAccess {
  static func derive(_ title: String, from ref: EntityRef) throws {
    var task = Todo(title: title, revision: 1)
    task.links = [EntityLink(source: task.ref, target: ref)]
    try Storage.write(task)
  }
  static func previews(for ref: EntityRef, day: Date? = nil, version: Int? = nil) throws
    -> Storage.Reply<TaskPreview>
  {
    let interval = day.flatMap { Calendar.current.dateInterval(of: .day, for: $0) }
    let request = try Storage.Request(.tasks, .previews(version: version.map(Int64.init),
      source: JSONEncoder().encode(ref), dayStart: interval?.start.timeIntervalSinceReferenceDate,
      dayEnd: interval?.end.timeIntervalSinceReferenceDate))
    return try Storage.perform(request, as: TaskPreview.self)
  }
  static func toggle(_ task: TaskPreview, from ref: EntityRef, day: Date?) throws {
    let interval = day.flatMap { Calendar.current.dateInterval(of: .day, for: $0) }
    let request = try Storage.Request(.tasks, .toggle(id: task.id.uuidString, revision: Int64(task.revision),
      source: JSONEncoder().encode(ref), dayStart: interval?.start.timeIntervalSinceReferenceDate,
      dayEnd: interval?.end.timeIntervalSinceReferenceDate), now: Date())
    _ = try Storage.perform(request, as: TaskPreview.self)
    notify_post(Kind.tasks.scheme + ".changed")
  }
}

extension Storage {
  private struct BoardOrder: Decodable {
    let requestedStages: Set<String>?
    let order: [UUID]
    let depth: [String: Int]
    let projectionRoots: Set<UUID>?
  }

  struct TaskPlan: Decodable {
    struct Insertion: Decodable {
      let index: Int
      let id: UUID
    }
    var boardInsertions: [Insertion]?
    var requestedStages: Set<String>?
    var stages: [String:String]?
    var children, milestones, effort: [String:[Int]]?
    var dependencyConflicts: [String:[String]]?
    var reverse: [String:[UUID]]?
    var upcoming: [String: Date]?
    var places: [String:PlaceAlert] = [:]
    var matrix: [[UUID]] = []
    var alerts: [String: [Date]] = [:]
    var reminders: [String: Date] = [:]
    struct Availability: Decodable, Equatable {
      let blockers: [String]
      let manual: Bool
      let predecessor: String?
    }
    var availabilityReasons: [String: Availability]?
    var blocked: Set<UUID> = []
    var order: [UUID] = []
    var depth: [String: Int] = [:]
    var projectionRoots: Set<UUID>?
    var progress: [String: [Int]] = [:]
  }
  fileprivate struct Timing: Encodable {
    let id: UUID
    let taskDate: TaskDate?
    let completed: Date?
    let pinned, trashed: Bool
    let collectionID, parentID: String?
    let reminder, canceled, deletedAt: Date?
    let alertMinutes: [Int]?
    let snoozedUntil: Date?
    let placeAlert:PlaceAlert?
    let dependencies: [String]?
    let waiting, someday, subscribed: Bool?
    let todayRank, listRank, position: Int?
    let status, milestoneID: String?
    let tagIDs: [String]?
    let priority, estimate, effort: Int?
    let recurrence: RepeatRule?
    let modified: Date
  }
  struct ScheduleQuery: Encodable {
    let action = "schedule"
    let dayEnd: Date
    let scope: String
    let sequential: [String]
    let includeClosed:Bool
    let rule: TaskRule?
    let dates: [String:Date]
    let workflows: [String:[Stage]]
    let deadlineEnds: [String:Date]
    let sort: String?
    let collectionIDs: [String]?
    let archivedCollections: [String]?
    var boardDelta: Bool?
    var boardOnly: Bool?
    fileprivate var rows: [Timing] = []

    func encoded() throws -> Data {
      let encoder = JSONEncoder()
      encoder.outputFormatting = .sortedKeys
      return try encoder.encode(self)
    }

    func run(_ tasks: [Todo], generation: Int?, cache: ScheduleCache?) throws -> TaskPlan {
      if let generation {
        let data = try encoded()
        if let plan = cache?.lookup(data, generation: generation) { return plan }
        if let plan = try Storage.localSchedule(data, generation: generation, boardOnly: boardOnly == true) {
          cache?.install(plan, request: data, generation: generation, query: self)
          return plan
        }
      }
      let rows = tasks.map {
          Timing(
            id: $0.id, taskDate: $0.taskDate,
            completed: $0.completed, pinned: $0.pinned, trashed: $0.trashed,
            collectionID: $0.collectionID, parentID: $0.parentID, reminder: $0.reminder,
            canceled: $0.canceled, deletedAt: $0.deletedAt, alertMinutes: $0.alertMinutes, snoozedUntil: $0.snoozedUntil, placeAlert:$0.placeAlert, dependencies: $0.dependencies, waiting: $0.waiting,
            someday: $0.someday, subscribed: $0.subscribed, todayRank: $0.todayRank, listRank: $0.listRank, position: $0.position,status:$0.status,milestoneID:$0.milestoneID,tagIDs:$0.tagIDs,priority:$0.priority,estimate:$0.estimate,effort:$0.effort,recurrence:$0.recurrence,modified:$0.modified)
        }
      let encoder = JSONEncoder()
      return try JSONDecoder().decode(TaskPlan.self, from: haruExecute(operation: .schedule(
        rows: encoder.encode(rows), scope: scope, dayEnd: dayEnd.timeIntervalSinceReferenceDate,
        sequential: sequential, rule: rule.map { try encoder.encode($0) }, dates: encoder.encode(dates),
        workflows: encoder.encode(workflows), deadlineEnds: encoder.encode(deadlineEnds),
        sort: sort, includeClosed: includeClosed, availability: nil), context: nil, key: nil))
    }
  }

  // A nil result means the database advanced. Never combine it with an older delta.
  static func localSchedule(_ data: Data, generation: Int, boardOnly: Bool = false) throws -> TaskPlan? {
    let request = try Request(.tasks, .localSchedule(version: Int64(generation),
      data: String(decoding: data, as: UTF8.self)))
    if boardOnly {
      guard let result = try perform(request, as: BoardOrder.self).rows?.first else { return nil }
      return TaskPlan(requestedStages: result.requestedStages, order: result.order, depth: result.depth,
        projectionRoots: result.projectionRoots)
    }
    return try perform(request, as: TaskPlan.self).rows?.first
  }
  // Shared by the two panes of one library. Keep only the last two projections,
  // never document bodies. Use the exact local-schedule request as the key so
  // date boundaries, filters and project settings participate in invalidation.
  final class ScheduleCache {
    fileprivate var generation: Int?
    // Keep the expensive unfiltered All projection across trips through
    // multiple other scopes. Exact encoded query and generation still apply.
    fileprivate var allTasks: (request: Data, plan: TaskPlan)?
    fileprivate var recent: [(request: Data, plan: TaskPlan)] = []

    func lookup(_ data: Data, generation: Int) -> TaskPlan? {
      guard self.generation == generation else { return nil }
      if let allTasks, allTasks.request == data { return allTasks.plan }
      return recent.first(where: { $0.request == data })?.plan
    }

    func install(_ plan: TaskPlan, request: Data, generation: Int, query: ScheduleQuery) {
      if self.generation != generation {
        allTasks = nil
        recent.removeAll()
        self.generation = generation
      }
      if query.boardOnly != true, query.scope == "All", !query.includeClosed, query.rule == nil, query.sort == nil {
        allTasks = (request, plan)
        return
      }
      if recent.count == 2 { recent.removeFirst() }
      recent.append((request, plan))
    }
  }

  static func schedule(_ tasks: [Todo], scope: String, until end: Date, sequential: [String] = [], filter: SearchFilter = SearchFilter(), workflows: [String:[Stage]] = [:], deadlineEnds:[String:Date] = [:], includeClosed:Bool=false, collectionIDs: [String]? = nil, archivedCollections: [String]? = nil, generation: Int? = nil, cache: ScheduleCache? = nil)
    throws -> TaskPlan
  {
    try scheduleQuery(scope: scope, until: end, sequential: sequential, filter: filter,
      workflows: workflows, deadlineEnds: deadlineEnds, includeClosed: includeClosed,
      collectionIDs: collectionIDs, archivedCollections: archivedCollections)
      .run(tasks, generation: generation, cache: cache)
  }

  static func scheduleQuery(scope: String, until end: Date, sequential: [String] = [], filter: SearchFilter = SearchFilter(), workflows: [String:[Stage]] = [:], deadlineEnds:[String:Date] = [:], includeClosed:Bool=false, collectionIDs: [String]? = nil, archivedCollections: [String]? = nil) -> ScheduleQuery
  {
    var dates = ["1":end]
    func boundaries(_ rule: TaskRule) {
      if let day = Int(rule.value), (-365...365).contains(day) {
        for offset in day...day+1 {
          dates[String(offset)] = Calendar.current.date(byAdding:.day,value:offset-1,to:end)
        }
      }
      rule.children?.forEach(boundaries)
    }
    if let rule = filter.rule {
      boundaries(rule)
      dates["now"] = Calendar.current.dateInterval(of: .minute, for: .now)?.start
    }
    return ScheduleQuery(
      dayEnd: end, scope: scope, sequential: sequential, includeClosed:includeClosed,rule:filter.rule,dates:dates,workflows:workflows,deadlineEnds:deadlineEnds,sort:filter.sort,
      collectionIDs: collectionIDs, archivedCollections: archivedCollections,
      rows: [])
  }
}

extension Storage {
  struct Heading {
    let title: String
    let level, offset: Int
  }
  static func outline(_ body: String) -> [Heading] {
    haruOutline(body: body).map {
      Heading(title: $0.title, level: Int($0.level), offset: Int($0.offset))
    }
  }
}

extension TaskAccess {
  static func titles(_ body: String) throws -> [String] {
    haruCaptureTitles(body: body)
  }
  @discardableResult static func create(_ tasks: [Todo], requestID: String? = nil, media: [String: Data] = [:]) throws -> String? {
    struct Batch: Encodable {
      let tasks: [Todo]
      let media: [String: Data]
    }
    let data = try media.isEmpty ? JSONEncoder().encode(tasks) : JSONEncoder().encode(Batch(tasks: tasks, media: media))
    let request = try Storage.Request(
      .tasks,
      .createTasks(
        data: String(decoding: data, as: UTF8.self),
        requestId: requestID))
    let token = try Storage.perform(request, as: Todo.self).name
    notify_post(Kind.tasks.scheme + ".changed")
    return token
  }
  static func duplicate(_ row: Todo) throws -> (UUID, String?) {
    let id = UUID()
    let request = try Storage.Request(.tasks, .duplicate(id: row.id.uuidString, revision: Int64(row.revision), data: id.uuidString), now: Date())
    let token = try Storage.perform(request, as: Todo.self).name
    notify_post(Kind.tasks.scheme + ".changed")
    return (id, token)
  }
}

struct ItemTarget: Encodable {
  let id: UUID
  let revision: Int
}
struct CollectionTarget: Encodable {
  let id: String
  let revision: Int
}
struct ScheduleEdit: Encodable {
  enum Edge: String, Encodable { case move, leading, trailing }
  let edge: Edge
  let days: Int
  var zone = TimeZone.current.identifier
}

enum TaskValue: Encodable {
  case interval(ScheduleEdit)
  case github(url: String, state: String)
  case block(TaskAccess.CalendarFields)
  case number(Int), stage(Stage)
  case taskDate(TaskDate)
  case taskDates([String: TaskDate])
  case date(Date)
  case rule(RepeatRule)
  case project(String)
  case text(String)
  case dependencies([String])
  func encode(to encoder: Encoder) throws {
    var box = encoder.singleValueContainer()
    switch self {
    case .interval(let edit): try box.encode(edit)
    case .github(let url, let state): try box.encode(["url": url, "state": state])
    case .block(let event): try box.encode(event)
    case .stage(let s): try box.encode(s)
    case .number(let n): try box.encode(n)
    case .taskDate(let d): try box.encode(d)
    case .taskDates(let dates): try box.encode(["byID": dates])
    case .date(let d): try box.encode(TaskDate(d))
    case .rule(let rule): try box.encode(rule)
    case .dependencies(let ids): try box.encode(ids)
    case .project(let id): try box.encode(id)
    case .text(let value): try box.encode(value)
    }
  }
}
struct TaskMoveSpec: Encodable {
  struct MatrixTarget: Encodable {
    let quadrant: Int
    let dayEnd: Date
  }

  var matrix: MatrixTarget?

  enum Field<T: Encodable>: Encodable {
    case unchanged
    case clear
    case set(T)

    func encode(to encoder: Encoder) throws {
      var box = encoder.singleValueContainer()
      switch self {
      case .unchanged: break
      case .clear: try box.encodeNil()
      case .set(let value): try box.encode(value)
      }
    }
  }

  var parent: Field<String> = .unchanged
  var project: Field<String> = .unchanged
  var stage: Stage? = nil
  var completeAll = false
  var section: Field<String> = .unchanged
  var priority: Field<Int> = .unchanged
  var schedule: Field<Date> = .unchanged
  var milestone: Field<String> = .unchanged
  var orderField: String? = nil
  var anchorID: String? = nil
  var after: Bool = false
  var siblingIDs: [String]? = nil

  private enum CodingKeys: String, CodingKey {
    case parent, project, stage, section, priority, schedule, milestone, completeAll, matrix
    case orderField, anchorID, after, siblingIDs
  }

  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encodeIfPresent(matrix, forKey: .matrix)
    switch parent {
    case .unchanged: break
    case .clear: try c.encodeNil(forKey: .parent)
    case .set(let v): try c.encode(v, forKey: .parent)
    }
    switch project {
    case .unchanged: break
    case .clear: try c.encodeNil(forKey: .project)
    case .set(let v): try c.encode(v, forKey: .project)
    }
    if let stage { try c.encode(stage, forKey: .stage) }
    if completeAll { try c.encode(true, forKey: .completeAll) }
    switch section {
    case .unchanged: break
    case .clear: try c.encodeNil(forKey: .section)
    case .set(let v): try c.encode(v, forKey: .section)
    }
    switch priority {
    case .unchanged: break
    case .clear: try c.encodeNil(forKey: .priority)
    case .set(let v): try c.encode(v, forKey: .priority)
    }
    switch schedule {
    case .unchanged: break
    case .clear: try c.encodeNil(forKey: .schedule)
    case .set(let v): try c.encode(TaskDate(v), forKey: .schedule)
    }
    switch milestone {
    case .unchanged: break
    case .clear: try c.encodeNil(forKey: .milestone)
    case .set(let v): try c.encode(v, forKey: .milestone)
    }
    if let orderField {
      try c.encode(orderField, forKey: .orderField)
      try c.encode(after, forKey: .after)
      if let anchorID { try c.encode(anchorID, forKey: .anchorID) }
      if let siblingIDs { try c.encode(siblingIDs, forKey: .siblingIDs) }
    }
  }
}

extension TaskAccess {
  static func change(_ rows: [Todo], _ command: String, _ value: TaskValue?) throws -> String? {
    let targets = rows.map { ItemTarget(id: $0.id, revision: $0.revision) }
    let request = try Storage.Request(.tasks, .taskChange(targets: JSONEncoder().encode(targets),
      command: command, value: value.map { try JSONEncoder().encode($0) }), now: Date())
    let token = try Storage.perform(request, as: Todo.self).name
    notify_post(Kind.tasks.scheme + ".changed")
    return token
  }

  static func move(_ rows: [Todo], spec: TaskMoveSpec) throws -> String? {
    let targets = rows.map { ItemTarget(id: $0.id, revision: $0.revision) }
    let request = try Storage.Request(.tasks, .taskChange(targets: JSONEncoder().encode(targets),
      command: "move", value: try JSONEncoder().encode(spec)), now: Date())
    let token = try Storage.perform(request, as: Todo.self).name
    notify_post(Kind.tasks.scheme + ".changed")
    return token
  }
}

extension TaskAccess {
  struct Block: Decodable {
    let title: String
    let start, end: Date
    let url: URL
  }
  static func calendarBlock(_ task: Todo, start: Date, minutes: Int? = nil) throws -> Block {
    let duration = try minutes.map { value -> UInt32 in
      guard let result = UInt32(exactly: value) else { throw CocoaError(.coderInvalidValue) }
      return result
    }
    let req = try Storage.Request(.tasks, .calendarBlock(id: task.id.uuidString,
      revision: Int64(task.revision), dayStart: start.timeIntervalSinceReferenceDate,
      minutes: duration))
    guard let block = try Storage.perform(req, as: Block.self).rows?.first else {
      throw CocoaError(.fileReadCorruptFile)
    }
    return block
  }
}

extension Storage {
  private struct NoteOrder: Encodable {
    struct Item: Encodable {
      let id: UUID
      let title: String
      let modified: Date
      let pinned: Bool
      let manualRank: Int?
    }
    let action = "noteOrder"
    let mode: String
    let rows: [Item]
  }
  static func noteOrder(_ rows: [Note], mode: String) throws -> [UUID] {
    let query = NoteOrder(
      mode: mode,
      rows: rows.map {
        .init(
          id: $0.id, title: mode == "title" ? $0.name : "", modified: $0.modified, pinned: $0.pinned,
          manualRank: $0.manualRank)
      })
    return try JSONDecoder().decode([UUID].self, from: haruExecute(
      operation: .noteOrder(rows: JSONEncoder().encode(query.rows), mode: mode), context: nil, key: nil))
  }
}

struct ProjectInsights:Decodable{
  struct Week:Decodable,Identifiable{
    var id:Date{start}
    let start:Date
    let count,added:Int
  }
  let weeks:[Week]
  let estimate:Int
  let actual:Double
  let forecast:Date?
  let workload:Int
  let stale:Int
  let statusTime:[String:Double]
}
struct TaskReport: Decodable {
  var reserved: Double?
  var estimates, ongoing: Int?
  var sessionCount = 0
  var longest = 0.0
  var skips = 0
  var insights:[String:ProjectInsights]?
  struct Interval: Decodable, Identifiable {
    let id: UUID
    let start, end: Date?
    let deadline: Date?
    let prerequisites:[UUID]
  }
  var timeline = [Interval]()
  struct Dependency: Decodable, Identifiable {
    let id: UUID
    let at: Date?
    let prerequisites: [UUID]
  }
  var dependencies = [Dependency]()
  var done = [UUID]()
  var planned = [UUID]()
  var focus: Double = 0
  var count = 0
  var board = [String: [UUID]]()
}
extension TaskAccess {
  static func report(day: Date, visible: [UUID]) throws -> TaskReport {
    guard let interval = Calendar.current.dateInterval(of: .weekOfYear, for: day) else {
      throw CocoaError(.coderInvalidValue)
    }
    let boundaries = (-7...1).compactMap {
      Calendar.current.date(byAdding: .weekOfYear, value: $0, to: interval.start)?.timeIntervalSinceReferenceDate
    }
    let req = try Storage.Request(.tasks, .review(dayStart: interval.start.timeIntervalSinceReferenceDate,
      dayEnd: interval.end.timeIntervalSinceReferenceDate, names: visible.map(\.uuidString),
      boundaries: boundaries), now: Date())
    return try Storage.perform(req, as: TaskReport.self).rows?.first ?? TaskReport()
  }
}

extension TaskAccess {
  struct CalendarFields: Codable, Equatable {
    let title: String
    let start: Date
    let minutes: Int
  }
  struct CalendarLink: Decodable {
    let name: String
    let id: UUID
  }
  struct CalendarDecision: Decodable, Equatable {
    let status: String
    let revision: Int
    let proposed: CalendarFields?
  }
  static func calendarLinks(_ command: String, link: CalendarLink? = nil, revision: Int? = nil,
                            event: CalendarFields? = nil) throws -> Storage.Request {
    try Storage.Request(.tasks, .calendarLinks(command: command, id: link?.id.uuidString,
      name: link?.name, data: event.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) },
      revision: revision.map(Int64.init)))
  }
}

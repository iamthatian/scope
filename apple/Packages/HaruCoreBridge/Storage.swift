import Foundation

enum Storage {
  struct Request: Encodable {
    let domain: String
    let path: String
    let action: String
    var requestID: UUID?
    var parseZone: String?
    var locale: String?
    var batch, prepend: Bool?
    var body, title, url, collectionID: String?
    var tagIDs: [String]?
    var planned: Date?
    var priority: Int?
    var projection: GraphProjection?
    var focus, direction, flow: String?
    var depth: Int?
    var hideCompleted: Bool?
    var ids, relations, domains: [String]?
    var targetRevision:Int?
    var projectID, destination: String?
    var copies: [String: String]?
    var targets: [ItemTarget]?
    var command: String?
    var value: TaskValue?
    var index: String?
    var media: [String: Data]?
    var bodies: [String]?
    var filter: SearchFilter?
    var data: String?
    var version: Int?
    var source: EntityRef?
    var location, length: Int?
    var minutes: Int?
    var boundaries:[Date]?
    var mood,activity,place:String?
    var dayStart: Date?
    var dayEnd: Date?
    var id: UUID?
    var revision: Int?
    var now: Date?
    var account: String?
    var name: String?
    var names: [String]?
    var state: Data?
    var payload: Data?
    #if HARU_BENCH || (os(iOS) && DEBUG)
    init(benchmark domain: Kind, action: String, directory: URL) {
      self.domain = domain.rawValue
      self.path = directory.appending(path: "peer.sqlite").path
      self.action = action
      if action.hasPrefix("sync") { account = "synthetic" }
    }
    #endif
    init(_ domain: Kind, _ action: String, captureInbox:Bool = false) throws {
      if captureInbox {
        guard action=="captureDraft",domain == .tasks else {throw CocoaError(.fileWriteNoPermission)}
        self.domain=domain.rawValue
        self.action=action
        self.path=try directory("Integration").appending(path:"capture.sqlite").path
        return
      }
      self.domain = domain.rawValue
      self.path = try directory(domain.rawValue).appending(
        path: domain.rawValue.lowercased() + ".sqlite"
      ).path
      self.action = action
      #if os(macOS) && HARU_APP_GROUPS && !HARU_LIVE_TEST
        if action != "migrationSnapshot" && !Kind.isTest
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
    var media: [String: Data]?
    var name: String?
    var payload: Data?
    var records: [Packet]?
    var state: Data?
    var changed: Bool?
    var rows: [T]?
    var groups: [CollectionRecord]?
    var paths: [String: String]?
    var version: Int?
    var error: String?
  }
  static func perform<T: Decodable>(_ request: Request, as type: T.Type) throws -> Reply<T> {
    let input = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
    let response:String
    if request.action != "migrationSnapshot",let kind=Kind(rawValue:request.domain),let protection=try LibraryProtection.current(kind, captureInbox:request.action == "captureDraft" && request.path.hasSuffix("/capture.sqlite")){
      response=haruProtectedCommand(input:input,key:protection.databaseKey)
    }else{response=haruCommand(input:input)}
    let data=Data(response.utf8)
    let reply = try JSONDecoder().decode(Reply<T>.self, from: data)
    if let error = reply.error {
      throw NSError(domain: "Haru", code: 1, userInfo: [NSLocalizedDescriptionKey: error])
    }
    return reply
  }
  static func write<T: Entity>(_ row: T) throws {
    try write(row, in: T.domain)
  }
  @discardableResult static func write<T: Codable>(
    _ row: T, in domain: Kind, media: [String: Data]? = nil, properties: Bool = false,
    updateLinks: Bool = true, saved: ((T) -> Void)? = nil
  ) throws -> String? {
    var request = try Request(domain, properties ? "saveProperties" : "save")
    if !updateLinks { request.index = nil }
    request.media = media
    request.data = String(decoding: try JSONEncoder().encode(row), as: UTF8.self)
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
    var request = try Storage.Request(.tasks, "previews")
    request.source = ref
    request.version = version
    if let day, let interval = Calendar.current.dateInterval(of: .day, for: day) {
      request.dayStart = interval.start
      request.dayEnd = interval.end
    }
    return try Storage.perform(request, as: TaskPreview.self)
  }
  static func toggle(_ task: TaskPreview, from ref: EntityRef, day: Date?) throws {
    var request = try Storage.Request(.tasks, "toggle")
    request.id = task.id
    request.revision = task.revision
    request.source = ref
    request.now = Date()
    if let day, let interval = Calendar.current.dateInterval(of: .day, for: day) {
      request.dayStart = interval.start
      request.dayEnd = interval.end
    }
    _ = try Storage.perform(request, as: TaskPreview.self)
    notify_post(Kind.tasks.scheme + ".changed")
  }
}

extension Storage {
  struct TaskPlan: Decodable {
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
    var blocked: Set<UUID> = []
    var order: [UUID] = []
    var depth: [String: Int] = [:]
    var progress: [String: [Int]] = [:]
  }
  private struct Timing: Encodable {
    let id: UUID
    let planned: Date?
    let start: Date?
    let date: Date?
    let completed: Date?
    let pinned, trashed: Bool
    let collectionID, parentID: String?
    let reminder, canceled: Date?
    let alertMinutes: [Int]?
    let snoozedUntil: Date?
    let placeAlert:PlaceAlert?
    let dependencies: [String]?
    let waiting, someday: Bool?
    let todayRank, position: Int?
    let status, milestoneID: String?
    let tagIDs: [String]?
    let priority, duration, effort: Int?
    let modified: Date
  }
  private struct ScheduleQuery: Encodable {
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
    var rows: [Timing]
  }
  static func schedule(_ tasks: [Todo], scope: String, until end: Date, sequential: [String] = [], filter: SearchFilter = SearchFilter(), workflows: [String:[Stage]] = [:], deadlineEnds:[String:Date] = [:], includeClosed:Bool=false, generation: Int? = nil)
    throws -> TaskPlan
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
    if let rule = filter.rule { boundaries(rule) }
    var query = ScheduleQuery(
      dayEnd: end, scope: scope, sequential: sequential, includeClosed:includeClosed,rule:filter.rule,dates:dates,workflows:workflows,deadlineEnds:deadlineEnds,sort:filter.sort,
      rows: [])
    if let generation {
      var request = try Request(.tasks, "localSchedule")
      request.version = generation
      request.data = String(decoding: try JSONEncoder().encode(query), as: UTF8.self)
      if let plan = try perform(request, as: TaskPlan.self).rows?.first { return plan }
    }
    query.rows = tasks.map {
        Timing(
          id: $0.id, planned: $0.planned, start: $0.start, date: $0.date,
          completed: $0.completed, pinned: $0.pinned, trashed: $0.trashed,
          collectionID: $0.collectionID, parentID: $0.parentID, reminder: $0.reminder,
          canceled: $0.canceled, alertMinutes: $0.alertMinutes, snoozedUntil: $0.snoozedUntil, placeAlert:$0.placeAlert, dependencies: $0.dependencies, waiting: $0.waiting,
          someday: $0.someday, todayRank: $0.todayRank, position: $0.position,status:$0.status,milestoneID:$0.milestoneID,tagIDs:$0.tagIDs,priority:$0.priority,duration:$0.duration,effort:$0.effort,modified:$0.modified)
      }
    let input = String(decoding: try JSONEncoder().encode(query), as: UTF8.self)
    return try JSONDecoder().decode(TaskPlan.self, from: Data(haruCommand(input: input).utf8))
  }
}

extension Storage {
  struct Heading: Decodable {
    let title: String
    let level, offset: Int
  }
  static func outline(_ body: String) -> [Heading] {
    guard let data = try? JSONEncoder().encode(["action": "outline", "body": body]) else {
      return []
    }
    let result = haruCommand(input: String(decoding: data, as: UTF8.self))
    return (try? JSONDecoder().decode([Heading].self, from: Data(result.utf8))) ?? []
  }
}

extension TaskAccess {
  static func titles(_ body: String) throws -> [String] {
    let data = try JSONEncoder().encode(["action": "captureTitles", "body": body])
    let result = haruCommand(input: String(decoding: data, as: UTF8.self))
    return try JSONDecoder().decode([String].self, from: Data(result.utf8))
  }
  @discardableResult static func create(_ tasks: [Todo]) throws -> String? {
    var request = try Storage.Request(.tasks, "createTasks")
    request.data = String(decoding: try JSONEncoder().encode(tasks), as: UTF8.self)
    let token = try Storage.perform(request, as: Todo.self).name
    notify_post(Kind.tasks.scheme + ".changed")
    return token
  }
  static func duplicate(_ row: Todo) throws -> (UUID, String?) {
    let id = UUID()
    var request = try Storage.Request(.tasks, "duplicate")
    request.id = row.id
    request.revision = row.revision
    request.data = id.uuidString
    request.now = Date()
    let token = try Storage.perform(request, as: Todo.self).name
    notify_post(Kind.tasks.scheme + ".changed")
    return (id, token)
  }
}

struct ItemTarget: Encodable {
  let id: UUID
  let revision: Int
}
enum TaskValue: Encodable {
  case github(url: String, state: String)
  case block(TaskAccess.CalendarFields)
  case number(Int), stage(Stage)
  case date(Date)
  case rule(RepeatRule)
  case project(String)
  case dependencies([String])
  func encode(to encoder: Encoder) throws {
    var box = encoder.singleValueContainer()
    switch self {
    case .github(let url, let state): try box.encode(["url": url, "state": state])
    case .block(let event): try box.encode(event)
    case .stage(let s): try box.encode(s)
    case .number(let n): try box.encode(n)
    case .date(let d): try box.encode(d)
    case .rule(let rule): try box.encode(rule)
    case .dependencies(let ids): try box.encode(ids)
    case .project(let id): try box.encode(id)
    }
  }
}
extension TaskAccess {
  static func change(_ rows: [Todo], _ command: String, _ value: TaskValue?) throws -> String? {
    var request = try Storage.Request(.tasks, "taskChange")
    request.command = command
    request.value = value
    request.targets = rows.map { ItemTarget(id: $0.id, revision: $0.revision) }
    request.now = Date()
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
    var req = try Storage.Request(.tasks, "calendarBlock")
    req.id = task.id
    req.revision = task.revision
    req.dayStart = start
    req.minutes = minutes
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
    let command = String(decoding: try JSONEncoder().encode(query), as: UTF8.self)
    return try JSONDecoder().decode([UUID].self, from: Data(haruCommand(input: command).utf8))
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
  var sessionCount = 0
  var longest = 0.0
  var skips = 0
  var insights:[String:ProjectInsights]?
  struct Interval: Decodable, Identifiable {
    let id: UUID
    let start,end: Date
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
    var req = try Storage.Request(.tasks, "review")
    let interval = Calendar.current.dateInterval(of: .weekOfYear, for: day)
    req.dayStart = interval?.start
    req.dayEnd = interval?.end
    req.names = visible.map(\.uuidString)
    if let start=interval?.start {
      req.boundaries=(-7...1).compactMap{Calendar.current.date(byAdding:.weekOfYear,value:$0,to:start)}
    }
    req.now=Date()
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
    var req = try Storage.Request(.tasks, "calendarLinks")
    req.command = command
    req.name = link?.name
    req.id = link?.id
    req.revision = revision
    if let event { req.data = String(decoding: try JSONEncoder().encode(event), as: UTF8.self) }
    return req
  }
}

import Foundation

enum Kind: String, Codable, CaseIterable {
  case tasks = "Tasks"
  case notes = "Notes"
  case journal = "Journal"
  var singular: String {
    switch self {
    case .tasks: "task"
    case .notes: "note"
    case .journal: "entry"
    }
  }

}

struct InputOption: Codable, Sendable {
  let kind, id, name: String
  let domain: Kind
  var tags: [String]?
  var destination: String?
  var insert: String?
}

struct EntityRef: Codable, Equatable, Hashable {
  let domain: Kind
  let id: UUID
}

struct EntityLink: Codable, Equatable, Identifiable {
  var id = UUID()
  let source: EntityRef
  let target: EntityRef
  enum Relation: String, Codable { case derivedFrom, related }
  var relation: Relation = .derivedFrom
}

protocol Entity: Codable, Identifiable, Equatable where ID == UUID {
  var links: [EntityLink] { get set }
  static var domain: Kind { get }
  var name: String { get }
  var body: String { get set }
  var revision: Int { get set }
  var modified: Date { get set }
  mutating func clearLegacyGroup()
  var collectionID: String? { get set }
  var tagIDs: [String]? { get set }
  var trashed: Bool { get set }
}
extension Entity {
  var referenceText: String { Self.domain.scheme + "://" + Self.domain.singular + "/" + id.uuidString }
  mutating func clearLegacyGroup() {}
  var ref: EntityRef { EntityRef(domain: Self.domain, id: id) }
}
protocol Pinnable: Entity { var pinned: Bool { get set } }
protocol Written: Entity {}

struct PlaceAlert: Codable, Equatable {
  let latitude, longitude: Double
  var radius: Int
  var leaving: Bool
}
struct Todo: Pinnable {
  static let domain = Kind.tasks
  var id = UUID()
  var title: String
  var body = ""
  mutating func clearLegacyGroup() { project = "" }
  var project = ""
  var date: Date?  // Existing on-disk key for deadline
  var planned: Date?
  var start: Date?
  var duration: Int?
  var priority: Int?
  var parentID: String?
  var recurrence: RepeatRule?
  var history: [Occurrence]?
  var focusStart: Date?
  var pomodoro: Int?
  var sessions: [WorkSession]?
  var reminder, canceled: Date?
  var alertMinutes: [Int]?
  var snoozedUntil: Date?
  var placeAlert: PlaceAlert?
  var dependencies: [String]?
  var waiting, someday: Bool?
  var todayRank: Int?
  var section, status: String?
  var effort, position, boardRank: Int?
  var milestone: Bool?
  var milestoneID, duplicateOf, githubURL: String?
  var githubWatch: Bool?
  var githubState: String?
  var activity: [TaskEvent]?
  var created: Date? = Date()
  var autoFinish: Bool?
  var completed: Date?
  var pinned = false
  var trashed = false
  var modified = Date()
  var revision = 0
  var collectionID: String?
  var tagIDs: [String]?
  var links: [EntityLink] = []
  var name: String { title.isEmpty ? "Untitled task" : title }
}
struct BoardCard: Codable, Equatable, Sendable {
  var text: String
  var x, y: CGFloat
  var note, target: String?
  var image: String?
  var ink: [[CGFloat]]?
  var weight: CGFloat?
  var pigment: String?
  var pressure: [CGFloat]?
}

struct Note: Pinnable, Written {
  var board: [String: BoardCard]?
  static let domain = Kind.notes
  var id = UUID()
  var title = ""
  var body = ""
  mutating func clearLegacyGroup() { folder = "" }
  var folder = ""
  var aliases: [String]?
  var properties: [NoteProperty]?
  var manualRank: Int?
  var archived: Bool?
  var pinned = false
  var trashed = false
  var modified = Date()
  var revision = 0
  var collectionID: String?
  var tagIDs: [String]?
  var links: [EntityLink] = []
  private var firstLine: Substring {
    body.drop(while: { $0.isWhitespace }).prefix(title.isEmpty ? 80 : title.count + 1)
      .prefix(while: { !$0.isNewline })
  }
  var name: String {
    if !title.isEmpty { return title }
    let line = firstLine
    return line.isEmpty ? "Untitled note" : String(line)
  }

  func listPreview(matching query: String) -> String? {
    let line = firstLine
    let rest: Substring
    if title.isEmpty || line == title {
      rest = body[line.endIndex...]
    } else {
      rest = body[...]
    }
    let content = rest.drop(while: { $0.isWhitespace })
    guard !content.isEmpty else { return nil }
    if query.isEmpty { return String(content.prefix(180)) }
    return String(String(content).passage(matching: query).prefix(180))
  }
}
struct Entry: Written {
  static let domain = Kind.journal
  var id = UUID()
  var date: Date
  var favorite: Bool?
  var mood,place:String?
  var activities:[String]?
  var tracking: String?
  var body = ""
  var trashed = false
  var modified = Date()
  var revision = 0
  var collectionID: String?
  var tagIDs: [String]?
  var links: [EntityLink] = []
  var name: String { date.formatted(date: .long, time: .omitted) }
}

struct TaskPreview: Decodable, Identifiable, Equatable {
  let historical, canceled: Bool
  let id: UUID
  let title: String
  let completed: Date?
  let revision: Int
  let trashed: Bool
}

enum GroupKind: String, Codable, CaseIterable, Identifiable {
  case project, area, folder, journal, tag, template, search
  var id: Self { self }
  var label: String { rawValue.capitalized }
  var parentKind: Self? {
    switch self {
    case .project: .area
    case .folder, .tag: self
    default: nil
    }
  }
}
extension Kind {
  var primary: GroupKind {
    switch self {
    case .tasks: .project
    case .notes: .folder
    case .journal: .journal
    }
  }
}
struct TaskEvent: Codable, Equatable {
  var key, from, to: String
  var at: Date
}
struct TaskRule: Codable, Equatable, Identifiable {
  var id = UUID()
  var field = "available"
  var op = "is"
  var value = ""
  var exclude = false
  var children: [TaskRule]?
}
extension TaskRule{
  var valid:Bool{
    if let children{return !children.isEmpty && children.allSatisfy{$0.valid}}
    if op=="empty"{return true}
    switch field {
    case "duration":return (1...Int(Int32.max)).contains(Int(value) ?? 0)
    case "effort":return (1...13).contains(Int(value) ?? 0)
    case "tag","milestoneID","collectionID","status":return !value.isEmpty
    default:return true
    }
  }
}
struct Stage: Codable, Equatable, Identifiable {
  var id = UUID().uuidString
  var name, category: String
  var color = "mint"
  var hidden = false
  static let standard = [
    Stage(id:"backlog", name:"Backlog",category:"backlog",color:"gray"),
    Stage(id:"ready", name:"Ready",category:"ready",color:"blue"),
    Stage(id:"started", name:"In progress",category:"started",color:"orange"),
    Stage(id:"done", name:"Done",category:"done"),
    Stage(id:"canceled", name:"Canceled",category:"canceled",color:"gray",hidden:true)
  ]
}
struct Milestone: Codable, Equatable, Identifiable {
  var id = UUID().uuidString
  var name = ""
  var target: Date?
}
struct ProjectRule: Codable, Equatable, Identifiable {
    var id = UUID().uuidString
    var enabled = true
    var trigger = "githubMerged"
    var stage: String?
    var minimumPriority: Int?
    var actions = [TaskRuleAction()]
}
struct TaskRuleAction: Codable, Equatable, Identifiable {
    var id = UUID()
    var kind = "complete"
    var destination: String?
    var priority: Int?
    var minutes: Int?
}

struct StageRule: Codable, Equatable, Identifiable {
  var id = UUID().uuidString
  var stage: String
  var action = "priority"
  var amount = 2
}
struct ProjectPlan: Codable, Equatable {
  var rules: [StageRule]?
  var automations: [ProjectRule]?
  var summary = ""
  var status = "Active"
  var health = "On track"
  var start, target: Date?
  var priority = 0
  var labels = ""
  var stages = Stage.standard
  var milestones = [Milestone]()
  var requires = [String]()
  var note = ""
  var startFocus = false
  var readyOnUnblock = false
  var archiveDays = 0
  var scale: String?
  var deadlineLead: Int?
}
struct SearchExcerpt: Decodable, Sendable {
  let text: String
  let start, length: Int
}

struct SearchFilter: Codable, Equatable {
  var pageSize, pageOffset, pageVersion: Int?
  var text = ""
  var tag, collection: String?
  var start, end: Date?
  var filesOnly = false
  var titleOnly = false
  var starred = false
  var descendants: Bool?
  var rule: TaskRule?
  var sort, grouping, layout: String?
  var favorite: Bool?
  var advanced: Bool {
    collection != nil || start != nil || end != nil || filesOnly || titleOnly || starred
      || descendants == true
  }
}
struct CollectionRecord: Codable, Identifiable, Equatable {
  var id = "group:" + UUID().uuidString
  var kind: GroupKind
  var removed: Bool?
  var sequential: Bool?
  var recurrence: RepeatRule?
  var filter: SearchFilter?
  var planning: ProjectPlan?
  var blueprint: String?
  var projectTemplate: Bool?
  var exclusiveChildren, retired: Bool?
  var mergedInto: String?
  var name: String
  var parentID: String?
  var revision = 0
  var body = ""
}
struct Catalog: Codable {
  var records: [CollectionRecord] = []
  var paths: [String: String] = [:]
  func label(_ id: String?) -> String {
    guard let id else { return "" }
    return paths[id] ?? "Unavailable"
  }
  func groups(_ kind: GroupKind, includeArchived: Bool = false) -> [CollectionRecord] {
    records.filter { $0.kind == kind && $0.removed != true && $0.blueprint == nil && $0.mergedInto == nil && (includeArchived || $0.retired != true) }.sorted {
      label($0.id).localizedStandardCompare(label($1.id)) == .orderedAscending
    }
  }
}
struct LibraryArchive<T: Entity>: Codable {
  let domain: Kind
  let format: Int
  let groups: [CollectionRecord]
  let items: [T]
  var media: [String: Data]?
}

extension String {
  func passage(matching query: String) -> String {
    guard let hit = Writing.occurrence(query, in: self), let match = Range(hit, in: self) else {
      return self
    }
    let start = index(match.lowerBound, offsetBy: -32, limitedBy: startIndex) ?? startIndex
    return (start == startIndex ? "" : "…")
      + self[start...].prefix(180).replacingOccurrences(of: "\n", with: " ")
  }
}

struct RepeatRule: Codable, Equatable {
  var calendar: String?
  var anchor: Date
  var cursor: Date
  var zone = TimeZone.current.identifier
  var index = 0
  var interval = 1
  var unit = "week"
  var days = 21
  var after = false
  var reset = true
  var limit: Int?
  var until: Date?
}
struct Occurrence: Codable, Equatable {
  let scheduled, at: Date
  let skipped: Bool
}

struct NoteProperty: Codable, Equatable, Identifiable {
  var id = UUID()
  var name = ""
  var kind = "text"
  var value = ""
}
struct NoteRelations: Decodable {
  var incoming: [UUID] = []
  var outgoing: [UUID] = []
  var mentions: [UUID] = []
  var duplicates: [UUID] = []
}

struct WorkSession: Codable, Equatable { let start, end: Date }

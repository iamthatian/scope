import Foundation
import os

/// Signposts and lightweight counters shared by the editor pipeline.
/// Signposts correlate with Instruments (Points of Interest / Time Profiler);
/// counters make the benchmark runner and regression assertions reproducible.
final class HaruEditorStats: @unchecked Sendable {
  static let shared = HaruEditorStats()

  struct Snapshot: Codable, Equatable, Sendable {
    let counters: [String: UInt64]
    let durationsNanoseconds: [String: UInt64]
  }

  private let lock = NSLock()
  private var counters: [String: UInt64] = [:]
  private var durations: [String: UInt64] = [:]
  private init() {}

  func add(_ name: String, count: UInt64) {
    guard count != 0 else { return }
    lock.lock()
    defer { lock.unlock() }
    counters[name, default: 0] &+= count
  }

  func addDuration(_ name: String, nanoseconds: UInt64) {
    lock.lock()
    defer { lock.unlock() }
    durations[name, default: 0] &+= nanoseconds
  }

  func snapshot() -> Snapshot {
    lock.lock()
    defer { lock.unlock() }
    return Snapshot(counters: counters, durationsNanoseconds: durations)
  }

  func reset() {
    lock.lock()
    defer { lock.unlock() }
    counters.removeAll(keepingCapacity: true)
    durations.removeAll(keepingCapacity: true)
  }
}

enum HaruEditorTrace {
  static let signposter = OSSignposter(subsystem: "Haru", category: "Editor")

  struct Interval {
    let name: StaticString
    let state: OSSignpostIntervalState
    let start: UInt64

    func end() {
      let nanos = DispatchTime.now().uptimeNanoseconds &- start
      HaruEditorTrace.signposter.endInterval(name, state)
      HaruEditorStats.shared.addDuration(String(describing: name), nanoseconds: nanos)
    }
  }

  static func begin(_ name: StaticString) -> Interval {
    let state = signposter.beginInterval(name, id: signposter.makeSignpostID())
    return Interval(
      name: name, state: state, start: DispatchTime.now().uptimeNanoseconds)
  }

  @discardableResult
  static func measure<T>(_ name: StaticString, _ body: () throws -> T) rethrows -> T {
    let interval = begin(name)
    defer { interval.end() }
    return try body()
  }

  static func count(_ name: String, _ amount: UInt64 = 1) {
    HaruEditorStats.shared.add(name, count: amount)
  }
}

enum Kind: String, Codable, CaseIterable {
  case tasks = "Tasks"
  case notes = "Notes"
  case journal = "Journal"
  func entityURL(_ id: UUID, canonical: Bool = false) -> URL {
    // Kind and UUID guarantee a valid canonical URL. Test apps have isolated schemes.
    var parts = URLComponents(string: haruEntityUrl(domain: rawValue, id: id.uuidString)!)!
    if !canonical { parts.scheme = scheme }
    return parts.url!
  }

  func entityID(_ url: URL, canonical: Bool = false) -> UUID? {
    let base = "haru-" + rawValue.lowercased()
    guard url.scheme == (canonical ? base : scheme),
      var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
    else { return nil }
    parts.scheme = base
    guard let target = parts.string, let id = haruEntityId(domain: rawValue, target: target)
    else { return nil }
    return UUID(uuidString: id)
  }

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

enum AttachmentKind: String, Codable, Equatable, Sendable {
  case image, pdf, audio, video, file, sealed
}

struct AttachmentRecord: Codable, Equatable, Identifiable, Sendable {
  var id: String
  var key: String
  var name: String
  var kind: AttachmentKind
  var uti: String?
  var bytes: Int?
  var width: Int?
  var height: Int?
  var displayFraction: Double?
  var duration: Double?
  var created: Date?
  var transcript: String?
}

struct DocumentEmbed: Codable, Equatable, Sendable {
  var offset: Int
  var id: String
}

protocol Entity: Codable, Identifiable, Equatable where ID == UUID {
  var links: [EntityLink] { get set }
  static var domain: Kind { get }
  var name: String { get }
  var body: String { get set }
  var richVersion: SemanticVersion? { get set }
  var richBlocks: SemanticBlocks? { get set }
  var richDocumentV3: SemanticDocumentV3? { get set }
  var attachments: [String: AttachmentRecord]? { get set }
  var embeds: [DocumentEmbed]? { get set }
  var revision: Int { get set }
  var modified: Date { get set }
  mutating func clearLegacyGroup()
  var collectionID: String? { get set }
  var tagIDs: [String]? { get set }
  var trashed: Bool { get set }
  var deletedAt: Date? { get set }
  var trashedWith: String? { get set }
}
extension Entity {
  var referenceText: String { Self.domain.entityURL(id).absoluteString }
  mutating func clearLegacyGroup() {}
  var ref: EntityRef { EntityRef(domain: Self.domain, id: id) }
  var orderedAttachments: [AttachmentRecord] {
    (attachments ?? [:]).values.sorted {
      ($0.created ?? .distantPast, $0.id) < ($1.created ?? .distantPast, $1.id)
    }
  }
  var embeddedAttachmentIDs: Set<String> {
    Set((embeds ?? []).map(\.id)).union((self as? Todo)?.comments?.flatMap { $0.attachmentIDs ?? [] } ?? [])
  }
  var hasAnyAttachments: Bool {
    !(attachments ?? [:]).isEmpty || body.contains("](haru-file:")
  }
}
protocol Pinnable: Entity { var pinned: Bool { get set } }
protocol Written: Entity {}

struct PlaceAlert: Codable, Equatable {
  let latitude, longitude: Double
  var radius: Int
  var leaving: Bool
}
struct TaskReference: Codable, Equatable, Hashable {
  let namespace: String
  let number: Int
}

struct Todo: Pinnable {
  var habitOwner: String?
  var taskReference: TaskReference?
  static let domain = Kind.tasks
  var id = UUID()
  var title: String
  var body = ""
  var richVersion: SemanticVersion?
  var richBlocks: SemanticBlocks?
  var richDocumentV3: SemanticDocumentV3?
  var attachments: [String: AttachmentRecord]?
  var embeds: [DocumentEmbed]?
  mutating func clearLegacyGroup() { project = "" }
  var project = ""
  var taskDate: TaskDate?
  var estimate: Int?
  var legacySchedule: LegacySchedule?
  var priority: Int?
  var parentID: String?
  var recurrence: RepeatRule?
  var history: [Occurrence]?
  var focusStart: Date?
  var focusPausedAt: Date?
  var countdownMinutes: Int?
  var pomodoro: Int?
  var sessions: [WorkSession]?
  var reminder, canceled: Date?
  var alertMinutes: [Int]?
  var snoozedUntil: Date?
  var placeAlert: PlaceAlert?
  var dependencies: [String]?
  var waiting, someday: Bool?
  var todayRank, listRank: Int?
  var section, status, previousActiveStatus: String?
  var effort, position, boardRank: Int?
  var milestone: Bool?
  var milestoneID, duplicateOf, githubURL: String?
  var githubWatch: Bool?
  var githubState: String?
  var activity: [TaskEvent]?
  var comments: [TaskComment]?
  var subscribed: Bool?
  var created: Date? = Date()
  var autoFinish: Bool?
  var rollupAt: Date?
  var completed: Date?
  var pinned = false
  var trashed = false
  var deletedAt: Date?
  var trashedWith: String?
  var modified = Date()
  var revision = 0
  var collectionID: String?
  var tagIDs: [String]?
  var links: [EntityLink] = []
  var name: String { title.isEmpty ? "Untitled task" : title }
  var isSubscribed: Bool { subscribed != false }
}
struct Note: Pinnable, Written {
  var board: [String: BoardCard]?
  static let domain = Kind.notes
  var id = UUID()
  var title = ""
  var body = ""
  var richVersion: SemanticVersion?
  var richBlocks: SemanticBlocks?
  var richDocumentV3: SemanticDocumentV3?
  var attachments: [String: AttachmentRecord]?
  var embeds: [DocumentEmbed]?
  mutating func clearLegacyGroup() { folder = "" }
  var folder = ""
  var aliases: [String]?
  var properties: [NoteProperty]?
  var manualRank: Int?
  var archived: Bool?
  var pinned = false
  var trashed = false
  var deletedAt: Date?
  var trashedWith: String?
  var modified = Date()
  var revision = 0
  var collectionID: String?
  var tagIDs: [String]?
  var links: [EntityLink] = []
  private var firstLine: Substring {
    body.drop(while: { $0.isWhitespace || $0 == "\u{fffc}" })
      .prefix(title.isEmpty ? 80 : title.count + 1)
      .prefix(while: { !$0.isNewline })
  }
  var name: String {
    if !title.isEmpty { return title }
    let line = firstLine.replacingOccurrences(of: "\u{fffc}", with: "").trimmingCharacters(in: .whitespaces)
    return line.isEmpty ? "Untitled note" : line
  }

  func listPreview(matching query: String) -> String? {
    let line = firstLine
    let rest: Substring
    if title.isEmpty || line == title {
      rest = body[line.endIndex...]
    } else {
      rest = body[...]
    }
    let content = rest.drop(while: { $0.isWhitespace || $0 == "\u{fffc}" })
    guard !content.isEmpty else { return nil }
    if query.isEmpty {
      // Keep subsequent paragraphs and their Markdown out of a two-line list preview.
      let lineText = String(content.prefix(180).prefix(while: { !$0.isNewline }))
        .replacingOccurrences(of: "\u{fffc}", with: "")
        .trimmingCharacters(in: .whitespaces)
      return lineText.isEmpty ? nil : lineText
    }
    return String(String(content).replacingOccurrences(of: "\u{fffc}", with: "").passage(matching: query).prefix(180))
  }
}
struct MoodObservation: Codable, Equatable, Identifiable, Sendable {
  var id: String = UUID().uuidString
  var mood: String
  var recordedAt: Date = Date()
}

struct PlaceEntry: Codable, Equatable, Identifiable, Sendable {
  var id: String = UUID().uuidString
  var name: String
  var address: String?
  var latitude: Double?
  var longitude: Double?
  var recordedAt: Date?
  var providerName: String?
  var providerURL: String?

  var hasCoordinate: Bool {
    guard let lat = latitude, let lon = longitude else { return false }
    return (-90.0...90.0).contains(lat) && (-180.0...180.0).contains(lon)
  }
}

struct Entry: Written {
  static let domain = Kind.journal
  var id = UUID()
  var date: Date
  var title: String?
  var favorite: Bool?
  var mood, place: String?
  var moods: [MoodObservation]?
  var places: [PlaceEntry]?
  var activities: [String]?
  var tracking: String?
  var body = ""
  var richVersion: SemanticVersion?
  var richBlocks: SemanticBlocks?
  var richDocumentV3: SemanticDocumentV3?
  var attachments: [String: AttachmentRecord]?
  var embeds: [DocumentEmbed]?
  var trashed = false
  var deletedAt: Date?
  var trashedWith: String?
  var modified = Date()
  var revision = 0
  var collectionID: String?
  var tagIDs: [String]?
  var links: [EntityLink] = []

  var trimmedTitle: String {
    (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
  }

  var hasCustomTitle: Bool { !trimmedTitle.isEmpty }

  var name: String {
    hasCustomTitle ? trimmedTitle : date.formatted(date: .long, time: .omitted)
  }

  var resolvedMoods: [MoodObservation] {
    if let moods, !moods.isEmpty { return moods }
    if let mood = mood?.trimmingCharacters(in: .whitespacesAndNewlines), !mood.isEmpty {
      return [MoodObservation(id: "legacy-\(id.uuidString)", mood: mood, recordedAt: date)]
    }
    return []
  }

  var resolvedPlaces: [PlaceEntry] {
    if let places, !places.isEmpty { return places }
    guard let raw = place?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
      return []
    }
    let parts = raw.components(separatedBy: " @ ")
    let label = parts.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? raw
    var lat: Double?
    var lon: Double?
    if parts.count >= 2, let coordPart = parts.last {
      let nums = coordPart.split(separator: ",")
      if nums.count == 2,
        let parsedLat = Double(nums[0].trimmingCharacters(in: .whitespaces)),
        let parsedLon = Double(nums[1].trimmingCharacters(in: .whitespaces)),
        (-90.0...90.0).contains(parsedLat), (-180.0...180.0).contains(parsedLon)
      {
        lat = parsedLat
        lon = parsedLon
      }
    }
    return [
      PlaceEntry(
        id: "legacy-\(id.uuidString)",
        name: label.isEmpty ? "Pinned place" : label,
        latitude: lat,
        longitude: lon,
        recordedAt: date)
    ]
  }

  var primaryPlaceLabel: String? {
    resolvedPlaces.first?.name
  }

  /// Preview text stripped of raw file attachment links and object replacement characters.
  func cleanPreview(matching query: String = "") -> String {
    var text = body
    if text.contains("](haru-file:") {
      text = text.replacingOccurrences(
        of: #"\!?\[[^\]]*\]\(haru-file:[^)]+\)"#, with: "", options: .regularExpression)
    }
    if text.contains("\u{fffc}") {
      text = text.replacingOccurrences(of: "\u{fffc}", with: "")
    }
    let stripped = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !stripped.isEmpty else { return "" }
    return query.isEmpty ? stripped : stripped.passage(matching: query)
  }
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
  case project, area, folder, journal, tag, template, search, habit, habitDay
  var id: Self { self }
  var label: String { self == .project ? "List" : rawValue.capitalized }
  var parentKind: Self? {
    switch self {
    case .project, .folder, .tag: self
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
  var tagSingular: String { self == .tasks ? "label" : "tag" }
  var tagPlural: String { self == .tasks ? "labels" : "tags" }
  var tagTitle: String { self == .tasks ? "Label" : "Tag" }
  var tagPluralTitle: String { self == .tasks ? "Labels" : "Tags" }
  func groupLabel(_ group: GroupKind) -> String {
    group == .tag ? tagTitle : group.label
  }
  func groupPluralLabel(_ group: GroupKind) -> String {
    group == .tag ? tagPluralTitle : group.label + "s"
  }
  func groupingDisplayName(_ mode: String) -> String {
    self == .tasks && mode == "Tag" ? "Label" : mode
  }
}
struct TaskEvent: Codable, Equatable {
  var key, from, to: String
  var at: Date
}
struct TaskComment: Codable, Equatable, Identifiable {
  var runs: [RichRun]?
  var attachmentIDs: [String]?
  var embeds: [DocumentEmbed]?
  var id: String = UUID().uuidString
  var body: String
  var at: Date = Date()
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
  private indirect enum Predicate: Hashable {
    case leaf(String, String, String, Bool)
    case group(String, Bool, Set<Predicate>)
    case ordered(String, String, String, Bool, [Predicate])
  }

  private var predicate: Predicate {
    guard let children else { return .leaf(field, op, value, exclude) }
    if op == "all" || op == "any" {
      let terms = Set(children.map(\.predicate))
      if !exclude, terms.count == 1, let term = terms.first { return term }
      return .group(op, exclude, terms)
    }
    return .ordered(field, op, value, exclude, children.map(\.predicate))
  }

  func semanticallyEquals(_ other: TaskRule) -> Bool {
    predicate == other.predicate
  }
}
struct Stage: Codable, Equatable, Identifiable {
  var id = UUID().uuidString
  var name, category: String
  var color = "mint"
  var hidden = false
  static let standard = [
    Stage(id:"backlog", name:"Backlog",category:"backlog",color:"gray"),
    Stage(id:"ready", name:"Todo",category:"ready",color:"gray"),
    Stage(id:"prepared", name:"Ready",category:"ready",color:"teal"),
    Stage(id:"started", name:"In progress",category:"started",color:"blue"),
    Stage(id:"review", name:"In review",category:"started",color:"purple"),
    Stage(id:"done", name:"Done",category:"done",color:"green"),
    Stage(id:"canceled", name:"Canceled",category:"canceled",color:"gray"),
    Stage(id:"duplicate", name:"Duplicate",category:"canceled",color:"gray")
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
  var status: String?
  var health: String?
  var start, target: Date?
  var priority: Int?
  var labels = ""
  var workflowEnabled: Bool?
  var workflowScheme: String?
  var stages = Stage.standard
  var milestones = [Milestone]()
  var requires = [String]()
  var note = ""
  var startFocus = false
  var readyOnUnblock = false
  var archiveDays = 0
  var scale: String?
  var deadlineLead: Int?

  /// Whether this project explicitly or implicitly enables a workflow scheme.
  /// - `workflowEnabled == false` or `workflowScheme == "none"` -> `false`
  /// - `workflowEnabled == true` or non-empty `workflowScheme != "none"` -> `true`
  /// - Legacy fallback when neither flag is present: `true` iff `stages` is non-empty.
  var hasWorkflow: Bool {
    if let workflowEnabled { return workflowEnabled }
    if let workflowScheme { return !workflowScheme.isEmpty && workflowScheme != "none" }
    return !stages.isEmpty
  }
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
  var hasCriteria: Bool {
    !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || tag != nil || advanced
      || rule != nil
  }
  /// Returns only the filtering predicates, stripping display/layout/navigation metadata.
  var criteriaOnly: SearchFilter {
    SearchFilter(
      text: text,
      tag: tag,
      collection: collection,
      start: start,
      end: end,
      filesOnly: filesOnly,
      titleOnly: titleOnly,
      starred: starred,
      descendants: descendants,
      rule: rule
    )
  }
  func semanticallyMatchesCriteria(_ other: SearchFilter) -> Bool {
    let a = criteriaOnly
    let b = other.criteriaOnly
    guard a.text == b.text,
      a.start == b.start, a.end == b.end, a.filesOnly == b.filesOnly,
      a.titleOnly == b.titleOnly, a.starred == b.starred, (a.descendants ?? false) == (b.descendants ?? false)
    else { return false }
    // Legacy tag and list constraints are conjuncts of the rule expression.
    func expression(_ criteria: Self) -> TaskRule? {
      var terms: [TaskRule] = []
      if let rule = criteria.rule {
        if rule.op == "all", !rule.exclude, let children = rule.children { terms = children }
        else { terms = [rule] }
      }
      if let tag = criteria.tag { terms.append(TaskRule(field: "tag", value: tag)) }
      if let list = criteria.collection { terms.append(TaskRule(field: "collectionID", value: list)) }
      return terms.count > 1 ? TaskRule(op: "all", children: terms) : terms.first
    }
    switch (expression(a), expression(b)) {
    case (nil, nil): return true
    case let (lhs?, rhs?): return lhs.semanticallyEquals(rhs)
    default: return false
    }
  }
}
struct TaskViewPresentation: Codable, Equatable {
  var sort: String?
  var grouping: String?
  var boardGrouping: String?
  var boardLanes: String?
  var boardDetails: Bool?  // Legacy combined display preference.
  var listProperties: Set<String>?
  var boardProperties: Set<String>?
  var boardHidden: Bool?
  var hiddenBoardColumns: [String: Set<String>]?
  var timelineGroup: String?
  var timelineColors: Bool?
  var timelineWeekends: Bool?
  var timelineCompleted: Bool?
  var timelineScale: Double?
  var layout: String = "List"
  var includeSublists: Bool = true
  var showHabits: Bool?
  var habitsCollapsed: Bool?
  var showCompleted: Bool = false
  var nestSubtasks: Bool?

  // Compare effective values without rewriting the stored representation.
  var comparable: Self {
    var result = self
    result.boardGrouping = boardGrouping ?? "Status"
    result.boardLanes = boardLanes ?? "None"
    result.boardHidden = boardHidden ?? false
    result.hiddenBoardColumns = hiddenBoardColumns ?? [:]
    result.timelineColors = timelineColors ?? true
    result.timelineWeekends = timelineWeekends ?? true
    result.timelineCompleted = timelineCompleted ?? false
    result.showHabits = showHabits ?? true
    result.habitsCollapsed = habitsCollapsed ?? false
    result.nestSubtasks = nestSubtasks ?? true
    func migrated(_ values: Set<String>?) -> Set<String>? {
      values.map { Set($0.subtracting(["status"]).map { ["planned", "due"].contains($0) ? "date" : $0 }) }
    }
    result.listProperties = migrated(listProperties)
    result.boardProperties = migrated(boardProperties)
    result.boardDetails = boardProperties == nil ? boardDetails ?? true : nil
    return result
  }
}

// Day keys are local Gregorian dates, never elapsed multiples of 24 hours.
struct HabitGoal: Codable, Equatable {
  enum Schedule: String, Codable { case daily, weekdays, weekly }
  enum Unit: String, Codable { case count, minutes }
  var from = dayKey(.now)
  var schedule = Schedule.daily
  var weekdays: [Int] = []
  var target = 1
  var unit = Unit.count
  var firstWeekday = Calendar.current.firstWeekday

  static func dayKey(_ date: Date, zone: TimeZone = .current) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let parts = calendar.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
  }
}

struct HabitStep: Codable, Identifiable, Equatable {
  var id = UUID()
  var title: String
}

struct HabitDefinition: Codable, Equatable {
  var steps: [HabitStep]?
  var goals: [HabitGoal]
  var details = ""
  var paused = false
  var listID: String?
  var detailRuns: [RichRun]?
  var endDay: String?
  var plannedMinute: Int?
  var reminderMinute: Int?
  var duration: Int?
  var labels: [String]?
  var connections: [UUID]?
  var plans: [String: Int]?
  var skippedDays: [String]?
  var sourceTask: UUID?
  var stopped: Bool?

  func goal(on day: String) -> HabitGoal? { goals.last { $0.from <= day } }
}

struct HabitCheckIn: Codable, Equatable {
  let habitID: String
  let day: String
  var amount: Int
  var zone = TimeZone.current.identifier
  var recorded = Date()
  var focusSessions: [String: Int]?
  var completedSteps: [UUID]?
}

struct ListInheritance: Codable, Equatable {
  var identifiers: Bool?
  var workflow: Bool?
  var sequential: Bool?
  var rules: Bool?

  var isEmpty: Bool {
    identifiers != true && workflow != true && sequential != true && rules != true
  }
}

struct CollectionRecord: Codable, Identifiable, Equatable {
  var habit: HabitDefinition?
  var checkIn: HabitCheckIn?
  // Current prefix first, followed by retired prefixes reserved for lookup.
  var identifierPrefixes: [String]?
  var retiredTaskNumbers: [Int]?
  var identifiersDisabled, showIdentifiers: Bool?
  var inheritSettings: ListInheritance?
  var id = "group:" + UUID().uuidString
  var kind: GroupKind
  var created: Date? = Date()
  var removed: Bool?
  var trashed: Bool?
  var archived: Bool?
  var archivedWith: String?
  var deletedAt: Date?
  var trashedWith: String?
  var sequential: Bool?
  var recurrence: RepeatRule?
  var filter: SearchFilter?
  // Legacy task searches without a scope belong to All tasks.
  var viewScope: String?
  var viewPresentation: TaskViewPresentation?
  var viewPosition: Double?
  var attachments: [String: AttachmentRecord]?
  var summaryEmbeds: [DocumentEmbed]?
  var summaryRuns: [RichRun]?
  var planning: ProjectPlan?
  var blueprint: String?
  var projectTemplate: Bool?
  var exclusiveChildren, retired: Bool?
  var mergedInto: String?
  var color: String?
  var icon: String?
  var position: Int?
  var name: String
  var parentID: String?
  var revision = 0
  var body = ""
}
struct ListTreeNode: Codable, Equatable {
  var id: String
  var parentID: String?
  var depth: Int
  var position: Int?
  var children: [String]
  var ancestors: [String]
  var descendantIDs: [String]
  var subtreeHeight: Int
}
struct ListTreeSnapshot: Codable, Equatable {
  var maxDepth: Int = 4
  var roots: [String] = []
  var nodes: [String: ListTreeNode] = [:]
}
enum LabelScope: Hashable, Sendable {
  case library
}

struct LabelCreationRequest: Sendable {
  let name: String
  let colorID: String
  var scope: LabelScope = .library
}

struct Catalog: Codable {
  func labels(in scope: LabelScope = .library) -> [CollectionRecord] {
    switch scope {
    case .library: groups(.tag)
    }
  }

  func label(named name: String, in scope: LabelScope = .library) -> CollectionRecord? {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    return labels(in: scope).first { $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame }
  }


  static let maxListDepth = 4
  var records: [CollectionRecord] = []
  var paths: [String: String] = [:]
  var listTree: ListTreeSnapshot?
  func label(_ id: String?) -> String {
    guard let id else { return "" }
    return paths[id] ?? "Unavailable"
  }
  /// Shortest unambiguous name for a collection: returns the leaf name when
  /// unique among active collections of the same kind, or `Parent / Leaf`
  /// when another active collection shares the leaf name.
  func shortLabel(_ id: String?) -> String {
    guard let id else { return "" }
    guard let record = records.first(where: { $0.id == id }) else {
      return paths[id] ?? "Unavailable"
    }
    let leaf = record.name
    let duplicates = records.filter {
      $0.kind == record.kind && $0.removed != true && $0.trashed != true
        && $0.archived != true && $0.retired != true && $0.mergedInto == nil
        && $0.name.caseInsensitiveCompare(leaf) == .orderedSame
    }
    if duplicates.count <= 1 {
      return leaf
    }
    if let parentID = record.parentID,
       let parent = records.first(where: { $0.id == parentID }) {
      return "\(parent.name) / \(leaf)"
    }
    return paths[id] ?? leaf
  }
  func groups(_ kind: GroupKind, includeArchived: Bool = false) -> [CollectionRecord] {
    records.filter {
      $0.kind == kind && $0.removed != true && $0.trashed != true && $0.blueprint == nil
        && $0.mergedInto == nil
        && (includeArchived || ($0.retired != true && $0.archived != true))
    }.sorted {
      label($0.id).localizedStandardCompare(label($1.id)) == .orderedAscending
    }
  }
  func archivedLists() -> [CollectionRecord] {
    records.filter {
      $0.kind == .project && $0.archived == true && $0.trashed != true && $0.removed != true
        && $0.archivedWith == nil
    }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
  }
  func archivedListIDs() -> Set<String> {
    Set(
      records.filter {
        $0.kind == .project && $0.archived == true && $0.trashed != true && $0.removed != true
      }.map(\.id))
  }
  // Resolve the ordered tree against one active-record index per outline.
  var activeProjects: [String: CollectionRecord] {
    Dictionary(uniqueKeysWithValues: groups(.project).map { ($0.id, $0) })
  }
  func listChildren(of parentID: String?, using index: [String: CollectionRecord]? = nil) -> [CollectionRecord] {
    let active = index ?? activeProjects
    if let tree = listTree {
      let ids = parentID.flatMap { tree.nodes[$0]?.children } ?? (parentID == nil ? tree.roots : [])
      let resolved = ids.compactMap { active[$0] }
      if !resolved.isEmpty || (parentID == nil ? tree.roots.isEmpty : tree.nodes[parentID!] != nil) {
        return resolved
      }
    }
    return active.values.filter { record in
      if let parentID { return record.parentID == parentID }
      guard let parent = record.parentID else { return true }
      return active[parent] == nil
    }.sorted { a, b in
      let pa = a.position ?? Int.max
      let pb = b.position ?? Int.max
      if pa != pb { return pa < pb }
      let cmp = a.name.localizedStandardCompare(b.name)
      if cmp != .orderedSame { return cmp == .orderedAscending }
      return a.id < b.id
    }
  }
  func listDepth(of id: String) -> Int {
    if let d = listTree?.nodes[id]?.depth { return d }
    let active = Dictionary(uniqueKeysWithValues: groups(.project).map { ($0.id, $0) })
    var depth = 0
    var seen = Set<String>()
    var cur: String? = id
    while let at = cur, active[at] != nil, seen.insert(at).inserted {
      depth += 1
      cur = active[at]?.parentID
    }
    return min(depth, Self.maxListDepth)
  }
  func listSubtreeHeight(of id: String) -> Int {
    if let h = listTree?.nodes[id]?.subtreeHeight { return h }
    let kids = listChildren(of: id)
    if kids.isEmpty { return 1 }
    return 1 + (kids.map { listSubtreeHeight(of: $0.id) }.max() ?? 0)
  }
  func listAncestors(of id: String) -> [CollectionRecord] {
    let active = Dictionary(uniqueKeysWithValues: groups(.project).map { ($0.id, $0) })
    if let ids = listTree?.nodes[id]?.ancestors {
      return ids.compactMap { active[$0] }
    }
    var out = [CollectionRecord]()
    var seen = Set([id])
    var cur = active[id]?.parentID
    while let pid = cur, let node = active[pid], seen.insert(pid).inserted {
      out.append(node)
      cur = node.parentID
    }
    return out.reversed()
  }
  func listDescendantIDs(of id: String) -> [String] {
    if let ids = listTree?.nodes[id]?.descendantIDs { return ids }
    var out = [String]()
    func walk(_ parent: String) {
      for child in listChildren(of: parent) {
        out.append(child.id)
        walk(child.id)
      }
    }
    walk(id)
    return out
  }
  func listSubtreeIDs(of id: String) -> Set<String> {
    var set = Set([id])
    set.formUnion(listDescendantIDs(of: id))
    return set
  }
  func canCreateChildList(under parentID: String?) -> Bool {
    guard let parentID else { return true }
    let limit = listTree?.maxDepth ?? Self.maxListDepth
    let depth = listDepth(of: parentID)
    return depth > 0 && depth < limit
  }
  func canMoveList(_ id: String, to parentID: String?) -> Bool {
    guard activeGroup(id) != nil else { return false }
    guard let parentID else { return true }
    if parentID == id { return false }
    guard activeGroup(parentID) != nil else { return false }
    if listSubtreeIDs(of: id).contains(parentID) { return false }
    let limit = listTree?.maxDepth ?? Self.maxListDepth
    return listDepth(of: parentID) + listSubtreeHeight(of: id) <= limit
  }
  func trashedGroups(_ kind: GroupKind) -> [CollectionRecord] {
    records.filter {
      $0.kind == kind && $0.trashed == true && $0.removed != true && $0.trashedWith == nil
    }.sorted {
      ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast)
    }
  }
  func activeGroup(_ id: String?) -> CollectionRecord? {
    guard let id, !id.isEmpty else { return nil }
    return records.first {
      $0.id == id && $0.trashed != true && $0.removed != true && $0.archived != true
    }
  }
  func taskIdentifiers(for task: Todo) -> [String] {
    guard let reference = task.taskReference,
      let prefixes = anyGroup(reference.namespace)?.identifierPrefixes else { return [] }
    return prefixes.map { "\($0)-\(reference.number)" }
  }

  func identifier(for task: Todo, inList: Bool = false) -> String? {
    guard let reference = task.taskReference, let project = anyGroup(reference.namespace),
      project.identifiersDisabled != true, let prefix = project.identifierPrefixes?.first,
      !inList || project.showIdentifiers == true
    else { return nil }
    return "\(prefix)-\(reference.number)"
  }

  enum InheritableListSetting {
    case identifiers, workflow, sequential, rules
  }

  func effectiveProject(for id: String?, setting: InheritableListSetting) -> CollectionRecord? {
    guard let id, !id.isEmpty else { return nil }
    var currentID: String? = id
    var seen = Set<String>()
    while let cur = currentID, seen.insert(cur).inserted, let record = anyGroup(cur) {
      let inherits: Bool = switch setting {
      case .identifiers: record.inheritSettings?.identifiers == true
      case .workflow: record.inheritSettings?.workflow == true
      case .sequential: record.inheritSettings?.sequential == true
      case .rules: record.inheritSettings?.rules == true
      }
      if inherits, let parentID = record.parentID, anyGroup(parentID) != nil {
        currentID = parentID
        continue
      }
      return record
    }
    return anyGroup(id)
  }

  /// Returns the effective workflow stages for a list/project, or `nil` when
  /// no workflow scheme is active (binary completion mode).
  func effectiveWorkflowStages(for id: String?) -> [Stage]? {
    guard let id, !id.isEmpty,
      let project = effectiveProject(for: id, setting: .workflow),
      let plan = project.planning,
      plan.hasWorkflow
    else { return nil }
    return plan.stages.isEmpty ? Stage.standard : plan.stages
  }

  /// Whether tasks in this list/project use a configurable workflow scheme.
  func hasWorkflow(for id: String?) -> Bool {
    effectiveWorkflowStages(for: id) != nil
  }

  func effectiveStages(for id: String?) -> [Stage] {
    effectiveWorkflowStages(for: id) ?? Stage.standard
  }

  func effectiveSequential(for id: String?) -> Bool {
    effectiveProject(for: id, setting: .sequential)?.sequential == true
  }

  func effectiveRulesPlan(for id: String?) -> ProjectPlan? {
    effectiveProject(for: id, setting: .rules)?.planning
  }

  func anyGroup(_ id: String?) -> CollectionRecord? {
    guard let id, !id.isEmpty else { return nil }
    return records.first { $0.id == id }
  }
  func children(of parentID: String?, kind: GroupKind, includeArchived: Bool = false)
    -> [CollectionRecord]
  {
    let all = groups(kind, includeArchived: includeArchived)
    let activeIDs = Set(all.map(\.id))
    return all.filter { record in
      if let parentID { return record.parentID == parentID }
      guard let parent = record.parentID else { return true }
      return !activeIDs.contains(parent)
    }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
  }
  func descendants(of id: String, kind: GroupKind) -> Set<String> {
    let all = groups(kind, includeArchived: true)
    var seen = Set<String>()
    var stack = [id]
    while let current = stack.popLast() {
      for child in all where child.parentID == current && seen.insert(child.id).inserted {
        stack.append(child.id)
      }
    }
    return seen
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
    guard let hit = Writing.occurrence(query, in: self) else { return self }
    return passage(around: hit)
  }
  func passage(around hit: NSRange) -> String {
    guard let match = Range(hit, in: self) else { return self }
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
  var taskDate: TaskDate?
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

struct RichRun: Codable, Equatable, Hashable, Sendable {
  var kind: String
  var start: Int
  var length: Int
  var value: String
  var range: NSRange { NSRange(location: start, length: length) }
  var key: NSAttributedString.Key { Self.key(kind) }

  func apply(to text: NSMutableAttributedString, in span: NSRange) {
    if kind == "payload", value.first == "{", let table = HaruTableBlock.fromPayload(value) {
      // Separate instances keep adjacent equal tables independently editable.
      for offset in span.location..<NSMaxRange(span) {
        text.addAttribute(key, value: HaruTablePayload(table: table, encoded: value),
          range: NSRange(location: offset, length: 1))
      }
    } else {
      text.addAttribute(key, value: value, range: span)
    }
  }
  static func key(_ kind: String) -> NSAttributedString.Key { .init("HaruRich." + kind) }
}

struct RichDocument: Equatable {
  var body: String
  var runs: [RichRun]
  var embeds: [DocumentEmbed]

  init(body: String, runs: [RichRun]?, embeds: [DocumentEmbed], renderObjects: Bool = true) {
    self.body = body
    self.embeds = embeds
    self.runs = runs ?? []
    defer { if renderObjects { collapseObjects() } }
    guard runs == nil, !body.isEmpty else { return }
    guard let doc = Self.importMarkdown(body, offsets: embeds.map { UInt64(clamping: $0.offset) }) else { return }
    self.body = doc.body
    self.runs = doc.richRuns
    for i in embeds.indices { self.embeds[i].offset = doc.offsets[i] }
  }

  struct Imported: Decodable, Sendable {
    let body: String
    let richRuns: [RichRun]
    let offsets: [Int]
  }

  static func importMarkdown(_ body: String, offsets: [UInt64]) -> Imported? {
    let json = haruImportRich(body: body, offsets: offsets)
    guard let doc = try? JSONDecoder().decode(Imported.self, from: Data(json.utf8)),
      doc.offsets.count == offsets.count else { return nil }
    return doc
  }

  // Use normal fence runs so older clients and Markdown export keep the source.
  static func rendersFence(_ value: String) -> Bool {
    ["mermaid", "math", "mathjax", "latex", "tex"].contains(value.lowercased())
  }

  // Browsers often offer HTML that wraps Markdown examples in a generic code block.
  static func prefersRendererSource(_ text: String) -> Bool {
    isMermaid(text) || text.range(
      of: #"(?im)^\s*(?:(?:```|~~~)\s*(?:mermaid|mathjax|tex|latex|math)\s*$|\$\$|\\(?:\[|\(|begin\{|frac\{|sqrt\{|sum\b|int\b))"#,
      options: .regularExpression) != nil
  }

  // Require a diagram declaration to avoid converting ordinary prose.
  static func isMermaid(_ text: String) -> Bool {
    guard text.utf8.count <= 1048576 else { return false }
    // Inspect only the declaration. Mermaid receives the complete, unmodified source.
    var body = text[...]
    if body.first == "\u{feff}" { body = body.dropFirst() }
    var hasHeader = false
    while true {
      body = body.drop(while: { $0.isWhitespace })
      let line = body.prefix(while: { !$0.isNewline })
      if body.hasPrefix("%%{") {
        guard let end = body.range(of: "}%%") else { return false }
        body = body[end.upperBound...]
      } else if body.hasPrefix("%%") {
        body = body[line.endIndex...]
      } else if !hasHeader && line.trimmingCharacters(in: .whitespaces) == "---" {
        hasHeader = true
        body = body[line.endIndex...]
        while true {
          guard !body.isEmpty else { return false }
          body = body.drop(while: { $0.isNewline })
          let entry = body.prefix(while: { !$0.isNewline })
          body = body[entry.endIndex...]
          if entry.trimmingCharacters(in: .whitespaces) == "---" { break }
        }
      } else {
        break
      }
    }
    let lines = body.prefix(1024).split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty && !$0.hasPrefix("%%") }
    guard let first = lines.first else { return false }
    if first.range(of: #"^(?:graph|flowchart)\s+(?:TB|TD|BT|RL|LR)(?:\s|;|$)"#, options: .regularExpression) != nil {
      return lines.count > 1 || first.contains(";") || first.contains("--")
    }
    let declaration = first.prefix { !$0.isWhitespace && $0 != ";" }
    let kinds: Set<String> = ["sequenceDiagram","classDiagram","stateDiagram","stateDiagram-v2",
      "erDiagram","journey","gantt","pie","quadrantChart","requirementDiagram","gitGraph",
      "mindmap","timeline","zenuml","sankey-beta","xychart-beta","xychart","block-beta",
      "packet-beta","architecture-beta","kanban","C4Context","C4Container","C4Component","C4Dynamic","C4Deployment"]
    guard kinds.contains(String(declaration)) else { return false }
    if ["pie", "timeline", "journey", "kanban", "mindmap", "gantt"].contains(String(declaration)),
       first != String(declaration) && !first.hasPrefix("pie title ") && !first.hasPrefix("pie showData") { return false }
    return lines.count > 1 || first.contains(";")
  }

  /// Explicit semantic context at an insertion boundary. A caret is a boundary,
  /// not a character; resolve it from the paragraph that will receive input.
  enum InsertionContext: Equatable {
    case body
    case heading(level: Int)
    case code(language: String)
    case list(indent: Int)
    case quote
  }

  private static let trailingBreakKey = NSAttributedString.Key("HaruTrailingBreak")

  static func logicalLength(of storage: NSAttributedString) -> Int {
    let len = storage.length
    guard len >= 2 else { return len }
    let ns = (storage as? NSMutableAttributedString)?.mutableString ?? (storage.string as NSString)
    guard ns.character(at: len - 1) == 0x200B,
      storage.attribute(trailingBreakKey, at: len - 1, effectiveRange: nil) != nil
    else { return len }
    return len - 1
  }

  static func insertionContext(in storage: NSAttributedString, at index: Int) -> InsertionContext {
    let length = logicalLength(of: storage)
    guard length > 0 else { return .body }
    let ns = (storage as? NSMutableAttributedString)?.mutableString ?? (storage.string as NSString)
    let loc = min(max(0, index), length)

    // The paragraph that will receive inserted characters.
    let startsParagraph = loc > 0 && ns.character(at: loc - 1) == 10
    let paragraphStart: Int
    if startsParagraph {
      paragraphStart = loc
    } else {
      paragraphStart = ns.paragraphRange(for: NSRange(location: min(loc, length - 1), length: 0)).location
    }

    // Semantic block membership is stored per character. For an empty
    // paragraph (including a trailing newline at EOF), inherit context only
    // from the preceding paragraph terminator.
    if paragraphStart >= length {
      guard loc > 0 else { return .body }
      let attrs = storage.attributes(at: length - 1, effectiveRange: nil)
      if attrs[RichRun.key("payload")] == nil,
        let lang = attrs[RichRun.key("fence")] as? String
      {
        return .code(language: lang)
      }
      if attrs[RichRun.key("payload")] == nil,
        attrs[RichRun.key("quote")] != nil,
        attrs[RichRun.key("tableHeader")] == nil,
        attrs[RichRun.key("tableRow")] == nil
      {
        return .quote
      }
      return .body
    }
    let attrs = storage.attributes(at: paragraphStart, effectiveRange: nil)
    if attrs[RichRun.key("payload")] == nil,
      let lang = attrs[RichRun.key("fence")] as? String
    {
      return .code(language: lang)
    }
    let line = ns.paragraphRange(for: NSRange(location: paragraphStart, length: 0))
    let contentEnd = line.length > 0 && ns.character(at: NSMaxRange(line) - 1) == 10
      ? NSMaxRange(line) - 1 : NSMaxRange(line)
    if let level = (attrs[RichRun.key("heading")] as? String).flatMap(Int.init) {
      return .heading(level: level)
    }
    if line.location >= contentEnd {
      return attrs[RichRun.key("quote")] == nil ? .body : .quote
    }
    if attrs[RichRun.key("quote")] != nil { return .quote }
    var i = line.location
    var spaces = 0
    while i < contentEnd, ns.character(at: i) == 32 || ns.character(at: i) == 9 {
      spaces += ns.character(at: i) == 9 ? 2 : 1
      i += 1
    }
    if i < contentEnd {
      let ch = ns.character(at: i)
      if ch == 0x2022 || ch == 0x2610 || ch == 0x2611 {
        return .list(indent: spaces / 2)
      }
      if ch >= 48 && ch <= 57 {
        var j = i
        while j < contentEnd, ns.character(at: j) >= 48 && ns.character(at: j) <= 57 { j += 1 }
        if j < contentEnd, ns.character(at: j) == 46 || ns.character(at: j) == 41,
          j + 1 < contentEnd, ns.character(at: j + 1) == 32
        {
          return .list(indent: spaces / 2)
        }
      }
    }
    return .body
  }

  static func isCode(_ storage: NSAttributedString, at index: Int) -> Bool {
    if case .code = insertionContext(in: storage, at: index) { return true }
    return false
  }

  // Only infer bare diagram and TeX snippets on paste, never from ordinary stored text.
  static func pasted(_ body: String, runs: [RichRun]? = nil, embeds: [DocumentEmbed] = []) -> Self {
    let expr = body.first?.isWhitespace == true || body.last?.isWhitespace == true
      ? body.trimmingCharacters(in: .whitespacesAndNewlines) : body
    // A standalone diagram is one attachment. Avoid building a megabyte of
    // attributed Markdown and then immediately replacing it with a single glyph.
    if runs == nil, embeds.isEmpty {
      var diagram: String?
      if isMermaid(expr) {
        diagram = body
      } else if expr.utf8.count > 16384, let first = expr.firstIndex(where: \.isNewline),
        let last = expr.lastIndex(where: \.isNewline), first < last {
        let fence = String(expr.suffix(3))
        if ["```", "~~~"].contains(fence), expr[..<first].lowercased() == fence + "mermaid",
          expr[expr.index(after:last)...] == fence {
          let content = expr[expr.index(after:first)..<last]
          if content.range(of:fence,options:.literal) == nil { diagram = String(content) }
        }
      }
      if let diagram, diagram.range(of:"\u{fffc}",options:.literal) == nil, let encoded = try? JSONEncoder().encode(diagram) {
        return Self(body: "\u{fffc}", runs: [
          RichRun(kind: "fence", start: 0, length: 1, value: "mermaid"),
          RichRun(kind: "payload", start: 0, length: 1, value: String(decoding: encoded, as: UTF8.self))
        ], embeds: [], renderObjects: false)
      }
    }
    if runs == nil, expr.range(of: #"\\begin\{(?:tikzpicture|tikzcd|circuitikz|axis|semilogxaxis|semilogyaxis|loglogaxis)\}"#, options: .regularExpression) != nil {
      return Self(body: body, runs: nil, embeds: embeds)
    }
    if runs == nil, expr.range(of: #"^\\(?:newcommand|renewcommand|providecommand|def|DeclareMathOperator|begin\{tikzpicture\}|tikz|documentclass|usetikzlibrary|usepackage|draw|filldraw|fill|node|coordinate|path|foreach)(?![a-zA-Z])"#, options: .regularExpression) != nil {
      return Self(body: body, runs: nil, embeds: embeds)
    }
    if runs == nil, embeds.isEmpty, !body.contains("\u{fffc}"), !expr.contains("$"),
       !expr.contains(#"\("#), !expr.contains(#"\["#), !expr.contains("\u{60}"),
       expr.range(of: #"^\\[A-Za-z]+(?:\*?\{|[_^\[(]|$)|^[\p{L}\d +*/^_{}()=-]{1,64}[=+*/-]\s*\\[A-Za-z]+|^\\(?:sum|int|prod|lim|left|sin|cos|tan|alpha|beta|gamma|theta|pi|infty|partial|nabla)\b"#, options: .regularExpression) != nil {
      let start = (body as NSString).range(of: expr).location
      return Self(body: body, runs: [RichRun(kind: "math", start: start, length: expr.utf16.count, value: "2")], embeds: [])
    }
    // Standalone pasted URL becomes a clickable semantic link without changing visible text.
    if runs == nil, embeds.isEmpty, !expr.isEmpty,
      !expr.contains(where: { $0.isWhitespace || $0.isNewline }),
      let url = URL(string: expr),
      let scheme = url.scheme?.lowercased(),
      (["http", "https", "haru"].contains(scheme) && !(url.host ?? "").isEmpty) || scheme == "mailto"
    {
      let start = (body as NSString).range(of: expr).location
      if start != NSNotFound {
        return Self(
          body: body,
          runs: [RichRun(kind: "url", start: start, length: expr.utf16.count, value: expr)],
          embeds: []
        )
      }
    }
    return Self(body: body, runs: runs, embeds: embeds)
  }

  // One TextKit character per object. Its source stays in an independent
  // semantic run so clipboard, undo, sync and export never depend on pixels.
  private mutating func collapseObjects() {
    // 1. Collapse contiguous tableHeader + tableRow lines into a single \u{fffc} table object
    // carrying `tableHeader` (alignment code) + `payload` (typed table).
    let headerRuns = runs.filter { $0.kind == "tableHeader" }.sorted { $0.start > $1.start }
    if !headerRuns.isEmpty && runs.contains(where: { $0.kind == "tableRow" }) {
      // Descending replacements leave all earlier UTF-16 positions intact.
      // Bridge the original text once, including for every cell in a table.
      let ns = body as NSString
      let part = attributed()
      let payloadKey = RichRun.key("payload")
      let rowKey = RichRun.key("tableRow")

      func tableRow(_ lineRange: NSRange) -> HaruTableRow {
        let contentLen = lineRange.length > 0 && ns.character(at: NSMaxRange(lineRange) - 1) == 10
          ? lineRange.length - 1 : lineRange.length
        let rowStr = ns.substring(with: NSRange(location: lineRange.location, length: contentLen)) as NSString
        var cells: [HaruTableCell] = []
        var cellStart = 0
        while cellStart <= rowStr.length {
          let tab = rowStr.range(of: "\t", range: NSRange(location: cellStart, length: rowStr.length - cellStart))
          let cellEnd = tab.location == NSNotFound ? rowStr.length : tab.location
          let cell = part.attributedSubstring(from: NSRange(location: lineRange.location + cellStart, length: cellEnd - cellStart))
          let marks = Self.runs(in: cell).filter { $0.kind != "tableHeader" && $0.kind != "tableRow" }
          cells.append(HaruTableCell(text: cell.string, runs: marks))
          if tab.location == NSNotFound { break }
          cellStart = NSMaxRange(tab)
        }
        return HaruTableRow(cells)
      }

      for headerRun in headerRuns {
        guard headerRun.start >= 0, headerRun.start < part.length,
          part.attribute(payloadKey, at: headerRun.start, effectiveRange: nil) == nil
        else { continue }
        let firstLine = ns.lineRange(for: NSRange(location: headerRun.start, length: 0))
        var tableLines = [firstLine]
        var cursor = NSMaxRange(firstLine)
        while cursor < ns.length {
          let nextLine = ns.lineRange(for: NSRange(location: cursor, length: 0))
          guard nextLine.location < part.length,
            part.attribute(rowKey, at: nextLine.location, effectiveRange: nil) != nil
          else { break }
          tableLines.append(nextLine)
          cursor = NSMaxRange(nextLine)
        }
        // A header row before any body rows stays an editable grid line while
        // the user is typing the table; only collapse complete tables.
        guard tableLines.count > 1 else { continue }
        let fullStart = firstLine.location
        let lastLine = tableLines.last!
        let hasTrailingNewline = lastLine.length > 0 && ns.character(at: NSMaxRange(lastLine) - 1) == 10
        let replaceLen = NSMaxRange(lastLine) - fullStart - (hasTrailingNewline ? 1 : 0)
        guard replaceLen > 0, fullStart + replaceLen <= part.length else { continue }
        let alignment = headerRun.value.isEmpty ? "nn" : headerRun.value
        let table = HaruTableBlock(alignments: alignment.map { HaruTableAlignment(rawValue: $0) ?? .none },
          header: tableRow(firstLine),
          rows: tableLines.dropFirst().map { tableRow($0) })
        let replaceRange = NSRange(location: fullStart, length: replaceLen)
        part.replaceCharacters(in: replaceRange, with: table.attributedPayload())
        for i in embeds.indices where embeds[i].offset >= NSMaxRange(replaceRange) {
          embeds[i].offset -= replaceLen - 1
        }
      }
      body = part.string
      runs = Self.runs(in: part)
    }

    // 2. Collapse inline render objects (math, image, mermaid/math fences).
    let objects = runs.filter {
      $0.kind == "math" || $0.kind == "image" || ($0.kind == "fence" && Self.rendersFence($0.value))
    }
      .sorted { $0.start > $1.start }
    guard !objects.isEmpty else { return }
    let ns = body as NSString
    let part = attributed()
    var limit = part.length
    for run in objects {
      guard run.start >= 0, run.length > 0, run.length <= limit, run.start <= limit - run.length else { continue }
      let source = ns.substring(with: run.range)
      guard !source.contains("\u{fffc}"), let encoded = try? JSONEncoder().encode(source) else { continue }
      var attrs = part.attributes(at: run.start, effectiveRange: nil)
      attrs[RichRun.key("payload")] = String(decoding: encoded, as: UTF8.self)
      part.replaceCharacters(in: run.range, with: NSAttributedString(string: "\u{fffc}", attributes: attrs))
      for i in embeds.indices where embeds[i].offset >= NSMaxRange(run.range) {
        embeds[i].offset -= run.length - 1
      }
      limit = run.start
    }
    body = part.string
    runs = Self.runs(in: part)
  }

  // Canonical ordering of serialized semantic runs; also the set of attributes
  // the editor persists. Keep this list in sync with crates/haru-model/src/rich.rs.
  static let runKinds = ["bold", "code", "definition", "fence", "footnote", "heading", "headingAttrs", "highlight", "html", "image", "italic", "math", "payload", "quote", "rule", "section", "strike", "tableHeader", "tableRow", "term", "title", "underline", "url", "wiki"]
  private static let runKindIndex = Dictionary(uniqueKeysWithValues: runKinds.enumerated().map { ($1, $0) })
  private static let runKindByAttribute: [String: Int] = {
    var map = [String: Int](minimumCapacity: runKinds.count)
    for (index, kind) in runKinds.enumerated() { map[RichRun.key(kind).rawValue] = index }
    return map
  }()

  static func runs(in storage: NSAttributedString) -> [RichRun] {
    let trace = HaruEditorTrace.begin("RichDocument.runs")
    defer { trace.end() }
    let len = logicalLength(of: storage)
    HaruEditorTrace.count("RichDocument.runs.calls")
    HaruEditorTrace.count("RichDocument.runs.characterPasses", UInt64(len))
    return extractRuns(in: storage, range: NSRange(location: 0, length: len))
  }

  /// Extracts semantic runs clipped to `range` in a single attribute traversal.
  /// `enumerateAttributes` may split at visual-only attribute changes (fonts,
  /// syntax colors), so contiguous fragments with the same semantic value merge.
  static func runs(in storage: NSAttributedString, range: NSRange) -> [RichRun] {
    let length = logicalLength(of: storage)
    guard range.location != NSNotFound, range.location >= 0, range.location <= length,
      range.length >= 0
    else { return [] }
    let clampedLength = min(range.length, length - range.location)
    let clamped = NSRange(location: range.location, length: clampedLength)
    HaruEditorTrace.count("RichDocument.runs.rangeCalls")
    HaruEditorTrace.count("RichDocument.runs.characterPasses", UInt64(clamped.length))
    return extractRuns(in: storage, range: clamped)
  }

  private static func extractRuns(in storage: NSAttributedString, range: NSRange)
    -> [RichRun]
  {
    guard range.length > 0 else { return [] }
    var buckets = [[RichRun]](repeating: [], count: runKinds.count)
    storage.enumerateAttributes(in: range, options: []) { attrs, span, _ in
      for (key, value) in attrs {
        guard let index = runKindByAttribute[key.rawValue],
          let value = (value as? String) ?? (value as? HaruTablePayload)?.encoded else {
          continue
        }
        // TextKit may coalesce identical attributes across adjacent glyphs.
        // Each object owns exactly one payload, as in the v2 storage format.
        if runKinds[index] == "payload" {
          for offset in span.location..<NSMaxRange(span) {
            buckets[index].append(RichRun(kind: "payload", start: offset, length: 1, value: value))
          }
          continue
        }
        let end = NSMaxRange(span)
        if var last = buckets[index].last, NSMaxRange(last.range) == span.location,
          last.value == value
        {
          last.length = end - last.start
          buckets[index][buckets[index].count - 1] = last
        } else {
          buckets[index].append(
            RichRun(kind: runKinds[index], start: span.location, length: span.length, value: value))
        }
      }
    }
    var result: [RichRun] = []
    result.reserveCapacity(buckets.reduce(0) { $0 + $1.count })
    for bucket in buckets { result.append(contentsOf: bucket) }
    return result
  }

  /// Splices runs extracted from a replacement window into a prior canonical
  /// snapshot. Returns nil when the snapshot cannot be proven consistent so
  /// callers can fall back to a full extraction.
  static func spliceRuns(
    _ runs: [RichRun], replacing oldRange: NSRange, newLength: Int, with replacement: [RichRun]
  ) -> [RichRun]? {
    guard oldRange.location != NSNotFound, oldRange.location >= 0, oldRange.length >= 0,
      newLength >= 0
    else { return nil }
    let oldEnd = NSMaxRange(oldRange)
    let delta = newLength - oldRange.length
    let replacementEnd = oldRange.location + newLength
    // A small edit can have thousands of untouched marks. Group indices,
    // preserving input order within each kind, and write directly to the
    // canonical result instead of copying entire runs into suffix buffers.
    var oldBuckets = [[Int]](repeating: [], count: runKinds.count)
    var newBuckets = [[Int]](repeating: [], count: runKinds.count)
    for (i, run) in runs.enumerated() {
      guard run.start >= 0, run.length > 0, let index = runKindIndex[run.kind] else { return nil }
      oldBuckets[index].append(i)
    }
    for (i, run) in replacement.enumerated() {
      guard run.start >= oldRange.location, run.start + run.length <= replacementEnd,
        let index = runKindIndex[run.kind]
      else { return nil }
      newBuckets[index].append(i)
    }
    var result: [RichRun] = []
    result.reserveCapacity(runs.count + replacement.count + 4)
    func appendMerged(_ run: RichRun) {
      guard run.length > 0 else { return }
      if run.kind != "payload", let last = result.last, last.kind == run.kind,
        last.start + last.length == run.start, last.value == run.value {
        result[result.count - 1].length += run.length
      } else {
        result.append(run)
      }
    }
    for kind in runKinds.indices {
      let indices = oldBuckets[kind]
      for i in indices where runs[i].start < oldRange.location {
        var prefix = runs[i]
        prefix.length = min(prefix.length, oldRange.location - prefix.start)
        appendMerged(prefix)
      }
      for i in newBuckets[kind] { appendMerged(replacement[i]) }
      for i in indices {
        let end = runs[i].start + runs[i].length
        guard end > oldEnd else { continue }
        var suffix = runs[i]
        suffix.start = max(suffix.start, oldEnd)
        suffix.length = end - suffix.start
        suffix.start += delta
        appendMerged(suffix)
      }
    }
    return result
  }

  func attributed() -> NSMutableAttributedString {
    let result = NSMutableAttributedString(string: body)
    for run in runs where run.start >= 0 && run.length > 0 && run.start <= result.length - run.length {
      run.apply(to: result, in: run.range)
    }
    return result
  }
}

extension Entity {
  mutating func initializeRichBody() throws {
    if richVersion == .v3, richDocumentV3 != nil { return }
    let document = RichDocument(body: body, runs: richRuns, embeds: embeds ?? [])
    var candidate = self
    candidate.body = document.body
    candidate.embeds = document.embeds.isEmpty ? nil : document.embeds
    try candidate.setSemanticRuns(document.runs)
    self = candidate
  }

  mutating func insertMediaText(_ text: String, at position: Int) throws {
    let part = RichDocument(body: body, runs: richRuns, embeds: [], renderObjects: false).attributed()
    part.insert(NSAttributedString(string: text), at: position)
    var candidate = self
    candidate.body = part.string
    try candidate.setSemanticRuns(RichDocument.runs(in: part))
    self = candidate
  }
}

// Keep the decoder beside Todo so it can use the synthesized private CodingKeys.
extension Todo {
  init(from decoder: Decoder) throws {
    let box = try decoder.container(keyedBy: CodingKeys.self)
    self.init(title: try box.decode(String.self, forKey: .title))
    habitOwner = try box.decodeIfPresent(String.self, forKey: .habitOwner)
    taskReference = try box.decodeIfPresent(TaskReference.self, forKey: .taskReference)
    id = try box.decode(type(of: id), forKey: .id)
    body = try box.decode(type(of: body), forKey: .body)
    richVersion = try box.decodeIfPresent(SemanticVersion.self, forKey: .richVersion)
    richBlocks = try box.decodeIfPresent(SemanticBlocks.self, forKey: .richBlocks)
    richDocumentV3 = try box.decodeIfPresent(SemanticDocumentV3.self, forKey: .richDocumentV3)
    attachments = try box.decodeIfPresent([String: AttachmentRecord].self, forKey: .attachments)
    embeds = try box.decodeIfPresent([DocumentEmbed].self, forKey: .embeds)
    project = try box.decode(type(of: project), forKey: .project)
    taskDate = try box.decodeIfPresent(TaskDate.self, forKey: .taskDate)
    estimate = try box.decodeIfPresent(Int.self, forKey: .estimate)
    legacySchedule = try box.decodeIfPresent(LegacySchedule.self, forKey: .legacySchedule)
    priority = try box.decodeIfPresent(Int.self, forKey: .priority)
    parentID = try box.decodeIfPresent(String.self, forKey: .parentID)
    recurrence = try box.decodeIfPresent(RepeatRule.self, forKey: .recurrence)
    history = try box.decodeIfPresent([Occurrence].self, forKey: .history)
    focusStart = try box.decodeIfPresent(Date.self, forKey: .focusStart)
    focusPausedAt = try box.decodeIfPresent(Date.self, forKey: .focusPausedAt)
    countdownMinutes = try box.decodeIfPresent(Int.self, forKey: .countdownMinutes)
    pomodoro = try box.decodeIfPresent(Int.self, forKey: .pomodoro)
    sessions = try box.decodeIfPresent([WorkSession].self, forKey: .sessions)
    reminder = try box.decodeIfPresent(Date.self, forKey: .reminder)
    canceled = try box.decodeIfPresent(Date.self, forKey: .canceled)
    alertMinutes = try box.decodeIfPresent([Int].self, forKey: .alertMinutes)
    snoozedUntil = try box.decodeIfPresent(Date.self, forKey: .snoozedUntil)
    placeAlert = try box.decodeIfPresent(PlaceAlert.self, forKey: .placeAlert)
    dependencies = try box.decodeIfPresent([String].self, forKey: .dependencies)
    waiting = try box.decodeIfPresent(Bool.self, forKey: .waiting)
    someday = try box.decodeIfPresent(Bool.self, forKey: .someday)
    todayRank = try box.decodeIfPresent(Int.self, forKey: .todayRank)
    listRank = try box.decodeIfPresent(Int.self, forKey: .listRank)
    section = try box.decodeIfPresent(String.self, forKey: .section)
    status = try box.decodeIfPresent(String.self, forKey: .status)
    previousActiveStatus = try box.decodeIfPresent(String.self, forKey: .previousActiveStatus)
    effort = try box.decodeIfPresent(Int.self, forKey: .effort)
    position = try box.decodeIfPresent(Int.self, forKey: .position)
    boardRank = try box.decodeIfPresent(Int.self, forKey: .boardRank)
    milestone = try box.decodeIfPresent(Bool.self, forKey: .milestone)
    milestoneID = try box.decodeIfPresent(String.self, forKey: .milestoneID)
    duplicateOf = try box.decodeIfPresent(String.self, forKey: .duplicateOf)
    githubURL = try box.decodeIfPresent(String.self, forKey: .githubURL)
    githubWatch = try box.decodeIfPresent(Bool.self, forKey: .githubWatch)
    githubState = try box.decodeIfPresent(String.self, forKey: .githubState)
    activity = try box.decodeIfPresent([TaskEvent].self, forKey: .activity)
    comments = try box.decodeIfPresent([TaskComment].self, forKey: .comments)
    subscribed = try box.decodeIfPresent(Bool.self, forKey: .subscribed)
    created = try box.decodeIfPresent(Date.self, forKey: .created)
    autoFinish = try box.decodeIfPresent(Bool.self, forKey: .autoFinish)
    rollupAt = try box.decodeIfPresent(Date.self, forKey: .rollupAt)
    completed = try box.decodeIfPresent(Date.self, forKey: .completed)
    pinned = try box.decode(type(of: pinned), forKey: .pinned)
    trashed = try box.decode(type(of: trashed), forKey: .trashed)
    deletedAt = try box.decodeIfPresent(Date.self, forKey: .deletedAt)
    trashedWith = try box.decodeIfPresent(String.self, forKey: .trashedWith)
    modified = try box.decode(type(of: modified), forKey: .modified)
    revision = try box.decode(type(of: revision), forKey: .revision)
    collectionID = try box.decodeIfPresent(String.self, forKey: .collectionID)
    tagIDs = try box.decodeIfPresent([String].self, forKey: .tagIDs)
    links = try box.decode(type(of: links), forKey: .links)
    if taskDate == nil && legacySchedule == nil {
      let legacy = try LegacySchedule(from: decoder)
      if legacy.date != nil || legacy.planned != nil || legacy.start != nil || legacy.duration != nil {
        legacySchedule = legacy
        taskDate = legacy.resolved
        estimate = estimate ?? legacy.duration
      }
    }
  }
}

import SwiftUI

private typealias CaptureState<Value> = SwiftUI.State<Value>

struct InputPlan: Decodable, Sendable {
  struct Fields: Decodable, Sendable {
    var collectionID: String?
    var tagIDs, dependencies: [String]?
    var priority, duration: Int?
    var planned, date, reminder, start, end: Date?
    var recurrence: RepeatRule?
    var filesOnly: Bool?
  }
  struct Span: Decodable, Sendable {
    let start, length: Int
    let text, kind: String
  }
  let fields: Fields
  let title: String
  let matches, suggestions: [InputOption]
  let spans: [Span]
  let start, length: Int?

  static func read(
    _ body: String, _ domain: Kind, _ surface: String,
    _ candidates: [InputOption], caret: Int? = nil, dismissed: [Int] = []
  ) -> Self? {
    let context = HaruContext(domain: domain.rawValue, path: "", index: nil, now: nil)
    let operation = HaruOperation.input(locale: Locale.current.identifier, body: body, surface: surface,
      caret: caret.map { UInt32(clamping: $0) }, marked: nil, zone: TimeZone.current.identifier,
      candidates: try? JSONEncoder().encode(candidates), dismissed: dismissed.map { UInt32(clamping: $0) })
    return try? JSONDecoder().decode(Self.self, from: haruExecute(operation: operation, context: context, key: nil))
  }

  func apply(to task: inout Todo) {
    guard !title.isEmpty else { return }
    task.title = title
    if let id = fields.collectionID {
      task.collectionID = id
      task.project = ""
    }
    if let tags = fields.tagIDs { task.tagIDs = Array(Set((task.tagIDs ?? []) + tags)).sorted() }
    if let priority = fields.priority { task.priority = priority == 0 ? nil : priority }
    if let ids = fields.dependencies {
      task.dependencies = Array(Set((task.dependencies ?? []) + ids)).sorted()
    }
    task.duration = fields.duration ?? task.duration
    task.date = fields.date ?? task.date
    task.planned = fields.planned ?? task.planned
    task.reminder = fields.reminder ?? task.reminder
    task.recurrence = fields.recurrence ?? task.recurrence
  }
}

extension Library {
  func inputOptions(excluding id: UUID? = nil, references: Bool = false) -> [InputOption] {
    if references, let cache = completionCache, cache.excluded == id { return cache.options }
    let primary = kind.primary
    var options = catalog.records.compactMap { group -> InputOption? in
      guard group.removed != true, group.retired != true, group.mergedInto == nil,
        group.kind == .tag || group.kind == primary
      else { return nil }
      return InputOption(
        kind: group.kind == .tag ? "tag" : "destination", id: group.id,
        name: group.name, domain: kind)
    }
    if references {
      var people = Set<String>()
      var seen = Set<String>()
      for item in items where !item.trashed && item.id != id {
        for word in item.name.split(whereSeparator: { $0.isWhitespace })
        where word.hasPrefix("@") && word.count > 1 {
          let name = String(word.dropFirst())
          if people.insert(name).inserted {
            options.append(InputOption(kind: "person", id: name, name: name, domain: kind))
          }
        }
        options.append(
          InputOption(
            kind: "reference", id: item.referenceText, name: item.name,
            domain: kind, tags: item.tagIDs, destination: item.collectionID))
        if kind != .journal {
          for link in item.links where link.target.domain != .journal && link.target.domain != kind
          {
            let target = link.target
            if seen.insert(target.address).inserted {
              options.append(
                InputOption(
                  kind: "reference", id: target.address,
                  name: target.domain.singular.capitalized + " " + target.id.uuidString.prefix(8),
                  domain: target.domain))
            }
          }
        }
      }
    }
    if references && kind != .journal { completionCache = (id, options) }
    return options
  }
}

private struct InputKey: Equatable {
  let text: String
  let caret: Int?
  let dismissed: [Int]
  let row: UUID?
}

struct InputStrip<R: Entity>: View {
  @ObservedObject var library: Library<R>
  var row: R? = nil
  let text: String
  let surface: String
  var caret: Int? = nil
  var dismissed: [Int] = []
  var dismissSpan: ((InputPlan.Span) -> Void)? = nil
  var replace: (NSRange, String) -> Void
  @CaptureState private var result: InputPlan?
  @CaptureState private var analyzed: InputKey?
  @CaptureState private var hidden: InputKey?
  private var key: InputKey {
    InputKey(text: text, caret: caret, dismissed: dismissed, row: row?.id)
  }

  var body: some View {
    VStack(spacing: 0) {
      if let plan = result, analyzed == key, hidden != key, visible(plan) {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 8) {
            if surface == "title" && !plan.spans.isEmpty && !plan.title.isEmpty {
              HaruButton("Apply details") {
                guard var task = library.item(row?.id) as? Todo, task.title == text else { return }
                plan.apply(to: &task)
                if let updated = task as? R { library.save(updated) }
              }
            }
            if surface == "search" && !plan.spans.isEmpty {
              HaruButton("Apply filters") {
                var filter = library.filter
                filter.text = plan.title
                filter.start = plan.fields.start ?? filter.start
                filter.end = plan.fields.end ?? filter.end
                filter.tag = plan.fields.tagIDs?.first ?? filter.tag
                filter.collection = plan.fields.collectionID ?? filter.collection
                filter.filesOnly = plan.fields.filesOnly ?? filter.filesOnly
                library.filter = filter
              }
            }
            ForEach(plan.matches.indices, id: \.self) { i in
              let option = plan.matches[i]
              HaruButton(verbatim: option.name) { accept(option, plan) }
                .accessibilityHint(option.kind)
            }
            ForEach(plan.spans, id: \.start) { span in
              if let dismissSpan {
                Button {
                  dismissSpan(span)
                } label: {
                  Label(span.text, systemImage: "xmark")
                }
                .haruTooltip(String(localized: "Keep \(span.text) as text"))
                .accessibilityLabel("Keep \(span.text) as text")
              } else {
                Text(span.text)
              }
            }
            if plan.matches.isEmpty {
              ForEach(plan.suggestions.indices, id: \.self) { i in
                let option = plan.suggestions[i]
                if option.kind == "duplicate" || option.kind == "related" {
                  if let url = URL(string: option.id) {
                    Link(
                      (option.kind == "duplicate" ? "Already exists · " : "Related · ")
                        + option.name, destination: url)
                  }
                } else if let insert = option.insert, !text.contains(insert) {
                  HaruButton(verbatim: insert) {
                    replace(NSRange(location: text.utf16.count, length: 0), " " + insert)
                  }
                }
              }
            }
            HaruButton("Dismiss suggestions", systemImage: "xmark.circle.fill") {
              if let dismissSpan { for span in plan.spans { dismissSpan(span) } }
              hidden = key
            }.labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
          }
          .font(.caption.weight(.medium))
          .buttonStyle(.bordered)
          .controlSize(.small)
          .padding(.vertical, 3)
        }
        .transition(.opacity)
      }
    }
    .animation(.easeOut(duration: 0.14), value: result != nil)
    .task(id: key) {
      let snapshot = key
      guard !text.isEmpty else { return }
      try? await Task.sleep(for: .milliseconds(20))
      guard !Task.isCancelled else { return }
      let domain = library.kind
      let options = library.inputOptions(
        excluding: row?.id,
        references: text.contains("@") || text.contains("[[") || surface == "capture"
          || surface == "title")
      let mode = surface
      let work = Task.detached(priority: .userInitiated) { () -> InputPlan? in
        guard !Task.isCancelled else { return nil }
        return InputPlan.read(
          snapshot.text, domain, mode, options, caret: snapshot.caret, dismissed: snapshot.dismissed
        )
      }
      let answer = await withTaskCancellationHandler {
        await work.value
      } onCancel: {
        work.cancel()
      }
      guard !Task.isCancelled else { return }
      analyzed = snapshot
      result = answer
    }
  }
  private func visible(_ plan: InputPlan) -> Bool {
    !plan.matches.isEmpty || !plan.spans.isEmpty || !plan.suggestions.isEmpty
  }
  private func accept(_ option: InputOption, _ plan: InputPlan) {
    guard let start = plan.start, let length = plan.length, let insert = option.insert else {
      return
    }
    let range = NSRange(location: start, length: length)
    replace(range, insert + (option.kind == "command" ? "" : " "))
  }
}

#if TASKS
  struct TitleSuggestions: View {
    @ObservedObject var w: TaskList
    let row: Todo
    var body: some View {
      InputStrip(library: w, row: row, text: row.title, surface: "title") { range, insert in
        guard var task = w.item(row.id), task.title == row.title,
          let slice = Range(range, in: task.title)
        else { return }
        task.title.replaceSubrange(slice, with: insert)
        w.save(task)
      }
    }
  }
#endif

struct SearchSuggestions<R: Entity>: View {
  @ObservedObject var library: Library<R>
  var body: some View {
    let snapshot = library.query
    InputStrip(library: library, text: snapshot, surface: "search") { range, insert in
      guard library.query == snapshot, let slice = Range(range, in: snapshot) else { return }
      library.query.replaceSubrange(slice, with: insert)
    }
  }
}

#if DEBUG && TASKS
extension InputPlan {
  // Exercise the real bridge without creating tasks or scheduling notifications.
  static func calendarProbe() -> String {
    let calendars = [
      "hijri", "이슬람력", "ヒジュラ暦", "回历", "hégira", "hégira", "hégire",
      "islamischer kalender", "egira", "islamitische kalender", "хиджра", "هجري",
      "हिजरी", "hồi lịch", "ฮิจเราะห์", "hicri", "hijriah"
    ]
    var checks = calendars.map { ($0 + " 1448-10-01", "2027-03-09") }
    checks += [
      ("음력 2027년 1월 1일", "2027-02-07"), ("农历2027年1月1日", "2027-02-06"),
      ("令和9年1月1日", "2027-01-01"), ("설날 2027", "2027-02-07"),
      ("christmas 2027", "2027-12-25"), ("พ.ศ. ๒๕๗๐-๐๑-๐๑", "2027-01-01")
    ]
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    for (index, check) in checks.enumerated() {
      let date = check.1.split(separator: "-").compactMap { Int($0) }
      let expected = calendar.date(from: DateComponents(
        year: date[0], month: date[1], day: date[2], hour: 15, minute: 30))
      guard let plan = read("Review " + check.0 + " 15:30 10분 전 알림", .tasks, "capture", []),
        plan.title == "Review", let start = plan.fields.planned, start == expected,
        plan.fields.reminder == start.addingTimeInterval(-600)
      else { return "FAIL calendar case \(index)" }
    }
    guard let next = read("Review US: next business day", .tasks, "capture", []),
      next.title == "Review", let work = next.fields.planned,
      (2...6).contains(calendar.component(.weekday, from: work)),
      let half = read("Review 반 시간 후", .tasks, "capture", []),
      let planned = half.fields.planned, abs(planned.timeIntervalSinceNow - 1800) < 10
    else { return "FAIL business day or relative time" }
    return "PASS calendar cases=\(checks.count + 2)"
  }
}
#endif

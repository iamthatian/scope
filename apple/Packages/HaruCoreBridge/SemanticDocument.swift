import Foundation

enum SemanticVersion: Int, Codable {
  case v2 = 2
  case v3 = 3
}

extension Entity {
  /// Native run data is a projection of the typed document and can only be
  /// changed through `setSemanticRuns`, which validates the V3 conversion.
  var richRuns: [RichRun]? { richBlocks?.runs }

  mutating func setSemanticRuns(_ runs: [RichRun], edit: EditorPositionMap? = nil) throws {
    let previous = richBlocks
    let projected = SemanticBlocks(body: body, runs: runs, embeds: embeds ?? [], previous: previous, edit: edit)
    if richVersion == .v3 {
      guard let previous, let current = richDocumentV3 else { throw CocoaError(.fileWriteNoPermission) }
      if previous == projected && zip(previous.blocks, projected.blocks).allSatisfy({
        $0.text.utf8.elementsEqual($1.text.utf8)
      }) { return }
      guard try SemanticDocumentV3.converting(previous) == current else {
        throw CocoaError(.fileWriteNoPermission)
      }
    }
    let typed = try SemanticDocumentV3.converting(projected)
    // Commit all three fields only after the authoritative conversion succeeds.
    richBlocks = projected
    richVersion = .v3
    richDocumentV3 = typed
  }
}

/// The flat run array and UTF-16 index are derived native caches, never encoded.
struct SemanticBlocks: Codable, Equatable, Sendable {
  enum Kind: String, Codable, Hashable, Sendable {
    case paragraph, heading, quote, list, code, divider, table, equation, diagram, media, image, section
  }

  /// Semantic identity of a disclosure section projected into the flat native
  /// transfer representation. `depth` counts enclosing sections; the section's
  /// title block carries its stable `id`.
  struct SectionRef: Codable, Equatable, Sendable {
    var id: String
    var depth: Int

    static let runSeparator: Character = "\u{1F}"

    init(id: String, depth: Int) {
      self.id = id
      self.depth = depth
    }

    init?(runValue: String) {
      let parts = runValue.split(separator: Self.runSeparator, maxSplits: 1,
        omittingEmptySubsequences: false)
      guard parts.count == 2, let depth = Int(parts[0]) else { return nil }
      self.depth = depth
      self.id = String(parts[1])
    }

    var runValue: String { "\(depth)\(Self.runSeparator)\(id)" }
    var bodyRunValue: String { "\(depth)\(Self.runSeparator)" }
  }

  struct Object: Codable, Equatable, Sendable {
    var id: String
    var offset: Int
    var kind: Kind
    var source: String?
    var table: HaruTableBlock?
    var attachment: String?
  }

  struct Block: Codable, Equatable, Sendable {
    var id: String
    var kind: Kind = .paragraph
    var text: String
    var marks: [RichRun] = []
    var objects: [Object] = []
    /// Present on section title blocks: the owning section identity and the
    /// number of enclosing sections. Body blocks carry only `sectionDepth`.
    var section: SectionRef?
    var sectionDepth: Int?

    enum CodingKeys: String, CodingKey {
      case id, kind, text, marks, objects, section
      case sectionDepth = "section_depth"
    }

    func classify() -> Kind {
      if section != nil { return .section }
      if let object = objects.first, object.offset == 0, text == "\u{fffc}" || text == "\u{fffc}\n" {
        return object.kind == .image ? .media : object.kind
      }
      for (name, kind) in SemanticBlocks.structural where marks.contains(where: { $0.start == 0 && $0.kind == name }) {
        return kind
      }
      let s = text.utf8.drop(while: { $0 == 32 || $0 == 9 })
      guard let first = s.first else { return .paragraph }
      if first == 0xe2 || first == 45 || first == 42, SemanticBlocks.bullets.contains(where: { s.starts(with: $0.utf8) }) { return .list }
      guard (48...57).contains(first) else { return .paragraph }
      let digits = s.prefix { (48...57).contains($0) }
      if !digits.isEmpty, s.dropFirst(digits.count).starts(with: [46, 32]) { return .list }
      return .paragraph
    }
  }

  private static let bullets = ["• ", "☐ ", "☑ ", "- ", "* "]
  private static let structural: [(String, Kind)] = [
    ("heading", .heading), ("quote", .quote), ("fence", .code), ("rule", .divider),
    ("tableHeader", .table), ("tableRow", .table)
  ]
  private(set) var blocks: [Block]
  private var starts: [Int]
  let runs: [RichRun]
  let length: Int

  // Only the exact input snapshot can vouch for the untouched prefix and suffix.
  // Tokens avoid retaining prior blocks and are excluded from value equality.
  final class Generation: Sendable {}
  private(set) var generation = Generation()
  private var splice: (base: Generation, removed: Range<Int>)?

  func replacedBlocks(from previous: Self) -> Range<Int>? {
    guard let splice, splice.base === previous.generation else { return nil }
    return splice.removed
  }

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.generation === rhs.generation || (lhs.length == rhs.length && lhs.blocks == rhs.blocks
      && lhs.starts == rhs.starts && lhs.runs == rhs.runs)
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(blocks)
  }

  init(from decoder: Decoder) throws {
    blocks = try decoder.singleValueContainer().decode([Block].self)
    guard !blocks.isEmpty else { throw CocoaError(.coderReadCorrupt) }
    starts = []
    var position = 0
    var byKind: [String: [RichRun]] = [:]
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    for block in blocks {
      starts.append(position)
      let count = block.text.utf16.count
      if count > 0 {
        if let section = block.section {
          byKind["section", default: []].append(
            RichRun(kind: "section", start: position, length: count, value: section.runValue))
        } else if let depth = block.sectionDepth, depth > 0 {
          byKind["section", default: []].append(
            RichRun(kind: "section", start: position, length: count,
              value: "\(depth)\(SectionRef.runSeparator)"))
        }
      }
      for var mark in block.marks {
        guard mark.start >= 0, mark.length > 0, mark.start <= count - mark.length else {
          throw CocoaError(.coderReadCorrupt)
        }
        mark.start += position
        if let last = byKind[mark.kind]?.last, NSMaxRange(last.range) == mark.start, last.value == mark.value {
          let index = byKind[mark.kind]!.count - 1
          byKind[mark.kind]![index].length += mark.length
        } else { byKind[mark.kind, default: []].append(mark) }
      }
      for object in block.objects {
        guard object.offset >= 0, object.offset < count else { throw CocoaError(.coderReadCorrupt) }
        if object.attachment != nil { continue }
        let data: Data
        if let table = object.table { data = try encoder.encode(table) }
        else if let source = object.source { data = try encoder.encode(source) }
        else { throw CocoaError(.coderReadCorrupt) }
        byKind["payload", default: []].append(RichRun(kind: "payload", start: position + object.offset,
          length: 1, value: String(decoding: data, as: UTF8.self)))
      }
      position += count
    }
    length = position
    runs = byKind.keys.sorted().flatMap { byKind[$0]! }
  }

  /// Identity changes accompany the native text splice through undo and redo.
  /// Store only the changed IDs, even when a list renumbers many siblings.
  enum IdentityChange: Codable {
    case move(left: Int, right: Int)
    case replace(removed: [String], inserted: [String])

    static func replacing(_ before: SemanticBlocks, with after: SemanticBlocks) -> Self? {
      let old = before.blocks.map(\.id), new = after.blocks.map(\.id)
      guard old != new else { return nil }
      var start = 0
      // Retain a shared neighbor for insertions and deletions so both
      // directions can locate the operation after unrelated remote edits.
      while start + 1 < min(old.count, new.count), old[start] == new[start] { start += 1 }
      var end = 0
      while min(old.count, new.count) - end > start + 1,
        old[old.count - 1 - end] == new[new.count - 1 - end] { end += 1 }
      return .replace(removed: Array(old[start..<(old.count - end)]), inserted: Array(new[start..<(new.count - end)]))
    }
    case split(original: String, inserted: String)
    case join(original: String, removed: String)

    var inverse: Self {
      switch self {
      case .replace(let removed, let inserted): return .replace(removed: inserted, inserted: removed)
      case .move(let left, let right): return .move(left: right, right: left)
      case .split(let original, let inserted): return .join(original: original, removed: inserted)
      case .join(let original, let removed): return .split(original: original, inserted: removed)
      }
    }
  }

  mutating func applyIdentity(_ change: IdentityChange, at offset: Int, from previous: Self) {
    // Structural commands can reassign IDs beyond the native character edit.
    generation = Generation()
    splice = nil
    let first = Self.index(at: offset, in: previous.starts)
    switch change {
    case .replace(let removed, let inserted):
      guard let anchor = removed.first,
        let start = previous.blocks.firstIndex(where: { $0.id == anchor }),
        previous.blocks.count - removed.count + inserted.count == blocks.count,
        previous.blocks.dropFirst(start).prefix(removed.count).map(\.id) == removed else { return }
      var ids = previous.blocks.map(\.id)
      ids.replaceSubrange(start..<(start + removed.count), with: inserted)
      guard Set(ids).count == ids.count else { return }
      for i in blocks.indices { blocks[i].id = ids[i] }
    case .split(let original, let inserted):
      guard previous.blocks[first].id == original, blocks.count == previous.blocks.count + 1,
        !previous.blocks.contains(where: { $0.id == inserted }) else { return }
      blocks[first].id = original
      blocks[first + 1].id = inserted
      for i in (first + 2)..<blocks.count { blocks[i].id = previous.blocks[i - 1].id }
      return
    case .join(let original, let removed):
      guard blocks.count + 1 == previous.blocks.count, first < blocks.count,
        previous.blocks[first].id == original, previous.blocks[first + 1].id == removed else { return }
      blocks[first].id = original
      for i in (first + 1)..<blocks.count { blocks[i].id = previous.blocks[i + 1].id }
      return
    case .move(let left, let right):
      applyMove(left: left, right: right, first: first, at: offset, from: previous)
    }
  }

  private mutating func applyMove(left: Int, right: Int, first: Int, at offset: Int, from previous: Self) {
    let split = first + left
    let end = split + right
    guard previous.starts[first] == offset, end <= previous.blocks.count, end <= blocks.count,
      starts[first] == offset else { return }
    // The final paragraph may gain or lose a separator. Never transfer IDs
    // across a different edit if the host deferred publication.
    func content(_ text: String) -> Substring.UTF8View {
      (text.utf8.last == 10 ? text.utf8.dropLast() : text.utf8[...])
    }
    func sourceIndex(_ target: Int) -> Int {
      target < first + right ? target + left : target - right
    }
    for target in first..<end {
      let source = previous.blocks[sourceIndex(target)]
      guard content(source.text).elementsEqual(content(blocks[target].text)) else { return }
    }
    for target in first..<end {
      let source = sourceIndex(target)
      let old = previous.blocks[source]
      blocks[target].id = old.id
      // Equal payloads may occur more than once. Match within the moved
      // paragraph so each occurrence keeps its own object identity.
      for i in blocks[target].objects.indices where old.objects.indices.contains(i) {
        let object = old.objects[i]
        if object.offset == blocks[target].objects[i].offset && object.kind == blocks[target].objects[i].kind {
          blocks[target].objects[i].id = object.id
        }
      }
    }
  }

  private static func index(at offset: Int, in starts: [Int]) -> Int {
    var lo = 0, hi = starts.count
    while lo + 1 < hi {
      let mid = (lo + hi) / 2
      if starts[mid] <= offset { lo = mid } else { hi = mid }
    }
    return lo
  }

  init(body: String, runs: [RichRun], embeds: [DocumentEmbed], previous: Self?, edit: EditorPositionMap?, clipboard: Bool = false, trailingSection: SectionRef? = nil) {
    self.runs = runs
    let ns = body as NSString
    length = ns.length
    let old = previous?.blocks ?? []
    var mappedEdit: EditorPositionMap?
    var replaced = old.indices
    var lower = 0, upper = ns.length
    if let previous, let edit, edit.removed.location >= 0, NSMaxRange(edit.removed) <= previous.length,
      previous.length - edit.removed.length + edit.insertedLength == ns.length {
      mappedEdit = edit
      let first = Self.index(at: edit.removed.location, in: previous.starts)
      let end = Self.index(at: NSMaxRange(edit.removed), in: previous.starts) + 1
      replaced = first..<end
      splice = (previous.generation, replaced)
      lower = previous.starts[first]
      if end < old.count { upper = previous.starts[end] + ns.length - previous.length }
    }
    var local: [Block] = []
    var offsets: [Int] = []
    var cursor = lower
    while cursor < upper {
      let newline = ns.range(of: "\n", options: .literal, range: NSRange(location: cursor, length: upper - cursor))
      let stop = newline.location == NSNotFound ? upper : NSMaxRange(newline)
      offsets.append(cursor)
      local.append(Block(id: "", text: ns.substring(with: NSRange(location: cursor, length: stop - cursor))))
      cursor = stop
    }
    if replaced.upperBound == old.count && (upper == 0 || ns.character(at: upper - 1) == 10) {
      offsets.append(upper)
      local.append(Block(id: "", text: ""))
    }

    // Match unchanged edges first, then keep the leading identity on a split/join.
    var left = 0, right = local.count, oldRight = replaced.upperBound
    while left < right, replaced.lowerBound + left < oldRight, local[left].text == old[replaced.lowerBound + left].text {
      local[left].id = old[replaced.lowerBound + left].id
      local[left].section = old[replaced.lowerBound + left].section
      local[left].sectionDepth = old[replaced.lowerBound + left].sectionDepth
      left += 1
    }
    while left < right, replaced.lowerBound + left < oldRight, local[right-1].text == old[oldRight-1].text {
      right -= 1
      oldRight -= 1
      local[right].id = old[oldRight].id
      local[right].section = old[oldRight].section
      local[right].sectionDepth = old[oldRight].sectionDepth
    }
    for i in left..<right {
      // Fragment block identities are scoped to this payload. The receiving
      // document assigns persistent identities when applying the edit.
      if clipboard { local[i].id = "b\(i)"; continue }
      local[i].id = replaced.lowerBound + i < oldRight ? old[replaced.lowerBound + i].id : UUID().uuidString
    }
    var payloads: [(Int, Int, String)] = []
    for run in runs where run.start < upper && NSMaxRange(run.range) > lower {
      var at = max(lower, run.start)
      // A preceding mark may span past this start, even for sorted runs.
      // Locate each range independently, then walk only the blocks it covers.
      var i = Self.index(at: at, in: offsets)
      let end = min(upper, NSMaxRange(run.range))
      while at < end {
        let stop = i+1 < offsets.count ? min(end, offsets[i+1]) : end
        if run.kind == "payload" {
          for p in at..<stop where ns.character(at: p) == 0xfffc { payloads.append((i, p - offsets[i], run.value)) }
        } else if run.kind == "section" {
          guard let section = SectionRef(runValue: run.value) else { continue }
          // A block's structural marker is its final UTF-16 unit. Prefer the
          // marker so characters inheriting a parent title's attribute never
          // turn a body paragraph into a duplicate section title.
          var block = Self.index(at: max(lower, run.start), in: offsets)
          while block < offsets.count {
            let blockStart = offsets[block]
            if blockStart >= end { break }
            let length = local[block].text.utf16.count
            if length > 0 {
              let marker = blockStart + length - 1
              if marker >= run.start, marker < end {
                local[block].sectionDepth = section.depth
                local[block].section = section.id.isEmpty ? nil : section
              }
            }
            block += 1
          }
        } else {
          local[i].marks.append(RichRun(kind: run.kind, start: at - offsets[i], length: stop - at, value: run.value))
        }
        at = stop
        i += 1
      }
    }
    for (i, offset, payload) in payloads {
      let marks = local[i].marks.filter { NSLocationInRange(offset, $0.range) }
      if let table = HaruTableBlock.fromPayload(payload) {
        local[i].objects.append(Object(id: "", offset: offset, kind: .table, table: table))
      } else if let source = try? JSONDecoder().decode(String.self, from: Data(payload.utf8)) {
        let image = marks.contains { $0.kind == "image" }
        let math = marks.contains { $0.kind == "math" || ($0.kind == "fence" && ["math", "mathjax", "tex", "latex"].contains($0.value.lowercased())) }
        local[i].objects.append(Object(id: "", offset: offset, kind: image ? .image : math ? .equation : .diagram, source: source))
      }
    }
    for embed in embeds where embed.offset >= lower && embed.offset < upper {
      let i = Self.index(at: embed.offset, in: offsets)
      local[i].objects.append(Object(id: "", offset: embed.offset - offsets[i], kind: .media, attachment: embed.id))
    }

    // Section identities are unique. A duplicate identity can only appear when
    // typing inherited the title attribute onto body characters; treat that
    // block as body content of the same section instead of a second title.
    var seenSections = Set(old[..<replaced.lowerBound].compactMap { $0.section?.id })
    for i in local.indices {
      if let section = local[i].section {
        if seenSections.insert(section.id).inserted { continue }
        local[i].section = nil
        local[i].sectionDepth = max(section.depth + 1, local[i].sectionDepth ?? 0)
      }
      // A trailing zero-length paragraph has no character to carry the
      // attribute. It belongs to the structure of the preceding block.
      if local[i].section == nil, local[i].sectionDepth == nil, local[i].text.isEmpty {
        let previous: Block? = i > 0
          ? local[i - 1]
          : (replaced.lowerBound > 0 ? old[replaced.lowerBound - 1] : nil)
        if let previous {
          if let section = previous.section {
            local[i].sectionDepth = section.depth + 1
          } else if let depth = previous.sectionDepth, depth > 0 {
            local[i].sectionDepth = depth
          }
        }
      }
    }

    if let trailingSection, let last = local.indices.last, local[last].text.isEmpty,
      local[last].section == nil
    {
      local[last].sectionDepth = trailingSection.depth
      local[last].section = trailingSection.id.isEmpty ? nil : trailingSection
    }

    // Reserve unaffected occurrences before matching replacements. Inserting a
    // copy immediately before its original must not steal the original ID.
    var anchored: [Int: Object] = [:]
    var displaced: [Object] = []
    if let previous {
      for index in replaced {
        for object in old[index].objects {
          let at = previous.starts[index] + object.offset
          if let edit = mappedEdit, !NSLocationInRange(at, edit.removed) {
            let mapped = at < edit.removed.location ? at : at + edit.insertedLength - edit.removed.length
            anchored[mapped] = object
          } else { displaced.append(object) }
        }
      }
    }
    for i in local.indices {
      local[i].objects.sort { $0.offset < $1.offset }
      for j in local[i].objects.indices {
        let obj = local[i].objects[j]
        if let existing = anchored[offsets[i] + obj.offset], existing.kind == obj.kind,
          existing.attachment == obj.attachment {
          local[i].objects[j].id = existing.id
        } else {
          let match = displaced.firstIndex { $0.kind == obj.kind && $0.source == obj.source && $0.table == obj.table && $0.attachment == obj.attachment }
            ?? displaced.firstIndex { $0.kind == obj.kind && $0.attachment == obj.attachment }
          local[i].objects[j].id = match.map { displaced.remove(at: $0).id } ?? UUID().uuidString
        }
      }
      local[i].kind = local[i].classify()
    }
    blocks = old
    blocks.replaceSubrange(replaced, with: local)
    starts = previous?.starts ?? []
    starts.replaceSubrange(replaced, with: offsets)
    let delta = ns.length - (previous?.length ?? 0)
    if delta != 0 {
      for i in (replaced.lowerBound + local.count)..<starts.count { starts[i] += delta }
    }
  }
}

struct HaruClipboardEmbed: Codable, Equatable, Sendable {
  let offset: Int
  let embedID: String
  let mediaKey: String
  let title: String
  let kindRaw: String
  let displayFraction: Double
  let data: Data?
}

struct HaruRichClipboardFragment: Codable, Equatable, Sendable {
  let richBlocks: SemanticBlocks
  let embeds: [HaruClipboardEmbed]
  var text: String { richBlocks.blocks.map(\.text).joined() }
  var runs: [RichRun] { richBlocks.runs }

  init(text: String, runs: [RichRun], embeds: [HaruClipboardEmbed]) {
    self.embeds = embeds
    richBlocks = SemanticBlocks(body: text, runs: runs,
      embeds: embeds.map { DocumentEmbed(offset: $0.offset, id: $0.embedID) }, previous: nil, edit: nil, clipboard: true)
  }
}

struct FragmentRepresentations: Decodable, Sendable {
  let markdown: String
  let plain: String
  let html: String
  let tsv: String?

  static func export(_ data: Data) -> Self? {
    guard let json = haruExportFragment(fragmentJson: String(decoding: data, as: UTF8.self)) else { return nil }
    return try? JSONDecoder().decode(Self.self, from: Data(json.utf8))
  }
}

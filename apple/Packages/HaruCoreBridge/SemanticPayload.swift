import Foundation

/// The envelope is versioned. Rust validates node schemas, including attributes
/// introduced by later clients. Preserve those attributes when round-tripping.
struct SemanticDocumentV3: Codable, Equatable, Sendable {
  enum Value: Codable, Equatable, Sendable {
    case null, bool(Bool), integer(Int64), unsigned(UInt64), number(Double), string(String)
    case array([Value]), object([String: Value])

    // Canonically equivalent strings can occupy different native ranges.
    // Offsets must be invalidated even for a normalization-only edit.
    static func == (lhs: Self, rhs: Self) -> Bool {
      switch (lhs, rhs) {
      case (.null, .null): return true
      case let (.bool(a), .bool(b)): return a == b
      case let (.integer(a), .integer(b)): return a == b
      case let (.unsigned(a), .unsigned(b)): return a == b
      case let (.number(a), .number(b)): return a == b
      case let (.string(a), .string(b)): return a.utf8.elementsEqual(b.utf8)
      case let (.array(a), .array(b)): return a == b
      case let (.object(a), .object(b)): return a == b
      default: return false
      }
    }

    init(from decoder: Decoder) throws {
      let c = try decoder.singleValueContainer()
      if c.decodeNil() { self = .null }
      else if let b = try? c.decode(Bool.self) { self = .bool(b) }
      else if let n = try? c.decode(Int64.self) { self = .integer(n) }
      else if let n = try? c.decode(UInt64.self) { self = .unsigned(n) }
      else if let n = try? c.decode(Double.self) { self = .number(n) }
      else if let s = try? c.decode(String.self) { self = .string(s) }
      else if let a = try? c.decode([Value].self) { self = .array(a) }
      else { self = .object(try c.decode([String: Value].self)) }
    }

    func encode(to encoder: Encoder) throws {
      var c = encoder.singleValueContainer()
      switch self {
      case .null: try c.encodeNil()
      case .bool(let b): try c.encode(b)
      case .integer(let n): try c.encode(n)
      case .unsigned(let n): try c.encode(n)
      case .number(let n): try c.encode(n)
      case .string(let s): try c.encode(s)
      case .array(let a): try c.encode(a)
      case .object(let o): try c.encode(o)
      }
    }
  }

  let version: Int
  private(set) var nodes: [[String: Value]]

  // Derived only for edited snapshots. Keep the cache out of the wire format
  // and document equality, and splice it in lockstep with the semantic roots.
  private var cachedRootIDs: [Set<String>]?
  // Successive keystrokes usually touch the same paragraph. Keep its proven
  // mapping only while both the native and Rust source IDs remain unchanged.
  private var mappedRange: (source: SemanticBlocks.Generation, blocks: Range<Int>, roots: Range<Int>)?
  // Match bounded conversions to their precise input without retaining a
  // chain of old documents. Decoded or independently edited rows cannot
  // reuse another snapshot's changed range.
  private final class Generation: Sendable {}
  private var generation = Generation()
  private var splice: (base: Generation, range: Range<Int>)?

  func changedRoots(from previous: Self) -> (start: Int, end: Int, stop: Int) {
    if generation === previous.generation { return (0, 0, 0) }
    let range = splice.flatMap { $0.base === previous.generation ? $0.range : nil }
    var start = range?.lowerBound ?? 0, end = range?.upperBound ?? previous.nodes.count
    var stop = end + nodes.count - previous.nodes.count
    while start < min(end, stop), previous.nodes[start] == nodes[start] { start += 1 }
    while start < min(end, stop), previous.nodes[end - 1] == nodes[stop - 1] { end -= 1; stop -= 1 }
    return (start, end, stop)
  }

  // Only a successful local Rust splice populates the cache. Decoded rows
  // still require the normal session installation and validation path.
  var isLocalSplice: Bool { cachedRootIDs != nil }
  private enum CodingKeys: String, CodingKey { case version, nodes }

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.version == rhs.version && lhs.nodes == rhs.nodes
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    version = try c.decode(Int.self, forKey: .version)
    nodes = try c.decode([[String: Value]].self, forKey: .nodes)
    guard version == 3, !nodes.isEmpty, nodes.allSatisfy({
      guard case .string(let id) = $0["id"], case .string(let kind) = $0["kind"] else { return false }
      return !id.isEmpty && !kind.isEmpty
    }) else { throw CocoaError(.coderReadCorrupt) }
  }

  private struct NativeInput: Encodable {
    let action = "editorV3"
    let op = "migrateV2"
    let blocks: [SemanticBlocks.Block]
  }

  private struct NativeResult: Decodable {
    let doc: SemanticDocumentV3?
    let error: String?
  }

  // Independent text leaves preserve the grouping of their neighbours.
  // Grouped nodes and objects are converted as bounded native block slices.
  static func converting(_ projection: SemanticBlocks, previous: SemanticBlocks? = nil,
    document: Self? = nil, onConvertedBlockCount: ((Int) -> Void)? = nil) throws -> Self {
    if let previous, let document {
      let old = previous.blocks, new = projection.blocks
      // Section nesting is derived from the whole ordered stream of title and
      // body depths. A bounded block splice cannot reopen its ancestors, so
      // section-bearing documents convert as one validated V3 snapshot.
      if old.contains(where: { $0.section != nil || ($0.sectionDepth ?? 0) > 0 })
        || new.contains(where: { $0.section != nil || ($0.sectionDepth ?? 0) > 0 })
      {
        return try convertBlocks(new, onConvertedBlockCount: onConvertedBlockCount)
      }
      func same(_ a: SemanticBlocks.Block, _ b: SemanticBlocks.Block) -> Bool {
        a == b && a.text.utf8.elementsEqual(b.text.utf8)
      }
      let replaced = projection.replacedBlocks(from: previous) ?? old.indices
      var start = replaced.lowerBound, oldEnd = replaced.upperBound
      var newEnd = oldEnd + new.count - old.count
      while start < min(oldEnd, newEnd), same(old[start], new[start]) { start += 1 }
      if start == oldEnd && start == newEnd { return document }
      while start < min(oldEnd, newEnd), same(old[oldEnd - 1], new[newEnd - 1]) {
        oldEnd -= 1
        newEnd -= 1
      }
      // Include one surviving anchor on pure insertion/deletion. This also
      // covers Return at the end of a paragraph, where only a blank line is new.
      if oldEnd == start || newEnd == start {
        if start > 0 { start -= 1 }
        else if oldEnd < old.count && newEnd < new.count { oldEnd += 1; newEnd += 1 }
      }
      // Rust normalizes contiguous list, quote and code blocks into semantic
      // containers. Expand both old and new deltas to whole normalization runs
      // so the bounded conversion cannot join a changed fragment to a sibling
      // outside the replacement range.
      repeat {
        let prior = (start, oldEnd, newEnd)
        let oldBounds = groupedBounds(old, start..<oldEnd)
        let newBounds = groupedBounds(new, start..<newEnd)
        start = min(oldBounds.lowerBound, newBounds.lowerBound)
        let delta = new.count - old.count
        oldEnd = min(old.count, max(oldEnd, max(oldBounds.upperBound, newBounds.upperBound - delta)))
        newEnd = min(new.count, max(newEnd, max(newBounds.upperBound, oldBounds.upperBound + delta)))
        if prior == (start, oldEnd, newEnd) { break }
      } while true
      let before = old[start..<oldEnd], after = new[start..<newEnd]
      let roots = document.cachedRootIDs ?? rootSourceIDs(in: document)
      func affectedRoots() -> Range<Int>? {
        if let mapped = document.mappedRange, mapped.source === previous.generation,
          mapped.blocks == before.indices { return mapped.roots }
        guard let range = topLevelNodeRange(for: before, in: roots),
          !overlapsUnaffectedBlocks(range, old: old, changed: before.indices, roots: roots)
        else { return nil }
        return range
      }
      if !before.isEmpty, !after.isEmpty,
        let nodeRange = affectedRoots() {
        let delta = try convertBlocks(Array(after), onConvertedBlockCount: onConvertedBlockCount)
        let replacement = rootSourceIDs(in: delta)
        if coversAllSourceBlocks(after, in: replacement[...]) {
          var updated = document
          updated.generation = Generation()
          updated.splice = (document.generation, nodeRange)
          updated.nodes.replaceSubrange(nodeRange, with: delta.nodes)
          updated.mappedRange = nil
          if roots[nodeRange].elementsEqual(replacement) {
            updated.cachedRootIDs = roots
            if before.count == after.count, zip(before, after).allSatisfy({
              $0.id == $1.id && $0.objects.elementsEqual($1.objects, by: { $0.id == $1.id })
            }) {
              updated.mappedRange = (projection.generation, after.indices, nodeRange)
            }
          } else {
            var changed = roots
            changed.replaceSubrange(nodeRange, with: replacement)
            updated.cachedRootIDs = changed
          }
          return updated
        }
      }
    }
    return try convertBlocks(projection.blocks, onConvertedBlockCount: onConvertedBlockCount)
  }

  private static let groupedKinds: Set<SemanticBlocks.Kind> = [.list, .quote, .code]

  private static func groupedBounds(_ blocks: [SemanticBlocks.Block], _ range: Range<Int>) -> Range<Int> {
    var lower = range.lowerBound, upper = range.upperBound
    guard lower < upper else { return range }
    // Interior groups are already included. Only runs crossing an edge
    // can expand this slice.
    let first = blocks[lower].kind, last = blocks[upper - 1].kind
    if groupedKinds.contains(first) {
      while lower > 0 && blocks[lower - 1].kind == first { lower -= 1 }
    }
    if groupedKinds.contains(last) {
      while upper < blocks.count && blocks[upper].kind == last { upper += 1 }
    }
    return lower..<upper
  }

  private static func sourceIDs(in value: Value, into result: inout Set<String>) {
    switch value {
    case .array(let values):
      for value in values { sourceIDs(in: value, into: &result) }
    case .object(let object):
      if case .string(let id) = object["id"] { result.insert(id) }
      for value in object.values { sourceIDs(in: value, into: &result) }
    default:
      break
    }
  }

  private static func matches(_ block: SemanticBlocks.Block, ids: Set<String>) -> Bool {
    ids.contains(block.id) || block.objects.contains { ids.contains($0.id) }
  }

  private static func rootSourceIDs(in document: Self) -> [Set<String>] {
    document.nodes.map { node in
      var ids = Set<String>()
      sourceIDs(in: .object(node), into: &ids)
      return ids
    }
  }

  private static func topLevelNodeRange(for blocks: ArraySlice<SemanticBlocks.Block>, in roots: [Set<String>]) -> Range<Int>? {
    guard !blocks.isEmpty else { return nil }
    // Match the entire splice in one pass. Testing every block against
    // every root becomes quadratic on large grouped edits.
    var wanted = Set<String>()
    for block in blocks {
      wanted.insert(block.id)
      for object in block.objects { wanted.insert(object.id) }
    }
    var lower: Int?
    var end = 0
    for index in roots.indices where !roots[index].isDisjoint(with: wanted) {
      if lower == nil { lower = index }
      else if index != end { return nil }
      end = index + 1
    }
    guard let lower, coversAllSourceBlocks(blocks, in: roots[lower..<end]) else { return nil }
    return lower..<end
  }

  private static func overlapsUnaffectedBlocks(_ nodeRange: Range<Int>, old: [SemanticBlocks.Block],
    changed: Range<Int>, roots: [Set<String>]) -> Bool {
    var ids = Set<String>()
    for root in roots[nodeRange] { ids.formUnion(root) }
    for index in old.indices where !changed.contains(index) {
      if matches(old[index], ids: ids) { return true }
    }
    return false
  }

  private static func coversAllSourceBlocks(_ blocks: ArraySlice<SemanticBlocks.Block>, in roots: ArraySlice<Set<String>>) -> Bool {
    var ids = Set<String>()
    for root in roots { ids.formUnion(root) }
    return blocks.allSatisfy { matches($0, ids: ids) }
  }

  private static func convertBlocks(_ blocks: [SemanticBlocks.Block],
    onConvertedBlockCount: ((Int) -> Void)? = nil) throws -> Self {
    onConvertedBlockCount?(blocks.count)
    let data = try JSONEncoder().encode(NativeInput(blocks: blocks))
    let response = haruCommand(input: String(decoding: data, as: UTF8.self))
    let result = try JSONDecoder().decode(NativeResult.self, from: Data(response.utf8))
    guard let doc = result.doc else {
      throw NSError(domain: "HaruDocument.EditorSession", code: 3,
        userInfo: [NSLocalizedDescriptionKey: result.error ?? "Invalid native document"])
    }
    return doc
  }

  init(validating document: [String: Any]) throws {
    let data = try JSONSerialization.data(withJSONObject: document)
    self = try JSONDecoder().decode(Self.self, from: data)
  }

  func dictionary() throws -> [String: Any] {
    guard let doc = try JSONSerialization.jsonObject(with: JSONEncoder().encode(self)) as? [String: Any]
    else { throw CocoaError(.coderReadCorrupt) }
    return doc
  }
}

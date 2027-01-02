import CoreGraphics
import CoreText
import Foundation

struct GraphCamera: Codable, Equatable {
  var offset = CGPoint.zero
  var scale: CGFloat = 1
  func world(_ p: CGPoint) -> CGPoint {
    CGPoint(x: (p.x - offset.x) / scale, y: (p.y - offset.y) / scale)
  }
  mutating func center(_ p: CGPoint, at anchor: CGPoint) {
    offset = CGPoint(x: anchor.x - p.x * scale, y: anchor.y - p.y * scale)
  }
  mutating func zoom(_ value: CGFloat, at anchor: CGPoint) {
    let p = world(anchor)
    scale = min(4, max(0.001, value))
    center(p, at: anchor)
  }
}

struct GraphNodeAppearance {
  let symbol: String
  let color: HaruColors.Native
}

extension GraphSnapshot.Node {
  var graphAppearance: GraphNodeAppearance {
    switch state {
    case "blocked": .init(symbol: "lock.fill", color: HaruColors.statusBlocked)
    case "completed": .init(symbol: "checkmark.circle.fill", color: HaruColors.statusDone)
    case "canceled": .init(symbol: "xmark.circle", color: HaruColors.statusNeutral)
    case "inProgress": .init(symbol: "circle.lefthalf.filled", color: HaruColors.statusActive)
    case "someday": .init(symbol: "circle.dashed", color: HaruColors.statusNeutral)
    case "unavailable": .init(symbol: "questionmark.circle", color: HaruColors.statusNeutral)
    case "project": .init(symbol: "folder.fill", color: HaruColors.navProjects)
    case "habit": .init(symbol: "repeat.circle.fill", color: HaruColors.navHabits)
    case "linked":
      .init(
        symbol: domain == .journal ? "book.closed.fill" : "doc.text.fill",
        color: HaruColors.domainAccent(for: domain)
      )
    default: .init(symbol: "circle", color: HaruColors.statusNeutral)
    }
  }

  var graphSymbol: String { graphAppearance.symbol }
}

extension GraphSnapshot.Edge {
  var dependency: Bool { kind == "blocks" }
  var hierarchy: Bool { kind == "parentOf" }
  var directed: Bool {
    dependency || kind == "references" || kind == "derivedFrom" || kind == "duplicateOf"
  }
  func other(_ key: String) -> String { key == source ? target : source }
  func label(from key: String) -> String {
    let incoming = target == key
    switch kind {
    case "blocks": return incoming ? "Blocked by" : "Blocks"
    case "parentOf": return incoming ? "Parent" : "Subtask"
    case "derivedFrom": return incoming ? "Derived item" : "Derived from"
    case "duplicateOf": return incoming ? "Duplicate" : "Original"
    case "references": return incoming ? "Referenced by" : "References"
    default: return "Related to"
    }
  }
}

struct GraphLayout: Sendable {
  let identity = UUID()
  var nodes: [String: GraphSnapshot.Node] = [:]
  var keys: [String] = []
  var edges: [GraphSnapshot.Edge] = []
  var incident: [String: [Int]] = [:]
  var boxes: [String: CGRect] = [:]
  var hiddenPrerequisites = Set<String>()
  var bounds: CGRect { boxes.values.reduce(.null) { $0.union($1) } }

  func matchingKeys(_ query: String) -> [String] {
    guard !query.isEmpty else { return [] }
    return keys.filter { key in
      guard let node = nodes[key] else { return false }
      return node.title.localizedStandardContains(query) || node.id.localizedStandardContains(query)
        || node.state.localizedStandardContains(query)
    }
  }

  init() {}
  init(
    _ graph: GraphSnapshot, focus: String?, aspect: CGFloat, isolated: Bool,
    hideCompleted: Bool, previous: [String: CGRect], pins: [String: CGPoint]
  ) {
    let completed = Set(
      graph.nodes.filter { hideCompleted && $0.state == "completed" && $0.key != focus }.map(\.key))
    var symmetric = Set<[String]>()
    for edge in graph.edges {
      if completed.contains(edge.source) && edge.dependency {
        hiddenPrerequisites.insert(edge.target)
      }
      guard !completed.contains(edge.source), !completed.contains(edge.target) else { continue }
      if edge.kind == "related" && !symmetric.insert([edge.source, edge.target].sorted()).inserted {
        continue
      }
      incident[edge.source, default: []].append(edges.count)
      incident[edge.target, default: []].append(edges.count)
      edges.append(edge)
    }
    let font = CTFontCreateUIFontForLanguage(.system, 13, nil)!
    for node in graph.nodes where !completed.contains(node.key) {
      guard isolated || incident[node.key] != nil || node.key == focus else { continue }
      keys.append(node.key)
      nodes[node.key] = node
      let title = NSAttributedString(
        string: String(node.title.prefix(64)),
        attributes: [
          NSAttributedString.Key(kCTFontAttributeName as String): font
        ])
      let width = CGFloat(
        CTLineGetTypographicBounds(CTLineCreateWithAttributedString(title), nil, nil, nil))
      boxes[node.key] = CGRect(x: 0, y: 0, width: min(240, max(104, ceil(width) + 54)), height: 38)
    }
    let retained = Set(keys.filter { previous[$0] != nil || pins[$0] != nil })
    if retained.count < keys.count { pack(focus, aspect) }
    // Preserve existing components across edits. Place newcomers beside a known neighbor.
    var occupied = GraphGrid()
    for key in keys.sorted(by: { priority($0, pins, retained) < priority($1, pins, retained) }) {
      var box = boxes[key]!
      if let origin = pins[key] ?? previous[key]?.origin {
        box.origin = origin
      } else if let peer = neighbors(key).first(where: retained.contains), let other = boxes[peer] {
        box.origin = CGPoint(x: other.maxX + 76, y: other.minY)
        if incident[key]?.contains(where: { edges[$0].dependency && edges[$0].target == peer })
          == true
        {
          box.origin.x = other.minX - 76 - box.width
        }
      }
      if pins[key] == nil {
        while occupied.intersects(box.insetBy(dx: -12, dy: -10)) { box.origin.y += 64 }
      }
      boxes[key] = box
      occupied.insert(box)
    }
  }

  private func priority(_ key: String, _ pins: [String: CGPoint], _ retained: Set<String>) -> Int {
    pins[key] != nil ? 0 : retained.contains(key) ? 1 : 2
  }

  func neighbors(_ key: String) -> [String] {
    (incident[key] ?? []).map { edges[$0].other(key) }
  }

  private mutating func pack(_ focus: String?, _ aspect: CGFloat) {
    var seen = Set<String>()
    var components: [([String], CGRect)] = []
    var singles: [String] = []
    for key in keys where seen.insert(key).inserted {
      if incident[key] == nil {
        singles.append(key)
        continue
      }
      var group = [key]
      var i = 0
      while i < group.count {
        for other in neighbors(group[i]) where seen.insert(other).inserted { group.append(other) }
        i += 1
      }
      if !layer(group) { network(group, focus) }
      components.append((group, group.reduce(CGRect.null) { $0.union(boxes[$1]!) }))
    }
    components.sort { $0.1.height > $1.1.height }
    let area = components.reduce(CGFloat(singles.count * 260 * 62)) {
      $0 + ($1.1.width + 56) * ($1.1.height + 56)
    }
    let limit = max(320, sqrt(area * min(3, max(0.5, aspect))))
    var x: CGFloat = 0
    var y: CGFloat = 0
    var bottom: CGFloat = 0
    for (group, rect) in components {
      if x > 0 && x + rect.width > limit {
        x = 0
        y = bottom + 56
      }
      for key in group {
        boxes[key]!.origin.x += x - rect.minX
        boxes[key]!.origin.y += y - rect.minY
      }
      x += rect.width + 56
      bottom = max(bottom, y + rect.height)
    }
    x = 0
    y = components.isEmpty ? 0 : bottom + 64
    for key in singles {
      let width = boxes[key]!.width
      if x > 0 && x + width > limit {
        x = 0
        y += 62
      }
      boxes[key]!.origin = CGPoint(x: x, y: y)
      x += width + 20
    }
  }

  // Kahn ranks on the structural backbone. Associative edges never increase a rank.
  private mutating func layer(_ group: [String]) -> Bool {
    let links = group.flatMap { k in (incident[k] ?? []).map { edges[$0] }.filter { $0.source == k }
    }
    let dependencies = links.contains(where: \.dependency)
    var incoming: [String: [String]] = [:]
    var outgoing: [String: [String]] = [:]
    for e in links where dependencies ? e.dependency : e.hierarchy {
      incoming[e.target, default: []].append(e.source)
      outgoing[e.source, default: []].append(e.target)
    }
    guard !incoming.isEmpty else { return false }
    var count = incoming.mapValues(\.count)
    var queue = group.filter { incoming[$0] == nil && outgoing[$0] != nil }
    var rank = Dictionary(uniqueKeysWithValues: queue.map { ($0, 0) })
    var i = 0
    while i < queue.count {
      let k = queue[i]
      for target in outgoing[k] ?? [] {
        rank[target] = max(rank[target] ?? 0, rank[k]! + 1)
        count[target]! -= 1
        if count[target] == 0 { queue.append(target) }
      }
      i += 1
    }
    guard count.values.allSatisfy({ $0 == 0 }) else { return false }
    i = 0
    while i < queue.count {
      let k = queue[i]
      for peer in neighbors(k) where rank[peer] == nil {
        rank[peer] = rank[k]
        queue.append(peer)
      }
      i += 1
    }
    var columns = Dictionary(grouping: queue) { rank[$0]! }
    let levels = columns.keys.sorted()
    var order: [String: Double] = [:]
    for pass in 0..<3 {
      let forward = pass != 1
      for level in forward ? levels : Array(levels.reversed()) {
        var scores: [String: Double] = [:]
        for k in columns[level]! {
          let peers = ((forward ? incoming : outgoing)[k] ?? []).compactMap { order[$0] }
          scores[k] = peers.isEmpty ? order[k] ?? 0 : peers.reduce(0, +) / Double(peers.count)
        }
        columns[level]!.sort { scores[$0]! < scores[$1]! }
        for (index, k) in columns[level]!.enumerated() { order[k] = Double(index) }
      }
    }
    var x: CGFloat = 0
    for level in levels {
      let column = columns[level]!
      let width = column.map { boxes[$0]!.width }.max()!
      for (index, k) in column.enumerated() {
        boxes[k]!.origin = CGPoint(x: x, y: CGFloat(2 * index - column.count + 1) * 32)
      }
      x += width + 80
    }
    return true
  }

  // Breadth-first rings on an elliptical grid, centered on focus or the local hub.
  private mutating func network(_ group: [String], _ focus: String?) {
    let root =
      focus.flatMap { group.contains($0) ? $0 : nil }
      ?? group.max { (incident[$0]?.count ?? 0) < (incident[$1]?.count ?? 0) }!
    var seen: Set = [root]
    var frontier = [root]
    var ring = 0
    let step = (group.map { boxes[$0]!.width }.max() ?? 180) + 40
    while !frontier.isEmpty {
      var next: [String] = []
      for key in frontier {
        for peer in neighbors(key) where seen.insert(peer).inserted { next.append(peer) }
      }
      var start = 0
      while start < next.count {
        ring += 1
        let count = min(5 * ring, next.count - start)
        for j in 0..<count {
          let angle = 2 * CGFloat.pi * CGFloat(j) / CGFloat(count)
          let k = next[start + j]
          let width = boxes[k]!.width
          boxes[k]!.origin = CGPoint(
            x: step * CGFloat(ring) * cos(angle) - width / 2,
            y: 86 * CGFloat(ring) * sin(angle))
        }
        start += count
      }
      frontier = next
    }
    boxes[root]!.origin.x = -boxes[root]!.width / 2
  }
}

struct GraphGrid {
  private var cells: [Int: [CGRect]] = [:]
  private func rows(_ r: CGRect) -> ClosedRange<Int> {
    Int(floor(r.minY / 64))...Int(floor(r.maxY / 64))
  }
  mutating func insert(_ r: CGRect) {
    for row in rows(r) { cells[row, default: []].append(r) }
  }
  func intersects(_ r: CGRect) -> Bool {
    rows(r).contains { row in cells[row]?.contains(where: { $0.intersects(r) }) == true }
  }
}

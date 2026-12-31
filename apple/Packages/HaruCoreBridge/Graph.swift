import Foundation
import os

enum GraphTrace {
  static let log = OSSignposter(subsystem: "Haru", category: "Graph")
  static func measure<T>(_ name: StaticString, _ work: () throws -> T) rethrows -> T {
    let state = log.beginInterval(name, id: log.makeSignpostID())
    defer { log.endInterval(name, state) }
    return try work()
  }
}

enum GraphProjection: String, Codable, CaseIterable {
  case dependencies, backlinks, all
}

struct GraphSnapshot: Decodable, Sendable {
  let sceneID = UUID()
  private enum CodingKeys: String, CodingKey {
    case nodes, edges, conflicts, width, height, cardWidth, cardHeight
    case ready, order, criticalPath, criticalMinutes, truncated
  }
  struct Node: Decodable, Sendable {
    let key, id, title, state: String
    let domain: Kind
    let revision: Int?
    var x, y: CGFloat
    var objectWidth, objectHeight, weight: CGFloat?
    var ink: [[CGFloat]]?
    var pigment: String?
    var pressure: [CGFloat]?
    var scale, rotation: CGFloat?
    var ref: EntityRef? { UUID(uuidString: id).map { EntityRef(domain: domain, id: $0) } }
  }
  struct Edge: Decodable, Sendable, Equatable {
    let source, target, kind: String
    let context: String?
    let blocking: Bool
    let points: [[CGFloat]]
  }
  var nodes: [Node]
  var edges: [Edge]
  let conflicts: [Edge]
  let width, height, cardWidth, cardHeight: CGFloat
  let ready, order, criticalPath: [String]
  let criticalMinutes: Int?
  let truncated: Bool
}

#if !SCENE_BENCH
// Serialize reads away from the UI. The bridge resolves protection using
// the same per-library key as the document editor.
actor GraphReader {
  static let shared = GraphReader()
  func read(_ request: Storage.Request) throws -> GraphSnapshot {
    try Task.checkCancellation()
    let result = try GraphTrace.measure("Projection") { try Storage.perform(request, as: GraphSnapshot.self) }
    guard let graph = result.rows?.first
    else { throw CocoaError(.coderReadCorrupt) }
    return graph
  }
}

#endif

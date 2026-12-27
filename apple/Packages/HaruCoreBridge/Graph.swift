import Foundation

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
    let x, y: CGFloat
    var objectWidth, objectHeight, weight: CGFloat?
    var ink: [[CGFloat]]?
    var pigment: String?
    var pressure: [CGFloat]?
    var ref: EntityRef? { UUID(uuidString: id).map { EntityRef(domain: domain, id: $0) } }
  }
  struct Edge: Decodable, Sendable, Equatable {
    let source, target, kind: String
    let context: String?
    let blocking: Bool
    let points: [[CGFloat]]
  }
  let nodes: [Node]
  let edges, conflicts: [Edge]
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
    guard let graph = try Storage.perform(request, as: GraphSnapshot.self).rows?.first
    else { throw CocoaError(.coderReadCorrupt) }
    return graph
  }
}

#endif

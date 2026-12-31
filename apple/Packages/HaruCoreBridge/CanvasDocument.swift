import Foundation

struct BoardCard: Codable, Equatable, Sendable {
  var text: String
  var x, y: CGFloat
  var note, target: String?
  var image: String?
  var drawing: String?
  var assets: [String] { [image, drawing].compactMap { $0 } }
  var ink: [[CGFloat]]?
  var weight: CGFloat?
  var pigment: String?
  var pressure: [CGFloat]?
  var groupID: String?
  var scale, rotation: CGFloat?
}

// Keep the wire types in sync with haru_model::canvas. Legacy board maps
// remain the per-card replication format. No second copy is stored on a note.
struct CanvasDocument: Codable, Equatable, Sendable {
  enum Mode: String, Codable, Sendable { case whiteboard, sketch, journal }
  enum Background: String, Codable, Sendable { case paper, white, transparent }
  enum Shape: String, Codable, Sendable { case rectangle, ellipse, line, arrow, label }
  enum Content: Codable, Equatable, Sendable {
    case text(value: String)
    case reference(note: String, text: String)
    case image(asset: String, drawing: String?, text: String)
    case connector(source: String, target: String)
    case ink(points: [[CGFloat]], pressure: [CGFloat]?, weight: CGFloat, pigment: String,
             marker: Bool, text: String)
    case shape(kind: Shape, points: [[CGFloat]], weight: CGFloat, pigment: String, text: String)
  }

  struct Element: Codable, Equatable, Identifiable, Sendable {
    let id: String
    var order: Int64
    var x, y, width, height: CGFloat
    var content: Content
    var groupID: String?
    var scale, rotation: CGFloat?
  }

  var version = 1
  let id: String
  let mode: Mode
  let background: Background
  let extent: [CGFloat]?
  var elements: [Element]

  // The Rust reader rejects unknown fields as well as unsupported versions,
  // so an older editor cannot reopen a future document and strip its data.
  static func read(_ data: Data) throws -> Self {
    guard let json = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadCorruptFile) }
    let canonical = try haruExecute(operation: .canvasDocument(data: json), context: nil, key: nil)
    return try JSONDecoder().decode(Self.self, from: canonical)
  }

  // Retain the old lexical card order. Connector identity is derived from
  // the single outgoing slot, so reconnecting does not replace its identity.
  static func whiteboard(id: UUID, cards: [String: BoardCard]) -> Self {
    var links = [Element](), objects = [Element]()
    objects.reserveCapacity(cards.count)
    for (index, key) in cards.keys.sorted().enumerated() {
      guard let card = cards[key] else { continue }
      let content: Content
      var width: CGFloat = 220, height: CGFloat = 154
      if let ink = card.ink {
        let weight = card.weight ?? 3
        let pad = weight / 2 + 2
        width = pad
        height = pad
        for p in ink where p.count == 2 {
          width = max(width, p[0] + pad)
          height = max(height, p[1] + pad)
        }
        content = .ink(points: ink, pressure: card.pressure, weight: weight,
                       pigment: card.pigment ?? "ink", marker: false, text: card.text)
      } else if let asset = card.image {
        content = .image(asset: asset, drawing: card.drawing, text: card.text)
      } else if let note = card.note {
        content = .reference(note: note, text: card.text)
      } else {
        content = .text(value: card.text)
      }
      objects.append(Element(id: key, order: Int64(index), x: card.x, y: card.y,
                             width: width, height: height, content: content, groupID: card.groupID,
                             scale: card.scale, rotation: card.rotation))
      if let target = card.target {
        links.append(Element(id: "link:" + key, order: Int64(index - cards.count),
                             x: 0, y: 0, width: 0, height: 0,
                             content: .connector(source: key, target: target)))
      }
    }
    return Self(id: id.uuidString, mode: .whiteboard, background: .paper,
                extent: nil, elements: links + objects)
  }
}

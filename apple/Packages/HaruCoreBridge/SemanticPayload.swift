import Foundation

/// The envelope is versioned. Rust validates node schemas, including attributes
/// introduced by later clients. Preserve those attributes when round-tripping.
struct SemanticDocumentV3: Codable, Equatable, Sendable {
  enum Value: Codable, Equatable, Sendable {
    case null, bool(Bool), integer(Int64), number(Double), string(String)
    case array([Value]), object([String: Value])

    init(from decoder: Decoder) throws {
      let c = try decoder.singleValueContainer()
      if c.decodeNil() { self = .null }
      else if let b = try? c.decode(Bool.self) { self = .bool(b) }
      else if let n = try? c.decode(Int64.self) { self = .integer(n) }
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
      case .number(let n): try c.encode(n)
      case .string(let s): try c.encode(s)
      case .array(let a): try c.encode(a)
      case .object(let o): try c.encode(o)
      }
    }
  }

  let version: Int
  let nodes: [[String: Value]]

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    version = try c.decode(Int.self, forKey: .version)
    nodes = try c.decode([[String: Value]].self, forKey: .nodes)
    guard version == 3, !nodes.isEmpty, nodes.allSatisfy({
      guard case .string(let id) = $0["id"], case .string(let kind) = $0["kind"] else { return false }
      return !id.isEmpty && !kind.isEmpty
    }) else { throw CocoaError(.coderReadCorrupt) }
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

import SwiftUI

extension EntityRef {
  var address: String { domain.scheme + "://" + domain.singular + "/" + id.uuidString }

  static func parse(_ text: String) -> Self? {
    guard let url = URL(string: text), let id = UUID(uuidString: url.lastPathComponent),
      let domain = Kind.allCases.first(where: { $0.scheme == url.scheme })
    else { return nil }
    let ref = Self(domain: domain, id: id)
    return ref.address.caseInsensitiveCompare(text) == .orderedSame ? ref : nil
  }

  static func taskID(_ text: String) -> UUID? {
    guard let ref = parse(text) else { return UUID(uuidString: text) }
    return ref.domain == .tasks ? ref.id : nil
  }
}

extension Library {
  func linkDropped(_ values: [String], to row: Record) -> Bool {
    guard values.count == 1, let target = EntityRef.parse(values[0]),
      let data = try? JSONEncoder().encode(target), !row.trashed, row.revision > 0
    else { return false }
    return organize([row], "link", data: String(decoding: data, as: UTF8.self))
  }
}

extension View {
  func referenceTarget<R: Entity>(_ library: Library<R>, _ row: R) -> some View {
    dropDestination(for: String.self) { values, _ -> Bool in library.linkDropped(values, to: row) }
  }
}

struct References<R: Entity>: View {
  @ObservedObject var library: Library<R>
  let row: R
  @GraphState private var graph = false
  @GraphState private var board = false
  var body: some View {
    Menu {
      #if NOTES
      Button("Whiteboard", systemImage: "rectangle.on.rectangle.angled") { board = true }
      #endif
      Button("Show backlinks", systemImage: "point.3.connected.trianglepath.dotted") { graph = true }
      ShareLink(item: row.referenceText) {
        Label("Share item link", systemImage: "square.and.arrow.up")
      }
      if row.links.isEmpty { Text("Drop an item here to link it") }
      ForEach(row.links) { link in
        let target = link.target
        let name = target.domain.singular.capitalized + " " + target.id.uuidString.prefix(8)
        #if os(macOS)
          Button("Open " + name) { library.follow(target) }
        #else
          if let url = URL(string: target.address) { Link("Open " + name, destination: url) }
        #endif
        if link.relation == .related {
          Button("Unlink " + name) { library.organize([row], "unlink", name: link.id.uuidString) }
        }
      }
    } label: {
      Label(
        "Related items (\(row.links.count))",
        systemImage: row.links.isEmpty ? "link" : "link.circle.fill"
      )
      .labelStyle(.iconOnly)
    }
    #if NOTES
    .sheet(isPresented: $board) {
      if let owner = library as? Notebook {
        NoteBoard(w: owner, id: row.id)
      }
    }
    #endif
    .sheet(isPresented: $graph) {
      if let owner = library as? AppModel {
        GraphSheet(w: owner, focus: row.id, projection: .backlinks)
      }
    }
    .help("Drop a Haru item to link it")
    .referenceTarget(library, row)
    .disabled(row.revision == 0 || row.trashed)
  }
}

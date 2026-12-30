import SwiftUI

extension EntityRef {
  var address: String { domain.entityURL(id).absoluteString }

  static func parse(_ text: String) -> Self? {
    guard let url = URL(string: text), let domain = Kind.allCases.first(where: { $0.scheme == url.scheme }),
      let id = domain.entityID(url)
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
  @Environment(\.openURL) private var openURL
  @GraphState private var graph = false
  @GraphState private var board = false
  var body: some View {
    HaruActionPopover {
      #if NOTES
      HaruButton("Whiteboard", systemImage: "rectangle.on.rectangle.angled") {
        if let owner = library as? Notebook, let note = owner.item(row.id), owner.selected == row.id {
          owner.openBoard(note)
        } else {
          board = true
        }
      }
      #endif
      #if TASKS
      HaruButton("Show in graph", systemImage: "arrow.triangle.branch") {
        (library as? TaskList)?.showGraph(row.id)
      }
      #else
      HaruButton("Show backlinks", systemImage: "point.3.connected.trianglepath.dotted") { graph = true }
      #endif
      ShareLink(item: row.referenceText) {
        Label("Copy link", systemImage: "square.and.arrow.up")
      }
      .buttonStyle(.haru(.ghost, expand: true))
      .haruTooltip(String(localized: "Copy link"))
      if row.links.isEmpty { Text("Drop an item here to link it") }
      ForEach(row.links) { link in
        ReferenceSummary(link: link, open: {
          #if os(macOS)
          library.follow(link.target)
          #else
          if let url = URL(string: link.target.address) { openURL(url) }
          #endif
        }, unlink: { library.organize([row], "unlink", name: link.id.uuidString) })
      }
    } label: {
      Label(
        "Related items (\(row.links.count))",
        systemImage: row.links.isEmpty ? "link" : "link.circle.fill"
      )
      .labelStyle(.iconOnly)
    }
    .haruTooltip(
      String(localized: "Related items (\(row.links.count))"),
      description: String(localized: "Drop a Haru item to link it")
    )
    #if NOTES
    .sheet(isPresented: $board) {
      if let owner = library as? Notebook {
        NoteBoard(w: owner, id: row.id).haruTooltipHost()
      }
    }
    #endif
    #if !TASKS
    .sheet(isPresented: $graph) {
      if let owner = library as? AppModel {
        GraphSheet(w: owner, focus: row.id, projection: .backlinks).haruTooltipHost()
      }
    }
    #endif
    .referenceTarget(library, row)
    .disabled(row.revision == 0 || row.trashed)
  }
}

private struct ReferenceSummary: View {
  @Environment(\.closeHaruActionList) private var close
  let link: EntityLink
  let open: () -> Void
  let unlink: () -> Void

  var body: some View {
    let name = link.target.domain.singular.capitalized + " " + link.target.id.uuidString.prefix(8)
    let destination = NativeChoice(label: "Open " + name, title: "Open " + name, action: {
      close()
      open()
    })
    let remove = NativeChoice(label: "Unlink " + name, title: "", symbol: "xmark", action: {
      close()
      unlink()
    })
    RelationshipRow(destination: destination, remove: link.relation == .related ? remove : nil)
  }
}

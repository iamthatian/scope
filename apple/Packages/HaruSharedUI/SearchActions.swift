import SwiftUI

struct SearchActions<Record: Entity>: View {
  @ObservedObject var w: Library<Record>
  var body: some View {
    #if TASKS && os(iOS)
      ForEach(w.catalog.groups(.search).filter { $0.filter?.favorite == true }) { saved in
        Button(saved.name, systemImage: "star.fill") {
          if let f = saved.filter { (w as? TaskList)?.applyView(f) }
        }
      }
    #endif
    Button("Filter and save…") {
      var filter = w.filter
      #if TASKS
        if let tasks = w as? TaskList, !tasks.group.isEmpty { filter.collection = tasks.group }
      #endif
      w.editingSearch = CollectionRecord(kind: .search, filter: filter, name: "")
    }
    ForEach(w.catalog.groups(.search)) { record in
      Menu(record.name) {
        Button("Apply") {
          guard let f = record.filter else { return }
          #if TASKS
            if let tasks = w as? TaskList {
              tasks.applyView(f)
              return
            }
          #endif
          w.filter = f
        }
        Button("Edit…") { w.editingSearch = record }
      }
    }
  }
}

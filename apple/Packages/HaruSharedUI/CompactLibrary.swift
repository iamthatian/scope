import SwiftUI

struct CompactHeading: View {
  @AppStorage("HaruArtwork") private var artwork = true
  @ObservedObject var w: AppModel
  let title: String
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      #if JOURNAL
        if artwork { HaruLandscape().frame(maxHeight: 126) }
        HStack {
          Text(title).font(.system(.largeTitle, design: .serif, weight: .bold))
          Spacer()
          if !w.history && w.scope == .all {
            DatePicker(
              "Day", selection: Binding(get: { w.day }, set: { w.jump($0) }),
              displayedComponents: .date
            ).labelsHidden().datePickerStyle(.compact)
          }
        }
      #elseif TASKS
        if artwork { HaruLandscape().frame(maxHeight: 120) }
        if let p=w.plan.progress[w.group],p.count==2{ProgressView("\(p[0]) of \(p[1]) done",value:Double(p[0]),total:Double(max(1,p[1]))).font(.caption)}
        HStack(alignment: .firstTextBaseline) {
          Text(title).font(.system(.largeTitle, design: .serif, weight: .bold))
          Spacer()
          if w.scope == .today {
            Text(Date(), format: .dateTime.weekday().month().day())
              .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
          }
        }
      #else
        HStack {
          VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(.largeTitle, design: .serif, weight: .bold))
            Text("\(w.visible.count) " + (w.visible.count == 1 ? "note" : "notes"))
              .foregroundStyle(.secondary)
          }
          Spacer(minLength: 0)
          if artwork { HaruLandscape().frame(maxWidth: 220).layoutPriority(-1) }
        }
      #endif
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
}

struct CompactItem: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  @ObservedObject var w: AppModel
  let row: Row
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        #if JOURNAL
          if row.favorite == true {
            Image(systemName: "star.fill").foregroundStyle(.tint).accessibilityLabel("Favorite")
          }
          if w.history || w.scope == .trash {
            Text(row.date, format: .dateTime.weekday(.wide).month(.wide).day().year())
              .font(.system(.headline, design: .serif)).draggable(row.referenceText)
          } else {
            Text(row.date, style: .time).font(.headline).draggable(row.referenceText)
          }
        #else
          if row.pinned {
            Image(systemName: "pin.fill").font(.caption).foregroundStyle(.tint).accessibilityLabel(
              "Pinned")
          }
          Text(row.name).draggable(row.referenceText).lineLimit(w.kind == .tasks ? nil : 2)
            #if TASKS
              .font(.body).strikethrough(row.completed != nil)
            #else
              .font(.headline)
            #endif
        #endif
        Spacer(minLength: 0)
        #if TASKS
          if let duration = row.duration {
            Text("\(duration) min").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
          }
        #endif
      }
      #if NOTES
        let preview = row.listPreview(matching: w.query)
      #else
        let preview = row.body.isEmpty ? nil : row.body.passage(matching: w.query)
      #endif
      if let excerpt = w.excerpt(row.id) {
        excerpt.lineLimit(w.kind == .journal ? 4 : 2).font(.subheadline).foregroundStyle(.secondary)
      } else if let preview {
        Text(preview).lineLimit(w.kind == .journal ? 4 : 2)
          .font(.system(.subheadline, design: w.kind == .journal ? .serif : .default))
          .foregroundStyle(.secondary).lineSpacing(3)
      }
      (typeSize.isAccessibilitySize
        ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())) {
          if let id = row.collectionID { Text(w.catalog.label(id)) }
          #if TASKS
            TaskSummary(row: row, scope: w.scope, sectionDate: w.headingDay(for: row))
          #elseif JOURNAL
            if w.history || w.scope == .trash { Text(row.date, style: .time) }
          #else
            Text(row.modified, format: .dateTime.month().day())
          #endif
        }.font(.caption).foregroundStyle(.secondary)
    }.padding(.vertical, w.kind == .tasks ? 4 : 9).frame(maxWidth: .infinity, alignment: .leading)
  }
}

import SwiftUI

/// Keep a small, scene-local set of places, never search text or document content.
struct LibraryPlaces: ViewModifier {
  @ObservedObject var w: AppModel
  @SceneStorage("HaruLibraryPlaces.v1") private var saved: Data?
  @Environment(\.scenePhase) private var phase
  @SwiftUI.State private var resumed = false

  private var placeKey: String {
    #if TASKS
      w.viewPlaceKey
    #else
      w.viewKey
    #endif
  }

  func body(content: Content) -> some View {
    content
      .onChange(of: w.ready, initial: true) {
        guard w.ready, !resumed else { return }
        resumed = true
        w.resumePlaces(saved, key: placeKey, rows: w.visible)
      }
      .onChange(of: phase) {
        if phase != .active && w.ready { saved = w.scenePlaces(placeKey) }
      }
  }
}

struct CompactHeading: View {
  @ObservedObject var w: AppModel
  let title: String
  @Environment(\.dynamicTypeSize) private var typeSize
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      (typeSize.isAccessibilitySize
        ? AnyLayout(VStackLayout(alignment: .leading))
        : AnyLayout(HStackLayout(alignment: .firstTextBaseline))) {
          Text(title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
          Spacer(minLength: 0)
          #if JOURNAL
            if !w.history && w.scope == .all {
              HaruDatePicker(
                label: "Day",
                date: w.day,
                variant: .inline,
                scale: .compact,
                popoverID: "compact-journal-day",
                configuration: .journal
              ) { w.jump($0) }
            } else {
              Text(w.visible.count == 1 ? "1 entry" : "\(w.visible.count) entries")
                .font(.subheadline).foregroundStyle(.secondary)
            }
          #elseif TASKS
            if w.scope == .today {
              Text(Date(), format: .dateTime.weekday().month().day())
                .font(.subheadline).foregroundStyle(.secondary)
            }
          #else
            Text(w.visible.count == 1 ? "1 note" : "\(w.visible.count) notes")
              .font(.subheadline).foregroundStyle(.secondary)
          #endif
        }
      #if TASKS
        if let progress = w.plan.progress[w.group], progress.count == 2 {
          ProgressView(
            "\(progress[0]) of \(progress[1]) done", value: Double(progress[0]),
            total: Double(max(1, progress[1]))
          ).font(.caption)
        }
      #endif
    }.padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
  }
}

struct CompactItem: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  @ObservedObject var w: AppModel
  let row: Row
  var inlineTaskProperties = false
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        #if JOURNAL
          Text(row.name)
            .font(.headline)
            .lineLimit(1)
            .haruDraggable(
              payload: { row.referenceText },
              onBegin: {
                DragSessionCoordinator.shared.beginReferenceDrag(
                  payload: row.referenceText,
                  sourceScope: DropPresentationID(surface: "compact-library")
                )
              },
              onEnd: { DragSessionCoordinator.shared.endDrag(committed: $0) }
            ) {
              Text(row.name)
                .font(.headline)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Paper(), in: .rect(cornerRadius: DragDropTuning.previewCornerRadius))
            }
        #else
          if row.pinned {
            Image(systemName: "pin.fill").font(.caption).foregroundStyle(.tint).accessibilityLabel(
              "Pinned")
          }
          #if TASKS
          if !inlineTaskProperties || w.listProperties.contains(.identifier),
            let identifier = w.catalog.identifier(for: row, inList: true) {
            Text(verbatim: identifier).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
          }
          #endif
          Text(row.name)
            .lineLimit(w.kind == .tasks ? nil : 2)
            #if TASKS
              .font(.body).strikethrough(row.completed != nil)
            #else
              .font(.headline)
            #endif
            .haruDraggable(
              payload: { row.referenceText },
              onBegin: {
                DragSessionCoordinator.shared.beginReferenceDrag(
                  payload: row.referenceText,
                  sourceScope: DropPresentationID(surface: "compact-library")
                )
              },
              onEnd: { DragSessionCoordinator.shared.endDrag(committed: $0) }
            ) {
              Text(row.name)
                .font(w.kind == .tasks ? .body : .headline)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Paper(), in: .rect(cornerRadius: DragDropTuning.previewCornerRadius))
            }
        #endif
        Spacer(minLength: 0)
        #if TASKS
          if !inlineTaskProperties, let duration = row.estimate, !typeSize.isAccessibilitySize {
            Text("\(duration) min").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
              .fixedSize()
          }
        #endif
      }
      if let excerpt = w.excerpt(row.id) {
        Text(excerpt).lineLimit(w.kind == .journal ? 4 : 2).font(.subheadline).foregroundStyle(.secondary)
      } else {
        #if NOTES
          let preview = row.listPreview(matching: w.query)
        #else
          let preview = row.body.isEmpty ? nil : row.body.passage(matching: w.query)
        #endif
        if let preview {
          Text(preview).lineLimit(w.kind == .journal ? 3 : w.kind == .tasks ? 1 : 2)
            .font(.subheadline)
            .foregroundStyle(.secondary).lineSpacing(3)
        }
      }
      if !inlineTaskProperties {
        (typeSize.isAccessibilitySize
          ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())) {
            if let id = row.collectionID { Label(w.catalog.label(id), systemImage: "folder") }
            #if TASKS
              if typeSize.isAccessibilitySize, let duration = row.estimate { Text("\(duration) min") }
              TaskSummary(row: row, scope: w.scope, sectionDate: w.headingDay(for: row))
            #elseif JOURNAL
              if w.history || w.scope == .trash { Text(row.date, style: .time) }
            #else
              Text(row.modified, format: .dateTime.month().day())
            #endif
          }.font(.caption).foregroundStyle(.secondary)
      }
    }.padding(.vertical, w.kind == .tasks ? 2 : 4).frame(maxWidth: .infinity, alignment: .leading)
  }
}

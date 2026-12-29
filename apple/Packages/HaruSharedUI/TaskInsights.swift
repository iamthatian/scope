#if TASKS
  import SwiftUI
  import Charts
  struct TaskInsights: View {
    let info: ProjectInsights
    var stages = Stage.standard
    var body: some View {
      VStack(alignment: .leading, spacing: 10) {
        Text("Last eight weeks").font(.headline)
        Chart(info.weeks) { week in
          BarMark(
            x: .value("Week", week.start, unit: .weekOfYear), y: .value("Completed", week.count)
          )
          .foregroundStyle(Kind.tasks.tint)
          LineMark(x: .value("Week", week.start, unit: .weekOfYear), y: .value("Added", week.added))
            .foregroundStyle(HaruColors.statusWaiting).symbol(.circle)
        }.frame(height: 124)
        HStack {
          Label("Completed", systemImage: "square.fill").foregroundStyle(Kind.tasks.tint)
          Label("Added", systemImage: "circle.fill").foregroundStyle(HaruColors.statusWaiting)
        }.font(.caption)
        LabeledContent("Open estimates", value: "\(info.workload) min")
        LabeledContent("No changes in 14 days", value: String(info.stale))
        if info.estimate > 0 {
          LabeledContent(
            "Estimated / focused", value: "\(info.estimate) / \(Int(info.actual/60)) min")
          Text("Completed tasks with both a time estimate and focus sessions.").font(.caption)
            .foregroundStyle(.secondary)
        }
        if let forecast = info.forecast {
          LabeledContent(
            "Projected finish", value: forecast.formatted(date: .abbreviated, time: .omitted))
          Text("Based on effort finished over the last four full weeks, assuming no new work.")
            .font(.caption).foregroundStyle(.secondary)
        }
        if !info.statusTime.isEmpty {
          Text("Time in stage").font(.headline)
          ForEach(info.statusTime.keys.sorted(), id: \.self) { key in
            LabeledContent(
              stages.first { $0.id == key }?.name
                ?? (UUID(uuidString: key) == nil ? key : "Custom stage"),
              value: Duration.seconds(info.statusTime[key] ?? 0).formatted(
                .units(allowed: [.days, .hours, .minutes], width: .abbreviated)))
          }
        }
      }.font(.callout).padding(.vertical, 8)
    }
  }
#endif

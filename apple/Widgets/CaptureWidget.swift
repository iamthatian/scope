import AppIntents
import SwiftUI
import WidgetKit

private let domain = Bundle.main.object(forInfoDictionaryKey: "HaruDomain") as? String ?? ""
private let appName = "Haru " + domain
private let symbol =
  domain == "Tasks" ? "checkmark.circle" : domain == "Journal" ? "book.closed" : "square.and.pencil"
private struct Snapshot: TimelineEntry { let date = Date() }
private struct Provider: TimelineProvider {
  func placeholder(in context: Context) -> Snapshot { Snapshot() }
  func getSnapshot(in context: Context, completion: @escaping (Snapshot) -> Void) {
    completion(Snapshot())
  }
  func getTimeline(in context: Context, completion: @escaping (Timeline<Snapshot>) -> Void) {
    completion(Timeline(entries: [Snapshot()], policy: .never))
  }
}
private struct CaptureActions: View {
  @Environment(\.widgetFamily) private var family
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Label(appName, systemImage: symbol).font(.caption)
      #if os(iOS)
        if family != .accessoryRectangular { links }
      #else
        links
      #endif
      Button(intent: OpenCaptureIntent()) { Label("Capture", systemImage: "plus") }
        .buttonStyle(.plain)
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
  @ViewBuilder private var links: some View {
    Spacer()
    if domain == "Tasks" {
      Link(destination: URL(string: "haru-tasks://today")!) {
        Label("Today", systemImage: "sun.max")
      }
      if family == .systemMedium {
        Link(destination: URL(string: "haru-tasks://habits")!) {
          Label("Habits", systemImage: "repeat.circle")
        }
      }
      Link(destination: URL(string: "haru-tasks://focus")!) {
        Label("Focus", systemImage: "timer")
      }
    }
  }
}
struct CaptureWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "HaruCapture" + domain, provider: Provider()) { _ in
      CaptureActions()
        .containerBackground(.background, for: .widget)
        .widgetURL(URL(string: "haru-" + domain.lowercased() + "://capture"))
    }.configurationDisplayName("Quick Capture").description("Start writing in \(appName).")
      #if os(iOS)
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular])
      #else
        .supportedFamilies([.systemSmall, .systemMedium])
      #endif
  }
}
#if os(iOS) || os(macOS)
  @available(iOS 18.0, macOS 26.0, *)
  struct CaptureControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
      StaticControlConfiguration(kind: "HaruControl" + domain) {
        ControlWidgetButton(action: OpenCaptureIntent()) {
          Label("Capture in \(appName)", systemImage: symbol)
        }
      }.displayName("Quick Capture")
    }
  }
#endif
@main struct HaruCaptureWidgets: WidgetBundle {
  var body: some Widget {
    CaptureWidget()
    #if TASKS
      HabitWidget()
    #endif
    #if os(iOS) && TASKS
      FocusActivityWidget()
    #endif
    #if os(iOS) || os(macOS)
      if #available(iOS 18.0, macOS 26.0, *) { CaptureControl() }
    #endif
  }
}

#if os(iOS)
  import ActivityKit
  struct FocusActivityWidget: Widget {
    var body: some WidgetConfiguration {
      ActivityConfiguration(for: HaruFocusAttributes.self) { context in
        VStack(alignment: .leading) {
          Label("Haru · Focus", systemImage: "timer").font(.headline)
          FocusClock(dates: context.state.boundaries, compact: false)
        }.padding().widgetURL(URL(string: "haru-tasks://focus"))
      } dynamicIsland: { context in
        DynamicIsland {
          DynamicIslandExpandedRegion(.leading) { Label("Haru", systemImage: "timer") }
          DynamicIslandExpandedRegion(.bottom) {
            FocusClock(dates: context.state.boundaries, compact: false)
          }
        } compactLeading: {
          Image(systemName: "timer")
        } compactTrailing: {
          FocusClock(dates: context.state.boundaries, compact: true).frame(width: 58)
        } minimal: {
          Image(systemName: "timer")
        }
        .widgetURL(URL(string: "haru-tasks://focus"))
      }
    }
  }
  private struct FocusClock: View {
    let dates: [Date]
    let compact: Bool
    var body: some View {
      if let end = dates.last {
        if !compact { Text("Four rounds · includes breaks") }
        Text(timerInterval: Date.distantPast...end, countsDown: true).monospacedDigit()
      }
    }
  }
#endif

#if TASKS
struct HabitTapIntent: AppIntent {
  static var title: LocalizedStringResource = "Update habit"
  static var isDiscoverable: Bool { false }
  static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
  @Parameter(title: "Occurrence") var occurrence: String
  @Parameter(title: "Current amount") var expected: Int
  @Parameter(title: "Subtract") var subtract: Bool

  init() {}
  init(_ row: HabitWidgetRow, amount: Int, subtract: Bool) {
    occurrence = row.id
    expected = amount
    self.subtract = subtract
  }

  func perform() async throws -> some IntentResult {
    defer { WidgetCenter.shared.reloadTimelines(ofKind: HabitWidgetStore.kind) }
    try HabitWidgetStore.shared().update {
      try $0.tap(id: occurrence, expected: expected, subtract: subtract, now: Date())
    }
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
      CFNotificationName(HabitWidgetStore.changed as CFString), nil, nil, true)
    return .result()
  }
}

struct HabitSnapshot: TimelineEntry {
  let date: Date
  let state: HabitWidgetState
  var rows: [HabitWidgetRow] {
    guard state.zone == TimeZone.current.identifier else { return [] }
    return state.rows.filter { Calendar.current.isDate($0.day, inSameDayAs: date) }
  }
}

private struct HabitProvider: TimelineProvider {
  func placeholder(in context: Context) -> HabitSnapshot {
    let day = Calendar.current.startOfDay(for: Date())
    var state = HabitWidgetState()
    state.rows = ["Read", "Walk", "Practice"].enumerated().map { index, title in
      HabitWidgetRow(habit: title, name: title, day: day, dayKey: "", revision: 1, entryRevision: 0,
        amount: index == 1 ? 10 : 0, total: index == 1 ? 10 : 0, target: index == 1 ? 30 : 1,
        minutes: index == 1, binary: index != 1, weekly: false, weekStart: nil)
    }
    return HabitSnapshot(date: day, state: state)
  }
  func getSnapshot(in context: Context, completion: @escaping (HabitSnapshot) -> Void) {
    completion(context.isPreview ? placeholder(in: context) : snapshot())
  }
  private func snapshot() -> HabitSnapshot {
    HabitSnapshot(date: Date(), state: (try? HabitWidgetStore.shared().read()) ?? HabitWidgetState())
  }
  func getTimeline(in context: Context, completion: @escaping (Timeline<HabitSnapshot>) -> Void) {
    let entry = snapshot()
    let tomorrow = Calendar.current.dateInterval(of: .day, for: entry.date)!.end
    let retry = entry.state.through == nil ? min(tomorrow, entry.date.addingTimeInterval(1800)) : tomorrow
    completion(Timeline(entries: [entry, HabitSnapshot(date: tomorrow, state: entry.state)], policy: .after(retry)))
  }
}

struct HabitWidgetView: View {
  let entry: HabitSnapshot
  @Environment(\.widgetFamily) private var family
  private var compact: Bool { family == .systemSmall }
  private var limit: Int { compact ? 2 : family == .systemLarge ? 7 : 3 }

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack {
        Label("Habits", systemImage: "repeat.circle").font(.caption)
        Spacer()
        if entry.rows.count > limit { Text("+\(entry.rows.count - limit)").font(.caption).foregroundStyle(.secondary) }
      }
      if entry.rows.isEmpty {
        Spacer()
        if entry.state.zone != TimeZone.current.identifier || (entry.state.through ?? .distantPast) <= entry.date {
          Text("Open Tasks to refresh").font(.callout)
        } else if entry.state.rows.isEmpty {
          Text("Choose Show in widget in habit properties.").font(.caption)
        } else { Text("No habits today").font(.callout) }
        Spacer()
      } else {
        ForEach(entry.rows.prefix(limit)) { row in
          HStack(spacing: 4) {
            if row.binary { action(row) }
            else if !compact {
              let fraction = min(1, Double(entry.state.total(row)) / Double(max(1, row.target)))
              ZStack {
                Circle().stroke(.tertiary, lineWidth: 1.5)
                Circle().trim(from: 0, to: fraction).stroke(.primary, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                  .rotationEffect(.degrees(-90))
              }.frame(width: 12, height: 12).frame(width: 30).accessibilityHidden(true)
            }
            Link(destination: URL(string: "haru-tasks://habits/" + row.habit)!) {
              VStack(alignment: .leading, spacing: 1) {
                Text(row.name).font(.callout).foregroundStyle(.primary).lineLimit(1)
                if !row.binary || row.weekly {
                  let value = "\(entry.state.total(row))/\(row.target)"
                  Text(row.minutes ? "\(value) min" : value)
                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
                }
              }.frame(maxWidth: .infinity, alignment: .leading)
            }.buttonStyle(.plain).tint(.primary)
            if !row.binary {
              if !compact && entry.state.amount(row) > 0 { action(row, subtract: true) }
              action(row)
            }
          }.frame(maxHeight: .infinity).privacySensitive()
        }
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  private func action(_ row: HabitWidgetRow, subtract: Bool = false) -> some View {
    let amount = entry.state.amount(row)
    return Button(intent: HabitTapIntent(row, amount: amount, subtract: subtract)) {
      Group {
        if row.binary {
          Image(systemName: amount > 0 ? "checkmark.circle.fill" : "circle")
        } else if row.minutes {
          Text(subtract ? "−5" : "+5").font(.callout.monospacedDigit())
        } else { Image(systemName: subtract ? "minus.circle" : "plus.circle") }
      }.frame(minWidth: 30, minHeight: 30).contentShape(Rectangle())
    }.buttonStyle(.plain)
      .accessibilityLabel(row.binary ? (amount > 0 ? "Undo \(row.name)" : "Check in \(row.name)") :
        (subtract ? "Subtract \(row.step) from \(row.name)" : "Add \(row.step) to \(row.name)"))
  }
}

struct HabitWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: HabitWidgetStore.kind, provider: HabitProvider()) { entry in
      HabitWidgetView(entry: entry)
        .containerBackground(.background, for: .widget)
        .widgetURL(URL(string: "haru-tasks://habits"))
    }.configurationDisplayName("Habits").description("Check in on habits you choose in Tasks.")
      .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
  }
}
#endif

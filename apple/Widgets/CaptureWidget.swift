import AppIntents
import SwiftUI
import WidgetKit

private let domain = Bundle.main.object(forInfoDictionaryKey: "HaruDomain") as? String ?? ""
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
      Label("Haru " + domain, systemImage: symbol).font(.caption)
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
    }.configurationDisplayName("Quick Capture").description("Start writing in Haru " + domain + ".")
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
          Label("Capture in " + domain, systemImage: symbol)
        }
      }.displayName("Quick Capture")
    }
  }
#endif
@main struct HaruCaptureWidgets: WidgetBundle {
  var body: some Widget {
    CaptureWidget()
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

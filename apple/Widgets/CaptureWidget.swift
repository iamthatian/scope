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
struct CaptureWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "HaruCapture" + domain, provider: Provider()) { _ in
      VStack(alignment: .leading, spacing: 6) {
        Image(systemName: symbol).font(.title)
        Spacer()
        Text("Haru " + domain).font(.caption)
        Label("Capture", systemImage: "plus").font(.headline)
      }.frame(maxWidth: .infinity, alignment: .leading)
        .containerBackground(.background, for: .widget)
        .widgetURL(URL(string: "haru-" + domain.lowercased() + "://capture"))
    }.configurationDisplayName("Quick Capture").description("Start writing in Haru " + domain + ".")
      .supportedFamilies([.systemSmall])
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
    #if os(iOS) || os(macOS)
      if #available(iOS 18.0, macOS 26.0, *) { CaptureControl() }
    #endif
  }
}

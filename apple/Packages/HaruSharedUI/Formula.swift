import SwiftUI
import WebKit

struct Formula: View {
  let markup: String
  var body: some View {
    Container(markup: markup).frame(height: 132)
  }
  fileprivate struct Container {
    let markup: String
    func make() -> WKWebView {
      let config = WKWebViewConfiguration()
      config.websiteDataStore = .nonPersistent()
      config.defaultWebpagePreferences.allowsContentJavaScript = false
      return WKWebView(frame: .zero, configuration: config)
    }
    final class Coordinator { var loaded = "" }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func update(_ view: WKWebView, _ coordinator: Coordinator) {
      guard coordinator.loaded != markup else { return }
      coordinator.loaded = markup
      let html = """
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <style>:root{color-scheme:light dark}body{font-size:24px}math{width:max-content;margin:12px auto}</style>
        \(markup)
        """
      view.loadHTMLString(html, baseURL: nil)
    }
  }
}
#if os(macOS)
  extension Formula.Container: NSViewRepresentable {
    func makeNSView(context: Context) -> WKWebView { make() }
    func updateNSView(_ view: WKWebView, context: Context) { update(view, context.coordinator) }
  }
#else
  extension Formula.Container: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView { make() }
    func updateUIView(_ view: WKWebView, context: Context) { update(view, context.coordinator) }
  }
#endif

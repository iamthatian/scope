import SwiftUI
import UniformTypeIdentifiers

#if os(macOS)
  typealias ShareBase = NSViewController
#else
  typealias ShareBase = UIViewController
#endif

final class ShareController: ShareBase {
  override func viewDidLoad() {
    super.viewDidLoad()
    let form = ShareForm(context: extensionContext)
    #if os(macOS)
      preferredContentSize = NSSize(width: 460, height: 330)
      let host = NSHostingController(rootView: form)
    #else
      let host = UIHostingController(rootView: form)
    #endif
    addChild(host)
    host.view.frame = view.bounds
    #if os(macOS)
      host.view.autoresizingMask = [.width, .height]
    #else
      host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    #endif
    view.addSubview(host.view)
    #if os(iOS)
      host.didMove(toParent: self)
    #endif
  }
  #if os(macOS)
    override func loadView() { view = NSView(frame: NSRect(x: 0, y: 0, width: 460, height: 330)) }
  #endif
}
private typealias Field<T> = SwiftUI.State<T>
private struct ShareForm: View {
  let context: NSExtensionContext?
  let domain = Bundle.main.object(forInfoDictionaryKey: "HaruDomain") as? String ?? ""
  @Field private var captureID = UUID()
  @Field private var text = ""
  @Field private var error: String?
  @Field private var loading = true
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Haru " + domain).font(.headline)
      TextEditor(text: $text).disabled(loading)
      Text(
        "Review this encrypted draft in Quick Capture before adding it to your library."
      ).font(.caption)
      if let error { Text(error).foregroundStyle(.red) }
      HStack {
        Button("Cancel") { context?.cancelRequest(withError: CocoaError(.userCancelled)) }
        Spacer()
        Button("Save draft") {
          do {
            guard let inbox = ShareInbox(app: domain) else {
              throw CocoaError(.fileWriteNoPermission)
            }
            try inbox.enqueue(text,id:captureID)
            context?.completeRequest(returningItems: nil)
          } catch { self.error = error.localizedDescription }
        }.disabled(
          loading || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || text.utf8.count > 1024 * 1024)
      }
    }.padding().task {
      guard loading else { return }
      defer { loading = false }
      var parts = [String]()
      do {
        for item in context?.inputItems as? [NSExtensionItem] ?? [] {
          if let body = item.attributedContentText?.string { parts.append(body) }
          for provider in item.attachments ?? [] {
            let url = UTType.url.identifier
            let plain = UTType.plainText.identifier
            if provider.hasItemConformingToTypeIdentifier(url),
              let value = try await provider.loadItem(forTypeIdentifier: url) as? URL,
              ["https", "http"].contains(value.scheme?.lowercased() ?? "")
            {
              parts.append(value.absoluteString)
            } else if provider.hasItemConformingToTypeIdentifier(plain),
              let body = try await provider.loadItem(forTypeIdentifier: plain) as? String,
              !parts.contains(body)
            {
              parts.append(body)
            }
          }
        }
        text = parts.joined(separator: "\n\n")
        if text.isEmpty { error = "Share text or a web link." }
        if text.utf8.count > 1024 * 1024 { error = "Shorten the draft to 1 MiB." }
      } catch { self.error = error.localizedDescription }
    }
  }
}

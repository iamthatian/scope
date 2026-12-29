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
      let host = NSHostingController(rootView: form.haruKeyboardFocus(accent: .primary))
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
  @Field private var source = ""
  @Field private var files = [String: Data]()
  @Field private var text = ""
  @Field private var error: String?
  @Field private var loading = true
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Haru " + domain).font(.headline)
      TextEditor(text: $text).disabled(loading)
      if !source.isEmpty { Text(source).font(.caption).lineLimit(1) }
      if !files.isEmpty {
        Text(files.keys.sorted().joined(separator: ", ")).font(.caption).lineLimit(2)
      }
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
            try inbox.enqueue(
              SharedCapture(text: text, source: source, files: files), id: captureID)
            context?.completeRequest(returningItems: nil)
          } catch { self.error = error.localizedDescription }
        }.disabled(
          loading || (files.isEmpty && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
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
              if source.isEmpty {
                source = value.absoluteString
              } else if source != value.absoluteString {
                parts.append(value.absoluteString)
              }
            } else if provider.hasItemConformingToTypeIdentifier(plain),
              let body = try await provider.loadItem(forTypeIdentifier: plain) as? String,
              !parts.contains(body)
            {
              parts.append(body)
            } else if let type = provider.registeredTypeIdentifiers.compactMap({ UTType($0) })
              .first(where: {
                $0.conforms(to: .image) || $0.conforms(to: .pdf) || $0.conforms(to: .audio)
              })
            {
              let limit = 32 * 1024 * 1024 - files.values.reduce(0, { $0 + $1.count })
              let bytes: Data = try await withCheckedThrowingContinuation { continuation in
                _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) {
                  file, problem in
                  do {
                    if let problem { throw problem }
                    guard let file else { throw CocoaError(.fileReadUnknown) }
                    let handle = try FileHandle(forReadingFrom: file)
                    defer { try? handle.close() }
                    guard let data = try handle.read(upToCount: limit + 1), !data.isEmpty,
                      data.count <= limit
                    else { throw CocoaError(.fileReadTooLarge) }
                    continuation.resume(returning: data)
                  } catch { continuation.resume(throwing: error) }
                }
              }
              let name = provider.suggestedName ?? "Attachment"
              let ext = type.preferredFilenameExtension ?? "data"
              var label = URL(fileURLWithPath: name).lastPathComponent
              if !label.lowercased().hasSuffix("." + ext) { label += "." + ext }
              while files[label] != nil { label = "Copy-" + label }
              files[label] = bytes
            }
          }
        }
        if parts.isEmpty && files.isEmpty && !source.isEmpty {
          parts.append(source)
          source = ""
        }
        text = parts.joined(separator: "\n\n")
        if text.isEmpty && files.isEmpty { error = String(localized: "Share text, a link, image, PDF or audio.") }
        if text.utf8.count > 1024 * 1024 { error = String(localized: "Shorten the draft to 1 MiB.") }
      } catch { self.error = error.localizedDescription }
    }
  }
}

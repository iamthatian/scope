import WebKit
import CryptoKit
import ImageIO
import Security

private struct RenderPixels: Codable, Sendable {
  let data: Data
  let size: CGSize
  let descent: CGFloat
  let vector: String
}

// Disk entries hold private document content. Use a device-only Keychain key,
// authenticate the request as well as the pixels, and fail closed to memory only.
actor PreviewStore {
  static let shared = PreviewStore()
  private var key: SymmetricKey?
  private let folder: URL?
  private init() {
    folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
      .appendingPathComponent(Bundle.main.bundleIdentifier ?? "Haru").appendingPathComponent("DiagramPreviews")
  }
  #if HARU_RENDER_TEST
  init(directory: URL, key: SymmetricKey) {
    self.folder = directory
    self.key = key
  }
  #endif
  private func secret() -> SymmetricKey? {
    if let key { return key }
    guard let bundle = Bundle.main.bundleIdentifier,
      ProcessInfo.processInfo.environment["HARU_TEST_DIR"] == nil else { return nil }
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: bundle + ".previews",
      kSecAttrAccount as String: "v1", kSecAttrSynchronizable as String: false
    ]
    var lookup = query
    lookup[kSecReturnData as String] = true
    var item: CFTypeRef?
    let status = SecItemCopyMatching(lookup as CFDictionary, &item)
    if status == errSecSuccess, let data = item as? Data, data.count == 32 {
      key = SymmetricKey(data: data)
    } else if status == errSecItemNotFound {
      let fresh = SymmetricKey(size: .bits256)
      var add = query
      add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
      add[kSecValueData as String] = fresh.withUnsafeBytes { Data($0) }
      if SecItemAdd(add as CFDictionary, nil) == errSecSuccess { key = fresh }
    }
    return key
  }
  private func file(_ id: Data, _ secret: SymmetricKey) -> URL? {
    let name = HMAC<SHA256>.authenticationCode(for: id, using: secret).map { String(format:"%02x",$0) }.joined()
    return folder?.appendingPathComponent(name)
  }
  func read(_ id: Data) -> InlineRenderer.ResultImage? {
    guard let key = secret(), let url = file(id,key),
      let bytes = try? Data(contentsOf: url), bytes.count < 20000000,
      let box = try? AES.GCM.SealedBox(combined: bytes),
      let data = try? AES.GCM.open(box, using: key, authenticating: id),
      let pixels = try? PropertyListDecoder().decode(RenderPixels.self, from: data)
    else { return nil }
    return InlineRenderer.ResultImage(pixels)
  }
  func write(_ image: InlineRenderer.ResultImage, id: Data) {
    let pixels = image.pixels
    guard let folder, let key = secret(), let url = file(id,key),
      let data = try? PropertyListEncoder().encode(pixels), data.count < 19000000,
      let sealed = try? AES.GCM.seal(data, using: key, authenticating: id).combined else { return }
    let fm = FileManager.default
    try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
    try? sealed.write(to: url, options: .atomic)
    let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
    let files = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? []
    var total = 0
    let entries = files.compactMap { f -> (URL, Date, Int)? in
      guard let info = try? f.resourceValues(forKeys: keys) else { return nil }
      return (f, info.contentModificationDate ?? .distantPast, info.fileSize ?? 0)
    }
    for (i, entry) in entries.sorted(by: { $0.1 > $1.1 }).enumerated() {
      total += entry.2
      if total > 64000000 || i >= 128 { try? fm.removeItem(at: entry.0) }
    }
  }
}

@MainActor final class InlineRenderer: NSObject, WKNavigationDelegate {
  static let shared = InlineRenderer()
  struct Request: Codable, Sendable {
    let source: String
    let diagram: Bool
    let display: Bool
    let size: CGFloat
    let dark: Bool
    func digest() -> Data {
      var hash = SHA256()
      hash.update(data: Data("v3|\(diagram)|\(display)|\(size)|\(dark)|".utf8))
      hash.update(data: Data(source.utf8))
      return Data(hash.finalize())
    }
  }

  final class ResultImage: Sendable {
    fileprivate let pixels: RenderPixels
    let bitmap: CGImage
    var data: Data { pixels.data }
    var vector: String { pixels.vector }
    var size: CGSize { pixels.size }
    var descent: CGFloat { pixels.descent }
    fileprivate init?(_ pixels: RenderPixels) {
      guard let src = CGImageSourceCreateWithData(pixels.data as CFData, nil),
        let bitmap = CGImageSourceCreateImageAtIndex(src, 0,
          [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { return nil }
      self.pixels = pixels
      self.bitmap = bitmap
    }
  }

  private final class Job {
    let id: Data
    let request: Request
    var listeners = [UUID: (CheckedContinuation<ResultImage?, Never>, @MainActor () -> Bool)]()
    init(_ id: Data, _ request: Request) { self.id = id; self.request = request }
  }
  private var queue = [Job]()
  private var deferredStart: Task<Void, Never>?
  #if os(macOS) && !HARU_RENDER_HELPER
  #if HARU_RENDER_TEST
  var activeListenerCount: Int { queue.first?.listeners.count ?? 0 }
  var hasIsolatedPreview: Bool { worker != nil && page == nil && idle == nil }
  #endif
  private var worker: PreviewWorker?
  private let executable: URL? = {
    #if HARU_BENCH
    if ProcessInfo.processInfo.environment["HARU_COLD_CONTROL"] == "1" { return nil }
    guard let path = ProcessInfo.processInfo.environment["HARU_PREVIEW_HELPER"] else { return nil }
    return URL(fileURLWithPath: path)
    #else
    return Bundle.main.url(forAuxiliaryExecutable: "HaruPreview")
    #endif
  }()
  #endif
  private var rendering = false
  private var page: WKWebView?
  private var idle: WKWebView?
  private var releaseIdle: Task<Void, Never>?
  private var timeout: Task<Void, Never>?
  private let cache = NSCache<NSData, ResultImage>()

  func image(_ request: Request, visible: @escaping @MainActor () -> Bool = { true }) async -> ResultImage? {
    guard request.source.utf8.count <= (request.diagram ? 1048576 : 65536), !Task.isCancelled else { return nil }
    let id = await Task.detached { request.digest() }.value
    if let hit = cache.object(forKey: id as NSData) { return hit }
    #if !HARU_RENDER_HELPER
    if request.diagram, let hit = await PreviewStore.shared.read(id) {
      remember(hit, id)
      return hit
    }
    #endif
    guard !Task.isCancelled else { return nil }
    if let hit = cache.object(forKey: id as NSData) { return hit }
    let token = UUID()
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        let job: Job
        if let existing = queue.first(where: { $0.id == id }) { job = existing }
        else {
          job = Job(id, request)
          queue.append(job)
        }
        job.listeners[token] = (continuation, visible)
        // Give other attachments in the same layout pass a chance to enqueue.
        if !rendering && !visible() {
          if deferredStart == nil {
            deferredStart = Task { [weak self] in
              try? await Task.sleep(for: .milliseconds(16))
              self?.deferredStart = nil
              self?.start()
            }
          }
        } else { start() }
      }
    } onCancel: {
      Task { @MainActor in self.cancel(id, token) }
    }
  }

  private func cancel(_ id: Data, _ token: UUID) {
    guard let index = queue.firstIndex(where: { $0.id == id }) else { return }
    let job = queue[index]
    job.listeners.removeValue(forKey: token)?.0.resume(returning: nil)
    if job.listeners.isEmpty {
      if index == 0 && rendering { finish(nil) } else { queue.remove(at: index) }
    }
  }

  private func makeView() -> WKWebView {
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    return WKWebView(frame: CGRect(x: 0, y: 0, width: 960, height: 640), configuration: config)
  }

  #if os(iOS)
  // WebKit's UIKit objects require the main actor. Split construction and
  // navigation across turns so input can run between synchronous stages.
  private var staging = false
  private func stageView() {
    guard !staging, !rendering, preparing == nil, idle == nil else { return }
    staging = true
    prepared = true
    Task {
      let config = WKWebViewConfiguration()
      try? await Task.sleep(for: .milliseconds(16))
      guard !queue.isEmpty else { staging = false; return }
      config.websiteDataStore = .nonPersistent()
      try? await Task.sleep(for: .milliseconds(16))
      let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 960, height: 640), configuration: config)
      try? await Task.sleep(for: .milliseconds(16))
      staging = false
      guard !queue.isEmpty else { return }
      idle = web
      start()
    }
  }

  #endif

  private var preparing: WKWebView?
  private var prepared = false
  // Retained for the launch-warmup benchmark control.
  func prepareForEditing() {
    guard !prepared, !rendering, idle == nil, queue.isEmpty else { return }
    prepared = true
    loadBlank(makeView())
  }

  private func loadBlank(_ web: WKWebView) {
    preparing = web
    web.navigationDelegate = self
    web.loadHTMLString("<!doctype html><meta charset=utf-8>", baseURL: nil)
    timeout = Task { [weak self, weak web] in
      try? await Task.sleep(for: .seconds(4))
      guard !Task.isCancelled, let self, let web, preparing === web else { return }
      endPreparation(reuse: false)
    }
  }

  private func endPreparation(reuse: Bool) {
    timeout?.cancel()
    preparing?.navigationDelegate = nil
    if reuse, let web = preparing { retainIdle(web, seconds: 30) }
    else { preparing?.stopLoading() }
    preparing = nil
    start()
  }

  private func retainIdle(_ web: WKWebView, seconds: Int) {
    idle = web
    releaseIdle?.cancel()
    releaseIdle = Task { [weak self] in
      try? await Task.sleep(for: .seconds(seconds))
      if !Task.isCancelled { self?.idle = nil }
    }
  }

  private func start() {
    guard preparing == nil, !rendering, !queue.isEmpty else { return }
    if let i = queue.firstIndex(where: { $0.listeners.values.contains { $0.1() } }), i > 0 {
      let job = queue.remove(at: i)
      queue.insert(job, at: 0)
    }
    #if os(iOS)
    if idle == nil {
      stageView()
      return
    }
    #endif
    rendering = true
    prepared = true
    let request = queue[0].request
    #if os(macOS) && !HARU_RENDER_HELPER
    if let executable {
      releaseIdle?.cancel()
      if worker == nil { worker = PreviewWorker() }
      guard let worker else { finish(nil); return }
      let job = queue[0]
      timeout = Task {
        try? await Task.sleep(for: .seconds(request.diagram ? 65 : 15))
        if !Task.isCancelled, queue.first === job { finish(nil) }
      }
      Task {
        let result = await worker.render(request, executable: executable)
        if queue.first === job { finish(result) }
      }
      return
    }
    #endif
    #if HARU_BENCH
      let folder = URL(fileURLWithPath: "apple/InlineRender", isDirectory: true)
    #else
      guard let folder = Bundle.main.resourceURL?.appendingPathComponent("InlineRender") else {
        finish(nil)
        return
      }
    #endif
    releaseIdle?.cancel()
    let web: WKWebView
    if let idle {
      web = idle
      self.idle = nil
    } else {
      web = makeView()
    }
    page = web
    web.navigationDelegate = self
    timeout = Task { [weak self, weak web] in
      try? await Task.sleep(for: .seconds(request.diagram ? 60 : 10))
      guard !Task.isCancelled, let self, let web, self.page === web else { return }
      self.finish(nil)
    }
    let file = folder.appendingPathComponent(request.diagram ? "mermaid.html" : "mathjax.html")
    web.loadFileURL(file, allowingReadAccessTo: folder)
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    if webView === preparing { endPreparation(reuse: true); return }
    guard webView === page, let r = queue.first?.request else { return }
    webView.callAsyncJavaScript(
      "return await paint(source,diagram,display,size,dark)",
      arguments: [
        "source": r.source, "diagram": r.diagram, "display": r.display, "size": Double(r.size),
        "dark": r.dark,
      ], in: nil, in: .page
    ) { [weak self, weak webView] result in
      guard let self, let webView, self.page === webView else { return }
      guard let fields = try? result.get() as? [String: Any], let png = fields["png"] as? String,
        let w = fields["width"] as? Double, let h = fields["height"] as? Double,
        let d = fields["descent"] as? Double, let vector = fields["vector"] as? String, w > 0, h > 0
      else { self.finish(nil); return }
      Task { [weak webView] in
        let output = await Task.detached { () -> ResultImage? in
          guard png.utf8.count < 20000000, let data = Data(base64Encoded: png) else { return nil }
          return ResultImage(RenderPixels(data: data, size: CGSize(width:w,height:h),
            descent: min(h,d), vector: vector))
        }.value
        guard let webView, self.page === webView else { return }
        self.finish(output)
      }
    }
  }
  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
    if preparing === webView { endPreparation(reuse: false) }
    else if page === webView { finish(nil) }
  }
  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    if preparing === webView { endPreparation(reuse: false) }
    else if page === webView { finish(nil) }
  }
  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    if preparing === webView { endPreparation(reuse: false) }
    else if page === webView { finish(nil) }
  }
  private func remember(_ result: ResultImage, _ id: Data) {
    cache.totalCostLimit = 32000000
    cache.countLimit = 128
    cache.setObject(result, forKey: id as NSData, cost: result.data.count + result.vector.utf8.count
      + result.bitmap.bytesPerRow * result.bitmap.height)
  }
  private func finish(_ result: ResultImage?) {
    timeout?.cancel()
    page?.navigationDelegate = nil
    page?.stopLoading()
    // A fresh navigation discards the previous JS world. Never reuse a page
    // after cancellation, a timeout, or a failed render.
    if result != nil, let page { retainIdle(page, seconds: 12) }
    page = nil
    rendering = false
    #if os(macOS) && !HARU_RENDER_HELPER
    if let worker {
      if result == nil {
        worker.stop()
        self.worker = nil
      } else {
        releaseIdle = Task { [weak self] in
          try? await Task.sleep(for: .seconds(12))
          guard !Task.isCancelled, self?.worker === worker else { return }
          worker.stop()
          self?.worker = nil
        }
      }
    }
    #endif
    let job = queue.removeFirst()
    if let result {
      remember(result, job.id)
      #if !HARU_RENDER_HELPER
      if job.request.diagram {
        Task { await PreviewStore.shared.write(result, id: job.id) }
      }
      #endif
    }
    for listener in job.listeners.values { listener.0.resume(returning: result) }
    start()
  }
}

#if os(macOS)
// One length-prefixed binary plist per request/response. The socket is inherited
// as stdin, never named or published. No source appears in arguments or files.
private enum RenderChannel {
  static func send<T: Encodable>(_ value: T, to file: FileHandle) throws {
    let bytes = try PropertyListEncoder().encode(value)
    var size = UInt64(bytes.count).bigEndian
    try file.write(contentsOf: withUnsafeBytes(of: &size) { Data($0) })
    try file.write(contentsOf: bytes)
  }

  static func read<T: Decodable>(_ type: T.Type, from file: FileHandle) throws -> T {
    func exact(_ length: Int) throws -> Data {
      var data = Data()
      while data.count < length {
        guard let chunk = try file.read(upToCount: length - data.count), !chunk.isEmpty
        else { throw CocoaError(.fileReadCorruptFile) }
        data.append(chunk)
      }
      return data
    }
    let length = try exact(8).withUnsafeBytes { $0.loadUnaligned(as: UInt64.self).bigEndian }
    guard length <= 64 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
    return try PropertyListDecoder().decode(type, from: exact(Int(length)))
  }

  struct Reply: Codable { let pixels: RenderPixels? }
}

#if HARU_RENDER_HELPER
@main private struct PreviewHelper {
  @MainActor static func main() async {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.prohibited)
    let socket = FileHandle.standardInput
    while let request = try? await Task.detached(operation: {
      try RenderChannel.read(InlineRenderer.Request.self, from: socket)
    }).value {
      let pixels = await InlineRenderer.shared.image(request)?.pixels
      do {
        try await Task.detached {
          try RenderChannel.send(RenderChannel.Reply(pixels: pixels), to: socket)
        }.value
      } catch { return }
    }
  }
}
#else
// Blocking IPC runs on a dedicated serial queue, never on the editor or
// Swift's cooperative executor. Each worker has at most one outstanding job.
private final class PreviewWorker: Sendable {
  private let queue = DispatchQueue(label: "Haru.preview", qos: .userInitiated)
  private let process = Process()
  private let socket: FileHandle

  init?() {
    var pair = [Int32](repeating: -1, count: 2)
    guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { return nil }
    for fd in pair {
      var yes: Int32 = 1
      _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout.size(ofValue: yes)))
      _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
    }
    socket = FileHandle(fileDescriptor: pair[0], closeOnDealloc: true)
    process.standardInput = FileHandle(fileDescriptor: pair[1], closeOnDealloc: true)
  }

  func render(_ request: InlineRenderer.Request, executable: URL) async -> InlineRenderer.ResultImage? {
    await withCheckedContinuation { continuation in
      queue.async { [self] in
        do {
          if process.executableURL == nil {
            process.executableURL = executable
            process.qualityOfService = .userInitiated
            defer { try? (process.standardInput as? FileHandle)?.close() }
            try process.run()
          }
          try RenderChannel.send(request, to: socket)
          let reply = try RenderChannel.read(RenderChannel.Reply.self, from: socket)
          continuation.resume(returning: reply.pixels.flatMap(InlineRenderer.ResultImage.init))
        } catch { continuation.resume(returning: nil) }
      }
    }
  }

  func stop() {
    shutdown(socket.fileDescriptor, SHUT_RDWR)
    queue.async { [process] in if process.isRunning { process.terminate() } }
  }
}
#endif
#endif

#if TASKS
  import SwiftUI

  // No callback server. The watch flag and observed status sync, the token,
  // response validators and permission to poll stay on this device.
  @MainActor final class GitHubWatcher: ObservableObject {
    @Published private(set) var errors = [UUID: String]()
    @Published private(set) var checked = [UUID: Date]()
    @Published private(set) var refreshing = false
    private var last = ""
    private var retryAfter = Date.distantPast
    private var requested = [String: Date]()
    private var cache = [String: (etag: String, state: String)]()
    private var epoch = 0

    func invalidate() {
      epoch += 1
      requested.removeAll()
      cache.removeAll()
      checked.removeAll()
      errors.removeAll()
      retryAfter = .distantPast
    }
    @discardableResult func accept(_ state: String, for target: Todo, in w: TaskList) -> Bool {
      guard !w.hasDrafts, let row = w.item(target.id), row.revision == target.revision,
        let url = row.githubURL, url == target.githubURL, row.githubWatch == true,
        !row.trashed, row.canceled == nil, row.recurrence == nil
      else { return false }
      if row.githubState != state {
        do {
          let token = try TaskAccess.change([row], "githubState", .github(url: url, state: state))
          w.remember(token, action: "GitHub update")
          w.reload()
        } catch {
          errors[row.id] = error.localizedDescription
          return false
        }
      }
      checked[row.id] = Date()
      errors[row.id] = nil
      return true
    }
    typealias Fetch = (GitHubReference, String?) async throws -> (GitHubReference.Result?, String?)
    func refresh(
      _ w: TaskList,
      fetch: Fetch = { ref, tag in
        try await ref.fetch(token: GitHubAccess.token(ref.repository), etag: tag)
      }
    ) async {
      guard !refreshing, w.ready, !w.hasDrafts, retryAfter <= Date() else { return }
      refreshing = true
      defer { refreshing = false }
      let generation = epoch
      let groups = Dictionary(
        grouping: w.items.filter {
          $0.githubWatch == true && $0.recurrence == nil && !$0.trashed && $0.canceled == nil
            && $0.githubURL != nil
        }
      ) { $0.githubURL ?? "" }
      let keys = groups.keys.sorted()
      let active = Set(groups.values.joined().map(\.id))
      errors = errors.filter { active.contains($0.key) }
      checked = checked.filter { active.contains($0.key) }
      requested = requested.filter { groups[$0.key] != nil }
      cache = cache.filter { groups[$0.key] != nil }
      guard !keys.isEmpty else { return }
      let start = keys.firstIndex(of: last).map { ($0 + 1) % keys.count } ?? 0
      var count = 0
      for offset in 0..<keys.count {
        if Task.isCancelled || generation != epoch || count >= 10 { return }
        let url = keys[(start + offset) % keys.count]
        guard let ref = GitHubReference(url), ref.url.absoluteString == url,
          let targets = groups[url]
        else { continue }
        if let prior = requested[url], Date().timeIntervalSince(prior) < 900 { continue }
        if count > 0 { do { try await Task.sleep(for: .seconds(1)) } catch { return } }
        guard generation == epoch, !Task.isCancelled else { return }
        last = url
        requested[url] = Date()
        count += 1
        do {
          let (result, tag) = try await fetch(ref, cache[url]?.etag)
          guard !Task.isCancelled, generation == epoch else {
            requested[url] = nil
            return
          }
          guard let state = result?.status ?? cache[url]?.state else {
            throw URLError(.cannotParseResponse)
          }
          if result != nil { cache[url] = tag.map { ($0, state) } }
          for row in targets {
            if !accept(state, for: row, in: w) { requested[url] = nil }
          }
        } catch is CancellationError {
          requested[url] = nil
          return
        } catch {
          guard generation == epoch else { return }
          for row in targets { errors[row.id] = error.localizedDescription }
          if let backoff = error as? GitHubAccess.Backoff {
            retryAfter = backoff.until
            return
          }
        }
      }
    }
  }
  struct GitHubRefresh: ViewModifier {
    @ObservedObject var w: TaskList
    private var watcher: GitHubWatcher { w.githubWatcher }
    @AppStorage("haru.tasks.github.poll") private var enabled = false
    @Environment(\.scenePhase) private var phase
    func body(content: Content) -> some View {
      content.environmentObject(watcher)
        .task(id: enabled && phase == .active) {
          guard enabled, phase == .active else { return }
          while !Task.isCancelled {
            await watcher.refresh(w)
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
          }
        }
    }
  }
#endif

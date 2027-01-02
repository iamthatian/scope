#if TASKS
import Combine
#if os(macOS)
import AppKit
#else
import UIKit
#endif

  // Restrict requests to the canonical REST endpoint for this issue or pull request.
  struct GitHubReference: Equatable {
    let url: URL
    let endpoint: URL
    let repository: String
    let label: String
    let pull: Bool
    init?(_ value: String) {
      guard let u = URLComponents(string: value.trimmingCharacters(in: .whitespacesAndNewlines)),
        u.scheme == "https", u.host?.lowercased() == "github.com", u.port == nil, u.user == nil,
        u.password == nil
      else { return nil }
      let p = u.path.split(separator: "/")
      guard p.count == 4, ["pull", "issues"].contains(p[2]),
        let number = Int(p[3]), number > 0,
        p.prefix(2).allSatisfy({ s in
          s != "." && s != ".."
            && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }
        })
      else { return nil }
      let repo = "\(p[0])/\(p[1])"
      let isPull = p[2] == "pull"
      guard let web = URL(string: "https://github.com/\(repo)/\(p[2])/\(number)"),
        let api = URL(
          string: "https://api.github.com/repos/\(repo)/\(isPull ? "pulls":"issues")/\(number)")
      else { return nil }
      repository = repo.lowercased()
      url = web
      endpoint = api
      label = repo + " #\(number)"
      pull = isPull
    }
    struct Result: Decodable {
      let title, state: String
      var html_url: String? = nil
      var status: String { merged == true ? "merged" : resolved ? "completed" : state }
      let merged: Bool?
      let state_reason: String?
      var resolved: Bool {
        merged == true || (merged == nil && state == "closed" && state_reason == "completed")
      }
    }
    func request(token: String?) throws -> URLRequest {
      var request = URLRequest(
        url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
      request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
      request.setValue("Haru-Tasks", forHTTPHeaderField: "User-Agent")
      if let token {
        guard !token.isEmpty, token.utf8.count <= 512,
          token.utf8.allSatisfy({ $0 > 32 && $0 < 127 })
        else {
          throw GitHubAccess.Failure("Check the token for spaces or line breaks.")
        }
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
      }
      return request
    }
    func check(token: String? = nil) async throws -> Result {
      guard let result = try await fetch(token: token, etag: nil).0 else {
        throw URLError(.badServerResponse)
      }
      return result
    }
    func fetch(token: String?, etag: String?) async throws -> (Result?, String?) {
      var request = try request(token: token)
      request.setValue(etag, forHTTPHeaderField: "If-None-Match")
      let config = URLSessionConfiguration.ephemeral
      #if HARU_ACCEPTANCE && targetEnvironment(simulator)
        config.protocolClasses = [RepositoryFixture.self]
      #endif
      config.httpShouldSetCookies = false
      config.urlCredentialStorage = nil
      let session = URLSession(
        configuration: config, delegate: GitHubAccess.NoRedirect(), delegateQueue: nil)
      defer { session.finishTasksAndInvalidate() }
      let (data, response) = try await session.data(for: request)
      try Task.checkCancellation()
      guard let http = response as? HTTPURLResponse, http.url == endpoint else {
        throw URLError(.badServerResponse)
      }
      if http.statusCode == 429
        || (http.statusCode == 403
          && (http.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0"
            || http.value(forHTTPHeaderField: "Retry-After") != nil))
      {
        let reset = Double(http.value(forHTTPHeaderField: "X-RateLimit-Reset") ?? "") ?? 0
        let delay = Double(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 60
        throw GitHubAccess.Backoff(
          until: max(Date().addingTimeInterval(max(60, delay)), Date(timeIntervalSince1970: reset)))
      }
      switch http.statusCode {
      case 304 where etag != nil: return (nil, etag)
      case 200: break
      case 401: throw GitHubAccess.Failure("Token invalid or expired. Reconnect GitHub.")
      case 403, 429:
        throw GitHubAccess.Failure(
          "Check repository permissions or retry after the GitHub rate limit resets.")
      case 404:
        throw GitHubAccess.Failure(
          "Item unavailable. Check the link and token access to this repository.")
      case 301, 302, 307, 308:
        throw GitHubAccess.Failure("Repository moved. Paste its new GitHub link.")
      default: throw GitHubAccess.Failure("Couldn’t reach GitHub. Try again later.")
      }
      let result = try JSONDecoder().decode(Result.self, from: data)
      guard pull == (result.merged != nil), ["open", "closed"].contains(result.state),
        result.merged != true || result.state == "closed",
        result.html_url?.lowercased() == url.absoluteString.lowercased()
      else {
        throw GitHubAccess.Failure(
          "Check that the link matches the issue or pull request returned by GitHub.")
      }
      return (result, http.value(forHTTPHeaderField: "ETag"))
    }
  }


extension TaskForm {
  func editGitHub(_ w: TaskList, row: Todo, done: @escaping () -> Void) {
    var address = row.githubURL ?? ""
    text("Issue or pull request URL", value: address) { address = $0 }
    func save(_ url: String?) {
      guard var current = w.item(row.id), current.githubURL == row.githubURL else { return }
      current.githubURL = url
      current.githubWatch = nil
      current.githubState = nil
      w.save(current)
      if !w.hasDrafts { done() }
    }
    button("Link", primary: true) { [weak self] in
      guard let ref = GitHubReference(address) else { self?.label("Enter a GitHub issue or pull request link."); return }
      save(ref.url.absoluteString)
    }
    if let url = row.githubURL, let ref = GitHubReference(url) {
      button("Refresh status") { [weak self] in
        Task {
          do {
            let status = try await ref.check(token: GitHubAccess.token(ref.repository))
            self?.label(status.status)
          } catch { self?.label(error.localizedDescription) }
        }
      }
      button(row.githubWatch == true ? "Stop watching" : "Watch status") {
        if var current = w.item(row.id) { current.githubWatch = current.githubWatch != true; w.save(current); done() }
      }
      button("Remove link") { save(nil) }
    }
  }
}
#endif

#if TASKS
  import SwiftUI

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
      let request = try request(token: token)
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
      switch (response as? HTTPURLResponse)?.statusCode {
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
      guard !pull || result.merged != nil else { throw URLError(.cannotParseResponse) }
      return result
    }
  }

  struct GitHubLinkEditor: View {
    @ObservedObject var w: TaskList
    let row: Todo
    @PlanningState var address: String
    @PlanningState private var result: GitHubReference.Result?
    @PlanningState private var message: String?
    @PlanningState private var token = ""
    @PlanningState private var connected = false
    @PlanningState private var busy = false
    @Environment(\.dismiss) private var dismiss
    var body: some View {
      Section {
        TextField("GitHub issue or pull request URL", text: $address).textFieldStyle(.roundedBorder)
          .onChange(of: address) {
            result = nil
            message = nil
            token = ""
            connected = false
          }
        if let ref = GitHubReference(address) {
          Link(ref.label, destination: ref.url)
          if row.githubURL != ref.url.absoluteString {
            Button("Save link") { save(ref.url.absoluteString) }.buttonStyle(.borderedProminent)
          } else {
            Button(busy ? "Checking…" : "Refresh status") { refresh(ref) }
              .disabled(busy)
              .task(id: ref.url) {
                do {
                  connected = try GitHubAccess.token(ref.repository) != nil
                  if connected { refresh(ref) }
                } catch { message = error.localizedDescription }
              }
            DisclosureGroup(
              connected ? "Connected to " + ref.repository : "Private repository access"
            ) {
              if connected {
                Button("Disconnect repository", role: .destructive) {
                  do {
                    try GitHubAccess.set(nil, for: ref.repository)
                    connected = false
                    result = nil
                    message = nil
                  } catch { message = error.localizedDescription }
                }.disabled(busy)
              } else {
                Text(
                  "Use a fine-grained token with read access to Issues or Pull requests for this repository. It stays in this device’s Keychain."
                )
                .font(.caption).foregroundStyle(.secondary)
                SecureField("GitHub token", text: $token).autocorrectionDisabled()
                Button("Verify and connect") { refresh(ref, connecting: true) }
                  .disabled(busy || token.isEmpty)
              }
            }
            if let result {
              Text(result.title).font(.headline)
              Text(result.merged == true ? "Merged" : result.state.capitalized)
              if result.resolved && row.completed == nil && row.canceled == nil {
                Button("Complete linked task") { if w.change([row], "toggle") { dismiss() } }
                  .buttonStyle(.borderedProminent)
              }
            }
          }
        } else if !address.isEmpty {
          Text("Use a github.com issue or pull request link.").foregroundStyle(.secondary)
        }
        if let message { Text(message).foregroundStyle(.red) }
        if row.githubURL != nil { Button("Remove link", role: .destructive) { save(nil) } }
      } footer: {
        Text("Connected repositories refresh when you open this link. The task body stays private.")
      }
    }
    func refresh(_ ref: GitHubReference, connecting: Bool = false) {
      guard !busy else { return }
      busy = true
      message = nil
      result = nil
      let input = token.trimmingCharacters(in: .whitespacesAndNewlines)
      token = ""
      Task {
        defer { busy = false }
        do {
          let credential = try connecting ? input : GitHubAccess.token(ref.repository)
          let update = try await ref.check(token: credential)
          guard ref == GitHubReference(address), w.item(row.id)?.githubURL == ref.url.absoluteString
          else { return }
          if connecting { try GitHubAccess.set(input, for: ref.repository) }
          connected = credential != nil
          result = update
        } catch { if ref == GitHubReference(address) { message = error.localizedDescription } }
      }
    }
    func save(_ value: String?) {
      guard w.item(row.id)?.revision == row.revision else {
        w.error = "Task changed. Reopen it to edit the link."
        return
      }
      w.binding(row, \.githubURL).wrappedValue = value
      if !w.hasDrafts { dismiss() }
    }
  }
#endif

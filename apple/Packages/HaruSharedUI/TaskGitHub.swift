#if TASKS
  import SwiftUI

  // Only the normalized public repository and issue number leave the device,
  // and only after the user requests an update.
  struct GitHubReference: Equatable {
    let url: URL
    let endpoint: URL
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
    func check() async throws -> Result {
      var request = URLRequest(
        url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
      request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
      request.setValue("Haru-Tasks", forHTTPHeaderField: "User-Agent")
      let config = URLSessionConfiguration.ephemeral
      config.httpShouldSetCookies = false
      config.urlCredentialStorage = nil
      let session = URLSession(configuration: config)
      defer { session.finishTasksAndInvalidate() }
      let (data, response) = try await session.data(for: request)
      guard (response as? HTTPURLResponse)?.statusCode == 200 else {
        throw URLError(.badServerResponse)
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
    @PlanningState private var failed = false
    @PlanningState private var busy = false
    @Environment(\.dismiss) private var dismiss
    var body: some View {
      Section {
        TextField("GitHub issue or pull request URL", text: $address).textFieldStyle(.roundedBorder)
          .onChange(of: address) {
            result = nil
            failed = false
          }
        if let ref = GitHubReference(address) {
          Link(ref.label, destination: ref.url)
          if row.githubURL != ref.url.absoluteString {
            Button("Save link") { save(ref.url.absoluteString) }.buttonStyle(.borderedProminent)
          } else {
            Button(busy ? "Checking…" : "Check public status") {
              busy = true
              Task {
                defer { busy = false }
                do {
                  let update = try await ref.check()
                  if ref == GitHubReference(address) {
                    result = update
                    failed = false
                  }
                } catch { failed = true }
              }
            }.disabled(busy).buttonStyle(.bordered)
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
        if failed {
          Text("Couldn’t check GitHub. Check your connection and public repository access.")
            .foregroundStyle(.secondary)
        }
        if row.githubURL != nil { Button("Remove link", role: .destructive) { save(nil) } }
      } footer: {
        Text("Checking sends the repository and number to GitHub. The task stays private.")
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

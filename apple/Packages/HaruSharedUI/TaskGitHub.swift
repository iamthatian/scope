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

  struct GitHubLinkEditor: View {
    @ObservedObject var w: TaskList
    let row: Todo
    @PlanningState var address: String
    @EnvironmentObject private var watcher: GitHubWatcher
    @AppStorage("haru.tasks.github.poll") private var polling = false
    var current: Todo { w.item(row.id) ?? row }
    @PlanningState private var result: GitHubReference.Result?
    @PlanningState private var message: String?
    @PlanningState private var token = ""
    @PlanningState private var connected = false
    @PlanningState private var busy = false
    @Environment(\.dismiss) private var dismiss
    var body: some View {
      VStack(alignment: .leading, spacing: 12) {
        VStack(alignment: .leading, spacing: 6) {
          Text("Issue or pull request URL")
            .font(HaruTypography.sectionCaption)
            .foregroundStyle(HaruColors.textSecondary)
          HaruTextField(
            title: "GitHub issue or pull request URL",
            text: $address,
            placeholder: "https://github.com/owner/repo/issues/123",
            variant: .form,
            scale: .regular,
            leadingIcon: "link",
            showClearButton: true
          )
          .onChange(of: address) {
            result = nil
            message = nil
            token = ""
            connected = false
          }
        }

        if let ref = GitHubReference(address) {
          HStack(spacing: 10) {
            Link(destination: ref.url) {
              Label(ref.label, systemImage: "arrow.up.right.square")
                .font(HaruTypography.controlMedium)
            }
            Spacer(minLength: 0)
            if current.githubURL != ref.url.absoluteString {
              HaruButton("Save link") { save(ref.url.absoluteString) }
                .buttonStyle(.haru(.primary, scale: .compact))
            } else {
              HaruButton(busy ? "Checking…" : "Refresh status") { refresh(ref) }
                .buttonStyle(.haru(.secondary, scale: .compact, isPending: busy))
                .disabled(busy)
                .task(id: ref.url) {
                  do {
                    connected = try GitHubAccess.token(ref.repository) != nil
                    if connected { refresh(ref) }
                  } catch { message = error.localizedDescription }
                }
            }
          }

          if current.githubURL == ref.url.absoluteString {
            Divider().overlay(HaruColors.borderSubtle)

            DisclosureGroup(
              connected ? "Connected to " + ref.repository : "Private repository access"
            ) {
              VStack(alignment: .leading, spacing: 8) {
                if connected {
                  HaruButton("Disconnect repository", role: .destructive) {
                    do {
                      try GitHubAccess.set(nil, for: ref.repository)
                      watcher.invalidate()
                      connected = false
                      result = nil
                      message = nil
                    } catch { message = error.localizedDescription }
                  }
                  .buttonStyle(.haru(.destructive, scale: .compact))
                  .disabled(busy)
                } else {
                  Text(
                    "Use a fine-grained token with read access to Issues or Pull requests for this repository. It stays in this device’s Keychain."
                  )
                  .font(HaruTypography.supporting)
                  .foregroundStyle(HaruColors.textSecondary)
                  .fixedSize(horizontal: false, vertical: true)
                  HaruSecureField(
                    title: "GitHub token",
                    text: $token,
                    placeholder: "ghp_…",
                    variant: .form,
                    allowReveal: true
                  )
                  .autocorrectionDisabled()
                  HaruButton("Verify and connect") { refresh(ref, connecting: true) }
                    .buttonStyle(.haru(.primary, scale: .compact, isPending: busy))
                    .disabled(busy || token.isEmpty)
                }
              }
              .padding(.top, 6)
            }

            if current.recurrence == nil {
              HaruSwitch(
                title: "Watch status changes",
                isOn: Binding(
                  get: { current.githubWatch == true },
                  set: { on in
                    var updated = current
                    updated.githubWatch = on
                    w.save(updated)
                    if on && polling { refresh(ref) }
                  }),
                scale: .compact
              )
              .disabled(busy)

              if current.githubWatch == true {
                HaruSwitch(title: "Refresh watched links on this device", isOn: $polling, scale: .compact)
                if let state = current.githubState {
                  HaruPropertyRow(label: "Recorded status", labelWidth: 110) {
                    Text(state.capitalized)
                      .font(HaruTypography.compactControlMedium)
                      .foregroundStyle(HaruColors.textPrimary)
                  }
                }
                if let date = watcher.checked[row.id] {
                  Text("Checked " + date.formatted(date: .abbreviated, time: .shortened))
                    .font(HaruTypography.supporting)
                    .foregroundStyle(HaruColors.textTertiary)
                }
                if let error = watcher.errors[row.id] {
                  HaruFieldMessage(validation: .warning(error))
                }
                Text(
                  "Refreshes about every 15 minutes while Tasks is active. Set merge and issue actions in Project overview → Workflow."
                )
                .font(HaruTypography.supporting)
                .foregroundStyle(HaruColors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
              }
            }

            if let result {
              VStack(alignment: .leading, spacing: 6) {
                Text(result.title)
                  .font(HaruTypography.controlMedium)
                  .foregroundStyle(HaruColors.textPrimary)
                  .fixedSize(horizontal: false, vertical: true)
                Text(result.merged == true ? "Merged" : result.state.capitalized)
                  .font(HaruTypography.supporting)
                  .foregroundStyle(HaruColors.textSecondary)
                if result.resolved && current.completed == nil && current.canceled == nil {
                  HaruButton("Complete linked task") { if w.change([current], "toggle") { dismiss() } }
                    .buttonStyle(.haru(.primary, scale: .compact))
                }
              }
              .padding(10)
              .frame(maxWidth: .infinity, alignment: .leading)
              .background(HaruColors.surfaceInput, in: RoundedRectangle(cornerRadius: HaruMetrics.cornerRadius, style: .continuous))
            }
          }
        } else if !address.isEmpty {
          HaruFieldMessage(validation: .warning("Use a github.com issue or pull request link."))
        }

        if let message {
          HaruFieldMessage(validation: .error(message))
        }

        if row.githubURL != nil {
          HaruButton("Remove link", role: .destructive) { save(nil) }
            .buttonStyle(.haru(.destructive, scale: .compact))
        }

        Text("Connected repositories refresh when you open this link. The task body stays private.")
          .font(HaruTypography.supporting)
          .foregroundStyle(HaruColors.textTertiary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    func refresh(_ ref: GitHubReference, connecting: Bool = false) {
      guard !busy else { return }
      let snapshot = current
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
          if connecting {
            try GitHubAccess.set(input, for: ref.repository)
            watcher.invalidate()
          }
          if snapshot.githubWatch == true { watcher.accept(update.status, for: snapshot, in: w) }
          connected = credential != nil
          result = update
        } catch { if ref == GitHubReference(address) { message = error.localizedDescription } }
      }
    }
    func save(_ value: String?) {
      guard var updated = w.item(row.id), updated.githubURL == row.githubURL else {
        w.error = "Task changed. Reopen it to edit the link."
        return
      }
      updated.githubURL = value
      updated.githubState = nil
      updated.githubWatch = nil
      w.save(updated)
      if !w.hasDrafts { dismiss() }
    }
  }
#endif

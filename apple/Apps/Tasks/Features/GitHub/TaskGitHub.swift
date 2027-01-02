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
          throw GitHubAccess.Failure(
            String(localized: "Check the token for spaces or line breaks."))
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
      case 401:
        throw GitHubAccess.Failure(
          String(localized: "Token invalid or expired. Reconnect GitHub."))
      case 403, 429:
        throw GitHubAccess.Failure(
          String(localized: "Check repository permissions or retry after the GitHub rate limit resets."))
      case 404:
        throw GitHubAccess.Failure(
          String(localized: "Item unavailable. Check the link and token access to this repository."))
      case 301, 302, 307, 308:
        throw GitHubAccess.Failure(
          String(localized: "Repository moved. Paste its new GitHub link."))
      default:
        throw GitHubAccess.Failure(String(localized: "Couldn’t reach GitHub. Try again later."))
      }
      let result = try JSONDecoder().decode(Result.self, from: data)
      guard pull == (result.merged != nil), ["open", "closed"].contains(result.state),
        result.merged != true || result.state == "closed",
        result.html_url?.lowercased() == url.absoluteString.lowercased()
      else {
        throw GitHubAccess.Failure(
          String(localized: "Check that the link matches the issue or pull request returned by GitHub."))
      }
      return (result, http.value(forHTTPHeaderField: "ETag"))
    }
  }


  struct GitHubLinkEditor: Sendable {
    static func make(w: TaskList, row: Todo, done: @escaping () -> Void) -> TaskForm {
      GitHubLinkEditorForm(w: w, row: row, done: done)
    }
  }

#if os(macOS)
  private typealias GitHubFormView = NSView
#else
  private typealias GitHubFormView = UIView
#endif

  private enum GitHubLabelStyle {
    case title
    case status
    case value
  }

  private func makeGitHubLabel(_ text: String, style: GitHubLabelStyle) -> GitHubFormView {
    #if os(macOS)
      let label = NSTextField(wrappingLabelWithString: text)
      label.isSelectable = false
      switch style {
      case .title:
        label.font = HaruTypography.controlMedium
        label.textColor = HaruColors.textPrimary
      case .status:
        label.font = HaruTypography.supporting
        label.textColor = HaruColors.textSecondary
      case .value:
        label.font = HaruTypography.compactControlMedium
        label.textColor = HaruColors.textPrimary
      }
      label.translatesAutoresizingMaskIntoConstraints = false
      return label
    #else
      let label = UILabel()
      label.numberOfLines = 0
      label.adjustsFontForContentSizeCategory = true
      label.text = text
      switch style {
      case .title:
        label.font = HaruTypography.controlMedium
        label.textColor = HaruColors.textPrimary
      case .status:
        label.font = HaruTypography.supporting
        label.textColor = HaruColors.textSecondary
      case .value:
        label.font = HaruTypography.compactControlMedium
        label.textColor = HaruColors.textPrimary
      }
      label.translatesAutoresizingMaskIntoConstraints = false
      return label
    #endif
  }

  private final class GitHubResultCard: GitHubFormView {
    let form = TaskForm()

    init() {
      super.init(frame: .zero)
      translatesAutoresizingMaskIntoConstraints = false
      form.spacing = 6
      form.translatesAutoresizingMaskIntoConstraints = false
      addSubview(form)
      NSLayoutConstraint.activate([
        form.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
        form.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
        form.topAnchor.constraint(equalTo: topAnchor, constant: 10),
        form.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
      ])
      #if os(macOS)
        wantsLayer = true
        layer?.cornerRadius = HaruMetrics.cornerRadius
        layer?.masksToBounds = true
        applyBackground()
      #else
        layer.cornerRadius = HaruMetrics.cornerRadius
        layer.cornerCurve = .continuous
        layer.masksToBounds = true
        applyBackground()
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) {
          (view: GitHubResultCard, _) in view.applyBackground()
        }
      #endif
    }

    #if os(macOS)
      required init?(coder: NSCoder) { nil }
      override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyBackground()
      }
      private func applyBackground() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
          layer?.backgroundColor = HaruColors.surfaceInput.cgColor
        }
      }
      #else
        required init?(coder: NSCoder) { fatalError("Programmatic GitHub result card") }
        private func applyBackground() {
          layer.backgroundColor = HaruColors.surfaceInput.resolvedColor(with: traitCollection).cgColor
        }
    #endif
  }

  final class GitHubLinkEditorForm: TaskForm {
    private let w: TaskList
    private let row: Todo
    private let done: () -> Void
    private let urlField: HaruTextField
    private let dynamicForm = TaskForm()
    private var address: String
    private var result: GitHubReference.Result?
    private var message: String?
    private var token = ""
    private var connected = false
    private var busy = false
    private var expanded = false
    private var probedURL: String?
    private var refreshGeneration = 0
    private var refreshTask: Task<Void, Never>?
    private var observations = Set<AnyCancellable>()
    private var renderedSignature = ""
    private weak var connectButton: HaruButton?

    init(w: TaskList, row: Todo, done: @escaping () -> Void) {
      self.w = w
      self.row = row
      self.done = done
      address = row.githubURL ?? ""
      urlField = HaruTextField(
        title: String(localized: "GitHub issue or pull request URL"),
        text: row.githubURL ?? "",
        placeholder: "https://github.com/owner/repo/issues/123",
        variant: .form,
        scale: .regular,
        leadingIcon: "link",
        showClearButton: true
      )
      super.init()
      label(String(localized: "Issue or pull request URL"))
      append(urlField, height: HaruMetrics.controlHeight)
      append(dynamicForm)
      urlField.onChange = { [weak self] value in self?.addressChanged(value) }
      w.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
        self?.refreshIfNeeded()
      }.store(in: &observations)
      w.githubWatcher.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
        self?.refreshIfNeeded()
      }.store(in: &observations)
      render()
    }

    #if os(macOS)
      required init?(coder: NSCoder) { nil }
      override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { cancelRefresh() }
        super.viewWillMove(toWindow: newWindow)
      }
    #else
      required init(coder: NSCoder) { fatalError("Programmatic GitHub link editor") }
      override func willMove(toWindow newWindow: UIWindow?) {
        if newWindow == nil { cancelRefresh() }
        super.willMove(toWindow: newWindow)
      }
    #endif

    deinit { refreshTask?.cancel() }

    private var current: Todo { w.item(row.id) ?? row }
    private var polling: Bool { UserDefaults.standard.bool(forKey: "haru.tasks.github.poll") }

    private func stateSignature(ref: GitHubReference?, current: Todo) -> String {
      let watcher = w.githubWatcher
      return [
        address,
        ref?.url.absoluteString ?? "",
        current.githubURL ?? "",
        current.githubWatch == true ? "1" : "0",
        current.githubState ?? "",
        current.recurrence == nil ? "1" : "0",
        current.completed != nil ? "1" : "0",
        current.canceled != nil ? "1" : "0",
        connected ? "1" : "0",
        busy ? "1" : "0",
        expanded ? "1" : "0",
        polling ? "1" : "0",
        watcher.checked[row.id]?.timeIntervalSinceReferenceDate.description ?? "",
        watcher.errors[row.id] ?? "",
        result?.title ?? "",
        result?.state ?? "",
        result?.merged == true ? "1" : "0",
        result?.state_reason ?? "",
        message ?? "",
      ].joined(separator: "\u{1F}")
    }

    private func refreshIfNeeded() {
      let ref = GitHubReference(address)
      guard stateSignature(ref: ref, current: current) != renderedSignature else { return }
      render()
    }

    private func render() {
      let current = self.current
      let ref = GitHubReference(address)
      renderedSignature = stateSignature(ref: ref, current: current)
      dynamicForm.clear()
      connectButton = nil
      if let ref {
        renderLink(ref, current: current)
      } else if !address.isEmpty {
        dynamicForm.append(
          HaruFieldMessage(
            validation: .warning(
              String(localized: "Use a github.com issue or pull request link."))))
      }
      if let message {
        dynamicForm.append(HaruFieldMessage(validation: .error(message)))
      }
      if current.githubURL != nil {
        let remove = makeTaskButton(
          String(localized: "Remove link"), variant: .destructive
        ) { [weak self] in
          self?.save(nil)
        }
        dynamicForm.append(remove)
      }
      dynamicForm.label(
        String(localized: "Connected repositories refresh when you open this link. The task body stays private."))
      probeIfNeeded(ref: ref, current: current)
    }

    private func renderLink(_ ref: GitHubReference, current: Todo) {
      let link = makeTaskButton(
        ref.label, icon: "arrow.up.right.square", variant: .ghost
      ) { [weak self] in
        self?.open(ref.url)
      }
      if current.githubURL != ref.url.absoluteString {
        let save = makeTaskButton(String(localized: "Save link"), variant: .primary) { [weak self] in
          self?.save(ref.url.absoluteString)
        }
        dynamicForm.appendTaskRow([link, save])
      } else {
        let refresh = makeTaskButton(
          busy ? String(localized: "Checking…") : String(localized: "Refresh status"),
          variant: .secondary, pending: busy, enabled: !busy
        ) { [weak self] in
          self?.refresh(ref)
        }
        dynamicForm.appendTaskRow([link, refresh])
        renderLinked(ref, current: current)
      }
    }

    private func renderLinked(_ ref: GitHubReference, current: Todo) {
      let heading =
        connected
        ? String(localized: "Connected to \(ref.repository)")
        : String(localized: "Private repository access")
      let disclosure = makeTaskButton(
        heading, icon: expanded ? "chevron.down" : "chevron.right", variant: .ghost
      ) { [weak self] in
        guard let self else { return }
        self.expanded.toggle()
        self.render()
      }
      dynamicForm.append(disclosure)
      if expanded {
        if connected {
          let disconnect = makeTaskButton(
            String(localized: "Disconnect repository"), variant: .destructive, enabled: !busy
          ) { [weak self] in
            self?.disconnect(ref)
          }
          dynamicForm.append(disconnect)
        } else {
          dynamicForm.label(
            String(localized: "Use a fine-grained token with read access to Issues or Pull requests for this repository. It stays in this device’s Keychain."))
          let secure = HaruSecureField(
            title: String(localized: "GitHub token"),
            text: token,
            placeholder: "ghp_…",
            variant: .form,
            scale: .regular,
            allowReveal: true,
            validation: .valid,
            onChange: { [weak self] value in self?.tokenChanged(value) }
          )
          dynamicForm.append(secure, height: HaruMetrics.controlHeight)
          let connect = makeTaskButton(
            String(localized: "Verify and connect"), variant: .primary,
            pending: busy, enabled: !busy && !token.isEmpty
          ) { [weak self] in
            self?.refresh(ref, connecting: true)
          }
          connectButton = connect
          dynamicForm.append(connect)
        }
      }
      if current.recurrence == nil {
        let watch = HaruSwitch(
          title: String(localized: "Watch status changes"),
          isOn: current.githubWatch == true,
          scale: .compact,
          onChange: { [weak self] on in self?.setWatch(on, ref: ref) }
        )
        dynamicForm.append(watch, height: HaruMetrics.compactControlHeight)
        if current.githubWatch == true {
          let poll = HaruSwitch(
            title: String(localized: "Refresh watched links on this device"),
            isOn: polling,
            scale: .compact,
            onChange: { [weak self] on in self?.setPolling(on) }
          )
          dynamicForm.append(poll, height: HaruMetrics.compactControlHeight)
          if let state = current.githubState {
            let value = makeGitHubLabel(githubStateLabel(state), style: .value)
            dynamicForm.append(
              HaruPropertyRow(
                label: String(localized: "Recorded status"), labelWidth: 110, content: value))
          }
          if let date = w.githubWatcher.checked[row.id] {
            let formatted = date.formatted(date: .abbreviated, time: .shortened)
            dynamicForm.label(String(localized: "Checked \(formatted)"))
          }
          if let error = w.githubWatcher.errors[row.id] {
            dynamicForm.append(HaruFieldMessage(validation: .warning(error)))
          }
          dynamicForm.label(
            String(localized: "Refreshes about every 15 minutes while Tasks is active. Set merge and issue actions in Project overview → Workflow."))
        }
      }
      if let result {
        let card = GitHubResultCard()
        card.form.append(makeGitHubLabel(result.title, style: .title))
        card.form.append(makeGitHubLabel(githubResultLabel(result), style: .status))
        if result.resolved && current.completed == nil && current.canceled == nil {
          let complete = makeTaskButton(
            String(localized: "Complete linked task"), variant: .primary
          ) { [weak self] in
            guard let self, let latest = self.w.item(self.row.id) else { return }
            if self.w.change([latest], "toggle") { self.done() }
          }
          card.form.append(complete)
        }
        dynamicForm.append(card)
      }
    }

    private func githubResultLabel(_ result: GitHubReference.Result) -> String {
      if result.merged == true { return String(localized: "Merged") }
      switch result.state {
      case "open": return String(localized: "Open")
      case "closed": return String(localized: "Closed")
      default: return result.state.capitalized
      }
    }

    private func githubStateLabel(_ state: String) -> String {
      switch state {
      case "open": return String(localized: "Open")
      case "closed": return String(localized: "Closed")
      case "merged": return String(localized: "Merged")
      case "completed": return String(localized: "Completed")
      default: return state.capitalized
      }
    }

    private func addressChanged(_ value: String) {
      guard value != address else { return }
      address = value
      cancelRefresh()
      result = nil
      message = nil
      connected = false
      token = ""
      probedURL = nil
      render()
    }

    private func tokenChanged(_ value: String) {
      token = value
      connectButton?.isEnabled = !busy && !token.isEmpty
    }

    private func probeIfNeeded(ref: GitHubReference?, current: Todo) {
      guard let ref, current.githubURL == ref.url.absoluteString,
        probedURL != ref.url.absoluteString, !busy
      else { return }
      probedURL = ref.url.absoluteString
      do {
        connected = try GitHubAccess.token(ref.repository) != nil
      } catch {
        message = error.localizedDescription
        render()
        return
      }
      if connected { refresh(ref) }
    }

    private func refresh(_ ref: GitHubReference, connecting: Bool = false) {
      guard !busy else { return }
      let snapshot = current
      busy = true
      message = nil
      result = nil
      let input = token.trimmingCharacters(in: .whitespacesAndNewlines)
      token = ""
      refreshGeneration &+= 1
      let generation = refreshGeneration
      render()
      refreshTask = Task { @MainActor [weak self] in
        guard let self else { return }
        do {
          let credential = try connecting ? input : GitHubAccess.token(ref.repository)
          let update = try await ref.check(token: credential)
          guard !Task.isCancelled, generation == self.refreshGeneration,
            ref == GitHubReference(self.address),
            self.w.item(self.row.id)?.githubURL == ref.url.absoluteString
          else {
            self.finishRefresh(generation)
            return
          }
          if connecting {
            try GitHubAccess.set(input, for: ref.repository)
            self.w.githubWatcher.invalidate()
          }
          if snapshot.githubWatch == true {
            self.w.githubWatcher.accept(update.status, for: snapshot, in: self.w)
          }
          self.connected = credential != nil
          self.result = update
        } catch {
          guard !Task.isCancelled, generation == self.refreshGeneration,
            ref == GitHubReference(self.address)
          else {
            self.finishRefresh(generation)
            return
          }
          self.message = error.localizedDescription
        }
        self.finishRefresh(generation)
      }
    }

    private func finishRefresh(_ generation: Int) {
      guard generation == refreshGeneration else { return }
      busy = false
      refreshTask = nil
      render()
    }

    private func cancelRefresh() {
      refreshTask?.cancel()
      refreshTask = nil
      refreshGeneration &+= 1
      busy = false
    }

    private func setWatch(_ on: Bool, ref: GitHubReference) {
      guard !busy, var updated = w.item(row.id) else {
        render()
        return
      }
      updated.githubWatch = on
      w.save(updated)
      if on && polling {
        refresh(ref)
      } else {
        render()
      }
    }

    private func setPolling(_ on: Bool) {
      guard !busy else {
        render()
        return
      }
      UserDefaults.standard.set(on, forKey: "haru.tasks.github.poll")
      if on, current.githubWatch == true {
        Task { @MainActor [weak w] in
          guard let w else { return }
          await w.githubWatcher.refresh(w)
        }
      }
    }

    private func disconnect(_ ref: GitHubReference) {
      guard !busy else { return }
      do {
        try GitHubAccess.set(nil, for: ref.repository)
        w.githubWatcher.invalidate()
        connected = false
        result = nil
        message = nil
        token = ""
        render()
      } catch {
        message = error.localizedDescription
        render()
      }
    }

    private func save(_ value: String?) {
      guard var updated = w.item(row.id), updated.githubURL == row.githubURL else {
        w.error = String(localized: "Task changed. Reopen it to edit the link.")
        return
      }
      updated.githubURL = value
      updated.githubState = nil
      updated.githubWatch = nil
      w.save(updated)
      cancelRefresh()
      probedURL = nil
      connected = false
      result = nil
      message = nil
      token = ""
      if !w.hasDrafts { done() } else { render() }
    }

    private func open(_ url: URL) {
      #if os(macOS)
        NSWorkspace.shared.open(url)
      #else
        UIApplication.shared.open(url)
      #endif
    }
  }

extension TaskForm {
  func editGitHub(_ w: TaskList, row: Todo, done: @escaping () -> Void) {
    append(GitHubLinkEditor.make(w: w, row: row, done: done))
  }
}

  private func makeTaskButton(
    _ title: String, icon: String? = nil, variant: HaruButtonVariant = .secondary,
    pending: Bool = false, enabled: Bool = true, run: @escaping () -> Void
  ) -> HaruButton {
    let button = HaruButton(title, systemImage: icon, variant: variant, scale: .compact) { run() }
    button.isEnabled = enabled
    button.isPending = pending
    return button
  }

extension TaskForm {
  fileprivate func appendTaskRow(_ views: [GitHubFormView], spacing: CGFloat = 8) {
    #if os(macOS)
      let spacer = NSView()
      let row = NSStackView(views: views + [spacer])
      row.orientation = .horizontal
      row.alignment = .centerY
      row.spacing = spacing
    #else
      let spacer = UIView()
      let row = UIStackView(arrangedSubviews: views + [spacer])
      row.axis = .horizontal
      row.alignment = .center
      row.spacing = spacing
    #endif
    spacer.setContentHuggingPriority(.init(1), for: .horizontal)
    spacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)
    row.translatesAutoresizingMaskIntoConstraints = false
    append(row)
  }
}
#endif

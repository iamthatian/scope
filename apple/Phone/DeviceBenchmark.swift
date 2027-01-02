#if DEBUG
  import Combine
  import UIKit
  import UserNotifications

  // Launched only with a disposable store by the Benchmark schemes.
  final class DeviceBenchmark: UIViewController {
    private let output = UITextView()
    private var report = "Preparing synthetic library…" { didSet { output.text = report } }
    private func receipt(_ result: String) {
      guard Storage.benchmarkRoot != nil,
        let run = UUID(uuidString: ProcessInfo.processInfo.environment["HARU_DEVICE_RUN"] ?? "")
      else { return }
      let url = URL.cachesDirectory.appending(path: "haru-ux-" + run.uuidString + ".txt")
      try? Data(result.utf8).write(to: url, options: .atomic)
    }

    override func viewDidLoad() {
      super.viewDidLoad()
      output.isEditable = false
      output.isSelectable = true
      output.font = .monospacedDigitSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .body).pointSize, weight: .regular)
      output.textContainerInset = .init(top: 16, left: 16, bottom: 16, right: 16)
      output.text = report
      output.frame = view.bounds
      output.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      view.addSubview(output)
      Task { [self] in
        guard Storage.benchmarkRoot != nil else { return }
        do {
          #if HARU_ACCEPTANCE && targetEnvironment(simulator) && !TASKS
            if ProcessInfo.processInfo.environment["HARU_MEDIA_ONLY"] == "1",
              ProcessInfo.processInfo.environment["HARU_DISPOSABLE"] == "1"
            {
              report = try Acceptance.checkMedia(AppModel())
              Acceptance.finish(report)
              return
            }
          #endif
          #if TASKS && HARU_ACCEPTANCE && targetEnvironment(simulator)
            if ProcessInfo.processInfo.environment["HARU_TIMELINE_SNAPSHOTS"] == "1",
              ProcessInfo.processInfo.environment["HARU_DISPOSABLE"] == "1" {
              try await Acceptance.scheduleSnapshots()
              Acceptance.finish("PASS Timeline snapshots")
              return
            }
          #endif
          try UXWorkload.seed()
          let start = CACurrentMediaTime()
          let w = AppModel()
          precondition(w.ready && w.visible.count == UXWorkload.count)
          let ready = 1000 * (CACurrentMediaTime() - start)
          report = w.kind.rawValue + String(format: " • first local list %.2f ms", ready)
          try UXWorkload.run(w) { line in report += "\n\n" + line }
          report += "\n\nVerified 40 imports"
          #if TASKS
            w.browse()
            w.selected = w.visible.first?.id
            w.focusBody = w.selected
          #else
            w.create()
          #endif
          #if HARU_ACCEPTANCE && targetEnvironment(simulator)
            report += "\n" + (try await Acceptance.check())
          #endif
          let editor = DeviceEditorCheck(w: w) { [weak self] status in
            guard let self else { return }
            report += "\n\n" + status
            #if HARU_ACCEPTANCE && targetEnvironment(simulator)
              Acceptance.finish(report)
            #endif
            receipt(report)
            print(report)
            dismiss(animated: false)
          }
          editor.modalPresentationStyle = .fullScreen
          present(editor, animated: false)
        } catch {
          report = error.localizedDescription
          #if HARU_ACCEPTANCE && targetEnvironment(simulator)
            Acceptance.finish("FAIL " + report)
          #endif
          receipt("FAIL " + report)
          print(report)
        }
      }
    }
  }

  private final class DeviceEditorCheck: UINavigationController {
    let w: AppModel
    let finish: (String) -> Void
    private var subscription: AnyCancellable?
    private var verifyTask: Task<Void, Never>?
    init(w: AppModel, finish: @escaping (String) -> Void) {
      self.w = w
      self.finish = finish
      super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { nil }
    override func viewDidLoad() {
      super.viewDidLoad()
      #if HARU_ACCEPTANCE
        traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
      #else
        traitOverrides.preferredContentSizeCategory = .accessibilityLarge
      #endif
      traitOverrides.layoutDirection = .rightToLeft
      view.semanticContentAttribute = .forceRightToLeft
      showSelection()
      subscription = w.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.showSelection() }
      verifyTask = Task { [weak self] in await self?.verify() }
    }
    override func viewDidDisappear(_ animated: Bool) {
      super.viewDidDisappear(animated)
      if isBeingDismissed || presentingViewController == nil {
        verifyTask?.cancel()
        verifyTask = nil
        subscription = nil
      }
    }
    private func showSelection() {
      guard let id = w.selected, (topViewController as? PhoneDetail)?.id != id else { return }
      let page = PhoneDetail(w: w, id: id) { [w] in w.selected = $0 }
      setViewControllers([page], animated: false)
    }

    private func editor(in view: UIView) -> UITextView? {
      if let text = view as? UITextView, text.accessibilityLabel == "Body" { return text }
      for subview in view.subviews {
        if let text = editor(in: subview) { return text }
      }
      return nil
    }

    private func activeEditor() async -> UITextView? {
      for _ in 0..<100 {
        if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
          let window = scene.windows.first(where: \.isKeyWindow),
          let view = editor(in: window), view.isFirstResponder, view.bounds.width > 0
        {
          return view
        }
        if Task.isCancelled { return nil }
        try? await Task.sleep(for: .milliseconds(30))
      }
      return nil
    }

    private func verify() async {
      guard !Task.isCancelled, Storage.benchmarkRoot != nil, let id = w.selected else { return }
      guard let text = await activeEditor() else {
        guard !Task.isCancelled else { return }
        return finish("FAIL editor focus")
      }
      guard !Task.isCancelled, let initial = w.item(id) else { return }
      guard text.isEditable, text.accessibilityLabel == "Body", text.isSelectable,
        text.bounds.height > 0, text.effectiveUserInterfaceLayoutDirection == .rightToLeft
      else { return finish("FAIL accessible RTL body editor") }
      text.selectedRange = NSRange(location: 0, length: 0)
      for syllable in ["ㅎ", "하", "할", "하루"] {
        text.setMarkedText(
          syllable, selectedRange: NSRange(location: syllable.utf16.count, length: 0))
        guard let range = text.markedTextRange, text.text(in: range) == syllable,
          w.item(id)?.revision == initial.revision
        else { return finish("FAIL marked text isolation") }
      }
      text.insertText("하루 👩🏽‍💻 שלום")
      guard let saved = w.item(id), saved.body.hasPrefix("하루 👩🏽‍💻 שלום"),
        AppModel().item(id)?.body == saved.body
      else { return finish("FAIL composition commit") }
      let selection = (text.text as NSString).range(of: "👩🏽‍💻")
      text.selectedRange = selection
      guard let other = w.visible.first(where: { $0.id != id }) else { return finish("FAIL peer") }
      w.selected = other.id
      for _ in 0..<100 {
        if text.window == nil && w.readPosition[other.id]?() != nil { break }
        if Task.isCancelled { return }
        try? await Task.sleep(for: .milliseconds(25))
      }
      guard !Task.isCancelled else { return }
      guard text.window == nil else { return finish("FAIL editor replacement") }
      w.travel(back: true, in: w.visible)
      guard !Task.isCancelled, w.selected == id, let restored = await activeEditor(),
        restored.selectedRange == selection
      else {
        guard !Task.isCancelled else { return }
        return finish("FAIL returning to selection")
      }
      restored.resignFirstResponder()
      guard w.linkDropped([other.referenceText], to: saved) else { return finish("FAIL drop") }
      w.trash(w.item(id)!)
      guard w.item(id)?.trashed == true else { return finish("FAIL trash") }
      w.reverseChange()
      w.reverseChange()
      guard let result = AppModel().item(id), !result.trashed, result.links == saved.links,
        result.body == saved.body, w.error == nil
      else { return finish("FAIL undo") }
      var proof = "PASS mounted editor, marked text, selection, link and undo"
      proof += "\nVoiceOver running: \(UIAccessibility.isVoiceOverRunning)"
      #if TASKS && !targetEnvironment(simulator)
        if let id = UUID(uuidString: ProcessInfo.processInfo.environment["HARU_DEVICE_RUN"] ?? "") {
          proof += "\n" + (await reminder(id))
        }
      #endif
      finish(proof)
    }

    #if TASKS && !targetEnvironment(simulator)
    private func reminder(_ run: UUID) async -> String {
      let center = UNUserNotificationCenter.current()
      let settings = await center.notificationSettings()
      guard [.authorized, .provisional].contains(settings.authorizationStatus) else {
        return "SKIP reminder delivery (permission unavailable)"
      }
      let key = "haru-check-" + run.uuidString
      defer {
        center.removePendingNotificationRequests(withIdentifiers: [key])
        center.removeDeliveredNotifications(withIdentifiers: [key])
      }
      let content = UNMutableNotificationContent()
      content.title = "Haru Tasks reminder check"
      do {
        try await center.add(UNNotificationRequest(identifier: key, content: content,
          trigger: UNTimeIntervalNotificationTrigger(timeInterval: 3, repeats: false)))
        guard await center.pendingNotificationRequests().contains(where: { $0.identifier == key })
        else { return "FAIL scheduling reminder" }
        for _ in 0..<10 {
          try await Task.sleep(for: .seconds(1))
          if await center.deliveredNotifications().contains(where: { $0.request.identifier == key }) {
            return "PASS scheduled and delivered reminder"
          }
        }
        return "UNCONFIRMED reminder delivery after scheduling"
      } catch { return "FAIL reminder: " + error.localizedDescription }
    }
    #endif

  }
#endif

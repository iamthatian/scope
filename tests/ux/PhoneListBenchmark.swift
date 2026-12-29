@main struct Bench: App {
  var body: some Scene { WindowGroup { Fixture() } }
}

private struct Fixture: View {
  #if TASKS && HARU_NATIVE_RECORDS
    private let board = ProcessInfo.processInfo.environment["HARU_BOARD_TEST"] == "1"
  #endif
  @SwiftUI.State private var session: PhoneSession?
  @SwiftUI.State private var running = false
  var body: some View {
    Group {
      if let session {
        let w = session.library
        NavigationStack {
          Group {
            #if TASKS && HARU_NATIVE_RECORDS
              if board {
                TaskBoard(w: w, open: { w.selected = $0.id })
              } else {
                PhoneHome(w: w, session: session)
              }
            #else
              PhoneHome(w: w, session: session)
            #endif
          }
          .listStyle(.plain).scrollContentBackground(.hidden).background(Paper())
          .navigationTitle("").navigationBarTitleDisplayMode(.inline)
        }
        .environment(w.feedback).tint(w.kind.tint).haruTooltipHost()
      } else {
        Color.clear
      }
    }
    .task {
      if running { return }
      running = true
      guard ProcessInfo.processInfo.environment["HARU_TEST_DIR"] != nil else { return }
      do { try UXWorkload.seed() } catch {
        write("FAIL seed")
        return
      }
      let s = PhoneSession()
      s.library.browse(.all)
      #if NOTES
        if ProcessInfo.processInfo.environment["HARU_GALLERY_TEST"] == "1" { s.library.gallery = true }
      #endif
      #if TASKS && HARU_NATIVE_RECORDS
        if board {
          s.library.boardProperties.insert(.status)
          s.library.layout = .board
        }
      #endif
      self.session = s
      try? await Task.sleep(for: .milliseconds(1400))
      @MainActor func get(_ view: UIView) -> [UIScrollView] {
        if let scroll = view as? UIScrollView { return [scroll] }
        return view.subviews.flatMap(get)
      }
      guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
        let window = scene.windows.first(where: \.isKeyWindow)
      else { write("FAIL window"); return }
      #if HARU_NATIVE_RECORDS || (TASKS && HARU_NATIVE_STRIP)
        @MainActor func controls(_ view: UIView) -> [UIControl] {
          var found = [UIControl]()
          if let button = view as? UIControl, button.window != nil,
            window.bounds.contains(button.convert(button.bounds, to: window)) { found.append(button) }
          for child in view.subviews { found.append(contentsOf: controls(child)) }
          return found
        }
      #endif
      #if TASKS && HARU_NATIVE_RECORDS
        if board {
          let w = s.library
          let buttons = controls(window)
          let prefix = "haru.board."
          guard let detail = buttons.first(where: { button in
            guard let name = button.accessibilityIdentifier, name.hasPrefix(prefix),
              let id = UUID(uuidString: String(name.dropFirst(prefix.count))) else { return false }
            return w.item(id) != nil
          }), let name = detail.accessibilityIdentifier,
            let id = UUID(uuidString: String(name.dropFirst(prefix.count))) else {
            write("FAIL board detail")
            return
          }
          detail.sendActions(for: .touchUpInside)
          guard w.selected == id else { write("FAIL board open"); return }
          guard let status = buttons.first(where: { $0.accessibilityLabel == TaskPropertyKey.status.title })
          else { write("FAIL board status"); return }
          status.sendActions(for: .touchUpInside)
          try? await Task.sleep(for: .milliseconds(900))
          guard let editor = window.rootViewController?.presentedViewController else {
            write("FAIL board editor")
            return
          }
          editor.dismiss(animated: false)
          try? await Task.sleep(for: .milliseconds(400))
          controls(window).first { $0.accessibilityIdentifier == "haru.board.complete.\(id)" }?
            .sendActions(for: .touchUpInside)
          try? await Task.sleep(for: .milliseconds(500))
          write(w.item(id)?.completed != nil ? "Board open, editor, completion passed" : "FAIL board completion")
          return
        }
      #endif
      guard let scroll = get(window).max(by: { $0.contentSize.height < $1.contentSize.height }),
        scroll.contentSize.height > 2400
      else {
        write("FAIL scroll")
        return
      }
      let w = s.library
      var log =
        "\(type(of: scroll)) \(scroll.bounds) \(scroll.contentSize) count \(w.visible.count)"
      @MainActor func measure(_ name: String, _ count: Int, action: @MainActor (Int) -> Void) async
      {
        var samples = [Double]()
        for i in 0..<count {
          let t = CACurrentMediaTime()
          action(i)
          window.layoutIfNeeded()
          CATransaction.flush()
          samples.append(1000 * (CACurrentMediaTime() - t))
          try? await Task.sleep(for: .milliseconds(30))
        }
        samples.sort()
        log +=
          "\n\(name) n\(count) p50 \(samples[count/2]) p95 \(samples[Int(0.95 * Double(count))])"
      }
      let y = scroll.contentOffset.y
      await measure("scroll", 100) { i in
        scroll.setContentOffset(
          CGPoint(x: 0, y: y + CGFloat(min(i + 1, 99 - i)) * 48), animated: false)
      }
      guard let first = w.visible.first?.id else {
        write("FAIL empty")
        return
      }
      await measure("select", 12) { i in w.toggleSelection(first, in: w.visible) }
      guard w.selection.isEmpty else {
        write("FAIL selection")
        return
      }
      if w.selecting { w.endSelection() }
      #if HARU_NATIVE_RECORDS
        w.toggleSelection(first, in: w.visible)
        try? await Task.sleep(for: .milliseconds(250))
        guard let selected = controls(window).first(where: { $0.accessibilityTraits.contains(.selected)
          && $0.accessibilityIdentifier == "haru.row.\(first)" }) else {
          write(log + "\nFAIL selected control")
          return
        }
        selected.sendActions(for: .touchUpInside)
        try? await Task.sleep(for: .milliseconds(250))
        guard w.selection.isEmpty else { write(log + "\nFAIL deselect"); return }
        log += "\nrecord selection passed"
      #endif
      #if TASKS
        #if HARU_NATIVE_RECORDS
          let label = "Complete " + w.visible[0].name
          controls(window).first { $0.accessibilityLabel == label }?.sendActions(for: .touchUpInside)
        #else
          w.toggle(w.visible[0])
        #endif
        try? await Task.sleep(for: .milliseconds(400))
        log += "\ncomplete \(w.item(first)?.completed != nil)"
      #endif
      #if TASKS && HARU_NATIVE_STRIP
        @MainActor func report() -> String {
          controls(window).prefix(48).map { button in
            "\(type(of: button))/\(button.accessibilityLabel ?? "nil")/\(button.isEnabled)/\(Int(button.convert(button.bounds, to: window).minY))"
          }.joined(separator: " ")
        }
        @MainActor func button(_ title: String) -> UIControl? {
          let visible = controls(window).filter { $0.accessibilityLabel == title && $0.isEnabled }
          return visible.min {
            abs($0.convert($0.bounds, to: window).midY - window.bounds.midY)
              < abs($1.convert($1.bounds, to: window).midY - window.bounds.midY)
          }
        }
        guard let plus = button(String(localized: "Add property")) else {
          write(log + "\nFAIL no add " + report())
          return
        }
        log += "\nplus \(plus.convert(plus.bounds, to: window))"
        plus.sendActions(for: .touchUpInside)
        try? await Task.sleep(for: .milliseconds(350))
        guard let minus = button(String(localized: "Hide empty properties")) else {
          write(log + "\nFAIL expand " + report())
          return
        }
        minus.sendActions(for: .touchUpInside)
        try? await Task.sleep(for: .milliseconds(350))
        guard let status = button(TaskPropertyKey.status.title) else {
          write(log + "\nFAIL status")
          return
        }
        status.sendActions(for: .touchUpInside)
        try? await Task.sleep(for: .milliseconds(900))
        guard let panel = window.rootViewController?.presentedViewController else {
          write(log + "\nFAIL editor " + report())
          return
        }
        panel.dismiss(animated: false)
        try? await Task.sleep(for: .milliseconds(400))
        log += "\nexpand, collapse, editor passed"
      #endif
      write(log)
    }
  }
  func write(_ msg: String) {
    try? Data(msg.utf8).write(
      to: URL.documentsDirectory.appending(path: "result.txt"), options: .atomic)
  }
}

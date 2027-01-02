import UIKit
import Combine

@main final class Bench: UIResponder, UIApplicationDelegate {
  func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                   options: UIScene.ConnectionOptions) -> UISceneConfiguration {
    let config = UISceneConfiguration(name: "Benchmark", sessionRole: session.role)
    config.delegateClass = Fixture.self
    return config
  }
}

private final class Fixture: UIResponder, UIWindowSceneDelegate {
  var window: UIWindow?
  private var session: PhoneSession?
  private var changes: AnyCancellable?
  private var home: PhoneHome?
  private var page: PhoneCollection?
  private let probe = UILabel()
  private var status = "" { didSet { probe.text = status } }
  #if TASKS && HARU_NATIVE_RECORDS
    private let matrix = ProcessInfo.processInfo.environment["HARU_MATRIX_TEST"] == "1"
    private let board = ProcessInfo.processInfo.environment["HARU_BOARD_TEST"] == "1"
  #endif

  func scene(_ scene: UIScene, willConnectTo connection: UISceneSession, options: UIScene.ConnectionOptions) {
    guard let scene = scene as? UIWindowScene else { return }
    let window = UIWindow(windowScene: scene)
    self.window = window
    window.rootViewController = UIViewController()
    window.makeKeyAndVisible()
    Task { [self] in await run() }
  }

  private func list(_ session: PhoneSession, tooltip: TooltipCoordinator) -> UIViewController {
    let home = PhoneHome(w: session.library, session: session)
    let page = PhoneCollection()
    self.home = home
    self.page = page
    page.displayList(home.itemList, tooltip: tooltip)
    changes = session.library.objectWillChange.receive(on: DispatchQueue.main).sink { [weak page, weak home] _ in
      if let home { page?.displayList(home.itemList, tooltip: tooltip) }
    }
    return page
  }

  private func run() async {
      #if NOTES && HARU_NATIVE_RECORDS
        if ProcessInfo.processInfo.environment["HARU_NOTE_DRAG"] == "1" {
          let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
          setenv("HARU_TEST_DIR", root.path, 1)
        }
      #endif
      #if HARU_DISPLAY_AUDIT
        setenv("HARU_TEST_DIR", URL.temporaryDirectory.appending(path: UUID().uuidString).path, 1)
        setenv("HARU_BENCH_COUNT", "1000", 1)
      #endif
      guard ProcessInfo.processInfo.environment["HARU_TEST_DIR"] != nil else { return }
      do { try UXWorkload.seed() } catch {
        write("FAIL seed")
        return
      }
      let s = PhoneSession()
      s.library.browse(.all)
      #if JOURNAL
        s.library.chooseMode(.timeline)
      #endif
      #if NOTES
        if ProcessInfo.processInfo.environment["HARU_GALLERY_TEST"] == "1" { s.library.gallery = true }
      #endif
      #if TASKS && HARU_NATIVE_RECORDS
        // UXWorkload seeds ordinary tasks. Only workflow tasks have a status
        // picker, while the priority editor is available on both kinds.
        if board {
          s.library.layout = .board
          s.library.boardProperties.insert(.priority)
        } else if !matrix {
          s.library.listProperties.insert(.priority)
        }
      #endif
      self.session = s
      guard let target = self.window else { write("FAIL window"); return }
      let tooltip = installHaruTooltips(in: target)
      let root: UIViewController
      #if TASKS && HARU_NATIVE_RECORDS
        if matrix { root = PriorityMatrix(w: s.library, open: { s.library.selected = $0.id }) }
        else if board { root = TaskBoard(w: s.library, open: { s.library.selected = $0.id }) }
        else { root = list(s, tooltip: tooltip) }
      #else
        root = list(s, tooltip: tooltip)
      #endif
      target.tintColor = s.library.kind.tint
      target.rootViewController = UINavigationController(rootViewController: root)
      installHaruFeedback(s.library.feedback, in: target) { 8 }
      probe.accessibilityIdentifier = "noteProbe"
      probe.isUserInteractionEnabled = false
      probe.font = .preferredFont(forTextStyle: .caption1)
      probe.frame = CGRect(x: 8, y: target.bounds.height - 60, width: target.bounds.width - 16, height: 48)
      target.addSubview(probe)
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
      #if JOURNAL && HARU_NATIVE_RECORDS
        let months = s.library.timelineMonths
        guard let list = get(window).compactMap({ $0 as? UICollectionView }).first(where: { $0.numberOfSections > 1 }),
          list.numberOfItems(inSection: 1) == s.library.visible.count + months.count,
          list.visibleCells.contains(where: { $0.accessibilityTraits.contains(.header) && $0.accessibilityLabel == months.first?.title })
        else { write("FAIL Journal month sections"); return }
      #endif
      #if TASKS && HARU_NATIVE_RECORDS
        if matrix {
          let w = s.library
          guard let view = get(window).compactMap({ $0 as? UICollectionView }).first(where: {
            $0.collectionViewLayout is PhoneMatrixLayout
          }), view.numberOfSections == 4,
            let button = controls(view).first(where: { $0 is PhoneMatrixRow.Detail }),
            let cell = view.visibleCells.first(where: { button.isDescendant(of: $0) }),
            let path = view.indexPath(for: cell), path.item > 0 else {
            write("FAIL matrix viewport")
            return
          }
          let expected = w.matrixRows()[path.section][path.item - 1].id
          button.sendActions(for: .touchUpInside)
          write(w.selected == expected ? "Matrix open passed" : "FAIL matrix open")
          return
        }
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
          // Selection can reconfigure a visible column. Wait for the next
          // layout and find the current control on the selected card.
          try? await Task.sleep(for: .milliseconds(400))
          guard let current = controls(window).first(where: { $0.accessibilityIdentifier == name }),
            let card = current.superview,
            let priority = controls(card).first(where: { $0.isEnabled && $0.accessibilityLabel == TaskPropertyKey.priority.title })
          else { write("FAIL board priority"); return }
          // A cell-hosted popover need not be presented by the window root.
          // Verify the real editor appears and its selection updates this card.
          priority.sendActions(for: .touchUpInside)
          var editor: UITableView?
          for _ in 0..<60 {
            editor = get(window).first { $0.accessibilityIdentifier == "haru.priority.choices" } as? UITableView
            if editor != nil { break }
            try? await Task.sleep(for: .milliseconds(100))
          }
          guard let editor else { write("FAIL board editor"); return }
          try? await Task.sleep(for: .milliseconds(500))
          let high = IndexPath(row: 0, section: 0)
          guard let label = editor.cellForRow(at: high)?.contentConfiguration as? UIListContentConfiguration,
                label.text == TaskPriorityGlyph.high.title else { write("FAIL board priority options"); return }
          editor.delegate?.tableView?(editor, didSelectRowAt: high)
          for _ in 0..<30 {
            if w.item(id)?.priority == 3 { break }
            try? await Task.sleep(for: .milliseconds(100))
          }
          guard w.item(id)?.priority == 3 else { write("FAIL board priority edit"); return }
          try? await Task.sleep(for: .milliseconds(500))
          guard let completion = controls(window).first(where: {
            $0.accessibilityIdentifier == "haru.board.complete.\(id)"
          }) else { write("FAIL missing board completion control"); return }
          completion.sendActions(for: .touchUpInside)
          for _ in 0..<30 {
            if w.item(id)?.completed != nil { break }
            try? await Task.sleep(for: .milliseconds(100))
          }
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
      #if HARU_DISPLAY_AUDIT
      write(await DisplayAudit().run(scroll, window: window, model: w))
      #else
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
      #if NOTES && HARU_NATIVE_RECORDS
        if w.gallery {
          guard let card = controls(window).first(where: { $0.accessibilityIdentifier?.hasPrefix("haru.row.") == true }),
                card.accessibilityCustomActions?.isEmpty == false else {
            write("FAIL missing gallery actions")
            return
          }
        }
      #endif
      #if NOTES && HARU_NATIVE_RECORDS
        if ProcessInfo.processInfo.environment["HARU_NOTE_DRAG"] == "1" {
          guard let grid = scroll as? UICollectionView else { write("FAIL collection"); return }
          let pool = NSHashTable<PhoneRecordCell>.weakObjects()
          let top = grid.contentOffset
          var samples = [Int]()
          var previous = [ObjectIdentifier: String]()
          var rebound = 0
          for _ in 0..<3 {
            for i in 0..<16 {
              let end = max(0, grid.contentSize.height - grid.bounds.height)
              grid.contentOffset.y = end * CGFloat((i * 7) % 16) / 16
              grid.layoutIfNeeded()
              try? await Task.sleep(for: .milliseconds(45))
              for case let cell as PhoneRecordCell in grid.visibleCells {
                pool.add(cell)
                guard let control = cell.contentView.subviews.compactMap({ $0 as? UIControl }).first(where: { $0.accessibilityIdentifier?.hasPrefix("haru.row.") == true }),
                      let id = control.accessibilityIdentifier, let note = w.item(UUID(uuidString: String(id.dropFirst(9)))),
                      control.accessibilityLabel?.contains(note.name) == true else {
                  write("FAIL stale note"); return
                }
                if let old = previous.updateValue(id, forKey: ObjectIdentifier(cell)), old != id { rebound += 1 }
              }
            }
            NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: UIApplication.shared)
            grid.contentOffset = top
            grid.layoutIfNeeded()
            try? await Task.sleep(for: .milliseconds(150))
            samples.append(pool.allObjects.count)
          }
          guard rebound > 0, samples.max()! < w.visible.count else { write("FAIL reuse"); return }
          status = "Ready \(w.visible.count) notes, cells \(samples), rebound \(rebound)"
          for _ in 0..<300 {
            if let target = w.items.first(where: { !$0.links.isEmpty }), let link = target.links.first {
              status = "Linked \(link.target.id) to \(target.id)"
              return
            }
            try? await Task.sleep(for: .milliseconds(100))
          }
          return
        }
      #endif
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
        guard let priority = button(TaskPropertyKey.priority.title) else {
          write(log + "\nFAIL priority")
          return
        }
        priority.sendActions(for: .touchUpInside)
        try? await Task.sleep(for: .milliseconds(900))
        guard let panel = window.rootViewController?.presentedViewController else {
          write(log + "\nFAIL editor " + report())
          return
        }
        panel.dismiss(animated: false)
        try? await Task.sleep(for: .milliseconds(400))
        log += "\nexpand, collapse, editor passed"
      #endif
      #if JOURNAL && HARU_NATIVE_RECORDS
        guard let entry = w.item(first) else { write("FAIL missing entry"); return }
        let host = EntryTitleField(w: w, row: entry)
        host.frame = CGRect(x: 0, y: 80, width: 340, height: 72)
        window.addSubview(host)
        defer { host.removeFromSuperview() }
        try? await Task.sleep(for: .milliseconds(250))
        guard let field = get(host).compactMap({ $0 as? UITextView }).first,
          field.isEditable, let delegate = field.delegate else { write("FAIL Journal title"); return }
        for title in ["Journal test", "", entry.title ?? ""] {
          field.text = title
          delegate.textViewDidChange?(field)
          guard w.item(first)?.title == (title.isEmpty ? nil : title) else { write("FAIL title binding"); return }
        }
        log += "\nJournal months and title editing passed"
        guard JournalLocationAccess(.authorizedWhenInUse) == .locate,
              JournalLocationAccess(.notDetermined) == .ask,
              JournalLocationAccess(.denied) == .settings,
              JournalLocationAccess(.restricted) == .settings else { write("FAIL Journal location access"); return }
        let bar = EntryMetadataBar(w: w, row: entry)
        bar.frame = CGRect(x: 0, y: 100, width: 160, height: 60)
        window.addSubview(bar)
        try? await Task.sleep(for: .milliseconds(250))
        guard let strip = get(bar).first as? JournalControls.Surface,
              strip.contentSize.width > strip.bounds.width,
              controls(strip).contains(where: { $0.accessibilityLabel == String(localized: "Mood") })
        else { write("FAIL Journal scrolling metadata"); return }
        bar.removeFromSuperview()
        log += "\nJournal metadata and location access passed"
        let panel = PlacePicker(w: w, row: entry)
        panel.view.frame = CGRect(x: 0, y: 0, width: 330, height: 560)
        window.addSubview(panel.view)
        defer { panel.view.removeFromSuperview() }
        try? await Task.sleep(for: .milliseconds(300))
        @MainActor func button(_ label: String) -> UIControl? {
          controls(panel.view).first { $0.accessibilityLabel == label }
        }
        button(String(localized: "Paste map link"))?.sendActions(for: .touchUpInside)
        try? await Task.sleep(for: .milliseconds(300))
        guard let url = button(String(localized: "Map URL")) as? UITextField else {
          write(log + "\nFAIL missing map URL field"); return
        }
        url.text = "https://maps.apple.com/?ll=12.5,23.5&q=Fixture"
        url.sendActions(for: .editingChanged)
        try? await Task.sleep(for: .milliseconds(300))
        button(String(localized: "Add"))?.sendActions(for: .touchUpInside)
        try? await Task.sleep(for: .milliseconds(300))
        guard w.item(entry.id)?.resolvedPlaces.contains(where: { $0.name == "Fixture" && $0.latitude == 12.5 }) == true else {
          write(log + "\nFAIL map link"); return
        }
        let other = w.visible.first { $0.id != entry.id }!
        let recent = PlaceEntry(name: "Recent fixture", recordedAt: Date())
        w.setPlaces([recent], for: other)
        try? await Task.sleep(for: .milliseconds(300))
        button(recent.name)?.sendActions(for: .touchUpInside)
        try? await Task.sleep(for: .milliseconds(300))
        let copy = w.item(first)?.resolvedPlaces.last
        guard copy?.name == recent.name && copy?.id != recent.id else { write("FAIL recent place"); return }
        button(String(localized: "Remove location"))?.sendActions(for: .touchUpInside)
        try? await Task.sleep(for: .milliseconds(300))
        guard w.item(first)?.resolvedPlaces.count == 1 else { write("FAIL remove place"); return }
        w.setPlaces(other.resolvedPlaces, for: other)
        button(String(localized: "Clear"))?.sendActions(for: .touchUpInside)
        guard w.item(entry.id)?.resolvedPlaces.isEmpty == true else { write(log + "\nFAIL clearing places"); return }
        w.setPlaces(entry.resolvedPlaces, for: entry)
        log += "\nJournal map link and clear passed"
      #endif
      write(log)
      #endif
  }
  func write(_ msg: String) {
    #if NOTES && HARU_NATIVE_RECORDS
      if msg.hasPrefix("FAIL") { status = msg }
    #endif
    try? Data(msg.utf8).write(
      to: URL.documentsDirectory.appending(path: "result.txt"), options: .atomic)
  }
}

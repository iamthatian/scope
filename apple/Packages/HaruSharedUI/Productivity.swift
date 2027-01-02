import Combine
import Foundation
import UniformTypeIdentifiers
#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

private func compute<R: Decodable>(_ operation: HaruOperation) throws -> R {
  let output = try haruExecute(operation: operation, context: nil, key: nil)
  return try JSONDecoder().decode(R.self, from: output)
}

#if TASKS
  struct FocusPhase: Codable, Hashable {
    let start, end: Date
    let work: Bool
    let round: Int
    static func plan(_ task: Todo) throws -> [Self] {
      guard let at = task.focusStart else { return [] }
      return try plan(start: at, rounds: task.pomodoro, countdown: task.countdownMinutes)
    }
    static func plan(start at: Date, rounds: Int?, countdown: Int?) throws -> [Self] {
      if let countdown {
        return [Self(start: at, end: at.addingTimeInterval(Double(countdown) * 60), work: true, round: 1)]
      }
      guard let minutes = rounds else { return [] }
      return try compute(
        .focusPhases(start: at.timeIntervalSinceReferenceDate, minutes: UInt32(clamping: minutes)))
    }
  }

  #if os(macOS)
    final class FocusLabel: NSView {
      private let w: TaskList
      private let icon = NSImageView()
      private let text = NSTextField(labelWithString: "00:00")
      private var timer: Timer?
      private var subscription: AnyCancellable?

      init(w: TaskList) {
        self.w = w
        super.init(frame: .zero)
        icon.contentTintColor = HaruColors.nativeAccent
        text.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        text.textColor = HaruColors.nativeAccent
        text.lineBreakMode = .byClipping
        let stack = NSStackView(views: [icon, text])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
          stack.leadingAnchor.constraint(equalTo: leadingAnchor),
          stack.trailingAnchor.constraint(equalTo: trailingAnchor),
          stack.topAnchor.constraint(equalTo: topAnchor),
          stack.bottomAnchor.constraint(equalTo: bottomAnchor),
          text.widthAnchor.constraint(equalToConstant: 58),
        ])
        refresh()
        subscription = w.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.refresh() }
      }
      required init?(coder: NSCoder) { nil }

      override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { timer?.invalidate(); timer = nil }
        super.viewWillMove(toWindow: newWindow)
      }

      private func refresh() {
        icon.image = NSImage(systemSymbolName: w.focusPausedAt == nil ? "timer" : "pause.circle", accessibilityDescription: nil)
        updateClock()
        if w.focusPausedAt == nil && (w.activeFocusTask != nil || w.standaloneFocus != nil) {
          if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
              Task { @MainActor in self?.updateClock() }
            }
          }
        } else {
          timer?.invalidate()
          timer = nil
        }
      }

      private func updateClock() {
        let now = w.focusPausedAt ?? Date()
        let start: Date
        let phases: [FocusPhase]
        if let task = w.activeFocusTask, let s = task.focusStart {
          start = s
          phases = (try? FocusPhase.plan(task)) ?? []
        } else if let session = w.standaloneFocus {
          start = session.start
          phases = session.phases
        } else {
          text.stringValue = ""
          return
        }
        let deadline = phases.first { $0.end > now }?.end ?? phases.last?.end
        let seconds = max(0, Int(deadline?.timeIntervalSince(now).rounded(.up) ?? now.timeIntervalSince(start)))
        text.stringValue = String(format: "%02d:%02d", seconds / 60, seconds % 60)
      }
    }
  #else
    final class FocusLabel: UIView {
      private let w: TaskList
      private let icon = UIImageView()
      private let text = UILabel()
      private var timer: Timer?
      private var subscription: AnyCancellable?

      init(w: TaskList) {
        self.w = w
        super.init(frame: .zero)
        icon.tintColor = Kind.tasks.tint
        text.font = .monospacedDigitSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .callout).pointSize, weight: .regular)
        text.textColor = Kind.tasks.tint
        text.numberOfLines = 1
        let stack = UIStackView(arrangedSubviews: [icon, text])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
          stack.leadingAnchor.constraint(equalTo: leadingAnchor),
          stack.trailingAnchor.constraint(equalTo: trailingAnchor),
          stack.topAnchor.constraint(equalTo: topAnchor),
          stack.bottomAnchor.constraint(equalTo: bottomAnchor),
          text.widthAnchor.constraint(equalToConstant: 58),
        ])
        refresh()
        subscription = w.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.refresh() }
      }
      required init?(coder: NSCoder) { nil }

      override func willMove(toWindow newWindow: UIWindow?) {
        if newWindow == nil { timer?.invalidate(); timer = nil }
        super.willMove(toWindow: newWindow)
      }

      private func refresh() {
        icon.image = UIImage(systemName: w.focusPausedAt == nil ? "timer" : "pause.circle")
        updateClock()
        if w.focusPausedAt == nil && (w.activeFocusTask != nil || w.standaloneFocus != nil) {
          if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
              Task { @MainActor in self?.updateClock() }
            }
          }
        } else {
          timer?.invalidate()
          timer = nil
        }
      }

      private func updateClock() {
        let now = w.focusPausedAt ?? Date()
        let start: Date
        let phases: [FocusPhase]
        if let task = w.activeFocusTask, let s = task.focusStart {
          start = s
          phases = (try? FocusPhase.plan(task)) ?? []
        } else if let session = w.standaloneFocus {
          start = session.start
          phases = session.phases
        } else {
          text.text = ""
          return
        }
        let deadline = phases.first { $0.end > now }?.end ?? phases.last?.end
        let seconds = max(0, Int(deadline?.timeIntervalSince(now).rounded(.up) ?? now.timeIntervalSince(start)))
        text.text = String(format: "%02d:%02d", seconds / 60, seconds % 60)
      }
    }
  #endif

  final class FocusSessions: TaskFormController {
    private let w: TaskList
    private let child: TaskFocusView
    private var subscription: AnyCancellable?

    init(w: TaskList) {
      self.w = w
      self.child = TaskFocusView(w: w, target: w.requestedFocusTask)
      super.init(nibName: nil, bundle: nil)
      subscription = w.objectWillChange.receive(on: DispatchQueue.main).sink { [weak w] in
        if w?.hasActiveFocus == false { w?.review = nil }
      }
    }
    required init?(coder: NSCoder) { nil }

    override func loadView() {
      addChild(child)
      view = child.view
      #if os(iOS)
        child.didMove(toParent: self)
      #endif
    }

    #if os(macOS)
      override func viewWillDisappear() {
        super.viewWillDisappear()
        w.focusRequest = nil
      }
    #else
      override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        w.focusRequest = nil
      }
    #endif
  }

  final class TickTickImport: TaskFormController {
    struct Preview: Decodable {
      struct Item: Decodable {
        let title, body: String
        let planned, date, completed: Date?
        let priority, parent: Int?
        let closed: Bool
      }
      let rows: [Item]
      let skipped: Int
    }

    private let w: TaskList
    private var source = ""
    private var zone = ""
    private var preview: Preview?
    private var message: String?

    init(w: TaskList) {
      self.w = w
      super.init(nibName: nil, bundle: nil)
      #if os(iOS)
        title = String(localized: "Import TickTick")
      #endif
    }
    required init?(coder: NSCoder) { nil }

    override func loadView() {
      super.loadView()
      render()
    }

    private func render() {
      form.clear()
      form.button(String(localized: "Choose TickTick backup CSV"), "doc.badge.plus") { [weak self] in
        self?.chooseFile()
      }
      if let message {
        #if os(macOS)
          let label = NSTextField(wrappingLabelWithString: message)
          label.font = HaruTypography.input
          label.textColor = HaruColors.validationError
          form.append(label)
        #else
          let label = UILabel()
          label.numberOfLines = 0
          label.text = message
          label.font = HaruTypography.input
          label.adjustsFontForContentSizeCategory = true
          label.textColor = HaruColors.validationError
          form.append(label)
        #endif
      }
      if let preview {
        form.label("\(preview.rows.count) tasks · \(preview.skipped) notes or empty rows skipped", heading: true)
        form.label(
          "Creates new areas, projects and labels. Original repeat and alert text stays in the description. Unsupported patterns remain text. Missing completion dates use the import date."
        )
        if !w.hasDrafts {
          form.button(String(localized: "Import \(preview.rows.count) tasks"), "square.and.arrow.down", primary: true) { [weak self] in
            self?.performImport()
          }
        }
        for item in preview.rows {
          form.label(item.title)
        }
      }
    }

    private func chooseFile() {
      #if os(macOS)
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText, .plainText]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        let completion: (NSApplication.ModalResponse) -> Void = { [weak self] response in
          guard response == .OK, let url = panel.url else { return }
          self?.loadFile(url)
        }
        if let window = view.window {
          panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
          completion(panel.runModal())
        }
      #else
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.commaSeparatedText, .plainText])
        picker.delegate = self
        picker.allowsMultipleSelection = false
        present(picker, animated: true)
      #endif
    }

    fileprivate func loadFile(_ url: URL) {
      do {
        let scope = url.startAccessingSecurityScopedResource()
        defer { if scope { url.stopAccessingSecurityScopedResource() } }
        let text = try String(contentsOf: url, encoding: .utf8)
        zone = TimeZone.current.identifier
        preview = try compute(.tickTick(body: text, zone: zone))
        source = text
        message = nil
      } catch {
        preview = nil
        message = error.localizedDescription
      }
      render()
    }

    private func performImport() {
      guard !w.hasDrafts else { return }
      do {
        let request = try Storage.Request(
          .tasks, .importTickTick(body: source, parseZone: zone), now: Date())
        _ = try Storage.perform(request, as: String.self)
        notify_post(Kind.tasks.scheme + ".changed")
        w.reload()
        close()
      } catch {
        message = error.localizedDescription
        render()
      }
    }
  }

  #if os(iOS)
    extension TickTickImport: UIDocumentPickerDelegate {
      func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        if let url = urls.first { loadFile(url) }
      }
    }
  #endif
#endif

#if JOURNAL
  #if os(macOS)
    final class JournalTracking: NSViewController {
      struct Report: Decodable {
        struct Habit: Decodable {
          let name: String
          let week: [Bool]
          let done: Bool
          let streak, total: Int
        }
        struct Milestone: Decodable, Identifiable {
          let id: UUID
          let days: Int
        }
        var habits = [Habit]()
        var dates = [Milestone]()
      }

      private let w: Diary
      private var titleDraft = ""
      private var mode = "habit"
      private var date = Date()
      private var report = Report()
      private var issue: String?
      private let stack = NSStackView()
      private var subscriptions = Set<AnyCancellable>()

      init(w: Diary) {
        self.w = w
        super.init(nibName: nil, bundle: nil)
      }
      required init?(coder: NSCoder) { nil }

      private var entries: [Entry] {
        w.items.filter {
          !$0.trashed && $0.tracking != nil && (w.journalID == nil || $0.collectionID == w.journalID)
        }
      }

      override func loadView() {
        let root = NSView(frame: CGRect(x: 0, y: 0, width: 420, height: 520))
        root.wantsLayer = true
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = stack
        scroll.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(scroll)
        NSLayoutConstraint.activate([
          scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
          scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
          scroll.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
          scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -18),
          stack.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
          stack.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
          stack.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
        ])
        view = root
        refresh()
        w.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.refresh() }.store(in: &subscriptions)
        NotificationCenter.default.publisher(for: .NSCalendarDayChanged)
          .receive(on: DispatchQueue.main)
          .sink { [weak self] _ in self?.refresh() }
          .store(in: &subscriptions)
      }

      func refresh() {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd"
        let rows = entries.map {
          [
            "day": f.string(from: $0.date), "id": $0.id.uuidString, "tracking": $0.tracking ?? "",
            "name": $0.body,
          ]
        }
        do {
          report = try compute(
            .tracking(rows: JSONEncoder().encode(rows), today: f.string(from: Date())))
          issue = nil
        } catch { issue = error.localizedDescription }
        render()
      }

      func add(_ name: String, _ kind: String, _ day: Date) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if kind == "habit",
          entries.contains(where: {
            $0.tracking == kind && $0.body == clean
              && Calendar.current.isDate($0.date, inSameDayAs: day)
          })
        {
          issue = "Already logged on that day."
          render()
          return
        }
        w.save(Entry(date: day, tracking: kind, body: clean, collectionID: w.journalID))
        if w.error == nil {
          titleDraft = ""
          refresh()
        }
      }

      private func render() {
        stack.arrangedSubviews.forEach { stack.removeArrangedSubview($0); $0.removeFromSuperview() }
        func heading(_ text: String) {
          let label = NSTextField(labelWithString: text)
          label.font = HaruTypography.inlineTitle
          label.textColor = HaruColors.textPrimary
          stack.addArrangedSubview(label)
        }
        heading("Add a journal entry")
        let modes = [("habit", "Habit check-in"), ("countdown", "Countdown"), ("annual", "Anniversary")]
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        popup.addItems(withTitles: modes.map(\.1))
        popup.selectItem(at: modes.firstIndex { $0.0 == mode } ?? 0)
        popup.target = self
        popup.action = #selector(modeChanged(_:))
        stack.addArrangedSubview(popup)

        let field = NSTextField(string: titleDraft)
        field.placeholderString = "Name"
        field.bezelStyle = .roundedBezel
        field.target = self
        field.action = #selector(saveEntry)
        field.delegate = self
        stack.addArrangedSubview(field)
        field.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        let picker = NSDatePicker()
        picker.datePickerElements = .yearMonthDay
        picker.dateValue = date
        picker.target = self
        picker.action = #selector(dateChanged(_:))
        stack.addArrangedSubview(picker)

        let save = NSButton(title: "Save", target: self, action: #selector(saveEntry))
        save.bezelStyle = .rounded
        save.isEnabled = !titleDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
          && !(mode == "habit" && date > Date() && !Calendar.current.isDateInToday(date))
        stack.addArrangedSubview(save)

        if let err = issue ?? w.error {
          let label = NSTextField(wrappingLabelWithString: err)
          label.textColor = HaruColors.validationError
          stack.addArrangedSubview(label)
        }

        heading("Last seven days")
        for habit in report.habits {
          let row = NSStackView()
          row.orientation = .horizontal
          row.alignment = .centerY
          let info = NSStackView()
          info.orientation = .vertical
          info.alignment = .leading
          info.spacing = 4
          let name = NSTextField(labelWithString: habit.name)
          name.font = HaruTypography.controlMedium
          name.textColor = HaruColors.textPrimary
          let dots = NSStackView()
          dots.orientation = .horizontal
          dots.spacing = 4
          for i in 0..<min(7, habit.week.count) {
            let dot = NSView(frame: CGRect(x: 0, y: 0, width: 12, height: 12))
            dot.wantsLayer = true
            dot.layer?.cornerRadius = 6
            dot.layer?.backgroundColor = (habit.week[i] ? HaruColors.accent : HaruColors.secondaryTone(opacity: 0.2)).cgColor
            dot.widthAnchor.constraint(equalToConstant: 12).isActive = true
            dot.heightAnchor.constraint(equalToConstant: 12).isActive = true
            dots.addArrangedSubview(dot)
          }
          let caption = NSTextField(labelWithString: "\(habit.streak) day streak · \(habit.total) days total")
          caption.font = HaruTypography.supporting
          caption.textColor = HaruColors.textSecondary
          info.addArrangedSubview(name)
          info.addArrangedSubview(dots)
          info.addArrangedSubview(caption)
          let log = NSButton(title: habit.done ? "Logged" : "Log today", target: self, action: #selector(logHabit(_:)))
          log.identifier = NSUserInterfaceItemIdentifier(habit.name)
          log.isEnabled = !habit.done
          row.addArrangedSubview(info)
          row.addArrangedSubview(NSView())
          row.addArrangedSubview(log)
          stack.addArrangedSubview(row)
          row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        heading("Important dates")
        for item in report.dates {
          if let entry = w.item(item.id) {
            let delta = item.days == 0 ? "Today" : item.days > 0 ? "In \(item.days) days" : "\(-item.days) days ago"
            let label = NSTextField(labelWithString: "\(entry.body)  ·  \(delta)")
            label.font = HaruTypography.input
            label.textColor = HaruColors.textPrimary
            stack.addArrangedSubview(label)
          }
        }
      }

      @objc private func modeChanged(_ sender: NSPopUpButton) {
        let keys = ["habit", "countdown", "annual"]
        let idx = sender.indexOfSelectedItem
        if keys.indices.contains(idx) { mode = keys[idx]; render() }
      }
      @objc private func dateChanged(_ sender: NSDatePicker) { date = sender.dateValue; render() }
      @objc private func saveEntry() { add(titleDraft, mode, date) }
      @objc private func logHabit(_ sender: NSButton) {
        if let name = sender.identifier?.rawValue { add(name, "habit", Date()) }
      }
    }

    extension JournalTracking: NSTextFieldDelegate {
      func controlTextDidChange(_ obj: Notification) {
        if let field = obj.object as? NSTextField { titleDraft = field.stringValue }
      }
    }
  #else
    final class JournalTracking: UIViewController {
      struct Report: Decodable {
        struct Habit: Decodable {
          let name: String
          let week: [Bool]
          let done: Bool
          let streak, total: Int
        }
        struct Milestone: Decodable, Identifiable {
          let id: UUID
          let days: Int
        }
        var habits = [Habit]()
        var dates = [Milestone]()
      }

      private let w: Diary
      private var titleDraft = ""
      private var mode = "habit"
      private var date = Date()
      private var report = Report()
      private var issue: String?
      private let stack = UIStackView()
      private var subscriptions = Set<AnyCancellable>()

      init(w: Diary) {
        self.w = w
        super.init(nibName: nil, bundle: nil)
        title = "Habits and dates"
      }
      required init?(coder: NSCoder) { nil }

      private var entries: [Entry] {
        w.items.filter {
          !$0.trashed && $0.tracking != nil && (w.journalID == nil || $0.collectionID == w.journalID)
        }
      }

      override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = HaruColors.surfaceBase
        let scroll = UIScrollView()
        scroll.keyboardDismissMode = .interactive
        scroll.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        view.addSubview(scroll)
        NSLayoutConstraint.activate([
          scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
          scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
          scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
          scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
          stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
          stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
          stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
          stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -16),
          stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32),
        ])
        refresh()
        w.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.refresh() }.store(in: &subscriptions)
        NotificationCenter.default.publisher(for: .NSCalendarDayChanged)
          .receive(on: DispatchQueue.main)
          .sink { [weak self] _ in self?.refresh() }
          .store(in: &subscriptions)
      }

      func refresh() {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd"
        let rows = entries.map {
          [
            "day": f.string(from: $0.date), "id": $0.id.uuidString, "tracking": $0.tracking ?? "",
            "name": $0.body,
          ]
        }
        do {
          report = try compute(
            .tracking(rows: JSONEncoder().encode(rows), today: f.string(from: Date())))
          issue = nil
        } catch { issue = error.localizedDescription }
        render()
      }

      func add(_ name: String, _ kind: String, _ day: Date) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if kind == "habit",
          entries.contains(where: {
            $0.tracking == kind && $0.body == clean
              && Calendar.current.isDate($0.date, inSameDayAs: day)
          })
        {
          issue = "Already logged on that day."
          render()
          return
        }
        w.save(Entry(date: day, tracking: kind, body: clean, collectionID: w.journalID))
        if w.error == nil {
          titleDraft = ""
          refresh()
        }
      }

      private func render() {
        stack.arrangedSubviews.forEach { stack.removeArrangedSubview($0); $0.removeFromSuperview() }
        func heading(_ text: String) {
          let label = UILabel()
          label.text = text
          label.font = HaruTypography.inlineTitle
          label.adjustsFontForContentSizeCategory = true
          label.textColor = HaruColors.textPrimary
          stack.addArrangedSubview(label)
        }
        heading("Add a journal entry")
        let modes = [("habit", "Habit check-in"), ("countdown", "Countdown"), ("annual", "Anniversary")]
        let modeButton = UIButton(type: .system)
        modeButton.showsMenuAsPrimaryAction = true
        modeButton.changesSelectionAsPrimaryAction = true
        modeButton.contentHorizontalAlignment = .leading
        modeButton.menu = UIMenu(children: modes.map { id, title in
          UIAction(title: title, state: mode == id ? .on : .off) { [weak self] _ in
            self?.mode = id
            self?.render()
          }
        })
        stack.addArrangedSubview(modeButton)

        let field = UITextField()
        field.placeholder = "Name"
        field.text = titleDraft
        field.borderStyle = .roundedRect
        field.addAction(UIAction { [weak self, weak field] _ in
          self?.titleDraft = field?.text ?? ""
        }, for: .editingChanged)
        stack.addArrangedSubview(field)

        let picker = UIDatePicker()
        picker.datePickerMode = .date
        picker.date = date
        picker.addAction(UIAction { [weak self, weak picker] _ in
          if let picker { self?.date = picker.date; self?.render() }
        }, for: .valueChanged)
        stack.addArrangedSubview(picker)

        var saveConfig = UIButton.Configuration.filled()
        saveConfig.title = "Save"
        saveConfig.baseBackgroundColor = HaruColors.primaryAction
        saveConfig.baseForegroundColor = HaruColors.onPrimaryAction
        let save = UIButton(configuration: saveConfig, primaryAction: UIAction { [weak self] _ in
          guard let self else { return }
          self.add(self.titleDraft, self.mode, self.date)
        })
        save.isEnabled = !titleDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
          && !(mode == "habit" && date > Date() && !Calendar.current.isDateInToday(date))
        stack.addArrangedSubview(save)

        if let err = issue ?? w.error {
          let label = UILabel()
          label.numberOfLines = 0
          label.text = err
          label.textColor = HaruColors.validationError
          stack.addArrangedSubview(label)
        }

        heading("Last seven days")
        for habit in report.habits {
          let name = UILabel()
          name.text = habit.name
          name.font = HaruTypography.controlMedium
          name.textColor = HaruColors.textPrimary
          let dots = UIStackView()
          dots.axis = .horizontal
          dots.spacing = 4
          for i in 0..<min(7, habit.week.count) {
            let dot = UIView()
            dot.backgroundColor = habit.week[i] ? HaruColors.accent : HaruColors.secondaryTone(opacity: 0.2)
            dot.layer.cornerRadius = 6
            dot.widthAnchor.constraint(equalToConstant: 12).isActive = true
            dot.heightAnchor.constraint(equalToConstant: 12).isActive = true
            dots.addArrangedSubview(dot)
          }
          dots.isAccessibilityElement = true
          dots.accessibilityLabel = "\(habit.week.filter { $0 }.count) of seven days"
          let caption = UILabel()
          caption.text = "\(habit.streak) day streak · \(habit.total) days total"
          caption.font = HaruTypography.supporting
          caption.textColor = HaruColors.textSecondary
          let info = UIStackView(arrangedSubviews: [name, dots, caption])
          info.axis = .vertical
          info.alignment = .leading
          info.spacing = 4
          let log = UIButton(type: .system)
          log.setTitle(habit.done ? "Logged" : "Log today", for: .normal)
          log.isEnabled = !habit.done
          log.addAction(UIAction { [weak self] _ in self?.add(habit.name, "habit", Date()) }, for: .touchUpInside)
          let row = UIStackView(arrangedSubviews: [info, UIView(), log])
          row.axis = .horizontal
          row.alignment = .center
          stack.addArrangedSubview(row)
        }

        heading("Important dates")
        for item in report.dates {
          if let entry = w.item(item.id) {
            let delta = item.days == 0 ? "Today" : item.days > 0 ? "In \(item.days) days" : "\(-item.days) days ago"
            let label = UILabel()
            label.numberOfLines = 0
            label.text = "\(entry.body)  ·  \(delta)"
            label.font = HaruTypography.input
            label.textColor = HaruColors.textPrimary
            stack.addArrangedSubview(label)
          }
        }
      }
    }
  #endif
#endif

#if TASKS && os(iOS)
  import ActivityKit
  @MainActor enum FocusActivity {
    static func sync(_ phases: [UUID: [FocusPhase]]) {
      let current = Activity<HaruFocusAttributes>.activities
      for activity in current {
        if let rounds = phases[activity.attributes.taskID],
          rounds.first?.start == activity.attributes.started,
          let end = rounds.last?.end, end > Date()
        {
          continue
        }
        Task { await activity.end(nil, dismissalPolicy: .immediate) }
      }
      guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
      for (id, rounds) in phases {
        guard let start = rounds.first?.start, let end = rounds.last?.end, end > Date(),
          !current.contains(where: { $0.attributes.taskID == id && $0.attributes.started == start })
        else { continue }
        let content = ActivityContent(
          state: HaruFocusAttributes.ContentState(boundaries: rounds.map(\.end)), staleDate: end)
        _ = try? Activity.request(
          attributes: HaruFocusAttributes(taskID: id, started: start), content: content,
          pushType: nil)
      }
    }
  }
#endif

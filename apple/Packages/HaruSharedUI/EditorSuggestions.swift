import SwiftUI

// The catalog and privacy filtering live in haru-input. Resolve structural
// commands through the same actions used by the formatting controls.
private extension InputOption {
  var style: WritingAction? {
    guard kind == "command" else { return nil }
    return WritingAction.block(alias: id, insertion: insert)
  }

  var symbol: String {
    if let style { return style.symbol }
    switch kind == "command" ? id : kind {
    case "tag", "label": return "number"
    case "destination": return "folder"
    case "person": return "at"
    case "date": return "calendar"
    case "prompt": return "questionmark.bubble"
    case "gratitude": return "heart"
    case "reflection": return "book"
    case "mood": return "face.smiling"
    case "task": return "checkmark.circle"
    case "note": return "doc.text"
    case "journal": return "book.closed"
    case "equation": return "function"
    case "footnote": return "text.append"
    case "file": return "paperclip"
    case "audio": return "waveform"
    case "template": return "doc.on.doc"
    default: return "link"
    }
  }

  func edit(_ body: String, range: NSRange) -> Writing.Edit? {
    guard let insert else { return nil }
    if let style {
      return Writing.edit("slash." + style.command, text: body, selection: range, label: style.marker)
    }
    return Writing.edit("template", text: body, selection: range, label: insert)
  }
}

@MainActor final class EditorSuggestions {
  private struct Session {
    let body: String
    let caret: NSRange
    let range: NSRange
    let items: [InputOption]
    var index = 0
  }

  private var session: Session?
  private var record: UUID?
  private var domain = Kind.notes
  private var candidates: (Bool) -> [InputOption] = { _ in [] }
  private var templates: () -> [CollectionRecord] = { [] }
  private var current: (String) -> Bool = { _ in false }
  private var classify: (InputOption, NSRange) -> Void = { _, _ in }
  var selection: () -> (String, NSRange)? = { nil }
  var apply: (Writing.Edit) -> Void = { _ in }
  var removeRange: ((NSRange) -> Void)?
  var embedRequest: ((Kind, NSRange) -> Void)?
  var insertRich: ((NSRange, WritingAction?, String) -> Void)?
  var insertCommand: ((String, NSRange) -> Void)?
  var attachFileRequest: ((NSRange) -> Void)?
  var recordAudioRequest: ((NSRange) -> Void)?
  var position: (() -> Void)?
  private var pending: Task<Void, Never>?
  #if os(macOS)
    private var panel: SuggestionPanel?
    private var host: NSHostingView<SuggestionMenu>?
  #else
    private var host: UIHostingController<SuggestionMenu>?
  #endif

  func configure<R: Entity>(_ library: Library<R>, id: UUID?) {
    if record != id { dismiss() }
    record = id
    domain = library.kind
    candidates = { [weak library] in library?.inputOptions(excluding: id, references: $0) ?? [] }
    templates = { [weak library] in library?.catalog.groups(.template) ?? [] }
    // Project descriptions have no task row. valid(_:) checks the live editor text.
    guard let id else {
      current = { _ in true }
      return
    }
    current = { [weak library] body in
      guard let row = library?.item(id), !row.trashed else { return false }
      return row.body.utf8.elementsEqual(body.utf8)
    }
    classify = { [weak library] item, _ in
      guard let library, var row = library.item(id), !row.trashed else { return }
      if item.kind == "tag" {
        row.tagIDs = Array(Set((row.tagIDs ?? []) + [item.id])).sorted()
      } else {
        row.collectionID = item.id
        row.clearLegacyGroup()
      }
      library.save(row)
    }
  }

  func dismiss() {
    pending?.cancel()
    pending = nil
    session = nil
    #if os(macOS)
      if let panel {
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
      }
      panel = nil
    #else
      host?.view.removeFromSuperview()
    #endif
    host = nil
  }

  func validate() {
    if let session, !valid(session) { dismiss() }
  }

  private func valid(_ session: Session) -> Bool {
    guard let (body, caret) = selection(), caret == session.caret else { return false }
    return body.utf8.elementsEqual(session.body.utf8)
  }

  func changed() {
    pending?.cancel()
    pending = nil
    guard let (body, caret) = selection(), caret.length == 0, caret.location > 0,
      caret.location <= body.utf16.count else { dismiss(); return }
    let tail = body.utf16.prefix(caret.location).suffix(256)
    // Avoid scanning the document (or the library) for ordinary prose.
    let line = tail.reversed().prefix { $0 != 10 }
    guard let trigger = line.first(where: { [35, 64, 91, 126, 47].contains($0) }) else { dismiss(); return }
    let domain = domain
    if trigger == 47 {
      guard line.drop(while: { $0 != 47 }).dropFirst().allSatisfy({ $0 == 32 || $0 == 9 }),
        !line.prefix(while: { $0 != 47 }).contains(32) else { dismiss(); return }
      let queryUnits = Array(line.prefix(while: { $0 != 47 }).reversed())
      let query = String(decoding: queryUnits, as: UTF16.self).lowercased()
      let basePlan = InputPlan.read(body, domain, "body", [], caret: caret.location)
      let start = basePlan?.start ?? max(0, caret.location - queryUnits.count - 1)
      let length = basePlan?.length ?? (queryUnits.count + 1)
      let merged = augmentSlashCommands(basePlan?.matches ?? [], query: query, domain: domain)
      if merged.isEmpty {
        dismiss()
      } else {
        show(matches: merged, start: start, length: length, body: body, caret: caret)
      }
    } else {
      pending = Task { [weak self] in
        try? await Task.sleep(for: .milliseconds(20))
        guard !Task.isCancelled, let options = self?.candidates(trigger == 64 || trigger == 91) else { return }
        let work = Task.detached(priority: .userInitiated) {
          InputPlan.read(body, domain, "body", options, caret: caret.location)
        }
        let plan = await work.value
        guard !Task.isCancelled else { return }
        if let plan, !plan.matches.isEmpty {
          self?.show(plan, body, caret)
        } else {
          self?.dismiss()
        }
      }
    }
  }

  private func show(_ plan: InputPlan?, _ body: String, _ caret: NSRange) {
    guard let plan, !plan.matches.isEmpty, let start = plan.start, let length = plan.length else { return }
    show(matches: plan.matches, start: start, length: length, body: body, caret: caret)
  }

  private func show(matches: [InputOption], start: Int, length: Int, body: String, caret: NSRange) {
    let matches = record == nil ? matches.filter { item in
      item.kind != "tag" && item.kind != "destination"
        && !(item.kind == "command" && ["file", "audio", "task", "note", "journal", "label"].contains(item.id))
    } : matches
    guard !matches.isEmpty else { return }
    let next = Session(body: body, caret: caret, range: NSRange(location: start, length: length), items: matches)
    guard valid(next) else { return }
    session = next
    position?()
  }

  func handle(_ key: SuggestionKey) -> Bool {
    guard let active = session else { return false }
    guard valid(active) else { dismiss(); return false }
    switch key {
    case .cancel: dismiss()
    case .accept: commit(active.index)
    case .up, .down:
      let count = active.items.count
      session?.index = (active.index + (key == .up ? count - 1 : 1)) % count
      position?()
    }
    return true
  }

  private func commit(_ index: Int) {
    guard let active = session, valid(active),
      active.items.indices.contains(index) else { dismiss(); return }
    let item = active.items[index]
    dismiss()
    if item.kind == "command" {
      if item.id == "task" {
        embedRequest?(.tasks, active.range)
        return
      }
      if item.id == "note" {
        embedRequest?(.notes, active.range)
        return
      }
      if item.id == "journal" {
        embedRequest?(.journal, active.range)
        return
      }
      if item.id == "file" {
        attachFileRequest?(active.range)
        return
      }
      if item.id == "audio" {
        recordAudioRequest?(active.range)
        return
      }
      if item.id == "equation" {
        insertCommand?("formula", active.range)
        return
      }
      if item.id == "footnote" {
        insertCommand?("footnote", active.range)
        return
      }
    }
    if item.kind == "tag" || item.kind == "destination" {
      // Remove trigger text through the editor's semantic transaction so richRuns
      // and embed offsets remain exact, then apply the metadata classification.
      removeRange?(active.range)
      classify(item, active.range)
    } else if let insertRich, let insert = item.insert {
      insertRich(active.range, item.style, insert)
      if item.kind == "command", item.id == "reference" || item.id == "label" { changed() }
    } else if let edit = item.edit(active.body, range: active.range) {
      apply(edit)
      if item.kind == "command", item.id == "reference" || item.id == "label" { changed() }
    }
  }

  #if os(macOS)
    func present(_ view: NSTextView) {
      guard session != nil, let window = view.window, let parent = window.contentView else { return }
      let screen = view.firstRect(forCharacterRange: view.selectedRange(), actualRange: nil)
      let caret = parent.convert(window.convertFromScreen(screen), from: nil)
      guard parent.convert(view.visibleRect, from: view).intersects(caret.insetBy(dx: -1, dy: 0))
      else { dismiss(); return }
      layout(caret, in: parent.bounds, flipped: parent.isFlipped) { menu, frame in
        let windowRect = parent.convert(frame, to: nil)
        let screenRect = window.convertToScreen(windowRect)
        if let panel, let host {
          host.rootView = menu
          panel.setFrame(screenRect, display: true)
          if panel.parent !== window {
            panel.parent?.removeChildWindow(panel)
            window.addChildWindow(panel, ordered: .above)
          }
          panel.orderFront(nil)
        } else {
          let overlay = NSHostingView(rootView: menu)
          overlay.sizingOptions = []
          let floating = SuggestionPanel(
            contentRect: screenRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false)
          floating.isOpaque = false
          floating.backgroundColor = .clear
          floating.hasShadow = true
          floating.level = .popUpMenu
          floating.isReleasedWhenClosed = false
          floating.hidesOnDeactivate = true
          floating.contentView = overlay
          window.addChildWindow(floating, ordered: .above)
          floating.orderFront(nil)
          host = overlay
          panel = floating
        }
      }
    }
  #else
    func present(_ view: UITextView) {
      guard session != nil, let window = view.window, let range = view.selectedTextRange else { return }
      let caret = view.caretRect(for: range.start)
      guard view.bounds.intersects(caret) else { dismiss(); return }
      var bounds = window.safeAreaLayoutGuide.layoutFrame
      let top = window.keyboardLayoutGuide.layoutFrame.minY
      if top > bounds.minY { bounds.size.height = min(bounds.height, top - bounds.minY) }
      layout(view.convert(caret, to: window), in: bounds, flipped: true) { menu, frame in
        if let host { host.rootView = menu; host.view.frame = frame }
        else {
          let overlay = UIHostingController(rootView: menu)
          overlay.view.backgroundColor = .clear
          overlay.view.frame = frame
          window.addSubview(overlay.view)
          host = overlay
        }
      }
    }
  #endif

  private func augmentSlashCommands(_ existing: [InputOption], query: String, domain: Kind) -> [InputOption] {
    var seen = Set(existing.map(\.id))
    var extra: [InputOption] = [
      InputOption(kind: "command", id: "table", name: "Table", domain: domain, insert: "| Heading | Heading |\n| --- | --- |\n|   |   |"),
      InputOption(kind: "command", id: "fence", name: "Code block", domain: domain, insert: "```\n\n```"),
      InputOption(kind: "command", id: "equation", name: "Equation", domain: domain, insert: "$$"),
      InputOption(kind: "command", id: "footnote", name: "Footnote", domain: domain, insert: "[^1]"),
      InputOption(kind: "command", id: "file", name: "Attach file", domain: domain, insert: ""),
      InputOption(kind: "command", id: "audio", name: "Record audio", domain: domain, insert: ""),
    ]
    for template in templates() where !template.body.isEmpty {
      extra.append(
        InputOption(
          kind: "command",
          id: "template:\(template.id)",
          name: "Template: \(template.name)",
          domain: domain,
          insert: template.body))
    }
    let filtered = extra.filter { option in
      guard !seen.contains(option.id) else { return false }
      if query.isEmpty { return true }
      return option.name.lowercased().contains(query) || option.id.lowercased().contains(query)
    }
    for opt in filtered { seen.insert(opt.id) }
    return existing + filtered
  }

  private func layout(_ caret: CGRect, in bounds: CGRect, flipped: Bool,
                      display: (SuggestionMenu, CGRect) -> Void) {
    guard let active = session else { return }
    let area = bounds.insetBy(dx: 8, dy: 8)
    let low = caret.minY - area.minY - 5
    let high = area.maxY - caret.maxY - 5
    let footerHeight: CGFloat = 24
    let desired = CGFloat(min(7, active.items.count)) * SuggestionMenu.rowHeight + 8 + footerHeight
    let height = min(desired, max(low, high))
    guard area.width > 0, height >= SuggestionMenu.rowHeight, area.intersects(caret.insetBy(dx: -1, dy: -1))
    else { dismiss(); return }
    let width = min(area.width, 290)
    let x = max(area.minX, min(caret.minX, area.maxX - width))
    let useHigh = flipped ? high >= height : low < height
    let y = useHigh ? caret.maxY + 5 : caret.minY - height - 5
    let menu = SuggestionMenu(items: active.items, selected: active.index) { [weak self] index in
      guard let self, self.session?.caret == active.caret, self.session?.body == active.body else { return }
      self.commit(index)
    }
    display(menu, CGRect(x: x, y: y, width: width, height: height))
  }
}

#if os(macOS)
  private final class SuggestionPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
  }
#endif

private struct SuggestionMenu: View {
  #if os(macOS)
    static let rowHeight: CGFloat = 34
  #else
    static let rowHeight: CGFloat = 46
  #endif
  let items: [InputOption]
  let selected: Int
  let choose: (Int) -> Void

  var body: some View {
    VStack(spacing: 0) {
      ScrollViewReader { proxy in
        ScrollView {
          VStack(spacing: 0) {
            ForEach(items.indices, id: \.self) { index in
              let item = items[index]
              Button { choose(index) } label: {
                HStack(spacing: 10) {
                  Image(systemName: item.id.hasPrefix("template:") ? "doc.on.doc" : item.symbol)
                    .frame(width: 22)
                    .foregroundStyle(.secondary)
                  Text(item.name).lineLimit(1)
                  Spacer(minLength: 4)
                  if item.kind == "command", !item.id.hasPrefix("template:") {
                    Text("/" + item.id).font(.caption.monospaced()).foregroundStyle(.tertiary)
                  }
                }
                .padding(.horizontal, 10).frame(height: Self.rowHeight).contentShape(Rectangle())
                .background(
                  HaruColors.primaryTone(opacity: index == selected ? 0.08 : 0),
                  in: .rect(cornerRadius: 7))
              }
              .buttonStyle(.plain)
              .haruTooltip(item.name).focusable(false)
              .accessibilityAddTraits(index == selected ? .isSelected : [])
            }
          }
        }
        .onChange(of: selected) { proxy.scrollTo(selected) }
      }
      #if os(macOS)
        Text("↑ ↓ Navigate · ↵ Insert · Esc Close")
          .font(.system(size: 10.5))
          .foregroundStyle(.tertiary)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 10)
          .padding(.vertical, 5)
      #endif
    }
    .padding(4)
    .background(.regularMaterial, in: .rect(cornerRadius: 11))
    .overlay { RoundedRectangle(cornerRadius: 11).stroke(.quaternary) }
    .haruTooltipHost()
  }
}

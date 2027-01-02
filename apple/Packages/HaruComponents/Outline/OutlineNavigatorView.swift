import Combine
import Foundation
#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension Notification.Name {
  static let haruOutlineJumpToOffset = Notification.Name("HaruOutlineJumpToOffset")
}

/// Live V3 Outline Navigator state backed by `EditorSession` (Rust `editorV3` engine)
/// and local-only `VisibilityState` (Org-mode `Folded -> Children -> Subtree` + narrowing).
@MainActor
final class OutlineNavigatorModel: ObservableObject {
  struct Entry: Identifiable, Equatable {
    let id: String
    let level: Int
    let title: String
    let utf16Offset: Int
    let hasChildren: Bool
    let visibility: SectionVisibility
    let isNarrowedRoot: Bool
    let isHiddenByAncestor: Bool
  }

  @Published private(set) var entries: [Entry] = []
  @Published private(set) var narrowedTitle: String?
  @Published private(set) var lastError: String?

  private(set) var session: EditorSession
  private(set) var nativeBlocks: SemanticBlocks?
  private(set) var committedPayload: SemanticDocumentV3?

  private let executor: EditorSession.RustExecutor

  init(
    document: EditorSession.DocumentState,
    executor: @escaping EditorSession.RustExecutor = { haruCommand(input: $0) }
  ) {
    self.executor = executor
    self.session = EditorSession(document: document, executor: executor)
  }

  /// Synchronizes the Rust V3 `EditorSession` from a live note's body/blocks.
  func sync(
    noteID: String, revision: Int64, body: String, richBlocks: SemanticBlocks?,
    document: EditorSession.DocumentState, typed: SemanticDocumentV3? = nil
  ) {
    if document !== session.document {
      session = EditorSession(document: document, executor: executor)
    }
    lastError = nil
    committedPayload = nil
    nativeBlocks = nil
    narrowedTitle = nil
    do {
      try session.synchronizeRecord(
        id: noteID, revision: revision, body: body,
        blocks: richBlocks, typed: typed)
      nativeBlocks = session.document.sourceBlocks
      rebuildEntries()
    } catch {
      lastError = error.localizedDescription
      entries = []
    }
  }

  func cycleVisibility(headingID: String) {
    _ = session.visibility.cycleVisibility(headingID: headingID, outline: session.outline)
    session.rebuildProjection()
    rebuildEntries()
  }

  func cycleGlobalVisibility() {
    session.visibility.cycleGlobalVisibility(outline: session.outline)
    session.rebuildProjection()
    rebuildEntries()
  }

  func toggleNarrow(headingID: String) {
    if session.visibility.narrowedHeadingID == headingID {
      session.visibility.widen()
    } else {
      session.visibility.narrow(to: headingID)
    }
    session.rebuildProjection()
    rebuildEntries()
  }

  func widen() {
    session.visibility.widen()
    session.rebuildProjection()
    rebuildEntries()
  }

  /// Executes an atomic Rust V3 outline transformation (`MoveUp`, `MoveDown`, `Promote`, `Demote`)
  /// and publishes the native projection only after Rust validates the result.
  func applyOutlineCommand(_ opName: String, headingID: String) -> String? {
    lastError = nil
    do {
      guard let original = session.documentJSON, session.projectedRevision == session.revision
      else { throw CocoaError(.coderInvalidValue) }
      let draft = session.draftForNativeInput()
      try draft.install(original, revision: session.revision)
      _ = try draft.applyOutlineCommand([opName: headingID])
      guard let json = draft.documentJSON else { throw CocoaError(.coderReadCorrupt) }
      let typed = try SemanticDocumentV3(validating: json)
      guard nativeBlocks != nil else { throw CocoaError(.coderReadCorrupt) }
      let projection = try typed.nativeProjection(using: executor)
      let result = projection.body
      let nextBlocks = projection.blocks
      try session.publishNativeInput(draft)
      committedPayload = typed
      session.document.recordProjection(body: result, blocks: nextBlocks)
      nativeBlocks = nextBlocks
      rebuildEntries()
      return result
    } catch {
      lastError = error.localizedDescription
      return nil
    }
  }

  private func rebuildEntries() {
    guard let doc = session.documentJSON,
      let nodes = doc["nodes"] as? [[String: Any]]
    else {
      entries = []
      narrowedTitle = nil
      return
    }
    let mask = session.visibility.visibleNodeMask(nodeCount: nodes.count, outline: session.outline)
    var result: [Entry] = []
    result.reserveCapacity(session.outline.count)
    var activeNarrowTitle: String?
    // Jump coordinates address the full native document even when the
    // outline is narrowed and list markers have no semantic text offsets.
    var nativeStarts: [String: Int] = [:]
    var position = 0
    for block in nativeBlocks?.blocks ?? [] {
      nativeStarts[block.id] = position
      position += block.text.utf16.count
    }

    for item in session.outline {
      let idx = item.startNodeIndex
      let title: String
      if idx < nodes.count,
        let content = nodes[idx]["content"] as? [String: Any],
        let text = content["text"] as? String
      {
        title = text.trimmingCharacters(in: .whitespacesAndNewlines)
      } else {
        title = "Untitled section"
      }
      let offset =
        nativeStarts[item.headingID]
        ?? session.projection.nativeOffset(
          for: SemanticTextPoint(nodeID: item.headingID, utf16Offset: 0)
        ) ?? 0
      let isNarrowed = session.visibility.narrowedHeadingID == item.headingID
      if isNarrowed { activeNarrowTitle = title }
      let isVisible = idx < mask.count ? mask[idx] : true

      result.append(
        Entry(
          id: item.headingID,
          level: item.level,
          title: title.isEmpty ? "Untitled section" : title,
          utf16Offset: offset,
          hasChildren: !item.directChildHeadingIDs.isEmpty,
          visibility: session.visibility.state(for: item.headingID),
          isNarrowedRoot: isNarrowed,
          isHiddenByAncestor: !isVisible
        )
      )
    }
    entries = result
    narrowedTitle = activeNarrowTitle
  }
}

private func outlineDisclosureSymbol(for visibility: SectionVisibility) -> String {
  switch visibility {
  case .folded: return "chevron.right"
  case .children: return "chevron.down.circle"
  case .subtree: return "chevron.down"
  }
}

/// Dedicated Haru Editor V3 Outline Navigator sidebar view (V3 Part VI, Sections 22–26).
///
/// Provides Org-mode heading visibility cycling (`Folded -> Children -> Subtree`),
/// section-focused narrowing, click-to-jump navigation, and section-level structural
/// commands (Move Up/Down, Promote, Demote) without exposing ordinary paragraph dragging.
#if os(macOS)
  final class OutlineNavigatorView: NSView {
    private var noteID: String
    private var revision: Int64
    private var bodyText: String
    private var richBlocks: SemanticBlocks?
    private var document: EditorSession.DocumentState
    private var typed: SemanticDocumentV3?
    var onJumpToOffset: ((Int) -> Void)?
    var onApplyBody: ((String, SemanticBlocks?, SemanticDocumentV3?) -> Void)?

    private let model: OutlineNavigatorModel
    private let rootStack = NSStackView()
    private var cancellables = Set<AnyCancellable>()

    init(
      noteID: String, revision: Int64, bodyText: String, richBlocks: SemanticBlocks?,
      document: EditorSession.DocumentState, typed: SemanticDocumentV3?,
      onJumpToOffset: ((Int) -> Void)? = nil,
      onApplyBody: ((String, SemanticBlocks?, SemanticDocumentV3?) -> Void)? = nil
    ) {
      self.noteID = noteID
      self.revision = revision
      self.bodyText = bodyText
      self.richBlocks = richBlocks
      self.document = document
      self.typed = typed
      self.onJumpToOffset = onJumpToOffset
      self.onApplyBody = onApplyBody
      self.model = OutlineNavigatorModel(document: document)
      super.init(frame: .zero)
      setup()
      bind()
      synchronize()
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      rebuild()
    }

    func update(
      noteID: String, revision: Int64, bodyText: String, richBlocks: SemanticBlocks?,
      document: EditorSession.DocumentState, typed: SemanticDocumentV3?
    ) {
      let changed =
        self.noteID != noteID || self.revision != revision || self.bodyText != bodyText
        || self.document !== document
      self.noteID = noteID
      self.revision = revision
      self.bodyText = bodyText
      self.richBlocks = richBlocks
      self.document = document
      self.typed = typed
      if changed { synchronize() } else { rebuild() }
    }

    private func setup() {
      rootStack.orientation = .vertical
      rootStack.alignment = .leading
      rootStack.spacing = 8
      rootStack.translatesAutoresizingMaskIntoConstraints = false
      addSubview(rootStack)
      NSLayoutConstraint.activate([
        rootStack.topAnchor.constraint(equalTo: topAnchor),
        rootStack.leadingAnchor.constraint(equalTo: leadingAnchor),
        rootStack.trailingAnchor.constraint(equalTo: trailingAnchor),
        rootStack.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
    }

    private func bind() {
      model.objectWillChange
        .receive(on: RunLoop.main)
        .sink { [weak self] _ in
          DispatchQueue.main.async { [weak self] in self?.rebuild() }
        }
        .store(in: &cancellables)
    }

    private func synchronize() {
      model.sync(
        noteID: noteID, revision: revision, body: bodyText,
        richBlocks: richBlocks, document: document, typed: typed)
      rebuild()
    }

    private func rebuild() {
      for view in rootStack.arrangedSubviews {
        rootStack.removeArrangedSubview(view)
        view.removeFromSuperview()
      }

      let accent = Kind.notes.tint

      if let narrowed = model.narrowedTitle {
        let banner = NSView()
        banner.wantsLayer = true
        banner.layer?.backgroundColor = accent.withAlphaComponent(0.08).cgColor
        banner.layer?.cornerRadius = 8
        banner.translatesAutoresizingMaskIntoConstraints = false

        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false

        let icon = NSImageView()
        if let img = NSImage(systemSymbolName: "scope", accessibilityDescription: nil) {
          let config = NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)
            .applying(.init(paletteColors: [accent]))
          icon.image = img.withSymbolConfiguration(config)
        }
        let label = NSTextField(labelWithString: "Focused: \(narrowed)")
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.textColor = HaruColors.textPrimary
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let widen = ActionButton(title: "Widen") { [weak self] in self?.model.widen() }
        widen.font = .systemFont(ofSize: 11, weight: .medium)
        widen.contentTintColor = accent

        row.addArrangedSubview(icon)
        row.addArrangedSubview(label)
        row.addArrangedSubview(spacer)
        row.addArrangedSubview(widen)

        banner.addSubview(row)
        NSLayoutConstraint.activate([
          row.topAnchor.constraint(equalTo: banner.topAnchor, constant: 6),
          row.bottomAnchor.constraint(equalTo: banner.bottomAnchor, constant: -6),
          row.leadingAnchor.constraint(equalTo: banner.leadingAnchor, constant: 8),
          row.trailingAnchor.constraint(equalTo: banner.trailingAnchor, constant: -8),
        ])
        rootStack.addArrangedSubview(banner)
        banner.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true
      }

      if model.entries.isEmpty {
        let empty = NSTextField(
          wrappingLabelWithString: "Add Markdown headings (#, ##, ###) to build a document outline.")
        empty.font = .systemFont(ofSize: 11.5)
        empty.textColor = HaruColors.textSecondary
        rootStack.addArrangedSubview(empty)
        empty.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true
      } else {
        let header = NSStackView()
        header.orientation = .horizontal
        header.alignment = .centerY
        header.translatesAutoresizingMaskIntoConstraints = false

        let countLabel = NSTextField(labelWithString: "\(model.entries.count) sections")
        countLabel.font = HaruTypography.sectionCaption
        countLabel.textColor = HaruColors.textSecondary

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let cycle = ActionButton(title: "Cycle visibility") { [weak self] in
          self?.model.cycleGlobalVisibility()
        }
        cycle.font = .systemFont(ofSize: 11)
        cycle.contentTintColor = HaruColors.textSecondary
        if let img = NSImage(
          systemSymbolName: "chevron.up.chevron.down", accessibilityDescription: "Cycle visibility")
        {
          cycle.image = img.withSymbolConfiguration(
            NSImage.SymbolConfiguration(pointSize: 10, weight: .regular))
          cycle.imagePosition = .imageLeading
        }
        cycle.toolTip = "Cycle global outline visibility (Folded / Children / Subtree)"

        header.addArrangedSubview(countLabel)
        header.addArrangedSubview(spacer)
        header.addArrangedSubview(cycle)
        rootStack.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true

        let list = NSStackView()
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 4
        list.translatesAutoresizingMaskIntoConstraints = false

        for entry in model.entries where !entry.isHiddenByAncestor {
          let row = makeOutlineRow(entry, accent: accent)
          list.addArrangedSubview(row)
          row.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
        }
        rootStack.addArrangedSubview(list)
        list.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true
      }

      if let err = model.lastError {
        let errorLabel = NSTextField(wrappingLabelWithString: err)
        errorLabel.font = .systemFont(ofSize: 10.5)
        errorLabel.textColor = HaruColors.validationError
        rootStack.addArrangedSubview(errorLabel)
        errorLabel.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true
      }

      if typed != nil {
        let badge = NSStackView()
        badge.orientation = .horizontal
        badge.alignment = .centerY
        badge.spacing = 4

        let seal = NSImageView()
        if let img = NSImage(systemSymbolName: "checkmark.seal.fill", accessibilityDescription: nil) {
          let config = NSImage.SymbolConfiguration(pointSize: 10, weight: .regular)
            .applying(.init(paletteColors: [HaruColors.textSecondary]))
          seal.image = img.withSymbolConfiguration(config)
        }
        let text = NSTextField(labelWithString: "V3 semantic storage active")
        text.font = .systemFont(ofSize: 10.5)
        text.textColor = HaruColors.textSecondary
        badge.addArrangedSubview(seal)
        badge.addArrangedSubview(text)
        rootStack.addArrangedSubview(badge)
      }
    }

    private func makeOutlineRow(_ entry: OutlineNavigatorModel.Entry, accent: NSColor) -> NSView {
      let container = ContextRowView { [weak self] in self?.buildContextMenu(for: entry) }
      container.wantsLayer = true
      container.layer?.cornerRadius = 6
      container.layer?.backgroundColor =
        (entry.isNarrowedRoot
          ? accent.withAlphaComponent(0.10)
          : HaruColors.primaryTone(opacity: 0.03)
        ).cgColor
      container.translatesAutoresizingMaskIntoConstraints = false

      let hStack = NSStackView()
      hStack.orientation = .horizontal
      hStack.alignment = .centerY
      hStack.spacing = 6
      hStack.translatesAutoresizingMaskIntoConstraints = false

      let disclosure = ActionButton(title: "") { [weak self] in
        self?.model.cycleVisibility(headingID: entry.id)
      }
      if let img = NSImage(
        systemSymbolName: outlineDisclosureSymbol(for: entry.visibility),
        accessibilityDescription: "Toggle visibility")
      {
        let color = entry.visibility == .subtree ? HaruColors.textSecondary : accent
        let config = NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
          .applying(.init(paletteColors: [color]))
        disclosure.image = img.withSymbolConfiguration(config)
      }
      disclosure.imagePosition = .imageOnly
      disclosure.translatesAutoresizingMaskIntoConstraints = false
      disclosure.widthAnchor.constraint(equalToConstant: 14).isActive = true
      disclosure.heightAnchor.constraint(equalToConstant: 14).isActive = true

      let titleButton = ActionButton(title: entry.title) { [weak self] in
        self?.onJumpToOffset?(entry.utf16Offset)
      }
      titleButton.alignment = .left
      titleButton.lineBreakMode = .byTruncatingTail
      let font: NSFont =
        entry.level == 1
        ? .systemFont(ofSize: 12.5, weight: .semibold)
        : entry.level == 2
          ? .systemFont(ofSize: 12.5, weight: .regular)
          : .systemFont(ofSize: 11.5, weight: .regular)
      let color = entry.level <= 2 ? HaruColors.textPrimary : HaruColors.textSecondary
      titleButton.attributedTitle = NSAttributedString(
        string: entry.title,
        attributes: [.font: font, .foregroundColor: color]
      )
      titleButton.setContentHuggingPriority(.defaultLow, for: .horizontal)
      titleButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

      hStack.addArrangedSubview(disclosure)
      hStack.addArrangedSubview(titleButton)

      if entry.isNarrowedRoot {
        let scopeIcon = NSImageView()
        if let img = NSImage(systemSymbolName: "scope", accessibilityDescription: "Focused") {
          let config = NSImage.SymbolConfiguration(pointSize: 10, weight: .regular)
            .applying(.init(paletteColors: [accent]))
          scopeIcon.image = img.withSymbolConfiguration(config)
        }
        hStack.addArrangedSubview(scopeIcon)
      }

      container.addSubview(hStack)
      let indent = 8 + CGFloat(max(0, entry.level - 1)) * 12
      NSLayoutConstraint.activate([
        hStack.topAnchor.constraint(equalTo: container.topAnchor, constant: 4),
        hStack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -4),
        hStack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: indent),
        hStack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -8),
      ])
      return container
    }

    private func buildContextMenu(for entry: OutlineNavigatorModel.Entry) -> NSMenu {
      let menu = NSMenu()
      menu.addItem(
        ClosureMenuItem(
          title: entry.isNarrowedRoot ? "Show full document" : "Focus section (Narrow)"
        ) { [weak self] in
          self?.model.toggleNarrow(headingID: entry.id)
        })
      menu.addItem(.separator())
      let commands: [(String, String)] = [
        ("Move section up", "MoveUp"),
        ("Move section down", "MoveDown"),
        ("Promote section", "Promote"),
        ("Demote section", "Demote"),
      ]
      for (title, op) in commands {
        menu.addItem(
          ClosureMenuItem(title: title) { [weak self] in
            guard let self else { return }
            if let updated = self.model.applyOutlineCommand(op, headingID: entry.id) {
              self.onApplyBody?(updated, self.model.nativeBlocks, self.model.committedPayload)
            }
          })
      }
      return menu
    }

    private final class ActionButton: NSButton {
      private let perform: () -> Void
      init(title: String, perform: @escaping () -> Void) {
        self.perform = perform
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryChange)
        target = self
        action = #selector(clicked)
      }
      required init?(coder: NSCoder) { nil }
      @objc private func clicked() { perform() }
    }

    private final class ContextRowView: NSView {
      private let menuBuilder: () -> NSMenu?
      init(menuBuilder: @escaping () -> NSMenu?) {
        self.menuBuilder = menuBuilder
        super.init(frame: .zero)
      }
      required init?(coder: NSCoder) { nil }
      override var isFlipped: Bool { true }
      override func menu(for event: NSEvent) -> NSMenu? { menuBuilder() }
    }

    private final class ClosureMenuItem: NSMenuItem {
      private let perform: () -> Void
      init(title: String, perform: @escaping () -> Void) {
        self.perform = perform
        super.init(title: title, action: #selector(invoke), keyEquivalent: "")
        target = self
      }
      required init(coder: NSCoder) { fatalError() }
      @objc private func invoke() { perform() }
    }
  }
#else
  final class OutlineNavigatorView: UIView {
    private var noteID: String
    private var revision: Int64
    private var bodyText: String
    private var richBlocks: SemanticBlocks?
    private var document: EditorSession.DocumentState
    private var typed: SemanticDocumentV3?
    var onJumpToOffset: ((Int) -> Void)?
    var onApplyBody: ((String, SemanticBlocks?, SemanticDocumentV3?) -> Void)?

    private let model: OutlineNavigatorModel
    private let rootStack = UIStackView()
    private var cancellables = Set<AnyCancellable>()

    init(
      noteID: String, revision: Int64, bodyText: String, richBlocks: SemanticBlocks?,
      document: EditorSession.DocumentState, typed: SemanticDocumentV3?,
      onJumpToOffset: ((Int) -> Void)? = nil,
      onApplyBody: ((String, SemanticBlocks?, SemanticDocumentV3?) -> Void)? = nil
    ) {
      self.noteID = noteID
      self.revision = revision
      self.bodyText = bodyText
      self.richBlocks = richBlocks
      self.document = document
      self.typed = typed
      self.onJumpToOffset = onJumpToOffset
      self.onApplyBody = onApplyBody
      self.model = OutlineNavigatorModel(document: document)
      super.init(frame: .zero)
      setup()
      bind()
      synchronize()
    }

    required init?(coder: NSCoder) { nil }

    func update(
      noteID: String, revision: Int64, bodyText: String, richBlocks: SemanticBlocks?,
      document: EditorSession.DocumentState, typed: SemanticDocumentV3?
    ) {
      let changed =
        self.noteID != noteID || self.revision != revision || self.bodyText != bodyText
        || self.document !== document
      self.noteID = noteID
      self.revision = revision
      self.bodyText = bodyText
      self.richBlocks = richBlocks
      self.document = document
      self.typed = typed
      if changed { synchronize() } else { rebuild() }
    }

    private func setup() {
      rootStack.axis = .vertical
      rootStack.alignment = .fill
      rootStack.spacing = 8
      rootStack.translatesAutoresizingMaskIntoConstraints = false
      addSubview(rootStack)
      NSLayoutConstraint.activate([
        rootStack.topAnchor.constraint(equalTo: topAnchor),
        rootStack.leadingAnchor.constraint(equalTo: leadingAnchor),
        rootStack.trailingAnchor.constraint(equalTo: trailingAnchor),
        rootStack.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
    }

    private func bind() {
      model.objectWillChange
        .receive(on: RunLoop.main)
        .sink { [weak self] _ in
          DispatchQueue.main.async { [weak self] in self?.rebuild() }
        }
        .store(in: &cancellables)
    }

    private func synchronize() {
      model.sync(
        noteID: noteID, revision: revision, body: bodyText,
        richBlocks: richBlocks, document: document, typed: typed)
      rebuild()
    }

    private func rebuild() {
      for view in rootStack.arrangedSubviews {
        rootStack.removeArrangedSubview(view)
        view.removeFromSuperview()
      }

      let accent = Kind.notes.tint

      if let narrowed = model.narrowedTitle {
        let banner = UIView()
        banner.backgroundColor = accent.withAlphaComponent(0.08)
        banner.layer.cornerRadius = 8

        let row = UIStackView()
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false

        let icon = UIImageView(
          image: UIImage(
            systemName: "scope",
            withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption1)))
        icon.tintColor = accent

        let label = UILabel()
        label.text = "Focused: \(narrowed)"
        label.font = .preferredFont(forTextStyle: .caption1)
        label.textColor = HaruColors.textPrimary
        label.numberOfLines = 1

        let widen = UIButton(
          type: .system,
          primaryAction: UIAction(title: "Widen") { [weak self] _ in self?.model.widen() })
        widen.tintColor = accent
        widen.titleLabel?.font = .preferredFont(forTextStyle: .caption1)
        widen.setContentHuggingPriority(.required, for: .horizontal)

        row.addArrangedSubview(icon)
        row.addArrangedSubview(label)
        row.addArrangedSubview(widen)

        banner.addSubview(row)
        NSLayoutConstraint.activate([
          row.topAnchor.constraint(equalTo: banner.topAnchor, constant: 6),
          row.bottomAnchor.constraint(equalTo: banner.bottomAnchor, constant: -6),
          row.leadingAnchor.constraint(equalTo: banner.leadingAnchor, constant: 8),
          row.trailingAnchor.constraint(equalTo: banner.trailingAnchor, constant: -8),
        ])
        rootStack.addArrangedSubview(banner)
      }

      if model.entries.isEmpty {
        let empty = UILabel()
        empty.text = "Add Markdown headings (#, ##, ###) to build a document outline."
        empty.font = .preferredFont(forTextStyle: .caption1)
        empty.textColor = HaruColors.textSecondary
        empty.numberOfLines = 0
        rootStack.addArrangedSubview(empty)
      } else {
        let header = UIStackView()
        header.axis = .horizontal
        header.alignment = .center

        let countLabel = UILabel()
        countLabel.text = "\(model.entries.count) sections"
        countLabel.font = HaruTypography.sectionCaption
        countLabel.textColor = HaruColors.textSecondary

        let cycle = UIButton(
          type: .system,
          primaryAction: UIAction(
            title: "Cycle visibility",
            image: UIImage(
              systemName: "chevron.up.chevron.down",
              withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption1))
          ) { [weak self] _ in self?.model.cycleGlobalVisibility() })
        cycle.tintColor = HaruColors.textSecondary
        cycle.setContentHuggingPriority(.required, for: .horizontal)

        header.addArrangedSubview(countLabel)
        header.addArrangedSubview(cycle)
        rootStack.addArrangedSubview(header)

        let list = UIStackView()
        list.axis = .vertical
        list.alignment = .fill
        list.spacing = 4
        for entry in model.entries where !entry.isHiddenByAncestor {
          list.addArrangedSubview(makeOutlineRow(entry, accent: accent))
        }
        rootStack.addArrangedSubview(list)
      }

      if let err = model.lastError {
        let errorLabel = UILabel()
        errorLabel.text = err
        errorLabel.font = .preferredFont(forTextStyle: .caption2)
        errorLabel.textColor = HaruColors.validationError
        errorLabel.numberOfLines = 0
        rootStack.addArrangedSubview(errorLabel)
      }

      if typed != nil {
        let badge = UIStackView()
        badge.axis = .horizontal
        badge.alignment = .center
        badge.spacing = 4

        let seal = UIImageView(
          image: UIImage(
            systemName: "checkmark.seal.fill",
            withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption2)))
        seal.tintColor = HaruColors.textSecondary
        seal.setContentHuggingPriority(.required, for: .horizontal)

        let text = UILabel()
        text.text = "V3 semantic storage active"
        text.font = .preferredFont(forTextStyle: .caption2)
        text.textColor = HaruColors.textSecondary

        badge.addArrangedSubview(seal)
        badge.addArrangedSubview(text)
        rootStack.addArrangedSubview(badge)
      }
    }

    private func makeOutlineRow(_ entry: OutlineNavigatorModel.Entry, accent: UIColor) -> UIView {
      let container = ContextRowView(menuBuilder: { [weak self] in
        self?.buildContextMenu(for: entry)
      })
      container.backgroundColor =
        entry.isNarrowedRoot
        ? accent.withAlphaComponent(0.10)
        : HaruColors.primaryTone(opacity: 0.03)
      container.layer.cornerRadius = 6

      let hStack = UIStackView()
      hStack.axis = .horizontal
      hStack.alignment = .center
      hStack.spacing = 6
      hStack.translatesAutoresizingMaskIntoConstraints = false

      let disclosure = UIButton(
        type: .system,
        primaryAction: UIAction(
          image: UIImage(
            systemName: outlineDisclosureSymbol(for: entry.visibility),
            withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption2, scale: .small))
        ) { [weak self] _ in self?.model.cycleVisibility(headingID: entry.id) })
      disclosure.tintColor = entry.visibility == .subtree ? HaruColors.textSecondary : accent
      disclosure.translatesAutoresizingMaskIntoConstraints = false
      disclosure.widthAnchor.constraint(equalToConstant: 24).isActive = true
      disclosure.heightAnchor.constraint(equalToConstant: 24).isActive = true

      let titleButton = UIButton(
        type: .system,
        primaryAction: UIAction(title: entry.title) { [weak self] _ in
          self?.onJumpToOffset?(entry.utf16Offset)
        })
      titleButton.contentHorizontalAlignment = .leading
      titleButton.titleLabel?.numberOfLines = 2
      titleButton.titleLabel?.font =
        entry.level == 1
        ? UIFont.preferredFont(forTextStyle: .callout)
        : entry.level == 2
          ? UIFont.preferredFont(forTextStyle: .callout)
          : UIFont.preferredFont(forTextStyle: .caption1)
      titleButton.setTitleColor(
        entry.level <= 2 ? HaruColors.textPrimary : HaruColors.textSecondary, for: .normal)
      titleButton.setContentHuggingPriority(.defaultLow, for: .horizontal)

      hStack.addArrangedSubview(disclosure)
      hStack.addArrangedSubview(titleButton)

      if entry.isNarrowedRoot {
        let scopeIcon = UIImageView(
          image: UIImage(
            systemName: "scope",
            withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption2)))
        scopeIcon.tintColor = accent
        hStack.addArrangedSubview(scopeIcon)
      }

      container.addSubview(hStack)
      let indent = 8 + CGFloat(max(0, entry.level - 1)) * 12
      NSLayoutConstraint.activate([
        hStack.topAnchor.constraint(equalTo: container.topAnchor, constant: 4),
        hStack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -4),
        hStack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: indent),
        hStack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -8),
      ])
      return container
    }

    private func buildContextMenu(for entry: OutlineNavigatorModel.Entry) -> UIMenu {
      let focusAction = UIAction(
        title: entry.isNarrowedRoot ? "Show full document" : "Focus section (Narrow)"
      ) { [weak self] _ in
        self?.model.toggleNarrow(headingID: entry.id)
      }
      let commands: [(String, String)] = [
        ("Move section up", "MoveUp"),
        ("Move section down", "MoveDown"),
        ("Promote section", "Promote"),
        ("Demote section", "Demote"),
      ]
      let structural = commands.map { title, op in
        UIAction(title: title) { [weak self] _ in
          guard let self else { return }
          if let updated = self.model.applyOutlineCommand(op, headingID: entry.id) {
            self.onApplyBody?(updated, self.model.nativeBlocks, self.model.committedPayload)
          }
        }
      }
      return UIMenu(children: [
        focusAction,
        UIMenu(options: .displayInline, children: structural),
      ])
    }

    private final class ContextRowView: UIView, UIContextMenuInteractionDelegate {
      private let menuBuilder: () -> UIMenu?
      init(menuBuilder: @escaping () -> UIMenu?) {
        self.menuBuilder = menuBuilder
        super.init(frame: .zero)
        addInteraction(UIContextMenuInteraction(delegate: self))
      }
      required init?(coder: NSCoder) { nil }
      func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation location: CGPoint
      ) -> UIContextMenuConfiguration? {
        UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
          self?.menuBuilder()
        }
      }
    }
  }
#endif

private extension SemanticDocumentV3 {
  struct ProjectionRequest: Encodable {
    let action = "editorV3"
    let op = "nativeProjection"
    let doc: SemanticDocumentV3
  }

  struct NativeProjection: Decodable {
    let body: String
    let blocks: SemanticBlocks
  }

  @MainActor
  func nativeProjection(using execute: EditorSession.RustExecutor) throws -> NativeProjection {
    let request = try JSONEncoder().encode(ProjectionRequest(doc: self))
    let response = execute(String(decoding: request, as: UTF8.self))
    let projection = try JSONDecoder().decode(NativeProjection.self, from: Data(response.utf8))
    guard projection.blocks.blocks.map(\.text).joined().utf8.elementsEqual(projection.body.utf8)
    else { throw CocoaError(.coderReadCorrupt) }
    return projection
  }
}

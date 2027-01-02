import UIKit
import Combine

final class PhoneDetail: UIViewController, UIDropInteractionDelegate {
  private let w: AppModel
  let id: UUID
  private let closePane: (() -> Void)?
  private let open: (UUID) -> Void
  private var subscription: AnyCancellable?
  private let column = UIStackView()
  private let content = UIStackView()
  private let document = UIStackView()
  private let scroll = UIScrollView()
  private let pin = UIButton(type: .system)
  private var mounted = false
  private var writing: MobileWriting<Row>?
  #if TASKS
    private let identifier = UIButton(type: .system)
    private var batch: UIView?
  #else
    private let organize = UIButton(type: .system)
    private var expanded = false
    #if NOTES
      private var board: UIViewController?
    #else
      private let date = UIDatePicker()
      private var metadata: UIView?
      private let header = UIStackView()
    #endif
  #endif

  init(w: AppModel, id: UUID, closePane: (() -> Void)? = nil, open: @escaping (UUID) -> Void) {
    self.w = w
    self.id = id
    self.closePane = closePane
    self.open = open
    super.init(nibName: nil, bundle: nil)
  }
  required init?(coder: NSCoder) { nil }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = HaruColors.surfaceBase
    navigationItem.largeTitleDisplayMode = .never
    if let closePane {
      navigationItem.leftBarButtonItem = .phone(String(localized: "Back"), "chevron.backward", action: closePane)
    }
    column.axis = .vertical
    column.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(column)
    scroll.keyboardDismissMode = .interactive
    scroll.alwaysBounceVertical = true
    column.addArrangedSubview(scroll)
    content.axis = .vertical
    content.spacing = 14
    content.isLayoutMarginsRelativeArrangement = true
    content.directionalLayoutMargins = .init(top: 12, leading: 20, bottom: 12, trailing: 20)
    content.translatesAutoresizingMaskIntoConstraints = false
    scroll.addSubview(content)
    document.axis = .vertical
    document.spacing = 18
    let guide = scroll.contentLayoutGuide
    NSLayoutConstraint.activate([
      column.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      column.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      column.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      column.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
      content.topAnchor.constraint(equalTo: guide.topAnchor),
      content.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
      content.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
      content.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
      content.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor)
    ])
    subscription = w.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.refresh() }
    refresh()
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    guard let row = w.item(id) else { return }
    #if JOURNAL
      if w.history && !row.trashed { w.day = row.date }
    #endif
    #if TASKS
      w.prepareTitleEditing()
      TaskSearchWarmup.start()
    #endif
    if w.selected != id { w.selected = id }
    w.refresh()
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    refresh()
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    view.endEditing(true)
  }

  func refresh() {
    guard isViewLoaded else { return }
    guard let row = w.item(id) else {
      view.endEditing(true)
      column.isHidden = true
      var unavailable = UIContentUnavailableConfiguration.empty()
      unavailable.text = String(localized: "Item unavailable")
      unavailable.image = UIImage(systemName: "doc.questionmark")
      contentUnavailableConfiguration = unavailable
      navigationItem.rightBarButtonItems = nil
      return
    }
    column.isHidden = false
    contentUnavailableConfiguration = nil
    toolbar(row)
    #if NOTES
      if row.revision > 0 && !row.trashed && w.showsBoard(id) {
        if board == nil {
          let page = NoteBoard(w: w, id: id, embedded: true)
          addChild(page)
          scroll.isHidden = true
          column.addArrangedSubview(page.view)
          page.didMove(toParent: self)
          board = page
        }
        return
      } else if let board {
        board.willMove(toParent: nil)
        board.view.removeFromSuperview()
        board.removeFromParent()
        self.board = nil
        scroll.isHidden = false
      }
    #endif
    if !mounted { mounted = true; mount(row) }
    let disabled = row.trashed || w.isReadOnly(id)
    if disabled { view.endEditing(true) }
    document.isUserInteractionEnabled = !disabled
    document.alpha = disabled ? 0.6 : 1
    #if TASKS
      let code = w.catalog.identifier(for: row)
      identifier.isHidden = code == nil
      identifier.setTitle(code, for: .normal)
      if w.scope != .trash && w.selecting && !w.selection.isEmpty {
        if batch == nil {
          let bar = BatchBar(w: w)
          column.addArrangedSubview(bar)
          batch = bar
        }
      } else { batch?.removeFromSuperview(); batch = nil }
      if w.scheduleID == id, view.window != nil && presentedViewController == nil {
        w.scheduleID = nil
        showProperties(row)
      }
    #else
      organize.isHidden = !expanded || row.revision == 0
      updateOrganization(row)
    #endif
    #if JOURNAL
      if date.date != row.date { date.setDate(row.date, animated: false) }
      if row.revision > 0 || !row.body.isEmpty || row.hasCustomTitle {
        if metadata == nil {
          let bar = EntryMetadataBar(w: w, row: row)
          header.addArrangedSubview(bar)
          metadata = bar
        }
      } else { metadata?.removeFromSuperview(); metadata = nil }
    #else
      pin.setImage(UIImage(systemName: row.pinned ? "pin.fill" : "pin"), for: .normal)
      pin.accessibilityLabel = row.pinned ? String(localized: "Unpin") : String(localized: "Pin")
    #endif
  }

  private func mount(_ row: Row) {
    content.addArrangedSubview(DocumentRecoveryNotice(library: w, id: id))
    content.addArrangedSubview(document)
    #if JOURNAL
      header.axis = .vertical
      header.spacing = 10
      header.addArrangedSubview(EntryTitleField(w: w, row: row))
      date.datePickerMode = .dateAndTime
      date.preferredDatePickerStyle = .compact
      date.contentHorizontalAlignment = .leading
      date.accessibilityLabel = String(localized: "Entry date and time")
      date.addAction(UIAction { [weak self] _ in
        guard let self else { return }
        let value = date.date
        w.update(id) { $0.date = value }
        w.day = value
      }, for: .valueChanged)
      header.addArrangedSubview(date)
      document.addArrangedSubview(header)
    #else
      #if TASKS
        identifier.titleLabel?.font = .monospacedDigitSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .caption1).pointSize, weight: .regular)
        identifier.tintColor = .secondaryLabel
        identifier.contentHorizontalAlignment = .leading
        identifier.accessibilityLabel = String(localized: "Copy identifier")
        identifier.addAction(UIAction { [weak self] _ in
          guard let self, let current = w.item(id) else { return }
          w.copyIdentifier(current)
        }, for: .touchUpInside)
        document.addArrangedSubview(identifier)
      #endif
      let line = UIStackView()
      line.alignment = .center
      line.spacing = 8
      line.addArrangedSubview(TaskTitleField(w: w, row: row))
      pin.widthAnchor.constraint(equalToConstant: 44).isActive = true
      pin.heightAnchor.constraint(equalToConstant: 44).isActive = true
      pin.addAction(UIAction { [w, id] _ in w.update(id) { $0.pinned.toggle() } }, for: .touchUpInside)
      line.addArrangedSubview(pin)
      document.addArrangedSubview(line)
    #endif
    let editor = MobileWriting(library: w, row: row)
    writing = editor
    document.addArrangedSubview(editor)
    let lineView = UIView()
    lineView.backgroundColor = .separator
    lineView.heightAnchor.constraint(equalToConstant: 1 / max(1, traitCollection.displayScale)).isActive = true
    document.addArrangedSubview(lineView)
    #if TASKS
      document.addArrangedSubview(TaskSubtasksSection(w: w, row: row) { [open] in open($0.id) })
      document.addArrangedSubview(TaskCommentsSection(w: w, row: row))
    #else
      let disclosure = UIButton(type: .system)
      disclosure.contentHorizontalAlignment = .leading
      disclosure.tintColor = .secondaryLabel
      disclosure.setTitle(String(localized: "Organize and link"), for: .normal)
      disclosure.setImage(UIImage(systemName: "chevron.forward"), for: .normal)
      disclosure.addAction(UIAction { [weak self, weak disclosure] _ in
        guard let self else { return }
        expanded.toggle()
        disclosure?.setImage(UIImage(systemName: expanded ? "chevron.down" : "chevron.forward"), for: .normal)
        refresh()
      }, for: .touchUpInside)
      document.addArrangedSubview(disclosure)
      organize.showsMenuAsPrimaryAction = true
      document.addArrangedSubview(organize)
    #endif
  }

  #if TASKS
    private func showProperties(_ row: Row) {
      let page = TaskPropertiesInspector(w: w, row: row)
      page.title = String(localized: "Properties")
      page.navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak page] _ in
        page?.dismiss(animated: true)
      })
      let navigation = UINavigationController(rootViewController: page)
      navigation.sheetPresentationController?.detents = [.medium(), .large()]
      present(navigation, animated: !UIAccessibility.isReduceMotionEnabled)
    }
  #else
    private func updateOrganization(_ row: Row) {
      let w = self.w
      var parts = [String]()
      if let id = row.collectionID { parts.append(w.catalog.label(id)) }
      if let tags = row.tagIDs, !tags.isEmpty { parts.append(tags.map { w.catalog.label($0) }.joined(separator: ", ")) }
      var style = UIButton.Configuration.tinted()
      style.cornerStyle = .capsule
      style.title = parts.isEmpty ? String(localized: "Organize") : parts.joined(separator: " · ")
      style.image = UIImage(systemName: row.collectionID == nil ? "folder" : "folder.fill")
      style.imagePadding = 5
      organize.configuration = style
      var places = [phoneAction(String(localized: "Unfiled"), checked: row.collectionID == nil) { w.assign(row, to: nil) }]
      for group in w.catalog.groups(w.kind.primary) {
        places.append(phoneAction(w.catalog.label(group.id), checked: row.collectionID == group.id) { w.assign(row, to: group.id) })
      }
      places.append(phoneAction(String(localized: "Manage…")) { w.managing = w.kind.primary })
      var tags = w.catalog.groups(.tag).map { tag in
        let action = UIAction(title: tag.name, attributes: .keepsMenuPresented,
          state: row.tagIDs?.contains(tag.id) == true ? .on : .off) { action in
            var values = w.item(row.id)?.tagIDs ?? []
            if values.contains(tag.id) { values.removeAll { $0 == tag.id } } else { values.append(tag.id) }
            w.setTags(values.isEmpty ? nil : values.sorted(), for: row.id)
            action.state = values.contains(tag.id) ? .on : .off
          }
        return action
      }
      tags.append(phoneAction(String(localized: "Manage…")) { w.managing = .tag })
      organize.menu = UIMenu(children: [
        UIMenu(title: w.kind.primary.label, options: .displayInline, children: places),
        UIMenu(title: w.kind.tagPluralTitle, options: .displayInline, children: tags)
      ])
    }
  #endif

  private func toolbar(_ row: Row) {
    let w = self.w
    var buttons = [UIBarButtonItem]()
    #if TASKS
      if w.hasActiveFocus {
        buttons.append(.phone(String(localized: "Manage focus session"), "timer") { w.requestFocus() })
      }
      if row.trashed {
        if let created = row.created {
          let date = UIBarButtonItem(title: created.formatted(date: .abbreviated, time: .omitted), style: .plain, target: nil, action: nil)
          date.isEnabled = false
          buttons.append(date)
        }
        if row.created != nil || row.activity?.isEmpty == false {
          buttons.append(.phone(String(localized: "Task activity"), "clock.arrow.circlepath") { [weak self] in
            self?.present(TaskActivityPopover(w: w, row: row), animated: true)
          })
        }
      } else {
        buttons.append(.phone(String(localized: "Properties"), "slider.horizontal.3") { [weak self] in self?.showProperties(row) })
      }
    #elseif NOTES
      if row.revision > 0 && !row.trashed {
        let toggle = UIButton(type: .system)
        toggle.setTitle(w.showsBoard(id) ? String(localized: "Note") : String(localized: "Whiteboard"), for: .normal)
        toggle.titleLabel?.font = .preferredFont(forTextStyle: .subheadline)
        toggle.addAction(UIAction { _ in w.toggleBoard(row.id) }, for: .touchUpInside)
        navigationItem.titleView = toggle
        buttons.append(.phone(String(localized: "Note details"), "info.circle") { w.inspecting = row })
      } else { navigationItem.titleView = nil }
    #endif
    let references = UIButton(type: .system)
    references.setImage(UIImage(systemName: row.links.isEmpty ? "link" : "link.circle.fill"), for: .normal)
    references.accessibilityLabel = String(localized: "Related items (\(row.links.count))")
    references.accessibilityHint = String(localized: "Drop a Haru item to link it")
    references.addInteraction(UIDropInteraction(delegate: self))
    references.showsMenuAsPrimaryAction = true
    references.menu = referenceMenu(row, anchor: references)
    references.isEnabled = row.revision > 0 && !row.trashed
    buttons.append(UIBarButtonItem(customView: references))
    var actions = phoneNavigation(w, open: open)
    #if TASKS
      let editable = !row.trashed && !w.isReadOnly(row.id)
      actions.append(phoneAction(row.completed == nil ? String(localized: "Complete") : String(localized: "Reopen"), enabled: editable) { w.toggle(row) })
      if editable {
        let handled: Set<String> = [
          String(localized: "Copy identifier"), String(localized: "Copy link"),
          String(localized: "Move to Trash")
        ]
        actions += w.taskMenu(for: row).children.filter { !handled.contains($0.title) }
      }
      actions.append(phoneAction(String(localized: "Copy link"), "link") { w.copyLinks([row]) })
      if w.catalog.identifier(for: row) != nil {
        actions.append(phoneAction(String(localized: "Copy identifier"), "number") { w.copyIdentifier(row) })
        actions.append(phoneAction(String(localized: "Copy identifier with title"), "textformat") {
          w.copyIdentifier(row, withTitle: true)
        })
      }
      if row.revision > 0 && !row.trashed {
        actions.append(phoneAction(String(localized: "View connections"), "arrow.triangle.branch") { [weak self] in
          w.showGraph(row.id)
          self?.close()
        })
      }
      actions.append(phoneAction(String(localized: "Duplicate"), enabled: editable) { w.duplicate(row) })
    #endif
    if row.revision > 0 {
      actions.append(phoneAction(row.trashed ? String(localized: "Restore") : String(localized: "Move to Trash"),
                                 destructive: !row.trashed) { [weak self] in self?.trash() })
    }
    actions.append(phoneAction(String(localized: "Settings"), "gearshape") { w.preferences = true })
    let more = UIBarButtonItem(image: UIImage(systemName: "ellipsis.circle"), menu: UIMenu(children: actions))
    more.accessibilityLabel = String(localized: "Item actions")
    buttons.append(more)
    navigationItem.rightBarButtonItems = buttons.reversed()
  }

  private func referenceMenu(_ row: Row, anchor: UIView) -> UIMenu {
    let w = self.w
    var items: [UIMenuElement] = []
    #if NOTES
      items.append(phoneAction(String(localized: "Whiteboard"), "rectangle.on.rectangle.angled") { w.openBoard(row) })
    #endif
    #if TASKS
      items.append(phoneAction(String(localized: "Show in graph"), "arrow.triangle.branch") { w.showGraph(row.id) })
    #else
      items.append(phoneAction(String(localized: "Show backlinks"), "point.3.connected.trianglepath.dotted") { [weak self] in
        self?.present(UINavigationController(rootViewController: GraphSheet(w: w, focus: row.id, projection: .backlinks)), animated: true)
      })
    #endif
    items.append(phoneAction(String(localized: "Copy link"), "square.and.arrow.up") { [weak self, weak anchor] in
      let share = UIActivityViewController(activityItems: [row.referenceText], applicationActivities: nil)
      share.popoverPresentationController?.sourceView = anchor ?? self?.view
      self?.present(share, animated: true)
    })
    if row.links.isEmpty { items.append(phoneAction(String(localized: "Drop an item here to link it"), enabled: false) {}) }
    for link in row.links {
      let name = link.target.domain.singular.capitalized + " " + link.target.id.uuidString.prefix(8)
      var choices = [phoneAction("Open " + name) {
        if let url = URL(string: link.target.address) { UIApplication.shared.open(url) }
      }]
      if link.relation == .related {
        choices.append(phoneAction("Unlink " + name, "xmark") { _ = w.organize([row], "unlink", name: link.id.uuidString) })
      }
      items.append(UIMenu(options: .displayInline, children: choices))
    }
    return UIMenu(children: items)
  }

  func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
    session.items.count == 1 && session.canLoadObjects(ofClass: NSString.self)
  }
  func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
    UIDropProposal(operation: .copy)
  }
  func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
    session.loadObjects(ofClass: NSString.self) { [weak self] objects in
      guard let self, let row = w.item(id), let text = objects.first as? String else { return }
      _ = w.linkDropped([text], to: row)
    }
  }

  override var keyCommands: [UIKeyCommand]? {
    var commands = [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(close)),
                    UIKeyCommand(input: "\u{8}", modifierFlags: .command, action: #selector(trash))]
    #if TASKS
      commands.append(UIKeyCommand(input: "\r", modifierFlags: .command, action: #selector(complete)))
    #endif
    return commands
  }
  #if TASKS
    @objc private func complete() {
      if let row = w.item(id), !row.trashed, !w.isReadOnly(id) { w.toggle(row) }
    }
  #endif
  @objc private func trash() {
    guard let row = w.item(id), row.revision > 0 else { return }
    w.trash(row)
    if w.item(id)?.trashed != row.trashed { close() }
  }
  @objc private func close() {
    if let closePane { closePane() } else { dismiss(animated: true) }
  }
}

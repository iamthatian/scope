import Combine
import Foundation
#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension EntityRef {
  var address: String { domain.entityURL(id).absoluteString }

  static func parse(_ text: String) -> Self? {
    guard let url = URL(string: text),
      let domain = Kind.allCases.first(where: { $0.scheme == url.scheme }),
      let id = domain.entityID(url)
    else { return nil }
    let ref = Self(domain: domain, id: id)
    return ref.address.caseInsensitiveCompare(text) == .orderedSame ? ref : nil
  }

  static func taskID(_ text: String) -> UUID? {
    guard let ref = parse(text) else { return UUID(uuidString: text) }
    return ref.domain == .tasks ? ref.id : nil
  }
}

extension Library {
  func linkDropped(_ values: [String], to row: Record) -> Bool {
    guard values.count == 1, let target = EntityRef.parse(values[0]),
      let data = try? JSONEncoder().encode(target), !row.trashed, row.revision > 0
    else { return false }
    return organize([row], "link", data: String(decoding: data, as: UTF8.self))
  }
}

#if os(macOS)
  final class References<R: Entity>: NSView {
    private let library: Library<R>
    private var row: R
    private let trigger = NSButton()
    private var popover: NSPopover?
    private var cancellables = Set<AnyCancellable>()

    init(library: Library<R>, row: R) {
      self.library = library
      self.row = row
      super.init(frame: .zero)
      setup()
      bind()
      refresh()
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    func update(row: R) {
      self.row = row
      refresh()
    }

    private func setup() {
      registerForDraggedTypes([.string, .URL])
      trigger.isBordered = false
      trigger.bezelStyle = .regularSquare
      trigger.imagePosition = .imageOnly
      trigger.target = self
      trigger.action = #selector(togglePopover)
      trigger.translatesAutoresizingMaskIntoConstraints = false
      addSubview(trigger)
      NSLayoutConstraint.activate([
        trigger.leadingAnchor.constraint(equalTo: leadingAnchor),
        trigger.trailingAnchor.constraint(equalTo: trailingAnchor),
        trigger.topAnchor.constraint(equalTo: topAnchor),
        trigger.bottomAnchor.constraint(equalTo: bottomAnchor),
        trigger.widthAnchor.constraint(greaterThanOrEqualToConstant: 24),
        trigger.heightAnchor.constraint(greaterThanOrEqualToConstant: 24),
      ])
    }

    private func bind() {
      library.objectWillChange
        .receive(on: RunLoop.main)
        .sink { [weak self] _ in
          DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let latest = self.library.item(self.row.id) { self.row = latest }
            self.refresh()
          }
        }
        .store(in: &cancellables)
    }

    private func refresh() {
      let enabled = row.revision != 0 && !row.trashed
      trigger.isEnabled = enabled
      let symbol = row.links.isEmpty ? "link" : "link.circle.fill"
      let title = String(localized: "Related items (\(row.links.count))")
      trigger.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
      trigger.toolTip = title
      trigger.setAccessibilityLabel(title)
    }

    @objc private func togglePopover() {
      if let popover, popover.isShown {
        popover.performClose(nil)
        return
      }
      let content = ReferencesPopoverController(library: library, row: row) { [weak self] in
        self?.popover?.performClose(nil)
      } presentSheet: { [weak self] controller in
        self?.presentSheet(controller)
      }
      let pop = NSPopover()
      pop.behavior = .transient
      pop.contentViewController = content
      pop.show(relativeTo: trigger.bounds, of: trigger, preferredEdge: .maxY)
      popover = pop
    }

    private func presentSheet(_ controller: NSViewController) {
      guard let hostWindow = window else { return }
      let sheet = NSWindow(contentViewController: controller)
      sheet.isReleasedWhenClosed = false
      if controller.preferredContentSize.width > 0 {
        sheet.setContentSize(controller.preferredContentSize)
      }
      hostWindow.beginSheet(sheet) { _ in }
    }

    private var acceptsDrops: Bool { row.revision > 0 && !row.trashed }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
      acceptsDrops && !extractDropStrings(sender).isEmpty ? .link : []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
      acceptsDrops && !extractDropStrings(sender).isEmpty ? .link : []
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
      acceptsDrops && !extractDropStrings(sender).isEmpty
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
      let values = extractDropStrings(sender)
      return acceptsDrops && library.linkDropped(values, to: row)
    }

    private func extractDropStrings(_ sender: NSDraggingInfo) -> [String] {
      let pb = sender.draggingPasteboard
      if let items = pb.pasteboardItems, !items.isEmpty {
        guard items.count == 1, let item = items.first,
          let type = item.availableType(from: [
            .string, .URL, .init("public.text"), .init("public.plain-text")
          ]),
          let value = item.string(forType: type), !value.isEmpty
        else { return [] }
        return [value]
      }
      if let str = pb.string(forType: .string), !str.isEmpty { return [str] }
      if let url = pb.string(forType: .URL), !url.isEmpty { return [url] }
      return []
    }
  }

  private final class ReferencesPopoverController<R: Entity>: NSViewController {
    private let library: Library<R>
    private let row: R
    private let close: () -> Void
    private let presentSheet: (NSViewController) -> Void

    init(
      library: Library<R>,
      row: R,
      close: @escaping () -> Void,
      presentSheet: @escaping (NSViewController) -> Void
    ) {
      self.library = library
      self.row = row
      self.close = close
      self.presentSheet = presentSheet
      super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
      let stack = NSStackView()
      stack.orientation = .vertical
      stack.alignment = .leading
      stack.spacing = 6
      stack.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
      stack.translatesAutoresizingMaskIntoConstraints = false

      #if NOTES
        stack.addArrangedSubview(
          makeActionRow(title: "Whiteboard", symbol: "rectangle.on.rectangle.angled") {
            [weak self] in
            guard let self else { return }
            self.close()
            if let owner = self.library as? Notebook, let note = owner.item(self.row.id),
              owner.selected == self.row.id
            {
              owner.openBoard(note)
            } else if let owner = self.library as? Notebook {
              self.presentSheet(NoteBoard(w: owner, id: self.row.id))
            }
          })
      #endif

      #if TASKS
        stack.addArrangedSubview(
          makeActionRow(title: "Show in graph", symbol: "arrow.triangle.branch") { [weak self] in
            guard let self else { return }
            self.close()
            (self.library as? TaskList)?.showGraph(self.row.id)
          })
      #else
        stack.addArrangedSubview(
          makeActionRow(title: "Show backlinks", symbol: "point.3.connected.trianglepath.dotted") {
            [weak self] in
            guard let self else { return }
            self.close()
            if let owner = self.library as? AppModel {
              self.presentSheet(GraphSheet(w: owner, focus: self.row.id, projection: .backlinks))
            }
          })
      #endif

      stack.addArrangedSubview(
        makeActionRow(title: "Copy link", symbol: "square.and.arrow.up") { [weak self] in
          guard let self else { return }
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(self.row.referenceText, forType: .string)
          self.close()
        })

      if row.links.isEmpty {
        let empty = NSTextField(labelWithString: "Drop an item here to link it")
        empty.font = HaruTypography.supporting
        empty.textColor = HaruColors.textSecondary
        stack.addArrangedSubview(empty)
      } else {
        for link in row.links {
          let name =
            link.target.domain.singular.capitalized + " " + link.target.id.uuidString.prefix(8)
          let destination = RelationshipRow.Action(
            label: "Open " + name, title: "Open " + name
          ) { [weak self] in
            guard let self else { return }
            self.close()
            self.library.follow(link.target)
          }
          let remove: RelationshipRow.Action? =
            link.relation == .related
            ? RelationshipRow.Action(label: "Unlink " + name, title: "", symbol: "xmark") {
              [weak self] in
              guard let self else { return }
              self.close()
              self.library.organize([self.row], "unlink", name: link.id.uuidString)
            }
            : nil
          let relRow = RelationshipRow(destination: destination, remove: remove)
          stack.addArrangedSubview(relRow)
          relRow.widthAnchor.constraint(equalToConstant: 240).isActive = true
        }
      }

      let root = NSView()
      root.addSubview(stack)
      NSLayoutConstraint.activate([
        stack.topAnchor.constraint(equalTo: root.topAnchor),
        stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
        stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        root.widthAnchor.constraint(greaterThanOrEqualToConstant: 260),
      ])
      view = root
    }

    private func makeActionRow(title: String, symbol: String, perform: @escaping () -> Void)
      -> NSView
    {
      let rel = RelationshipRow(
        destination: .init(label: title, title: title, symbol: symbol, perform: perform))
      rel.widthAnchor.constraint(equalToConstant: 240).isActive = true
      return rel
    }
  }
#else
  final class References<R: Entity>: UIView, UIDropInteractionDelegate {
    private let library: Library<R>
    private var row: R
    private let trigger = UIButton(type: .system)
    private var cancellables = Set<AnyCancellable>()

    init(library: Library<R>, row: R) {
      self.library = library
      self.row = row
      super.init(frame: .zero)
      setup()
      bind()
      refresh()
    }

    required init?(coder: NSCoder) { nil }

    func update(row: R) {
      self.row = row
      refresh()
    }

    private func setup() {
      addInteraction(UIDropInteraction(delegate: self))
      trigger.addTarget(self, action: #selector(presentActions), for: .touchUpInside)
      trigger.translatesAutoresizingMaskIntoConstraints = false
      addSubview(trigger)
      NSLayoutConstraint.activate([
        trigger.leadingAnchor.constraint(equalTo: leadingAnchor),
        trigger.trailingAnchor.constraint(equalTo: trailingAnchor),
        trigger.topAnchor.constraint(equalTo: topAnchor),
        trigger.bottomAnchor.constraint(equalTo: bottomAnchor),
        trigger.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
        trigger.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
      ])
    }

    private func bind() {
      library.objectWillChange
        .receive(on: RunLoop.main)
        .sink { [weak self] _ in
          DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let latest = self.library.item(self.row.id) { self.row = latest }
            self.refresh()
          }
        }
        .store(in: &cancellables)
    }

    private func refresh() {
      let enabled = row.revision != 0 && !row.trashed
      trigger.isEnabled = enabled
      let symbol = row.links.isEmpty ? "link" : "link.circle.fill"
      let title = String(localized: "Related items (\(row.links.count))")
      trigger.setImage(UIImage(systemName: symbol), for: .normal)
      trigger.accessibilityLabel = title
    }

    private var presenter: UIViewController? {
      var responder: UIResponder? = next
      while let current = responder {
        if let vc = current as? UIViewController { return vc }
        responder = current.next
      }
      return nil
    }

    @objc private func presentActions() {
      guard let presenter else { return }
      let sheet = ReferencesPopoverController(library: library, row: row) { [weak presenter] vc in
        presenter?.present(vc, animated: true)
      }
      sheet.modalPresentationStyle = .popover
      if let pop = sheet.popoverPresentationController {
        pop.sourceView = trigger
        pop.sourceRect = trigger.bounds
      }
      presenter.present(sheet, animated: true)
    }

    private var acceptsDrops: Bool { row.revision > 0 && !row.trashed }

    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
      acceptsDrops && session.items.count == 1 && session.canLoadObjects(ofClass: NSString.self)
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession)
      -> UIDropProposal
    {
      UIDropProposal(operation: acceptsDrops && session.items.count == 1 ? .copy : .forbidden)
    }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
      session.loadObjects(ofClass: NSString.self) { [weak self] items in
        guard let self, let text = items.first as? String, self.acceptsDrops else { return }
        DispatchQueue.main.async {
          _ = self.library.linkDropped([text], to: self.row)
        }
      }
    }
  }

  private final class ReferencesPopoverController<R: Entity>: UIViewController {
    private let library: Library<R>
    private let row: R
    private let presentModal: (UIViewController) -> Void

    init(
      library: Library<R>,
      row: R,
      presentModal: @escaping (UIViewController) -> Void
    ) {
      self.library = library
      self.row = row
      self.presentModal = presentModal
      super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
      super.viewDidLoad()
      view.backgroundColor = HaruColors.surfaceBase

      let scroll = UIScrollView()
      scroll.translatesAutoresizingMaskIntoConstraints = false
      let stack = UIStackView()
      stack.axis = .vertical
      stack.alignment = .fill
      stack.spacing = 6
      stack.translatesAutoresizingMaskIntoConstraints = false
      scroll.addSubview(stack)
      view.addSubview(scroll)

      NSLayoutConstraint.activate([
        scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
        scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
        scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
        scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 12),
        stack.bottomAnchor.constraint(
          equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -12),
        stack.leadingAnchor.constraint(
          equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 12),
        stack.trailingAnchor.constraint(
          equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -12),
        stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -24),
      ])

      #if NOTES
        stack.addArrangedSubview(
          RelationshipRow(
            destination: .init(
              label: "Whiteboard", title: "Whiteboard", symbol: "rectangle.on.rectangle.angled"
            ) { [weak self] in
              guard let self else { return }
              self.dismiss(animated: true) {
                if let owner = self.library as? Notebook, let note = owner.item(self.row.id),
                  owner.selected == self.row.id
                {
                  owner.openBoard(note)
                } else if let owner = self.library as? Notebook {
                  let nav = UINavigationController(
                    rootViewController: NoteBoard(w: owner, id: self.row.id))
                  self.presentModal(nav)
                }
              }
            }))
      #endif

      #if TASKS
        stack.addArrangedSubview(
          RelationshipRow(
            destination: .init(
              label: "Show in graph", title: "Show in graph", symbol: "arrow.triangle.branch"
            ) { [weak self] in
              guard let self else { return }
              self.dismiss(animated: true) {
                (self.library as? TaskList)?.showGraph(self.row.id)
              }
            }))
      #else
        stack.addArrangedSubview(
          RelationshipRow(
            destination: .init(
              label: "Show backlinks", title: "Show backlinks",
              symbol: "point.3.connected.trianglepath.dotted"
            ) { [weak self] in
              guard let self else { return }
              self.dismiss(animated: true) {
                if let owner = self.library as? AppModel {
                  let nav = UINavigationController(
                    rootViewController: GraphSheet(
                      w: owner, focus: self.row.id, projection: .backlinks))
                  self.presentModal(nav)
                }
              }
            }))
      #endif

      stack.addArrangedSubview(
        RelationshipRow(
          destination: .init(
            label: "Copy link", title: "Copy link", symbol: "square.and.arrow.up"
          ) { [weak self] in
            guard let self else { return }
            let text = self.row.referenceText
            self.dismiss(animated: true) {
              let share = UIActivityViewController(
                activityItems: [text], applicationActivities: nil)
              self.presentModal(share)
            }
          }))

      if row.links.isEmpty {
        let empty = UILabel()
        empty.text = "Drop an item here to link it"
        empty.font = HaruTypography.supporting
        empty.textColor = HaruColors.textSecondary
        empty.numberOfLines = 0
        stack.addArrangedSubview(empty)
      } else {
        for link in row.links {
          let name =
            link.target.domain.singular.capitalized + " " + link.target.id.uuidString.prefix(8)
          let destination = RelationshipRow.Action(
            label: "Open " + name, title: "Open " + name
          ) { [weak self] in
            guard let self else { return }
            self.dismiss(animated: true) {
              if let url = URL(string: link.target.address) {
                UIApplication.shared.open(url)
              }
            }
          }
          let remove: RelationshipRow.Action? =
            link.relation == .related
            ? RelationshipRow.Action(label: "Unlink " + name, title: "", symbol: "xmark") {
              [weak self] in
              guard let self else { return }
              self.dismiss(animated: true) {
                self.library.organize([self.row], "unlink", name: link.id.uuidString)
              }
            }
            : nil
          stack.addArrangedSubview(RelationshipRow(destination: destination, remove: remove))
        }
      }
      preferredContentSize = CGSize(width: 280, height: 320)
    }
  }
#endif

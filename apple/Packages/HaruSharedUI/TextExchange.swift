import Foundation
import UniformTypeIdentifiers

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension Library {
  /// Ask for the destination before materializing any private content. An
  /// export is a new folder, never a merge into an existing user directory.
  func exportMarkdown(_ rows: [Record], named suggestion: String) async throws -> URL? {
    guard !Privacy.shared.locked, !rows.isEmpty else { return nil }
    let proposed = suggestion.components(
      separatedBy: CharacterSet(charactersIn: "/\\:").union(.controlCharacters)
    ).joined(separator: "-")
    let name = MarkdownBundle.validComponent(proposed) ? proposed : "Haru " + kind.rawValue
    let warning = String(
      localized: "Includes linked files. Anyone with the exported folder can read them.")
    let parent: URL
    let filename: String
    let access: URL
    #if os(macOS)
      let panel = NSSavePanel()
      panel.nameFieldStringValue = name
      panel.canCreateDirectories = true
      panel.message = warning
      guard panel.runModal() == .OK, let url = panel.url else { return nil }
      parent = url.deletingLastPathComponent()
      filename = url.lastPathComponent
      access = url
    #else
      guard let root = presentationController?.viewIfLoaded?.window?.rootViewController else {
        throw CocoaError(.fileWriteUnknown)
      }
      var presenter = root
      while let next = presenter.presentedViewController { presenter = next }
      guard
        let destination = try await MarkdownDestination().choose(
          from: presenter, suggested: name, message: warning)
      else { return nil }
      (parent, filename) = destination
      access = parent
    #endif
    guard !Privacy.shared.locked, !Task.isCancelled else { return nil }
    let bundle = try markdown(rows)
    return try await Task.detached(priority: .userInitiated) {
      let scoped = access.startAccessingSecurityScopedResource()
      defer { if scoped { access.stopAccessingSecurityScopedResource() } }
      return try bundle.writeNewFolder(named: filename, in: parent)
    }.value
  }
}

#if os(iOS)
  /// Files supplies a security-scoped parent. Exporting a copy through a
  /// picker would first require a second, readable copy in the app sandbox.
  @MainActor private final class MarkdownDestination: NSObject, UIDocumentPickerDelegate,
    UIAdaptivePresentationControllerDelegate
  {
    private var selection: CheckedContinuation<URL?, Never>?

    func choose(from presenter: UIViewController, suggested: String, message: String) async throws
      -> (URL, String)?
    {
      guard presenter.viewIfLoaded?.window != nil, !presenter.isBeingDismissed else {
        throw CocoaError(.fileWriteUnknown)
      }
      defer { withExtendedLifetime(self) {} }
      let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
      picker.delegate = self
      picker.presentationController?.delegate = self
      let folder = await withCheckedContinuation { continuation in
        selection = continuation
        presenter.present(picker, animated: true)
      }
      guard let folder, !Privacy.shared.locked, !Task.isCancelled,
        presenter.viewIfLoaded?.window != nil, presenter.presentedViewController == nil
      else { return nil }
      let alert = UIAlertController(
        title: String(localized: "Export Markdown"), message: message, preferredStyle: .alert)
      alert.addTextField { field in
        field.placeholder = String(localized: "Folder name")
        field.text = suggested
        field.autocorrectionType = .no
      }
      return await withCheckedContinuation { continuation in
        alert.addAction(
          UIAlertAction(title: String(localized: "Cancel"), style: .cancel) { _ in
            continuation.resume(returning: nil)
          })
        alert.addAction(
          UIAlertAction(title: String(localized: "Export"), style: .default) { [weak alert] _ in
            continuation.resume(returning: (folder, alert?.textFields?.first?.text ?? ""))
          })
        presenter.present(alert, animated: true)
      }
    }

    private func finish(_ folder: URL?) {
      let pending = selection
      selection = nil
      pending?.resume(returning: folder)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finish(nil) }
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
      finish(nil)
    }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
      controller.presentationController?.delegate = nil
      if let transition = controller.transitionCoordinator, controller.isBeingDismissed,
        transition.animate(alongsideTransition: nil, completion: { _ in self.finish(urls.first) })
      {
        return
      }
      if controller.presentingViewController != nil {
        controller.dismiss(animated: true) { self.finish(urls.first) }
      } else {
        finish(urls.first)
      }
    }
  }
#endif

enum TextExchangeMode {
  case both
  case importing
  case exporting
}

#if os(macOS)
  @MainActor
  final class TextExchange<Record: Entity>: NSViewController {
    typealias Mode = TextExchangeMode

    private let w: Library<Record>
    private let rows: [Record]
    private let mode: Mode
    private let open: (Record) -> Void

    private var destination: UUID?
    private var busy = false { didSet { updateBusyState() } }
    private var destinationIDs: [UUID?] = [nil]

    private let destinationPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let messageLabel = SettingsUI.label(
      "", font: HaruTypography.supporting, color: HaruColors.destructive)
    private var interactiveControls: [NSControl] = []

    init(
      w: Library<Record>,
      rows: [Record],
      mode: Mode = .both,
      open: @escaping (Record) -> Void
    ) {
      self.w = w
      self.rows = rows
      self.mode = mode
      self.open = open
      super.init(nibName: nil, bundle: nil)
      self.title = pageTitle
    }

    required init?(coder: NSCoder) { nil }

    private var pageTitle: String {
      switch mode {
      case .importing: String(localized: "Import data")
      case .exporting: String(localized: "Export data")
      case .both: String(localized: "Import and export")
      }
    }

    override func loadView() {
      let root = SettingsSurfaceView(fill: HaruColors.surfaceBase)
      preferredContentSize = CGSize(width: 500, height: 440)
      root.frame = NSRect(origin: .zero, size: preferredContentSize)

      var sections: [NSView] = []

      if mode != .exporting {
        configureDestinationPopup()
        let chooseFiles = SettingsUI.button(String(localized: "Choose files…")) { [weak self] in
          self?.chooseFiles()
        }
        interactiveControls.append(destinationPopup)
        interactiveControls.append(chooseFiles)

        sections.append(
          SettingsSection(
            title: String(localized: "Import files"),
            content: [
              SettingsRow(title: String(localized: "Destination"), control: destinationPopup),
              SettingsUI.label(
                String(
                  localized:
                    "Import Markdown, text or HTML. Files become separate items unless you choose an existing destination. Up to 32 MiB per batch."
                ),
                font: HaruTypography.supporting,
                color: HaruColors.textSecondary
              ),
              chooseFiles,
            ]
          ))

        if w.kind != .tasks {
          let chooseExport = SettingsUI.button(String(localized: "Choose export…")) { [weak self] in
            self?.chooseMigration()
          }
          interactiveControls.append(chooseExport)
          let sourceNote =
            w.kind == .notes
            ? String(
              localized:
                "Choose Evernote ENEX or a folder or ZIP of Apple Notes, Obsidian or Notion Markdown and HTML exports."
            )
            : String(
              localized:
                "Choose a Day One or Apple Journal ZIP or folder, including its media. For Diarium, export JSON with separate attachments and choose the folder containing both the JSON and media. Dates without time zones in JSON use UTC."
            )
          sections.append(
            SettingsSection(
              title: String(localized: "Import from another app"),
              content: [
                SettingsUI.label(
                  sourceNote, font: HaruTypography.supporting, color: HaruColors.textSecondary),
                SettingsUI.label(
                  String(
                    localized:
                      "Imports create new items. Choose the whole ZIP or export folder for linked media. Keep the original for tags, layout and cross-links. Up to 32 MiB of text and 64 MiB of linked media, with 32 MiB per file."
                  ),
                  font: HaruTypography.supporting,
                  color: HaruColors.textSecondary
                ),
                chooseExport,
              ]
            ))
        }
      }

      if mode != .importing {
        let exportMarkdownButton = SettingsUI.button(
          String(localized: "Export \(rows.count) with attachments…")
        ) { [weak self] in
          guard let self else { return }
          self.busy = true
          Task { await self.exportMarkdown() }
        }
        exportMarkdownButton.isEnabled = !rows.isEmpty
        interactiveControls.append(exportMarkdownButton)

        sections.append(
          SettingsSection(
            title: String(localized: "Markdown"),
            content: [
              SettingsUI.label(
                String(
                  localized:
                    "Includes linked files. Anyone with the exported folder can read them."),
                font: HaruTypography.supporting,
                color: HaruColors.textSecondary
              ),
              exportMarkdownButton,
            ]
          ))

        sections.append(
          SettingsSection(
            title: String(localized: "Print and PDF"),
            content: [PrintExport(rows: rows)]
          ))
      }

      if mode != .both {
        sections.append(ArchiveExchange(library: w, exporting: mode == .exporting))
      }

      messageLabel.isHidden = true
      sections.append(messageLabel)

      let page = SettingsPage(title: pageTitle, content: sections)
      let divider = SettingsDivider()
      let footer = NSView()
      footer.translatesAutoresizingMaskIntoConstraints = false
      let done = SettingsUI.button(String(localized: "Done"), style: .primary) { [weak self] in
        guard let self, !self.busy else { return }
        SettingsUI.dismissSheet(from: self)
      }
      done.keyEquivalent = "\u{1b}"
      interactiveControls.append(done)
      footer.addSubview(done)

      root.addSubview(page)
      root.addSubview(divider)
      root.addSubview(footer)

      NSLayoutConstraint.activate([
        page.topAnchor.constraint(equalTo: root.topAnchor),
        page.leadingAnchor.constraint(equalTo: root.leadingAnchor),
        page.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        divider.topAnchor.constraint(equalTo: page.bottomAnchor),
        divider.leadingAnchor.constraint(equalTo: root.leadingAnchor),
        divider.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        footer.topAnchor.constraint(equalTo: divider.bottomAnchor),
        footer.leadingAnchor.constraint(equalTo: root.leadingAnchor),
        footer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        footer.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        footer.heightAnchor.constraint(equalToConstant: 48),
        done.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -18),
        done.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
      ])

      view = root
    }

    private func configureDestinationPopup() {
      destinationPopup.removeAllItems()
      destinationIDs = [nil]
      destinationPopup.addItem(withTitle: String(localized: "Separate items"))
      for item in w.items where !item.trashed {
        destinationIDs.append(item.id)
        destinationPopup.addItem(withTitle: item.name.isEmpty ? String(localized: "Untitled") : item.name)
      }
      destinationPopup.target = self
      destinationPopup.action = #selector(destinationChanged)
    }

    @objc private func destinationChanged() {
      let idx = destinationPopup.indexOfSelectedItem
      if destinationIDs.indices.contains(idx) {
        destination = destinationIDs[idx]
      }
    }

    private func updateBusyState() {
      for control in interactiveControls {
        control.isEnabled = !busy
      }
    }

    private func chooseFiles() {
      let types: [UTType] = [.plainText, .html, UTType(filenameExtension: "md") ?? .text]
      SettingsUI.pickFiles(
        from: view, types: types, allowsMultiple: destination == nil
      ) { [weak self] result in
        guard let self else { return }
        self.busy = true
        Task {
          defer { self.busy = false }
          do {
            let urls = try result.get()
            let captures = try await Task.detached { try TextCapture.read(urls) }.value
            try self.save(captures)
          } catch {
            self.showMessage(error.localizedDescription)
          }
        }
      }
    }

    private func chooseMigration() {
      let types: [UTType] = [
        .folder, .zip, w.kind == .journal ? .json : UTType(filenameExtension: "enex") ?? .data,
      ]
      SettingsUI.pickFiles(
        from: view, types: types, allowsMultiple: false, canChooseDirectories: true
      ) { [weak self] result in
        guard let self else { return }
        self.busy = true
        let kind = self.w.kind
        Task {
          defer { self.busy = false }
          do {
            guard let url = try result.get().first else { return }
            let batch = try await Task.detached { try TextCapture.migration(url, kind: kind) }.value
            let first = try self.w.captureText(batch)
            SettingsUI.dismissSheet(from: self)
            self.open(first)
          } catch {
            self.showMessage(error.localizedDescription)
          }
        }
      }
    }

    private func exportMarkdown() async {
      defer { busy = false }
      do {
        guard let url = try await w.exportMarkdown(rows, named: "Haru " + w.kind.rawValue) else {
          return
        }
        w.feedback.post(
          .documentExported(title: "\(w.kind.rawValue) exported") {
            NSWorkspace.shared.activateFileViewerSelecting([url])
          })
      } catch {
        showMessage(error.localizedDescription)
      }
    }

    func save(_ batch: [TextCapture]) throws {
      let dest = w.item(destination)
      guard destination == nil || dest != nil else { throw CocoaError(.fileNoSuchFile) }
      let first = try w.captureText(batch, append: dest)
      SettingsUI.dismissSheet(from: self)
      open(first)
    }

    private func showMessage(_ text: String?) {
      messageLabel.stringValue = text ?? ""
      messageLabel.isHidden = (text ?? "").isEmpty
    }
  }
#else
  @MainActor
  final class TextExchange<Record: Entity>: UIViewController {
    typealias Mode = TextExchangeMode

    private let w: Library<Record>
    private let rows: [Record]
    private let mode: Mode
    private let open: (Record) -> Void

    private var destination: UUID?
    private var busy = false {
      didSet {
        isModalInPresentation = busy
        view.isUserInteractionEnabled = !busy
        navigationItem.rightBarButtonItem?.isEnabled = !busy
      }
    }

    private let destinationButton = UIButton(configuration: .tinted())
    private let messageLabel = SettingsUI.label(
      "", font: HaruTypography.supporting, color: HaruColors.destructive)

    init(
      w: Library<Record>,
      rows: [Record],
      mode: Mode = .both,
      open: @escaping (Record) -> Void
    ) {
      self.w = w
      self.rows = rows
      self.mode = mode
      self.open = open
      super.init(nibName: nil, bundle: nil)
      self.title = pageTitle
    }

    required init?(coder: NSCoder) { fatalError("Programmatic text exchange") }

    private var pageTitle: String {
      switch mode {
      case .importing: String(localized: "Import data")
      case .exporting: String(localized: "Export data")
      case .both: String(localized: "Import and export")
      }
    }

    override func viewDidLoad() {
      super.viewDidLoad()
      view.backgroundColor = HaruColors.surfaceBase
      navigationItem.rightBarButtonItem = UIBarButtonItem(
        systemItem: .done,
        primaryAction: UIAction { [weak self] _ in
          guard let self, !self.busy else { return }
          self.dismiss(animated: true)
        }
      )

      let scroll = UIScrollView()
      scroll.translatesAutoresizingMaskIntoConstraints = false
      scroll.alwaysBounceVertical = true
      view.addSubview(scroll)

      let stack = UIStackView()
      stack.axis = .vertical
      stack.alignment = .fill
      stack.spacing = 24
      stack.translatesAutoresizingMaskIntoConstraints = false
      scroll.addSubview(stack)

      if mode != .exporting {
        rebuildDestinationMenu()
        destinationButton.showsMenuAsPrimaryAction = true

        stack.addArrangedSubview(
          SettingsSection(
            title: String(localized: "Import files"),
            content: [
              SettingsRow(title: String(localized: "Destination"), control: destinationButton),
              SettingsUI.label(
                String(
                  localized:
                    "Import Markdown, text or HTML. Files become separate items unless you choose an existing destination. Up to 32 MiB per batch."
                ),
                font: HaruTypography.supporting,
                color: HaruColors.textSecondary
              ),
              SettingsUI.button(String(localized: "Choose files…")) { [weak self] in
                self?.chooseFiles()
              },
            ]
          ))

        if w.kind != .tasks {
          let sourceNote =
            w.kind == .notes
            ? String(
              localized:
                "Choose Evernote ENEX or a folder or ZIP of Apple Notes, Obsidian or Notion Markdown and HTML exports."
            )
            : String(
              localized:
                "Choose a Day One or Apple Journal ZIP or folder, including its media. For Diarium, export JSON with separate attachments and choose the folder containing both the JSON and media. Dates without time zones in JSON use UTC."
            )
          stack.addArrangedSubview(
            SettingsSection(
              title: String(localized: "Import from another app"),
              content: [
                SettingsUI.label(
                  sourceNote, font: HaruTypography.supporting, color: HaruColors.textSecondary),
                SettingsUI.label(
                  String(
                    localized:
                      "Imports create new items. Choose the whole ZIP or export folder for linked media. Keep the original for tags, layout and cross-links. Up to 32 MiB of text and 64 MiB of linked media, with 32 MiB per file."
                  ),
                  font: HaruTypography.supporting,
                  color: HaruColors.textSecondary
                ),
                SettingsUI.button(String(localized: "Choose export…")) { [weak self] in
                  self?.chooseMigration()
                },
              ]
            ))
        }
      }

      if mode != .importing {
        let exportMarkdownButton = SettingsUI.button(
          String(localized: "Export \(rows.count) with attachments…")
        ) { [weak self] in
          guard let self else { return }
          self.busy = true
          Task { await self.exportMarkdown() }
        }
        exportMarkdownButton.isEnabled = !rows.isEmpty

        stack.addArrangedSubview(
          SettingsSection(
            title: String(localized: "Markdown"),
            content: [
              SettingsUI.label(
                String(
                  localized:
                    "Includes linked files. Anyone with the exported folder can read them."),
                font: HaruTypography.supporting,
                color: HaruColors.textSecondary
              ),
              exportMarkdownButton,
            ]
          ))

        stack.addArrangedSubview(
          SettingsSection(
            title: String(localized: "Print and PDF"),
            content: [PrintExport(rows: rows)]
          ))
      }

      if mode != .both {
        stack.addArrangedSubview(ArchiveExchange(library: w, exporting: mode == .exporting))
      }

      messageLabel.isHidden = true
      stack.addArrangedSubview(messageLabel)

      NSLayoutConstraint.activate([
        scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
        scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
        scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 20),
        stack.leadingAnchor.constraint(
          equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 20),
        stack.trailingAnchor.constraint(
          equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -20),
        stack.bottomAnchor.constraint(
          equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
        stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -40),
      ])
    }

    private func rebuildDestinationMenu() {
      var actions: [UIAction] = [
        UIAction(
          title: String(localized: "Separate items"),
          image: UIImage(systemName: "doc.on.doc"),
          state: destination == nil ? .on : .off
        ) { [weak self] _ in
          self?.destination = nil
          self?.rebuildDestinationMenu()
        }
      ]
      for item in w.items where !item.trashed {
        let name = item.name.isEmpty ? String(localized: "Untitled") : item.name
        actions.append(
          UIAction(title: name, state: destination == item.id ? .on : .off) { [weak self] _ in
            self?.destination = item.id
            self?.rebuildDestinationMenu()
          })
      }
      destinationButton.menu = UIMenu(children: actions)
      let currentTitle =
        destination.flatMap { id in w.item(id)?.name } ?? String(localized: "Separate items")
      var config = destinationButton.configuration ?? .tinted()
      config.title = currentTitle.isEmpty ? String(localized: "Untitled") : currentTitle
      destinationButton.configuration = config
    }

    private func chooseFiles() {
      let types: [UTType] = [.plainText, .html, UTType(filenameExtension: "md") ?? .text]
      SettingsUI.pickFiles(from: view, types: types, allowsMultiple: destination == nil) {
        [weak self] result in
        guard let self else { return }
        self.busy = true
        Task {
          defer { self.busy = false }
          do {
            let urls = try result.get()
            let captures = try await Task.detached { try TextCapture.read(urls) }.value
            try self.save(captures)
          } catch {
            self.showMessage(error.localizedDescription)
          }
        }
      }
    }

    private func chooseMigration() {
      let types: [UTType] = [
        .folder, .zip, w.kind == .journal ? .json : UTType(filenameExtension: "enex") ?? .data,
      ]
      SettingsUI.pickFiles(from: view, types: types, allowsMultiple: false) { [weak self] result in
        guard let self else { return }
        self.busy = true
        let kind = self.w.kind
        Task {
          defer { self.busy = false }
          do {
            guard let url = try result.get().first else { return }
            let batch = try await Task.detached { try TextCapture.migration(url, kind: kind) }.value
            let first = try self.w.captureText(batch)
            self.dismiss(animated: true)
            self.open(first)
          } catch {
            self.showMessage(error.localizedDescription)
          }
        }
      }
    }

    private func exportMarkdown() async {
      defer { busy = false }
      do {
        guard let _ = try await w.exportMarkdown(rows, named: "Haru " + w.kind.rawValue) else {
          return
        }
        w.feedback.post(.documentExported(title: "\(w.kind.rawValue) exported"))
      } catch {
        showMessage(error.localizedDescription)
      }
    }

    func save(_ batch: [TextCapture]) throws {
      let dest = w.item(destination)
      guard destination == nil || dest != nil else { throw CocoaError(.fileNoSuchFile) }
      let first = try w.captureText(batch, append: dest)
      dismiss(animated: true)
      open(first)
    }

    private func showMessage(_ text: String?) {
      messageLabel.text = text
      messageLabel.isHidden = (text ?? "").isEmpty
    }
  }
#endif

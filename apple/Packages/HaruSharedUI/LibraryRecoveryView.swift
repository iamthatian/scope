import Combine
import Foundation
import UniformTypeIdentifiers

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

// MARK: - Structured Recovery Model

private struct RecoverySnapshot {
  let title: String?
  let body: String
  let modified: Date?
  let collectionID: String?

  init?(jsonString: String?) {
    guard let jsonString,
      let obj = try? JSONSerialization.jsonObject(with: Data(jsonString.utf8)) as? [String: Any]
    else { return nil }
    let rawTitle = (obj["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
    self.title = (rawTitle?.isEmpty == false) ? rawTitle : nil
    self.body = (obj["body"] as? String) ?? ""
    if let mod = obj["modified"] as? Double {
      self.modified = Date(timeIntervalSinceReferenceDate: mod)
    } else if let mod = obj["modified"] as? Int {
      self.modified = Date(timeIntervalSinceReferenceDate: Double(mod))
    } else {
      self.modified = nil
    }
    self.collectionID =
      (obj["collectionID"] as? String)
      ?? (obj["project"] as? String)
      ?? (obj["folder"] as? String)
  }
}

private struct RecoveryTicket: Decodable, Identifiable {
  let ticket: Int64
  let entity: String?
  let revision: Int64?
  let reason: String
  let reasonCode: String?
  let state: String?
  let original: String?
  let current: String?
  let readable: Bool
  let hasLocalVersion: Bool?
  let hasHistoryVersion: Bool?

  var id: Int64 { ticket }

  var localSnapshot: RecoverySnapshot? { RecoverySnapshot(jsonString: original) }
  var historySnapshot: RecoverySnapshot? { readable ? RecoverySnapshot(jsonString: current) : nil }

  func displayTitle(domain: Kind) -> String {
    if let t = localSnapshot?.title ?? historySnapshot?.title, !t.isEmpty { return t }
    return "Untitled \(domain.singular)"
  }

  var modifiedDate: Date? {
    localSnapshot?.modified ?? historySnapshot?.modified
  }

  var statusBadge: String {
    switch reasonCode {
    case "requiresNewerClient": String(localized: "Update required")
    case "unsupportedLegacyFormat": String(localized: "Older format")
    case "divergentContent": String(localized: "Review required")
    default: readable ? String(localized: "Review required") : String(localized: "Recovery available")
    }
  }

  var headline: String {
    switch reasonCode {
    case "requiresNewerClient":
      return String(localized: "Update required")
    case "unsupportedLegacyFormat":
      return String(localized: "Older document format")
    case "divergentContent":
      return String(localized: "Two versions are available")
    default:
      return readable
        ? String(localized: "Two versions are available")
        : String(localized: "History could not be verified")
    }
  }

  var explanation: String {
    switch reasonCode {
    case "requiresNewerClient":
      return String(
        localized:
          "This document was edited with a newer version of Haru. Update the app before editing it here."
      )
    case "unsupportedLegacyFormat":
      return String(
        localized:
          "This document uses an older format. Try automatic recovery or review its saved content."
      )
    case "divergentContent":
      return String(
        localized:
          "Your saved content differs from the last verified version. Review both before continuing."
      )
    default:
      return readable
        ? String(
          localized:
            "Your saved content differs from the last verified version. Review both before continuing."
        )
        : String(
          localized:
            "Haru couldn’t verify this document’s sync history. The original record remains preserved on disk."
        )
    }
  }
}

private func recoveryUnifiedDiff(from oldText: String, to newText: String) -> String {
  let oldLines = oldText.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
  let newLines = newText.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
  let diff = newLines.difference(from: oldLines)
  if diff.isEmpty { return "" }
  var out = [String]()
  for change in diff {
    switch change {
    case .remove(_, let line, _): out.append("- " + line)
    case .insert(_, let line, _): out.append("+ " + line)
    }
  }
  return out.joined(separator: "\n")
}

// MARK: - Document Recovery Notices & Workspace (macOS)

#if os(macOS)
  @MainActor
  final class DocumentRecoveryNotice<Record: Entity>: NSStackView {
    private let library: Library<Record>
    private let id: UUID
    private var cancellables = Set<AnyCancellable>()
    private var renderedDraftBodies: [String]?
    private var renderedStatusKey: Int?
    private var rendered = false

    init(library: Library<Record>, id: UUID) {
      self.library = library
      self.id = id
      super.init(frame: .zero)
      orientation = .vertical
      alignment = .leading
      spacing = 8

      library.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
        self?.rebuild()
      }.store(in: &cancellables)
      if let source = library.sourceLibrary, source !== library {
        source.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
          self?.rebuild()
        }.store(in: &cancellables)
      }
      rebuild()
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize {
      if arrangedSubviews.isEmpty {
        return NSSize(width: NSView.noIntrinsicMetric, height: 0)
      }
      return super.intrinsicContentSize
    }

    private func rebuild() {
      let source = library.sourceLibrary ?? library
      let drafts = source.conflictingEditorDrafts(for: id)
      let status = library.recoveryStatus(for: id)
      let draftBodies = drafts.map(\.body)
      let statusKey = status == .libraryReadOnly ? 1 : status.isReadOnly ? 2 : 0
      guard !rendered || draftBodies != renderedDraftBodies || statusKey != renderedStatusKey
      else { return }
      rendered = true
      renderedDraftBodies = draftBodies
      renderedStatusKey = statusKey

      for view in arrangedSubviews {
        removeArrangedSubview(view)
        view.removeFromSuperview()
      }

      if !drafts.isEmpty {
        let card = makeNoticeCard(
          icon: nil,
          text: String(localized: "Unsaved edits are available only for this session."),
          buttonTitle: String(localized: "Review drafts…")
        ) { [weak self] in
          guard let self else { return }
          SettingsUI.presentSheet(EditorDraftReviewController(drafts: drafts), from: self)
        }
        addArrangedSubview(card)
        card.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
      }
      if status.isReadOnly {
        let text =
          status == .libraryReadOnly
          ? String(localized: "This library is temporarily read-only.")
          : String(localized: "This \(Record.domain.singular) is temporarily read-only.")
        let card = makeNoticeCard(
          icon: "exclamationmark.triangle",
          text: text,
          buttonTitle: String(localized: "Review…")
        ) { [weak self] in
          guard let self else { return }
          self.library.openRecovery(focus: self.id)
        }
        addArrangedSubview(card)
        card.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
      }

      isHidden = arrangedSubviews.isEmpty
      invalidateIntrinsicContentSize()
      superview?.needsLayout = true
    }

    private func makeNoticeCard(
      icon: String?,
      text: String,
      buttonTitle: String,
      action: @escaping () -> Void
    ) -> NSView {
      let card = SettingsSurfaceView(
        fill: ToastStyle.noticeBackground,
        border: HaruColors.divider,
        cornerRadius: 10
      )
      card.translatesAutoresizingMaskIntoConstraints = false

      let row = NSStackView()
      row.orientation = .horizontal
      row.alignment = .centerY
      row.spacing = 10
      row.edgeInsets = NSEdgeInsets(top: 9, left: 12, bottom: 9, right: 12)
      row.translatesAutoresizingMaskIntoConstraints = false

      if let icon {
        let imageView = NSImageView()
        imageView.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
        imageView.contentTintColor = HaruColors.statusWaiting
        row.addArrangedSubview(imageView)
      }

      let label = SettingsUI.label(
        text, font: HaruTypography.input, color: HaruColors.textSecondary)
      let spacer = NSView()
      spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
      let button = SettingsUI.button(buttonTitle, action: action)
      button.controlSize = .small
      button.setContentHuggingPriority(.required, for: .horizontal)

      row.addArrangedSubview(label)
      row.addArrangedSubview(spacer)
      row.addArrangedSubview(button)

      card.addSubview(row)
      NSLayoutConstraint.activate([
        row.topAnchor.constraint(equalTo: card.topAnchor),
        row.leadingAnchor.constraint(equalTo: card.leadingAnchor),
        row.trailingAnchor.constraint(equalTo: card.trailingAnchor),
        row.bottomAnchor.constraint(equalTo: card.bottomAnchor),
      ])
      return card
    }
  }

  @MainActor
  private final class EditorDraftReviewController: NSViewController {
    private let drafts: [EditorProjection.Publication]

    init(drafts: [EditorProjection.Publication]) {
      self.drafts = drafts
      super.init(nibName: nil, bundle: nil)
      self.title = String(localized: "Unsaved drafts")
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
      let root = SettingsSurfaceView(fill: HaruColors.surfaceBase)
      preferredContentSize = CGSize(width: 520, height: 440)
      root.frame = NSRect(origin: .zero, size: preferredContentSize)

      var items: [NSView] = [
        SettingsUI.label(
          String(
            localized:
              "This document changed while you were typing. Select and copy any text you want to keep before this session ends. Reviewing drafts leaves the document unchanged."
          ),
          font: HaruTypography.input,
          color: HaruColors.textSecondary
        )
      ]

      for index in drafts.indices.reversed() {
        items.append(SettingsDivider())
        items.append(
          SettingsUI.label(
            String(localized: "Draft \(index + 1)"),
            font: .systemFont(ofSize: 13, weight: .semibold),
            color: HaruColors.textPrimary,
            wrapping: false
          ))
        let body = drafts[index].body
        items.append(
          SettingsUI.label(
            body.isEmpty ? String(localized: "No body text.") : body,
            font: HaruTypography.input,
            color: body.isEmpty ? HaruColors.textSecondary : HaruColors.textPrimary,
            wrapping: true,
            selectable: !body.isEmpty
          ))
      }

      let sheet = SettingsSheet(
        title: String(localized: "Unsaved drafts"),
        size: CGSize(width: 520, height: 440),
        content: items
      )
      addChild(sheet)
      sheet.view.translatesAutoresizingMaskIntoConstraints = false
      root.addSubview(sheet.view)
      NSLayoutConstraint.activate([
        sheet.view.topAnchor.constraint(equalTo: root.topAnchor),
        sheet.view.leadingAnchor.constraint(equalTo: root.leadingAnchor),
        sheet.view.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        sheet.view.bottomAnchor.constraint(equalTo: root.bottomAnchor),
      ])
      view = root
    }
  }

  @MainActor
  final class LibraryRecoveryView<Record: Entity>: NSViewController, NSTextFieldDelegate {
    private let library: Library<Record>
    private let initialEntityID: UUID?

    private var entries = [RecoveryTicket]()
    private var selectedTicket: Int64?
    private var comparing = false
    private var showingBackupRestore = false
    private var backupFiles = [URL]()
    private var message: String?
    private var encryptedBackup: Data?
    private weak var restoreBackupButton: NSButton?
    private var lastHasDrafts: Bool

    private let subtitleLabel = SettingsUI.label(
      "", font: HaruTypography.supporting, color: HaruColors.textSecondary)
    private lazy var retryButton = SettingsUI.button(String(localized: "Retry automatic recovery")) {
      [weak self] in
      self?.perform("retry")
    }
    private let bodyContainer = NSView()
    private let footerMessageLabel = SettingsUI.label(
      "", font: HaruTypography.supporting, color: HaruColors.textSecondary, wrapping: false)
    private lazy var toggleBackupButton = SettingsUI.button("") { [weak self] in
      guard let self else { return }
      self.showingBackupRestore.toggle()
      self.rebuildBody()
    }
    private let recoveryCodeField = NSSecureTextField()
    private var cancellables = Set<AnyCancellable>()

    init(library: Library<Record>, initialEntityID: UUID? = nil) {
      self.library = library
      self.initialEntityID = initialEntityID
      self.lastHasDrafts = library.hasDrafts
      super.init(nibName: nil, bundle: nil)
      self.title = String(localized: "Library Recovery")
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidDisappear() {
      super.viewDidDisappear()
      recoveryCodeField.stringValue = ""
      encryptedBackup = nil
      restoreBackupButton = nil
    }

    private var selectedEntry: RecoveryTicket? {
      entries.first { $0.ticket == selectedTicket } ?? entries.first
    }

    override func loadView() {
      let root = SettingsSurfaceView(fill: HaruColors.surfaceBase)
      preferredContentSize = CGSize(width: 740, height: 540)
      root.frame = NSRect(origin: .zero, size: preferredContentSize)

      recoveryCodeField.placeholderString = String(localized: "Original device recovery key")
      recoveryCodeField.setAccessibilityLabel(String(localized: "Original device recovery key"))
      recoveryCodeField.delegate = self
      recoveryCodeField.translatesAutoresizingMaskIntoConstraints = false

      // Header bar
      let header = NSStackView()
      header.orientation = .horizontal
      header.alignment = .centerY
      header.spacing = 12
      header.edgeInsets = NSEdgeInsets(top: 14, left: 18, bottom: 14, right: 18)
      header.translatesAutoresizingMaskIntoConstraints = false

      let titleStack = NSStackView()
      titleStack.orientation = .vertical
      titleStack.alignment = .leading
      titleStack.spacing = 2
      titleStack.addArrangedSubview(
        SettingsUI.label(
          String(localized: "Library Recovery"),
          font: .systemFont(ofSize: 15, weight: .semibold),
          color: HaruColors.textPrimary,
          wrapping: false
        ))
      titleStack.addArrangedSubview(subtitleLabel)

      let headerSpacer = NSView()
      headerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
      retryButton.controlSize = .small
      header.addArrangedSubview(titleStack)
      header.addArrangedSubview(headerSpacer)
      header.addArrangedSubview(retryButton)

      let topDivider = SettingsDivider()
      bodyContainer.translatesAutoresizingMaskIntoConstraints = false
      let bottomDivider = SettingsDivider()

      // Footer bar
      let footer = NSStackView()
      footer.orientation = .horizontal
      footer.alignment = .centerY
      footer.spacing = 10
      footer.edgeInsets = NSEdgeInsets(top: 12, left: 18, bottom: 12, right: 18)
      footer.translatesAutoresizingMaskIntoConstraints = false

      let exportDiagButton = SettingsUI.button(String(localized: "Export diagnostic archive…")) {
        [weak self] in
        self?.exportDiagnostics()
      }
      exportDiagButton.controlSize = .small
      toggleBackupButton.controlSize = .small
      footerMessageLabel.lineBreakMode = .byTruncatingTail

      let footerSpacer = NSView()
      footerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
      let doneButton = SettingsUI.button(String(localized: "Done"), style: .primary) { [weak self] in
        guard let self else { return }
        SettingsUI.dismissSheet(from: self)
      }
      doneButton.controlSize = .small
      doneButton.keyEquivalent = "\r"

      footer.addArrangedSubview(exportDiagButton)
      footer.addArrangedSubview(toggleBackupButton)
      footer.addArrangedSubview(footerMessageLabel)
      footer.addArrangedSubview(footerSpacer)
      footer.addArrangedSubview(doneButton)

      root.addSubview(header)
      root.addSubview(topDivider)
      root.addSubview(bodyContainer)
      root.addSubview(bottomDivider)
      root.addSubview(footer)

      NSLayoutConstraint.activate([
        header.topAnchor.constraint(equalTo: root.topAnchor),
        header.leadingAnchor.constraint(equalTo: root.leadingAnchor),
        header.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        topDivider.topAnchor.constraint(equalTo: header.bottomAnchor),
        topDivider.leadingAnchor.constraint(equalTo: root.leadingAnchor),
        topDivider.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        bodyContainer.topAnchor.constraint(equalTo: topDivider.bottomAnchor),
        bodyContainer.leadingAnchor.constraint(equalTo: root.leadingAnchor),
        bodyContainer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        bottomDivider.topAnchor.constraint(equalTo: bodyContainer.bottomAnchor),
        bottomDivider.leadingAnchor.constraint(equalTo: root.leadingAnchor),
        bottomDivider.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        footer.topAnchor.constraint(equalTo: bottomDivider.bottomAnchor),
        footer.leadingAnchor.constraint(equalTo: root.leadingAnchor),
        footer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        footer.bottomAnchor.constraint(equalTo: root.bottomAnchor),
      ])

      NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in
          guard let self else { return }
          self.recoveryCodeField.stringValue = ""
          self.updateRestoreActionState()
        }
        .store(in: &cancellables)

      library.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
        guard let self, self.lastHasDrafts != self.library.hasDrafts else { return }
        self.rebuildBody()
      }.store(in: &cancellables)

      view = root
      load()
    }

    func controlTextDidChange(_ obj: Notification) {
      updateRestoreActionState()
    }

    private func updateRestoreActionState() {
      restoreBackupButton?.isEnabled =
        !library.hasDrafts && !recoveryCodeField.stringValue.isEmpty
    }

    private var subtitleText: String {
      if library.restoredCopy {
        return String(
          localized: "Viewing a restored local backup. Your original library is unchanged.")
      }
      if library.recoveryOnly {
        return String(
          localized: "Haru couldn’t finish updating the library. Editing and sync are paused.")
      }
      if entries.isEmpty {
        return String(localized: "Your library is healthy. No documents need attention.")
      }
      let noun = entries.count == 1 ? "item needs" : "items need"
      return "\(entries.count) \(noun) attention. The rest of your library is available."
    }

    private func rebuildBody() {
      restoreBackupButton = nil
      lastHasDrafts = library.hasDrafts
      subtitleLabel.stringValue = subtitleText
      retryButton.isEnabled = !library.hasDrafts
      toggleBackupButton.isHidden = library.restoredCopy
      toggleBackupButton.title =
        showingBackupRestore
        ? String(localized: "Hide backups") : String(localized: "Restore backup…")
      footerMessageLabel.stringValue = message ?? ""
      footerMessageLabel.isHidden = (message ?? "").isEmpty

      for subview in bodyContainer.subviews { subview.removeFromSuperview() }

      if library.restoredCopy || library.recoveryOnly || entries.isEmpty {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let doc = SettingsFlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 16
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let banner = makeLibraryLevelBanner()
        stack.addArrangedSubview(banner)
        banner.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true

        if showingBackupRestore && !library.restoredCopy {
          let backupView = makeBackupRestoreSection()
          stack.addArrangedSubview(backupView)
          backupView.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
        }

        doc.addSubview(stack)
        scroll.documentView = doc
        bodyContainer.addSubview(scroll)

        NSLayoutConstraint.activate([
          scroll.topAnchor.constraint(equalTo: bodyContainer.topAnchor),
          scroll.leadingAnchor.constraint(equalTo: bodyContainer.leadingAnchor),
          scroll.trailingAnchor.constraint(equalTo: bodyContainer.trailingAnchor),
          scroll.bottomAnchor.constraint(equalTo: bodyContainer.bottomAnchor),
          doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
          doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
          doc.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
          doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
          stack.topAnchor.constraint(equalTo: doc.topAnchor),
          stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
          stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
          stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
        ])
      } else {
        let sidebar = makeMasterList()
        let divider = SettingsSurfaceView(fill: HaruColors.divider)
        divider.translatesAutoresizingMaskIntoConstraints = false
        let detail = selectedEntry.map { makeDetailView(for: $0) } ?? makeEmptySelectionView()

        bodyContainer.addSubview(sidebar)
        bodyContainer.addSubview(divider)
        bodyContainer.addSubview(detail)

        NSLayoutConstraint.activate([
          sidebar.topAnchor.constraint(equalTo: bodyContainer.topAnchor),
          sidebar.leadingAnchor.constraint(equalTo: bodyContainer.leadingAnchor),
          sidebar.bottomAnchor.constraint(equalTo: bodyContainer.bottomAnchor),
          sidebar.widthAnchor.constraint(equalToConstant: 240),
          divider.topAnchor.constraint(equalTo: bodyContainer.topAnchor),
          divider.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
          divider.bottomAnchor.constraint(equalTo: bodyContainer.bottomAnchor),
          divider.widthAnchor.constraint(equalToConstant: 1),
          detail.topAnchor.constraint(equalTo: bodyContainer.topAnchor),
          detail.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
          detail.trailingAnchor.constraint(equalTo: bodyContainer.trailingAnchor),
          detail.bottomAnchor.constraint(equalTo: bodyContainer.bottomAnchor),
        ])
      }
    }

    private func makeMasterList() -> NSView {
      let scroll = NSScrollView()
      scroll.drawsBackground = true
      scroll.backgroundColor = HaruColors.surfaceSidebar
      scroll.hasVerticalScroller = true
      scroll.translatesAutoresizingMaskIntoConstraints = false

      let doc = SettingsFlippedView()
      doc.translatesAutoresizingMaskIntoConstraints = false
      let stack = NSStackView()
      stack.orientation = .vertical
      stack.alignment = .leading
      stack.spacing = 2
      stack.edgeInsets = NSEdgeInsets(top: 10, left: 6, bottom: 12, right: 6)
      stack.translatesAutoresizingMaskIntoConstraints = false

      let heading = SettingsUI.label(
        String(localized: "NEEDS ATTENTION"),
        font: .systemFont(ofSize: 10, weight: .semibold),
        color: HaruColors.textSecondary,
        wrapping: false
      )
      stack.addArrangedSubview(heading)

      for entry in entries {
        let isSelected = selectedEntry?.ticket == entry.ticket
        let row = RecoveryTicketRow(
          title: entry.displayTitle(domain: library.kind),
          location: collectionName(for: entry),
          badge: entry.statusBadge,
          warning: entry.reasonCode == "requiresNewerClient",
          selected: isSelected,
          tint: library.kind.tint
        ) { [weak self] in
          self?.selectedTicket = entry.ticket
          self?.comparing = false
          self?.rebuildBody()
        }
        stack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -12).isActive = true
      }

      doc.addSubview(stack)
      scroll.documentView = doc

      NSLayoutConstraint.activate([
        doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
        doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
        doc.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
        doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
        stack.topAnchor.constraint(equalTo: doc.topAnchor),
        stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
        stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
        stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
      ])
      return scroll
    }

    private func makeEmptySelectionView() -> NSView {
      let container = NSView()
      container.translatesAutoresizingMaskIntoConstraints = false
      let icon = NSImageView()
      icon.image = NSImage(
        systemSymbolName: "doc.text.magnifyingglass", accessibilityDescription: nil)
      icon.contentTintColor = HaruColors.textSecondary
      let heading = SettingsUI.label(
        String(localized: "Select a document"),
        font: .systemFont(ofSize: 14, weight: .semibold),
        color: HaruColors.textPrimary,
        wrapping: false
      )
      heading.alignment = .center
      let label = SettingsUI.label(
        String(localized: "Choose a document on the left to review available versions."),
        font: HaruTypography.supporting,
        color: HaruColors.textSecondary
      )
      label.alignment = .center
      let stack = NSStackView(views: [icon, heading, label])
      stack.orientation = .vertical
      stack.alignment = .centerX
      stack.spacing = 8
      stack.translatesAutoresizingMaskIntoConstraints = false
      container.addSubview(stack)
      NSLayoutConstraint.activate([
        stack.centerXAnchor.constraint(equalTo: container.centerXAnchor),
        stack.centerYAnchor.constraint(equalTo: container.centerYAnchor),
        stack.leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor, constant: 24),
        stack.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -24),
        label.widthAnchor.constraint(lessThanOrEqualTo: container.widthAnchor, constant: -48),
      ])
      return container
    }

    private func makeDetailView(for entry: RecoveryTicket) -> NSView {
      let scroll = NSScrollView()
      scroll.drawsBackground = false
      scroll.hasVerticalScroller = true
      scroll.translatesAutoresizingMaskIntoConstraints = false

      let doc = SettingsFlippedView()
      doc.translatesAutoresizingMaskIntoConstraints = false
      let stack = NSStackView()
      stack.orientation = .vertical
      stack.alignment = .leading
      stack.spacing = 16
      stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
      stack.translatesAutoresizingMaskIntoConstraints = false

      func addFull(_ view: NSView) {
        stack.addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
      }

      // Title & metadata
      addFull(
        SettingsUI.label(
          entry.displayTitle(domain: library.kind),
          font: HaruTypography.inlineTitle,
          color: HaruColors.textPrimary
        ))
      var metaParts: [String] = []
      if let loc = collectionName(for: entry) { metaParts.append(loc) }
      if let date = entry.modifiedDate {
        metaParts.append(
          String(localized: "Modified \(date.formatted(date: .abbreviated, time: .shortened))"))
      }
      if !metaParts.isEmpty {
        addFull(
          SettingsUI.label(
            metaParts.joined(separator: " · "),
            font: HaruTypography.supporting,
            color: HaruColors.textSecondary
          ))
      }

      // Explanation card
      let explainCard = SettingsSurfaceView(
        fill: ToastStyle.noticeBackground, border: HaruColors.divider, cornerRadius: 10)
      explainCard.translatesAutoresizingMaskIntoConstraints = false
      let explainStack = NSStackView(views: [
        SettingsUI.label(
          entry.headline, font: .systemFont(ofSize: 13, weight: .semibold),
          color: HaruColors.textPrimary),
        SettingsUI.label(
          entry.explanation, font: HaruTypography.input, color: HaruColors.textSecondary),
      ])
      explainStack.orientation = .vertical
      explainStack.alignment = .leading
      explainStack.spacing = 4
      explainStack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
      explainStack.translatesAutoresizingMaskIntoConstraints = false
      explainCard.addSubview(explainStack)
      NSLayoutConstraint.activate([
        explainStack.topAnchor.constraint(equalTo: explainCard.topAnchor),
        explainStack.leadingAnchor.constraint(equalTo: explainCard.leadingAnchor),
        explainStack.trailingAnchor.constraint(equalTo: explainCard.trailingAnchor),
        explainStack.bottomAnchor.constraint(equalTo: explainCard.bottomAnchor),
      ])
      addFull(explainCard)

      if entry.readable, let local = entry.localSnapshot, let history = entry.historySnapshot {
        let seg = NSSegmentedControl(
          labels: [String(localized: "Versions"), String(localized: "Compare changes")],
          trackingMode: .selectOne,
          target: self,
          action: #selector(compareChanged(_:))
        )
        seg.selectedSegment = comparing ? 1 : 0
        stack.addArrangedSubview(seg)

        if comparing {
          addFull(makeDiffCard(previous: history, local: local))
        } else {
          addFull(
            makeVersionCard(
              heading: String(localized: "Local version"),
              snapshot: local,
              buttonTitle: String(localized: "Use this version")
            ) { [weak self] in self?.perform("local", entry.ticket) })
          addFull(
            makeVersionCard(
              heading: String(localized: "Previous version"),
              snapshot: history,
              buttonTitle: String(localized: "Use this version")
            ) { [weak self] in self?.perform("history", entry.ticket) })
        }
      } else if let local = entry.localSnapshot {
        addFull(
          makeVersionCard(
            heading: String(localized: "Preserved local content"),
            snapshot: local,
            buttonTitle: nil,
            action: nil
          ))
        if entry.reasonCode != "requiresNewerClient" {
          addFull(
            SettingsUI.label(
              String(
                localized:
                  "Creating a new \(library.kind.singular) preserves this readable content and its attachment references, but cannot retain the original sync history or collection links."
              ),
              font: HaruTypography.supporting,
              color: HaruColors.textSecondary
            ))
          let copyBtn = SettingsUI.button(String(localized: "Save as new \(library.kind.singular)")) {
            [weak self] in
            self?.perform("copy", entry.ticket)
          }
          copyBtn.controlSize = .small
          copyBtn.isEnabled = !library.hasDrafts
          stack.addArrangedSubview(copyBtn)
        }
      }

      if showingBackupRestore && !library.restoredCopy {
        addFull(SettingsDivider())
        addFull(makeBackupRestoreSection())
      }

      doc.addSubview(stack)
      scroll.documentView = doc

      NSLayoutConstraint.activate([
        doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
        doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
        doc.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
        doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
        stack.topAnchor.constraint(equalTo: doc.topAnchor),
        stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
        stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
        stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
      ])
      return scroll
    }

    @objc private func compareChanged(_ sender: NSSegmentedControl) {
      comparing = sender.selectedSegment == 1
      rebuildBody()
    }

    private func makeVersionCard(
      heading: String,
      snapshot: RecoverySnapshot,
      buttonTitle: String?,
      action: (() -> Void)?
    ) -> NSView {
      let card = SettingsSurfaceView(
        fill: HaruColors.surfaceSidebar, border: HaruColors.divider, cornerRadius: 10)
      card.translatesAutoresizingMaskIntoConstraints = false
      let stack = NSStackView()
      stack.orientation = .vertical
      stack.alignment = .leading
      stack.spacing = 8
      stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
      stack.translatesAutoresizingMaskIntoConstraints = false

      let header = NSStackView()
      header.orientation = .horizontal
      header.addArrangedSubview(
        SettingsUI.label(
          heading, font: .systemFont(ofSize: 13, weight: .semibold), color: HaruColors.textPrimary,
          wrapping: false))
      let spacer = NSView()
      spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
      header.addArrangedSubview(spacer)
      if let date = snapshot.modified {
        header.addArrangedSubview(
          SettingsUI.label(
            date.formatted(date: .abbreviated, time: .shortened),
            font: HaruTypography.supporting, color: HaruColors.textSecondary, wrapping: false))
      }
      stack.addArrangedSubview(header)
      header.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -24).isActive = true

      if let title = snapshot.title {
        stack.addArrangedSubview(
          SettingsUI.label(title, font: HaruTypography.controlMedium, color: HaruColors.textPrimary))
      }
      let body = SettingsUI.label(
        snapshot.body.isEmpty ? String(localized: "No body text.") : snapshot.body,
        font: HaruTypography.input,
        color: snapshot.body.isEmpty ? HaruColors.textSecondary : HaruColors.textPrimary,
        wrapping: true,
        selectable: true
      )
      body.maximumNumberOfLines = 10
      stack.addArrangedSubview(body)
      body.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -24).isActive = true

      if let buttonTitle, let action {
        let btn = SettingsUI.button(buttonTitle, action: action)
        btn.controlSize = .small
        btn.isEnabled = !library.hasDrafts
        stack.addArrangedSubview(btn)
      }

      card.addSubview(stack)
      NSLayoutConstraint.activate([
        stack.topAnchor.constraint(equalTo: card.topAnchor),
        stack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
        stack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
        stack.bottomAnchor.constraint(equalTo: card.bottomAnchor),
      ])
      return card
    }

    private func makeDiffCard(previous: RecoverySnapshot, local: RecoverySnapshot) -> NSView {
      let diffText = recoveryUnifiedDiff(
        from: [previous.title, previous.body].compactMap { $0 }.joined(separator: "\n"),
        to: [local.title, local.body].compactMap { $0 }.joined(separator: "\n")
      )
      let card = SettingsSurfaceView(
        fill: HaruColors.surfaceSidebar, border: HaruColors.divider, cornerRadius: 10)
      card.translatesAutoresizingMaskIntoConstraints = false
      let stack = NSStackView(views: [
        SettingsUI.label(
          String(localized: "− Previous version    + Local version"),
          font: HaruTypography.supporting, color: HaruColors.textSecondary),
        SettingsUI.label(
          diffText.isEmpty ? String(localized: "Visible title and text are identical.") : diffText,
          font: diffText.isEmpty
            ? HaruTypography.input : .monospacedSystemFont(ofSize: 12, weight: .regular),
          color: diffText.isEmpty ? HaruColors.textSecondary : HaruColors.textPrimary,
          wrapping: true,
          selectable: !diffText.isEmpty
        ),
      ])
      stack.orientation = .vertical
      stack.alignment = .leading
      stack.spacing = 8
      stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
      stack.translatesAutoresizingMaskIntoConstraints = false
      card.addSubview(stack)
      NSLayoutConstraint.activate([
        stack.topAnchor.constraint(equalTo: card.topAnchor),
        stack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
        stack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
        stack.bottomAnchor.constraint(equalTo: card.bottomAnchor),
      ])
      return card
    }

    private func makeLibraryLevelBanner() -> NSView {
      let stack = NSStackView()
      stack.orientation = .vertical
      stack.alignment = .leading
      stack.spacing = 10
      stack.translatesAutoresizingMaskIntoConstraints = false

      if library.restoredCopy {
        stack.addArrangedSubview(
          SettingsUI.label(
            String(localized: "Viewing restored local backup"),
            font: .systemFont(ofSize: 15, weight: .semibold), color: HaruColors.textPrimary))
        stack.addArrangedSubview(
          SettingsUI.label(
            String(
              localized:
                "This restored copy stays on this device with sync off. Your original library is unchanged."
            ),
            font: HaruTypography.input, color: HaruColors.textSecondary))
        let btn = SettingsUI.button(
          String(localized: "Open original library on next launch"), style: .primary
        ) { [weak self] in
          guard let self else { return }
          UserDefaults.standard.removeObject(forKey: Storage.restoredKey(self.library.kind))
          self.message = String(
            localized: "Quit and reopen Haru to return to your original library.")
          self.rebuildBody()
        }
        btn.controlSize = .small
        stack.addArrangedSubview(btn)
      } else if library.recoveryOnly {
        stack.addArrangedSubview(
          SettingsUI.label(
            String(localized: "Library update paused"),
            font: .systemFont(ofSize: 15, weight: .semibold), color: HaruColors.textPrimary))
        stack.addArrangedSubview(
          SettingsUI.label(
            String(
              localized:
                "You can read and export available documents. Editing and sync remain paused until the update succeeds."
            ),
            font: HaruTypography.input, color: HaruColors.textSecondary))
        let btn = SettingsUI.button(String(localized: "Retry update"), style: .primary) {
          [weak self] in
          self?.perform("retry")
        }
        btn.controlSize = .small
        btn.isEnabled = !library.hasDrafts
        stack.addArrangedSubview(btn)
      } else {
        stack.alignment = .centerX
        stack.edgeInsets = NSEdgeInsets(top: 32, left: 0, bottom: 32, right: 0)
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "checkmark.circle", accessibilityDescription: nil)
        icon.contentTintColor = HaruColors.textSecondary
        stack.addArrangedSubview(icon)
        stack.addArrangedSubview(
          SettingsUI.label(
            String(localized: "No documents need attention"),
            font: .systemFont(ofSize: 15, weight: .semibold), color: HaruColors.textPrimary,
            wrapping: false))
        let detail = SettingsUI.label(
          String(localized: "All documents in this library are verified and syncing normally."),
          font: HaruTypography.input, color: HaruColors.textSecondary)
        detail.alignment = .center
        stack.addArrangedSubview(detail)
        detail.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor, constant: -48).isActive =
          true
      }
      return stack
    }

    private func makeBackupRestoreSection() -> NSView {
      let stack = NSStackView()
      stack.orientation = .vertical
      stack.alignment = .leading
      stack.spacing = 10
      stack.translatesAutoresizingMaskIntoConstraints = false

      stack.addArrangedSubview(
        SettingsUI.label(
          String(localized: "Restore a separate local copy"),
          font: .systemFont(ofSize: 13, weight: .semibold), color: HaruColors.textPrimary))
      stack.addArrangedSubview(
        SettingsUI.label(
          String(
            localized: "Opens on your next launch with sync off. Your original library stays untouched."
          ),
          font: HaruTypography.supporting, color: HaruColors.textSecondary))

      for file in backupFiles {
        if let stamp = TimeInterval(file.deletingPathExtension().lastPathComponent.dropFirst(6)) {
          let btn = SettingsUI.button(
            "Restore " + Date(timeIntervalSince1970: stamp).formatted()
          ) { [weak self] in
            guard let self else { return }
            do { try self.restoreBackup(DailyBackup.readable(file, kind: self.library.kind)) } catch {
              self.message = error.localizedDescription
              self.rebuildBody()
            }
          }
          btn.controlSize = .small
          btn.isEnabled = !library.hasDrafts
          stack.addArrangedSubview(btn)
        }
      }

      let chooseBtn = SettingsUI.button(String(localized: "Choose encrypted backup…")) {
        [weak self] in
        guard let self else { return }
        SettingsUI.pickFiles(from: self.view, types: [.data], allowsMultiple: false) { result in
          do {
            guard let url = try result.get().first, self.view.window != nil else { return }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            self.encryptedBackup = try Data(contentsOf: url)
            self.rebuildBody()
          } catch {
            self.message = error.localizedDescription
            self.rebuildBody()
          }
        }
      }
      chooseBtn.controlSize = .small
      chooseBtn.isEnabled = !library.hasDrafts
      stack.addArrangedSubview(chooseBtn)

      if let encryptedBackup {
        stack.addArrangedSubview(recoveryCodeField)
        recoveryCodeField.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        recoveryCodeField.isEnabled = !library.hasDrafts
        let restoreBtn = SettingsUI.button(
          String(localized: "Restore local copy"), style: .primary
        ) { [weak self] in
          guard let self else { return }
          do {
            let key = try LibraryProtection(
              self.library.kind, recovery: self.recoveryCodeField.stringValue)
            try self.restoreBackup(
              key.envelope(false, encryptedBackup, purpose: "backup", name: "archive-v1"))
            self.encryptedBackup = nil
            self.recoveryCodeField.stringValue = ""
            self.rebuildBody()
          } catch {
            self.message = error.localizedDescription
            self.rebuildBody()
          }
        }
        restoreBtn.controlSize = .small
        stack.addArrangedSubview(restoreBtn)
        restoreBackupButton = restoreBtn
        updateRestoreActionState()
      }
      return stack
    }

    private func load() {
      if !library.recoveryOnly { perform("list") }
      if let focusID = initialEntityID?.uuidString,
        let match = entries.first(where: { $0.entity == focusID })
      {
        selectedTicket = match.ticket
      } else if selectedTicket == nil {
        selectedTicket = entries.first?.ticket
      }
      do {
        backupFiles = try DailyBackup.list(DailyBackup.folder(library.kind))
      } catch {
        message = error.localizedDescription
      }
      rebuildBody()
    }

    private func perform(_ command: String, _ ticket: Int64? = nil) {
      do {
        let request = try Storage.Request(
          library.kind, .documentRecovery(command: command, ticket: ticket))
        entries = try Storage.perform(request, as: RecoveryTicket.self).rows ?? []
        if command != "list" { library.refreshRecovery() }
        if !entries.contains(where: { $0.ticket == selectedTicket }) {
          selectedTicket = entries.first?.ticket
        }
        message = nil
      } catch {
        message = error.localizedDescription
      }
      rebuildBody()
    }

    private func collectionName(for entry: RecoveryTicket) -> String? {
      guard let raw = entry.localSnapshot?.collectionID ?? entry.historySnapshot?.collectionID,
        !raw.isEmpty
      else { return nil }
      if let group = library.catalog.records.first(where: { $0.id == raw }) {
        return group.name
      }
      return raw
    }

    private func exportDiagnostics() {
      do {
        let data: Data
        let filename: String
        if entries.isEmpty {
          data = try library.archiveData()
          filename = "Haru-\(library.kind.rawValue)-archive.json"
        } else {
          let payload: [[String: Any]] = entries.map { entry in
            var dict: [String: Any] = [
              "ticket": entry.ticket,
              "reason": entry.reason,
              "readable": entry.readable,
            ]
            if let entity = entry.entity { dict["entity"] = entity }
            if let revision = entry.revision { dict["revision"] = revision }
            if let reasonCode = entry.reasonCode { dict["reasonCode"] = reasonCode }
            if let state = entry.state { dict["state"] = state }
            if let original = entry.original { dict["original"] = original }
            if let current = entry.current { dict["current"] = current }
            return dict
          }
          data = try JSONSerialization.data(
            withJSONObject: ["domain": library.kind.rawValue, "tickets": payload],
            options: [.prettyPrinted, .sortedKeys]
          )
          filename = "Haru-\(library.kind.rawValue)-recovery-diagnostics.json"
        }
        SettingsUI.exportData(from: view, data: data, filename: filename, type: .json) {
          [weak self] result in
          if case .failure(let error) = result {
            self?.message = error.localizedDescription
            self?.rebuildBody()
          }
        }
      } catch {
        message = error.localizedDescription
        rebuildBody()
      }
    }

    private func restoreBackup(_ data: Data) throws {
      try library.importArchive(data, asRecoveryCopy: true)
      message = String(localized: "Backup restored. Quit and reopen Haru to open the local copy.")
      rebuildBody()
    }
  }

  private final class RecoveryTicketRow: NSButton {
    private let onTap: () -> Void
    private let tint: NSColor
    private let isSelectedRow: Bool

    init(
      title: String,
      location: String?,
      badge: String,
      warning: Bool,
      selected: Bool,
      tint: NSColor,
      onTap: @escaping () -> Void
    ) {
      self.onTap = onTap
      self.tint = tint
      self.isSelectedRow = selected
      super.init(frame: .zero)
      isBordered = false
      self.title = ""
      setAccessibilityLabel(title + ", " + badge)
      target = self
      action = #selector(clicked)
      wantsLayer = true
      layer?.cornerRadius = 8
      translatesAutoresizingMaskIntoConstraints = false

      let titleField = NSTextField(labelWithString: title)
      titleField.font = .systemFont(ofSize: 13, weight: selected ? .semibold : .medium)
      titleField.textColor = HaruColors.textPrimary
      titleField.lineBreakMode = .byTruncatingTail

      let subRow = NSStackView()
      subRow.orientation = .horizontal
      subRow.spacing = 6
      if let location {
        let locField = NSTextField(labelWithString: location)
        locField.font = HaruTypography.supporting
        locField.textColor = HaruColors.textSecondary
        locField.lineBreakMode = .byTruncatingTail
        subRow.addArrangedSubview(locField)
      }
      let spacer = NSView()
      spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
      subRow.addArrangedSubview(spacer)
      let badgeField = NSTextField(labelWithString: badge)
      badgeField.font = .systemFont(ofSize: 10.5, weight: .medium)
      badgeField.textColor = warning ? HaruColors.statusWaiting : HaruColors.textSecondary
      subRow.addArrangedSubview(badgeField)

      let vStack = NSStackView(views: [titleField, subRow])
      vStack.orientation = .vertical
      vStack.alignment = .leading
      vStack.spacing = 3
      vStack.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
      vStack.translatesAutoresizingMaskIntoConstraints = false
      addSubview(vStack)

      NSLayoutConstraint.activate([
        vStack.topAnchor.constraint(equalTo: topAnchor),
        vStack.leadingAnchor.constraint(equalTo: leadingAnchor),
        vStack.trailingAnchor.constraint(equalTo: trailingAnchor),
        vStack.bottomAnchor.constraint(equalTo: bottomAnchor),
        subRow.widthAnchor.constraint(equalTo: vStack.widthAnchor, constant: -20),
      ])
      updateBg()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      updateBg()
    }

    private func updateBg() {
      effectiveAppearance.performAsCurrentDrawingAppearance {
        layer?.backgroundColor =
          isSelectedRow ? tint.withAlphaComponent(0.14).cgColor : NSColor.clear.cgColor
      }
    }

    @objc private func clicked() { onTap() }
  }
#else
  // MARK: - Document Recovery Notices & Workspace (iOS)

  @MainActor
  final class DocumentRecoveryNotice<Record: Entity>: UIStackView {
    private let library: Library<Record>
    private let id: UUID
    private var cancellables = Set<AnyCancellable>()
    private var renderedDraftBodies: [String]?
    private var renderedStatusKey: Int?
    private var rendered = false

    init(library: Library<Record>, id: UUID) {
      self.library = library
      self.id = id
      super.init(frame: .zero)
      axis = .vertical
      alignment = .fill
      spacing = 8

      library.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
        self?.rebuild()
      }.store(in: &cancellables)
      if let source = library.sourceLibrary, source !== library {
        source.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
          self?.rebuild()
        }.store(in: &cancellables)
      }
      rebuild()
    }

    required init(coder: NSCoder) { fatalError("Programmatic recovery notice") }

    private func rebuild() {
      let source = library.sourceLibrary ?? library
      let drafts = source.conflictingEditorDrafts(for: id)
      let status = library.recoveryStatus(for: id)
      let draftBodies = drafts.map(\.body)
      let statusKey = status == .libraryReadOnly ? 1 : status.isReadOnly ? 2 : 0
      guard !rendered || draftBodies != renderedDraftBodies || statusKey != renderedStatusKey
      else { return }
      rendered = true
      renderedDraftBodies = draftBodies
      renderedStatusKey = statusKey

      for view in arrangedSubviews {
        removeArrangedSubview(view)
        view.removeFromSuperview()
      }

      if !drafts.isEmpty {
        addArrangedSubview(
          makeNoticeCard(
            icon: nil,
            text: String(localized: "Unsaved edits are available only for this session."),
            buttonTitle: String(localized: "Review drafts…")
          ) { [weak self] in
            guard let self else { return }
            SettingsUI.presentSheet(EditorDraftReviewController(drafts: drafts), from: self)
          })
      }
      if status.isReadOnly {
        let text =
          status == .libraryReadOnly
          ? String(localized: "This library is temporarily read-only.")
          : String(localized: "This \(Record.domain.singular) is temporarily read-only.")
        addArrangedSubview(
          makeNoticeCard(
            icon: "exclamationmark.triangle",
            text: text,
            buttonTitle: String(localized: "Review…")
          ) { [weak self] in
            guard let self else { return }
            self.library.openRecovery(focus: self.id)
          })
      }

      isHidden = arrangedSubviews.isEmpty
    }

    private func makeNoticeCard(
      icon: String?,
      text: String,
      buttonTitle: String,
      action: @escaping () -> Void
    ) -> UIView {
      let row = UIStackView()
      row.axis = .horizontal
      row.alignment = .center
      row.spacing = 10
      row.backgroundColor = ToastStyle.noticeBackground
      row.layer.cornerRadius = 10
      row.layer.borderWidth = 1
      row.layer.borderColor = HaruColors.divider.cgColor
      row.layoutMargins = UIEdgeInsets(top: 9, left: 12, bottom: 9, right: 12)
      row.isLayoutMarginsRelativeArrangement = true

      if let icon {
        let imageView = UIImageView(image: UIImage(systemName: icon))
        imageView.tintColor = HaruColors.statusWaiting
        imageView.setContentHuggingPriority(.required, for: .horizontal)
        row.addArrangedSubview(imageView)
      }

      let label = SettingsUI.label(text, font: HaruTypography.input, color: HaruColors.textSecondary)
      let button = SettingsUI.button(buttonTitle, action: action)
      button.setContentHuggingPriority(.required, for: .horizontal)

      row.addArrangedSubview(label)
      row.addArrangedSubview(button)
      return row
    }
  }

  @MainActor
  private final class EditorDraftReviewController: UIViewController {
    private let drafts: [EditorProjection.Publication]

    init(drafts: [EditorProjection.Publication]) {
      self.drafts = drafts
      super.init(nibName: nil, bundle: nil)
      self.title = String(localized: "Unsaved drafts")
    }

    required init?(coder: NSCoder) { fatalError("Programmatic draft review") }

    override func viewDidLoad() {
      super.viewDidLoad()
      view.backgroundColor = HaruColors.surfaceBase
      navigationItem.rightBarButtonItem = UIBarButtonItem(
        systemItem: .done,
        primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) }
      )

      let scroll = UIScrollView()
      scroll.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(scroll)

      let stack = UIStackView()
      stack.axis = .vertical
      stack.alignment = .fill
      stack.spacing = 12
      stack.translatesAutoresizingMaskIntoConstraints = false
      scroll.addSubview(stack)

      stack.addArrangedSubview(
        SettingsUI.label(
          String(
            localized:
              "This document changed while you were typing. Select and copy any text you want to keep before this session ends. Reviewing drafts leaves the document unchanged."
          ),
          font: HaruTypography.input,
          color: HaruColors.textSecondary
        ))

      for index in drafts.indices.reversed() {
        stack.addArrangedSubview(SettingsDivider())
        stack.addArrangedSubview(
          SettingsUI.label(
            String(localized: "Draft \(index + 1)"),
            font: HaruTypography.controlMedium,
            color: HaruColors.textPrimary
          ))
        let body = drafts[index].body
        if body.isEmpty {
          stack.addArrangedSubview(
            SettingsUI.label(
              String(localized: "No body text."), font: HaruTypography.input,
              color: HaruColors.textSecondary))
        } else {
          let textView = UITextView()
          textView.text = body
          textView.font = HaruTypography.input
          textView.textColor = HaruColors.textPrimary
          textView.backgroundColor = .clear
          textView.isEditable = false
          textView.isScrollEnabled = false
          stack.addArrangedSubview(textView)
        }
      }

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
  }

  @MainActor
  final class LibraryRecoveryView<Record: Entity>: UIViewController {
    private let library: Library<Record>
    private let initialEntityID: UUID?

    private var entries = [RecoveryTicket]()
    private var showingBackupRestore = false
    private var backupFiles = [URL]()
    private var message: String?
    private var encryptedBackup: Data?

    private let stack = UIStackView()
    private let recoveryCodeField = UITextField()
    private var cancellables = Set<AnyCancellable>()
    private weak var restoreBackupButton: UIButton?
    private var lastHasDrafts: Bool

    init(library: Library<Record>, initialEntityID: UUID? = nil) {
      self.library = library
      self.initialEntityID = initialEntityID
      self.lastHasDrafts = library.hasDrafts
      super.init(nibName: nil, bundle: nil)
      self.title = String(localized: "Library Recovery")
    }

    required init?(coder: NSCoder) { fatalError("Programmatic library recovery") }

    override func viewDidDisappear(_ animated: Bool) {
      super.viewDidDisappear(animated)
      if isBeingDismissed || isMovingFromParent || navigationController?.isBeingDismissed == true {
        recoveryCodeField.text = ""
        encryptedBackup = nil
        restoreBackupButton = nil
      }
    }

    override func viewDidLoad() {
      super.viewDidLoad()
      view.backgroundColor = HaruColors.surfaceBase
      navigationItem.rightBarButtonItem = UIBarButtonItem(
        systemItem: .done,
        primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) }
      )

      recoveryCodeField.placeholder = String(localized: "Original device recovery key")
      recoveryCodeField.accessibilityLabel = String(localized: "Original device recovery key")
      recoveryCodeField.isSecureTextEntry = true
      recoveryCodeField.borderStyle = .roundedRect
      recoveryCodeField.addTarget(self, action: #selector(codeChanged), for: .editingChanged)

      let scroll = UIScrollView()
      scroll.translatesAutoresizingMaskIntoConstraints = false
      scroll.alwaysBounceVertical = true
      view.addSubview(scroll)

      stack.axis = .vertical
      stack.alignment = .fill
      stack.spacing = 20
      stack.translatesAutoresizingMaskIntoConstraints = false
      scroll.addSubview(stack)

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

      NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in
          guard let self else { return }
          self.recoveryCodeField.text = ""
          self.updateRestoreActionState()
        }
        .store(in: &cancellables)

      library.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
        guard let self, self.lastHasDrafts != self.library.hasDrafts else { return }
        self.rebuild()
      }.store(in: &cancellables)

      load()
    }

    @objc private func codeChanged() {
      updateRestoreActionState()
    }

    private func updateRestoreActionState() {
      restoreBackupButton?.isEnabled =
        !library.hasDrafts && !(recoveryCodeField.text ?? "").isEmpty
    }

    private func rebuild() {
      restoreBackupButton = nil
      lastHasDrafts = library.hasDrafts
      for view in stack.arrangedSubviews {
        stack.removeArrangedSubview(view)
        view.removeFromSuperview()
      }

      if let message {
        stack.addArrangedSubview(
          SettingsUI.label(message, font: HaruTypography.supporting, color: HaruColors.textSecondary))
      }

      if library.restoredCopy || library.recoveryOnly || entries.isEmpty {
        stack.addArrangedSubview(makeLibraryLevelBanner())
      } else {
        var ticketRows: [UIView] = []
        for entry in entries {
          let row = SettingsUI.navigationRow(
            entry.displayTitle(domain: library.kind), systemImage: "doc.text"
          ) { [weak self] in
            self?.pushDetail(for: entry)
          }
          ticketRows.append(row)
        }
        ticketRows.append(
          SettingsUI.label(
            String(localized: "The rest of your library remains available."),
            font: HaruTypography.supporting, color: HaruColors.textSecondary))
        stack.addArrangedSubview(
          SettingsSection(title: String(localized: "Needs attention"), content: ticketRows))
      }

      var maintenanceItems: [UIView] = []
      let retryBtn = SettingsUI.button(String(localized: "Retry automatic recovery")) { [weak self] in
        self?.perform("retry")
      }
      retryBtn.isEnabled = !library.hasDrafts
      maintenanceItems.append(retryBtn)

      maintenanceItems.append(
        SettingsUI.button(String(localized: "Export diagnostic archive…")) { [weak self] in
          self?.exportDiagnostics()
        })

      if !library.restoredCopy {
        maintenanceItems.append(
          SettingsUI.button(
            showingBackupRestore
              ? String(localized: "Hide backups") : String(localized: "Restore local backup…")
          ) { [weak self] in
            guard let self else { return }
            self.showingBackupRestore.toggle()
            self.rebuild()
          })
        if showingBackupRestore {
          maintenanceItems.append(makeBackupRestoreSection())
        }
      }

      stack.addArrangedSubview(
        SettingsSection(title: String(localized: "Maintenance"), content: maintenanceItems))
    }

    private func makeLibraryLevelBanner() -> UIView {
      let box = UIStackView()
      box.axis = .vertical
      box.spacing = 10

      if library.restoredCopy {
        box.addArrangedSubview(
          SettingsUI.label(
            String(localized: "Viewing restored local backup"), font: HaruTypography.inlineTitle))
        box.addArrangedSubview(
          SettingsUI.label(
            String(
              localized:
                "This restored copy stays on this device with sync off. Your original library is unchanged."
            ),
            font: HaruTypography.input, color: HaruColors.textSecondary))
        box.addArrangedSubview(
          SettingsUI.button(
            String(localized: "Open original library on next launch"), style: .primary
          ) { [weak self] in
            guard let self else { return }
            UserDefaults.standard.removeObject(forKey: Storage.restoredKey(self.library.kind))
            self.message = String(
              localized: "Quit and reopen Haru to return to your original library.")
            self.rebuild()
          })
      } else if library.recoveryOnly {
        box.addArrangedSubview(
          SettingsUI.label(
            String(localized: "Library update paused"), font: HaruTypography.inlineTitle))
        box.addArrangedSubview(
          SettingsUI.label(
            String(
              localized:
                "You can read and export available documents. Editing and sync remain paused until the update succeeds."
            ),
            font: HaruTypography.input, color: HaruColors.textSecondary))
        let btn = SettingsUI.button(String(localized: "Retry update"), style: .primary) {
          [weak self] in
          self?.perform("retry")
        }
        btn.isEnabled = !library.hasDrafts
        box.addArrangedSubview(btn)
      } else {
        box.addArrangedSubview(
          SettingsUI.label(
            String(localized: "No documents need attention"), font: HaruTypography.inlineTitle))
        box.addArrangedSubview(
          SettingsUI.label(
            String(
              localized: "All documents in this library are verified and syncing normally."),
            font: HaruTypography.input, color: HaruColors.textSecondary))
      }
      return box
    }

    private func makeBackupRestoreSection() -> UIView {
      let box = UIStackView()
      box.axis = .vertical
      box.spacing = 10

      box.addArrangedSubview(
        SettingsUI.label(
          String(localized: "Restore a separate local copy"), font: HaruTypography.controlMedium))
      box.addArrangedSubview(
        SettingsUI.label(
          String(
            localized:
              "Opens on your next launch with sync off. Your original library stays untouched."),
          font: HaruTypography.supporting, color: HaruColors.textSecondary))

      for file in backupFiles {
        if let stamp = TimeInterval(file.deletingPathExtension().lastPathComponent.dropFirst(6)) {
          let restore = SettingsUI.button(
            "Restore " + Date(timeIntervalSince1970: stamp).formatted()
          ) { [weak self] in
            guard let self else { return }
            do { try self.restoreBackup(DailyBackup.readable(file, kind: self.library.kind)) } catch {
              self.message = error.localizedDescription
              self.rebuild()
            }
          }
          restore.isEnabled = !library.hasDrafts
          box.addArrangedSubview(restore)
        }
      }

      let chooseBtn = SettingsUI.button(String(localized: "Choose encrypted backup…")) {
        [weak self] in
        guard let self else { return }
        SettingsUI.pickFiles(from: self.view, types: [.data], allowsMultiple: false) { result in
          do {
            guard let url = try result.get().first, self.view.window != nil else { return }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            self.encryptedBackup = try Data(contentsOf: url)
            self.rebuild()
          } catch {
            self.message = error.localizedDescription
            self.rebuild()
          }
        }
      }
      chooseBtn.isEnabled = !library.hasDrafts
      box.addArrangedSubview(chooseBtn)

      if let encryptedBackup {
        box.addArrangedSubview(recoveryCodeField)
        recoveryCodeField.isEnabled = !library.hasDrafts
        let restoreBtn = SettingsUI.button(
          String(localized: "Restore local copy"), style: .primary
        ) { [weak self] in
          guard let self else { return }
          do {
            let key = try LibraryProtection(
              self.library.kind, recovery: self.recoveryCodeField.text ?? "")
            try self.restoreBackup(
              key.envelope(false, encryptedBackup, purpose: "backup", name: "archive-v1"))
            self.encryptedBackup = nil
            self.recoveryCodeField.text = ""
            self.rebuild()
          } catch {
            self.message = error.localizedDescription
            self.rebuild()
          }
        }
        box.addArrangedSubview(restoreBtn)
        restoreBackupButton = restoreBtn
        updateRestoreActionState()
      }
      return box
    }

    private func pushDetail(for entry: RecoveryTicket) {
      let detail = RecoveryDetailController(
        entry: entry,
        kind: library.kind,
        location: collectionName(for: entry),
        hasDrafts: library.hasDrafts
      ) { [weak self] command in
        self?.perform(command, entry.ticket)
        self?.navigationController?.popViewController(animated: true)
      }
      navigationController?.pushViewController(detail, animated: true)
    }

    private func load() {
      if !library.recoveryOnly { perform("list") }
      do {
        backupFiles = try DailyBackup.list(DailyBackup.folder(library.kind))
      } catch {
        message = error.localizedDescription
      }
      rebuild()
    }

    private func perform(_ command: String, _ ticket: Int64? = nil) {
      do {
        let request = try Storage.Request(
          library.kind, .documentRecovery(command: command, ticket: ticket))
        entries = try Storage.perform(request, as: RecoveryTicket.self).rows ?? []
        if command != "list" { library.refreshRecovery() }
        message = nil
      } catch {
        message = error.localizedDescription
      }
      rebuild()
    }

    private func collectionName(for entry: RecoveryTicket) -> String? {
      guard let raw = entry.localSnapshot?.collectionID ?? entry.historySnapshot?.collectionID,
        !raw.isEmpty
      else { return nil }
      if let group = library.catalog.records.first(where: { $0.id == raw }) {
        return group.name
      }
      return raw
    }

    private func exportDiagnostics() {
      do {
        let data: Data
        let filename: String
        if entries.isEmpty {
          data = try library.archiveData()
          filename = "Haru-\(library.kind.rawValue)-archive.json"
        } else {
          let payload: [[String: Any]] = entries.map { entry in
            var dict: [String: Any] = [
              "ticket": entry.ticket,
              "reason": entry.reason,
              "readable": entry.readable,
            ]
            if let entity = entry.entity { dict["entity"] = entity }
            if let revision = entry.revision { dict["revision"] = revision }
            if let reasonCode = entry.reasonCode { dict["reasonCode"] = reasonCode }
            if let state = entry.state { dict["state"] = state }
            if let original = entry.original { dict["original"] = original }
            if let current = entry.current { dict["current"] = current }
            return dict
          }
          data = try JSONSerialization.data(
            withJSONObject: ["domain": library.kind.rawValue, "tickets": payload],
            options: [.prettyPrinted, .sortedKeys]
          )
          filename = "Haru-\(library.kind.rawValue)-recovery-diagnostics.json"
        }
        SettingsUI.exportData(from: view, data: data, filename: filename, type: .json) {
          [weak self] result in
          if case .failure(let error) = result {
            self?.message = error.localizedDescription
            self?.rebuild()
          }
        }
      } catch {
        message = error.localizedDescription
        rebuild()
      }
    }

    private func restoreBackup(_ data: Data) throws {
      try library.importArchive(data, asRecoveryCopy: true)
      message = String(localized: "Backup restored. Quit and reopen Haru to open the local copy.")
      rebuild()
    }
  }

  @MainActor
  private final class RecoveryDetailController: UIViewController {
    private let entry: RecoveryTicket
    private let kind: Kind
    private let location: String?
    private let hasDrafts: Bool
    private let onCommand: (String) -> Void
    private var comparing = false
    private let versionsStack = UIStackView()

    init(
      entry: RecoveryTicket,
      kind: Kind,
      location: String?,
      hasDrafts: Bool,
      onCommand: @escaping (String) -> Void
    ) {
      self.entry = entry
      self.kind = kind
      self.location = location
      self.hasDrafts = hasDrafts
      self.onCommand = onCommand
      super.init(nibName: nil, bundle: nil)
      self.title = entry.displayTitle(domain: kind)
    }

    required init?(coder: NSCoder) { fatalError("Programmatic recovery detail") }

    override func viewDidLoad() {
      super.viewDidLoad()
      view.backgroundColor = HaruColors.surfaceBase
      navigationItem.largeTitleDisplayMode = .never

      let scroll = UIScrollView()
      scroll.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(scroll)

      let stack = UIStackView()
      stack.axis = .vertical
      stack.alignment = .fill
      stack.spacing = 16
      stack.translatesAutoresizingMaskIntoConstraints = false
      scroll.addSubview(stack)

      stack.addArrangedSubview(
        SettingsUI.label(entry.displayTitle(domain: kind), font: HaruTypography.inlineTitle))
      var metaParts: [String] = []
      if let location { metaParts.append(location) }
      if let date = entry.modifiedDate {
        metaParts.append(
          String(localized: "Modified \(date.formatted(date: .abbreviated, time: .shortened))"))
      }
      if !metaParts.isEmpty {
        stack.addArrangedSubview(
          SettingsUI.label(
            metaParts.joined(separator: " · "), font: HaruTypography.supporting,
            color: HaruColors.textSecondary))
      }

      let explainCard = UIStackView(arrangedSubviews: [
        SettingsUI.label(entry.headline, font: HaruTypography.controlMedium),
        SettingsUI.label(
          entry.explanation, font: HaruTypography.input, color: HaruColors.textSecondary),
      ])
      explainCard.axis = .vertical
      explainCard.spacing = 4
      explainCard.backgroundColor = ToastStyle.noticeBackground
      explainCard.layer.cornerRadius = 10
      explainCard.layer.borderWidth = 1
      explainCard.layer.borderColor = HaruColors.divider.cgColor
      explainCard.layoutMargins = UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
      explainCard.isLayoutMarginsRelativeArrangement = true
      stack.addArrangedSubview(explainCard)

      if entry.readable, entry.localSnapshot != nil, entry.historySnapshot != nil {
        let seg = UISegmentedControl(items: [
          String(localized: "Versions"), String(localized: "Compare changes"),
        ])
        seg.selectedSegmentIndex = 0
        seg.addAction(
          UIAction { [weak self] _ in
            self?.comparing = seg.selectedSegmentIndex == 1
            self?.rebuildVersions()
          }, for: .valueChanged)
        stack.addArrangedSubview(seg)
      }

      versionsStack.axis = .vertical
      versionsStack.spacing = 12
      stack.addArrangedSubview(versionsStack)
      rebuildVersions()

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

    private func rebuildVersions() {
      for view in versionsStack.arrangedSubviews {
        versionsStack.removeArrangedSubview(view)
        view.removeFromSuperview()
      }

      if entry.readable, let local = entry.localSnapshot, let history = entry.historySnapshot {
        if comparing {
          let diffText = recoveryUnifiedDiff(
            from: [history.title, history.body].compactMap { $0 }.joined(separator: "\n"),
            to: [local.title, local.body].compactMap { $0 }.joined(separator: "\n")
          )
          let diffLabel = SettingsUI.label(
            diffText.isEmpty ? String(localized: "Visible title and text are identical.") : diffText,
            font: diffText.isEmpty
              ? HaruTypography.input
              : .monospacedSystemFont(
                ofSize: UIFont.preferredFont(forTextStyle: .footnote).pointSize, weight: .regular),
            color: diffText.isEmpty ? HaruColors.textSecondary : HaruColors.textPrimary
          )
          let card = UIStackView(arrangedSubviews: [
            SettingsUI.label(
              String(localized: "− Previous version    + Local version"),
              font: HaruTypography.supporting,
              color: HaruColors.textSecondary),
            diffLabel,
          ])
          card.axis = .vertical
          card.spacing = 8
          card.backgroundColor = HaruColors.surfaceSidebar
          card.layer.cornerRadius = 10
          card.layer.borderWidth = 1
          card.layer.borderColor = HaruColors.divider.cgColor
          card.layoutMargins = UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
          card.isLayoutMarginsRelativeArrangement = true
          versionsStack.addArrangedSubview(card)
        } else {
          versionsStack.addArrangedSubview(
            makeVersionCard(
              heading: String(localized: "Local version"),
              snapshot: local,
              buttonTitle: String(localized: "Use this version")
            ) { [weak self] in self?.onCommand("local") })
          versionsStack.addArrangedSubview(
            makeVersionCard(
              heading: String(localized: "Previous version"),
              snapshot: history,
              buttonTitle: String(localized: "Use this version")
            ) { [weak self] in self?.onCommand("history") })
        }
      } else if let local = entry.localSnapshot {
        versionsStack.addArrangedSubview(
          makeVersionCard(
            heading: String(localized: "Preserved local content"),
            snapshot: local,
            buttonTitle: nil,
            action: nil
          ))
        if entry.reasonCode != "requiresNewerClient" {
          versionsStack.addArrangedSubview(
            SettingsUI.label(
              String(
                localized:
                  "Creating a new \(kind.singular) preserves this readable content and its attachment references, but cannot retain the original sync history or collection links."
              ),
              font: HaruTypography.supporting, color: HaruColors.textSecondary))
          let btn = SettingsUI.button(String(localized: "Save as new \(kind.singular)")) {
            [weak self] in
            self?.onCommand("copy")
          }
          btn.isEnabled = !hasDrafts
          versionsStack.addArrangedSubview(btn)
        }
      }
    }

    private func makeVersionCard(
      heading: String,
      snapshot: RecoverySnapshot,
      buttonTitle: String?,
      action: (() -> Void)?
    ) -> UIView {
      let card = UIStackView()
      card.axis = .vertical
      card.spacing = 8
      card.backgroundColor = HaruColors.surfaceSidebar
      card.layer.cornerRadius = 10
      card.layer.borderWidth = 1
      card.layer.borderColor = HaruColors.divider.cgColor
      card.layoutMargins = UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
      card.isLayoutMarginsRelativeArrangement = true

      card.addArrangedSubview(SettingsUI.label(heading, font: HaruTypography.controlMedium))
      if let date = snapshot.modified {
        card.addArrangedSubview(
          SettingsUI.label(
            date.formatted(date: .abbreviated, time: .shortened),
            font: HaruTypography.supporting, color: HaruColors.textSecondary))
      }
      if let title = snapshot.title {
        card.addArrangedSubview(SettingsUI.label(title, font: HaruTypography.controlMedium))
      }
      let body = SettingsUI.label(
        snapshot.body.isEmpty ? String(localized: "No body text.") : snapshot.body,
        font: HaruTypography.input,
        color: snapshot.body.isEmpty ? HaruColors.textSecondary : HaruColors.textPrimary
      )
      body.numberOfLines = 10
      card.addArrangedSubview(body)
      if let buttonTitle, let action {
        let btn = SettingsUI.button(buttonTitle, action: action)
        btn.isEnabled = !hasDrafts
        card.addArrangedSubview(btn)
      }
      return card
    }
  }
#endif

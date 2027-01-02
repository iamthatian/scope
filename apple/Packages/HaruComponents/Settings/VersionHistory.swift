import Combine
import Foundation
#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct DocumentVersion: Decodable, Identifiable {
  let id: Int
  let date: Date
}

struct PastText: Decodable {
  let title: String?
  let body: String
  let titleChanges, bodyChanges: String?
}

extension Library {
  func versions(_ row: Record) throws -> [DocumentVersion] {
    let req = try Storage.Request(kind, .versions(id: row.id.uuidString))
    return try Storage.perform(req, as: DocumentVersion.self).rows ?? []
  }

  func preview(_ version: DocumentVersion, of row: Record) throws -> PastText {
    let req = try Storage.Request(
      kind,
      .previewVersion(id: row.id.uuidString, revision: Int64(row.revision), version: Int64(version.id))
    )
    guard let value = try Storage.perform(req, as: PastText.self).rows?.first else {
      throw CocoaError(.fileReadCorruptFile)
    }
    return value
  }

  func restore(_ version: DocumentVersion, of row: Record) throws {
    guard !hasDrafts else { throw CocoaError(.fileWriteUnknown) }
    let req = try Storage.Request(
      kind,
      .restoreVersion(id: row.id.uuidString, revision: Int64(row.revision), version: Int64(version.id)),
      now: Date()
    )
    _ = try Storage.perform(req, as: String.self)
    notify_post(kind.scheme + ".changed")
    reload()
  }
}

private func versionLabel(_ version: DocumentVersion) -> String {
  "#\(version.id) · " + version.date.formatted(date: .abbreviated, time: .standard)
}

#if os(macOS)
@MainActor
final class VersionHistory<Record: Entity>: NSViewController {
  private let library: Library<Record>
  private let row: Record

  private var versions: [DocumentVersion] = []
  private var selectedID: Int?
  private var currentPreview: PastText?
  private var comparing = false
  private var observation: AnyCancellable?

  private let errorLabel = NSTextField(wrappingLabelWithString: "")
  private let emptyContainer = NSStackView()
  private let contentContainer = NSStackView()
  private let versionPopup = NSPopUpButton()
  private let modeControl = NSSegmentedControl()
  private let textScroll = NSScrollView()
  private let textView = NSTextView()
  private let restoreButton = NSButton(title: String(localized: "Restore this version"), target: nil, action: nil)

  init(library: Library<Record>, row: Record) {
    self.library = library
    self.row = row
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { nil }

  private var selectedVersion: DocumentVersion? {
    versions.first { $0.id == selectedID }
  }

  override func loadView() {
    let root = NSView(frame: CGRect(x: 0, y: 0, width: 500, height: 460))
    root.wantsLayer = true
    root.layer?.backgroundColor = HaruColors.surfaceBase.cgColor
    view = root
    preferredContentSize = CGSize(width: 500, height: 460)

    let titleLabel = NSTextField(labelWithString: String(localized: "Version history"))
    titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
    titleLabel.textColor = HaruColors.textPrimary

    let doneButton = NSButton(title: String(localized: "Done"), target: self, action: #selector(closeSheet))
    doneButton.keyEquivalent = "\u{1b}"

    let header = NSStackView(views: [titleLabel, NSView(), doneButton])
    header.orientation = .horizontal
    header.alignment = .centerY
    header.translatesAutoresizingMaskIntoConstraints = false

    let divider = NSBox()
    divider.boxType = .separator
    divider.translatesAutoresizingMaskIntoConstraints = false

    errorLabel.textColor = HaruColors.validationError
    errorLabel.font = .systemFont(ofSize: 12)
    errorLabel.isHidden = true
    errorLabel.translatesAutoresizingMaskIntoConstraints = false

    let emptyIcon = NSImageView()
    emptyIcon.image = NSImage(systemSymbolName: "clock.arrow.circlepath", accessibilityDescription: nil)
    emptyIcon.contentTintColor = HaruColors.textSecondary
    emptyIcon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 28, weight: .regular)
    let emptyTitle = NSTextField(labelWithString: String(localized: "No earlier versions"))
    emptyTitle.font = .systemFont(ofSize: 14, weight: .semibold)
    emptyTitle.textColor = HaruColors.textPrimary
    let emptyDesc = NSTextField(wrappingLabelWithString: String(localized: "Edits on this device create local checkpoints."))
    emptyDesc.font = .systemFont(ofSize: 12)
    emptyDesc.textColor = HaruColors.textSecondary
    emptyDesc.alignment = .center

    emptyContainer.orientation = .vertical
    emptyContainer.alignment = .centerX
    emptyContainer.spacing = 8
    emptyContainer.translatesAutoresizingMaskIntoConstraints = false
    emptyContainer.addArrangedSubview(emptyIcon)
    emptyContainer.addArrangedSubview(emptyTitle)
    emptyContainer.addArrangedSubview(emptyDesc)

    let pickerTitle = NSTextField(labelWithString: String(localized: "Version"))
    pickerTitle.font = .systemFont(ofSize: 12, weight: .medium)
    pickerTitle.textColor = HaruColors.textSecondary
    pickerTitle.widthAnchor.constraint(equalToConstant: 64).isActive = true

    versionPopup.target = self
    versionPopup.action = #selector(versionChanged)
    versionPopup.setContentHuggingPriority(.defaultLow, for: .horizontal)
    versionPopup.setAccessibilityLabel(String(localized: "Version"))

    let pickerRow = NSStackView(views: [pickerTitle, versionPopup])
    pickerRow.orientation = .horizontal
    pickerRow.alignment = .centerY
    pickerRow.spacing = 8

    modeControl.segmentCount = 2
    modeControl.setLabel(String(localized: "Selected version"), forSegment: 0)
    modeControl.setLabel(String(localized: "Changes since then"), forSegment: 1)
    modeControl.selectedSegment = 0
    modeControl.trackingMode = .selectOne
    modeControl.target = self
    modeControl.action = #selector(modeChanged)
    modeControl.setAccessibilityLabel(String(localized: "Display"))

    textView.isEditable = false
    textView.isSelectable = true
    textView.drawsBackground = true
    textView.backgroundColor = HaruColors.surfaceInput
    textView.textContainerInset = NSSize(width: 10, height: 10)
    textView.autoresizingMask = [.width]

    textScroll.documentView = textView
    textScroll.hasVerticalScroller = true
    textScroll.borderType = .bezelBorder
    textScroll.drawsBackground = true
    textScroll.backgroundColor = HaruColors.surfaceInput
    textScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 200).isActive = true

    let noteLabel = NSTextField(
      wrappingLabelWithString: String(
        localized: "Restore writes a new revision of the title and text. All other fields stay as they are."
      )
    )
    noteLabel.font = .systemFont(ofSize: 11)
    noteLabel.textColor = HaruColors.textSecondary

    restoreButton.bezelStyle = .rounded
    restoreButton.target = self
    restoreButton.action = #selector(confirmRestore)

    contentContainer.orientation = .vertical
    contentContainer.alignment = .leading
    contentContainer.spacing = 10
    contentContainer.translatesAutoresizingMaskIntoConstraints = false
    contentContainer.addArrangedSubview(pickerRow)
    contentContainer.addArrangedSubview(modeControl)
    contentContainer.addArrangedSubview(textScroll)
    contentContainer.addArrangedSubview(noteLabel)
    contentContainer.addArrangedSubview(restoreButton)

    pickerRow.widthAnchor.constraint(equalTo: contentContainer.widthAnchor).isActive = true
    modeControl.widthAnchor.constraint(equalTo: contentContainer.widthAnchor).isActive = true
    textScroll.widthAnchor.constraint(equalTo: contentContainer.widthAnchor).isActive = true
    noteLabel.widthAnchor.constraint(equalTo: contentContainer.widthAnchor).isActive = true

    root.addSubview(header)
    root.addSubview(divider)
    root.addSubview(errorLabel)
    root.addSubview(emptyContainer)
    root.addSubview(contentContainer)

    NSLayoutConstraint.activate([
      header.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
      header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
      header.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),

      divider.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 12),
      divider.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      divider.trailingAnchor.constraint(equalTo: root.trailingAnchor),

      errorLabel.topAnchor.constraint(equalTo: divider.bottomAnchor, constant: 10),
      errorLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
      errorLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),

      emptyContainer.centerXAnchor.constraint(equalTo: root.centerXAnchor),
      emptyContainer.centerYAnchor.constraint(equalTo: root.centerYAnchor, constant: 12),
      emptyContainer.leadingAnchor.constraint(greaterThanOrEqualTo: root.leadingAnchor, constant: 24),
      emptyContainer.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -24),

      contentContainer.topAnchor.constraint(equalTo: errorLabel.bottomAnchor, constant: 8),
      contentContainer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
      contentContainer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
      contentContainer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
    ])

    observation = library.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
      self?.updateRestoreState()
    }
    loadVersions()
  }

  private func loadVersions() {
    do {
      versions = try library.versions(row)
      selectedID = versions.first?.id
      setError(nil)
    } catch {
      versions = []
      selectedID = nil
      setError(error.localizedDescription)
    }
    versionPopup.removeAllItems()
    for version in versions {
      versionPopup.addItem(withTitle: versionLabel(version))
      versionPopup.lastItem?.tag = version.id
    }
    emptyContainer.isHidden = !versions.isEmpty
    contentContainer.isHidden = versions.isEmpty
    loadPreview()
  }

  private func loadPreview() {
    currentPreview = nil
    if let selectedVersion {
      do {
        currentPreview = try library.preview(selectedVersion, of: row)
        setError(nil)
      } catch {
        setError(error.localizedDescription)
      }
    }
    renderPreview()
    updateRestoreState()
  }

  private func setError(_ message: String?) {
    errorLabel.stringValue = message ?? ""
    errorLabel.isHidden = message == nil
  }

  private func updateRestoreState() {
    restoreButton.isEnabled =
      currentPreview != nil
      && library.item(row.id)?.revision == row.revision
      && !library.hasDrafts
  }

  private func renderPreview() {
    guard let content = currentPreview else {
      textView.string = ""
      return
    }
    let result = NSMutableAttributedString()
    let bodyFont = NSFont.systemFont(ofSize: 13)
    let headlineFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
    let titleFont = NSFont.systemFont(ofSize: 18, weight: .semibold)
    let monoFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    let captionFont = NSFont.systemFont(ofSize: 11)

    if comparing {
      result.append(NSAttributedString(
        string: String(localized: "− Selected version    + Current version") + "\n\n",
        attributes: [.font: captionFont, .foregroundColor: HaruColors.textSecondary]
      ))
      if content.titleChanges == "" && content.bodyChanges == "" {
        result.append(NSAttributedString(
          string: String(localized: "Title and text are unchanged."),
          attributes: [.font: bodyFont, .foregroundColor: HaruColors.textPrimary]
        ))
      } else {
        appendComparison(to: result, label: String(localized: "Title"), value: content.titleChanges,
                         headlineFont: headlineFont, monoFont: monoFont, bodyFont: bodyFont)
        appendComparison(to: result, label: String(localized: "Text"), value: content.bodyChanges,
                         headlineFont: headlineFont, monoFont: monoFont, bodyFont: bodyFont)
      }
    } else {
      if let title = content.title, !title.isEmpty {
        result.append(NSAttributedString(
          string: title + "\n\n",
          attributes: [.font: titleFont, .foregroundColor: HaruColors.textPrimary]
        ))
      }
      result.append(NSAttributedString(
        string: content.body,
        attributes: [.font: bodyFont, .foregroundColor: HaruColors.textPrimary]
      ))
    }
    textView.textStorage?.setAttributedString(result)
  }

  private func appendComparison(
    to result: NSMutableAttributedString,
    label: String,
    value: String?,
    headlineFont: NSFont,
    monoFont: NSFont,
    bodyFont: NSFont
  ) {
    guard value != "" else { return }
    result.append(NSAttributedString(
      string: label + "\n",
      attributes: [.font: headlineFont, .foregroundColor: HaruColors.textPrimary]
    ))
    if let value {
      result.append(NSAttributedString(
        string: value + "\n\n",
        attributes: [.font: monoFont, .foregroundColor: HaruColors.textPrimary]
      ))
    } else {
      result.append(NSAttributedString(
        string: String(localized: "Too large to compare. View the selected version to read the full text.") + "\n\n",
        attributes: [.font: bodyFont, .foregroundColor: HaruColors.textSecondary]
      ))
    }
  }

  @objc private func versionChanged() {
    selectedID = versionPopup.selectedItem?.tag
    loadPreview()
  }

  @objc private func modeChanged() {
    comparing = modeControl.selectedSegment == 1
    renderPreview()
  }

  @objc private func confirmRestore() {
    guard let selectedVersion else { return }
    let alert = NSAlert()
    alert.messageText = String(localized: "Restore this version?")
    alert.informativeText = String(
      localized: "Restore writes a new revision of the title and text. All other fields stay as they are."
    )
    alert.addButton(withTitle: String(localized: "Restore"))
    alert.addButton(withTitle: String(localized: "Cancel"))
    let handle: (NSApplication.ModalResponse) -> Void = { [weak self] response in
      guard let self, response == .alertFirstButtonReturn else { return }
      do {
        try self.library.restore(selectedVersion, of: self.row)
        self.closeSheet()
      } catch {
        self.setError(error.localizedDescription)
      }
    }
    if let window = view.window {
      alert.beginSheetModal(for: window, completionHandler: handle)
    } else {
      handle(alert.runModal())
    }
  }

  @objc private func closeSheet() {
    if let window = view.window, let parent = window.sheetParent {
      parent.endSheet(window)
    } else {
      dismiss(nil)
    }
  }
}
#else
@MainActor
final class VersionHistory<Record: Entity>: UIViewController {
  private let library: Library<Record>
  private let row: Record

  private var versions: [DocumentVersion] = []
  private var selectedID: Int?
  private var currentPreview: PastText?
  private var comparing = false
  private var observation: AnyCancellable?

  private let errorLabel = UILabel()
  private let emptyStack = UIStackView()
  private let contentStack = UIStackView()
  private let versionButton = UIButton(type: .system)
  private let modeControl = UISegmentedControl(items: [
    String(localized: "Selected version"),
    String(localized: "Changes since then"),
  ])
  private let textView = UITextView()
  private let restoreButton = UIButton(type: .system)

  init(library: Library<Record>, row: Record) {
    self.library = library
    self.row = row
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { nil }

  private var selectedVersion: DocumentVersion? {
    versions.first { $0.id == selectedID }
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "Version history")
    view.backgroundColor = HaruColors.surfaceBase
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      systemItem: .done,
      primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) }
    )

    errorLabel.font = .preferredFont(forTextStyle: .footnote)
    errorLabel.textColor = HaruColors.validationError
    errorLabel.numberOfLines = 0
    errorLabel.isHidden = true
    errorLabel.translatesAutoresizingMaskIntoConstraints = false

    let emptyIcon = UIImageView(image: UIImage(systemName: "clock.arrow.circlepath"))
    emptyIcon.tintColor = HaruColors.textSecondary
    emptyIcon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 32, weight: .regular)
    let emptyTitle = UILabel()
    emptyTitle.text = String(localized: "No earlier versions")
    emptyTitle.font = .preferredFont(forTextStyle: .headline)
    emptyTitle.textColor = HaruColors.textPrimary
    let emptyDesc = UILabel()
    emptyDesc.text = String(localized: "Edits on this device create local checkpoints.")
    emptyDesc.font = .preferredFont(forTextStyle: .subheadline)
    emptyDesc.textColor = HaruColors.textSecondary
    emptyDesc.textAlignment = .center
    emptyDesc.numberOfLines = 0

    emptyStack.axis = .vertical
    emptyStack.alignment = .center
    emptyStack.spacing = 8
    emptyStack.translatesAutoresizingMaskIntoConstraints = false
    emptyStack.addArrangedSubview(emptyIcon)
    emptyStack.addArrangedSubview(emptyTitle)
    emptyStack.addArrangedSubview(emptyDesc)

    var pickerConfig = UIButton.Configuration.tinted()
    pickerConfig.image = UIImage(systemName: "clock.arrow.circlepath")
    pickerConfig.imagePadding = 6
    pickerConfig.cornerStyle = .medium
    versionButton.configuration = pickerConfig
    versionButton.showsMenuAsPrimaryAction = true
    versionButton.accessibilityLabel = String(localized: "Version")

    modeControl.selectedSegmentIndex = 0
    modeControl.accessibilityLabel = String(localized: "Display")
    modeControl.addTarget(self, action: #selector(modeChanged), for: .valueChanged)

    textView.isEditable = false
    textView.isSelectable = true
    textView.backgroundColor = HaruColors.surfaceInput
    textView.layer.cornerRadius = 10
    textView.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 12, right: 10)

    let noteLabel = UILabel()
    noteLabel.text = String(
      localized: "Restore writes a new revision of the title and text. All other fields stay as they are."
    )
    noteLabel.font = .preferredFont(forTextStyle: .caption1)
    noteLabel.textColor = HaruColors.textSecondary
    noteLabel.numberOfLines = 0

    var restoreConfig = UIButton.Configuration.filled()
    restoreConfig.title = String(localized: "Restore this version")
    restoreConfig.baseBackgroundColor = HaruColors.primaryAction
    restoreConfig.baseForegroundColor = HaruColors.onPrimaryAction
    restoreConfig.cornerStyle = .medium
    restoreButton.configuration = restoreConfig
    restoreButton.addTarget(self, action: #selector(confirmRestore), for: .touchUpInside)

    contentStack.axis = .vertical
    contentStack.spacing = 12
    contentStack.translatesAutoresizingMaskIntoConstraints = false
    contentStack.addArrangedSubview(versionButton)
    contentStack.addArrangedSubview(modeControl)
    contentStack.addArrangedSubview(textView)
    contentStack.addArrangedSubview(noteLabel)
    contentStack.addArrangedSubview(restoreButton)

    view.addSubview(errorLabel)
    view.addSubview(emptyStack)
    view.addSubview(contentStack)

    NSLayoutConstraint.activate([
      errorLabel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
      errorLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
      errorLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),

      emptyStack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      emptyStack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
      emptyStack.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
      emptyStack.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24),

      contentStack.topAnchor.constraint(equalTo: errorLabel.bottomAnchor, constant: 8),
      contentStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
      contentStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
      contentStack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
    ])

    observation = library.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
      self?.updateRestoreState()
    }
    loadVersions()
  }

  private func loadVersions() {
    do {
      versions = try library.versions(row)
      selectedID = versions.first?.id
      setError(nil)
    } catch {
      versions = []
      selectedID = nil
      setError(error.localizedDescription)
    }
    rebuildMenu()
    emptyStack.isHidden = !versions.isEmpty
    contentStack.isHidden = versions.isEmpty
    loadPreview()
  }

  private func rebuildMenu() {
    let actions = versions.map { version in
      UIAction(
        title: versionLabel(version),
        image: UIImage(systemName: "clock.arrow.circlepath"),
        state: version.id == selectedID ? .on : .off
      ) { [weak self] _ in
        self?.selectedID = version.id
        self?.rebuildMenu()
        self?.loadPreview()
      }
    }
    versionButton.menu = UIMenu(children: actions)
    if let selectedVersion {
      var config = versionButton.configuration
      config?.title = versionLabel(selectedVersion)
      versionButton.configuration = config
    }
  }

  private func loadPreview() {
    currentPreview = nil
    if let selectedVersion {
      do {
        currentPreview = try library.preview(selectedVersion, of: row)
        setError(nil)
      } catch {
        setError(error.localizedDescription)
      }
    }
    renderPreview()
    updateRestoreState()
  }

  private func setError(_ message: String?) {
    errorLabel.text = message
    errorLabel.isHidden = message == nil
  }

  private func updateRestoreState() {
    restoreButton.isEnabled =
      currentPreview != nil
      && library.item(row.id)?.revision == row.revision
      && !library.hasDrafts
  }

  private func renderPreview() {
    guard let content = currentPreview else {
      textView.text = ""
      return
    }
    let result = NSMutableAttributedString()
    let bodyFont = UIFont.preferredFont(forTextStyle: .body)
    let headlineFont = UIFont.preferredFont(forTextStyle: .headline)
    let titleFont = UIFont.preferredFont(forTextStyle: .title2)
    let monoFont = UIFont.monospacedSystemFont(ofSize: 14, weight: .regular)
    let captionFont = UIFont.preferredFont(forTextStyle: .caption1)

    if comparing {
      result.append(NSAttributedString(
        string: String(localized: "− Selected version    + Current version") + "\n\n",
        attributes: [.font: captionFont, .foregroundColor: HaruColors.textSecondary]
      ))
      if content.titleChanges == "" && content.bodyChanges == "" {
        result.append(NSAttributedString(
          string: String(localized: "Title and text are unchanged."),
          attributes: [.font: bodyFont, .foregroundColor: HaruColors.textPrimary]
        ))
      } else {
        appendComparison(to: result, label: String(localized: "Title"), value: content.titleChanges,
                         headlineFont: headlineFont, monoFont: monoFont, bodyFont: bodyFont)
        appendComparison(to: result, label: String(localized: "Text"), value: content.bodyChanges,
                         headlineFont: headlineFont, monoFont: monoFont, bodyFont: bodyFont)
      }
    } else {
      if let title = content.title, !title.isEmpty {
        result.append(NSAttributedString(
          string: title + "\n\n",
          attributes: [.font: titleFont, .foregroundColor: HaruColors.textPrimary]
        ))
      }
      result.append(NSAttributedString(
        string: content.body,
        attributes: [.font: bodyFont, .foregroundColor: HaruColors.textPrimary]
      ))
    }
    textView.attributedText = result
  }

  private func appendComparison(
    to result: NSMutableAttributedString,
    label: String,
    value: String?,
    headlineFont: UIFont,
    monoFont: UIFont,
    bodyFont: UIFont
  ) {
    guard value != "" else { return }
    result.append(NSAttributedString(
      string: label + "\n",
      attributes: [.font: headlineFont, .foregroundColor: HaruColors.textPrimary]
    ))
    if let value {
      result.append(NSAttributedString(
        string: value + "\n\n",
        attributes: [.font: monoFont, .foregroundColor: HaruColors.textPrimary]
      ))
    } else {
      result.append(NSAttributedString(
        string: String(localized: "Too large to compare. View the selected version to read the full text.") + "\n\n",
        attributes: [.font: bodyFont, .foregroundColor: HaruColors.textSecondary]
      ))
    }
  }

  @objc private func modeChanged() {
    comparing = modeControl.selectedSegmentIndex == 1
    renderPreview()
  }

  @objc private func confirmRestore() {
    guard let selectedVersion else { return }
    let alert = UIAlertController(
      title: String(localized: "Restore this version?"),
      message: nil,
      preferredStyle: .actionSheet
    )
    alert.addAction(UIAlertAction(title: String(localized: "Restore"), style: .default) { [weak self] _ in
      guard let self else { return }
      do {
        try self.library.restore(selectedVersion, of: self.row)
        self.dismiss(animated: true)
      } catch {
        self.setError(error.localizedDescription)
      }
    })
    alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
    alert.popoverPresentationController?.sourceView = restoreButton
    alert.popoverPresentationController?.sourceRect = restoreButton.bounds
    present(alert, animated: true)
  }
}
#endif

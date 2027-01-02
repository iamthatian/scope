import Combine
import Foundation
import UniformTypeIdentifiers

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

#if os(macOS)
  @MainActor
  final class ArchiveExchange<Record: Entity>: NSStackView {
    private let library: Library<Record>
    private let exporting: Bool
    private var actionButton: SettingsActionButton!
    private let messageLabel = SettingsUI.label("", font: HaruTypography.supporting, color: HaruColors.textSecondary)
    private var cancellable: AnyCancellable?

    init(library: Library<Record>, exporting: Bool) {
      self.library = library
      self.exporting = exporting
      super.init(frame: .zero)
      orientation = .vertical
      alignment = .leading
      spacing = 8
      translatesAutoresizingMaskIntoConstraints = false

      var items: [NSView] = []
      if exporting {
        let button = SettingsUI.button(String(localized: "Export library as JSON…")) { [weak self] in
          self?.confirmExport()
        }
        actionButton = button
        items.append(button)
      } else {
        items.append(
          SettingsUI.label(
            String(
              localized:
                "Duplicate IDs cancel the entire import. Use an empty iCloud zone if you later enable sync."
            ),
            font: HaruTypography.supporting,
            color: HaruColors.textSecondary
          ))
        let button = SettingsUI.button(String(localized: "Choose Haru JSON…")) { [weak self] in
          self?.chooseImport()
        }
        actionButton = button
        items.append(button)
      }

      messageLabel.isHidden = true
      items.append(messageLabel)

      let section = SettingsSection(title: String(localized: "Haru JSON"), content: items)
      addArrangedSubview(section)
      section.widthAnchor.constraint(equalTo: widthAnchor).isActive = true

      cancellable = library.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
        self?.refreshState()
      }
      refreshState()
    }

    required init?(coder: NSCoder) { nil }

    private func refreshState() {
      actionButton.isEnabled = library.ready && !library.hasDrafts
    }

    private func confirmExport() {
      SettingsUI.confirm(
        from: self,
        title: String(localized: "Export unencrypted JSON?"),
        message: String(
          localized:
            "Anyone with the file can read your library, including Trash and attachments. For an encrypted copy, use Manage backups."
        ),
        confirmTitle: String(localized: "Export JSON")
      ) { [weak self] in
        guard let self else { return }
        do {
          let data = try self.library.archiveData()
          SettingsUI.exportData(
            from: self,
            data: data,
            filename: "Haru " + self.library.kind.rawValue + ".json",
            type: .json
          ) { [weak self] result in
            if case .failure(let error) = result {
              self?.showMessage(error.localizedDescription)
            }
          }
        } catch {
          self.showMessage(error.localizedDescription)
        }
      }
    }

    private func chooseImport() {
      SettingsUI.pickFiles(from: self, types: [.json], allowsMultiple: false) { [weak self] result in
        guard let self else { return }
        do {
          guard let url = try result.get().first else { return }
          let access = url.startAccessingSecurityScopedResource()
          defer { if access { url.stopAccessingSecurityScopedResource() } }
          try self.library.importArchive(Data(contentsOf: url))
          self.showMessage(String(localized: "Import complete."))
        } catch {
          self.showMessage(error.localizedDescription)
        }
      }
    }

    private func showMessage(_ text: String?) {
      messageLabel.stringValue = text ?? ""
      messageLabel.isHidden = (text ?? "").isEmpty
    }
  }
#else
  @MainActor
  final class ArchiveExchange<Record: Entity>: UIStackView {
    private let library: Library<Record>
    private let exporting: Bool
    private var actionButton: UIButton!
    private let messageLabel = SettingsUI.label("", font: HaruTypography.supporting, color: HaruColors.textSecondary)
    private var cancellable: AnyCancellable?

    init(library: Library<Record>, exporting: Bool) {
      self.library = library
      self.exporting = exporting
      super.init(frame: .zero)
      axis = .vertical
      alignment = .fill
      spacing = 8
      translatesAutoresizingMaskIntoConstraints = false

      var items: [UIView] = []
      if exporting {
        let button = SettingsUI.button(String(localized: "Export library as JSON…")) { [weak self] in
          self?.confirmExport()
        }
        actionButton = button
        items.append(button)
      } else {
        items.append(
          SettingsUI.label(
            String(
              localized:
                "Duplicate IDs cancel the entire import. Use an empty iCloud zone if you later enable sync."
            ),
            font: HaruTypography.supporting,
            color: HaruColors.textSecondary
          ))
        let button = SettingsUI.button(String(localized: "Choose Haru JSON…")) { [weak self] in
          self?.chooseImport()
        }
        actionButton = button
        items.append(button)
      }

      messageLabel.isHidden = true
      items.append(messageLabel)

      addArrangedSubview(SettingsSection(title: String(localized: "Haru JSON"), content: items))

      cancellable = library.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
        self?.refreshState()
      }
      refreshState()
    }

    required init(coder: NSCoder) { fatalError("Programmatic archive exchange") }

    private func refreshState() {
      actionButton.isEnabled = library.ready && !library.hasDrafts
    }

    private func confirmExport() {
      SettingsUI.confirm(
        from: self,
        title: String(localized: "Export unencrypted JSON?"),
        message: String(
          localized:
            "Anyone with the file can read your library, including Trash and attachments. For an encrypted copy, use Manage backups."
        ),
        confirmTitle: String(localized: "Export JSON")
      ) { [weak self] in
        guard let self else { return }
        do {
          let data = try self.library.archiveData()
          SettingsUI.exportData(
            from: self,
            data: data,
            filename: "Haru " + self.library.kind.rawValue + ".json",
            type: .json
          ) { [weak self] result in
            if case .failure(let error) = result {
              self?.showMessage(error.localizedDescription)
            }
          }
        } catch {
          self.showMessage(error.localizedDescription)
        }
      }
    }

    private func chooseImport() {
      SettingsUI.pickFiles(from: self, types: [.json], allowsMultiple: false) { [weak self] result in
        guard let self else { return }
        do {
          guard let url = try result.get().first else { return }
          let access = url.startAccessingSecurityScopedResource()
          defer { if access { url.stopAccessingSecurityScopedResource() } }
          try self.library.importArchive(Data(contentsOf: url))
          self.showMessage(String(localized: "Import complete."))
        } catch {
          self.showMessage(error.localizedDescription)
        }
      }
    }

    private func showMessage(_ text: String?) {
      messageLabel.text = text
      messageLabel.isHidden = (text ?? "").isEmpty
    }
  }
#endif

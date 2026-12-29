#if os(macOS)
  import AppKit
  import UniformTypeIdentifiers
  extension Library {
    func follow(_ ref: EntityRef) {
      guard let app = ref.domain.application else {
        error = "Haru " + ref.domain.rawValue + " is unavailable."
        return
      }
      let url = ref.domain.entityURL(ref.id)
      NSWorkspace.shared.open([url], withApplicationAt: app, configuration: .init()) { _, failure in
        if let failure { DispatchQueue.main.async { self.error = failure.localizedDescription } }
      }
    }
    func chooseArchive() {
      let panel = NSOpenPanel()
      panel.allowedContentTypes = [.json]
      panel.message =
        "Import into this local library. Duplicate IDs cancel the entire import. Use an empty iCloud zone if you later enable sync."
      guard panel.runModal() == .OK, let url = panel.url else { return }
      do { try importArchive(Data(contentsOf: url)) } catch {
        self.error = error.localizedDescription
      }
    }
    func export(only subset: [Record]? = nil) {
      let panel = NSSavePanel()
      panel.allowedContentTypes = [.json]
      panel.message = "JSON exports are unencrypted. Anyone with this file can read its contents."
      panel.nameFieldStringValue = "Haru \(kind.rawValue).json"
      guard panel.runModal() == .OK, let url = panel.url else { return }
      do {
        try archiveData(only: subset).write(to: url, options: .atomic)
        feedback.post(
          .documentExported(title: "\(kind.rawValue) exported") {
            NSWorkspace.shared.activateFileViewerSelecting([url])
          })
      } catch { self.error = error.localizedDescription }
    }
  }
#endif

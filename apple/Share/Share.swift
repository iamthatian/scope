import UniformTypeIdentifiers

#if os(macOS)
  import AppKit
  typealias ShareBase = NSViewController
#else
  import UIKit
  typealias ShareBase = UIViewController
#endif

final class ShareController: ShareBase {
  private let domain = Bundle.main.object(forInfoDictionaryKey: "HaruDomain") as? String ?? ""
  private let captureID = UUID()
  private var source = ""
  private var files = [String: Data]()
  private var loadingTask: Task<Void, Never>?
  private var error: String?
  private let guidance = String(
    localized: "Review this encrypted draft in Quick Capture before adding it to your library.")

  override func viewDidLoad() {
    super.viewDidLoad()
    configureForm()
    editor.isEditable = false
    saveButton.isEnabled = false
    loadingTask = Task { [weak self] in
      await self?.loadDraft()
    }
  }

  #if os(macOS)
    private let editor = NSTextView()
    private let saveButton = NSButton(
      title: String(localized: "Save draft"), target: nil, action: nil)
    private let sourceLabel = NSTextField(labelWithString: "")
    private let filesLabel = NSTextField(wrappingLabelWithString: "")
    private let errorLabel = NSTextField(wrappingLabelWithString: "")
    private var text: String {
      get { editor.string }
      set { editor.string = newValue }
    }

    override func loadView() {
      preferredContentSize = NSSize(width: 460, height: 330)
      view = NSView(frame: NSRect(origin: .zero, size: preferredContentSize))
    }

    private func configureForm() {
      let title = NSTextField(labelWithString: "Haru " + domain)
      title.font = .preferredFont(forTextStyle: .headline)
      let scroll = NSScrollView()
      scroll.hasVerticalScroller = true
      scroll.borderType = .bezelBorder
      editor.isRichText = false
      editor.allowsUndo = true
      editor.font = .preferredFont(forTextStyle: .body)
      editor.textContainerInset = NSSize(width: 4, height: 8)
      editor.isVerticallyResizable = true
      editor.autoresizingMask = [.width]
      editor.textContainer?.widthTracksTextView = true
      editor.delegate = self
      scroll.documentView = editor

      let note = NSTextField(wrappingLabelWithString: guidance)
      for label in [sourceLabel, filesLabel, note] {
        label.font = .preferredFont(forTextStyle: .caption1)
      }
      sourceLabel.lineBreakMode = .byTruncatingTail
      filesLabel.maximumNumberOfLines = 2
      errorLabel.textColor = .systemRed

      let cancelButton = NSButton(
        title: String(localized: "Cancel"), target: self, action: #selector(cancel))
      cancelButton.keyEquivalent = "\u{1b}"
      saveButton.target = self
      saveButton.action = #selector(save)
      saveButton.keyEquivalent = "\r"
      saveButton.keyEquivalentModifierMask = .command
      let actions = NSStackView(views: [cancelButton, NSView(), saveButton])
      let stack = NSStackView()
      stack.orientation = .vertical
      stack.detachesHiddenViews = false
      stack.alignment = .leading
      stack.spacing = 12
      stack.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(stack)
      for row in [title, scroll, sourceLabel, filesLabel, note, errorLabel, actions] {
        stack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
      }
      NSLayoutConstraint.activate([
        stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
        stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
        stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 16),
        stack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -16),
      ])
      refreshLabels()
    }

    private func refreshLabels() {
      sourceLabel.stringValue = source
      filesLabel.stringValue = files.keys.sorted().joined(separator: ", ")
      errorLabel.stringValue = error ?? ""
      for label in [sourceLabel, filesLabel, errorLabel] {
        label.isHidden = label.stringValue.isEmpty
      }
    }
  #else
    private let editor = UITextView()
    private let saveButton = UIButton(type: .system)
    private let sourceLabel = UILabel()
    private let filesLabel = UILabel()
    private let errorLabel = UILabel()
    private var text: String {
      get { editor.text }
      set { editor.text = newValue }
    }

    private func configureForm() {
      view.backgroundColor = .systemBackground
      let title = UILabel()
      title.text = "Haru " + domain
      title.font = .preferredFont(forTextStyle: .headline)
      editor.delegate = self
      editor.font = .preferredFont(forTextStyle: .body)
      editor.adjustsFontForContentSizeCategory = true
      editor.backgroundColor = .secondarySystemBackground
      editor.layer.cornerRadius = 8
      let note = UILabel()
      note.text = guidance
      note.numberOfLines = 0
      filesLabel.numberOfLines = 2
      errorLabel.numberOfLines = 0
      errorLabel.textColor = .systemRed
      for label in [sourceLabel, filesLabel, note] {
        label.font = .preferredFont(forTextStyle: .caption1)
      }
      for label in [title, sourceLabel, filesLabel, note, errorLabel] {
        label.adjustsFontForContentSizeCategory = true
      }
      let cancelButton = UIButton(type: .system)
      cancelButton.setTitle(String(localized: "Cancel"), for: .normal)
      cancelButton.addTarget(self, action: #selector(cancel), for: .touchUpInside)
      saveButton.setTitle(String(localized: "Save draft"), for: .normal)
      saveButton.addTarget(self, action: #selector(save), for: .touchUpInside)
      let actions = UIStackView(arrangedSubviews: [cancelButton, UIView(), saveButton])
      let stack = UIStackView(arrangedSubviews: [
        title, editor, sourceLabel, filesLabel, note, errorLabel, actions,
      ])
      stack.axis = .vertical
      stack.spacing = 12
      stack.translatesAutoresizingMaskIntoConstraints = false
      let scroll = UIScrollView()
      scroll.translatesAutoresizingMaskIntoConstraints = false
      scroll.keyboardDismissMode = .interactive
      view.addSubview(scroll)
      scroll.addSubview(stack)
      let content = scroll.contentLayoutGuide
      let fit = stack.heightAnchor.constraint(
        equalTo: scroll.frameLayoutGuide.heightAnchor, constant: -32)
      fit.priority = .defaultLow
      NSLayoutConstraint.activate([
        scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
        scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
        scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
        scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
        stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
        stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
        stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
        stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
        stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32),
        editor.heightAnchor.constraint(greaterThanOrEqualToConstant: 100),
        fit,
      ])
      refreshLabels()
    }

    private func refreshLabels() {
      sourceLabel.text = source
      filesLabel.text = files.keys.sorted().joined(separator: ", ")
      errorLabel.text = error
      for label in [sourceLabel, filesLabel, errorLabel] {
        label.isHidden = label.text?.isEmpty ?? true
      }
    }
  #endif

  @objc private func cancel() {
    loadingTask?.cancel()
    extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
  }

  @objc private func save() {
    guard saveButton.isEnabled else { return }
    do {
      guard let inbox = ShareInbox(app: domain) else { throw CocoaError(.fileWriteNoPermission) }
      try inbox.enqueue(SharedCapture(text: text, source: source, files: files), id: captureID)
      saveButton.isEnabled = false
      extensionContext?.completeRequest(returningItems: nil)
    } catch {
      self.error = error.localizedDescription
      refreshLabels()
    }
  }

  private func validateDraft() {
    saveButton.isEnabled =
      editor.isEditable && text.utf8.count <= 1024 * 1024
      && (!files.isEmpty || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
  }

  private func loadDraft() async {
    defer {
      if !Task.isCancelled {
        editor.isEditable = true
        refreshLabels()
        validateDraft()
      }
    }
    var parts = [String]()
    do {
      for item in extensionContext?.inputItems as? [NSExtensionItem] ?? [] {
        if let body = item.attributedContentText?.string { parts.append(body) }
        for provider in item.attachments ?? [] {
          try Task.checkCancellation()
          let url = UTType.url.identifier
          let plain = UTType.plainText.identifier
          if provider.hasItemConformingToTypeIdentifier(url),
            let value = try await provider.loadItem(forTypeIdentifier: url) as? URL,
            ["https", "http"].contains(value.scheme?.lowercased() ?? "")
          {
            if source.isEmpty {
              source = value.absoluteString
            } else if source != value.absoluteString {
              parts.append(value.absoluteString)
            }
          } else if provider.hasItemConformingToTypeIdentifier(plain),
            let body = try await provider.loadItem(forTypeIdentifier: plain) as? String,
            !parts.contains(body)
          {
            parts.append(body)
          } else if let type = provider.registeredTypeIdentifiers.compactMap({ UTType($0) })
            .first(where: {
              $0.conforms(to: .image) || $0.conforms(to: .pdf) || $0.conforms(to: .audio)
            })
          {
            let limit = 32 * 1024 * 1024 - files.values.reduce(0, { $0 + $1.count })
            let bytes: Data = try await withCheckedThrowingContinuation { continuation in
              _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) {
                file, problem in
                do {
                  if let problem { throw problem }
                  guard let file else { throw CocoaError(.fileReadUnknown) }
                  let handle = try FileHandle(forReadingFrom: file)
                  defer { try? handle.close() }
                  guard let data = try handle.read(upToCount: limit + 1), !data.isEmpty,
                    data.count <= limit
                  else { throw CocoaError(.fileReadTooLarge) }
                  continuation.resume(returning: data)
                } catch { continuation.resume(throwing: error) }
              }
            }
            let name = provider.suggestedName ?? "Attachment"
            let ext = type.preferredFilenameExtension ?? "data"
            var label = URL(fileURLWithPath: name).lastPathComponent
            if !label.lowercased().hasSuffix("." + ext) { label += "." + ext }
            while files[label] != nil { label = "Copy-" + label }
            files[label] = bytes
          }
        }
      }
      if parts.isEmpty && files.isEmpty && !source.isEmpty {
        parts.append(source)
        source = ""
      }
      text = parts.joined(separator: "\n\n")
      if text.isEmpty && files.isEmpty {
        error = String(localized: "Share text, a link, image, PDF or audio.")
      }
      if text.utf8.count > 1024 * 1024 { error = String(localized: "Shorten the draft to 1 MiB.") }
    } catch { self.error = error.localizedDescription }
  }
}

#if os(macOS)
  extension ShareController: NSTextViewDelegate {
    func textDidChange(_ notification: Notification) { validateDraft() }
  }
#else
  extension ShareController: UITextViewDelegate {
    func textViewDidChange(_ textView: UITextView) { validateDraft() }
  }
#endif

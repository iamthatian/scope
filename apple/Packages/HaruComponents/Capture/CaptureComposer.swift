import Combine
import Foundation
import UniformTypeIdentifiers
#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

// MARK: - Native Capture Composer

#if os(macOS)
  @MainActor
  final class CaptureComposer<Record: Entity>: NSViewController {
    private let w: Library<Record>
    private let open: (Record) -> Void
    private let close: (() -> Void)?
    private let privacy = Privacy.shared
    private let completion = InputCompletionController()

    private var draft = CaptureDraft()
    private var saved: CaptureDraft?
    private var current: CaptureRow?
    private var rows = [CaptureRow]()
    private var inbox = [CaptureRow]()
    private var incoming = [CaptureRow]()
    private var problem: String?
    private var started = false
    private var detailsExpanded = false
    private var preview: CapturePlan?
    private var recognized = [String]()

    private var draftTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()
    private var appObservers = [NSObjectProtocol]()
    private var isUpdatingControls = false

    // MARK: Subviews
    private let rootStack = NSStackView()
    private let savedLabel = NSTextField(labelWithString: String(localized: "Draft saved"))
    private let draftsButton = NSButton()
    private let destinationControl = NSSegmentedControl()
    private var destinationKinds = [Kind?]()

    private let editorBox = CaptureSurfaceView()
    private let bodyScroll = NSScrollView()
    private let bodyTextView = NSTextView()
    private let placeholderLabel = NSTextField(labelWithString: String(localized: "What’s on your mind?"))
    private var bodyCoordinator: MacCaptureBodyCoordinator?

    private let suggestionsStack = NSStackView()
    private let suggestionButton = NSButton()
    private let parseCheckbox = NSButton(checkboxWithTitle: String(localized: "Apply task details"), target: nil, action: nil)
    private let crossAppLabel = NSTextField(wrappingLabelWithString: "")

    private let filesScroll = NSScrollView()
    private let filesStack = NSStackView()

    private let detailsToggle = NSButton()
    private let detailsContainer = NSStackView()
    private let batchCheckbox = NSButton(checkboxWithTitle: String(localized: "One task per line"), target: nil, action: nil)
    private let appendRow = NSStackView()
    private let appendPopup = NSPopUpButton()
    private var appendOptionIDs = [UUID?]()
    private let prependCheckbox = NSButton(checkboxWithTitle: String(localized: "Insert at beginning"), target: nil, action: nil)
    private let titleField = NSTextField()
    private let urlField = NSTextField()
    private var textFieldDelegate: MacCaptureFieldDelegate?

    private let problemLabel = NSTextField(wrappingLabelWithString: "")

    private let presetsButton = NSButton()
    private let saveNewButton = NSButton()
    private let saveButton = NSButton()

    private var editingQueue: CaptureQueue { .init(kind: w.kind, name: "editing") }
    private var pending: CaptureQueue {
      .init(kind: w.kind == .journal ? .journal : .tasks, name: "inbox")
    }
    private var routed: CaptureQueue { .init(kind: .tasks, name: w.kind.rawValue) }

    init(w: Library<Record>, open: @escaping (Record) -> Void, close: (() -> Void)? = nil) {
      self.w = w
      self.open = open
      self.close = close
      super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    deinit {
      draftTask?.cancel()
      for observer in appObservers { NotificationCenter.default.removeObserver(observer) }
    }

    override func loadView() {
      let dropView = MacCaptureDropView { [weak self] text in
        guard let self else { return }
        self.mutateDraft { $0.body += text }
      }
      dropView.wantsLayer = true
      dropView.backgroundColorProvider = { HaruColors.surfaceBase }
      self.view = dropView
      preferredContentSize = NSSize(width: 510, height: 450)
      buildLayout()
      observeEnvironment()
    }

    override func viewDidAppear() {
      super.viewDidAppear()
      completion.configure(
        domain: w.kind, surface: w.kind == .tasks ? "capture" : "body"
      ) { [weak self] references in
        self?.w.inputOptions(references: references) ?? []
      }
      guard !started else { return }
      started = true
      start()
      focusBody()
    }

    override func viewWillDisappear() {
      super.viewWillDisappear()
      draftTask?.cancel()
      completion.dismiss()
      do { try persist() } catch { w.error = error.localizedDescription }
    }

    override func cancelOperation(_ sender: Any?) {
      attempt {
        try persist()
        finish()
      }
    }

    // MARK: Layout

    private func buildLayout() {
      rootStack.orientation = .vertical
      rootStack.alignment = .leading
      rootStack.spacing = 12
      rootStack.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(rootStack)

      NSLayoutConstraint.activate([
        rootStack.topAnchor.constraint(equalTo: view.topAnchor, constant: 18),
        rootStack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -18),
        rootStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 18),
        rootStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -18),
      ])

      buildHeader()
      buildWriter()
      buildSuggestions()
      buildDetails()
      buildActions()
      syncUI()
    }

    private func buildHeader() {
      let topBar = NSStackView()
      topBar.orientation = .horizontal
      topBar.alignment = .centerY
      topBar.spacing = 8

      let closeButton = NSButton(title: String(localized: "Close"), target: self, action: #selector(handleClose))
      closeButton.bezelStyle = .rounded
      closeButton.keyEquivalent = "\u{1b}"
      closeButton.controlSize = .regular

      let spacer = NSView()
      spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

      savedLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
      savedLabel.textColor = HaruColors.textSecondary
      savedLabel.isHidden = true

      draftsButton.bezelStyle = .rounded
      draftsButton.imagePosition = .imageLeading
      draftsButton.image = NSImage(systemSymbolName: "tray", accessibilityDescription: String(localized: "Drafts"))
      draftsButton.target = self
      draftsButton.action = #selector(showDraftsMenu(_:))

      topBar.addArrangedSubview(closeButton)
      topBar.addArrangedSubview(spacer)
      topBar.addArrangedSubview(savedLabel)
      topBar.addArrangedSubview(draftsButton)
      rootStack.addArrangedSubview(topBar)
      topBar.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true

      destinationKinds = [nil] + (w.kind == .journal ? [] : [Kind.tasks, Kind.notes]) + [Kind.journal]
      let titles = [w.kind == .journal ? String(localized: "Private inbox") : String(localized: "Inbox")]
        + (w.kind == .journal ? [] : [String(localized: "Task"), String(localized: "Note")])
        + [String(localized: "Journal")]
      destinationControl.segmentCount = titles.count
      destinationControl.trackingMode = .selectOne
      destinationControl.segmentDistribution = .fillEqually
      destinationControl.target = self
      destinationControl.action = #selector(destinationChanged(_:))
      destinationControl.setAccessibilityLabel(String(localized: "Save to"))
      for (index, title) in titles.enumerated() {
        destinationControl.setLabel(title, forSegment: index)
      }
      rootStack.addArrangedSubview(destinationControl)
      destinationControl.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true
    }

    private func buildWriter() {
      editorBox.wantsLayer = true
      editorBox.backgroundColorProvider = { HaruColors.surfaceInput }
      editorBox.borderColorProvider = { HaruColors.borderSubtle }
      editorBox.layer?.cornerRadius = HaruMetrics.cornerRadius
      editorBox.layer?.borderWidth = HaruMetrics.borderWidth
      editorBox.translatesAutoresizingMaskIntoConstraints = false

      bodyScroll.borderType = .noBorder
      bodyScroll.drawsBackground = false
      bodyScroll.hasVerticalScroller = true
      bodyScroll.hasHorizontalScroller = false
      bodyScroll.autohidesScrollers = true
      bodyScroll.translatesAutoresizingMaskIntoConstraints = false

      bodyTextView.isRichText = false
      bodyTextView.importsGraphics = false
      bodyTextView.allowsUndo = true
      bodyTextView.drawsBackground = false
      bodyTextView.font = .systemFont(ofSize: NSFont.systemFontSize)
      bodyTextView.textColor = HaruColors.textPrimary
      bodyTextView.insertionPointColor = HaruColors.textPrimary
      bodyTextView.textContainerInset = NSSize(width: HaruMetrics.inputHorizontalPadding, height: HaruMetrics.inputVerticalPadding)
      bodyTextView.isVerticallyResizable = true
      bodyTextView.isHorizontallyResizable = false
      bodyTextView.autoresizingMask = [.width]
      bodyTextView.minSize = .zero
      bodyTextView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
      bodyTextView.textContainer?.widthTracksTextView = true
      bodyTextView.setAccessibilityLabel(String(localized: "Text to capture"))

      let coordinator = MacCaptureBodyCoordinator(
        completion: completion,
        onChange: { [weak self] text in
          self?.handleBodyEdited(text)
        },
        onCancel: { [weak self] in
          self?.cancelOperation(nil)
        }
      )
      coordinator.textView = bodyTextView
      bodyCoordinator = coordinator
      bodyTextView.delegate = coordinator
      bodyScroll.documentView = bodyTextView

      placeholderLabel.font = .systemFont(ofSize: NSFont.systemFontSize)
      placeholderLabel.textColor = HaruColors.textTertiary
      placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
      placeholderLabel.isSelectable = false

      editorBox.addSubview(bodyScroll)
      editorBox.addSubview(placeholderLabel)

      NSLayoutConstraint.activate([
        bodyScroll.topAnchor.constraint(equalTo: editorBox.topAnchor),
        bodyScroll.bottomAnchor.constraint(equalTo: editorBox.bottomAnchor),
        bodyScroll.leadingAnchor.constraint(equalTo: editorBox.leadingAnchor),
        bodyScroll.trailingAnchor.constraint(equalTo: editorBox.trailingAnchor),
        placeholderLabel.topAnchor.constraint(equalTo: editorBox.topAnchor, constant: HaruMetrics.inputVerticalPadding),
        placeholderLabel.leadingAnchor.constraint(equalTo: editorBox.leadingAnchor, constant: HaruMetrics.inputHorizontalPadding + 5),
        editorBox.heightAnchor.constraint(greaterThanOrEqualToConstant: 92),
      ])

      rootStack.addArrangedSubview(editorBox)
      editorBox.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true
      editorBox.setContentHuggingPriority(.defaultLow, for: .vertical)
    }

    private func buildSuggestions() {
      suggestionsStack.orientation = .vertical
      suggestionsStack.alignment = .leading
      suggestionsStack.spacing = 6

      suggestionButton.bezelStyle = .rounded
      suggestionButton.controlSize = .small
      suggestionButton.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
      suggestionButton.target = self
      suggestionButton.action = #selector(applySuggestedDestination)
      suggestionButton.isHidden = true

      parseCheckbox.font = .systemFont(ofSize: NSFont.systemFontSize - 1)
      parseCheckbox.target = self
      parseCheckbox.action = #selector(parseToggled(_:))
      parseCheckbox.isHidden = true

      crossAppLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
      crossAppLabel.textColor = HaruColors.textSecondary
      crossAppLabel.isHidden = true

      suggestionsStack.addArrangedSubview(suggestionButton)
      suggestionsStack.addArrangedSubview(parseCheckbox)
      suggestionsStack.addArrangedSubview(crossAppLabel)
      rootStack.addArrangedSubview(suggestionsStack)
      suggestionsStack.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true
    }

    private func buildDetails() {
      filesScroll.borderType = .noBorder
      filesScroll.drawsBackground = false
      filesScroll.hasHorizontalScroller = false
      filesScroll.hasVerticalScroller = false
      filesScroll.translatesAutoresizingMaskIntoConstraints = false

      filesStack.orientation = .horizontal
      filesStack.alignment = .centerY
      filesStack.spacing = 6
      filesStack.translatesAutoresizingMaskIntoConstraints = false
      filesScroll.documentView = filesStack
      filesScroll.heightAnchor.constraint(equalToConstant: 28).isActive = true
      filesScroll.isHidden = true
      rootStack.addArrangedSubview(filesScroll)
      filesScroll.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true

      detailsToggle.bezelStyle = .inline
      detailsToggle.isBordered = false
      detailsToggle.imagePosition = .imageLeading
      detailsToggle.title = String(localized: "Details")
      detailsToggle.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
      detailsToggle.contentTintColor = HaruColors.textSecondary
      detailsToggle.target = self
      detailsToggle.action = #selector(toggleDetails)
      rootStack.addArrangedSubview(detailsToggle)

      detailsContainer.orientation = .vertical
      detailsContainer.alignment = .leading
      detailsContainer.spacing = 8
      detailsContainer.isHidden = true

      batchCheckbox.target = self
      batchCheckbox.action = #selector(batchToggled(_:))
      detailsContainer.addArrangedSubview(batchCheckbox)

      appendRow.orientation = .horizontal
      appendRow.alignment = .centerY
      appendRow.spacing = 8
      let appendLabel = NSTextField(labelWithString: String(localized: "Append to"))
      appendLabel.font = .systemFont(ofSize: NSFont.systemFontSize - 1)
      appendLabel.textColor = HaruColors.textSecondary
      appendLabel.widthAnchor.constraint(equalToConstant: HaruMetrics.propertyLabelWidth).isActive = true
      appendPopup.target = self
      appendPopup.action = #selector(appendChanged(_:))
      appendPopup.setAccessibilityLabel(String(localized: "Append to"))
      appendRow.addArrangedSubview(appendLabel)
      appendRow.addArrangedSubview(appendPopup)
      detailsContainer.addArrangedSubview(appendRow)
      appendRow.widthAnchor.constraint(equalTo: detailsContainer.widthAnchor).isActive = true

      prependCheckbox.target = self
      prependCheckbox.action = #selector(prependToggled(_:))
      detailsContainer.addArrangedSubview(prependCheckbox)

      let fieldDelegate = MacCaptureFieldDelegate { [weak self] field in
        guard let self, !self.isUpdatingControls else { return }
        if field === self.titleField {
          self.mutateDraft { $0.title = field.stringValue }
        } else if field === self.urlField {
          self.mutateDraft { $0.url = field.stringValue }
        }
      }
      textFieldDelegate = fieldDelegate

      titleField.placeholderString = String(localized: "Optional title")
      titleField.bezelStyle = .roundedBezel
      titleField.delegate = fieldDelegate
      detailsContainer.addArrangedSubview(titleField)
      titleField.widthAnchor.constraint(equalTo: detailsContainer.widthAnchor).isActive = true

      urlField.placeholderString = String(localized: "Source URL")
      urlField.bezelStyle = .roundedBezel
      urlField.delegate = fieldDelegate
      detailsContainer.addArrangedSubview(urlField)
      urlField.widthAnchor.constraint(equalTo: detailsContainer.widthAnchor).isActive = true

      rootStack.addArrangedSubview(detailsContainer)
      detailsContainer.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true

      problemLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
      problemLabel.textColor = HaruColors.validationError
      problemLabel.isSelectable = true
      problemLabel.isHidden = true
      rootStack.addArrangedSubview(problemLabel)
      problemLabel.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true
    }

    private func buildActions() {
      let bar = NSStackView()
      bar.orientation = .horizontal
      bar.alignment = .centerY
      bar.spacing = 8

      let voiceButton = NSButton()
      voiceButton.bezelStyle = .rounded
      voiceButton.image = NSImage(systemSymbolName: "mic", accessibilityDescription: String(localized: "Record audio"))
      voiceButton.imagePosition = .imageOnly
      voiceButton.toolTip = String(localized: "Record audio")
      voiceButton.target = self
      voiceButton.action = #selector(openVoiceRecorder)

      let attachButton = NSButton()
      attachButton.bezelStyle = .rounded
      attachButton.image = NSImage(systemSymbolName: "paperclip", accessibilityDescription: String(localized: "Attach"))
      attachButton.imagePosition = .imageOnly
      attachButton.toolTip = String(localized: "Attach")
      attachButton.target = self
      attachButton.action = #selector(importFile)

      presetsButton.bezelStyle = .rounded
      presetsButton.image = NSImage(systemSymbolName: "wand.and.stars", accessibilityDescription: String(localized: "Presets"))
      presetsButton.imagePosition = .imageOnly
      presetsButton.toolTip = String(localized: "Presets")
      presetsButton.target = self
      presetsButton.action = #selector(showPresetsMenu(_:))

      let spacer = NSView()
      spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

      saveNewButton.bezelStyle = .rounded
      saveNewButton.title = String(localized: "Save & New")
      saveNewButton.image = NSImage(systemSymbolName: "plus.square.on.square", accessibilityDescription: nil)
      saveNewButton.imagePosition = .imageLeading
      saveNewButton.keyEquivalent = "\r"
      saveNewButton.keyEquivalentModifierMask = [.command, .shift]
      saveNewButton.target = self
      saveNewButton.action = #selector(handleSaveAndNew)

      saveButton.bezelStyle = .rounded
      saveButton.keyEquivalent = "\r"
      saveButton.keyEquivalentModifierMask = [.command]
      saveButton.bezelColor = HaruColors.accent
      saveButton.target = self
      saveButton.action = #selector(handleSave)

      bar.addArrangedSubview(voiceButton)
      bar.addArrangedSubview(attachButton)
      bar.addArrangedSubview(presetsButton)
      bar.addArrangedSubview(spacer)
      bar.addArrangedSubview(saveNewButton)
      bar.addArrangedSubview(saveButton)
      rootStack.addArrangedSubview(bar)
      bar.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true
    }

    private func observeEnvironment() {
      privacy.$locked.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] locked in
        guard let self, locked else { return }
        self.attempt { try self.persist() }
        self.finish()
      }.store(in: &cancellables)

      let center = NotificationCenter.default
      appObservers.append(
        center.addObserver(forName: NSApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated {
            self?.attempt { try self?.persist() }
          }
        })
      appObservers.append(
        center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated {
            self?.refresh()
          }
        })
    }

    private func focusBody() {
      view.window?.makeFirstResponder(bodyTextView)
    }

    // MARK: Actions

    @objc private func handleClose() {
      attempt {
        try persist()
        finish()
      }
    }

    @objc private func destinationChanged(_ sender: NSSegmentedControl) {
      guard destinationKinds.indices.contains(sender.selectedSegment) else { return }
      let target = destinationKinds[sender.selectedSegment]
      mutateDraft { value in
        value.destination = target
        if target != w.kind {
          value.append = nil
          value.revision = nil
        }
        if target != .tasks {
          value.parse = false
          value.batch = nil
        }
      }
    }

    @objc private func applySuggestedDestination() {
      guard let suggestion = preview?.suggestion else { return }
      mutateDraft { value in
        value.destination = suggestion
        if suggestion != w.kind {
          value.append = nil
          value.revision = nil
        }
        if suggestion != .tasks {
          value.parse = false
          value.batch = nil
        }
      }
    }

    @objc private func parseToggled(_ sender: NSButton) {
      mutateDraft { $0.parse = sender.state == .on }
    }

    @objc private func toggleDetails() {
      detailsExpanded.toggle()
      syncUI()
    }

    @objc private func batchToggled(_ sender: NSButton) {
      let enabled = sender.state == .on
      mutateDraft { value in
        value.batch = enabled
        value.parse = false
      }
    }

    @objc private func appendChanged(_ sender: NSPopUpButton) {
      let idx = sender.indexOfSelectedItem
      guard appendOptionIDs.indices.contains(idx) else { return }
      let id = appendOptionIDs[idx]
      mutateDraft { value in
        value.append = id
        value.revision = w.item(id)?.revision
        if id != nil {
          value.parse = false
          value.batch = nil
        } else {
          value.prepend = nil
        }
      }
    }

    @objc private func prependToggled(_ sender: NSButton) {
      mutateDraft { $0.prepend = sender.state == .on }
    }

    @objc private func handleSave() { save(false) }
    @objc private func handleSaveAndNew() { save(true) }

    @objc private func openVoiceRecorder() {
      guard let window = view.window, window.attachedSheet == nil else { return }
      let controller = VoiceAttachment(onSave: { [weak self] bytes, transcript in
        guard let self else { return }
        try self.attachVoice(bytes, transcript: transcript)
      })
      let panel = NSWindow(contentViewController: controller)
      panel.isReleasedWhenClosed = false
      installHaruTooltips(in: panel)
      window.beginSheet(panel)
    }

    @objc private func importFile() {
      let panel = NSOpenPanel()
      panel.allowedContentTypes = [.data]
      panel.allowsMultipleSelection = false
      panel.canChooseDirectories = false
      let handleResult: (NSApplication.ModalResponse) -> Void = { [weak self] response in
        guard let self, response == .OK, let file = panel.url else { return }
        self.attempt { try self.attachFile(at: file) }
      }
      if let window = view.window {
        panel.beginSheetModal(for: window, completionHandler: handleResult)
      } else {
        handleResult(panel.runModal())
      }
    }

    @objc private func showDraftsMenu(_ sender: NSButton) {
      let menu = NSMenu()
      appendQueueSection(title: String(localized: "Unfinished"), items: rows, queue: editingQueue, to: menu)
      appendQueueSection(
        title: w.kind == .journal ? String(localized: "Private inbox") : String(localized: "Inbox"),
        items: inbox, queue: pending, to: menu)
      appendQueueSection(title: String(localized: "Sent to ") + w.kind.rawValue, items: incoming, queue: routed, to: menu)
      if !draft.empty {
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        let discard = CaptureMenuItem(title: String(localized: "Discard draft")) { [weak self] in
          self?.confirmDiscard()
        }
        menu.addItem(discard)
      }
      if menu.items.isEmpty {
        let empty = NSMenuItem(title: String(localized: "No drafts"), action: nil, keyEquivalent: "")
        empty.isEnabled = false
        menu.addItem(empty)
      }
      menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    private func appendQueueSection(title: String, items: [CaptureRow], queue: CaptureQueue, to menu: NSMenu) {
      guard !items.isEmpty else { return }
      if !menu.items.isEmpty { menu.addItem(.separator()) }
      menu.addItem(.sectionHeader(title: title))
      for item in items {
        let label = item.preview.isEmpty ? String(localized: "Attachment or untitled draft") : item.preview
        menu.addItem(CaptureMenuItem(title: label) { [weak self] in
          self?.attempt { try self?.load(item, queue) }
        })
      }
    }

    @objc private func showPresetsMenu(_ sender: NSButton) {
      let menu = NSMenu()
      menu.addItem(CaptureMenuItem(title: String(localized: "Quick thought")) { [weak self] in
        self?.mutateDraft { $0.destination = nil }
      })
      menu.addItem(CaptureMenuItem(title: String(localized: "New draft")) { [weak self] in
        self?.attempt {
          try self?.persist()
          try self?.clear(remove: false)
        }
      })
      menu.addItem(CaptureMenuItem(title: String(localized: "Meeting notes")) { [weak self] in
        guard let self else { return }
        self.mutateDraft { value in
          value.destination = self.w.kind == .journal ? .journal : .notes
          value.body += "Meeting\n\nDecisions\n\nNext steps\n"
        }
      })
      if w.kind != .journal {
        menu.addItem(CaptureMenuItem(title: String(localized: "Follow up tomorrow")) { [weak self] in
          self?.mutateDraft { value in
            value.destination = .tasks
            value.body += "Tomorrow "
            value.parse = true
          }
        })
      }
      if w.kind == .journal {
        menu.addItem(CaptureMenuItem(title: String(localized: "Add a moment today")) { [weak self] in
          self?.applyMomentTodayPreset()
        })
      }
      menu.addItem(CaptureMenuItem(title: String(localized: "Reflection")) { [weak self] in
        self?.mutateDraft { value in
          value.destination = .journal
          value.body += "What stood out today?\n"
        }
      })
      menu.addItem(CaptureMenuItem(title: String(localized: "Insert clipboard text")) { [weak self] in
        if let text = NSPasteboard.general.string(forType: .string) {
          self?.mutateDraft { $0.body += text }
        }
      })
      menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    private func confirmDiscard() {
      let alert = NSAlert()
      alert.messageText = String(localized: "Discard this draft?")
      alert.alertStyle = .warning
      let discard = alert.addButton(withTitle: String(localized: "Discard"))
      discard.hasDestructiveAction = true
      alert.addButton(withTitle: String(localized: "Cancel"))
      let finishAlert: (NSApplication.ModalResponse) -> Void = { [weak self] response in
        guard response == .alertFirstButtonReturn else { return }
        self?.attempt { try self?.clear() }
      }
      if let window = view.window {
        alert.beginSheetModal(for: window, completionHandler: finishAlert)
      } else {
        finishAlert(alert.runModal())
      }
    }

    private func showAttachmentMenu(for name: String, from button: NSButton) {
      let menu = NSMenu()
      menu.addItem(CaptureMenuItem(title: String(localized: "Extract text")) { [weak self] in
        self?.extract(name)
      })
      menu.addItem(CaptureMenuItem(title: String(localized: "Remove")) { [weak self] in
        self?.mutateDraft { $0.files[name] = nil }
      })
      menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }

    // MARK: UI Sync

    private func syncUI() {
      isUpdatingControls = true
      defer { isUpdatingControls = false }

      savedLabel.isHidden = !(current != nil && saved == draft)
      let totalDrafts = rows.count + inbox.count + incoming.count
      let draftsTitle = String(localized: "Drafts (\(totalDrafts))")
      draftsButton.title = draftsTitle
      draftsButton.toolTip = draftsTitle

      if let seg = destinationKinds.firstIndex(of: draft.destination) {
        destinationControl.selectedSegment = seg
      }

      if bodyTextView.string != draft.body && !bodyTextView.hasMarkedText() {
        bodyTextView.string = draft.body
      }
      placeholderLabel.isHidden = !draft.body.isEmpty

      if let preview, w.kind != .journal, draft.destination == nil {
        suggestionButton.title = "Suggested · " + preview.suggestion.rawValue
        suggestionButton.isHidden = false
      } else {
        suggestionButton.isHidden = true
      }

      let showParse = draft.destination == w.kind && draft.append == nil && draft.batch != true
        && draft.title.isEmpty && w.kind == .tasks && (!recognized.isEmpty || draft.parse)
      parseCheckbox.isHidden = !showParse
      parseCheckbox.state = draft.parse ? .on : .off

      let showCrossApp = draft.destination != nil && draft.destination != w.kind
      crossAppLabel.isHidden = !showCrossApp
      if showCrossApp {
        crossAppLabel.stringValue =
          "Continue in Haru " + (draft.destination?.rawValue ?? "")
          + ". This draft stays in shared storage until received."
      }
      suggestionsStack.isHidden = suggestionButton.isHidden && parseCheckbox.isHidden && crossAppLabel.isHidden

      rebuildFilesStrip()

      let chevron = detailsExpanded ? "chevron.down" : "chevron.right"
      detailsToggle.image = NSImage(systemSymbolName: chevron, accessibilityDescription: nil)
      detailsContainer.isHidden = !detailsExpanded

      let showBatch = draft.destination == .tasks && draft.append == nil && draft.files.isEmpty
        && draft.title.isEmpty && draft.body.contains("\n")
      batchCheckbox.isHidden = !showBatch
      batchCheckbox.state = draft.batch == true ? .on : .off

      let showAppend = draft.destination == w.kind
      appendRow.isHidden = !showAppend
      if showAppend { rebuildAppendPopup() }

      prependCheckbox.isHidden = draft.append == nil
      prependCheckbox.state = draft.prepend == true ? .on : .off

      let showTitle = draft.append == nil && draft.destination != .journal && !draft.parse && draft.batch != true
      titleField.isHidden = !showTitle
      if titleField.stringValue != draft.title { titleField.stringValue = draft.title }
      if urlField.stringValue != draft.url { urlField.stringValue = draft.url }

      if let problem, !problem.isEmpty {
        problemLabel.stringValue = problem
        problemLabel.isHidden = false
      } else {
        problemLabel.isHidden = true
      }

      saveNewButton.isEnabled = draft.valid
      saveButton.isEnabled = draft.valid
      saveButton.title =
        draft.destination != nil && draft.destination != w.kind
        ? String(localized: "Continue")
        : (draft.append == nil ? String(localized: "Save") : String(localized: "Append"))
    }

    private func rebuildFilesStrip() {
      for subview in filesStack.arrangedSubviews {
        filesStack.removeArrangedSubview(subview)
        subview.removeFromSuperview()
      }
      let names = draft.files.keys.sorted()
      filesScroll.isHidden = names.isEmpty
      guard !names.isEmpty else { return }
      for name in names {
        let chip = CaptureActionButton(title: name, symbol: "paperclip") { [weak self] button in
          self?.showAttachmentMenu(for: name, from: button)
        }
        chip.toolTip = name
        filesStack.addArrangedSubview(chip)
      }
    }

    private func rebuildAppendPopup() {
      appendPopup.removeAllItems()
      var ids: [UUID?] = [nil]
      appendPopup.addItem(withTitle: "New " + w.kind.singular)
      for item in w.items where !item.trashed {
        ids.append(item.id)
        let title = item.name.isEmpty ? String(localized: "Untitled") : item.name
        let snippet = String(item.body.prefix(22)).trimmingCharacters(in: .whitespacesAndNewlines)
        appendPopup.addItem(withTitle: snippet.isEmpty ? title : "\(title) — \(snippet)")
      }
      appendOptionIDs = ids
      if let selectedIndex = ids.firstIndex(of: draft.append) {
        appendPopup.selectItem(at: selectedIndex)
      } else {
        appendPopup.selectItem(at: 0)
      }
    }

    // MARK: Domain Logic

    private func handleBodyEdited(_ value: String) {
      mutateDraft { draft in
        draft.body = value
        if !value.contains("\n") { draft.batch = nil }
      }
    }

    private func mutateDraft(_ update: (inout CaptureDraft) -> Void) {
      var next = draft
      update(&next)
      if !next.files.isEmpty { next.batch = nil }
      if !next.body.contains("\n") { next.batch = nil }
      guard next != draft else {
        syncUI()
        return
      }
      draft = next
      syncUI()
      scheduleDraftWork()
    }

    private func scheduleDraftWork() {
      guard started else { return }
      draftTask?.cancel()
      let snapshot = draft
      draftTask = Task { [weak self] in
        do { try await Task.sleep(for: .milliseconds(240)) } catch { return }
        guard let self, self.draft == snapshot else { return }
        self.preview =
          self.w.kind != .journal && snapshot.destination == nil && !snapshot.body.isEmpty
          ? try? CapturePlan.preview(snapshot.body) : nil
        let line = String(snapshot.body.prefix { !$0.isNewline })
        if self.w.kind == .tasks && snapshot.destination == .tasks {
          self.recognized =
            InputPlan.read(
              line, .tasks, "capture", self.w.inputOptions(references: line.contains("/blocked:")))?
            .spans.map(\.text) ?? []
        } else {
          self.recognized = []
        }
        self.attempt { try self.persist() }
        self.syncUI()
      }
    }

    private func attachVoice(_ bytes: Data, transcript: String) throws {
      var next = draft
      try next.attach(bytes, "Voice.m4a")
      if !transcript.isEmpty {
        next.body += (next.body.isEmpty ? "" : "\n") + transcript
      }
      draft = next
      syncUI()
      scheduleDraftWork()
    }

    private func attachFile(at file: URL) throws {
      let scoped = file.startAccessingSecurityScopedResource()
      defer { if scoped { file.stopAccessingSecurityScopedResource() } }
      let handle = try FileHandle(forReadingFrom: file)
      defer { try? handle.close() }
      let bytes = try handle.read(upToCount: 32 * 1024 * 1024 + 1) ?? Data()
      var next = draft
      try next.attach(bytes, file.lastPathComponent)
      next.batch = nil
      draft = next
      syncUI()
      scheduleDraftWork()
    }

    private func applyMomentTodayPreset() {
      let today = w.items.compactMap { $0 as? Entry }.filter {
        !$0.trashed && Calendar.current.isDateInToday($0.date)
      }.max { $0.modified < $1.modified }
      mutateDraft { value in
        value.destination = .journal
        value.append = today?.id
        value.revision = today?.revision
        value.body = Date().formatted(date: .omitted, time: .shortened) + "  " + value.body
      }
    }

    private func finish() {
      if let close {
        close()
      } else if presentingViewController != nil {
        dismiss(nil)
      } else {
        view.window?.close()
      }
    }

    private func attempt(_ work: () throws -> Void) {
      do { try work() } catch {
        problem = error.localizedDescription
        syncUI()
      }
    }

    private func refresh() {
      attempt { rows = try editingQueue.list() }
      attempt { inbox = try pending.list() }
      attempt { incoming = try routed.list() }
      syncUI()
    }

    private func start() {
      guard !privacy.locked else { return }
      draft.destination = w.kind
      #if HARU_APP_GROUPS && !HARU_LIVE_TEST
        if let queue = ShareInbox(app: w.kind.rawValue) {
          attempt {
            for file in try queue.pending() {
              guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent) else {
                continue
              }
              if !(try editingQueue.list()).contains(where: { $0.id == id }) {
                let content = try queue.read(file)
                let shared = CaptureDraft(
                  id: id, body: content.text, url: content.source, files: content.files,
                  destination: w.kind)
                _ = try editingQueue.save(shared)
              }
              try FileManager.default.removeItem(at: file)
            }
          }
        }
      #endif
      refresh()
      if let first = incoming.first {
        attempt { try load(first, routed) }
      } else if let first = rows.first {
        attempt { try load(first, editingQueue) }
      } else {
        syncUI()
      }
    }

    private func load(_ item: CaptureRow, _ source: CaptureQueue) throws {
      if source == editingQueue && current?.id == item.id { return }
      try persist()
      var value = try source.read(item)
      if source == routed {
        value.destination = w.kind
        if w.kind == .journal && !value.title.isEmpty {
          value.body = value.title + "\n" + value.body
          value.title = ""
        }
      }
      if source == editingQueue {
        current = item
      } else if source.store == editingQueue.store {
        current = try editingQueue.save(value, replacing: item)
      } else {
        let local: CaptureRow
        if let existing = try editingQueue.list().first(where: { $0.id == value.id }) {
          guard try editingQueue.read(existing) == value else {
            throw LibraryProtection.Failure(
              "Another copy was edited. Review the unfinished draft first.")
          }
          local = existing
        } else {
          local = try editingQueue.save(value)
        }
        current = local
        draft = value
        saved = value
        try source.remove(item)
      }
      draft = value
      saved = value
      problem = nil
      focusBody()
      refresh()
    }

    private func persist() throws {
      guard saved != draft else { return }
      if draft.empty {
        if let current {
          try editingQueue.remove(current)
          self.current = nil
        }
        saved = nil
        return
      }
      current = try editingQueue.save(draft, replacing: current)
      saved = draft
      rows = try editingQueue.list()
    }

    private func clear(remove: Bool = true) throws {
      if remove, let current { try editingQueue.remove(current) }
      current = nil
      saved = nil
      draft = CaptureDraft(destination: w.kind)
      preview = nil
      recognized = []
      problem = nil
      focusBody()
      refresh()
    }

    private func save(_ more: Bool) {
      problem = nil
      attempt {
        guard !privacy.locked else { throw CocoaError(.fileWriteNoPermission) }
        try persist()
        if draft.destination == w.kind {
          guard !w.hasDrafts else {
            throw LibraryProtection.Failure("Finish saving your current edits before capturing.")
          }
          let item = try draft.commit(w.kind, as: Record.self)
          try clear()
          w.reload()
          if !more {
            finish()
            open(item)
          }
        } else {
          guard w.kind != .journal || draft.destination == nil else {
            throw CocoaError(.fileWriteNoPermission)
          }
          let target = draft.destination
          if let target, !target.isInstalled {
            throw LibraryProtection.Failure(
              "Haru " + target.rawValue + " is unavailable. Your draft is saved here.")
          }
          let queue = target.map { CaptureQueue(kind: .tasks, name: $0.rawValue) } ?? pending
          let moving = queue.store == editingQueue.store
          if !moving, let prior = try queue.list().first(where: { $0.id == draft.id }) {
            guard try queue.read(prior) == draft else {
              throw LibraryProtection.Failure(
                "A different version is queued. Review that draft first.")
            }
          } else {
            _ = try queue.save(draft, replacing: moving ? current : nil)
          }
          try clear(remove: !moving)
          if !more, let target, let url = URL(string: target.scheme + "://capture") {
            if !NSWorkspace.shared.open(url) {
              w.error =
                "Draft queued. Open Quick Capture in Haru " + target.rawValue + " to finish."
            }
          }
          if !more { finish() }
        }
      }
    }

    private func extract(_ name: String) {
      guard let data = draft.files[name] else { return }
      let id = draft.id
      Task { [weak self] in
        do {
          let text = try await Task.detached { try TextRecognition.extract(data) }.value
          guard let self, self.draft.id == id, !self.privacy.locked else { return }
          self.mutateDraft { value in
            value.body += (value.body.isEmpty ? "" : "\n") + text
          }
        } catch {
          self?.problem = error.localizedDescription
          self?.syncUI()
        }
      }
    }
  }

  // MARK: - macOS Helper Views & Coordinators

  private class CaptureSurfaceView: NSView {
    var backgroundColorProvider: (() -> NSColor)?
    var borderColorProvider: (() -> NSColor)?

    override init(frame frameRect: NSRect) {
      super.init(frame: frameRect)
      wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      applyColors()
    }

    override func layout() {
      super.layout()
      applyColors()
    }

    private func applyColors() {
      effectiveAppearance.performAsCurrentDrawingAppearance {
        if let bg = backgroundColorProvider?() {
          layer?.backgroundColor = bg.cgColor
        }
        if let border = borderColorProvider?() {
          layer?.borderColor = border.cgColor
        }
      }
    }
  }

  private final class MacCaptureDropView: CaptureSurfaceView {
    private let onDropText: (String) -> Void

    init(onDropText: @escaping (String) -> Void) {
      self.onDropText = onDropText
      super.init(frame: .zero)
      registerForDraggedTypes([.string])
    }

    required init?(coder: NSCoder) { nil }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
      sender.draggingPasteboard.canReadObject(forClasses: [NSString.self], options: nil) ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
      guard let strings = sender.draggingPasteboard.readObjects(forClasses: [NSString.self], options: nil) as? [String],
        !strings.isEmpty
      else { return false }
      onDropText(strings.joined(separator: "\n"))
      return true
    }
  }

  private final class CaptureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, handler: @escaping () -> Void) {
      self.handler = handler
      super.init(title: title, action: #selector(invoke), keyEquivalent: "")
      target = self
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func invoke() { handler() }
  }

  private final class CaptureActionButton: NSButton {
    private let handler: (NSButton) -> Void

    init(title: String, symbol: String, handler: @escaping (NSButton) -> Void) {
      self.handler = handler
      super.init(frame: .zero)
      bezelStyle = .rounded
      controlSize = .small
      self.title = title
      self.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      self.imagePosition = .imageLeading
      self.target = self
      self.action = #selector(invoke)
    }

    required init?(coder: NSCoder) { nil }

    @objc private func invoke() { handler(self) }
  }

  @MainActor
  private final class MacCaptureFieldDelegate: NSObject, NSTextFieldDelegate {
    private let onChange: (NSTextField) -> Void

    init(onChange: @escaping (NSTextField) -> Void) {
      self.onChange = onChange
    }

    func controlTextDidChange(_ obj: Notification) {
      guard let field = obj.object as? NSTextField else { return }
      onChange(field)
    }
  }

  @MainActor
  private final class MacCaptureBodyCoordinator: NSObject, NSTextViewDelegate {
    private let completion: InputCompletionController
    private let onChange: (String) -> Void
    private let onCancel: () -> Void
    weak var textView: NSTextView?
    private var observers = [NSObjectProtocol]()

    init(
      completion: InputCompletionController,
      onChange: @escaping (String) -> Void,
      onCancel: @escaping () -> Void
    ) {
      self.completion = completion
      self.onChange = onChange
      self.onCancel = onCancel
    }

    deinit {
      for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    private func adapter() -> TaskTitleEditorAdapter {
      TaskTitleEditorAdapter(
        snapshot: { [weak self] in
          guard let view = self?.textView else { return nil }
          return TaskTitleEditorSnapshot(
            text: view.string, selection: view.selectedRange(), isComposing: view.hasMarkedText())
        },
        replace: { [weak self] range, replacement in
          guard let self, let view = self.textView, let storage = view.textStorage,
            range.location != NSNotFound, NSMaxRange(range) <= storage.length,
            view.shouldChangeText(in: range, replacementString: replacement)
          else { return false }
          storage.replaceCharacters(in: range, with: replacement)
          view.didChangeText()
          view.setSelectedRange(
            NSRange(location: range.location + (replacement as NSString).length, length: 0))
          self.onChange(view.string)
          return true
        },
        undoManager: { [weak self] in self?.textView?.undoManager }
      )
    }

    private func notifyViewport(_ view: NSTextView) {
      completion.titleFieldViewportDidChange(
        anchorRect: TaskTitleField.caretAnchorRect(in: view), in: view)
    }

    private func installObservers(for view: NSTextView) {
      guard view.window != nil, observers.isEmpty else { return }
      let center = NotificationCenter.default
      if let window = view.window {
        observers.append(
          center.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main) {
            [weak self, weak view] _ in
            MainActor.assumeIsolated {
              guard let self, let view else { return }
              self.notifyViewport(view)
            }
          })
      }
      var seen = Set<ObjectIdentifier>()
      var ancestor: NSView? = view
      while let current = ancestor {
        ancestor = current.superview
        guard let clip = (current as? NSScrollView)?.contentView ?? (current as? NSClipView),
          seen.insert(ObjectIdentifier(clip)).inserted else { continue }
        clip.postsBoundsChangedNotifications = true
        observers.append(
          center.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) {
            [weak self, weak view] _ in
            MainActor.assumeIsolated {
              guard let self, let view else { return }
              self.notifyViewport(view)
            }
          })
      }
      view.postsFrameChangedNotifications = true
      observers.append(
        center.addObserver(forName: NSView.frameDidChangeNotification, object: view, queue: .main) {
          [weak self, weak view] _ in
          MainActor.assumeIsolated {
            guard let self, let view else { return }
            self.notifyViewport(view)
          }
        })
    }

    private func removeObservers() {
      for observer in observers { NotificationCenter.default.removeObserver(observer) }
      observers.removeAll()
    }

    func textDidBeginEditing(_ notification: Notification) {
      if let view = notification.object as? NSTextView {
        textView = view
        installObservers(for: view)
      }
    }

    func textDidEndEditing(_ notification: Notification) {
      removeObservers()
      completion.titleFieldDidEndEditing()
    }

    func textDidChange(_ notification: Notification) {
      guard let view = notification.object as? NSTextView else { return }
      textView = view
      installObservers(for: view)
      let composing = view.hasMarkedText()
      if !composing { onChange(view.string) }
      completion.titleFieldDidChange(
        text: view.string,
        selection: view.selectedRange(),
        isComposing: composing,
        anchorRect: TaskTitleField.caretAnchorRect(in: view),
        in: view,
        editor: adapter()
      )
    }

    func textViewDidChangeSelection(_ notification: Notification) {
      guard let view = notification.object as? NSTextView else { return }
      completion.titleFieldSelectionDidChange(
        text: view.string, selection: view.selectedRange(), isComposing: view.hasMarkedText())
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
      guard !textView.hasMarkedText() else { return false }
      switch commandSelector {
      case #selector(NSResponder.moveUp(_:)):
        return completion.titleFieldHandleKey(.up)
      case #selector(NSResponder.moveDown(_:)):
        return completion.titleFieldHandleKey(.down)
      case #selector(NSResponder.insertTab(_:)):
        return completion.titleFieldHandleKey(.tab)
      case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertLineBreak(_:)):
        return completion.titleFieldHandleKey(.enter)
      case #selector(NSResponder.cancelOperation(_:)):
        if completion.titleFieldHandleKey(.escape) { return true }
        onCancel()
        return true
      default:
        return false
      }
    }
  }

#else

  // MARK: - iOS Capture Composer

  @MainActor
  final class CaptureComposer<Record: Entity>: UIViewController, UIDocumentPickerDelegate,
    UIDropInteractionDelegate
  {
    private let w: Library<Record>
    private let open: (Record) -> Void
    private let close: (() -> Void)?
    private let privacy = Privacy.shared
    private let completion = InputCompletionController()

    private var draft = CaptureDraft()
    private var saved: CaptureDraft?
    private var current: CaptureRow?
    private var rows = [CaptureRow]()
    private var inbox = [CaptureRow]()
    private var incoming = [CaptureRow]()
    private var problem: String?
    private var started = false
    private var detailsExpanded = false
    private var preview: CapturePlan?
    private var recognized = [String]()

    private var draftTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()
    private var appObservers = [NSObjectProtocol]()
    private var isUpdatingControls = false

    // MARK: Subviews
    private let scrollView = UIScrollView()
    private let rootStack = UIStackView()
    private let savedLabel = UILabel()
    private let draftsButton = UIButton(type: .system)
    private let destinationControl = UISegmentedControl()
    private var destinationKinds = [Kind?]()

    private let editorBox = UIView()
    private let bodyTextView = UITextView()
    private let placeholderLabel = UILabel()
    private var bodyCoordinator: IOSCaptureBodyCoordinator?

    private let suggestionsStack = UIStackView()
    private let suggestionButton = UIButton(type: .system)
    private let parseRow = UIStackView()
    private let parseSwitch = UISwitch()
    private let crossAppLabel = UILabel()

    private let filesScroll = UIScrollView()
    private let filesStack = UIStackView()

    private let detailsToggle = UIButton(type: .system)
    private let detailsContainer = UIStackView()
    private let batchRow = UIStackView()
    private let batchSwitch = UISwitch()
    private let appendRow = UIStackView()
    private let appendButton = UIButton(type: .system)
    private let prependRow = UIStackView()
    private let prependSwitch = UISwitch()
    private let titleField = UITextField()
    private let urlField = UITextField()

    private let problemLabel = UILabel()

    private let actionsBar = UIStackView()
    private let presetsButton = UIButton(type: .system)
    private let saveNewButton = UIButton(type: .system)
    private let saveButton = UIButton(type: .system)

    private var editingQueue: CaptureQueue { .init(kind: w.kind, name: "editing") }
    private var pending: CaptureQueue {
      .init(kind: w.kind == .journal ? .journal : .tasks, name: "inbox")
    }
    private var routed: CaptureQueue { .init(kind: .tasks, name: w.kind.rawValue) }

    init(w: Library<Record>, open: @escaping (Record) -> Void, close: (() -> Void)? = nil) {
      self.w = w
      self.open = open
      self.close = close
      super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    deinit {
      draftTask?.cancel()
      for observer in appObservers { NotificationCenter.default.removeObserver(observer) }
    }

    override var keyCommands: [UIKeyCommand]? {
      [
        UIKeyCommand(input: "\r", modifierFlags: .command, action: #selector(handleSave)),
        UIKeyCommand(input: "\r", modifierFlags: [.command, .shift], action: #selector(handleSaveAndNew)),
        UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(handleClose)),
      ]
    }

    override func viewDidLoad() {
      super.viewDidLoad()
      view.backgroundColor = HaruColors.surfaceBase
      view.addInteraction(UIDropInteraction(delegate: self))
      buildLayout()
      observeEnvironment()
    }

    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      completion.configure(
        domain: w.kind, surface: w.kind == .tasks ? "capture" : "body"
      ) { [weak self] references in
        self?.w.inputOptions(references: references) ?? []
      }
      guard !started else { return }
      started = true
      start()
      bodyTextView.becomeFirstResponder()
    }

    override func viewWillDisappear(_ animated: Bool) {
      super.viewWillDisappear(animated)
      draftTask?.cancel()
      completion.dismiss()
      do { try persist() } catch { w.error = error.localizedDescription }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
      super.traitCollectionDidChange(previousTraitCollection)
      editorBox.layer.borderColor = HaruColors.borderSubtle.cgColor
      titleField.layer.borderColor = HaruColors.borderSubtle.cgColor
      urlField.layer.borderColor = HaruColors.borderSubtle.cgColor
    }

    // MARK: Layout

    private func buildLayout() {
      scrollView.keyboardDismissMode = .interactive
      scrollView.alwaysBounceVertical = true
      scrollView.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(scrollView)

      rootStack.axis = .vertical
      rootStack.alignment = .fill
      rootStack.spacing = 12
      rootStack.translatesAutoresizingMaskIntoConstraints = false
      scrollView.addSubview(rootStack)

      actionsBar.axis = .horizontal
      actionsBar.alignment = .center
      actionsBar.spacing = 8
      actionsBar.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(actionsBar)

      let guide = view.safeAreaLayoutGuide
      NSLayoutConstraint.activate([
        scrollView.topAnchor.constraint(equalTo: guide.topAnchor),
        scrollView.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
        scrollView.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
        scrollView.bottomAnchor.constraint(equalTo: actionsBar.topAnchor, constant: -8),

        rootStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 16),
        rootStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -16),
        rootStack.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: 16),
        rootStack.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -16),

        actionsBar.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
        actionsBar.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
        actionsBar.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -10),
        actionsBar.heightAnchor.constraint(greaterThanOrEqualToConstant: HaruMetrics.controlHeight),
      ])

      buildHeader()
      buildWriter()
      buildSuggestions()
      buildDetails()
      buildActions()
      syncUI()
    }

    private func buildHeader() {
      let topBar = UIStackView()
      topBar.axis = .horizontal
      topBar.alignment = .center
      topBar.spacing = 8

      let closeButton = UIButton(type: .system)
      var closeConfig = UIButton.Configuration.plain()
      closeConfig.title = String(localized: "Close")
      closeButton.configuration = closeConfig
      closeButton.addTarget(self, action: #selector(handleClose), for: .touchUpInside)

      let spacer = UIView()
      spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

      savedLabel.text = String(localized: "Draft saved")
      savedLabel.font = .preferredFont(forTextStyle: .caption1)
      savedLabel.textColor = HaruColors.textSecondary
      savedLabel.isHidden = true

      draftsButton.showsMenuAsPrimaryAction = true

      topBar.addArrangedSubview(closeButton)
      topBar.addArrangedSubview(spacer)
      topBar.addArrangedSubview(savedLabel)
      topBar.addArrangedSubview(draftsButton)
      rootStack.addArrangedSubview(topBar)

      destinationKinds = [nil] + (w.kind == .journal ? [] : [Kind.tasks, Kind.notes]) + [Kind.journal]
      let titles = [w.kind == .journal ? String(localized: "Private inbox") : String(localized: "Inbox")]
        + (w.kind == .journal ? [] : [String(localized: "Task"), String(localized: "Note")])
        + [String(localized: "Journal")]
      for (index, title) in titles.enumerated() {
        destinationControl.insertSegment(withTitle: title, at: index, animated: false)
      }
      destinationControl.accessibilityLabel = String(localized: "Save to")
      destinationControl.addTarget(self, action: #selector(destinationChanged(_:)), for: .valueChanged)
      rootStack.addArrangedSubview(destinationControl)
    }

    private func buildWriter() {
      editorBox.backgroundColor = HaruColors.surfaceInput
      editorBox.layer.cornerRadius = HaruMetrics.cornerRadius
      editorBox.layer.borderWidth = HaruMetrics.borderWidth
      editorBox.layer.borderColor = HaruColors.borderSubtle.cgColor
      editorBox.translatesAutoresizingMaskIntoConstraints = false

      bodyTextView.backgroundColor = .clear
      bodyTextView.font = .preferredFont(forTextStyle: .body)
      bodyTextView.textColor = HaruColors.textPrimary
      bodyTextView.isScrollEnabled = true
      bodyTextView.textContainerInset = UIEdgeInsets(
        top: HaruMetrics.inputVerticalPadding,
        left: HaruMetrics.inputHorizontalPadding - 4,
        bottom: HaruMetrics.inputVerticalPadding,
        right: HaruMetrics.inputHorizontalPadding - 4
      )
      bodyTextView.accessibilityLabel = String(localized: "Text to capture")
      bodyTextView.translatesAutoresizingMaskIntoConstraints = false

      let coordinator = IOSCaptureBodyCoordinator(completion: completion) { [weak self] text in
        self?.handleBodyEdited(text)
      }
      bodyCoordinator = coordinator
      bodyTextView.delegate = coordinator

      placeholderLabel.text = String(localized: "What’s on your mind?")
      placeholderLabel.font = .preferredFont(forTextStyle: .body)
      placeholderLabel.textColor = HaruColors.textTertiary
      placeholderLabel.isUserInteractionEnabled = false
      placeholderLabel.translatesAutoresizingMaskIntoConstraints = false

      editorBox.addSubview(bodyTextView)
      editorBox.addSubview(placeholderLabel)
      NSLayoutConstraint.activate([
        bodyTextView.topAnchor.constraint(equalTo: editorBox.topAnchor),
        bodyTextView.bottomAnchor.constraint(equalTo: editorBox.bottomAnchor),
        bodyTextView.leadingAnchor.constraint(equalTo: editorBox.leadingAnchor),
        bodyTextView.trailingAnchor.constraint(equalTo: editorBox.trailingAnchor),
        placeholderLabel.topAnchor.constraint(equalTo: editorBox.topAnchor, constant: HaruMetrics.inputVerticalPadding),
        placeholderLabel.leadingAnchor.constraint(equalTo: editorBox.leadingAnchor, constant: HaruMetrics.inputHorizontalPadding + 1),
        editorBox.heightAnchor.constraint(greaterThanOrEqualToConstant: 120),
        editorBox.heightAnchor.constraint(lessThanOrEqualToConstant: 240),
      ])

      rootStack.addArrangedSubview(editorBox)
    }

    private func buildSuggestions() {
      suggestionsStack.axis = .vertical
      suggestionsStack.alignment = .fill
      suggestionsStack.spacing = 8

      var sugConfig = UIButton.Configuration.tinted()
      sugConfig.cornerStyle = .capsule
      sugConfig.buttonSize = .small
      suggestionButton.configuration = sugConfig
      suggestionButton.contentHorizontalAlignment = .leading
      suggestionButton.addTarget(self, action: #selector(applySuggestedDestination), for: .touchUpInside)
      suggestionButton.isHidden = true

      configureSwitchRow(parseRow, title: String(localized: "Apply task details"), control: parseSwitch, action: #selector(parseToggled(_:)))
      parseRow.isHidden = true

      crossAppLabel.font = .preferredFont(forTextStyle: .caption1)
      crossAppLabel.textColor = HaruColors.textSecondary
      crossAppLabel.numberOfLines = 0
      crossAppLabel.isHidden = true

      suggestionsStack.addArrangedSubview(suggestionButton)
      suggestionsStack.addArrangedSubview(parseRow)
      suggestionsStack.addArrangedSubview(crossAppLabel)
      rootStack.addArrangedSubview(suggestionsStack)
    }

    private func buildDetails() {
      filesScroll.showsHorizontalScrollIndicator = false
      filesScroll.translatesAutoresizingMaskIntoConstraints = false
      filesStack.axis = .horizontal
      filesStack.alignment = .center
      filesStack.spacing = 6
      filesStack.translatesAutoresizingMaskIntoConstraints = false
      filesScroll.addSubview(filesStack)
      NSLayoutConstraint.activate([
        filesStack.topAnchor.constraint(equalTo: filesScroll.contentLayoutGuide.topAnchor),
        filesStack.bottomAnchor.constraint(equalTo: filesScroll.contentLayoutGuide.bottomAnchor),
        filesStack.leadingAnchor.constraint(equalTo: filesScroll.contentLayoutGuide.leadingAnchor),
        filesStack.trailingAnchor.constraint(equalTo: filesScroll.contentLayoutGuide.trailingAnchor),
        filesStack.heightAnchor.constraint(equalTo: filesScroll.frameLayoutGuide.heightAnchor),
        filesScroll.heightAnchor.constraint(equalToConstant: 36),
      ])
      filesScroll.isHidden = true
      rootStack.addArrangedSubview(filesScroll)

      var toggleConfig = UIButton.Configuration.plain()
      toggleConfig.title = String(localized: "Details")
      toggleConfig.imagePadding = 6
      toggleConfig.baseForegroundColor = HaruColors.textSecondary
      toggleConfig.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0)
      detailsToggle.configuration = toggleConfig
      detailsToggle.contentHorizontalAlignment = .leading
      detailsToggle.addTarget(self, action: #selector(toggleDetails), for: .touchUpInside)
      rootStack.addArrangedSubview(detailsToggle)

      detailsContainer.axis = .vertical
      detailsContainer.alignment = .fill
      detailsContainer.spacing = 10
      detailsContainer.isHidden = true

      configureSwitchRow(batchRow, title: String(localized: "One task per line"), control: batchSwitch, action: #selector(batchToggled(_:)))
      detailsContainer.addArrangedSubview(batchRow)

      appendRow.axis = .horizontal
      appendRow.alignment = .center
      appendRow.spacing = 8
      let appendLabel = UILabel()
      appendLabel.text = String(localized: "Append to")
      appendLabel.font = .preferredFont(forTextStyle: .subheadline)
      appendLabel.textColor = HaruColors.textSecondary
      appendLabel.setContentHuggingPriority(.required, for: .horizontal)
      appendButton.showsMenuAsPrimaryAction = true
      appendButton.contentHorizontalAlignment = .trailing
      appendButton.accessibilityLabel = String(localized: "Append to")
      appendRow.addArrangedSubview(appendLabel)
      appendRow.addArrangedSubview(appendButton)
      detailsContainer.addArrangedSubview(appendRow)

      configureSwitchRow(prependRow, title: String(localized: "Insert at beginning"), control: prependSwitch, action: #selector(prependToggled(_:)))
      detailsContainer.addArrangedSubview(prependRow)

      configureTextField(titleField, placeholder: String(localized: "Optional title"), action: #selector(titleFieldChanged(_:)))
      detailsContainer.addArrangedSubview(titleField)

      configureTextField(urlField, placeholder: String(localized: "Source URL"), action: #selector(urlFieldChanged(_:)))
      urlField.keyboardType = .URL
      urlField.autocapitalizationType = .none
      urlField.autocorrectionType = .no
      detailsContainer.addArrangedSubview(urlField)

      rootStack.addArrangedSubview(detailsContainer)

      problemLabel.font = .preferredFont(forTextStyle: .caption1)
      problemLabel.textColor = HaruColors.validationError
      problemLabel.numberOfLines = 0
      problemLabel.isHidden = true
      rootStack.addArrangedSubview(problemLabel)
    }

    private func configureSwitchRow(_ row: UIStackView, title: String, control: UISwitch, action: Selector) {
      row.axis = .horizontal
      row.alignment = .center
      row.spacing = 8
      let label = UILabel()
      label.text = title
      label.font = .preferredFont(forTextStyle: .callout)
      label.textColor = HaruColors.textPrimary
      control.addTarget(self, action: action, for: .valueChanged)
      row.addArrangedSubview(label)
      row.addArrangedSubview(control)
    }

    private func configureTextField(_ field: UITextField, placeholder: String, action: Selector) {
      field.placeholder = placeholder
      field.font = .preferredFont(forTextStyle: .body)
      field.textColor = HaruColors.textPrimary
      field.backgroundColor = HaruColors.surfaceInput
      field.layer.cornerRadius = HaruMetrics.cornerRadius
      field.layer.borderWidth = HaruMetrics.borderWidth
      field.layer.borderColor = HaruColors.borderSubtle.cgColor
      field.leftView = UIView(frame: CGRect(x: 0, y: 0, width: HaruMetrics.inputHorizontalPadding, height: 1))
      field.leftViewMode = .always
      field.rightView = UIView(frame: CGRect(x: 0, y: 0, width: HaruMetrics.inputHorizontalPadding, height: 1))
      field.rightViewMode = .always
      field.heightAnchor.constraint(greaterThanOrEqualToConstant: HaruMetrics.controlHeight).isActive = true
      field.addTarget(self, action: action, for: .editingChanged)
    }

    private func buildActions() {
      let voiceButton = makeIconButton(symbol: "mic", label: String(localized: "Record audio"), action: #selector(openVoiceRecorder))
      let attachButton = makeIconButton(symbol: "paperclip", label: String(localized: "Attach"), action: #selector(importFile))

      let mobileCapture = MobileCapture(
        owner: self,
        insert: { [weak self] data, name in
          self?.attempt { try self?.attachRaw(data, name: name) }
        },
        failed: { [weak self] message in
          self?.problem = message
          self?.syncUI()
        }
      )
      if var cfg = mobileCapture.configuration {
        cfg.title = nil
        cfg.imagePadding = 0
        mobileCapture.configuration = cfg
      }
      mobileCapture.accessibilityLabel = String(localized: "Scan or draw")

      var presetConfig = UIButton.Configuration.tinted()
      presetConfig.image = UIImage(systemName: "wand.and.stars")
      presetsButton.configuration = presetConfig
      presetsButton.accessibilityLabel = String(localized: "Presets")
      presetsButton.showsMenuAsPrimaryAction = true
      presetsButton.menu = buildPresetsMenu()

      let spacer = UIView()
      spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

      var saveNewConfig = UIButton.Configuration.tinted()
      saveNewConfig.image = UIImage(systemName: "plus.square.on.square")
      saveNewButton.configuration = saveNewConfig
      saveNewButton.accessibilityLabel = String(localized: "Save & New")
      saveNewButton.addTarget(self, action: #selector(handleSaveAndNew), for: .touchUpInside)

      var saveConfig = UIButton.Configuration.filled()
      saveConfig.baseBackgroundColor = HaruColors.accent
      saveConfig.baseForegroundColor = HaruColors.onPrimaryAction
      saveButton.configuration = saveConfig
      saveButton.addTarget(self, action: #selector(handleSave), for: .touchUpInside)

      actionsBar.addArrangedSubview(voiceButton)
      actionsBar.addArrangedSubview(attachButton)
      actionsBar.addArrangedSubview(mobileCapture)
      actionsBar.addArrangedSubview(presetsButton)
      actionsBar.addArrangedSubview(spacer)
      actionsBar.addArrangedSubview(saveNewButton)
      actionsBar.addArrangedSubview(saveButton)
    }

    private func makeIconButton(symbol: String, label: String, action: Selector) -> UIButton {
      let button = UIButton(type: .system)
      var config = UIButton.Configuration.tinted()
      config.image = UIImage(systemName: symbol)
      button.configuration = config
      button.accessibilityLabel = label
      button.addTarget(self, action: action, for: .touchUpInside)
      return button
    }

    private func observeEnvironment() {
      privacy.$locked.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] locked in
        guard let self, locked else { return }
        self.attempt { try self.persist() }
        self.finish()
      }.store(in: &cancellables)

      let center = NotificationCenter.default
      appObservers.append(
        center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated {
            self?.attempt { try self?.persist() }
          }
        })
      appObservers.append(
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated {
            self?.refresh()
          }
        })
    }

    // MARK: Actions

    @objc private func handleClose() {
      attempt {
        try persist()
        finish()
      }
    }

    @objc private func destinationChanged(_ sender: UISegmentedControl) {
      guard destinationKinds.indices.contains(sender.selectedSegmentIndex) else { return }
      let target = destinationKinds[sender.selectedSegmentIndex]
      mutateDraft { value in
        value.destination = target
        if target != w.kind {
          value.append = nil
          value.revision = nil
        }
        if target != .tasks {
          value.parse = false
          value.batch = nil
        }
      }
    }

    @objc private func applySuggestedDestination() {
      guard let suggestion = preview?.suggestion else { return }
      mutateDraft { value in
        value.destination = suggestion
        if suggestion != w.kind {
          value.append = nil
          value.revision = nil
        }
        if suggestion != .tasks {
          value.parse = false
          value.batch = nil
        }
      }
    }

    @objc private func parseToggled(_ sender: UISwitch) {
      mutateDraft { $0.parse = sender.isOn }
    }

    @objc private func toggleDetails() {
      detailsExpanded.toggle()
      syncUI()
    }

    @objc private func batchToggled(_ sender: UISwitch) {
      mutateDraft { value in
        value.batch = sender.isOn
        value.parse = false
      }
    }

    @objc private func prependToggled(_ sender: UISwitch) {
      mutateDraft { $0.prepend = sender.isOn }
    }

    @objc private func titleFieldChanged(_ sender: UITextField) {
      guard !isUpdatingControls else { return }
      mutateDraft { $0.title = sender.text ?? "" }
    }

    @objc private func urlFieldChanged(_ sender: UITextField) {
      guard !isUpdatingControls else { return }
      mutateDraft { $0.url = sender.text ?? "" }
    }

    @objc private func handleSave() { save(false) }
    @objc private func handleSaveAndNew() { save(true) }

    @objc private func openVoiceRecorder() {
      let controller = VoiceAttachment(onSave: { [weak self] bytes, transcript in
        guard let self else { return }
        try self.attachVoice(bytes, transcript: transcript)
      })
      present(controller, animated: true)
    }

    @objc private func importFile() {
      let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.data])
      picker.delegate = self
      picker.allowsMultipleSelection = false
      present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
      guard let file = urls.first else { return }
      attempt { try attachFile(at: file) }
    }

    // MARK: UIDropInteractionDelegate

    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
      session.canLoadObjects(ofClass: NSString.self)
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
      UIDropProposal(operation: .copy)
    }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
      session.loadObjects(ofClass: NSString.self) { [weak self] items in
        let strings = items.compactMap { $0 as? String }
        guard !strings.isEmpty else { return }
        Task { @MainActor in
          self?.mutateDraft { $0.body += strings.joined(separator: "\n") }
        }
      }
    }

    // MARK: Menus

    private func buildDraftsMenu() -> UIMenu {
      var children = [UIMenuElement]()
      if !rows.isEmpty {
        children.append(buildQueueMenu(title: String(localized: "Unfinished"), items: rows, queue: editingQueue))
      }
      if !inbox.isEmpty {
        children.append(buildQueueMenu(
          title: w.kind == .journal ? String(localized: "Private inbox") : String(localized: "Inbox"),
          items: inbox, queue: pending))
      }
      if !incoming.isEmpty {
        children.append(buildQueueMenu(title: String(localized: "Sent to ") + w.kind.rawValue, items: incoming, queue: routed))
      }
      if !draft.empty {
        children.append(UIAction(title: String(localized: "Discard draft"), attributes: .destructive) { [weak self] _ in
          self?.confirmDiscard()
        })
      }
      if children.isEmpty {
        children.append(UIAction(title: String(localized: "No drafts"), attributes: .disabled) { _ in })
      }
      return UIMenu(children: children)
    }

    private func buildQueueMenu(title: String, items: [CaptureRow], queue: CaptureQueue) -> UIMenu {
      let actions = items.map { item in
        let label = item.preview.isEmpty ? String(localized: "Attachment or untitled draft") : item.preview
        return UIAction(title: label) { [weak self] _ in
          self?.attempt { try self?.load(item, queue) }
        }
      }
      return UIMenu(title: title, options: .displayInline, children: actions)
    }

    private func buildPresetsMenu() -> UIMenu {
      var actions = [
        UIAction(title: String(localized: "Quick thought")) { [weak self] _ in
          self?.mutateDraft { $0.destination = nil }
        },
        UIAction(title: String(localized: "New draft")) { [weak self] _ in
          self?.attempt {
            try self?.persist()
            try self?.clear(remove: false)
          }
        },
        UIAction(title: String(localized: "Meeting notes")) { [weak self] _ in
          guard let self else { return }
          self.mutateDraft { value in
            value.destination = self.w.kind == .journal ? .journal : .notes
            value.body += "Meeting\n\nDecisions\n\nNext steps\n"
          }
        },
      ]
      if w.kind != .journal {
        actions.append(UIAction(title: String(localized: "Follow up tomorrow")) { [weak self] _ in
          self?.mutateDraft { value in
            value.destination = .tasks
            value.body += "Tomorrow "
            value.parse = true
          }
        })
      }
      if w.kind == .journal {
        actions.append(UIAction(title: String(localized: "Add a moment today")) { [weak self] _ in
          self?.applyMomentTodayPreset()
        })
      }
      actions.append(UIAction(title: String(localized: "Reflection")) { [weak self] _ in
        self?.mutateDraft { value in
          value.destination = .journal
          value.body += "What stood out today?\n"
        }
      })
      return UIMenu(children: actions)
    }

    private func buildAppendMenu() -> UIMenu {
      var actions = [
        UIAction(
          title: "New " + w.kind.singular,
          image: UIImage(systemName: "plus"),
          state: draft.append == nil ? .on : .off
        ) { [weak self] _ in
          self?.selectAppend(nil)
        }
      ]
      for item in w.items where !item.trashed {
        let title = item.name.isEmpty ? String(localized: "Untitled") : item.name
        let snippet = String(item.body.prefix(22)).trimmingCharacters(in: .whitespacesAndNewlines)
        actions.append(
          UIAction(
            title: title,
            subtitle: snippet.isEmpty ? nil : snippet,
            state: draft.append == item.id ? .on : .off
          ) { [weak self] _ in
            self?.selectAppend(item.id)
          }
        )
      }
      return UIMenu(children: actions)
    }

    private func selectAppend(_ id: UUID?) {
      mutateDraft { value in
        value.append = id
        value.revision = w.item(id)?.revision
        if id != nil {
          value.parse = false
          value.batch = nil
        } else {
          value.prepend = nil
        }
      }
    }

    private func confirmDiscard() {
      let alert = UIAlertController(title: String(localized: "Discard this draft?"), message: nil, preferredStyle: .actionSheet)
      alert.addAction(UIAlertAction(title: String(localized: "Discard"), style: .destructive) { [weak self] _ in
        self?.attempt { try self?.clear() }
      })
      alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
      alert.popoverPresentationController?.sourceView = draftsButton
      alert.popoverPresentationController?.sourceRect = draftsButton.bounds
      present(alert, animated: true)
    }

    // MARK: UI Sync

    private func syncUI() {
      isUpdatingControls = true
      defer { isUpdatingControls = false }

      isModalInPresentation = !draft.empty && saved != draft
      savedLabel.isHidden = !(current != nil && saved == draft)

      let totalDrafts = rows.count + inbox.count + incoming.count
      var draftsConfig = UIButton.Configuration.plain()
      draftsConfig.title = String(localized: "Drafts (\(totalDrafts))")
      draftsConfig.image = UIImage(systemName: "tray")
      draftsConfig.imagePadding = 6
      draftsButton.configuration = draftsConfig
      draftsButton.menu = buildDraftsMenu()

      if let seg = destinationKinds.firstIndex(of: draft.destination) {
        destinationControl.selectedSegmentIndex = seg
      }

      if bodyTextView.markedTextRange == nil && bodyTextView.text != draft.body {
        bodyTextView.text = draft.body
      }
      placeholderLabel.isHidden = !draft.body.isEmpty

      if let preview, w.kind != .journal, draft.destination == nil {
        var cfg = suggestionButton.configuration ?? .tinted()
        cfg.title = "Suggested · " + preview.suggestion.rawValue
        suggestionButton.configuration = cfg
        suggestionButton.isHidden = false
      } else {
        suggestionButton.isHidden = true
      }

      let showParse = draft.destination == w.kind && draft.append == nil && draft.batch != true
        && draft.title.isEmpty && w.kind == .tasks && (!recognized.isEmpty || draft.parse)
      parseRow.isHidden = !showParse
      parseSwitch.isOn = draft.parse

      let showCrossApp = draft.destination != nil && draft.destination != w.kind
      crossAppLabel.isHidden = !showCrossApp
      if showCrossApp {
        crossAppLabel.text =
          "Continue in Haru " + (draft.destination?.rawValue ?? "")
          + ". This draft stays in shared storage until received."
      }
      suggestionsStack.isHidden = suggestionButton.isHidden && parseRow.isHidden && crossAppLabel.isHidden

      rebuildFilesStrip()

      var detailsCfg = detailsToggle.configuration ?? .plain()
      detailsCfg.image = UIImage(systemName: detailsExpanded ? "chevron.down" : "chevron.right")
      detailsToggle.configuration = detailsCfg
      detailsContainer.isHidden = !detailsExpanded

      let showBatch = draft.destination == .tasks && draft.append == nil && draft.files.isEmpty
        && draft.title.isEmpty && draft.body.contains("\n")
      batchRow.isHidden = !showBatch
      batchSwitch.isOn = draft.batch == true

      let showAppend = draft.destination == w.kind
      appendRow.isHidden = !showAppend
      if showAppend {
        var cfg = UIButton.Configuration.gray()
        cfg.buttonSize = .small
        if let id = draft.append, let item = w.item(id) {
          cfg.title = item.name.isEmpty ? String(localized: "Untitled") : item.name
        } else {
          cfg.title = "New " + w.kind.singular
        }
        appendButton.configuration = cfg
        appendButton.menu = buildAppendMenu()
      }

      prependRow.isHidden = draft.append == nil
      prependSwitch.isOn = draft.prepend == true

      let showTitle = draft.append == nil && draft.destination != .journal && !draft.parse && draft.batch != true
      titleField.isHidden = !showTitle
      if titleField.text != draft.title { titleField.text = draft.title }
      if urlField.text != draft.url { urlField.text = draft.url }

      if let problem, !problem.isEmpty {
        problemLabel.text = problem
        problemLabel.isHidden = false
      } else {
        problemLabel.isHidden = true
      }

      saveNewButton.isEnabled = draft.valid
      saveButton.isEnabled = draft.valid
      var saveCfg = saveButton.configuration ?? .filled()
      saveCfg.title =
        draft.destination != nil && draft.destination != w.kind
        ? String(localized: "Continue")
        : (draft.append == nil ? String(localized: "Save") : String(localized: "Append"))
      saveButton.configuration = saveCfg
    }

    private func rebuildFilesStrip() {
      for subview in filesStack.arrangedSubviews {
        filesStack.removeArrangedSubview(subview)
        subview.removeFromSuperview()
      }
      let names = draft.files.keys.sorted()
      filesScroll.isHidden = names.isEmpty
      guard !names.isEmpty else { return }
      for name in names {
        let chip = UIButton(type: .system)
        var cfg = UIButton.Configuration.tinted()
        cfg.buttonSize = .small
        cfg.title = name
        cfg.image = UIImage(systemName: "paperclip")
        cfg.imagePadding = 4
        chip.configuration = cfg
        chip.showsMenuAsPrimaryAction = true
        chip.menu = UIMenu(children: [
          UIAction(title: String(localized: "Extract text")) { [weak self] _ in
            self?.extract(name)
          },
          UIAction(title: String(localized: "Remove"), attributes: .destructive) { [weak self] _ in
            self?.mutateDraft { $0.files[name] = nil }
          },
        ])
        filesStack.addArrangedSubview(chip)
      }
    }

    // MARK: Domain Logic

    private func handleBodyEdited(_ value: String) {
      mutateDraft { draft in
        draft.body = value
        if !value.contains("\n") { draft.batch = nil }
      }
    }

    private func mutateDraft(_ update: (inout CaptureDraft) -> Void) {
      var next = draft
      update(&next)
      if !next.files.isEmpty { next.batch = nil }
      if !next.body.contains("\n") { next.batch = nil }
      guard next != draft else {
        syncUI()
        return
      }
      draft = next
      syncUI()
      scheduleDraftWork()
    }

    private func scheduleDraftWork() {
      guard started else { return }
      draftTask?.cancel()
      let snapshot = draft
      draftTask = Task { [weak self] in
        do { try await Task.sleep(for: .milliseconds(240)) } catch { return }
        guard let self, self.draft == snapshot else { return }
        self.preview =
          self.w.kind != .journal && snapshot.destination == nil && !snapshot.body.isEmpty
          ? try? CapturePlan.preview(snapshot.body) : nil
        let line = String(snapshot.body.prefix { !$0.isNewline })
        if self.w.kind == .tasks && snapshot.destination == .tasks {
          self.recognized =
            InputPlan.read(
              line, .tasks, "capture", self.w.inputOptions(references: line.contains("/blocked:")))?
            .spans.map(\.text) ?? []
        } else {
          self.recognized = []
        }
        self.attempt { try self.persist() }
        self.syncUI()
      }
    }

    private func attachRaw(_ bytes: Data, name: String) throws {
      var next = draft
      try next.attach(bytes, name)
      next.batch = nil
      draft = next
      syncUI()
      scheduleDraftWork()
    }

    private func attachVoice(_ bytes: Data, transcript: String) throws {
      var next = draft
      try next.attach(bytes, "Voice.m4a")
      if !transcript.isEmpty {
        next.body += (next.body.isEmpty ? "" : "\n") + transcript
      }
      next.batch = nil
      draft = next
      syncUI()
      scheduleDraftWork()
    }

    private func attachFile(at file: URL) throws {
      let scoped = file.startAccessingSecurityScopedResource()
      defer { if scoped { file.stopAccessingSecurityScopedResource() } }
      let handle = try FileHandle(forReadingFrom: file)
      defer { try? handle.close() }
      let bytes = try handle.read(upToCount: 32 * 1024 * 1024 + 1) ?? Data()
      try attachRaw(bytes, name: file.lastPathComponent)
    }

    private func applyMomentTodayPreset() {
      let today = w.items.compactMap { $0 as? Entry }.filter {
        !$0.trashed && Calendar.current.isDateInToday($0.date)
      }.max { $0.modified < $1.modified }
      mutateDraft { value in
        value.destination = .journal
        value.append = today?.id
        value.revision = today?.revision
        value.body = Date().formatted(date: .omitted, time: .shortened) + "  " + value.body
      }
    }

    private func finish() {
      if let close {
        close()
      } else {
        dismiss(animated: true)
      }
    }

    private func attempt(_ work: () throws -> Void) {
      do { try work() } catch {
        problem = error.localizedDescription
        syncUI()
      }
    }

    private func refresh() {
      attempt { rows = try editingQueue.list() }
      attempt { inbox = try pending.list() }
      attempt { incoming = try routed.list() }
      syncUI()
    }

    private func start() {
      guard !privacy.locked else { return }
      draft.destination = w.kind
      #if HARU_APP_GROUPS && !HARU_LIVE_TEST
        if let queue = ShareInbox(app: w.kind.rawValue) {
          attempt {
            for file in try queue.pending() {
              guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent) else {
                continue
              }
              if !(try editingQueue.list()).contains(where: { $0.id == id }) {
                let content = try queue.read(file)
                let shared = CaptureDraft(
                  id: id, body: content.text, url: content.source, files: content.files,
                  destination: w.kind)
                _ = try editingQueue.save(shared)
              }
              try FileManager.default.removeItem(at: file)
            }
          }
        }
      #endif
      refresh()
      if let first = incoming.first {
        attempt { try load(first, routed) }
      } else if let first = rows.first {
        attempt { try load(first, editingQueue) }
      } else {
        syncUI()
      }
    }

    private func load(_ item: CaptureRow, _ source: CaptureQueue) throws {
      if source == editingQueue && current?.id == item.id { return }
      try persist()
      var value = try source.read(item)
      if source == routed {
        value.destination = w.kind
        if w.kind == .journal && !value.title.isEmpty {
          value.body = value.title + "\n" + value.body
          value.title = ""
        }
      }
      if source == editingQueue {
        current = item
      } else if source.store == editingQueue.store {
        current = try editingQueue.save(value, replacing: item)
      } else {
        let local: CaptureRow
        if let existing = try editingQueue.list().first(where: { $0.id == value.id }) {
          guard try editingQueue.read(existing) == value else {
            throw LibraryProtection.Failure(
              "Another copy was edited. Review the unfinished draft first.")
          }
          local = existing
        } else {
          local = try editingQueue.save(value)
        }
        current = local
        draft = value
        saved = value
        try source.remove(item)
      }
      draft = value
      saved = value
      problem = nil
      bodyTextView.becomeFirstResponder()
      refresh()
    }

    private func persist() throws {
      guard saved != draft else { return }
      if draft.empty {
        if let current {
          try editingQueue.remove(current)
          self.current = nil
        }
        saved = nil
        return
      }
      current = try editingQueue.save(draft, replacing: current)
      saved = draft
      rows = try editingQueue.list()
    }

    private func clear(remove: Bool = true) throws {
      if remove, let current { try editingQueue.remove(current) }
      current = nil
      saved = nil
      draft = CaptureDraft(destination: w.kind)
      preview = nil
      recognized = []
      problem = nil
      bodyTextView.becomeFirstResponder()
      refresh()
    }

    private func save(_ more: Bool) {
      problem = nil
      attempt {
        guard !privacy.locked else { throw CocoaError(.fileWriteNoPermission) }
        try persist()
        if draft.destination == w.kind {
          guard !w.hasDrafts else {
            throw LibraryProtection.Failure("Finish saving your current edits before capturing.")
          }
          let item = try draft.commit(w.kind, as: Record.self)
          try clear()
          w.reload()
          if !more {
            finish()
            open(item)
          }
        } else {
          guard w.kind != .journal || draft.destination == nil else {
            throw CocoaError(.fileWriteNoPermission)
          }
          let target = draft.destination
          if let target, !target.isInstalled {
            throw LibraryProtection.Failure(
              "Haru " + target.rawValue + " is unavailable. Your draft is saved here.")
          }
          let queue = target.map { CaptureQueue(kind: .tasks, name: $0.rawValue) } ?? pending
          let moving = queue.store == editingQueue.store
          if !moving, let prior = try queue.list().first(where: { $0.id == draft.id }) {
            guard try queue.read(prior) == draft else {
              throw LibraryProtection.Failure(
                "A different version is queued. Review that draft first.")
            }
          } else {
            _ = try queue.save(draft, replacing: moving ? current : nil)
          }
          try clear(remove: !moving)
          if !more, let target, let url = URL(string: target.scheme + "://capture") {
            UIApplication.shared.open(url) { [weak self] success in
              if !success {
                Task { @MainActor in
                  self?.w.error =
                    "Draft queued. Open Quick Capture in Haru " + target.rawValue + " to finish."
                }
              }
            }
          }
          if !more { finish() }
        }
      }
    }

    private func extract(_ name: String) {
      guard let data = draft.files[name] else { return }
      let id = draft.id
      Task { [weak self] in
        do {
          let text = try await Task.detached { try TextRecognition.extract(data) }.value
          guard let self, self.draft.id == id, !self.privacy.locked else { return }
          self.mutateDraft { value in
            value.body += (value.body.isEmpty ? "" : "\n") + text
          }
        } catch {
          self?.problem = error.localizedDescription
          self?.syncUI()
        }
      }
    }
  }

  // MARK: - iOS Body Coordinator

  @MainActor
  private final class IOSCaptureBodyCoordinator: NSObject, UITextViewDelegate {
    private let completion: InputCompletionController
    private let onChange: (String) -> Void
    private var observers = [NSObjectProtocol]()

    init(completion: InputCompletionController, onChange: @escaping (String) -> Void) {
      self.completion = completion
      self.onChange = onChange
    }

    deinit {
      for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    private func adapter(for view: UITextView) -> TaskTitleEditorAdapter {
      TaskTitleEditorAdapter(
        snapshot: { [weak view] in
          guard let view else { return nil }
          return TaskTitleEditorSnapshot(
            text: view.text ?? "", selection: view.selectedRange,
            isComposing: view.markedTextRange != nil)
        },
        replace: { [weak self, weak view] range, replacement in
          guard let self, let view, let current = view.text as NSString?,
            range.location != NSNotFound, NSMaxRange(range) <= current.length
          else { return false }
          if let start = view.position(from: view.beginningOfDocument, offset: range.location),
            let end = view.position(from: start, offset: range.length),
            let textRange = view.textRange(from: start, to: end)
          {
            view.replace(textRange, withText: replacement)
          } else {
            view.text = current.replacingCharacters(in: range, with: replacement)
          }
          view.selectedRange = NSRange(
            location: range.location + (replacement as NSString).length, length: 0)
          self.onChange(view.text)
          return true
        },
        undoManager: { [weak view] in view?.undoManager }
      )
    }

    private func notifyViewport(_ view: UITextView) {
      let caret = view.selectedTextRange.map { view.caretRect(for: $0.start) }
        ?? CGRect(x: 0, y: 0, width: 1, height: 24)
      completion.titleFieldViewportDidChange(anchorRect: caret, in: view)
    }

    private func installObservers(for view: UITextView) {
      removeObservers()
      let center = NotificationCenter.default
      observers.append(
        center.addObserver(forName: UIResponder.keyboardDidChangeFrameNotification, object: nil, queue: .main) {
          [weak self, weak view] _ in
          MainActor.assumeIsolated {
            guard let self, let view else { return }
            self.notifyViewport(view)
          }
        })
      observers.append(
        center.addObserver(forName: UIDevice.orientationDidChangeNotification, object: nil, queue: .main) {
          [weak self, weak view] _ in
          MainActor.assumeIsolated {
            guard let self, let view else { return }
            self.notifyViewport(view)
          }
        })
    }

    private func removeObservers() {
      for observer in observers { NotificationCenter.default.removeObserver(observer) }
      observers.removeAll()
    }

    func textViewDidBeginEditing(_ view: UITextView) {
      installObservers(for: view)
    }

    func textViewDidEndEditing(_ view: UITextView) {
      removeObservers()
      completion.titleFieldDidEndEditing()
    }

    func textViewDidChange(_ view: UITextView) {
      let composing = view.markedTextRange != nil
      if !composing { onChange(view.text) }
      let caret = view.selectedTextRange.map { view.caretRect(for: $0.start) }
        ?? CGRect(x: 0, y: 0, width: 1, height: 24)
      completion.titleFieldDidChange(
        text: view.text, selection: view.selectedRange, isComposing: composing,
        anchorRect: caret, in: view, editor: adapter(for: view))
    }

    func textView(_ view: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
      guard view.markedTextRange == nil else { return true }
      if text == "\n", completion.titleFieldHandleKey(.enter) { return false }
      if text == "\t", completion.titleFieldHandleKey(.tab) { return false }
      return true
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
      guard let view = scrollView as? UITextView else { return }
      notifyViewport(view)
    }

    func textViewDidChangeSelection(_ view: UITextView) {
      completion.titleFieldSelectionDidChange(
        text: view.text, selection: view.selectedRange,
        isComposing: view.markedTextRange != nil)
    }
  }
#endif

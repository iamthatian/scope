import AVFoundation
import Combine
import Foundation
import Speech
#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

// The recording stays in a private temporary directory until Attach.
@MainActor private final class VoiceDraft: NSObject, ObservableObject, AVAudioRecorderDelegate {
  enum Stage { case idle, authorizing, recording, ready }
  @Published var stage = Stage.idle
  @Published var message: String?
  @Published var showing = true
  @Published var started = Date()
  @Published var review = false
  @Published var recognizing = false
  @Published var transcript = ""
  @Published var playing = false

  private var speech: SFSpeechRecognitionTask?
  private var recognizer: SFSpeechRecognizer?
  private var recorder: AVAudioRecorder?
  private var player: AVAudioPlayer?
  private var folder: URL?
  private var generation = 0
  private var ownsSession = false

  func transcribe() async {
    guard stage == .ready, !recognizing, let url = recorder?.url else { return }
    let ticket = generation
    recognizing = true
    message = nil
    let permission = await withCheckedContinuation { continuation in
      SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
    }
    guard generation == ticket else { return }
    guard permission == .authorized else {
      message = "Allow Speech Recognition in Privacy & Security."
      recognizing = false
      return
    }
    guard let engine = SFSpeechRecognizer(locale: .current), engine.supportsOnDeviceRecognition,
      engine.isAvailable
    else {
      message = "On-device recognition unavailable for this language."
      recognizing = false
      return
    }
    let request = SFSpeechURLRecognitionRequest(url: url)
    request.requiresOnDeviceRecognition = true
    request.shouldReportPartialResults = false
    recognizer = engine
    speech = engine.recognitionTask(with: request) { [weak self] result, error in
      let text = result?.isFinal == true ? result?.bestTranscription.formattedString : nil
      let failure = error?.localizedDescription
      guard text != nil || failure != nil else { return }
      Task { @MainActor in
        guard let self, self.generation == ticket, self.recognizing else { return }
        self.transcript = text ?? ""
        self.message = failure
        self.recognizing = false
        self.speech = nil
        self.recognizer = nil
      }
    }
  }

  func togglePreview() {
    if playing {
      player?.stop()
      playing = false
      return
    }
    do {
      player?.stop()
      let audio = try AVAudioPlayer(data: data())
      player = audio
      guard audio.play() else { throw CocoaError(.fileReadUnknown) }
      playing = true
      let length = audio.duration
      let ticket = generation
      Task { @MainActor [weak self] in
        try? await Task.sleep(for: .seconds(length + 0.1))
        guard let self, self.generation == ticket else { return }
        if self.player?.isPlaying != true { self.playing = false }
      }
    } catch { message = error.localizedDescription }
  }

  func begin() async {
    guard stage == .idle, showing else { return }
    generation += 1
    let ticket = generation
    stage = .authorizing
    message = nil
    let permitted = await AVCaptureDevice.requestAccess(for: .audio)
    guard ticket == generation, showing else { return }
    guard permitted else {
      message = "Allow microphone access in Privacy & Security to record."
      stage = .idle
      return
    }
    do {
      let dir = try MediaStaging.make()
      folder = dir
      #if os(iOS)
        let audio = AVAudioSession.sharedInstance()
        try audio.setCategory(.record, mode: .default)
        ownsSession = true
        try audio.setActive(true)
      #endif
      let mic = try AVAudioRecorder(
        url: dir.appending(path: "Voice.m4a"),
        settings: [
          AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1,
          AVEncoderBitRateKey: 64000,
        ])
      mic.delegate = self
      recorder = mic
      guard mic.record(forDuration: 1800) else { throw CocoaError(.fileWriteUnknown) }
      started = Date()
      stage = .recording
    } catch {
      clear()
      message = error.localizedDescription
    }
  }

  nonisolated func audioRecorderDidFinishRecording(
    _ recorder: AVAudioRecorder, successfully flag: Bool
  ) {
    let url = recorder.url
    Task { @MainActor [weak self] in
      guard let self, self.recorder?.url == url, self.stage == .recording else { return }
      if flag {
        self.stop()
      } else {
        self.clear()
        self.message = "Recording failed."
      }
    }
  }

  func stop() {
    guard stage == .recording else { return }
    recorder?.stop()
    releaseSession()
    stage = .ready
  }

  func releaseSession() {
    #if os(iOS)
      if ownsSession {
        let audio = AVAudioSession.sharedInstance()
        try? audio.setActive(false, options: .notifyOthersOnDeactivation)
        try? audio.setCategory(.ambient)
        ownsSession = false
      }
    #endif
  }

  func data() throws -> Data {
    guard let url = recorder?.url, stage == .ready else { throw CocoaError(.fileReadUnknown) }
    let data = try Data(contentsOf: url)
    guard data.count <= 32 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
    guard try AVAudioPlayer(data: data).duration > 0 else { throw CocoaError(.fileReadCorruptFile) }
    return data
  }

  func clear() {
    generation += 1
    speech?.cancel()
    speech = nil
    recognizer = nil
    recognizing = false
    review = false
    transcript = ""
    player?.stop()
    player = nil
    playing = false
    recorder?.delegate = nil
    recorder?.stop()
    recorder = nil
    releaseSession()
    if let folder { try? FileManager.default.removeItem(at: folder) }
    folder = nil
    stage = .idle
    message = nil
  }
}

private func formatElapsed(_ seconds: TimeInterval) -> String {
  let total = max(0, Int(seconds))
  let mins = total / 60
  let secs = total % 60
  return String(format: "%d:%02d", mins, secs)
}

#if os(macOS)
@MainActor
final class VoiceAttachment: NSViewController, NSTextViewDelegate {
  private let onSave: (Data, String) throws -> Void
  private let draft = VoiceDraft()
  private var subscriptions = Set<AnyCancellable>()
  private var timer: Timer?

  private let stageContainer = NSStackView()
  private let idleContainer = NSStackView()
  private let authorizingContainer = NSStackView()
  private let recordingContainer = NSStackView()
  private let readyContainer = NSStackView()

  private let timerLabel = NSTextField(labelWithString: "0:00")
  private let playButton = NSButton(title: String(localized: "Play"), target: nil, action: nil)
  private let transcribeButton = NSButton(title: String(localized: "Transcribe"), target: nil, action: nil)
  private let transcribingRow = NSStackView()
  private let transcribingSpinner = NSProgressIndicator()
  private let transcriptBox = NSStackView()
  private let transcriptView = NSTextView()
  #if TASKS
    private let splitTasksRow = NSStackView()
    private let saveDraftsButton = NSButton(title: String(localized: "Save to Drafts"), target: nil, action: nil)
  #endif

  private let messageLabel = NSTextField(wrappingLabelWithString: "")
  private let footerDivider = NSBox()
  private let footerRow = NSStackView()
  private let attachButton = NSButton(title: String(localized: "Attach Audio"), target: nil, action: nil)

  init(onSave: @escaping (Data, String) throws -> Void) {
    self.onSave = onSave
    super.init(nibName: nil, bundle: nil)
  }

  convenience init(insert: @escaping (Data, String) throws -> Void) {
    self.init(onSave: insert)
  }

  required init?(coder: NSCoder) { nil }

  override func loadView() {
    let root = NSView(frame: CGRect(x: 0, y: 0, width: 380, height: 340))
    root.wantsLayer = true
    root.layer?.backgroundColor = HaruColors.surfaceBase.cgColor
    view = root
    preferredContentSize = CGSize(width: 380, height: 340)

    let icon = NSImageView()
    icon.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: nil)
    icon.contentTintColor = HaruColors.textPrimary
    let titleLabel = NSTextField(labelWithString: String(localized: "Voice Memo"))
    titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
    titleLabel.textColor = HaruColors.textPrimary
    let closeButton = NSButton(
      image: NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: String(localized: "Close")) ?? NSImage(),
      target: self,
      action: #selector(cancelAndClose)
    )
    closeButton.isBordered = false
    closeButton.contentTintColor = HaruColors.textSecondary
    closeButton.keyEquivalent = "\u{1b}"
    closeButton.toolTip = String(localized: "Close")

    let header = NSStackView(views: [icon, titleLabel, NSView(), closeButton])
    header.orientation = .horizontal
    header.alignment = .centerY
    header.spacing = 6
    header.translatesAutoresizingMaskIntoConstraints = false

    let topDivider = NSBox()
    topDivider.boxType = .separator
    topDivider.translatesAutoresizingMaskIntoConstraints = false

    buildIdleStage()
    buildAuthorizingStage()
    buildRecordingStage()
    buildReadyStage()

    messageLabel.font = .systemFont(ofSize: 12)
    messageLabel.alignment = .center
    messageLabel.isHidden = true

    stageContainer.orientation = .vertical
    stageContainer.alignment = .centerX
    stageContainer.spacing = 14
    stageContainer.translatesAutoresizingMaskIntoConstraints = false
    stageContainer.addArrangedSubview(idleContainer)
    stageContainer.addArrangedSubview(authorizingContainer)
    stageContainer.addArrangedSubview(recordingContainer)
    stageContainer.addArrangedSubview(readyContainer)
    stageContainer.addArrangedSubview(messageLabel)
    readyContainer.widthAnchor.constraint(equalTo: stageContainer.widthAnchor).isActive = true
    messageLabel.widthAnchor.constraint(equalTo: stageContainer.widthAnchor).isActive = true

    footerDivider.boxType = .separator
    footerDivider.translatesAutoresizingMaskIntoConstraints = false

    let discardButton = NSButton(title: String(localized: "Discard"), target: self, action: #selector(cancelAndClose))
    discardButton.bezelStyle = .rounded
    discardButton.contentTintColor = HaruColors.destructive

    attachButton.bezelStyle = .rounded
    attachButton.keyEquivalent = "\r"
    attachButton.bezelColor = HaruColors.primaryAction
    attachButton.target = self
    attachButton.action = #selector(attachTapped)

    footerRow.orientation = .horizontal
    footerRow.alignment = .centerY
    footerRow.translatesAutoresizingMaskIntoConstraints = false
    footerRow.addArrangedSubview(discardButton)
    footerRow.addArrangedSubview(NSView())
    footerRow.addArrangedSubview(attachButton)

    root.addSubview(header)
    root.addSubview(topDivider)
    root.addSubview(stageContainer)
    root.addSubview(footerDivider)
    root.addSubview(footerRow)

    NSLayoutConstraint.activate([
      header.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
      header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
      header.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),

      topDivider.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 12),
      topDivider.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      topDivider.trailingAnchor.constraint(equalTo: root.trailingAnchor),

      stageContainer.topAnchor.constraint(equalTo: topDivider.bottomAnchor, constant: 20),
      stageContainer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
      stageContainer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
      stageContainer.bottomAnchor.constraint(lessThanOrEqualTo: footerDivider.topAnchor, constant: -16),

      footerDivider.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      footerDivider.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      footerDivider.bottomAnchor.constraint(equalTo: footerRow.topAnchor, constant: -12),

      footerRow.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
      footerRow.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
      footerRow.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
    ])

    draft.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
      self?.refreshUI()
    }.store(in: &subscriptions)

    NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in self?.draft.stop() }
      .store(in: &subscriptions)

    refreshUI()
  }

  override func viewWillDisappear() {
    super.viewWillDisappear()
    stopTimer()
    draft.clear()
  }

  deinit {
    timer?.invalidate()
  }

  private func buildIdleStage() {
    let outer = NSView()
    outer.wantsLayer = true
    outer.layer?.backgroundColor = HaruColors.recording.withAlphaComponent(0.14).cgColor
    outer.layer?.cornerRadius = 39
    outer.translatesAutoresizingMaskIntoConstraints = false
    outer.widthAnchor.constraint(equalToConstant: 78).isActive = true
    outer.heightAnchor.constraint(equalToConstant: 78).isActive = true

    let button = NSButton(
      image: NSImage(systemSymbolName: "mic.fill", accessibilityDescription: String(localized: "Start recording")) ?? NSImage(),
      target: self,
      action: #selector(startRecording)
    )
    button.isBordered = false
    button.wantsLayer = true
    button.layer?.backgroundColor = HaruColors.recording.cgColor
    button.layer?.cornerRadius = 28
    button.contentTintColor = HaruColors.onPrimaryAction
    button.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 22, weight: .semibold)
    button.toolTip = String(localized: "Start recording")
    button.translatesAutoresizingMaskIntoConstraints = false
    outer.addSubview(button)
    NSLayoutConstraint.activate([
      button.centerXAnchor.constraint(equalTo: outer.centerXAnchor),
      button.centerYAnchor.constraint(equalTo: outer.centerYAnchor),
      button.widthAnchor.constraint(equalToConstant: 56),
      button.heightAnchor.constraint(equalToConstant: 56),
    ])

    let hint = NSTextField(labelWithString: String(localized: "Click to start recording (up to 30 min)"))
    hint.font = .systemFont(ofSize: 13)
    hint.textColor = HaruColors.textSecondary

    idleContainer.orientation = .vertical
    idleContainer.alignment = .centerX
    idleContainer.spacing = 14
    idleContainer.addArrangedSubview(outer)
    idleContainer.addArrangedSubview(hint)
  }

  private func buildAuthorizingStage() {
    let spinner = NSProgressIndicator()
    spinner.style = .spinning
    spinner.controlSize = .regular
    spinner.startAnimation(nil)
    let label = NSTextField(labelWithString: String(localized: "Requesting microphone access…"))
    label.font = .systemFont(ofSize: 13)
    label.textColor = HaruColors.textSecondary
    authorizingContainer.orientation = .vertical
    authorizingContainer.alignment = .centerX
    authorizingContainer.spacing = 10
    authorizingContainer.addArrangedSubview(spinner)
    authorizingContainer.addArrangedSubview(label)
  }

  private func buildRecordingStage() {
    let dot = NSView()
    dot.wantsLayer = true
    dot.layer?.backgroundColor = HaruColors.recording.cgColor
    dot.layer?.cornerRadius = 4.5
    dot.translatesAutoresizingMaskIntoConstraints = false
    dot.widthAnchor.constraint(equalToConstant: 9).isActive = true
    dot.heightAnchor.constraint(equalToConstant: 9).isActive = true

    timerLabel.font = .monospacedDigitSystemFont(ofSize: 30, weight: .semibold)
    timerLabel.textColor = HaruColors.textPrimary

    let timerRow = NSStackView(views: [dot, timerLabel])
    timerRow.orientation = .horizontal
    timerRow.alignment = .centerY
    timerRow.spacing = 8

    let ring = NSView()
    ring.wantsLayer = true
    ring.layer?.borderColor = HaruColors.recording.withAlphaComponent(0.3).cgColor
    ring.layer?.borderWidth = 3
    ring.layer?.cornerRadius = 33
    ring.translatesAutoresizingMaskIntoConstraints = false
    ring.widthAnchor.constraint(equalToConstant: 66).isActive = true
    ring.heightAnchor.constraint(equalToConstant: 66).isActive = true

    let stopButton = NSButton(title: "", target: self, action: #selector(stopRecording))
    stopButton.isBordered = false
    stopButton.wantsLayer = true
    stopButton.layer?.backgroundColor = HaruColors.recording.cgColor
    stopButton.layer?.cornerRadius = 6
    stopButton.toolTip = String(localized: "Stop recording")
    stopButton.setAccessibilityLabel(String(localized: "Stop recording"))
    stopButton.translatesAutoresizingMaskIntoConstraints = false
    ring.addSubview(stopButton)
    NSLayoutConstraint.activate([
      stopButton.centerXAnchor.constraint(equalTo: ring.centerXAnchor),
      stopButton.centerYAnchor.constraint(equalTo: ring.centerYAnchor),
      stopButton.widthAnchor.constraint(equalToConstant: 24),
      stopButton.heightAnchor.constraint(equalToConstant: 24),
    ])

    let hint = NSTextField(labelWithString: String(localized: "Recording… Click to stop"))
    hint.font = .systemFont(ofSize: 11)
    hint.textColor = HaruColors.textSecondary

    recordingContainer.orientation = .vertical
    recordingContainer.alignment = .centerX
    recordingContainer.spacing = 14
    recordingContainer.addArrangedSubview(timerRow)
    recordingContainer.addArrangedSubview(ring)
    recordingContainer.addArrangedSubview(hint)
  }

  private func buildReadyStage() {
    playButton.bezelStyle = .rounded
    playButton.target = self
    playButton.action = #selector(togglePlay)

    transcribeButton.bezelStyle = .rounded
    transcribeButton.image = NSImage(systemSymbolName: "text.bubble", accessibilityDescription: nil)
    transcribeButton.imagePosition = .imageLeading
    transcribeButton.target = self
    transcribeButton.action = #selector(transcribeTapped)

    transcribingSpinner.style = .spinning
    transcribingSpinner.controlSize = .small
    let transcribingLabel = NSTextField(labelWithString: String(localized: "Transcribing…"))
    transcribingLabel.font = .systemFont(ofSize: 12)
    transcribingLabel.textColor = HaruColors.textSecondary
    transcribingRow.orientation = .horizontal
    transcribingRow.alignment = .centerY
    transcribingRow.spacing = 6
    transcribingRow.addArrangedSubview(transcribingSpinner)
    transcribingRow.addArrangedSubview(transcribingLabel)

    let rerecordButton = NSButton(title: String(localized: "Re-record"), target: self, action: #selector(rerecordTapped))
    rerecordButton.isBordered = false
    rerecordButton.image = NSImage(systemSymbolName: "arrow.counterclockwise", accessibilityDescription: nil)
    rerecordButton.imagePosition = .imageLeading
    rerecordButton.contentTintColor = HaruColors.textSecondary

    let controlsRow = NSStackView(views: [playButton, transcribeButton, transcribingRow, NSView(), rerecordButton])
    controlsRow.orientation = .horizontal
    controlsRow.alignment = .centerY
    controlsRow.spacing = 8

    let transcriptTitle = NSTextField(labelWithString: String(localized: "Transcript"))
    transcriptTitle.font = .systemFont(ofSize: 11, weight: .semibold)
    transcriptTitle.textColor = HaruColors.textSecondary

    transcriptView.isEditable = true
    transcriptView.isRichText = false
    transcriptView.font = .systemFont(ofSize: 13)
    transcriptView.textColor = HaruColors.textPrimary
    transcriptView.backgroundColor = HaruColors.surfaceInput
    transcriptView.textContainerInset = NSSize(width: 6, height: 6)
    transcriptView.delegate = self
    transcriptView.autoresizingMask = [.width]

    let scroll = NSScrollView()
    scroll.documentView = transcriptView
    scroll.hasVerticalScroller = true
    scroll.borderType = .bezelBorder
    scroll.heightAnchor.constraint(equalToConstant: 104).isActive = true

    transcriptBox.orientation = .vertical
    transcriptBox.alignment = .leading
    transcriptBox.spacing = 6
    transcriptBox.addArrangedSubview(transcriptTitle)
    transcriptBox.addArrangedSubview(scroll)
    scroll.widthAnchor.constraint(equalTo: transcriptBox.widthAnchor).isActive = true

    readyContainer.orientation = .vertical
    readyContainer.alignment = .leading
    readyContainer.spacing = 12
    readyContainer.addArrangedSubview(controlsRow)
    readyContainer.addArrangedSubview(transcriptBox)
    controlsRow.widthAnchor.constraint(equalTo: readyContainer.widthAnchor).isActive = true
    transcriptBox.widthAnchor.constraint(equalTo: readyContainer.widthAnchor).isActive = true

    #if TASKS
      let splitButton = NSButton(title: String(localized: "Split into tasks"), target: self, action: #selector(splitTasksTapped))
      splitButton.bezelStyle = .rounded
      splitButton.controlSize = .small
      splitButton.image = NSImage(systemSymbolName: "checklist", accessibilityDescription: nil)
      splitButton.imagePosition = .imageLeading

      saveDraftsButton.bezelStyle = .rounded
      saveDraftsButton.controlSize = .small
      saveDraftsButton.bezelColor = HaruColors.primaryAction
      saveDraftsButton.target = self
      saveDraftsButton.action = #selector(saveDraftsTapped)

      splitTasksRow.orientation = .horizontal
      splitTasksRow.spacing = 8
      splitTasksRow.addArrangedSubview(splitButton)
      splitTasksRow.addArrangedSubview(saveDraftsButton)
      readyContainer.addArrangedSubview(splitTasksRow)
    #endif
  }

  private func refreshUI() {
    idleContainer.isHidden = draft.stage != .idle
    authorizingContainer.isHidden = draft.stage != .authorizing
    recordingContainer.isHidden = draft.stage != .recording
    readyContainer.isHidden = draft.stage != .ready
    footerDivider.isHidden = draft.stage != .ready
    footerRow.isHidden = draft.stage != .ready

    if draft.stage == .recording {
      startTimer()
    } else {
      stopTimer()
    }

    playButton.title = draft.playing ? String(localized: "Stop") : String(localized: "Play")
    playButton.image = NSImage(systemSymbolName: draft.playing ? "stop.fill" : "play.fill", accessibilityDescription: nil)
    playButton.imagePosition = .imageLeading

    transcribingRow.isHidden = !draft.recognizing
    if draft.recognizing { transcribingSpinner.startAnimation(nil) } else { transcribingSpinner.stopAnimation(nil) }
    transcribeButton.isHidden = draft.recognizing || !draft.transcript.isEmpty

    let hasTranscript = !draft.transcript.isEmpty
    transcriptBox.isHidden = !hasTranscript
    if transcriptView.string != draft.transcript {
      transcriptView.string = draft.transcript
    }
    #if TASKS
      splitTasksRow.isHidden = !hasTranscript
      saveDraftsButton.isHidden = !draft.review
    #endif

    attachButton.title = hasTranscript ? String(localized: "Attach Audio & Text") : String(localized: "Attach Audio")
    attachButton.isEnabled = !draft.recognizing

    if let msg = draft.message {
      messageLabel.stringValue = msg
      messageLabel.textColor = msg.hasPrefix("Saved") ? HaruColors.textSecondary : HaruColors.validationError
      messageLabel.isHidden = false
    } else {
      messageLabel.isHidden = true
    }
  }

  private func startTimer() {
    guard timer == nil else { return }
    timerLabel.stringValue = formatElapsed(Date().timeIntervalSince(draft.started))
    timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
      Task { @MainActor [weak self] in
        guard let self else { return }
        self.timerLabel.stringValue = formatElapsed(Date().timeIntervalSince(self.draft.started))
      }
    }
  }

  private func stopTimer() {
    timer?.invalidate()
    timer = nil
  }

  func textDidChange(_ notification: Notification) {
    draft.transcript = transcriptView.string
  }

  @objc private func startRecording() {
    Task { await draft.begin() }
  }

  @objc private func stopRecording() {
    draft.stop()
  }

  @objc private func togglePlay() {
    draft.togglePreview()
  }

  @objc private func transcribeTapped() {
    Task { await draft.transcribe() }
  }

  @objc private func rerecordTapped() {
    draft.clear()
  }

  #if TASKS
    @objc private func splitTasksTapped() {
      do {
        let result = try haruExecute(operation: .spokenTasks(body: draft.transcript), context: nil, key: nil)
        let lines = try JSONDecoder().decode([String].self, from: result)
        guard !lines.isEmpty else { return }
        draft.transcript = lines.joined(separator: "\n")
        draft.review = true
      } catch { draft.message = error.localizedDescription }
    }

    @objc private func saveDraftsTapped() {
      do {
        _ = try CaptureQueue(kind: .tasks, name: "editing").save(
          CaptureDraft(body: draft.transcript, destination: .tasks, batch: true)
        )
        draft.message = "Saved in Quick Capture → Drafts."
        draft.review = false
      } catch { draft.message = error.localizedDescription }
    }
  #endif

  @objc private func attachTapped() {
    do {
      let data = try draft.data()
      try onSave(data, draft.transcript)
      closeSheet()
    } catch {
      draft.message = error.localizedDescription
    }
  }

  @objc private func cancelAndClose() {
    draft.clear()
    closeSheet()
  }

  private func closeSheet() {
    if let window = view.window, let parent = window.sheetParent {
      parent.endSheet(window)
    } else {
      dismiss(nil)
    }
  }
}
#else
@MainActor
final class VoiceAttachment: UIViewController, UITextViewDelegate {
  private let onSave: (Data, String) throws -> Void
  private let draft = VoiceDraft()
  private var subscriptions = Set<AnyCancellable>()
  private var timer: Timer?

  private let idleContainer = UIStackView()
  private let authorizingContainer = UIStackView()
  private let recordingContainer = UIStackView()
  private let readyContainer = UIStackView()

  private let timerLabel = UILabel()
  private let playButton = UIButton(type: .system)
  private let transcribeButton = UIButton(type: .system)
  private let transcribingRow = UIStackView()
  private let transcribingSpinner = UIActivityIndicatorView(style: .medium)
  private let transcriptBox = UIStackView()
  private let transcriptView = UITextView()
  #if TASKS
    private let splitTasksRow = UIStackView()
    private let saveDraftsButton = UIButton(type: .system)
  #endif
  private let messageLabel = UILabel()
  private let footerDivider = UIView()
  private let footerRow = UIStackView()
  private let attachButton = UIButton(type: .system)

  init(onSave: @escaping (Data, String) throws -> Void) {
    self.onSave = onSave
    super.init(nibName: nil, bundle: nil)
  }

  convenience init(insert: @escaping (Data, String) throws -> Void) {
    self.init(onSave: insert)
  }

  required init?(coder: NSCoder) { nil }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "Voice Memo")
    view.backgroundColor = HaruColors.surfaceBase
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      systemItem: .close,
      primaryAction: UIAction { [weak self] _ in
        self?.draft.clear()
        self?.dismiss(animated: true)
      }
    )

    buildIdleStage()
    buildAuthorizingStage()
    buildRecordingStage()
    buildReadyStage()

    messageLabel.font = .preferredFont(forTextStyle: .caption1)
    messageLabel.textAlignment = .center
    messageLabel.numberOfLines = 0
    messageLabel.isHidden = true

    let stageStack = UIStackView(arrangedSubviews: [
      idleContainer, authorizingContainer, recordingContainer, readyContainer, messageLabel,
    ])
    stageStack.axis = .vertical
    stageStack.alignment = .center
    stageStack.spacing = 16
    stageStack.translatesAutoresizingMaskIntoConstraints = false
    readyContainer.widthAnchor.constraint(equalTo: stageStack.widthAnchor).isActive = true
    messageLabel.widthAnchor.constraint(equalTo: stageStack.widthAnchor).isActive = true

    footerDivider.backgroundColor = HaruColors.divider
    footerDivider.translatesAutoresizingMaskIntoConstraints = false

    var discardConfig = UIButton.Configuration.tinted()
    discardConfig.title = String(localized: "Discard")
    discardConfig.baseForegroundColor = HaruColors.destructive
    discardConfig.baseBackgroundColor = HaruColors.destructive.withAlphaComponent(0.12)
    let discardButton = UIButton(configuration: discardConfig, primaryAction: UIAction { [weak self] _ in
      self?.draft.clear()
      self?.dismiss(animated: true)
    })

    var attachConfig = UIButton.Configuration.filled()
    attachConfig.title = String(localized: "Attach Audio")
    attachConfig.baseBackgroundColor = HaruColors.primaryAction
    attachConfig.baseForegroundColor = HaruColors.onPrimaryAction
    attachButton.configuration = attachConfig
    attachButton.addAction(UIAction { [weak self] _ in self?.attachTapped() }, for: .touchUpInside)

    footerRow.axis = .horizontal
    footerRow.alignment = .center
    footerRow.translatesAutoresizingMaskIntoConstraints = false
    footerRow.addArrangedSubview(discardButton)
    footerRow.addArrangedSubview(UIView())
    footerRow.addArrangedSubview(attachButton)

    view.addSubview(stageStack)
    view.addSubview(footerDivider)
    view.addSubview(footerRow)

    NSLayoutConstraint.activate([
      stageStack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 24),
      stageStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
      stageStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
      stageStack.bottomAnchor.constraint(lessThanOrEqualTo: footerDivider.topAnchor, constant: -16),

      footerDivider.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      footerDivider.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      footerDivider.heightAnchor.constraint(equalToConstant: 1.0 / max(1, traitCollection.displayScale)),
      footerDivider.bottomAnchor.constraint(equalTo: footerRow.topAnchor, constant: -12),

      footerRow.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
      footerRow.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
      footerRow.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -14),
    ])

    draft.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
      self?.refreshUI()
    }.store(in: &subscriptions)

    NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in self?.draft.stop() }
      .store(in: &subscriptions)

    refreshUI()
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    stopTimer()
    draft.clear()
  }

  deinit {
    timer?.invalidate()
  }

  private func buildIdleStage() {
    let outer = UIView()
    outer.backgroundColor = HaruColors.recording.withAlphaComponent(0.14)
    outer.layer.cornerRadius = 39
    outer.translatesAutoresizingMaskIntoConstraints = false
    outer.widthAnchor.constraint(equalToConstant: 78).isActive = true
    outer.heightAnchor.constraint(equalToConstant: 78).isActive = true

    let button = UIButton(type: .system)
    button.backgroundColor = HaruColors.recording
    button.tintColor = HaruColors.onPrimaryAction
    button.layer.cornerRadius = 28
    button.setImage(UIImage(systemName: "mic.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold)), for: .normal)
    button.accessibilityLabel = String(localized: "Start recording")
    button.addAction(UIAction { [weak self] _ in
      guard let self else { return }
      Task { await self.draft.begin() }
    }, for: .touchUpInside)
    button.translatesAutoresizingMaskIntoConstraints = false
    outer.addSubview(button)
    NSLayoutConstraint.activate([
      button.centerXAnchor.constraint(equalTo: outer.centerXAnchor),
      button.centerYAnchor.constraint(equalTo: outer.centerYAnchor),
      button.widthAnchor.constraint(equalToConstant: 56),
      button.heightAnchor.constraint(equalToConstant: 56),
    ])

    let hint = UILabel()
    hint.text = String(localized: "Tap to start recording (up to 30 min)")
    hint.font = .preferredFont(forTextStyle: .callout)
    hint.textColor = HaruColors.textSecondary

    idleContainer.axis = .vertical
    idleContainer.alignment = .center
    idleContainer.spacing = 14
    idleContainer.addArrangedSubview(outer)
    idleContainer.addArrangedSubview(hint)
  }

  private func buildAuthorizingStage() {
    let spinner = UIActivityIndicatorView(style: .medium)
    spinner.startAnimating()
    let label = UILabel()
    label.text = String(localized: "Requesting microphone access…")
    label.font = .preferredFont(forTextStyle: .callout)
    label.textColor = HaruColors.textSecondary
    authorizingContainer.axis = .vertical
    authorizingContainer.alignment = .center
    authorizingContainer.spacing = 10
    authorizingContainer.addArrangedSubview(spinner)
    authorizingContainer.addArrangedSubview(label)
  }

  private func buildRecordingStage() {
    let dot = UIView()
    dot.backgroundColor = HaruColors.recording
    dot.layer.cornerRadius = 4.5
    dot.translatesAutoresizingMaskIntoConstraints = false
    dot.widthAnchor.constraint(equalToConstant: 9).isActive = true
    dot.heightAnchor.constraint(equalToConstant: 9).isActive = true

    timerLabel.font = .monospacedDigitSystemFont(ofSize: 30, weight: .semibold)
    timerLabel.textColor = HaruColors.textPrimary

    let timerRow = UIStackView(arrangedSubviews: [dot, timerLabel])
    timerRow.axis = .horizontal
    timerRow.alignment = .center
    timerRow.spacing = 8

    let ring = UIView()
    ring.layer.borderColor = HaruColors.recording.withAlphaComponent(0.3).cgColor
    ring.layer.borderWidth = 3
    ring.layer.cornerRadius = 33
    ring.translatesAutoresizingMaskIntoConstraints = false
    ring.widthAnchor.constraint(equalToConstant: 66).isActive = true
    ring.heightAnchor.constraint(equalToConstant: 66).isActive = true

    let stopButton = UIButton(type: .system)
    stopButton.backgroundColor = HaruColors.recording
    stopButton.layer.cornerRadius = 6
    stopButton.accessibilityLabel = String(localized: "Stop recording")
    stopButton.addAction(UIAction { [weak self] _ in self?.draft.stop() }, for: .touchUpInside)
    stopButton.translatesAutoresizingMaskIntoConstraints = false
    ring.addSubview(stopButton)
    NSLayoutConstraint.activate([
      stopButton.centerXAnchor.constraint(equalTo: ring.centerXAnchor),
      stopButton.centerYAnchor.constraint(equalTo: ring.centerYAnchor),
      stopButton.widthAnchor.constraint(equalToConstant: 24),
      stopButton.heightAnchor.constraint(equalToConstant: 24),
    ])

    let hint = UILabel()
    hint.text = String(localized: "Recording… Tap to stop")
    hint.font = .preferredFont(forTextStyle: .caption1)
    hint.textColor = HaruColors.textSecondary

    recordingContainer.axis = .vertical
    recordingContainer.alignment = .center
    recordingContainer.spacing = 14
    recordingContainer.addArrangedSubview(timerRow)
    recordingContainer.addArrangedSubview(ring)
    recordingContainer.addArrangedSubview(hint)
  }

  private func buildReadyStage() {
    playButton.configuration = .tinted()
    playButton.addAction(UIAction { [weak self] _ in self?.draft.togglePreview() }, for: .touchUpInside)

    var transcribeConfig = UIButton.Configuration.tinted()
    transcribeConfig.title = String(localized: "Transcribe")
    transcribeConfig.image = UIImage(systemName: "text.bubble")
    transcribeConfig.imagePadding = 6
    transcribeButton.configuration = transcribeConfig
    transcribeButton.addAction(UIAction { [weak self] _ in
      guard let self else { return }
      Task { await self.draft.transcribe() }
    }, for: .touchUpInside)

    let transcribingLabel = UILabel()
    transcribingLabel.text = String(localized: "Transcribing…")
    transcribingLabel.font = .preferredFont(forTextStyle: .callout)
    transcribingLabel.textColor = HaruColors.textSecondary
    transcribingRow.axis = .horizontal
    transcribingRow.alignment = .center
    transcribingRow.spacing = 6
    transcribingRow.addArrangedSubview(transcribingSpinner)
    transcribingRow.addArrangedSubview(transcribingLabel)

    var rerecordConfig = UIButton.Configuration.plain()
    rerecordConfig.title = String(localized: "Re-record")
    rerecordConfig.image = UIImage(systemName: "arrow.counterclockwise")
    rerecordConfig.imagePadding = 4
    rerecordConfig.baseForegroundColor = HaruColors.textSecondary
    let rerecordButton = UIButton(configuration: rerecordConfig, primaryAction: UIAction { [weak self] _ in
      self?.draft.clear()
    })

    let controlsRow = UIStackView(arrangedSubviews: [playButton, transcribeButton, transcribingRow, UIView(), rerecordButton])
    controlsRow.axis = .horizontal
    controlsRow.alignment = .center
    controlsRow.spacing = 8

    let transcriptTitle = UILabel()
    transcriptTitle.text = String(localized: "Transcript")
    transcriptTitle.font = .preferredFont(forTextStyle: .caption1)
    transcriptTitle.textColor = HaruColors.textSecondary

    transcriptView.font = .preferredFont(forTextStyle: .body)
    transcriptView.textColor = HaruColors.textPrimary
    transcriptView.backgroundColor = HaruColors.surfaceInput
    transcriptView.layer.cornerRadius = 8
    transcriptView.layer.borderWidth = 1
    transcriptView.layer.borderColor = HaruColors.borderSubtle.cgColor
    transcriptView.delegate = self
    transcriptView.heightAnchor.constraint(equalToConstant: 104).isActive = true

    transcriptBox.axis = .vertical
    transcriptBox.spacing = 6
    transcriptBox.addArrangedSubview(transcriptTitle)
    transcriptBox.addArrangedSubview(transcriptView)

    readyContainer.axis = .vertical
    readyContainer.spacing = 12
    readyContainer.addArrangedSubview(controlsRow)
    readyContainer.addArrangedSubview(transcriptBox)

    #if TASKS
      var splitConfig = UIButton.Configuration.tinted()
      splitConfig.title = String(localized: "Split into tasks")
      splitConfig.image = UIImage(systemName: "checklist")
      splitConfig.imagePadding = 6
      splitConfig.buttonSize = .small
      let splitButton = UIButton(configuration: splitConfig, primaryAction: UIAction { [weak self] _ in
        guard let self else { return }
        do {
          let result = try haruExecute(operation: .spokenTasks(body: self.draft.transcript), context: nil, key: nil)
          let lines = try JSONDecoder().decode([String].self, from: result)
          guard !lines.isEmpty else { return }
          self.draft.transcript = lines.joined(separator: "\n")
          self.draft.review = true
        } catch { self.draft.message = error.localizedDescription }
      })

      var draftsConfig = UIButton.Configuration.filled()
      draftsConfig.title = String(localized: "Save to Drafts")
      draftsConfig.buttonSize = .small
      draftsConfig.baseBackgroundColor = HaruColors.primaryAction
      draftsConfig.baseForegroundColor = HaruColors.onPrimaryAction
      saveDraftsButton.configuration = draftsConfig
      saveDraftsButton.addAction(UIAction { [weak self] _ in
        guard let self else { return }
        do {
          _ = try CaptureQueue(kind: .tasks, name: "editing").save(
            CaptureDraft(body: self.draft.transcript, destination: .tasks, batch: true)
          )
          self.draft.message = "Saved in Quick Capture → Drafts."
          self.draft.review = false
        } catch { self.draft.message = error.localizedDescription }
      }, for: .touchUpInside)

      splitTasksRow.axis = .horizontal
      splitTasksRow.spacing = 8
      splitTasksRow.addArrangedSubview(splitButton)
      splitTasksRow.addArrangedSubview(saveDraftsButton)
      splitTasksRow.addArrangedSubview(UIView())
      readyContainer.addArrangedSubview(splitTasksRow)
    #endif
  }

  private func refreshUI() {
    isModalInPresentation = draft.stage != .idle
    idleContainer.isHidden = draft.stage != .idle
    authorizingContainer.isHidden = draft.stage != .authorizing
    recordingContainer.isHidden = draft.stage != .recording
    readyContainer.isHidden = draft.stage != .ready
    footerDivider.isHidden = draft.stage != .ready
    footerRow.isHidden = draft.stage != .ready

    if draft.stage == .recording {
      startTimer()
    } else {
      stopTimer()
    }

    var playConfig = playButton.configuration ?? .tinted()
    playConfig.title = draft.playing ? String(localized: "Stop") : String(localized: "Play")
    playConfig.image = UIImage(systemName: draft.playing ? "stop.fill" : "play.fill")
    playConfig.imagePadding = 6
    playButton.configuration = playConfig

    transcribingRow.isHidden = !draft.recognizing
    if draft.recognizing { transcribingSpinner.startAnimating() } else { transcribingSpinner.stopAnimating() }
    transcribeButton.isHidden = draft.recognizing || !draft.transcript.isEmpty

    let hasTranscript = !draft.transcript.isEmpty
    transcriptBox.isHidden = !hasTranscript
    if transcriptView.text != draft.transcript {
      transcriptView.text = draft.transcript
    }
    #if TASKS
      splitTasksRow.isHidden = !hasTranscript
      saveDraftsButton.isHidden = !draft.review
    #endif

    var attachConfig = attachButton.configuration ?? .filled()
    attachConfig.title = hasTranscript ? String(localized: "Attach Audio & Text") : String(localized: "Attach Audio")
    attachButton.configuration = attachConfig
    attachButton.isEnabled = !draft.recognizing

    if let msg = draft.message {
      messageLabel.text = msg
      messageLabel.textColor = msg.hasPrefix("Saved") ? HaruColors.textSecondary : HaruColors.validationError
      messageLabel.isHidden = false
    } else {
      messageLabel.isHidden = true
    }
  }

  private func startTimer() {
    guard timer == nil else { return }
    timerLabel.text = formatElapsed(Date().timeIntervalSince(draft.started))
    timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
      Task { @MainActor [weak self] in
        guard let self else { return }
        self.timerLabel.text = formatElapsed(Date().timeIntervalSince(self.draft.started))
      }
    }
  }

  private func stopTimer() {
    timer?.invalidate()
    timer = nil
  }

  func textViewDidChange(_ textView: UITextView) {
    draft.transcript = textView.text ?? ""
  }

  private func attachTapped() {
    do {
      let data = try draft.data()
      try onSave(data, draft.transcript)
      dismiss(animated: true)
    } catch {
      draft.message = error.localizedDescription
    }
  }
}
#endif

extension Library {
  func appendRecording(_ bytes: Data, to id: UUID, transcript: String = "") throws {
    try appendCapturedFile(bytes, named: "Voice.m4a", to: id, transcript: transcript)
  }

  func appendCapturedFile(_ bytes: Data, named name: String, to id: UUID, transcript: String = "")
    throws
  {
    guard let current = item(id), !current.trashed, !hasDrafts else {
      throw CocoaError(.fileWriteUnknown)
    }
    guard !bytes.isEmpty, bytes.count <= 32 * 1024 * 1024 else {
      throw CocoaError(.fileReadTooLarge)
    }
    let embedAt: Int? = Record.domain == .tasks ? nil : current.body.utf16.count
    _ = try addAttachment(
      bytes, named: name, to: id, embedAt: embedAt,
      transcript: transcript.isEmpty ? nil : transcript)
    guard !hasDrafts else { throw CocoaError(.fileWriteUnknown) }
  }
}

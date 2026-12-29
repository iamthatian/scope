import AVFoundation
import Speech
import SwiftUI

// The recording stays in a private temporary directory until Attach.
@MainActor private final class VoiceDraft: NSObject, ObservableObject, AVAudioRecorderDelegate {
  enum Stage { case idle, authorizing, recording, ready }
  @Published var stage = Stage.idle
  @Published var message: String?
  @Published var showing = false
  @Published var started = Date()
  @Published var review = false
  @Published var recognizing = false
  @Published var transcript = ""
  private var speech: SFSpeechRecognitionTask?
  private var recognizer: SFSpeechRecognizer?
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
  private var recorder: AVAudioRecorder?
  private var player: AVAudioPlayer?
  @Published var playing = false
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
  private var folder: URL?
  private var generation = 0
  private var ownsSession = false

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
struct VoiceAttachment: View {
  let insert: (Data, String) throws -> Void
  @StateObject private var draft = VoiceDraft()
  @Environment(\.scenePhase) private var phase
  var body: some View {
    HaruButton("Record audio", systemImage: "mic") { draft.showing = true }
      .sheet(isPresented: $draft.showing, onDismiss: { draft.clear() }) {
        VStack(spacing: 0) {
          HStack {
            Label("Voice Memo", systemImage: "waveform")
              .font(.headline)
            Spacer()
            Button {
              draft.clear()
              draft.showing = false
            } label: {
              Image(systemName: "xmark.circle.fill")
                .font(.title3)
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .haruTooltip(String(localized: "Close"))
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel("Close")
          }
          .padding(.horizontal, 20)
          .padding(.vertical, 14)

          Divider()

          VStack(spacing: 18) {
            switch draft.stage {
            case .idle:
              VStack(spacing: 14) {
                Button {
                  Task { await draft.begin() }
                } label: {
                  ZStack {
                    Circle()
                      .fill(HaruColors.recording.opacity(0.14))
                      .frame(width: 78, height: 78)
                    Circle()
                      .fill(HaruColors.recording)
                      .frame(width: 56, height: 56)
                    Image(systemName: "mic.fill")
                      .font(.title2)
                      .foregroundStyle(HaruColors.onPrimaryAction)
                  }
                }
                .buttonStyle(.plain)
                .haruTooltip(String(localized: "Start recording"))
                .accessibilityLabel("Start recording")
                Text("Click to start recording (up to 30 min)")
                  .font(.callout)
                  .foregroundStyle(.secondary)
              }
              .padding(.vertical, 12)

            case .authorizing:
              VStack(spacing: 10) {
                ProgressView()
                Text("Requesting microphone access…").font(.callout).foregroundStyle(.secondary)
              }
              .padding(.vertical, 24)

            case .recording:
              VStack(spacing: 14) {
                HStack(spacing: 8) {
                  Circle().fill(HaruColors.recording).frame(width: 9, height: 9)
                  Text(draft.started, style: .timer)
                    .font(.system(size: 30, weight: .semibold, design: .rounded).monospacedDigit())
                }
                Button {
                  draft.stop()
                } label: {
                  ZStack {
                    Circle()
                      .stroke(HaruColors.recording.opacity(0.3), lineWidth: 3)
                      .frame(width: 66, height: 66)
                    RoundedRectangle(cornerRadius: 6)
                      .fill(HaruColors.recording)
                      .frame(width: 24, height: 24)
                  }
                }
                .buttonStyle(.plain)
                .haruTooltip(String(localized: "Stop recording"))
                .accessibilityLabel("Stop recording")
                Text("Recording… Click to stop")
                  .font(.caption)
                  .foregroundStyle(.secondary)
              }
              .padding(.vertical, 8)

            case .ready:
              VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                  Button {
                    draft.togglePreview()
                  } label: {
                    Label(
                      draft.playing ? "Stop" : "Play",
                      systemImage: draft.playing ? "stop.fill" : "play.fill"
                    )
                    .frame(minWidth: 74)
                  }
                  .buttonStyle(.bordered)
                  .haruTooltip(draft.playing ? "Stop" : "Play")

                  if draft.recognizing {
                    HStack(spacing: 6) {
                      ProgressView().controlSize(.small)
                      Text("Transcribing…").font(.callout).foregroundStyle(.secondary)
                    }
                  } else if draft.transcript.isEmpty {
                    HaruButton("Transcribe", systemImage: "text.bubble") {
                      Task { await draft.transcribe() }
                    }
                    .buttonStyle(.bordered)
                  }

                  Spacer()

                  HaruButton("Re-record", systemImage: "arrow.counterclockwise") {
                    draft.clear()
                  }
                  .buttonStyle(.borderless)
                  .font(.callout)
                  .foregroundStyle(.secondary)
                }

                if !draft.transcript.isEmpty {
                  VStack(alignment: .leading, spacing: 6) {
                    Text("Transcript")
                      .font(.caption.weight(.semibold))
                      .foregroundStyle(.secondary)
                    TextEditor(text: $draft.transcript)
                      .font(.body)
                      .frame(height: 104)
                      .padding(6)
                      .background(Paper(), in: .rect(cornerRadius: 8))
                      .overlay(
                        RoundedRectangle(cornerRadius: 8)
                          .stroke(HaruColors.primaryTone(opacity: 0.1), lineWidth: 1)
                      )
                  }
                }

                #if TASKS
                  if !draft.transcript.isEmpty {
                    HStack(spacing: 8) {
                      HaruButton("Split into tasks", systemImage: "checklist") {
                        do {
                          let result = try haruExecute(
                            operation: .spokenTasks(body: draft.transcript), context: nil, key: nil)
                          let lines = try JSONDecoder().decode([String].self, from: result)
                          guard !lines.isEmpty else { return }
                          draft.transcript = lines.joined(separator: "\n")
                          draft.review = true
                        } catch { draft.message = error.localizedDescription }
                      }
                      .buttonStyle(.bordered).controlSize(.small)
                      if draft.review {
                        HaruButton("Save to Drafts") {
                          do {
                            _ = try CaptureQueue(kind: .tasks, name: "editing").save(
                              CaptureDraft(body: draft.transcript, destination: .tasks, batch: true))
                            draft.message = "Saved in Quick Capture → Drafts."
                            draft.review = false
                          } catch { draft.message = error.localizedDescription }
                        }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                      }
                    }
                  }
                #endif
              }
            }

            if let message = draft.message {
              Text(message)
                .font(.caption)
                .foregroundStyle(
                  message.hasPrefix("Saved") ? Color.secondary : HaruColors.validationError)
                .multilineTextAlignment(.center)
            }
          }
          .padding(20)
          .frame(maxWidth: .infinity)

          if draft.stage == .ready {
            Divider()
            HStack {
              HaruButton("Discard", role: .destructive) {
                draft.clear()
                draft.showing = false
              }
              .buttonStyle(.bordered)
              Spacer()
              HaruButton(draft.transcript.isEmpty ? "Attach Audio" : "Attach Audio & Text") {
                do {
                  let data = try draft.data()
                  try insert(data, draft.transcript)
                  draft.showing = false
                } catch { draft.message = error.localizedDescription }
              }
              .buttonStyle(.borderedProminent)
              .disabled(draft.recognizing)
              .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
          }
        }
        .frame(width: 380)
        .interactiveDismissDisabled(draft.stage != .idle)
        .onDisappear { draft.clear() }.haruTooltipHost()
      }
      .onChange(of: phase) { if phase != .active { draft.stop() } }
      .onDisappear { draft.clear() }
  }
}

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

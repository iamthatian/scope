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
  func preview() {
    do {
      player?.stop()
      let audio = try AVAudioPlayer(data: data())
      player = audio
      guard audio.play() else { throw CocoaError(.fileReadUnknown) }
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
      let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      try FileManager.default.createDirectory(
        at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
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
    Button("Record audio", systemImage: "mic") { draft.showing = true }
      .sheet(isPresented: $draft.showing, onDismiss: { draft.clear() }) {
        VStack(spacing: 18) {
          Text("Voice recording").font(.headline)
          switch draft.stage {
          case .idle:
            Text("Record up to 30 minutes. Attach saves the audio in this item.").font(.caption)
            Button("Start recording") { Task { await draft.begin() } }
          case .authorizing: ProgressView()
          case .recording:
            Text(draft.started, style: .timer).monospacedDigit()
            Button("Stop", systemImage: "stop.circle.fill") { draft.stop() }.tint(.red)
          case .ready:
            Button("Play recording") { draft.preview() }
            if draft.recognizing {
              ProgressView("Transcribing on device…")
            } else if draft.transcript.isEmpty {
              Button("Transcribe on device") { Task { await draft.transcribe() } }
            } else {
              Text("This transcript will be added as ordinary searchable text.").font(.caption)
              TextEditor(text: $draft.transcript).frame(height: 95)
            }
            #if TASKS
              if !draft.transcript.isEmpty {
                Button("Review as separate tasks") {
                  do {
                    let input = try JSONEncoder().encode(["action":"spokenTasks","body":draft.transcript])
                    let result = haruCommand(input: String(decoding: input, as: UTF8.self))
                    let lines = try JSONDecoder().decode([String].self, from: Data(result.utf8))
                    guard !lines.isEmpty else { return }
                    draft.transcript = lines.joined(separator: "\n")
                    draft.review = true
                  } catch { draft.message = error.localizedDescription }
                }
                if draft.review {
                  Text("One task per line. The audio stays out of these tasks.").font(.caption)
                  Button("Save as task drafts") {
                    do {
                      _ = try CaptureQueue(kind: .tasks, name: "editing").save(
                        CaptureDraft(body: draft.transcript, destination: .tasks, batch: true))
                      draft.message = "Saved in Quick Capture → Drafts."
                      draft.review = false
                    } catch { draft.message = error.localizedDescription }
                  }
                }
              }
            #endif
            Button(draft.transcript.isEmpty ? "Attach recording" : "Attach recording and text") {
              do {
                let data = try draft.data()
                try insert(data, draft.transcript)
                draft.showing = false
              } catch { draft.message = error.localizedDescription }
            }.disabled(draft.recognizing)
          }
          if let message = draft.message { Text(message).foregroundStyle(.red) }
          Button(draft.stage == .idle ? "Cancel" : "Discard", role: .cancel) {
            draft.clear()
            draft.showing = false
          }
        }.padding(28).frame(idealWidth: 320, idealHeight: 240)
          .interactiveDismissDisabled(draft.stage != .idle)
          .onDisappear { draft.clear() }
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
    let target = try stageFile(bytes, for: id)
    let text = current.body + (current.body.isEmpty || current.body.hasSuffix("\n") ? "" : "\n")
    guard
      let result = Writing.edit(
        "link", text: text, selection: NSRange(location: text.utf16.count, length: 0),
        target: target, label: name)
    else { throw CocoaError(.fileWriteUnknown) }
    let body = result.body + (transcript.isEmpty ? "" : "\n" + transcript)
    binding(current, \.body).wrappedValue = body
    guard !hasDrafts, item(id)?.body == body else { throw CocoaError(.fileWriteUnknown) }
  }
}

// Capture only the isolated benchmark window. Run with the benchmark binary,
// synthetic media directory and a fresh output directory as arguments.
import AppKit
import ScreenCaptureKit

final class Frames: NSObject, SCStreamOutput, @unchecked Sendable {
  let queue = DispatchQueue(label: "editor.video.capture")
  let dir: URL
  var count = 0
  let context = CIContext()
  init(_ dir: URL) { self.dir = dir }

  func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
    guard type == .screen, let buffer = sample.imageBuffer,
      let metadata = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
        as? [[SCStreamFrameInfo: Any]], let code = metadata.first?[.status] as? Int,
      code == SCFrameStatus.complete.rawValue else { return }
    let image = CIImage(cvPixelBuffer: buffer)
    do {
      try context.writeJPEGRepresentation(of: image,
        to: dir.appendingPathComponent(String(format: "%05d.jpg", count)),
        colorSpace: CGColorSpaceCreateDeviceRGB())
      print(count, sample.presentationTimeStamp.seconds)
      count += 1
    } catch { print(error) }
  }
}

@main struct Capture {
  static func main() async throws {
    let args = CommandLine.arguments
    guard args.count == 4 else { exit(2) }
    let dir = URL(fileURLWithPath: args[3])
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: args[1])
    proc.arguments = ["--video-audit", "--strict", "--task-window", "--rich-blocks", "--large-library",
      "--media-dir", args[2], "--output", dir.appendingPathComponent("video.json").path]
    try proc.run()
    var target: SCWindow?
    while target == nil && proc.isRunning {
      let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
      target = content.windows.first {
        $0.owningApplication?.processID == proc.processIdentifier && $0.frame.width >= 900 && $0.frame.height >= 500
      }
      if target == nil { try await Task.sleep(for: .milliseconds(20)) }
    }
    guard let target else { exit(2) }
    let config = SCStreamConfiguration()
    config.width = Int(target.frame.width)
    config.height = Int(target.frame.height)
    config.showsCursor = false
    config.minimumFrameInterval = CMTime(value: 1, timescale: 120)
    config.queueDepth = 6
    let frames = Frames(dir)
    let stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: target), configuration: config, delegate: nil)
    try stream.addStreamOutput(frames, type: .screen, sampleHandlerQueue: frames.queue)
    try await stream.startCapture()
    while proc.isRunning { try await Task.sleep(for: .milliseconds(20)) }
    try? await stream.stopCapture()
    frames.queue.sync {}
    guard frames.count > 0 else { exit(2) }
    exit(proc.terminationStatus)
  }
}

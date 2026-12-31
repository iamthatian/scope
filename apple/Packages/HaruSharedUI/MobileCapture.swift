#if os(iOS)
  import SwiftUI
  import UIKit
  import VisionKit
  import PencilKit

  private struct Scanner: UIViewControllerRepresentable {
    let finish: (Result<Data, Error>?) -> Void
    func makeCoordinator() -> Delegate { Delegate(finish) }
    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
      let camera = VNDocumentCameraViewController()
      camera.delegate = context.coordinator
      return camera
    }
    func updateUIViewController(_ controller: VNDocumentCameraViewController, context: Context) {}
    final class Delegate: NSObject, VNDocumentCameraViewControllerDelegate {
      let finish: (Result<Data, Error>?) -> Void
      init(_ done: @escaping (Result<Data, Error>?) -> Void) { finish = done }
      func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
        finish(nil)
      }
      func documentCameraViewController(
        _ controller: VNDocumentCameraViewController, didFailWithError error: Error
      ) { finish(.failure(error)) }
      func documentCameraViewController(
        _ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan
      ) {
        guard (1...100).contains(scan.pageCount) else {
          finish(.failure(CocoaError(.fileReadTooLarge)))
          return
        }
        let paper = CGRect(x: 0, y: 0, width: 595, height: 842)
        let data = UIGraphicsPDFRenderer(bounds: paper).pdfData { context in
          for i in 0..<scan.pageCount {
            autoreleasepool {
              let image = scan.imageOfPage(at: i)
              let ratio = min(paper.width / image.size.width, paper.height / image.size.height)
              let size = CGSize(width: image.size.width * ratio, height: image.size.height * ratio)
              context.beginPage()
              image.draw(
                in: CGRect(
                  x: (paper.width - size.width) / 2, y: (paper.height - size.height) / 2,
                  width: size.width, height: size.height))
            }
          }
        }
        finish(.success(data))
      }
    }
  }
  private struct SketchSurface: UIViewRepresentable {
    let canvas: PKCanvasView
    func makeUIView(context: Context) -> PKCanvasView {
      canvas.drawingPolicy = .anyInput
      canvas.maximumSupportedContentVersion = .version2
      let bounds = canvas.drawing.bounds.isEmpty ? CGRect.zero : canvas.drawing.bounds
      canvas.contentSize = CGSize(width: max(1024, bounds.maxX + 32),
                                  height: max(1366, bounds.maxY + 32))
      canvas.tool = PKInkingTool(.pen, color: UIColor(HaruColors.canvasInk), width: 3)
      canvas.overrideUserInterfaceStyle = .light
      canvas.backgroundColor = UIColor(HaruColors.canvasPaper)
      return canvas
    }
    func updateUIView(_ view: PKCanvasView, context: Context) {}
  }
  @MainActor private final class CaptureSession: ObservableObject {
    @Published var scan = false
    @Published var sketch = false
  }

  @MainActor private final class InkSession: ObservableObject {
    let canvas = PKCanvasView()
    init(_ drawing: PKDrawing) {
      canvas.maximumSupportedContentVersion = .version2
      canvas.drawing = drawing
    }
    func image() -> Data? {
      let drawing = canvas.drawing
      guard !drawing.bounds.isEmpty else { return nil }
      let box = drawing.bounds.insetBy(dx: -12, dy: -12)
      guard box.width.isFinite, box.height.isFinite, max(box.width, box.height) <= 16384 else { return nil }
      let format = UIGraphicsImageRendererFormat()
      format.scale = min(2, 2048 / max(box.width, box.height))
      return UIGraphicsImageRenderer(size: box.size, format: format).image { context in
        UIColor(HaruColors.canvasPaper).setFill()
        context.fill(CGRect(origin: .zero, size: box.size))
        drawing.image(from: box, scale: format.scale).draw(at: .zero)
      }.pngData()
    }
  }
  struct MobileCapture: View {
    let insert: (Data, String) -> Void
    let failed: (String) -> Void
    @StateObject private var state = CaptureSession()
    var body: some View {
      HaruActionPopover {
        if VNDocumentCameraViewController.isSupported {
          HaruButton("Scan document", systemImage: "doc.viewfinder") { state.scan = true }
        }
        HaruButton("Sketch", systemImage: "pencil.tip") {
          state.sketch = true
        }
      } label: {
        Label("Scan or draw", systemImage: "pencil.and.scribble")
      }
      .haruTooltip(String(localized: "Scan or draw"))
      .fullScreenCover(isPresented: $state.scan) {
        Scanner { result in
          state.scan = false
          do { if let data = try result?.get() { insert(data, "Scan.pdf") } } catch {
            failed(error.localizedDescription)
          }
        }.ignoresSafeArea()
      }
      .fullScreenCover(isPresented: $state.sketch) {
        HandwritingEditor { _, preview in insert(preview, "Sketch.png") }
      }
    }
  }

  struct HandwritingEditor: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var state: InkSession
    @GraphState private var failure: String?
    let commit: (PKDrawing, Data) throws -> Void

    init(drawing: PKDrawing = PKDrawing(), commit: @escaping (PKDrawing, Data) throws -> Void) {
      _state = StateObject(wrappedValue: InkSession(drawing))
      self.commit = commit
    }

    var body: some View {
      NavigationStack {
        SketchSurface(canvas: state.canvas)
          .navigationTitle("Sketch")
          .navigationBarTitleDisplayMode(.inline)
          .toolbar {
            ToolbarItem(placement: .cancellationAction) {
              HaruButton("Cancel") { dismiss() }
            }
            ToolbarItemGroup(placement: .bottomBar) {
              HaruButton("Pen") {
                state.canvas.tool = PKInkingTool(.pen, color: UIColor(HaruColors.canvasInk), width: 3)
              }
              HaruButton("Pencil") {
                state.canvas.tool = PKInkingTool(.pencil, color: UIColor(HaruColors.canvasInk), width: 5)
              }
              Menu {
                ForEach(HighlightShade.allCases, id: \.self) { shade in
                  Button(shade.rawValue.capitalized) {
                    state.canvas.tool = PKInkingTool(.marker, color: shade.color, width: 18)
                  }
                }
              } label: { Label("Highlighter", systemImage: "highlighter") }
              HaruButton("Eraser") { state.canvas.tool = PKEraserTool(.bitmap) }
              HaruButton("Undo") { state.canvas.undoManager?.undo() }
              HaruButton("Redo") { state.canvas.undoManager?.redo() }
            }
            ToolbarItem(placement: .confirmationAction) {
              HaruButton("Attach") {
                if let data = state.image() {
                  do {
                    try commit(state.canvas.drawing, data)
                    dismiss()
                  } catch { failure = error.localizedDescription }
                } else { failure = String(localized: "Could not encode the drawing") }
              }
            }
          }
      }.interactiveDismissDisabled()
        .alert("Could not save drawing", isPresented: Binding(
          get: { failure != nil }, set: { if !$0 { failure = nil } }
        )) { Button("OK") { failure = nil } } message: { Text(failure ?? "") }
    }
  }
#endif

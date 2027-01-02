#if os(iOS)
  import UIKit
  import VisionKit
  import PencilKit

  final class MobileCapture: UIButton {
    private var scanner: Delegate?
    init(owner: UIViewController, insert: @escaping (Data, String) -> Void, failed: @escaping (String) -> Void) {
      super.init(frame: .zero)
      var style = UIButton.Configuration.tinted()
      style.title = String(localized: "Scan or draw")
      style.image = UIImage(systemName: "pencil.and.scribble")
      style.imagePadding = 8
      configuration = style
      var actions: [UIAction] = []
      if VNDocumentCameraViewController.isSupported {
        actions.append(UIAction(title: String(localized: "Scan document"), image: UIImage(systemName: "doc.viewfinder")) { [weak owner, weak self] _ in
          guard let self, let owner else { return }
          let camera = VNDocumentCameraViewController()
          scanner = Delegate { [weak self, weak camera] result in
            camera?.dismiss(animated: true)
            self?.scanner = nil
            do { if let data = try result?.get() { insert(data, "Scan.pdf") } }
            catch { failed(error.localizedDescription) }
          }
          camera.delegate = scanner
          camera.modalPresentationStyle = .fullScreen
          owner.present(camera, animated: true)
        })
      }
      actions.append(UIAction(title: String(localized: "Sketch"), image: UIImage(systemName: "pencil.tip")) { [weak owner] _ in
        let editor = HandwritingEditor { _, preview in insert(preview, "Sketch.png") }
        let navigation = UINavigationController(rootViewController: editor)
        navigation.modalPresentationStyle = .fullScreen
        owner?.present(navigation, animated: true)
      })
      menu = UIMenu(children: actions)
      showsMenuAsPrimaryAction = true
    }
    required init?(coder: NSCoder) { nil }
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
  @MainActor private final class InkSession {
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
        HaruColors.canvasPaper.setFill()
        context.fill(CGRect(origin: .zero, size: box.size))
        drawing.image(from: box, scale: format.scale).draw(at: .zero)
      }.pngData()
    }
  }
  final class HandwritingEditor: UIViewController {
    private let state: InkSession
    private let commit: (PKDrawing, Data) throws -> Void
    init(drawing: PKDrawing = PKDrawing(), commit: @escaping (PKDrawing, Data) throws -> Void) {
      state = InkSession(drawing)
      self.commit = commit
      super.init(nibName: nil, bundle: nil)
      isModalInPresentation = true
    }
    required init?(coder: NSCoder) { nil }

    override func loadView() {
      let canvas = state.canvas
      canvas.drawingPolicy = .anyInput
      let bounds = canvas.drawing.bounds.isEmpty ? CGRect.zero : canvas.drawing.bounds
      canvas.contentSize = CGSize(width: max(1024, bounds.maxX + 32), height: max(1366, bounds.maxY + 32))
      canvas.tool = PKInkingTool(.pen, color: HaruColors.canvasInk, width: 3)
      canvas.overrideUserInterfaceStyle = .light
      canvas.backgroundColor = HaruColors.canvasPaper
      view = canvas
    }
    override func viewDidLoad() {
      super.viewDidLoad()
      title = String(localized: "Sketch")
      navigationItem.largeTitleDisplayMode = .never
      navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
      navigationItem.rightBarButtonItem = UIBarButtonItem(primaryAction: UIAction(title: String(localized: "Attach")) { [weak self] _ in self?.save() })
      let canvas = state.canvas
      func tool(_ title: String, _ image: String, _ action: @escaping (PKCanvasView) -> Void) -> UIBarButtonItem {
        let item = UIBarButtonItem(image: UIImage(systemName: image), primaryAction: UIAction { [weak canvas] _ in
          if let canvas { action(canvas) }
        })
        item.accessibilityLabel = title
        return item
      }
      let colors = HighlightShade.allCases.map { shade in
        UIAction(title: shade.rawValue.capitalized) { [weak canvas] _ in canvas?.tool = PKInkingTool(.marker, color: shade.color, width: 18) }
      }
      let marker = UIBarButtonItem(image: UIImage(systemName: "highlighter"), menu: UIMenu(children: colors))
      marker.accessibilityLabel = String(localized: "Highlighter")
      toolbarItems = [
        tool(String(localized: "Pen"), "pencil.tip") { $0.tool = PKInkingTool(.pen, color: HaruColors.canvasInk, width: 3) },
        .flexibleSpace(),
        tool(String(localized: "Pencil"), "pencil") { $0.tool = PKInkingTool(.pencil, color: HaruColors.canvasInk, width: 5) },
        .flexibleSpace(), marker, .flexibleSpace(),
        tool(String(localized: "Eraser"), "eraser") { $0.tool = PKEraserTool(.bitmap) },
        .flexibleSpace(), tool(String(localized: "Undo"), "arrow.uturn.backward") { $0.undoManager?.undo() },
        .flexibleSpace(), tool(String(localized: "Redo"), "arrow.uturn.forward") { $0.undoManager?.redo() }
      ]
      navigationController?.setToolbarHidden(false, animated: false)
    }

    private func save() {
      let message: String
      if let data = state.image() {
        do {
          try commit(state.canvas.drawing, data)
          dismiss(animated: true)
          return
        } catch { message = error.localizedDescription }
      } else { message = String(localized: "Could not encode the drawing") }
      let error = UIAlertController(title: String(localized: "Could not save drawing"), message: message, preferredStyle: .alert)
      error.addAction(UIAlertAction(title: String(localized: "OK"), style: .default))
      present(error, animated: true)
    }
  }
#endif

import CoreText
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

struct PrintDocument: FileDocument {
  static let readableContentTypes: [UTType] = [.pdf]
  let data: Data
  init(configuration: ReadConfiguration) throws {
    guard let data = configuration.file.regularFileContents else {
      throw CocoaError(.fileReadCorruptFile)
    }
    self.data = data
  }
  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
    FileWrapper(regularFileWithContents: data)
  }

  init(_ pages: [(String, String)]) throws {
    guard !pages.isEmpty else { throw CocoaError(.fileWriteUnknown) }
    var paper = CGRect(x: 0, y: 0, width: 595, height: 842)
    let buffer = NSMutableData()
    guard let writer = CGDataConsumer(data: buffer),
      let context = CGContext(consumer: writer, mediaBox: &paper, nil)
    else { throw CocoaError(.fileWriteUnknown) }
    let frameBox = CGPath(rect: paper.insetBy(dx: 50, dy: 54), transform: nil)
    let fontKey = NSAttributedString.Key(kCTFontAttributeName as String)
    let heading = CTFontCreateWithName("Helvetica-Bold" as CFString, 19, nil)
    let font = CTFontCreateWithName("Helvetica" as CFString, 12, nil)
    for (title, text) in pages {
      let source = NSMutableAttributedString(string: title + "\n\n", attributes: [fontKey: heading])
      source.append(NSAttributedString(string: text, attributes: [fontKey: font]))
      let setter = CTFramesetterCreateWithAttributedString(source)
      var cursor = 0
      while cursor < source.length {
        let frame = CTFramesetterCreateFrame(
          setter, CFRange(location: cursor, length: 0), frameBox, nil)
        let count = CTFrameGetVisibleStringRange(frame).length
        guard count > 0 else { throw CocoaError(.fileWriteUnknown) }
        context.beginPDFPage(nil)
        context.textMatrix = .identity
        CTFrameDraw(frame, context)
        context.endPDFPage()
        cursor += count
      }
    }
    context.closePDF()
    data = buffer as Data
  }
}
private final class PrintState: ObservableObject {
  @Published var exporting = false
  @Published var message: String?
  var document: PrintDocument?
}
struct PrintExport<Record: Entity>: View {
  let rows: [Record]
  @StateObject private var state = PrintState()
  var body: some View {
    HStack {
      HaruButton("Export text PDF…") {
        do {
          state.document = try make()
          state.exporting = true
        } catch { state.message = error.localizedDescription }
      }
      HaruButton("Print…") {
        do {
          let file = try make()
          #if os(macOS)
            guard let pdf = PDFDocument(data: file.data),
              let op = pdf.printOperation(
                for: .shared, scalingMode: .pageScaleDownToFit, autoRotate: true)
            else { throw CocoaError(.fileReadCorruptFile) }
            op.run()
          #else
            let controller = UIPrintInteractionController.shared
            controller.printingItem = file.data
            controller.present(animated: true)
          #endif
        } catch { state.message = error.localizedDescription }
      }
    }.buttonStyle(.haru(.secondary, scale: .compact)).disabled(rows.isEmpty)
      .fileExporter(
        isPresented: $state.exporting, document: state.document, contentType: .pdf,
        defaultFilename: "Haru " + Record.domain.rawValue
      ) { result in
        state.document = nil
        if case .failure(let error) = result { state.message = error.localizedDescription }
      }
    if let message = state.message { Text(message).foregroundStyle(HaruColors.destructive) }
  }
  func make() throws -> PrintDocument {
    try PrintDocument(
      rows.map { row in
        let title = (row as? Entry)?.date.formatted(date: .long, time: .shortened) ?? row.name
        return (title, row.body)
      })
  }
}

extension PrintDocument {
  static func pages<Record: Entity>(for rows: [Record]) -> [(String, String)] {
    rows.map { row in
      let title = (row as? Entry)?.date.formatted(date: .long, time: .shortened) ?? row.name
      return (title, row.body)
    }
  }

  @MainActor
  static func printRows<Record: Entity>(_ rows: [Record]) throws {
    let file = try PrintDocument(pages(for: rows))
    #if os(macOS)
      guard let pdf = PDFDocument(data: file.data),
        let op = pdf.printOperation(
          for: .shared, scalingMode: .pageScaleDownToFit, autoRotate: true)
      else { throw CocoaError(.fileReadCorruptFile) }
      op.run()
    #else
      let controller = UIPrintInteractionController.shared
      controller.printingItem = file.data
      controller.present(animated: true)
    #endif
  }
}

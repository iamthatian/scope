import CoreText
import Foundation
import PDFKit
import UniformTypeIdentifiers

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct PrintDocument {
  let data: Data

  init(data: Data) {
    self.data = data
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

#if os(macOS)
  @MainActor
  final class PrintExport<Record: Entity>: NSStackView {
    private let rows: [Record]
    private let messageLabel = SettingsUI.label("", font: HaruTypography.supporting, color: HaruColors.destructive)

    init(rows: [Record]) {
      self.rows = rows
      super.init(frame: .zero)
      orientation = .vertical
      alignment = .leading
      spacing = 8
      translatesAutoresizingMaskIntoConstraints = false

      let buttons = NSStackView()
      buttons.orientation = .horizontal
      buttons.spacing = 8

      let exportButton = SettingsUI.button(String(localized: "Export text PDF…")) { [weak self] in
        self?.exportPDF()
      }
      exportButton.isEnabled = !rows.isEmpty

      let printButton = SettingsUI.button(String(localized: "Print…")) { [weak self] in
        self?.printNow()
      }
      printButton.isEnabled = !rows.isEmpty

      buttons.addArrangedSubview(exportButton)
      buttons.addArrangedSubview(printButton)
      addArrangedSubview(buttons)

      messageLabel.isHidden = true
      addArrangedSubview(messageLabel)
    }

    required init?(coder: NSCoder) { nil }

    private func exportPDF() {
      do {
        let doc = try PrintDocument(PrintDocument.pages(for: rows))
        SettingsUI.exportData(
          from: self,
          data: doc.data,
          filename: "Haru " + Record.domain.rawValue + ".pdf",
          type: .pdf
        ) { [weak self] result in
          if case .failure(let error) = result {
            self?.showMessage(error.localizedDescription)
          }
        }
      } catch {
        showMessage(error.localizedDescription)
      }
    }

    private func printNow() {
      do {
        try PrintDocument.printRows(rows)
        showMessage(nil)
      } catch {
        showMessage(error.localizedDescription)
      }
    }

    private func showMessage(_ text: String?) {
      messageLabel.stringValue = text ?? ""
      messageLabel.isHidden = (text ?? "").isEmpty
    }
  }
#else
  @MainActor
  final class PrintExport<Record: Entity>: UIStackView {
    private let rows: [Record]
    private let messageLabel = SettingsUI.label("", font: HaruTypography.supporting, color: HaruColors.destructive)

    init(rows: [Record]) {
      self.rows = rows
      super.init(frame: .zero)
      axis = .vertical
      alignment = .fill
      spacing = 8
      translatesAutoresizingMaskIntoConstraints = false

      let buttons = UIStackView()
      buttons.axis = .horizontal
      buttons.spacing = 8
      buttons.distribution = .fillProportionally

      let exportButton = SettingsUI.button(String(localized: "Export text PDF…")) { [weak self] in
        self?.exportPDF()
      }
      exportButton.isEnabled = !rows.isEmpty

      let printButton = SettingsUI.button(String(localized: "Print…")) { [weak self] in
        self?.printNow()
      }
      printButton.isEnabled = !rows.isEmpty

      buttons.addArrangedSubview(exportButton)
      buttons.addArrangedSubview(printButton)
      addArrangedSubview(buttons)

      messageLabel.isHidden = true
      addArrangedSubview(messageLabel)
    }

    required init(coder: NSCoder) { fatalError("Programmatic print export") }

    private func exportPDF() {
      do {
        let doc = try PrintDocument(PrintDocument.pages(for: rows))
        SettingsUI.exportData(
          from: self,
          data: doc.data,
          filename: "Haru " + Record.domain.rawValue + ".pdf",
          type: .pdf
        ) { [weak self] result in
          if case .failure(let error) = result {
            self?.showMessage(error.localizedDescription)
          }
        }
      } catch {
        showMessage(error.localizedDescription)
      }
    }

    private func printNow() {
      do {
        try PrintDocument.printRows(rows)
        showMessage(nil)
      } catch {
        showMessage(error.localizedDescription)
      }
    }

    private func showMessage(_ text: String?) {
      messageLabel.text = text
      messageLabel.isHidden = (text ?? "").isEmpty
    }
  }
#endif

import AppKit
import CoreText

@main enum RecognitionTest {
  static func draw(_ ctx: CGContext) {
    ctx.setFillColor(gray: 1, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: 1024, height: 256))
    ctx.setFillColor(gray: 0, alpha: 1)
    ctx.textPosition = CGPoint(x: 48, y: 95)
    let line = NSAttributedString(
      string: "HARU CALENDAR", attributes: [.font: NSFont.systemFont(ofSize: 94)])
    CTLineDraw(CTLineCreateWithAttributedString(line), ctx)
  }
  static func main() throws {
    let image = CGContext(
      data: nil, width: 1024, height: 256, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    draw(image)
    let png = NSBitmapImageRep(cgImage: image.makeImage()!).representation(
      using: .png, properties: [:])!
    let buffer = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 1024, height: 256)
    let pdf = CGContext(consumer: CGDataConsumer(data: buffer)!, mediaBox: &box, nil)!
    pdf.beginPDFPage(nil)
    draw(pdf)
    pdf.endPDFPage()
    pdf.closePDF()
    let recognized = try TextRecognition.extract(buffer as Data)
    precondition(recognized.uppercased().contains("CALENDAR"), recognized)
    print("PASS PDF text extraction")
    if CommandLine.arguments.contains("--pdf-only") { return }
    do {
      let result = try TextRecognition.extract(png)
      precondition(result.uppercased().contains("CALENDAR"), result)
      print("PASS Vision OCR for synthetic PNG")
    } catch {
      print("Vision OCR failed:", error)
      exit(1)
    }
  }
}

import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import Vision

enum TextRecognition {
  static func extract(_ data: Data) throws -> String {
    if data.prefix(1024).range(of: Data("%PDF-".utf8)) != nil,
      let provider = CGDataProvider(data: data as CFData), let pdf = CGPDFDocument(provider)
    {
      guard pdf.isUnlocked, pdf.numberOfPages > 0 else { throw CocoaError(.fileReadNoPermission) }
      guard pdf.numberOfPages <= 100 else { throw CocoaError(.fileReadTooLarge) }
      let document = PDFDocument(data: data)
      var pages = [String]()
      for i in 1...pdf.numberOfPages {
        try Task.checkCancellation()
        let text = try autoreleasepool { () throws -> String in
          if let embedded = document?.page(at: i - 1)?.string,
            !embedded.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
          {
            return embedded
          }
          guard let page = pdf.page(at: i) else { throw CocoaError(.fileReadCorruptFile) }
          let bounds = page.getBoxRect(.cropBox)
          guard bounds.width > 0, bounds.height > 0 else { return "" }
          let scale = 2048 / max(bounds.width, bounds.height)
          let w = Int(min(2048, bounds.width * scale))
          let h = Int(min(2048, bounds.height * scale))
          guard
            let ctx = CGContext(
              data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
              space: CGColorSpaceCreateDeviceRGB(),
              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
          else { throw CocoaError(.fileReadCorruptFile) }
          let rect = CGRect(x: 0, y: 0, width: w, height: h)
          ctx.setFillColor(gray: 1, alpha: 1)
          ctx.fill(rect)
          ctx.concatenate(
            page.getDrawingTransform(.cropBox, rect: rect, rotate: 0, preserveAspectRatio: true))
          ctx.drawPDFPage(page)
          guard let image = ctx.makeImage() else { throw CocoaError(.fileReadCorruptFile) }
          return try recognize(image)
        }
        pages.append(text)
      }
      return pages.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 4096,
    ]
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    else { throw CocoaError(.fileReadCorruptFile) }
    return try recognize(image)
  }
  private static func recognize(_ image: CGImage) throws -> String {
    let handler = VNImageRequestHandler(cgImage: image)
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.automaticallyDetectsLanguage = true
    try handler.perform([request])
    return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(
      separator: "\n")
  }
}

  import SwiftUI
  #if os(macOS)
    import AppKit
  #else
    import UIKit
  #endif

  /// Shared geometric priority representation. Storage stays the existing
  /// numeric priority; presentation always uses the same four optical shapes.
  enum TaskPriorityGlyph: Int, CaseIterable, Hashable, Sendable {
    case none = 0
    case low = 1
    case medium = 2
    case high = 3

    init(priority: Int?) {
      self = Self(rawValue: priority ?? 0) ?? .none
    }

    var title: String {
      switch self {
      case .none: String(localized: "None")
      case .low: String(localized: "Low")
      case .medium: String(localized: "Medium")
      case .high: String(localized: "High")
      }
    }

    var color: Color {
      switch self {
      case .high: HaruColors.priorityHigh
      case .medium: HaruColors.priorityMedium
      case .low: .secondary
      case .none: .secondary
      }
    }

    #if os(iOS)
      func image(size: CGFloat = 14) -> UIImage {
        let format = UIGraphicsImageRendererFormat.default()
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: CGSize(width: size, height: size), format: format).image { context in
          context.cgContext.setFillColor(UIColor.label.cgColor)
          context.cgContext.addPath(path(in: CGRect(origin: .zero, size: CGSize(width: size, height: size))).cgPath)
          context.cgContext.fillPath()
        }
        return image.withRenderingMode(.alwaysTemplate)
      }
    #endif

    #if os(macOS)
      var nsColor: NSColor {
        switch self {
        case .high: NSColor(HaruColors.priorityHigh)
        case .medium: NSColor(HaruColors.priorityMedium)
        case .low: .secondaryLabelColor
        case .none: NSColor.secondaryLabelColor.withAlphaComponent(0.62)
        }
      }
    #endif

    /// Normalized path in a 14×14 optical box. The caller scales it into the
    /// destination rectangle so all four states share one footprint.
    func path(in rect: CGRect) -> Path {
      let box: CGFloat = 14
      let scale = min(rect.width, rect.height) / box
      let dx = rect.minX + (rect.width - box * scale) / 2
      let dy = rect.minY + (rect.height - box * scale) / 2
      func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: dx + x * scale, y: dy + y * scale)
      }
      func shape(_ path: inout Path) {
        switch self {
        case .high:
          path.move(to: point(7, 2.2))
          path.addLine(to: point(12.2, 11))
          path.addLine(to: point(1.8, 11))
          path.closeSubpath()
        case .low:
          path.move(to: point(1.8, 3))
          path.addLine(to: point(12.2, 3))
          path.addLine(to: point(7, 11.8))
          path.closeSubpath()
        case .medium:
          path.addRoundedRect(in: CGRect(origin: point(2, 6), size: CGSize(width: 10 * scale, height: 2 * scale)),
            cornerSize: CGSize(width: scale, height: scale))
        case .none:
          path.addRoundedRect(in: CGRect(origin: point(1.8, 6), size: CGSize(width: 4.4 * scale, height: 2 * scale)),
            cornerSize: CGSize(width: scale, height: scale))
          path.addRoundedRect(in: CGRect(origin: point(7.8, 6), size: CGSize(width: 4.4 * scale, height: 2 * scale)),
            cornerSize: CGSize(width: scale, height: scale))
        }
      }
      var path = Path()
      shape(&path)
      return path
    }
  }

  struct TaskPriorityGlyphShape: Shape {
    let glyph: TaskPriorityGlyph

    func path(in rect: CGRect) -> Path { glyph.path(in: rect) }
  }

  struct TaskPriorityGlyphView: View {
    let glyph: TaskPriorityGlyph
    var size: CGFloat = 12
    var tint: Color? = nil

    var body: some View {
      TaskPriorityGlyphShape(glyph: glyph)
        .fill(tint ?? glyph.color)
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
  }

  #if TASKS
  /// Lifecycle presentation for the leading completion control. Ordinary
  /// workflow defaults retain the neutral checkbox; terminal states and
  /// meaningful workflow stages use their expressive geometry.
  enum TaskLifecycleGlyph: Equatable {
    case checkbox
    case completed
    case canceled
    case workflow(Stage)

    static func resolve(completed: Bool, canceled: Bool, stage: Stage, defaultActiveStage: Stage) -> Self {
      if completed { return .completed }
      if canceled { return .canceled }
      return stage.id == defaultActiveStage.id ? .checkbox : .workflow(stage)
    }

    var symbol: String {
      switch self {
      case .checkbox: "circle"
      case .completed: "checkmark.circle.fill"
      case .canceled: "xmark.circle"
      case .workflow(let stage): stage.symbol
      }
    }

    var isWorkflow: Bool {
      if case .workflow = self { return true }
      return false
    }
  }

  enum TaskDateField: Equatable {
    case planned
    case due
  }

  /// One visible task Date, with enough context to keep both legacy fields
  /// editable until they are migrated.
  struct TaskDatePresentation: Equatable {
    let date: Date
    let field: TaskDateField
    let hasAdditional: Bool
    let planned: Date?
    let due: Date?
  }

  enum TaskDisclosureMetrics {
    static func width(for count: String, fontSize: CGFloat = 10.5) -> CGFloat {
      #if os(macOS)
        let font = NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .regular)
        let measured = (count as NSString).size(withAttributes: [.font: font]).width
      #else
        let font = UIFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .regular)
        let measured = (count as NSString).size(withAttributes: [.font: font]).width
      #endif
      return max(28, ceil(measured) + 8)
    }
  }

  #endif

  #if os(macOS)
    enum TaskGlyphImages {
      private static var cache = [String: NSImage]()

      static func priority(_ glyph: TaskPriorityGlyph, size: CGFloat = 14, scale: CGFloat = 2) -> NSImage {
        let key = "priority-\(glyph.rawValue)-\(Int(size * 10))-\(Int(scale * 10))"
        if let cached = cache[key] { return cached }
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
          guard let context = NSGraphicsContext.current?.cgContext else { return false }
          context.setFillColor(glyph.nsColor.cgColor)
          context.addPath(glyph.path(in: rect).cgPath)
          context.fillPath()
          return true
        }
        if cache.count >= 32 { cache.removeAll(keepingCapacity: true) }
        cache[key] = image
        return image
      }
    }
  #endif

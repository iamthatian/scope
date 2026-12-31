#if TASKS
import SwiftUI
import ImageIO
import CryptoKit

// The attachment remains a normal PNG for other clients. Its source travels
// with the preview through draft staging, sync and attachment replacement.
struct SketchBoard: Equatable {
  enum Tool: String, Codable, CaseIterable {
    case select = "cursorarrow", hand = "hand.raised", pen = "pencil.tip", marker = "highlighter"
    case box = "square", oval = "circle", line = "line.diagonal", arrow = "arrow.up.right"
    case text = "textformat", erase = "eraser"
  }
  struct Mark: Equatable, Identifiable {
    var id = UUID().uuidString
    var translation = CGPoint.zero
    var tool: Tool
    var points: [CGPoint]
    var width: CGFloat
    var color: Int
    var text = ""
    var groupID: String?
    var scale, rotation: CGFloat?

    var placement: CanvasBox {
      CanvasBox(rect: localBounds.offsetBy(dx: translation.x, dy: translation.y),
                scale: scale ?? 1, angle: rotation ?? 0)
    }
    var bounds: CGRect { placement.bounds }
    mutating func apply(_ delta: CanvasDelta) {
      let box = placement
      let next = box.applying(delta)
      translation.x += next.rect.midX - box.rect.midX
      translation.y += next.rect.midY - box.rect.midY
      scale = min(10, max(0.1, next.scale))
      rotation = next.angle
    }

    private var localBounds: CGRect {
      guard let first = points.first else { return .zero }
      if tool == .text {
        return CGRect(origin: first, size: (text as NSString).size(withAttributes: [
          .font: NSFont.systemFont(ofSize: 18 + width * 2)]))
      }
      return points.reduce(CGRect(origin: first, size: .zero)) {
        $0.union(CGRect(origin: $1, size: .zero))
      }
    }

    func draw(_ context: CGContext) {
      guard let a = points.first, let b = points.last else { return }
      context.saveGState()
      defer { context.restoreGState() }
      if scale != nil || rotation != nil { context.concatenate(placement.transform) }
      context.translateBy(x: translation.x, y: translation.y)
      let ink = NSColor(SketchBoard.inks[color])
      if tool == .text {
        (text as NSString).draw(at: a, withAttributes: [
          .font: NSFont.systemFont(ofSize: 18 + width * 2), .foregroundColor: ink])
        return
      }
      CanvasPaint.stroke(outline(a, b).cgPath, in: context,
        color: ink.withAlphaComponent(tool == .marker ? 0.34 : 1).cgColor, width: strokeWidth)
    }

    private var strokeWidth: CGFloat { tool == .marker ? width + 14 : width }

    func hit(_ point: CGPoint, tolerance: CGFloat) -> Bool {
      guard let a = points.first, let b = points.last else { return false }
      let box = placement
      let point = box.local(point)
      let tolerance = tolerance / box.scale
      if tool == .text { return box.rect.insetBy(dx: -tolerance, dy: -tolerance).contains(point) }
      let local = CGPoint(x: point.x - translation.x, y: point.y - translation.y)
      return outline(a, b).cgPath.copy(strokingWithWidth: strokeWidth + 2 * tolerance,
        lineCap: .round, lineJoin: .round, miterLimit: 10).contains(local, using: .winding)
    }

    private func outline(_ a: CGPoint, _ b: CGPoint) -> Path {
      var path = Path()
      path.move(to: a)
      switch tool {
      case .box: path.addRoundedRect(in: localBounds, cornerSize: CGSize(width: 6, height: 6))
      case .oval: path.addEllipse(in: localBounds)
      case .arrow:
        path.addLine(to: b)
        let angle = atan2(b.y - a.y, b.x - a.x)
        for direction in [angle - 0.5, angle + 0.5] {
          path.move(to: b)
          path.addLine(to: CGPoint(x: b.x - cos(direction) * 18, y: b.y - sin(direction) * 18))
        }
      default:
        for point in points.dropFirst() { path.addLine(to: point) }
        path.addLine(to: CGPoint(x: b.x + 0.01, y: b.y))
      }
      return path
    }
  }

  static let inks: [Color] = [.black, .red, .orange, .green, .blue, .purple]
  static let filename = "Whiteboard.haru.png"
  private static let prefix = "haru-canvas-v1:"
  private static let legacyPrefix = "haru-board-v1:"
  private static let pigments = ["black", "red", "orange", "green", "blue", "purple"]
  private struct Legacy: Decodable {
    struct Item: Decodable {
      let tool: Tool
      let points: [CGPoint]
      let width: CGFloat
      let color: Int
      let text: String
    }
    let marks: [Item]
  }
  var id = UUID().uuidString
  var marks: [Mark] = []

  func document() throws -> CanvasDocument {
    let elements = try marks.enumerated().map { index, mark -> CanvasDocument.Element in
      guard Self.pigments.indices.contains(mark.color),
            !mark.points.isEmpty else { throw CocoaError(.fileWriteUnknown) }
      let color = Self.pigments[mark.color]
      let points = mark.points.map { [$0.x, $0.y] }
      let content: CanvasDocument.Content
      switch mark.tool {
      case .pen, .marker:
        content = .ink(points: points, pressure: nil, weight: mark.width, pigment: color,
                       marker: mark.tool == .marker, text: mark.text)
      case .select, .hand, .erase:
        throw CocoaError(.fileWriteUnknown)
      default:
        let shape: CanvasDocument.Shape
        switch mark.tool {
        case .box: shape = .rectangle
        case .oval: shape = .ellipse
        case .line: shape = .line
        case .arrow: shape = .arrow
        default: shape = .label
        }
        content = .shape(kind: shape, points: points, weight: mark.width, pigment: color, text: mark.text)
      }
      let box = mark.placement.rect
      // A legacy mark's samples are already in page coordinates. Its local
      // transform starts at identity, preserving fractional and negative points.
      return .init(id: mark.id, order: Int64(index), x: mark.translation.x, y: mark.translation.y, width: box.width,
                   height: box.height, content: content, groupID: mark.groupID,
                   scale: mark.scale, rotation: mark.rotation)
    }
    return CanvasDocument(id: id, mode: .sketch, background: .white,
                          extent: [1280, 720], elements: elements)
  }

  private static func fromDocument(_ document: CanvasDocument) -> Self? {
    guard document.mode == .sketch, document.extent == [1280, 720],
          document.background == .white else { return nil }
    var marks = [Mark]()
    for element in document.elements {
      let tool: Tool, samples: [[CGFloat]], width: CGFloat, pigment: String, text: String
      switch element.content {
      case .ink(let points, nil, let weight, let color, let marker, let value):
        tool = marker ? .marker : .pen
        (samples, width, pigment, text) = (points, weight, color, value)
      case .shape(let kind, let points, let weight, let color, let value):
        switch kind {
        case .rectangle: tool = .box
        case .ellipse: tool = .oval
        case .line: tool = .line
        case .arrow: tool = .arrow
        case .label: tool = .text
        }
        (samples, width, pigment, text) = (points, weight, color, value)
      default: return nil // Keep unsupported artwork as a preview.
      }
      guard let color = pigments.firstIndex(of: pigment) else { return nil }
      let points = samples.map { CGPoint(x: $0[0], y: $0[1]) }
      marks.append(Mark(id: element.id, translation: CGPoint(x: element.x, y: element.y),
                        tool: tool, points: points, width: width, color: color, text: text,
                        groupID: element.groupID, scale: element.scale, rotation: element.rotation))
    }
    return Self(id: document.id, marks: marks)
  }

  static func read(_ data: Data) -> Self? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let png = info[kCGImagePropertyPNGDictionary] as? [CFString: Any],
      let value = png[kCGImagePropertyPNGDescription] as? String,
      value.utf8.count < 16000000 else { return nil }
    let board: Self
    if value.hasPrefix(prefix),
       let bytes = Data(base64Encoded: String(value.dropFirst(prefix.count))),
       let doc = try? CanvasDocument.read(bytes), let decoded = fromDocument(doc) {
      board = decoded
    } else if value.hasPrefix(legacyPrefix),
       let bytes = Data(base64Encoded: String(value.dropFirst(legacyPrefix.count))),
       let legacy = try? JSONDecoder().decode(Legacy.self, from: bytes) {
      let marks = legacy.marks.enumerated().map { i, item in
        Mark(id: "mark-\(i)", tool: item.tool, points: item.points, width: item.width,
             color: item.color, text: item.text)
      }
      let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
      board = Self(id: "sketch-" + digest, marks: marks)
    } else { return nil }
    guard board.marks.allSatisfy({ inks.indices.contains($0.color) && (1...16).contains($0.width)
      && ![Tool.hand, .select, .erase].contains($0.tool)
      && !$0.points.isEmpty && $0.points.allSatisfy { abs($0.x) < 1e7 && abs($0.y) < 1e7 } })
    else { return nil }
    return board
  }

  var extent: CGRect {
    guard let first = marks.first else { return CGRect(x: 0, y: 0, width: 1280, height: 720) }
    return marks.dropFirst().reduce(first.bounds) { $0.union($1.bounds) }.insetBy(dx: -54, dy: -54)
  }

  @MainActor func png() -> Data? {
    let box = extent
    let scale = min(1280 / box.width, 720 / box.height, 2)
    guard let context = CGContext(data: nil, width: 1280, height: 720, bitsPerComponent: 8,
      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.translateBy(x: 0, y: 720)
    context.scaleBy(x: 1, y: -1)
    context.setFillColor(NSColor.white.cgColor)
    context.fill(CGRect(x: 0, y: 0, width: 1280, height: 720))
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
    if marks.isEmpty {
      let prompt = "Click to start drawing" as NSString
      let style: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 32), .foregroundColor: NSColor.gray]
      let size = prompt.size(withAttributes: style)
      prompt.draw(at: CGPoint(x: 640 - size.width/2, y: 360 - size.height/2), withAttributes: style)
    }
    CanvasCamera(origin: CGPoint(x: 640 - box.midX * scale, y: 360 - box.midY * scale),
                 zoom: scale).apply(to: context)
    for mark in marks { mark.draw(context) }
    let result = NSMutableData()
    guard let image = context.makeImage(),
      let dest = CGImageDestinationCreateWithData(result, "public.png" as CFString, 1, nil),
      let bytes = try? JSONEncoder().encode(document()) else { return nil }
    let source = Self.prefix + bytes.base64EncodedString()
    CGImageDestinationAddImage(dest, image, [kCGImagePropertyPNGDictionary: [
      kCGImagePropertyPNGDescription: source]] as CFDictionary)
    guard CGImageDestinationFinalize(dest), Self.read(result as Data) == self else { return nil }
    return result as Data
  }
}

struct PencilSheet: View {
  @State var board: SketchBoard
  let save: (Data) -> Void
  let cancel: () -> Void
  @State private var tool = SketchBoard.Tool.pen
  @State private var color = 0
  @State private var width = 3.0
  @State private var scale: CGFloat = 1
  @State private var center = CGPoint.zero
  @State private var history = [SketchBoard]()
  @State private var redo = [SketchBoard]()
  @State private var before: SketchBoard?
  @State private var start = CGPoint.zero
  @State private var selected = Set<String>()
  @State private var multiple = false
  @State private var snapping = true
  @State private var preview: CanvasDelta?
  @State private var guides: CanvasAlignment?
  @State private var targets: CanvasAlignment.Targets?
  @State private var dragBounds = CGRect.null
  @GestureState private var tracking = false
  @State private var label = ""
  @State private var editingText = false
  @State private var failed = false

  private func record(_ old: SketchBoard) {
    guard old != board else { return }
    history.append(old)
    if history.count > 60 { history.removeFirst() }
    redo.removeAll()
  }

  private var selection: [SketchBoard.Mark] {
    board.marks.filter { selected.contains($0.id) }
  }

  private func editSelected(_ edit: (inout SketchBoard.Mark) -> Void) {
    let old = board
    for i in board.marks.indices where selected.contains(board.marks[i].id) { edit(&board.marks[i]) }
    record(old)
  }

  private func reorder(front: Bool) {
    let old = board
    let rest = board.marks.filter { !selected.contains($0.id) }
    board.marks = front ? rest + selection : selection + rest
    record(old)
  }

  private func duplicate() {
    let old = board
    var groups = [String: String]()
    let copies = selection.map { source in
      var copy = source
      copy.id = UUID().uuidString
      if let id = source.groupID {
        if groups[id] == nil { groups[id] = UUID().uuidString }
        copy.groupID = groups[id]
      }
      copy.translation.x += 16
      copy.translation.y += 16
      return copy
    }
    board.marks.append(contentsOf: copies)
    selected = Set(copies.map(\.id))
    record(old)
  }

  private func beginSelection(at point: CGPoint) {
    guard let hit = board.marks.last(where: { $0.hit(point, tolerance: 7 / scale) }) else {
      selected = []
      return
    }
    let keys = Set(board.marks.compactMap { mark in
      mark.id == hit.id || (hit.groupID != nil && hit.groupID == mark.groupID) ? mark.id : nil
    })
    if multiple { selected.formSymmetricDifference(keys) }
    else if !selected.contains(hit.id) { selected = keys }
    dragBounds = selection.reduce(CGRect.null) { $0.union($1.bounds) }
    if snapping {
      targets = CanvasAlignment.Targets(board.marks.compactMap {
        selected.contains($0.id) ? nil : $0.bounds
      })
    }
  }

  private func fit(_ size: CGSize) {
    let box = board.extent
    center = CGPoint(x: box.midX, y: box.midY)
    scale = min(1, max(0.01, min(size.width / box.width, (size.height - 112) / box.height)))
  }

  private func camera(_ size: CGSize) -> CanvasCamera {
    CanvasCamera(origin: CGPoint(x: size.width/2 - center.x * scale,
                                 y: size.height/2 - center.y * scale), zoom: scale)
  }

  private func input(_ size: CGSize) -> some Gesture {
    DragGesture(minimumDistance: 0).updating($tracking) { _, active, _ in active = true }.onChanged { event in
      let point = camera(size).world(event.location)
      let first = before == nil
      if first {
        before = board
        start = center
        if tool != .select { selected = [] }
      }
      let dx = event.translation.width / scale, dy = event.translation.height / scale
      switch tool {
      case .hand: center = CGPoint(x: start.x - dx, y: start.y - dy)
      case .erase:
        if let i = board.marks.lastIndex(where: { $0.hit(point, tolerance: 7 / scale) }) {
          board.marks.remove(at: i)
        }
      case .select:
        if first { beginSelection(at: camera(size).world(event.startLocation)) }
        guard !multiple, !selected.isEmpty, let before else { return }
        guides = dx == 0 && dy == 0 ? nil : targets?.align(dragBounds, dx: dx, dy: dy, zoom: scale)
        for i in board.marks.indices where selected.contains(board.marks[i].id) {
          let origin = before.marks[i].translation
          board.marks[i].translation = CGPoint(x: origin.x + (guides?.dx ?? dx),
                                              y: origin.y + (guides?.dy ?? dy))
        }
      case .text: start = point
      default:
        if first {
          board.marks.append(.init(tool: tool, points: [point], width: width, color: color))
        } else if let i = board.marks.indices.last {
          if tool == .pen || tool == .marker { board.marks[i].points.append(point) }
          else { board.marks[i].points = [board.marks[i].points[0], point] }
        }
      }
    }.onEnded { _ in
      if let before { record(before) }
      before = nil
      targets = nil
      guides = nil
      if tool == .text { label = ""; editingText = true }
    }
  }

  private var palette: some View {
    HStack(spacing: 3) {
      ForEach(SketchBoard.Tool.allCases, id: \.self) { item in
        Button {
          tool = item
          multiple = false
          selected = []
        } label: {
          Image(systemName: item.rawValue).frame(width: 30, height: 30)
            .background(tool == item ? Color.accentColor.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 7))
        }.help(String(describing: item).capitalized).accessibilityLabel(String(describing: item))
      }
      Divider().frame(height: 18)
      Menu {
        ForEach(SketchBoard.inks.indices, id: \.self) { index in
          Button(["Black","Red","Orange","Green","Blue","Purple"][index]) { color = index }
        }
        Picker("Width", selection: $width) {
          ForEach([1.0, 3, 6, 12], id: \.self) { Text("\(Int($0)) pt").tag($0) }
        }
      } label: { Circle().fill(SketchBoard.inks[color]).frame(width: 16, height: 16) }
        .fixedSize().accessibilityLabel("Ink and width")
    }.buttonStyle(.plain).padding(5).background(.regularMaterial, in: Capsule())
  }

  var body: some View {
    GeometryReader { geo in
      ZStack {
        NativeDrawing { context, size, _ in
          camera(size).apply(to: context)
          for var mark in board.marks {
            if let preview, selected.contains(mark.id) { mark.apply(preview) }
            mark.draw(context)
            if multiple && selected.contains(mark.id) {
              context.setStrokeColor(NSColor.systemBlue.cgColor)
              context.stroke(mark.bounds.insetBy(dx: -4/scale, dy: -4/scale), width: 1/scale)
            }
          }
        }.background(.white).contentShape(Rectangle()).gesture(input(geo.size))
          .onChange(of: tracking) {
            if !tracking, let before {
              board = before
              self.before = nil
              targets = nil
              guides = nil
            }
          }
        if let guides {
          CanvasGuides(camera: camera(geo.size), x: guides.guideX, y: guides.guideY)
        }
        if !selected.isEmpty && tool == .select && !multiple {
          CanvasHandles(camera: camera(geo.size), boxes: selection.map(\.placement),
                        snap: snapping, preview: $preview) { delta in editSelected { $0.apply(delta) } }
        }
        VStack {
          HStack {
            Button("Cancel", action: cancel)
            Spacer()
            Button("Save") {
              if let bytes = board.png() { save(bytes) } else { failed = true }
            }.buttonStyle(.borderedProminent)
          }
          ViewThatFits {
            palette
            ScrollView(.horizontal) { palette }.frame(height: 44)
          }
          Spacer()
          HStack {
            Button { scale = max(0.01, scale / 1.25) } label: { Image(systemName: "minus") }
            Button("\(Int(scale * 100))%") { fit(geo.size) }.help("Fit drawing")
            Button { scale = min(8, scale * 1.25) } label: { Image(systemName: "plus") }
            Button { if let b = history.popLast() { redo.append(board); board = b; selected = [] } }
              label: { Image(systemName: "arrow.uturn.backward") }.keyboardShortcut("z").disabled(history.isEmpty || before != nil)
            Button { if let b = redo.popLast() { history.append(board); board = b; selected = [] } }
              label: { Image(systemName: "arrow.uturn.forward") }.keyboardShortcut("z", modifiers: [.command,.shift]).disabled(redo.isEmpty || before != nil)
            Spacer()
            if tool == .select {
              Toggle("Snap", isOn: $snapping).toggleStyle(.button)
              Toggle("Select multiple", isOn: $multiple).toggleStyle(.button)
              if !selected.isEmpty {
                Menu("Selection") {
                  if selected.count > 1 {
                    Button("Group") {
                      let id = UUID().uuidString
                      editSelected { $0.groupID = id }
                      multiple = false
                    }
                  }
                  if selection.contains(where: { $0.groupID != nil }) {
                    Button("Ungroup") { editSelected { $0.groupID = nil }; selected = [] }
                  }
                  Button("Bring to Front") { reorder(front: true) }
                  Button("Send to Back") { reorder(front: false) }
                  Button("Duplicate") { duplicate() }
                  Button("Delete", role: .destructive) {
                    let old = board
                    board.marks.removeAll { selected.contains($0.id) }
                    selected = []
                    record(old)
                  }
                }.fixedSize().disabled(before != nil)
              }
            }
          }
        }.padding(16)
      }.onAppear { fit(geo.size) }
    }.environment(\.colorScheme, .light)
    .alert("Text", isPresented: $editingText) {
      TextField("Text", text: $label)
      Button("Cancel", role: .cancel) {}
      Button("Add") {
        guard !label.isEmpty else { return }
        let old = board
        board.marks.append(.init(tool: .text, points: [start], width: width, color: color, text: label))
        record(old)
      }
    }
    .alert("Could not encode the drawing", isPresented: $failed) { Button("OK") {} }
  }
}
#endif

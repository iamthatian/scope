#if TASKS
import SwiftUI
import ImageIO

// The attachment remains a normal PNG for other clients. Its source travels
// with the preview through draft staging, sync and attachment replacement.
struct SketchBoard: Codable, Equatable {
  enum Tool: String, Codable, CaseIterable {
    case select = "cursorarrow", hand = "hand.raised", pen = "pencil.tip", marker = "highlighter"
    case box = "square", oval = "circle", line = "line.diagonal", arrow = "arrow.up.right"
    case text = "textformat", erase = "eraser"
  }
  struct Mark: Codable, Equatable {
    var tool: Tool
    var points: [CGPoint]
    var width: CGFloat
    var color: Int
    var text = ""

    var bounds: CGRect {
      guard let first = points.first else { return .zero }
      if tool == .text {
        return CGRect(origin: first, size: (text as NSString).size(withAttributes: [
          .font: NSFont.systemFont(ofSize: 18 + width * 2)]))
      }
      return points.reduce(CGRect(origin: first, size: .zero)) {
        $0.union(CGRect(origin: $1, size: .zero))
      }
    }

    func draw(_ context: inout GraphicsContext) {
      guard let a = points.first, let b = points.last else { return }
      let ink = SketchBoard.inks[color]
      if tool == .text {
        context.draw(Text(text).font(.system(size: 18 + width * 2)).foregroundColor(ink),
                     at: a, anchor: .topLeading)
        return
      }
      context.stroke(outline(a, b), with: .color(ink.opacity(tool == .marker ? 0.34 : 1)),
        style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round, lineJoin: .round))
    }

    private var strokeWidth: CGFloat { tool == .marker ? width + 14 : width }

    func hit(_ point: CGPoint, tolerance: CGFloat) -> Bool {
      guard let a = points.first, let b = points.last else { return false }
      if tool == .text { return bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(point) }
      return outline(a, b).cgPath.copy(strokingWithWidth: strokeWidth + 2 * tolerance,
        lineCap: .round, lineJoin: .round, miterLimit: 10).contains(point, using: .winding)
    }

    private func outline(_ a: CGPoint, _ b: CGPoint) -> Path {
      var path = Path()
      path.move(to: a)
      switch tool {
      case .box: path.addRoundedRect(in: bounds, cornerSize: CGSize(width: 6, height: 6))
      case .oval: path.addEllipse(in: bounds)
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
  private static let prefix = "haru-board-v1:"
  var marks: [Mark] = []

  static func read(_ data: Data) -> Self? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let png = info[kCGImagePropertyPNGDictionary] as? [CFString: Any],
      let value = png[kCGImagePropertyPNGDescription] as? String, value.hasPrefix(prefix),
      value.utf8.count < 16000000,
      let bytes = Data(base64Encoded: String(value.dropFirst(prefix.count))),
      let board = try? JSONDecoder().decode(Self.self, from: bytes),
      board.marks.allSatisfy({ inks.indices.contains($0.color) && (1...16).contains($0.width)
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
    let preview = Canvas { context, size in
      context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white))
      if marks.isEmpty {
        context.draw(Text("Click to start drawing").font(.system(size: 32, design: .rounded))
          .foregroundColor(.gray), at: CGPoint(x: 640, y: 360))
      }
      context.translateBy(x: 640, y: 360)
      context.scaleBy(x: scale, y: scale)
      context.translateBy(x: -box.midX, y: -box.midY)
      for mark in marks { mark.draw(&context) }
    }.frame(width: 1280, height: 720).environment(\.colorScheme, .light)
    let result = NSMutableData()
    guard let image = ImageRenderer(content: preview).cgImage,
      let dest = CGImageDestinationCreateWithData(result, "public.png" as CFString, 1, nil),
      let bytes = try? JSONEncoder().encode(self) else { return nil }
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
  @State private var selected: Int?
  @State private var label = ""
  @State private var editingText = false
  @State private var failed = false

  private func record(_ old: SketchBoard) {
    guard old != board else { return }
    history.append(old)
    if history.count > 60 { history.removeFirst() }
    redo.removeAll()
  }

  private func move(_ index: Int, to destination: Int) {
    let old = board
    let mark = board.marks.remove(at: index)
    board.marks.insert(mark, at: destination)
    selected = destination
    record(old)
  }

  private func fit(_ size: CGSize) {
    let box = board.extent
    center = CGPoint(x: box.midX, y: box.midY)
    scale = min(1, max(0.01, min(size.width / box.width, (size.height - 112) / box.height)))
  }

  private func input(_ size: CGSize) -> some Gesture {
    DragGesture(minimumDistance: 0).onChanged { event in
      let point = CGPoint(x: center.x + (event.location.x - size.width / 2) / scale,
                          y: center.y + (event.location.y - size.height / 2) / scale)
      let first = before == nil
      if first {
        before = board
        start = center
        selected = nil
      }
      let dx = event.translation.width / scale, dy = event.translation.height / scale
      switch tool {
      case .hand: center = CGPoint(x: start.x - dx, y: start.y - dy)
      case .select, .erase:
        if first || tool == .erase {
          selected = board.marks.lastIndex { $0.hit(point, tolerance: 7 / scale) }
        }
        if let i = selected, let before {
          if tool == .erase { board.marks.remove(at: i); selected = nil }
          else { board.marks[i].points = before.marks[i].points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) } }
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
      if tool == .text { label = ""; editingText = true }
    }
  }

  private var palette: some View {
    HStack(spacing: 3) {
      ForEach(SketchBoard.Tool.allCases, id: \.self) { item in
        Button {
          tool = item
          selected = nil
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
        Canvas { context, size in
          context.translateBy(x: size.width / 2, y: size.height / 2)
          context.scaleBy(x: scale, y: scale)
          context.translateBy(x: -center.x, y: -center.y)
          for mark in board.marks { mark.draw(&context) }
          if let i = selected, board.marks.indices.contains(i) {
            context.stroke(Path(board.marks[i].bounds.insetBy(dx: -6, dy: -6)),
                           with: .color(.blue), lineWidth: 1 / scale)
          }
        }.background(.white).contentShape(Rectangle()).gesture(input(geo.size))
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
            Button { if let b = history.popLast() { redo.append(board); board = b; selected = nil } }
              label: { Image(systemName: "arrow.uturn.backward") }.keyboardShortcut("z").disabled(history.isEmpty || before != nil)
            Button { if let b = redo.popLast() { history.append(board); board = b; selected = nil } }
              label: { Image(systemName: "arrow.uturn.forward") }.keyboardShortcut("z", modifiers: [.command,.shift]).disabled(redo.isEmpty || before != nil)
            Spacer()
            if let i = selected, board.marks.indices.contains(i) {
              Menu("Selection") {
                Button("Bring to Front") { move(i, to: board.marks.count - 1) }
                Button("Send to Back") { move(i, to: 0) }
                Button("Duplicate") {
                  let old = board
                  var mark = board.marks[i]
                  mark.points = mark.points.map { CGPoint(x: $0.x + 16, y: $0.y + 16) }
                  board.marks.append(mark)
                  selected = board.marks.count - 1
                  record(old)
                }
                Button("Delete", role: .destructive) {
                  let old = board
                  board.marks.remove(at: i)
                  selected = nil
                  record(old)
                }
              }.fixedSize().disabled(before != nil)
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

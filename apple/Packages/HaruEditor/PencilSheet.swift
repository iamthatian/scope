#if TASKS
import SwiftUI

struct PencilSheet: View {
  let insert: (Data) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var strokes: [Stroke] = []
  @State private var redo: [Stroke] = []
  @State private var drawing = false
  @State private var color = Color.black
  @State private var width = 3.0
  @State private var erasing = false
  @State private var highlighting = false

  private struct Stroke {
    var points: [CGPoint]
    let width: CGFloat
    let ink: Color
  }

  private var paper: some View {
    Canvas { context, _ in
      for stroke in strokes {
        guard let first = stroke.points.first else { continue }
        var path = Path()
        path.move(to: first)
        var previous = first
        for point in stroke.points.dropFirst() {
          path.addQuadCurve(to: CGPoint(x: (point.x + previous.x) / 2, y: (point.y + previous.y) / 2),
            control: previous)
          previous = point
        }
        path.addLine(to: CGPoint(x: previous.x + 0.01, y: previous.y))
        context.stroke(path, with: .color(stroke.ink),
          style: StrokeStyle(lineWidth: stroke.width, lineCap: .round, lineJoin: .round))
      }
    }
    .frame(width: 640, height: 400)
    .background(Color.white)
    .environment(\.colorScheme, .light)
  }

  var body: some View {
    VStack(spacing: 12) {
      HStack {
        Button("Undo", systemImage: "arrow.uturn.backward") {
          if let stroke = strokes.popLast() { redo.append(stroke) }
        }.disabled(strokes.isEmpty)
        Button("Redo", systemImage: "arrow.uturn.forward") {
          if let stroke = redo.popLast() { strokes.append(stroke) }
        }.disabled(redo.isEmpty)
        Spacer()
        Toggle("Highlighter", systemImage: "highlighter", isOn: $highlighting)
          .toggleStyle(.button)
          .onChange(of: highlighting) {
            if highlighting { erasing = false }
            if highlighting && color == .black { color = .yellow }
          }
        ColorPicker("Ink", selection: $color, supportsOpacity: false)
          .onChange(of: color) { erasing = false }
        Slider(value: $width, in: 1...16).frame(width: 116).accessibilityLabel("Stroke width")
        Toggle("Eraser", systemImage: "eraser", isOn: $erasing).toggleStyle(.button)
          .onChange(of: erasing) { if erasing { highlighting = false } }
      }
      paper.contentShape(Rectangle()).gesture(DragGesture(minimumDistance: 0)
        .onChanged { event in
          if !drawing {
            redo.removeAll()
            let size = erasing ? max(width, 18) : (highlighting ? width + 12 : width)
            let ink = erasing ? Color.white : color.opacity(highlighting ? 0.38 : 1)
            strokes.append(Stroke(points: [], width: size, ink: ink))
            drawing = true
          }
          strokes[strokes.count - 1].points.append(event.location)
        }.onEnded { _ in drawing = false })
      HStack {
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Spacer()
        Button("Insert drawing") {
          let renderer = ImageRenderer(content: paper)
          renderer.scale = 2
          guard let image = renderer.cgImage,
            let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return }
          dismiss()
          insert(data)
        }.keyboardShortcut(.defaultAction).disabled(strokes.isEmpty)
      }
    }.padding(16)
  }
}
#endif

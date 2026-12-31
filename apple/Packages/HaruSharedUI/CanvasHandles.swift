import SwiftUI

struct CanvasGuides: View {
  let camera: CanvasCamera
  let x, y: CGFloat?
  var body: some View {
    Canvas { context, size in
      var path = Path()
      if let x {
        let p = x * camera.zoom + camera.origin.x
        path.move(to: CGPoint(x: p, y: 0))
        path.addLine(to: CGPoint(x: p, y: size.height))
      }
      if let y {
        let p = y * camera.zoom + camera.origin.y
        path.move(to: CGPoint(x: 0, y: p))
        path.addLine(to: CGPoint(x: size.width, y: p))
      }
      context.stroke(path, with: .color(.pink), style: StrokeStyle(lineWidth: 1, dash: [5, 3]))
    }.allowsHitTesting(false).accessibilityHidden(true)
  }
}

struct CanvasHandles: View {
  let camera: CanvasCamera
  let boxes: [CanvasBox]
  let snap: Bool
  @Binding var preview: CanvasDelta?
  let commit: (CanvasDelta) -> Void
  @GestureState private var active = false

  private var axis: CGFloat { boxes.count == 1 ? boxes[0].angle : 0 }
  private var bounds: CGRect {
    if boxes.count == 1 {
      var box = boxes[0]
      box.angle = 0
      return box.bounds
    }
    return boxes.reduce(CGRect.null) { $0.union($1.bounds) }
  }
  private var limits: ClosedRange<CGFloat> {
    let scales = boxes.map(\.scale)
    return min(1, 0.1 / (scales.min() ?? 1))...max(1, 10 / (scales.max() ?? 1))
  }
  private func handle(resize: Bool) -> some View {
    func change(_ drag: CGSize) -> CanvasDelta {
      .gesture(bounds, resize: resize, drag: drag, zoom: camera.zoom, snap: snap, limits: limits, axis: axis)
    }
    func apply(_ delta: CanvasDelta) {
      preview = nil
      if delta.factor != 1 || delta.angle != 0 { commit(delta) }
    }
    return Image(systemName: resize ? "arrow.up.left.and.arrow.down.right" : "rotate.right")
      .font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
      .frame(width: 26, height: 26).background(Color.accentColor, in: Circle())
      .overlay(Circle().stroke(.white, lineWidth: 1))
      .frame(width: 40, height: 40).contentShape(Circle())
      .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
        .updating($active) { _, state, _ in state = true }
        .onChanged { preview = change($0.translation) }
        .onEnded { apply(change($0.translation)) })
      .accessibilityLabel(resize ? "Resize selection" : "Rotate selection")
      .accessibilityAdjustableAction { direction in
        let up = direction == .increment
        var delta = CanvasDelta(pivot: CGPoint(x: bounds.midX, y: bounds.midY))
        if resize { delta.factor = min(limits.upperBound, max(limits.lowerBound, up ? 1.1 : 1/1.1)) }
        else { delta.angle = (up ? 1 : -1) * .pi/12 }
        apply(delta)
      }
  }

  var body: some View {
    if !boxes.isEmpty {
      let box = bounds
      let z = camera.zoom
      let center = CGPoint(x: camera.origin.x + box.midX*z, y: camera.origin.y + box.midY*z)
      let w = box.width*z*(preview?.factor ?? 1) + 16
      let h = box.height*z*(preview?.factor ?? 1) + 16
      ZStack {
        Rectangle().stroke(Color.accentColor, style: StrokeStyle(lineWidth: 1, dash: [5,3]))
          .frame(width: w, height: h).allowsHitTesting(false)
        handle(resize: true).offset(x: w/2, y: h/2)
        handle(resize: false).offset(y: -h/2-28)
      }.rotationEffect(.radians(Double(axis + (preview?.angle ?? 0)))).position(center)
        .onChange(of: active) { if !active { preview = nil } }
        .onDisappear { preview = nil }
    }
  }
}

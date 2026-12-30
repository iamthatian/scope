import SwiftUI

#if os(iOS)
import UIKit

struct GraphTouch: UIViewRepresentable {
  let scene: GraphInteraction
  let action: (GraphAction) -> Void

  final class Surface: UIView {
    var graph: GraphTouch?
    private var scale: CGFloat?
    private var anchor = CGPoint.zero

    func install() {
      let pan = UIPanGestureRecognizer(target: self, action: #selector(moveNode))
      pan.maximumNumberOfTouches = 1
      addGestureRecognizer(pan)
      addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(zoom)))
      let single = UITapGestureRecognizer(target: self, action: #selector(tap))
      let double = UITapGestureRecognizer(target: self, action: #selector(open))
      double.numberOfTapsRequired = 2
      single.require(toFail: double)
      addGestureRecognizer(single)
      addGestureRecognizer(double)
    }

    @objc private func tap(_ gesture: UITapGestureRecognizer) {
      guard let graph else { return }
      let point = gesture.location(in: self)
      graph.scene.begin(point)
      graph.scene.finish(point, action: graph.action)
    }
    @objc private func open(_ gesture: UITapGestureRecognizer) {
      guard let graph, let key = graph.scene.hit(gesture.location(in: self)) else { return }
      graph.action(.open(key))
    }
    @objc private func moveNode(_ gesture: UIPanGestureRecognizer) {
      guard let graph, scale == nil else { return }
      let point = gesture.location(in: self)
      switch gesture.state {
      case .began:
        let delta = gesture.translation(in: self)
        graph.scene.begin(CGPoint(x: point.x - delta.x, y: point.y - delta.y))
        graph.scene.drag(point)
      case .changed: graph.scene.drag(point)
      case .ended: graph.scene.finish(point, action: graph.action)
      case .cancelled, .failed: if graph.scene.dragging { graph.scene.cancel() }
      default: break
      }
    }
    @objc private func zoom(_ gesture: UIPinchGestureRecognizer) {
      guard let scene = graph?.scene else { return }
      if gesture.state == .began {
        if scene.dragging { scene.cancel() }
        scale = scene.camera.scale
        anchor = gesture.location(in: self)
      }
      guard let scale else { return }
      let cancelled = gesture.state == .cancelled || gesture.state == .failed
      scene.camera.zoom(cancelled ? scale : scale * gesture.scale, at: anchor)
      scene.redraw()
      if cancelled || gesture.state == .ended { self.scale = nil }
    }
  }
  func makeUIView(context: Context) -> Surface {
    let view = Surface()
    view.install()
    return view
  }
  func updateUIView(_ view: Surface, context: Context) { view.graph = self }
  static func dismantleUIView(_ view: Surface, coordinator: ()) {
    if let scene = view.graph?.scene, scene.dragging { scene.cancel() }
    view.graph = nil
  }
}
#endif

struct GraphMapInput {
  let move: (CGPoint) -> Void
}

#if os(macOS)
import AppKit
extension GraphMapInput: NSViewRepresentable {
  final class Surface: NSView {
    var move: ((CGPoint) -> Void)?
    override var isFlipped: Bool { true }
    override func mouseDown(with event: NSEvent) { move?(convert(event.locationInWindow, from: nil)) }
    override func mouseDragged(with event: NSEvent) { mouseDown(with: event) }
  }
  func makeNSView(context: Context) -> Surface { Surface() }
  func updateNSView(_ view: Surface, context: Context) { view.move = move }
}
#else
extension GraphMapInput: UIViewRepresentable {
  final class Surface: UIControl {
    var move: ((CGPoint) -> Void)?
    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
      move?(touch.location(in: self))
      return true
    }
    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
      move?(touch.location(in: self))
      return true
    }
  }
  func makeUIView(context: Context) -> Surface { Surface() }
  func updateUIView(_ view: Surface, context: Context) { view.move = move }
}
#endif

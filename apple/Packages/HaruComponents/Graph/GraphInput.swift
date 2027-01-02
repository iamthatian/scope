import CoreGraphics
import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

#if os(iOS)

enum GraphTouch {
  final class Surface: UIView, UIContextMenuInteractionDelegate {
    weak var scene: GraphInteraction?
    var action: (GraphAction) -> Void = { _ in }
    private var scale: CGFloat?
    private var anchor = CGPoint.zero

    init(scene: GraphInteraction, action: @escaping (GraphAction) -> Void) {
      self.scene = scene
      self.action = action
      super.init(frame: .zero)
      backgroundColor = .clear
      isOpaque = false
      install()
    }

    required init?(coder: NSCoder) { nil }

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
      addInteraction(UIContextMenuInteraction(delegate: self))
    }

    override func willMove(toWindow newWindow: UIWindow?) {
      super.willMove(toWindow: newWindow)
      if newWindow == nil, let scene, scene.dragging {
        scene.cancel()
      }
    }

    @objc private func tap(_ gesture: UITapGestureRecognizer) {
      guard let scene else { return }
      let point = gesture.location(in: self)
      scene.begin(point)
      scene.finish(point, action: action)
    }

    @objc private func open(_ gesture: UITapGestureRecognizer) {
      guard let scene, let key = scene.hit(gesture.location(in: self)) else { return }
      action(.open(key))
    }

    @objc private func moveNode(_ gesture: UIPanGestureRecognizer) {
      guard let scene, scale == nil else { return }
      let point = gesture.location(in: self)
      switch gesture.state {
      case .began:
        let delta = gesture.translation(in: self)
        scene.begin(CGPoint(x: point.x - delta.x, y: point.y - delta.y))
        scene.drag(point)
      case .changed:
        scene.drag(point)
      case .ended:
        scene.finish(point, action: action)
      case .cancelled, .failed:
        if scene.dragging { scene.cancel() }
      default:
        break
      }
    }

    @objc private func zoom(_ gesture: UIPinchGestureRecognizer) {
      guard let scene else { return }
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

    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction,
      configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
      guard let scene else { return nil }
      let key = scene.hit(location) ?? scene.selection.first
      guard let key else { return nil }
      let anchorPoint = scene.hit(location) != nil ? location : scene.midpoint
      return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
        UIMenu(children: [
          UIAction(title: String(localized: "Task actions")) { [weak self] _ in
            self?.action(.menu(key, anchorPoint))
          }
        ])
      }
    }
  }
}
#endif

enum GraphMapInput {
  #if os(macOS)
  final class Surface: NSView {
    var move: ((CGPoint) -> Void)?

    init(move: ((CGPoint) -> Void)? = nil) {
      self.move = move
      super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override func mouseDown(with event: NSEvent) { move?(convert(event.locationInWindow, from: nil)) }
    override func mouseDragged(with event: NSEvent) { mouseDown(with: event) }
  }
  #else
  final class Surface: UIControl {
    var move: ((CGPoint) -> Void)?

    init(move: ((CGPoint) -> Void)? = nil) {
      self.move = move
      super.init(frame: .zero)
      backgroundColor = .clear
      isOpaque = false
    }

    required init?(coder: NSCoder) { nil }

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
      move?(touch.location(in: self))
      return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
      move?(touch.location(in: self))
      return true
    }
  }
  #endif
}

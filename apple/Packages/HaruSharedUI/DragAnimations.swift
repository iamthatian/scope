import SwiftUI

#if os(macOS)
  import AppKit
  import QuartzCore

  extension NSView {
    /// Interruptible spring displacement and container-geometry transition.
    /// Retargets from the layer's current presentation-layer position and
    /// bounds instead of restarting from the previous model frame, so mid-drag
    /// reversals remain continuous.
    func moveWithSpring(to frame: CGRect, reduceMotion: Bool) {
      guard self.frame != frame else { return }
      guard !reduceMotion, !self.frame.isEmpty, let layer else {
        self.frame = frame
        return
      }
      let presentation = layer.presentation() ?? layer
      let currentPos = presentation.position
      let currentSize = presentation.bounds.size
      self.frame = frame
      guard let target = self.layer else { return }
      let finalPos = target.position
      let finalSize = target.bounds.size

      let frequency = 2 * Double.pi / DragDropTuning.displacementSpringResponse
      let stiffness = frequency * frequency
      let damping = 2 * DragDropTuning.displacementSpringDamping * frequency

      func addSpring(keyPath: String, key: String, delta: CGFloat) {
        target.removeAnimation(forKey: key)
        guard abs(delta) > 0.25 else { return }
        let spring = CASpringAnimation(keyPath: keyPath)
        spring.stiffness = stiffness
        spring.damping = damping
        spring.mass = 1
        spring.fromValue = delta
        spring.toValue = 0
        spring.isAdditive = true
        spring.duration = spring.settlingDuration
        target.add(spring, forKey: key)
      }

      addSpring(keyPath: "position.x", key: "displace.x", delta: currentPos.x - finalPos.x)
      addSpring(keyPath: "position.y", key: "displace.y", delta: currentPos.y - finalPos.y)
      addSpring(keyPath: "bounds.size.width", key: "displace.w", delta: currentSize.width - finalSize.width)
      addSpring(keyPath: "bounds.size.height", key: "displace.h", delta: currentSize.height - finalSize.height)
    }

    /// Standard 120ms placeholder/target fade-in honoring Reduced Motion.
    func animateDragAppearance(reduceMotion: Bool, duration: Double = DragDropTuning.pickupDuration) {
      guard alphaValue < 1 else { return }
      if reduceMotion {
        alphaValue = 1
      } else {
        NSAnimationContext.runAnimationGroup { context in
          context.duration = duration
          context.timingFunction = CAMediaTimingFunction(name: .easeOut)
          animator().alphaValue = 1
        }
      }
    }
  }

  extension NSScrollView {
    /// Shared edge-band vertical autoscrolling during drag operations.
    /// Returns true if the clip view scrolled.
    @discardableResult
    func dragAutoscroll(for windowPoint: CGPoint, band: CGFloat = DragDropTuning.autoscrollBand) -> Bool {
      guard let doc = documentView else { return false }
      let point = contentView.convert(windowPoint, from: nil)
      let visible = contentView.bounds
      var dy: CGFloat = 0
      let topDistance = point.y - visible.minY
      let bottomDistance = visible.maxY - point.y
      if topDistance >= 0, topDistance < band {
        let ratio = (band - topDistance) / band
        dy = -max(4, ratio * 18)
      } else if bottomDistance >= 0, bottomDistance < band {
        let ratio = (band - bottomDistance) / band
        dy = max(4, ratio * 18)
      }
      guard dy != 0 else { return false }
      let maxY = max(0, doc.frame.height - visible.height)
      let nextY = min(max(0, visible.origin.y + dy), maxY)
      guard abs(nextY - visible.origin.y) > 0.5 else { return false }
      contentView.scroll(to: NSPoint(x: visible.origin.x, y: nextY))
      reflectScrolledClipView(contentView)
      return true
    }
  }
#endif

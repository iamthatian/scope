#if os(macOS)
  import AppKit
  import QuartzCore

  /// Shared layer transition for mounted modal surfaces. Hosts decide when a
  /// transition runs; this type only owns the animation.
  @MainActor enum PresentationTransition {
    static let duration: CFTimeInterval = 0.14

    static func fade(
      _ surface: NativeModalSurface,
      from: Float,
      to: Float,
      completion: (() -> Void)? = nil
    ) {
      let animation = CABasicAnimation(keyPath: "opacity")
      animation.fromValue = from
      animation.toValue = to
      animation.duration = duration
      animation.fillMode = .forwards
      animation.isRemovedOnCompletion = false
      CATransaction.begin()
      CATransaction.setCompletionBlock(completion)
      surface.layer?.add(animation, forKey: "presentation")
      CATransaction.commit()
    }
  }
#endif

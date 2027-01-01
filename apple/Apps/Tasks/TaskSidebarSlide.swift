import AppKit
import SwiftUI

/// Give Core Animation two fixed layouts. A moving split constraint would
/// remeasure the editor, text selection and inspector on every display tick.
struct TaskSidebarSlide<Content: View>: NSViewRepresentable {
  let visible: Bool
  let offset: CGFloat
  var retainContents = false
  @ViewBuilder let content: () -> Content

  func makeNSView(context: Context) -> TaskSidebarHost { TaskSidebarHost() }

  func updateNSView(_ view: TaskSidebarHost, context: Context) {
    if visible {
      view.host.rootView = AnyView(content().environment(\.self, context.environment))
    }
    view.retainContents = retainContents
    view.setVisible(visible, offset: offset, reduceMotion: context.environment.accessibilityReduceMotion)
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: TaskSidebarHost, context: Context) -> CGSize? {
    guard let width = proposal.width, let height = proposal.height,
      width.isFinite, height.isFinite else { return nil }
    return CGSize(width: width, height: height)
  }
}

final class TaskSidebarHost: NSView, HoverBarrier {
  let host = NSHostingView(rootView: AnyView(EmptyView()))
  private(set) var shown: Bool?
  var blocksHover: Bool { shown == true }
  var retainContents = false
  private var revision = 0
  static let slideKey = "taskSidebarSlide"

  init() {
    super.init(frame: .zero)
    host.sizingOptions = []
    host.safeAreaRegions = []
    host.wantsLayer = true
    host.autoresizingMask = [.width, .height]
    host.frame = bounds
    addSubview(host)
  }

  required init?(coder: NSCoder) { fatalError("Programmatic sidebar") }

  override func viewWillMove(toWindow next: NSWindow?) {
    if let window, window !== next {
      WindowPointerRouter.detachBarrier(self, from: window)
    }
    super.viewWillMove(toWindow: next)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if let window {
      WindowPointerRouter.attachBarrier(self, to: window)
    }
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    shown == true ? super.hitTest(point) : nil
  }

  func setVisible(_ visible: Bool, offset: CGFloat, reduceMotion: Bool) {
    guard shown != visible else { return }
    let animate = shown != nil && window?.isVisible == true && !reduceMotion
    shown = visible
    if let window { WindowPointerRouter.refresh(in: window) }
    revision += 1
    let current = revision
    guard animate, let layer = host.layer else {
      host.layer?.removeAnimation(forKey: Self.slideKey)
      host.isHidden = !visible
      if !visible && !retainContents { host.rootView = AnyView(EmptyView()) }
      return
    }
    let start = layer.animation(forKey: Self.slideKey) == nil
      ? (visible ? offset : 0) : (layer.presentation()?.transform.m41 ?? 0)
    host.isHidden = false
    let slide = CALayer.sidebarTranslation(from: start, to: visible ? 0 : offset)
    // Use the same time base for the first sample and the committed animation.
    // A deferred transaction can otherwise shift the start after motion begins.
    slide.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil)
    // Hold the closing position until AppKit releases the hosted controls.
    slide.fillMode = .forwards
    slide.isRemovedOnCompletion = visible
    CATransaction.begin()
    if !visible {
      CATransaction.setCompletionBlock { [weak self] in
        MainActor.assumeIsolated {
          guard let self, self.revision == current else { return }
          self.host.isHidden = true
          if !self.retainContents { self.host.rootView = AnyView(EmptyView()) }
          self.host.layer?.removeAnimation(forKey: Self.slideKey)
        }
      }
    }
    layer.add(slide, forKey: Self.slideKey)
    CATransaction.commit()
  }
}

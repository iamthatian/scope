import Foundation
#if os(macOS)
import AppKit
#endif

enum WindowChrome {
  static let barHeight: CGFloat = HaruMetrics.windowHeader
  static let trafficLightClearance: CGFloat = 76
  static let edgePadding: CGFloat = 14
}

#if os(macOS)
extension Notification.Name {
  /// Posted by the owning window content when the measured native titlebar
  /// axis changes so window-overlay controls can re-place themselves.
  static let windowChromeGeometryDidChange = Notification.Name(
    "HaruWindowChromeGeometryDidChange")
}
#endif

/// Shared placement for every custom control living in the window header.
/// Coordinates are top-down (flipped) so a control's center is independent of
/// its own height.
enum HeaderPlacement {
  static func frame(
    x: CGFloat,
    centerY: CGFloat,
    width: CGFloat,
    height: CGFloat,
    scale: CGFloat = 0
  ) -> CGRect {
    let rawY = centerY - height / 2
    let y = scale > 0 ? (rawY * scale).rounded(.toNearestOrAwayFromZero) / scale : rawY
    return CGRect(x: x, y: y, width: width, height: height)
  }
}

#if os(macOS)
/// Window-relative chrome geometry derived from the native titlebar controls.
///
/// Custom header content (navigation buttons, breadcrumbs, page actions) reads
/// this once per window and places itself against `controlCenterY` instead of
/// hardcoding offsets. The native traffic lights stay untouched.
@MainActor struct WindowChromeGeometry: Equatable {
  let headerHeight: CGFloat
  /// Distance from the top of the window content to the native control center.
  let controlCenterY: CGFloat
  let backingScale: CGFloat
  /// Window base-coordinate Y of the measured native axis. `nil` means the
  /// native controls are unavailable (hidden/full screen) and `controlCenterY`
  /// is the fallback used everywhere.
  private let controlWindowY: CGFloat?

  init(
    headerHeight: CGFloat = WindowChrome.barHeight,
    controlCenterY: CGFloat? = nil,
    backingScale: CGFloat = 1
  ) {
    self.headerHeight = headerHeight
    self.controlCenterY = controlCenterY ?? headerHeight / 2
    self.backingScale = max(1, backingScale)
    self.controlWindowY = nil
  }

  private init(
    headerHeight: CGFloat,
    controlCenterY: CGFloat,
    backingScale: CGFloat,
    controlWindowY: CGFloat?
  ) {
    self.headerHeight = headerHeight
    self.controlCenterY = controlCenterY
    self.backingScale = max(1, backingScale)
    self.controlWindowY = controlWindowY
  }

  static let fallback = WindowChromeGeometry()

  /// Measures the native traffic light axis in window coordinates. The axis is
  /// projected into any view on demand, so resizing or moving the window never
  /// leaves consumers with stale offsets.
  static func measure(window: NSWindow, root: NSView? = nil) -> WindowChromeGeometry {
    let scale = max(1, window.backingScaleFactor)
    let header = WindowChrome.barHeight
    guard let root = root ?? window.contentView, root.window === window else {
      return .fallback
    }
    for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
      guard let button = window.standardWindowButton(type), !button.isHidden,
        button.window === window
      else { continue }
      let windowRect = button.convert(button.bounds, to: nil)
      guard windowRect.width > 0, windowRect.height > 0 else { continue }
      let rootRect = root.convert(windowRect, from: nil)
      let fromTop = root.isFlipped ? rootRect.midY : root.bounds.height - rootRect.midY
      // Full screen and hidden-titlebar states can move the buttons outside
      // the content header; treat those as unavailable instead of corrupting
      // the header layout.
      guard fromTop > 0, fromTop <= header else { continue }
      return WindowChromeGeometry(
        headerHeight: header,
        controlCenterY: fromTop,
        backingScale: scale,
        controlWindowY: windowRect.midY
      )
    }
    return WindowChromeGeometry(
      headerHeight: header, controlCenterY: nil, backingScale: scale)
  }

  /// Distance from `container`'s top edge to the shared header axis.
  func centerY(in container: NSView) -> CGFloat {
    guard let controlWindowY, container.window != nil else { return controlCenterY }
    let local = container.convert(NSPoint(x: 0, y: controlWindowY), from: nil)
    return container.isFlipped ? local.y : container.bounds.height - local.y
  }

  /// Frame for a control of arbitrary height centered on the shared axis.
  func frame(x: CGFloat, width: CGFloat, height: CGFloat, in container: NSView) -> CGRect {
    HeaderPlacement.frame(
      x: x, centerY: centerY(in: container), width: width, height: height, scale: backingScale)
  }
}
#endif

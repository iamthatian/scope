import SwiftUI
#if os(macOS)
  import AppKit
#elseif os(iOS)
  import UIKit
#endif

extension View {
  func haruContextMenu<Actions: View>(
    enabled: Bool = true, @ViewBuilder actions: @escaping () -> Actions
  ) -> some View {
    modifier(HaruContextMenu(enabled: enabled, actions: actions))
  }
}

private struct HaruContextMenu<Actions: View>: ViewModifier {
  let enabled: Bool
  @ViewBuilder let actions: () -> Actions
  @Environment(\.isEnabled) private var isEnabled
  @SwiftUI.State private var presented = false
  @SwiftUI.State private var anchor = UnitPoint.center
  #if !os(macOS)
    @SwiftUI.State private var id = UUID().uuidString
  #endif

  func body(content: Content) -> some View {
    content
      #if os(macOS)
        .overlay {
          if enabled && isEnabled {
            HaruSecondaryClick { point in
              anchor = point
              presented = true
            }
            .accessibilityHidden(true)
          }
        }
      #elseif os(iOS)
        .modifier(HaruPointerMenu(open: open))
      #endif
      .accessibilityActions {
        if enabled && isEnabled {
          Button("Show actions") { open() }
        }
      }
      #if os(macOS)
        .background {
          if presented {
            ContextAnchor(point: anchor, presented: $presented) {
              HaruActionList(close: { presented = false }, content: actions)
            }
          }
        }
        .onDisappear { if presented { presented = false } }
      #else
        .haruAnchoredPopover(
          id: id, isPresented: $presented, anchor: .point(anchor), allowNesting: true
        ) {
          HaruActionList(close: { presented = false }, content: actions)
        }
      #endif
  }

  private func open() {
    guard enabled && isEnabled else { return }
    anchor = .center
    presented = true
  }
}

#if os(macOS)
  // Only an open menu owns a host. Retain Haru's nested actions, controls
  // and keyboard handling inside the same popover used by native task cells.
  private struct ContextAnchor<Panel: View>: NSViewRepresentable {
    let point: UnitPoint
    @Binding var presented: Bool
    @ViewBuilder let panel: () -> Panel

    func makeNSView(context: Context) -> Anchor { Anchor() }

    func updateNSView(_ view: Anchor, context: Context) {
      let environment = context.environment
      let content = AnyView(panel().background(HaruColors.surfacePopover)
        .haruTooltipHost().environment(\.self, environment))
      view.point = point
      view.close = { presented = false }
      view.tooltip = environment.haruTooltipCoordinator
      view.setContent(content)
    }

    static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.detach() }

    final class Anchor: NSView, NSPopoverDelegate {
      override var isFlipped: Bool { true }
      override func hitTest(_ point: NSPoint) -> NSView? { nil }
      var point = UnitPoint.center
      var close: (() -> Void)?
      weak var tooltip: TooltipCoordinator?
      private var panel: NSPopover?
      private var controller: NSHostingController<AnyView>?
      private var queued = false

      func setContent(_ content: AnyView) {
        if let controller { controller.rootView = content }
        else {
          controller = NSHostingController(rootView: content)
          controller?.sizingOptions = [.preferredContentSize]
        }
        schedule()
      }

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { panel?.close() } else { schedule() }
      }

      private func schedule() {
        guard !queued, panel == nil else { return }
        queued = true
        DispatchQueue.main.async { [weak self] in self?.show() }
      }

      private func show() {
        queued = false
        guard window != nil, let controller, panel == nil, close != nil else { return }
        tooltip?.dismiss(reason: .competingPresentation)
        let popover = NSPopover()
        panel = popover
        popover.delegate = self
        popover.behavior = .transient
        popover.animates = false
        popover.contentViewController = controller
        popover.contentSize = controller.view.fittingSize
        popover.show(relativeTo: NSRect(x: bounds.width * point.x, y: bounds.height * point.y,
          width: 1, height: 1), of: self, preferredEdge: .maxY)
      }

      func popoverDidClose(_ notification: Notification) {
        let done = close
        detach()
        done?()
      }

      func detach() {
        close = nil
        panel?.delegate = nil
        panel?.close()
        panel = nil
        controller = nil
      }
    }
  }

  /// Accept only secondary clicks. Primary buttons, text selection, dragging and
  /// scrolling must reach the underlying row just as they do without a menu.
  private struct HaruSecondaryClick: NSViewRepresentable {
    let open: (UnitPoint) -> Void

    func makeNSView(context: Context) -> ClickView { ClickView() }
    func updateNSView(_ view: ClickView, context: Context) { view.open = open }

    final class ClickView: NSView {
      var open: ((UnitPoint) -> Void)?
      private weak var lastControlClick: NSEvent?
      override var isFlipped: Bool { true }

      override func hitTest(_ point: NSPoint) -> NSView? {
        guard let event = NSApp.currentEvent,
          event.type == .rightMouseDown ||
            (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
        else { return nil }
        guard let hit = super.hitTest(point) else { return nil }
        // SwiftUI can consume Control-click before mouseDown reaches this view.
        // Defer presentation until hit testing finishes, once per event.
        if event.type == .leftMouseDown, lastControlClick !== event {
          lastControlClick = event
          DispatchQueue.main.async { [weak self] in self?.show(event) }
        }
        return hit
      }

      override func rightMouseDown(with event: NSEvent) { show(event) }
      override func mouseDown(with event: NSEvent) {}

      private func show(_ event: NSEvent) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let point = convert(event.locationInWindow, from: nil)
        open?(UnitPoint(x: point.x / bounds.width, y: point.y / bounds.height))
      }
    }
  }
#elseif os(iOS)
  private struct HaruPointerMenu: ViewModifier {
    let open: () -> Void

    func body(content: Content) -> some View {
      if #available(iOS 18, *) {
        content.gesture(LongPress(open: open)).gesture(SecondaryTap(open: open))
      } else {
        content.onLongPressGesture(minimumDuration: 0.5, perform: open)
      }
    }

    @available(iOS 18, *)
    private struct LongPress: UIGestureRecognizerRepresentable {
      let open: () -> Void
      func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let press = UILongPressGestureRecognizer()
        press.minimumPressDuration = 0.5
        return press
      }
      func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        if recognizer.state == .began { open() }
      }
    }

    @available(iOS 18, *)
    private struct SecondaryTap: UIGestureRecognizerRepresentable {
      let open: () -> Void

      func makeUIGestureRecognizer(context: Context) -> UITapGestureRecognizer {
        let tap = UITapGestureRecognizer()
        tap.buttonMaskRequired = .secondary
        tap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        return tap
      }

      func handleUIGestureRecognizerAction(_ recognizer: UITapGestureRecognizer, context: Context) {
        open()
      }
    }
  }
#endif

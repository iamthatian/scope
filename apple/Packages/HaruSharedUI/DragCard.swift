#if TASKS
import SwiftUI

// Keep the lift in window coordinates. Native drag images are composited by
// the system and can retain the source width and opacity across containers.
@MainActor final class DragCard: ObservableObject {
  static let shared = DragCard()
  weak var canvas: MarkerView?
  private(set) var sourceSize = CGSize.zero
  private(set) var content: AnyView?
  private var grab = CGPoint(x: 0.5, y: 0.5)
  var cornerRadius: CGFloat = 6
  @Published var frame: CGRect?
  var inHours = false {
    didSet {
      if inHours {
        #if os(macOS)
        hideOverflow()
        #endif
        if frame != nil { frame = nil }
      }
    }
  }

  private var sessionToken: UInt64?
  private var sourceFrame: CGRect?
  private var sourceIDs = Set<String>()
  #if os(macOS)
  private(set) var overflow: NSPanel?
  private var pendingLanding: CGRect?

  func prepareLanding(screen: CGRect) -> Bool {
    guard isLifting, !screen.isEmpty, let canvas, let window = canvas.window else { return false }
    pendingLanding = canvas.convert(window.convertFromScreen(screen), from: nil)
    return true
  }
  #endif
  private var flight: UUID?
  var isLifting: Bool { content != nil && !settling }
  var settling: Bool { flight != nil }

  func begin(_ size: CGSize, content: AnyView) {
    Regions.shared.leave()
    reset()
    grab = CGPoint(x: 0.5, y: 0.5)
    sourceSize = size
    self.content = content
    cornerRadius = 6
    inHours = false
  }

  // Capture before the first layout pass can collapse the native source.
  func capture(_ rect: CGRect, in host: MarkerView, at pointer: CGPoint) {
    guard isLifting, let canvas, host.window === canvas.window else { return }
    sessionToken = DragSessionCoordinator.shared.session
    let source = host.convert(rect, to: canvas)
    guard !source.isEmpty else { return }
    let point = host.convert(pointer, to: canvas)
    grab.x = min(1, max(0, (point.x - source.minX) / source.width))
    grab.y = min(1, max(0, (point.y - source.minY) / source.height))
    sourceFrame = source
    sourceIDs = Regions.shared.dragIDs
  }

  // A destination outside this surface can finish the coordinator first.
  // Only release the card captured by this native session.
  func endSession(_ token: UInt64, committed: Bool) {
    guard sessionToken == token, isLifting else { return }
    #if os(macOS)
    if committed, let pendingLanding { settle(at: pendingLanding, ids: sourceIDs) }
    #endif
    end(committed: committed)
  }

  func end(committed: Bool) {
    if !committed, !settling, let sourceFrame, frame != nil {
      LandingVisibility.shared.returning = sourceIDs
      settle(at: sourceFrame, ids: sourceIDs)
    }
    finish()
  }

  // The native session ends before the floating row reaches its slot.
  func settle(at target: CGRect, ids: Set<String>) {
    guard frame != nil, !inHours, !target.isEmpty else { return }
    #if os(macOS)
    guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
    #else
    guard !UIAccessibility.isReduceMotionEnabled else { return }
    #endif
    let token = UUID()
    flight = token
    LandingVisibility.shared.ids = ids
    #if os(macOS)
    if let overflow, let destination = screenFrame(for: target) {
      frame = target
      NSAnimationContext.runAnimationGroup { context in
        context.duration = DragDropTuning.settlementDuration
        context.timingFunction = CAMediaTimingFunction(name: .easeOut)
        overflow.animator().setFrame(destination, display: true)
      } completionHandler: {
        Task { @MainActor in
          if self.flight == token { self.reset() }
        }
      }
      return
    }
    #endif
    withAnimation(.easeOut(duration: DragDropTuning.settlementDuration), completionCriteria: .removed) {
      frame = target
    } completion: {
      guard self.flight == token else { return }
      self.reset()
    }
  }

  func finish() {
    if !settling { reset() }
  }

  func reset() {
    flight = nil
    sessionToken = nil
    sourceFrame = nil
    sourceIDs = []
    #if os(macOS)
    pendingLanding = nil
    hideOverflow()
    #endif
    LandingVisibility.shared.clear()
    frame = nil
    content = nil
    inHours = false
  }

  #if os(macOS)
  // A SwiftUI overlay is clipped by its window. Use a mouse-transparent
  // panel just large enough for the card and shadow when crossing that edge.
  private func screenFrame(for rect: CGRect) -> CGRect? {
    guard let canvas, let window = canvas.window else { return nil }
    return window.convertToScreen(canvas.convert(rect.insetBy(dx: -12, dy: -12), to: nil))
  }

  private func hideOverflow() {
    overflow?.orderOut(nil)
    overflow = nil
  }

  private func showOverflow(_ rect: CGRect) {
    guard let screen = screenFrame(for: rect), let content else { return }
    if let overflow {
      overflow.setFrame(screen, display: true)
      return
    }
    let panel = NSPanel(contentRect: screen, styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    panel.ignoresMouseEvents = true
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.level = .floating
    panel.isExcludedFromWindowsMenu = true
    panel.hidesOnDeactivate = false
    let host = NSHostingView(rootView: CardFace(content: content, radius: cornerRadius, settling: false)
      .padding(12).allowsHitTesting(false).accessibilityHidden(true))
    host.sizingOptions = []
    panel.contentView = host
    panel.setFrame(screen, display: true)
    overflow = panel
    panel.orderFront(nil)
  }

  func move(screen: CGPoint) {
    guard let window = canvas?.window else { return }
    move(windowPoint: window.convertPoint(fromScreen: screen))
  }
  #endif

  func move(windowPoint: CGPoint) {
    guard !settling, content != nil, !inHours, let canvas, canvas.window != nil else { return }
    let point = canvas.convert(windowPoint, from: nil)
    let container = Regions.shared.current?.bounds.width ?? sourceSize.width
    let width = sourceSize.width > container ? max(1, container - 12) : sourceSize.width
    let height = sourceSize.height
    guard width > 0, height > 0 else { return }
    let next = CGRect(x: point.x - width * grab.x, y: point.y - height * grab.y,
                      width: width, height: height)
    #if os(macOS)
    if canvas.bounds.contains(next) { hideOverflow() }
    else { showOverflow(next) }
    #endif
    if next != frame { frame = next }
  }
}

final class CalendarDragCanvas {
  weak var view: MarkerView?
}

extension EnvironmentValues {
  @Entry var calendarDragCanvas: CalendarDragCanvas? = nil
}

private struct CardCanvas {
  let owner: CalendarDragCanvas
  @MainActor func make() -> Region.Marker {
    let view = Region.Marker()
    owner.view = view
    #if HARU_DRAG_LAB
    DragCard.shared.canvas = view
    #endif
    return view
  }
}
#if os(macOS)
extension CardCanvas: NSViewRepresentable {
  func makeNSView(context: Context) -> NSView { make() }
  func updateNSView(_ view: NSView, context: Context) {}
}
#else
extension CardCanvas: UIViewRepresentable {
  func makeUIView(context: Context) -> UIView { let view = make(); view.isUserInteractionEnabled = false; return view }
  func updateUIView(_ view: UIView, context: Context) {}
}
#endif

private struct CardFace: View {
  let content: AnyView
  let radius: CGFloat
  let settling: Bool
  var body: some View {
    let outline = RoundedRectangle(cornerRadius: radius, style: .continuous)
    content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
      .background(.background, in: outline)
      .clipShape(outline)
      .shadow(color: .black.opacity(settling ? 0 : 0.18), radius: 4, y: 2)
  }
}

struct DragLayer: View {
  let owner: CalendarDragCanvas
  @ObservedObject private var card = DragCard.shared
  private var inlineFrame: CGRect? {
    #if os(macOS)
    if card.overflow != nil { return nil }
    #endif
    return card.canvas === owner.view ? card.frame : nil
  }
  var body: some View {
    CardCanvas(owner: owner)
      .overlay(alignment: .topLeading) {
        if let rect = inlineFrame, let content = card.content {
          CardFace(content: content, radius: card.cornerRadius, settling: card.settling)
            .frame(width: rect.width, height: rect.height)
            .offset(x: rect.minX, y: rect.minY)
            .transaction { if !card.settling { $0.animation = nil } }
        }
      }
      .allowsHitTesting(false).accessibilityHidden(true)
  }
}

// Displace only the visuals. The native targets keep their original frames
// so crossing a row boundary cannot change the hit result under the pointer.
@MainActor final class SavedMove: ObservableObject {
  @Published private(set) var source: String?
  @Published private(set) var target: String?
  private var positions = [String: Int]()
  var widths: [String: CGFloat] = [:]

  func displacement(_ id: String) -> CGFloat {
    guard let source, let width = widths[source] else { return 0 }
    return CGFloat(shift(id)) * (width + 4)
  }

  func begin(_ id: String, order: [String]) {
    Regions.shared.savedMove?.end()
    positions = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
    guard positions[id] != nil else { return }
    Regions.shared.savedMove = self
    source = id
  }

  func hover(_ id: String, over: Bool) {
    guard source != nil else { return }
    if over { target = id }
    else if target == id { target = nil }
  }

  func end() {
    guard Regions.shared.savedMove === self else { return }
    Regions.shared.savedMove = nil
    source = nil
    target = nil
    positions.removeAll()
    Regions.shared.leave()
  }

  func shift(_ id: String) -> Int {
    guard let source, let target, let source = positions[source],
      let target = positions[target], let index = positions[id] else { return 0 }
    if source < index && index <= target { return -1 }
    if target <= index && index < source { return 1 }
    return 0
  }
}

// Only invalidate rows at release and completion, never for pointer updates.
@MainActor final class LandingVisibility: ObservableObject {
  static let shared = LandingVisibility()
  @Published var ids: Set<String> = []
  @Published var returning: Set<String> = []
  func clear() {
    if !ids.isEmpty { ids = [] }
    if !returning.isEmpty { returning = [] }
  }
}

struct SavedRow: ViewModifier {
  let id: String
  @ObservedObject private var landing = LandingVisibility.shared
  @ObservedObject var move: SavedMove
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  func body(content: Content) -> some View {
    content.opacity(move.source == id || landing.ids.contains(id) ? 0 : 1)
      .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { move.widths[id] = $0 }
      .offset(x: move.displacement(id))
      .animation(reduceMotion || move.source == nil ? nil : DragDropTuning.displacementSpring, value: move.target)
      .background { if move.target == id { CalendarSlot() } }
  }
}
#endif

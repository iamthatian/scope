import AppKit
import SwiftUI

enum SidebarPage: Int, CaseIterable {
  case properties, tasks, schedule
  var icon: String { ["info.circle", "checklist", "calendar"][rawValue] }
  var title: String { [String(localized: "Properties"), String(localized: "Tasks"), String(localized: "Schedule")][rawValue] }
}

@MainActor final class ContextualSidebarState: ObservableObject {
  @Published var project: String?
  private let store = ViewPreferencesStore(domain: "tasks.sidebar")
  @Published private var preferences = [String: Int]()
  private var inboxDefault: SidebarPage?
  private var sessions = [String: SidebarSession]()
  func session(in w: TaskList) -> SidebarSession {
    if let session = sessions[w.sidebarContext] { return session }
    let session = SidebarSession(w)
    sessions[w.sidebarContext] = session
    return session
  }
  func page(in w: TaskList) -> SidebarPage {
    if w.restrictedSidebar { return .properties }
    if let value = preferences[w.sidebarContext] ?? store.read(w.sidebarContext), let page = SidebarPage(rawValue: value) { return page }
    if w.graphFocus != nil { return .properties }
    if w.layout == .calendar || w.layout == .timeline { return .tasks }
    if w.layout == .list && [.today, .upcoming].contains(w.scope) { return .schedule }
    if w.layout == .list && w.scope == .inbox && w.group.isEmpty {
      if let inboxDefault { return inboxDefault }
      let initial: SidebarPage = w.contextualSelection == .none ? .tasks : .properties
      inboxDefault = initial
      return initial
    }
    return .properties
  }
  func select(_ page: SidebarPage, in w: TaskList) {
    guard !w.restrictedSidebar, !DragSessionCoordinator.shared.isDragging else { return }
    preferences[w.sidebarContext] = page.rawValue
    store.write(page.rawValue, to: w.sidebarContext, afterUpdate: true)
  }
}

@MainActor final class SidebarSession: ObservableObject {
  private struct Configuration: Codable {
    var source: String
    var criteria: SearchFilter
  }
  private let store = ViewPreferencesStore(domain: "tasks.sidebar.query")
  private let context: String
  private var configured = false
  private func save() {
    guard configured else { return }
    store.write(Configuration(source: source, criteria: criteria), to: context, afterUpdate: true)
  }
  let calendar = AppleCalendar()
  let propertiesPosition = TaskViewportPosition()
  private var schedulePositions = [Date: TaskViewportPosition]()
  func schedulePosition(on date: Date) -> TaskViewportPosition {
    let day = Calendar.current.startOfDay(for: date)
    if let position = schedulePositions[day] { return position }
    let position = TaskViewportPosition()
    let hour = Calendar.current.isDateInToday(day) ? Calendar.current.component(.hour, from: .now) : 8
    position.offset.y = CGFloat(min(22, max(8, hour - 1))) * CalendarPanel.hourHeight - 8
    schedulePositions[day] = position
    return position
  }
  @Published var source: String { didSet { save() } }
  @Published var criteria = SearchFilter() { didSet { save() } }
  func filterUnset(_ field: String) {
    criteria.rule = TaskRule(op: "all", children: [TaskRule(field: field, op: "empty")])
  }
  var unscheduled: Bool {
    guard let rule = criteria.rule, rule.op == "all", !rule.exclude,
      let children = rule.children, children.count == 1, let leaf = children.first else { return false }
    return leaf.field == "date" && leaf.op == "empty" && !leaf.exclude && leaf.children == nil
  }
  @Published var search = ""
  private var projection: TaskList?
  func query(for w: TaskList) -> TaskList {
    if let projection { return projection }
    let query = TaskList(projectionOf: w)
    projection = query
    return query
  }
  @Published var position = ScrollPosition(idType: UUID.self)
  var anchored = false
  init(_ w: TaskList) {
    context = w.sidebarContext
    defer { configured = true }
    if let saved: Configuration = store.read(context) {
      source = saved.source
      criteria = saved.criteria
      return
    }
    source = w.scope == .today ? "scope.Inbox" : "scope.All"
    if !w.group.isEmpty { source = "list." + w.group }
    switch w.layout {
    case .list:
      source = w.scope == .inbox && w.group.isEmpty ? "scope.Today" : "scope.Inbox"
      if w.scope == .upcoming { filterUnset("date") }
    case .matrix: filterUnset("priority")
    case .board, .timeline, .calendar:
      source = w.group.isEmpty ? "scope.All" : "list." + w.group
      if w.scope == .inbox { source = "scope.Inbox" }
      filterUnset("date")
    default:
      if w.scope == .upcoming { filterUnset("date") }
    }
  }
  func anchor(_ w: TaskList) {
    guard !anchored else { return }
    anchored = true
    if w.layout == .calendar { calendar.date = w.workspaceCalendar.date }
    else if let date = w.timelinePositions[w.viewPlaceKey]?.date { calendar.date = date }
    else if w.scope == .upcoming, let date = w.visible.first?.scheduledStart { calendar.date = date }
  }
}

struct TaskAccessorySidebar: View {
  @ObservedObject var w: TaskList
  private typealias Metrics = HaruMetrics.AccessorySidebar
  @ObservedObject var state: ContextualSidebarState
  @StateObject private var presentations = HaruPresentationCoordinator()
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.layoutDirection) private var direction
  @SwiftUI.State private var progress: CGFloat = 0

  var body: some View {
    let page = state.page(in: w)
    let session = state.session(in: w)
    let index = CGFloat(page.rawValue) + progress
    let sign: CGFloat = direction == .rightToLeft ? -1 : 1
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        ForEach(SidebarPage.allCases, id: \.self) { item in
          Button { settle(item) } label: {
            Image(systemName: item.icon).font(.system(size: 14, weight: .medium))
              .foregroundStyle(item == page ? Color.primary : Color.secondary)
              .frame(width: Metrics.segmentWidth, height: Metrics.segmentHeight).contentShape(Rectangle())
          }
          .buttonStyle(.plain).accessibilityLabel(item.title).haruTooltip(item.title)
          .accessibilityAddTraits(item == page ? .isSelected : [])
          .disabled(w.restrictedSidebar && item != .properties)
        }
      }
      .background {
        GeometryReader { area in
          let width = area.size.width / 3
          Capsule().fill(HaruColors.segmentSelection)
            .shadow(color: .black.opacity(0.12), radius: 1, y: 0.5)
            .frame(width: width).offset(x: sign * index * width)
        }
      }
      .padding(Metrics.switcherInset)
      .background(HaruColors.primaryTone(opacity: 0.075), in: Capsule())
      #if HARU_BENCH
      .sidebarFrame("switcher")
      #endif
      .accessibilityElement(children: .contain)
      .frame(height: WindowChrome.barHeight)
      GeometryReader { area in
        HStack(spacing: 0) {
          ForEach(SidebarPage.allCases, id: \.self) { item in
            Group {
              if item == page || (progress != 0 && abs(CGFloat(item.rawValue) - index) < 1) {
                content(item, session)
              } else { Color.clear }
            }
            .frame(width: area.size.width, height: area.size.height, alignment: .top)
            .allowsHitTesting(item == page && progress == 0)
            .accessibilityHidden(item != page)
          }
        }
        .offset(x: -sign * area.size.width * index)
      }.clipped()
    }
    .environment(\.haruPresentationCoordinator, presentations)
    .background(Paper(sidebar: true))
    .background(SidebarSwipe { offset, finished in
      guard !w.restrictedSidebar else { return }
      let value = min(2, max(0, CGFloat(page.rawValue) + sign * offset))
      if finished {
        let destination = SidebarPage(rawValue: Int(value.rounded())) ?? page
        if destination != page { settle(destination) }
        else { withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { progress = 0 } }
      }
      else if !reduceMotion { progress = value - CGFloat(page.rawValue) }
    })
    .onChange(of: page) { presentations.closeAll() }
    .onDisappear { presentations.closeAll() }
  }

  private func settle(_ page: SidebarPage) {
    presentations.closeAll()
    withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
      progress = 0
      state.select(page, in: w)
    }
  }

  @ViewBuilder private func content(_ page: SidebarPage, _ session: SidebarSession) -> some View {
    switch page {
    case .properties:
      VStack(spacing: Metrics.rowSpacing) {
        if let id = state.project, w.catalog.activeGroup(id) != nil, !w.restrictedSidebar {
          Button("Follow selection") { state.project = nil }.buttonStyle(.link).font(.callout)
            .padding(.top, Metrics.contentTopPadding)
          TaskDetailsSidebarContent(projectID: id, w: w)
        } else {
          TaskDetailsSidebarContent(w: w).disabled(w.restrictedSidebar)
        }
      }.environment(\.taskViewportPosition, session.propertiesPosition)
    case .tasks: TaskSidebarTasks(w: w, session: session)
    case .schedule:
      SidebarSchedule(w: w, session: session, calendar: session.calendar)
        .onAppear { session.anchor(w) }
    }
  }
}

private struct SidebarSchedule: View {
  @ObservedObject var w: TaskList
  let session: SidebarSession
  @ObservedObject var calendar: AppleCalendar

  var body: some View {
    CalendarPanel(w: w, calendar: calendar, embedded: true, accessory: true)
      .environment(\.taskViewportPosition, session.schedulePosition(on: calendar.date))
  }
}

// Only phased, horizontal trackpad events that began inside this host qualify.
// Leave pointer drags, unphased wheels and horizontal child scroll views alone.
private struct SidebarSwipe: NSViewRepresentable {
  let changed: (CGFloat, Bool) -> Void
  func makeNSView(context: Context) -> Tracker { Tracker() }
  func updateNSView(_ view: Tracker, context: Context) { view.changed = changed }

  final class Tracker: NSView {
    var changed: ((CGFloat, Bool) -> Void)?
    private var monitor: Any?
    private var horizontal: Bool? = false
    private var delta = CGPoint.zero
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
      if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
      guard window != nil else { return }
      monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
        MainActor.assumeIsolated { self?.consume(event) == true } ? nil : event
      }
    }
    private func consume(_ event: NSEvent) -> Bool {
      guard event.window === window, event.hasPreciseScrollingDeltas else { return false }
      if !event.momentumPhase.isEmpty { return horizontal == true }
      guard !event.phase.isEmpty else { return false }
      if event.phase.contains(.began) {
        horizontal = false
        guard !isHiddenOrHasHiddenAncestor, bounds.contains(convert(event.locationInWindow, from: nil)),
          !DragSessionCoordinator.shared.isDragging, NSEvent.pressedMouseButtons == 0 else { return false }
        var child = window?.contentView?.hitTest(event.locationInWindow)
        while let view = child {
          if let scroll = view as? NSScrollView, scroll.hasHorizontalScroller,
             (scroll.documentView?.frame.width ?? 0) > scroll.contentSize.width + 1 { return false }
          child = view.superview
        }
        horizontal = nil
        delta = .zero
      }
      guard horizontal != false else { return false }
      delta.x -= event.scrollingDeltaX
      delta.y += event.scrollingDeltaY
      if horizontal == nil, max(abs(delta.x), abs(delta.y)) >= 3 {
        horizontal = abs(delta.x) > abs(delta.y)
      }
      guard horizontal == true else { return false }
      let finished = !event.phase.intersection([.ended, .cancelled]).isEmpty
      let fraction = min(1, max(-1, delta.x / max(1, bounds.width * 0.7)))
      changed?(event.phase.contains(.cancelled) ? 0 : fraction, finished)
      return true
    }
  }
}

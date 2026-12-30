#if TASKS
  import SwiftUI


  // Only the document reserves this space. The scroll viewport and controls span the pane.
  extension EnvironmentValues {
    @Entry var taskInspectorInset: CGFloat = 0
  }

  struct TaskControlsBottom: PreferenceKey {
    static var defaultValue: Anchor<CGPoint>? { nil }
    static func reduce(value: inout Anchor<CGPoint>?, nextValue: () -> Anchor<CGPoint>?) {
      value = nextValue() ?? value
    }
  }

  enum TaskLayout: String, CaseIterable {
    case list = "List"
    case calendar = "Calendar"
    case board = "Board"
    case timeline = "Timeline"
    case matrix = "Matrix"
    case graph = "Graph"
    case projects = "Projects"
    case overview = "Overview"

    var icon: String {
      switch self {
      case .calendar: "calendar"
      case .list: "list.bullet"
      case .board: "rectangle.split.3x1"
      case .timeline: "calendar.day.timeline.left"
      case .matrix: "square.grid.2x2"
      case .graph: "arrow.triangle.branch"
      case .projects: "square.stack.3d.up"
      case .overview: "doc.text"
      }
    }

    var reviewMode: ReviewView? {
      switch self {
      case .board: .board
      case .timeline: .timeline
      case .matrix: .matrix
      case .graph: .dependencies
      case .list, .calendar, .overview, .projects: nil
      }
    }
  }

  #if os(iOS)
    struct TaskOrderMenu: View {
      @ObservedObject var w: TaskList
      @SwiftUI.State private var presented = false

      var body: some View {
        Button { presented.toggle() } label: {
          Label("Display options", systemImage: "slider.horizontal.3").labelStyle(.iconOnly)
        }
        .buttonStyle(.plain)
        .haruTooltip("Display options")
        .haruAnchoredPopover(id: "tasks-list-display", isPresented: $presented) {
          ScrollView { TaskListDisplay(w: w) }
            .presentationDetents([.large])
        }
      }
    }
  #endif

  #if os(macOS)
  // NSPopover starts an ~88 MiB graphics pool even with a plain, empty
  // AppKit content view. Keep this frequently used picker in a child panel.
  private struct LayoutPanel<Contents: View>: NSViewRepresentable {
    @Binding var presented: Bool
    let contents: Contents

    final class Panel: NSPanel {
      override var canBecomeKey: Bool { true }
      var cancel: (() -> Void)?
      override func cancelOperation(_ sender: Any?) { cancel?() }
    }

    final class Anchor: NSView, NSWindowDelegate {
      private var panel: Panel?
      private var clickMonitor: Any?
      var dismiss: (() -> Void)?
      var root: AnyView?

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { close(); return }
        DispatchQueue.main.async { [weak self] in self?.show() }
      }

      private func show() {
        guard let parent = window, let root, panel == nil else { return }
        let host = NSHostingView(rootView: root)
        let size = host.fittingSize
        let anchor = parent.convertToScreen(convert(bounds, to: nil))
        var frame = NSRect(x: anchor.midX - size.width / 2, y: anchor.minY - size.height - 5,
          width: size.width, height: size.height)
        if let screen = parent.screen?.visibleFrame {
          frame.origin.x = max(screen.minX, min(frame.minX, screen.maxX - size.width))
          frame.origin.y = max(screen.minY, min(frame.minY, screen.maxY - size.height))
        }
        let popup = Panel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
          backing: .buffered, defer: false)
        panel = popup
        popup.isOpaque = false
        popup.backgroundColor = .clear
        popup.hasShadow = true
        popup.isReleasedWhenClosed = false
        popup.title = String(localized: "Display options")
        popup.animationBehavior = .none
        popup.contentView = host
        popup.cancel = { [weak self] in self?.endPresentation() }
        popup.delegate = self
        parent.addChildWindow(popup, ordered: .above)
        // A click delivered to an inactive window must not steal focus
        // from another application and immediately lose it again.
        if NSApp.isActive && parent.isKeyWindow {
          popup.makeKeyAndOrderFront(nil)
        } else {
          popup.orderFront(nil)
        }
        clickMonitor = NSEvent.addLocalMonitorForEvents(
          matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
          guard let self, let panel = self.panel, event.window !== panel else { return event }
          let trigger = event.window === self.window && self.bounds.contains(
            self.convert(event.locationInWindow, from: nil))
          self.endPresentation()
          // The trigger click already closed the picker.
          return trigger && event.type == .leftMouseDown ? nil : event
        }
        NotificationCenter.default.addObserver(self, selector: #selector(endPresentation),
          name: NSWindow.willStartLiveResizeNotification, object: parent)
        NotificationCenter.default.addObserver(self, selector: #selector(endPresentation),
          name: NSApplication.didResignActiveNotification, object: nil)
      }

      @objc private func endPresentation() { dismiss?() }
      func windowDidResignKey(_ notification: Notification) { endPresentation() }

      func close() {
        NotificationCenter.default.removeObserver(self)
        if let clickMonitor {
          NSEvent.removeMonitor(clickMonitor)
          self.clickMonitor = nil
        }
        guard let panel else { return }
        panel.delegate = nil
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        panel.contentView = nil
        self.panel = nil
      }

      func refresh(_ view: AnyView) {
        root = view
        (panel?.contentView as? NSHostingView<AnyView>)?.rootView = view
      }
    }

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ anchor: Anchor, context: Context) {
      anchor.dismiss = { presented = false }
      anchor.refresh(AnyView(contents.padding(13)
        .background(HaruColors.surfacePopover, in: .rect(cornerRadius: 13))
        .tint(Kind.tasks.tint).haruTooltipHost()
        .environment(\.colorScheme, context.environment.colorScheme)))
    }
    static func dismantleNSView(_ anchor: Anchor, coordinator: ()) {
      anchor.close()
      anchor.root = nil
      anchor.dismiss = nil
    }
  }
  #endif

  struct TaskLayoutPicker: View {
    @ObservedObject var w: TaskList
    var compact = false
    @SwiftUI.State private var isPresented = false

    @Environment(\.haruPresentationCoordinator) private var coordinator
    @Environment(\.haruTooltipCoordinator) private var tooltip
    private let peer = "task-layout-picker"

    private var layoutOptions: [HaruSelectionOption<TaskLayout>] {
      var layouts: [TaskLayout] = [.list, .board, .timeline, .matrix, .graph]
      #if os(macOS)
        layouts.insert(.calendar, at: 2)
      #endif
      if !w.supportsTimeline { layouts.removeAll { $0 == .timeline } }
      if w.currentProject != nil {
        layouts.append(.overview)
      }
      return layouts.map { layout in
        HaruSelectionOption(
          id: layout,
          title: layout.rawValue,
          systemImage: layout.icon
        )
      }
    }

    var body: some View {
      Button {
        isPresented.toggle()
      } label: {
        HStack(spacing: 5) {
          Image(systemName: w.layout.icon)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.secondary)
          if !compact { Text(w.layout.rawValue)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(HaruColors.primaryTone(opacity: 0.85)) }
          Image(systemName: "chevron.down")
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(.tertiary)
        }
        .haruToolPill(active: isPresented, tint: Kind.tasks.tint)
      }
      .buttonStyle(.plain)
      .haruTooltip(String(localized: "Display options"))
      .fixedSize()
      .accessibilityLabel("Layout: \(w.layout.rawValue)")
      #if os(macOS)
      .background {
        if isPresented {
          LayoutPanel(presented: $isPresented, contents: menu)
            .onAppear {
              tooltip?.dismiss(reason: .competingPresentation)
              coordinator?.open(peerID: peer)
            }
            .onDisappear { coordinator?.close(peerID: peer) }
        }
      }
      .onChange(of: coordinator?.activePeerID) { _, active in
        if let active, active != peer { isPresented = false }
      }
      .onDisappear { isPresented = false }
      #else
      .haruAnchoredPopover(id: peer, isPresented: $isPresented) { menu }
      #endif
    }

    private var menu: some View {
      VStack(alignment: .leading, spacing: 4) {
        HaruSelectionList(
          options: layoutOptions,
          selectedIDs: [w.layout],
          onSelect: { layout in
            w.layout = layout
            isPresented = false
          },
          onDismiss: { isPresented = false }
        )
        Divider()
        if w.group.isEmpty {
          HaruButton("Use as Default for Task Views") {
            w.useViewAsDefault()
            isPresented = false
          }
        } else {
          HaruButton("Use as Default for Projects") {
            w.useViewAsDefault()
            isPresented = false
          }
        }
        HaruButton("Reset View to Default") {
          w.resetView()
          isPresented = false
        }
      }
      .buttonStyle(.haru(.ghost, expand: true))
      .padding(6)
      .frame(width: 244)
    }
  }

  enum ReviewView: String, CaseIterable, Identifiable {
    case matrix = "Eisenhower matrix"
    case focus = "Focus"
    case migrate = "Import TickTick"
    case timeline = "Timeline"
    case board = "Board"
    case review = "Weekly review"
    case dependencies = "Dependencies"
    var id: String { rawValue }
  }
  private final class ReviewState: ObservableObject {
    @Published var date = Date()
    @Published var result = TaskReport()
  }
  #if os(iOS)
  struct TaskLayouts<ListContent: View>: View {
    let w: TaskList
    let layout: TaskLayout
    @State private var visited = Set<TaskLayout>()
    @ViewBuilder let list: () -> ListContent
    let navigate: (Todo) -> Void
    @ViewBuilder private func surface<Content: View>(
      _ mode: TaskLayout, @ViewBuilder content: () -> Content
    ) -> some View {
      if layout == mode || visited.contains(mode) {
        content()
          .opacity(layout == mode ? 1 : 0)
          .allowsHitTesting(layout == mode)
          .accessibilityHidden(layout != mode)
          .animation(nil, value: layout)
      }
    }
    @ViewBuilder private var contents: some View {
        ZStack(alignment: .topLeading) {
          surface(.list) { list() }
          surface(.board) {
            VStack(alignment: .leading, spacing: 12) {
              TaskLayoutPicker(w: w)
              TaskBoard(w: w, open: navigate, embedded: true)
            }.padding(.horizontal)
          }
          surface(.matrix) {
            VStack(alignment: .leading, spacing: 12) {
              TaskLayoutPicker(w: w)
              PriorityMatrix(w: w, open: navigate)
            }.padding(.horizontal)
          }
        }
    }

    var body: some View {
      contents
      .task(id: w.rowsRevision) {
        do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
        await w.prepareBoard()
      }
      .onChange(of: layout, initial: true) {
        if !visited.contains(layout) { visited.insert(layout) }
      }
      .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
        visited = [layout]
        w.releaseLayoutCaches()
      }
    }
  }
  #endif

  struct TaskReview: View {
    @ObservedObject var w: TaskList
    let mode: ReviewView
    var matrixMargin: CGFloat = 0
    var embeddedOpen: ((Todo) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @StateObject private var state = ReviewState()
    var body: some View {
      if embeddedOpen != nil {
        content
      } else {
        NavigationStack {
          content.padding().navigationTitle(mode.rawValue)
            .toolbar { HaruButton("Done") { dismiss() } }
        }
        #if os(macOS)
          .frame(
            minWidth: 640, idealWidth: mode == .dependencies ? 940 : 760, minHeight: 440,
            idealHeight: 610)
        #endif
      }
    }
    private var content: some View {
      Group {
        switch mode {
        #if os(iOS)
        case .matrix: PriorityMatrix(w: w, open: open, margin: matrixMargin)
        #else
        case .matrix: EmptyView().onAppear { dismiss(); w.layout = .matrix }
        #endif
        case .focus: FocusSessions(w: w)
        case .migrate: TickTickImport(w: w)
        case .review:
          week.onAppear { load() }
            .onChange(of: state.date) { load() }
            .onChange(of: w.rowsRevision) { load() }
            .onChange(of: w.visible.map(\.id)) { load() }
        case .timeline:
          TaskSchedule(w: w, open: open)
        #if os(iOS)
        case .board: TaskBoard(w: w, open: open)
        #else
        case .board: EmptyView().onAppear { dismiss(); w.layout = .board }
        #endif
        case .dependencies:
          HaruGraphView(w: w, projection: w.graphFocus == nil ? .dependencies : .all,
                        focus: w.graphFocus, embeddedOpen: embeddedOpen)
            .id(w.graphFocus)
        }
      }
    }
    func load() {
      guard mode == .review else { return }
      do {
        state.result = try TaskAccess.report(day: state.date, visible: w.visible.map(\.id))
      } catch { w.error = error.localizedDescription }
    }
    func open(_ task: Todo) {
      if let embeddedOpen {
        embeddedOpen(task)
        return
      }
      dismiss()
      w.jump(task)
    }
    @ViewBuilder func row(_ id: UUID) -> some View {
      if let task = w.item(id) {
        RecordAction(title: task.name) { open(task) }
      }
    }
    var week: some View {
      List {
        HaruPropertyRow(label: "Week containing", labelWidth: 120) {
          HaruDatePicker(
            label: "Week containing",
            date: state.date,
            variant: .subtle,
            scale: .compact,
            popoverID: "review-week-date"
          ) { state.date = $0 }
        }
        Text(
          "\(state.result.count) completions · "
            + Duration.seconds(state.result.focus).formatted(.time(pattern: .hourMinuteSecond))
            + " focused")
        LabeledContent("Estimated work", value: formatTaskDuration(state.result.estimates ?? 0))
        LabeledContent("Time reserved", value: formatTaskDuration(Int((state.result.reserved ?? 0) / 60)))
        if let ongoing = state.result.ongoing, ongoing > 0 {
          LabeledContent("Ongoing estimates", value: formatTaskDuration(ongoing))
        }
        LabeledContent("Focus sessions", value: String(state.result.sessionCount))
        LabeledContent(
          "Longest focus interval",
          value: Duration.seconds(state.result.longest).formatted(.time(pattern: .hourMinuteSecond))
        )
        LabeledContent("Skipped occurrences", value: String(state.result.skips))
        if let info = state.result.insights?[""] { TaskInsights(info: info) }
        Section("Completed") { ForEach(state.result.done, id: \.self) { row($0) } }
        Section("Scheduled tasks") { ForEach(state.result.planned, id: \.self) { row($0) } }
      }
    }
  }

  struct SessionHistory: View {
    @ObservedObject var w: TaskList

    private struct Entry: Identifiable {
      let id: String
      let taskID: UUID?
      let title: String
      let listName: String?
      let start: Date
      let end: Date
    }

    private struct DayGroup: Identifiable {
      let day: Date
      let label: String
      let entries: [Entry]
      var id: Date { day }
      var totalMinutes: Int {
        entries.reduce(0) { $0 + max(1, Int($1.end.timeIntervalSince($1.start) / 60)) }
      }
    }

    private var groupedSessions: [DayGroup] {
      let taskEntries: [Entry] = w.items
        .filter { !$0.trashed }
        .flatMap { task in
          let listName = task.collectionID.map { w.catalog.label($0) }
          return (task.sessions ?? []).enumerated().map { index, session in
            Entry(
              id: "task-\(task.id.uuidString)-\(index)-\(session.end.timeIntervalSinceReferenceDate)",
              taskID: task.id,
              title: task.name,
              listName: listName,
              start: session.start,
              end: session.end
            )
          }
        }
      let standaloneEntries: [Entry] = w.standaloneFocusHistory.map { record in
        Entry(
          id: "standalone-\(record.id.uuidString)",
          taskID: nil,
          title: String(localized: "Independent session"),
          listName: nil,
          start: record.start,
          end: record.end
        )
      }
      let all = (taskEntries + standaloneEntries).sorted { $0.end > $1.end }
      let cal = Calendar.current
      let byDay = Dictionary(grouping: all) { cal.startOfDay(for: $0.end) }
      return byDay.keys.sorted(by: >).map { day in
        let title: String
        if cal.isDateInToday(day) {
          title = String(localized: "Today")
        } else if cal.isDateInYesterday(day) {
          title = String(localized: "Yesterday")
        } else if cal.isDate(day, equalTo: Date(), toGranularity: .year) {
          title = day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
        } else {
          title = day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day().year())
        }
        return DayGroup(day: day, label: title, entries: byDay[day] ?? [])
      }
    }

    private func formatMinutes(_ minutes: Int) -> String {
      if minutes >= 60 {
        let h = minutes / 60
        let m = minutes % 60
        return m > 0 ? "\(h)h \(m)m" : "\(h)h"
      }
      return "\(minutes)m"
    }

    var body: some View {
      let groups = groupedSessions
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 16) {
          if groups.isEmpty {
            Text("No recorded focus sessions")
              .foregroundStyle(.secondary)
              .frame(maxWidth: .infinity, alignment: .center)
              .padding(.top, 40)
          }
          ForEach(groups) { group in
            VStack(alignment: .leading, spacing: 6) {
              HStack {
                Text(group.label)
                  .font(.system(size: 13, weight: .semibold))
                  .foregroundStyle(.primary.opacity(0.86))
                Spacer()
                Text(formatMinutes(group.totalMinutes))
                  .font(.system(size: 12, weight: .medium).monospacedDigit())
                  .foregroundStyle(.secondary)
              }
              .padding(.horizontal, 8)
              ForEach(group.entries) { entry in
                let mins = max(1, Int(entry.end.timeIntervalSince(entry.start) / 60))
                Button {
                  if let taskID = entry.taskID { w.selected = taskID }
                } label: {
                  HStack(spacing: 10) {
                    Image(systemName: "timer")
                      .font(.system(size: 12))
                      .foregroundStyle(Kind.tasks.tint)
                    VStack(alignment: .leading, spacing: 2) {
                      Text(entry.title)
                        .font(.system(size: 13.5))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                      if let listName = entry.listName, !listName.isEmpty {
                        Text(listName)
                          .font(.caption)
                          .foregroundStyle(.secondary)
                          .lineLimit(1)
                      }
                    }
                    Spacer()
                    Text("\(entry.start.formatted(date: .omitted, time: .shortened)) – \(entry.end.formatted(date: .omitted, time: .shortened))")
                      .font(.caption.monospacedDigit())
                      .foregroundStyle(.tertiary)
                    Text(formatMinutes(mins))
                      .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                      .foregroundStyle(.secondary)
                      .frame(minWidth: 36, alignment: .trailing)
                  }
                  .padding(.horizontal, 10)
                  .padding(.vertical, 7)
                  .background(HaruColors.primaryTone(opacity: 0.035), in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .disabled(entry.taskID == nil)
              }
            }
          }
        }
        .padding(20)
      }
    }
  }
#endif

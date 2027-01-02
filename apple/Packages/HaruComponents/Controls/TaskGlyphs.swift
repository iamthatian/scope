  #if os(macOS)
    import AppKit
  #else
    import UIKit
  #endif

  /// Shared geometric priority representation. Storage stays the existing
  /// numeric priority; presentation always uses the same four optical shapes.
  enum TaskPriorityGlyph: Int, CaseIterable, Hashable, Sendable {
    case none = 0
    case low = 1
    case medium = 2
    case high = 3

    init(priority: Int?) {
      self = Self(rawValue: priority ?? 0) ?? .none
    }

    var title: String {
      switch self {
      case .none: String(localized: "None")
      case .low: String(localized: "Low")
      case .medium: String(localized: "Medium")
      case .high: String(localized: "High")
      }
    }

    var color: HaruColors.Native {
      switch self {
      case .high: HaruColors.priorityHigh
      case .medium: HaruColors.priorityMedium
      case .low: HaruColors.priorityLow
      case .none: HaruColors.statusNeutral
      }
    }

    #if os(iOS)
      func image(size: CGFloat = 14) -> UIImage {
        let format = UIGraphicsImageRendererFormat.default()
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: CGSize(width: size, height: size), format: format).image { context in
          context.cgContext.setFillColor(UIColor.label.cgColor)
          context.cgContext.addPath(path(in: CGRect(origin: .zero, size: CGSize(width: size, height: size))))
          context.cgContext.fillPath()
        }
        return image.withRenderingMode(.alwaysTemplate)
      }
    #endif

    #if os(macOS)
      var nsColor: NSColor {
        switch self {
        case .high: HaruColors.priorityHigh
        case .medium: HaruColors.priorityMedium
        case .low: HaruColors.priorityLow
        case .none: NSColor.secondaryLabelColor.withAlphaComponent(0.55)
        }
      }
    #endif

    /// Return the stroke outline so all native fill-based renderers
    /// share the same 12 pt artwork, even inside a larger menu icon column.
    func path(in rect: CGRect) -> CGPath {
      let scale = min(1, min(rect.width, rect.height) / 12)
      guard scale > 0 else { return CGMutablePath() }
      func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: rect.midX + x * scale, y: rect.midY + y * scale)
      }
      let path = CGMutablePath()
      func chevron(tip: CGFloat, ends: CGFloat) {
        path.move(to: point(-4, ends))
        path.addLine(to: point(0, tip))
        path.addLine(to: point(4, ends))
      }
      switch self {
      case .high:
        chevron(tip: -4, ends: -0.5)
        chevron(tip: 0.5, ends: 4)
      case .medium:
        chevron(tip: -2, ends: 2)
      case .low:
        chevron(tip: 2, ends: -2)
      case .none:
        path.move(to: point(-3.75, 0))
        path.addLine(to: point(-1.5, 0))
        path.move(to: point(1.5, 0))
        path.addLine(to: point(3.75, 0))
      }
      return path.copy(strokingWithWidth: 1.5 * scale, lineCap: .round, lineJoin: .round, miterLimit: 10)
    }
  }

  #if TASKS
  /// Lifecycle presentation for the leading completion control. Ordinary
  /// workflow defaults retain the neutral checkbox; terminal states and
  /// meaningful workflow stages use their expressive geometry.
  enum TaskLifecycleGlyph: Equatable {
    case checkbox
    case completed
    case canceled
    case workflow(Stage)

    static func resolve(completed: Bool, canceled: Bool, stage: Stage, defaultActiveStage: Stage) -> Self {
      if completed { return .completed }
      if canceled { return .canceled }
      return stage.id == defaultActiveStage.id ? .checkbox : .workflow(stage)
    }

    var symbol: String {
      switch self {
      case .checkbox: "circle"
      case .completed: "checkmark.circle.fill"
      case .canceled: "xmark.circle"
      case .workflow(let stage): stage.symbol
      }
    }

    var isWorkflow: Bool {
      if case .workflow = self { return true }
      return false
    }
  }

  /// Centralized interaction mode for the circular task state control.
  /// Regular tasks toggle completion on click; workflow tasks ALWAYS open the
  /// status picker and never complete merely because their circle was clicked.
  enum TaskStateInteraction: Equatable, Sendable {
    case toggleCompletion
    case selectWorkflowStatus
  }

  /// Canonical presentation model for a task's circular state control.
  /// Every surface (list, board, matrix, calendar, timeline, inspector, detail,
  /// subtasks, search) consumes this single source of truth.
  struct TaskStatePresentation: Equatable {
    let glyph: TaskLifecycleGlyph
    let stage: Stage?
    let isWorkflow: Bool
    let isCompleted: Bool
    let isCanceled: Bool
    let interaction: TaskStateInteraction
    let symbol: String
    let tint: HaruColors.Native
    let accessibilityLabel: String
    let accessibilityHint: String
    let tooltip: String

    #if os(iOS)
    var nativeTint: UIColor {
      if isCompleted { return HaruColors.nativeDone }
      guard !isCanceled, let stage, glyph.isWorkflow || stage.category != "ready" else { return .secondaryLabel }
      return HaruPaletteColor(rawValue: stage.color.lowercased())?.nativeColor ?? HaruColors.nativeAccent
    }
    #endif

    /// Completion controls use subtle accent ring/fill hover styling rather than
    /// previewing a completed checkmark before the user acts.
    var showsCompletionPreviewOnHover: Bool {
      false
    }

    static func resolve(
      taskName: String,
      completed: Bool,
      canceled: Bool,
      workflowStages: [Stage]?,
      resolvedStage: Stage?
    ) -> TaskStatePresentation {
      if let workflowStages, !workflowStages.isEmpty, let stage = resolvedStage {
        let defaultOpen = workflowStages.first { $0.category == "ready" }
          ?? workflowStages.first { $0.category != "done" && $0.category != "canceled" }
          ?? workflowStages.first
        let glyph = TaskLifecycleGlyph.resolve(
          completed: completed,
          canceled: canceled,
          stage: stage,
          defaultActiveStage: defaultOpen ?? stage
        )
        let tint: HaruColors.Native
        if completed {
          tint = HaruColors.statusDone
        } else if canceled {
          tint = HaruColors.statusNeutral
        } else if stage.id == defaultOpen?.id && stage.category == "ready" {
          tint = HaruColors.statusNeutral
        } else {
          tint = stage.tint
        }
        let symbol = completed ? "checkmark.circle.fill" : (canceled ? "xmark.circle" : stage.symbol)
        let statusName = stage.name
        return TaskStatePresentation(
          glyph: glyph,
          stage: stage,
          isWorkflow: true,
          isCompleted: completed,
          isCanceled: canceled,
          interaction: .selectWorkflowStatus,
          symbol: symbol,
          tint: tint,
          accessibilityLabel: String(localized: "\(taskName), status \(statusName)"),
          accessibilityHint: String(localized: "Change status"),
          tooltip: String(localized: "Change status: \(statusName)")
        )
      }

      let glyph: TaskLifecycleGlyph = completed ? .completed : (canceled ? .canceled : .checkbox)
      let tint: HaruColors.Native = completed
        ? HaruColors.statusDone
        : (canceled ? HaruColors.statusNeutral : HaruColors.statusNeutral)
      let actionLabel = completed || canceled
        ? String(localized: "Reopen task")
        : String(localized: "Complete task")
      let a11yLabel = completed || canceled
        ? String(localized: "Reopen \(taskName)")
        : String(localized: "Complete \(taskName)")
      return TaskStatePresentation(
        glyph: glyph,
        stage: nil,
        isWorkflow: false,
        isCompleted: completed,
        isCanceled: canceled,
        interaction: .toggleCompletion,
        symbol: glyph.symbol,
        tint: tint,
        accessibilityLabel: a11yLabel,
        accessibilityHint: actionLabel,
        tooltip: actionLabel
      )
    }
  }

  enum TaskDisclosureMetrics {
    static func width(for count: String, fontSize: CGFloat = 10.5) -> CGFloat {
      #if os(macOS)
        let font = NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .regular)
        let measured = (count as NSString).size(withAttributes: [.font: font]).width
      #else
        let font = UIFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .regular)
        let measured = (count as NSString).size(withAttributes: [.font: font]).width
      #endif
      return max(28, ceil(measured) + 8)
    }
  }

  #endif

  /// Shared road-barrier glyph representing a blocked task dependency
  /// (distinct from security/permission lock icons).
  enum TaskBlockedGlyph {
    static func draw(in rect: CGRect, context: CGContext, color: CGColor) {
      let box: CGFloat = 14
      let scale = min(rect.width, rect.height) / box
      let dx = rect.minX + (rect.width - box * scale) / 2
      let dy = rect.minY + (rect.height - box * scale) / 2
      func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
        CGRect(x: dx + x * scale, y: dy + y * scale, width: w * scale, height: h * scale)
      }
      context.saveGState()
      context.setStrokeColor(color)
      context.setFillColor(color)
      context.setLineWidth(max(1, 1.3 * scale))
      context.setLineCap(.round)
      context.setLineJoin(.round)

      // Horizontal barrier rail (outlined rounded rectangle)
      let rail = CGPath(roundedRect: r(1.4, 3.0, 11.2, 4.4),
        cornerWidth: 1.1 * scale, cornerHeight: 1.1 * scale, transform: nil)
      context.addPath(rail)
      context.strokePath()

      // Diagonal hazard stripes inside the rail
      context.saveGState()
      context.addPath(rail)
      context.clip()
      context.setLineWidth(max(1, 1.45 * scale))
      for offset: CGFloat in [3.2, 6.8, 10.4] {
        context.move(to: CGPoint(x: dx + (offset - 1.2) * scale, y: dy + 7.6 * scale))
        context.addLine(to: CGPoint(x: dx + (offset + 1.4) * scale, y: dy + 2.8 * scale))
      }
      context.strokePath()
      context.restoreGState()

      // Left and right support legs
      context.setLineWidth(max(1, 1.35 * scale))
      context.move(to: CGPoint(x: dx + 3.6 * scale, y: dy + 7.5 * scale))
      context.addLine(to: CGPoint(x: dx + 3.6 * scale, y: dy + 11.6 * scale))
      context.move(to: CGPoint(x: dx + 10.4 * scale, y: dy + 7.5 * scale))
      context.addLine(to: CGPoint(x: dx + 10.4 * scale, y: dy + 11.6 * scale))
      context.strokePath()

      context.restoreGState()
    }

    #if os(iOS)
      static func uiImage(size: CGFloat = 12, color: UIColor = HaruColors.statusBlocked) -> UIImage {
        let format = UIGraphicsImageRendererFormat.default()
        format.opaque = false
        return UIGraphicsImageRenderer(size: CGSize(width: size, height: size), format: format).image { ctx in
          draw(in: CGRect(origin: .zero, size: CGSize(width: size, height: size)),
               context: ctx.cgContext, color: color.cgColor)
        }.withRenderingMode(.alwaysOriginal)
      }
    #endif
  }

  /// Human-readable compact duration formatter (e.g. 2880 -> "2d", 90 -> "1h 30m", 120 -> "2h", 30 -> "30m").
  func formatTaskDuration(_ minutes: Int) -> String {
    guard minutes > 0 else { return "0m" }
    if minutes >= 1440 && minutes % 1440 == 0 {
      return "\(minutes / 1440)d"
    }
    if minutes >= 60 {
      let hours = minutes / 60
      let remainder = minutes % 60
      return remainder == 0 ? "\(hours)h" : "\(hours)h \(remainder)m"
    }
    return "\(minutes)m"
  }

  /// Human-readable compact task date formatter ("Today", "Tomorrow", "Yesterday", or "Jan 8").
  func formatTaskShortDate(_ date: Date, calendar: Calendar = .current) -> String {
    if calendar.isDateInToday(date) { return String(localized: "Today") }
    if calendar.isDateInTomorrow(date) { return String(localized: "Tomorrow") }
    if calendar.isDateInYesterday(date) { return String(localized: "Yesterday") }
    return date.formatted(.dateTime.month().day())
  }

  #if TASKS
  enum TaskAvailability {
    case blocked, waiting, deferred, someday

    var title: String {
      switch self {
      case .blocked: String(localized: "Blocked")
      case .waiting: String(localized: "Waiting")
      case .deferred: String(localized: "Deferred")
      case .someday: String(localized: "Someday")
      }
    }

    var symbol: String {
      switch self {
      case .blocked: "hand.raised"
      case .waiting: "hourglass"
      case .deferred: "arrow.turn.down.right"
      case .someday: "circle.dashed"
      }
    }
  }

  extension TaskList {
    func availability(for row: Todo) -> TaskAvailability? {
      guard !row.trashed, row.completed == nil, row.canceled == nil else { return nil }
      let reason = plan.availabilityReasons?[row.id.uuidString]
      if reason?.blockers.isEmpty == false { return .blocked }
      if reason?.manual ?? (row.waiting == true) { return .waiting }
      if reason?.predecessor != nil { return .deferred }
      return row.someday == true ? .someday : nil
    }

    func blockingTaskNames(for row: Todo) -> [String] {
      plan.availabilityReasons?[row.id.uuidString]?.blockers.map {
        item(UUID(uuidString: $0))?.name ?? String(localized: "Unavailable task")
      } ?? []
    }

    func blockedTooltipDetail(for row: Todo) -> String? {
      guard availability(for: row) != nil else { return nil }
      var details = [String]()
      let names = blockingTaskNames(for: row)
      if !names.isEmpty {
        let head = names.prefix(3).joined(separator: ", ")
        details.append(String(localized: "Blocked by \(head)") + (names.count > 3 ? " +\(names.count - 3)" : ""))
      }
      if row.waiting == true { details.append(TaskAvailability.waiting.title) }
      if let id = plan.availabilityReasons?[row.id.uuidString]?.predecessor,
        let task = item(UUID(uuidString: id)) {
        details.append(String(localized: "Deferred until \(task.name) is complete"))
      }
      if row.someday == true { details.append(TaskAvailability.someday.title) }
      return details.joined(separator: "\n")
    }
  }
  #endif

  #if os(macOS)
    enum TaskGlyphImages {
      private static var cache = [String: NSImage]()

      static func priority(_ glyph: TaskPriorityGlyph, size: CGFloat = 14, scale: CGFloat = 2) -> NSImage {
        let key = "priority-\(glyph.rawValue)-\(Int(size * 10))-\(Int(scale * 10))"
        if let cached = cache[key] { return cached }
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
          guard let context = NSGraphicsContext.current?.cgContext else { return false }
          context.setFillColor(glyph.nsColor.cgColor)
          context.addPath(glyph.path(in: rect))
          context.fillPath()
          return true
        }
        if cache.count >= 64 { cache.removeAll(keepingCapacity: true) }
        cache[key] = image
        return image
      }

      static func blocked(size: CGFloat = 12, tint: NSColor = HaruColors.statusBlocked, dark: Bool = false) -> NSImage {
        let key = "blocked-\(Int(size * 10))-\(dark ? 1 : 0)-\(tint.hash)"
        if let cached = cache[key] { return cached }
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
          guard let context = NSGraphicsContext.current?.cgContext else { return false }
          TaskBlockedGlyph.draw(in: rect, context: context, color: tint.cgColor)
          return true
        }
        if cache.count >= 64 { cache.removeAll(keepingCapacity: true) }
        cache[key] = image
        return image
      }
    }
  #endif

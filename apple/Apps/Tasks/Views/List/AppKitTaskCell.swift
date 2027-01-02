import AppKit
import Combine


enum TaskRowMode: Equatable, Sendable {
  case active
  case completed
  case canceled
  case trashed
}

struct TaskRowLayoutPart: Equatable {
  let kind: String
  let frame: CGRect
  let enabled: Bool
  let text: String?
  let editable: Bool
}

struct TaskRowLayoutSnapshot: Equatable {
  let mode: TaskRowMode
  let isHistory: Bool
  let width: CGFloat
  let titleFrame: CGRect?
  let trailingMinX: CGFloat
  let parts: [TaskRowLayoutPart]
  let overflowPropertyIDs: [TaskLinePriority]
  let titleHasStrikethrough: Bool
}

@MainActor struct SubtreeDragBundle {
  let preview: NSImage
  let contentRect: CGRect
  let carriedDescendantIDs: Set<UUID>
  let maxRelativeDepth: Int
}

// The cell never swaps its view hierarchy on pointer entry. Each part has
// one frame shared by drawing, mouse tracking, keyboard navigation and AX.
@MainActor final class AppKitTaskCell: NSTableCellView, TaskFocusAnchor, NSTextFieldDelegate, NSPopoverDelegate {
  override var isFlipped: Bool { true }
  var renameStarted: ((UUID) -> Void)?
  // Sidebar rows select in a projection, but open and edit in its live pane.
  weak var sidebarOwner: TaskList?
  var subtreeDragProvider: ((_ cell: AppKitTaskCell, _ roots: [Todo]) -> SubtreeDragBundle?)?
  private var pendingSubtreeDrag: SubtreeDragBundle?
  private(set) var state: TaskCellState?
  private var compactSubtasks = false
  private var flatView = false
  var task: UUID? { slot?.id }
  private weak var model: TaskList?
  var focusTaskID: UUID? { slot?.id }
  private var slot: Todo?
  private var section: TaskSection?
  private var properties = Set<TaskPropertyKey>()
  private var style: TaskCellStyle!
  private var width: CGFloat = 0
  private var artwork: Artwork!
  private var selecting = false
  private var selected = false
  private var selectedAbove = false
  private var selectedBelow = false
  private var closed = false
  private var hovered = false
  private var hot: Target?
  private var pressed: Target?
  private var focus: Target?
  private var field: NSTextField?
  private var panel: BoardPanel?
  private var menuPanel: BoardPanel?
  private var menuGeneration = 0
  private var panelTarget: Target?
  private var timer: Timer?
  private var lastBackingSize: CGSize = .zero
  private var contentHeight: CGFloat = 34
  var baseHeight: CGFloat { contentHeight }
  private let tipID = UUID()
  private var parts = [Part]()
  private var labelCache: (catalog: UUID, task: UUID, revision: Int, ids: [String], labels: [TaskLabelPresentation])?
  private var overflowProperties = [BoardChip]()
  private var lastTrailingMinX: CGFloat = 0
  private var lastTitleHasStrikethrough = false
  private var access: [CellAction]?

  private var rowMode: TaskRowMode {
    guard let row = slot else { return .active }
    if row.trashed { return .trashed }
    if row.completed != nil { return .completed }
    if row.canceled != nil { return .canceled }
    return .active
  }

  func layoutSnapshot() -> TaskRowLayoutSnapshot {
    let mapped = parts.map { part in
      TaskRowLayoutPart(kind: part.target.layoutKind, frame: part.frame, enabled: part.enabled,
        text: part.label?.string, editable: part.interaction == .propertyEditor)
    }
    return TaskRowLayoutSnapshot(
      mode: rowMode,
      isHistory: model?.isHistory ?? false,
      width: width,
      titleFrame: frame(for: .title),
      trailingMinX: lastTrailingMinX,
      parts: mapped,
      overflowPropertyIDs: overflowProperties.map(\.id),
      titleHasStrikethrough: lastTitleHasStrikethrough
    )
  }

  private enum Target: Hashable {
    case select, complete, title, subtaskDisclosure, parentContext, restore, background, reference, time, focus, reminder, recurrence
    case label(Int)
    case detail(TaskPropertyKey)
    case property(TaskLinePriority)

    var layoutKind: String {
      switch self {
      case .select: "select"
      case .complete: "complete"
      case .title: "title"
      case .subtaskDisclosure: "subtaskDisclosure"
      case .parentContext: "parentContext"
      case .restore: "restore"
      case .background: "background"
      case .reference: "reference"
      case .time: "time"
      case .focus: "focus"
      case .reminder: "reminder"
      case .recurrence: "recurrence"
      case .detail(let key): "detail.\(key.rawValue)"
      case .label(let index): "label.\(index)"
      case .property(let p): "property.\(p.rawValue)"
      }
    }
  }

  private enum PartAppearance {
    case plainText
    case glyph
    case annotation
    case tintedTag
    case capsule
  }

  private enum PartInteraction {
    case informational
    case command
    case propertyEditor
    case disclosure
    case selection
  }

  private struct DisclosureState: Equatable {
    let complete: Int
    let total: Int
    let expanded: Bool
    let interactive: Bool
    let showsCount: Bool
    var fraction: CGFloat { CGFloat(complete) / CGFloat(max(1, total)) }
  }

  private struct Part {
    var target: Target
    var frame: CGRect
    var name: String
    var detail: String?
    var icon: NSImage?
    var iconGap: CGFloat = 4
    var label: NSAttributedString?
    var priorityGlyph: TaskPriorityGlyph?
    var glyphTint: NSColor?
    var tagTint: NSColor?
    var appearance: PartAppearance = .plainText
    var interaction: PartInteraction = .informational
    var cacheable = false
    var centered = false
    var disclosure: DisclosureState?
    var alpha: CGFloat = 1
    var enabled = true
    var hint: String?

    var usesControlLayer: Bool { cacheable }
  }

  fileprivate struct Symbol: Hashable {
    let name: String
    let size: CGFloat
    let tint: NSColor
    let style: Bool
    let contrast: Bool
    let bold: Bool
  }
  // One workspace owns the bounded cache. Never retain actions or task models.
  @MainActor final class Artwork {
    // Only chip strings recur frequently. Keep title measurements
    // local to their row so visiting a large library cannot grow this cache.
    fileprivate var widths = [String: CGFloat]()
    fileprivate var symbols = [Symbol: NSImage]()
    fileprivate private(set) var chips = [Chip: CGImage]()
    private var chipBytes = 0

    // Limit raster storage independently of display scale and label width.
    // Draw an uncached chip normally if it falls outside the budget.
    fileprivate func cache(_ image: CGImage, for key: Chip) {
      let bytes = image.bytesPerRow * image.height
      let budget = 2 * 1024 * 1024
      guard bytes <= budget else { return }
      while chipBytes + bytes > budget || chips.count >= 128 {
        guard let victim = chips.keys.first, let old = chips.removeValue(forKey: victim) else { break }
        chipBytes -= old.bytesPerRow * old.height
      }
      chips[key] = image
      chipBytes += bytes
    }
    private var style: TaskCellStyle?

    func prepare(_ next: TaskCellStyle) {
      guard style != next else { return }
      style = next
      widths.removeAll(keepingCapacity: true)
      symbols.removeAll(keepingCapacity: true)
      chips.removeAll(keepingCapacity: true)
      chipBytes = 0
    }
  }

  fileprivate struct Chip: Hashable {
    let image: NSImage?
    let text: String?
    let glyph: TaskPriorityGlyph?
    let width: CGFloat
    let height: CGFloat
    let alpha: CGFloat
  }

  private func icon(_ name: String, _ size: CGFloat, _ tint: NSColor) -> NSImage? {
    let key = Symbol(name: name, size: size, tint: tint, style: style.scheme,
      contrast: style.contrast, bold: style.bold)
    if let image = artwork.symbols[key] { return image }
    let color = tint == .secondaryLabelColor ? NSColor.secondaryLabelColor.withAlphaComponent(1) : tint
    let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: style.bold ? .bold : .regular)
      .applying(.init(paletteColors: [color])).applying(.preferringMonochrome())
    var image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
    if image == nil, name.count == 1 {
      let emoji = text(name, size, color: tint)
      image = NSImage(size: emoji.size(), flipped: true) { rect in emoji.draw(in: rect); return true }
    }
    if artwork.symbols.count >= 256 { artwork.symbols.removeAll(keepingCapacity: true) }
    artwork.symbols[key] = image
    return image
  }

  private func text(_ value: String, _ size: CGFloat, color: NSColor = .secondaryLabelColor,
    digits: Bool = false, strike: Bool = false) -> NSAttributedString {
    let weight: NSFont.Weight = style.bold ? .bold : .regular
    let font = digits ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
      : NSFont.systemFont(ofSize: size, weight: weight)
    var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
    if strike {
      attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
      attrs[.strikethroughColor] = NSColor.secondaryLabelColor
    }
    return NSAttributedString(string: value, attributes: attrs)
  }

  private func ceilPixel(_ x: CGFloat) -> CGFloat { ceil(x * style.scale) / style.scale }

  private func measuredWidth(
    icon: NSImage?,
    label: NSAttributedString?,
    iconGap: CGFloat,
    horizontalPadding: CGFloat = 0,
    maxWidth: CGFloat? = nil
  ) -> CGFloat {
    let iconWidth = icon?.alignmentRect.width ?? 0
    let labelWidth = ceilPixel(label?.size().width ?? 0)
    let gap: CGFloat = (icon != nil && label != nil) ? iconGap : 0
    let raw = ceilPixel(iconWidth + gap + labelWidth + horizontalPadding * 2)
    if let maxWidth { return min(maxWidth, raw) }
    return raw
  }

  func configure(_ w: TaskList, row: Todo, section: TaskSection, properties: Set<TaskPropertyKey>,
    compactSubtasks: Bool = false, flatView: Bool = false,
    width: CGFloat, artwork: Artwork, style: TaskCellStyle) {
    dismissMenu()
    let sameTask = task == row.id && model === w
    let nextState = TaskCellState(w, row)
    // A child's completion can change the count without changing this row.
    // Keep the title bitmap and layout when the measured control still fits.
    if sameTask, slot == row, self.style == style, self.width == width,
      self.properties == properties, self.compactSubtasks == compactSubtasks, self.flatView == flatView,
      self.section?.id == section.id, selecting == w.selecting, selected == w.selection.contains(row.id),
      controlsSeparated, canSeparateControls, !needsDisplay, let layer, var previous = state {
      if previous == nextState { return }
      previous.children = nextState.children
      if previous == nextState, let counts = nextState.children, counts.count == 2,
        let index = parts.firstIndex(where: { $0.target == .subtaskDisclosure }) {
        var part = disclosurePart(row, counts: counts, showsCount: properties.contains(.subtasks),
          isCollapsed: nextState.folded)
        if part.frame.width == parts[index].frame.width {
          part.frame = parts[index].frame
          parts[index] = part
          state = nextState
          access = nil
          CATransaction.begin()
          CATransaction.setDisableActions(true)
          updateDisclosure(part, on: layer)
          CATransaction.commit()
          return
        }
      }
    }
    if let window { WindowPointerRouter.geometryChanged(in: window) }
    let previousClosed = closed
    if !sameTask {
      resetInteraction()
    }
    if slot == nil {
      // Redraw a reused task independently of the full table backing store.
      wantsLayer = true
      layerContentsRedrawPolicy = .onSetNeedsDisplay
      setAccessibilityElement(false)
    }
    self.model = w
    self.slot = row
    self.section = section
    self.properties = properties
    self.compactSubtasks = compactSubtasks
    self.flatView = flatView
    self.width = width
    artwork.prepare(style)
    self.artwork = artwork
    self.style = style
    state = nextState
    selecting = w.selecting
    selected = w.selection.contains(row.id)
    if alphaValue != 1 { alphaValue = 1 }
    if selecting { dismissPanel(); finishEditing(commit: true) }
    if w.editingRowID != row.id { finishEditing(commit: false) }
    rebuild()
    if sameTask && previousClosed != closed && !w.isHistory
      && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let layer {
      let fade = CATransition()
      fade.type = .fade
      fade.duration = 0.16
      fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
      layer.add(fade, forKey: "title-completion-fade")
    }
    if w.editingRowID == row.id { startField(row) }
    timer?.invalidate()
    timer = nil
    if row.focusStart != nil, window != nil { startTimer() }
  }

  private func startTimer() {
    guard timer == nil, slot?.focusStart != nil else { return }
    let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.rebuild() }
    }
    self.timer = timer
    RunLoop.main.add(timer, forMode: .common)
  }

  func updateSelection(_ mode: Bool, _ value: Bool, above: Bool, below: Bool) {
    guard selecting != mode || selected != value || selectedAbove != above || selectedBelow != below else { return }
    let wasSelected = selected
    if selecting != mode, let window {
      window.invalidateCursorRects(for: self)
      WindowPointerRouter.geometryChanged(in: window)
    }
    selecting = mode
    selected = value
    selectedAbove = above
    selectedBelow = below
    if mode { dismissPanel(); finishEditing(commit: true) }
    // Changing mode leaves sibling titles and metadata unchanged. The
    // independent checkbox and chip layers can reflect this synchronously.
    let reuse = canSeparateControls && controlsSeparated && !needsDisplay && !value && !wasSelected
    updateLeading(redraw: !reuse)
    if reuse { updateControls() }
  }

  private func updateLeading(redraw: Bool = true) {
    guard let row = slot else { return }
    let show = selected || hovered || state?.highlighted == true || focus != nil
    if let i = parts.firstIndex(where: { $0.target == .select }) {
      let title = selected ? String(localized: "Deselect") : String(localized: "Select")
      parts[i].name = title + " " + row.name
      parts[i].detail = selected ? String(localized: "Selected") : String(localized: "Not selected")
      parts[i].hint = title
      parts[i].enabled = show || selecting
      parts[i].icon = show ? icon(selected ? "checkmark.square.fill" : "square", TaskRowMetrics.selectionGlyph,
        selected ? Kind.tasks.tint : .secondaryLabelColor) : nil
      parts[i].alpha = selected ? 1 : NSColor.secondaryLabelColor.alphaComponent
      parts[i].appearance = .glyph
      parts[i].interaction = .selection
      parts[i].cacheable = true
    }
    if let i = parts.firstIndex(where: { $0.target == .complete }), let w = model {
      let presentation = w.statePresentation(for: row)
      let isHot = hot == .complete
      let symbol: String = presentation.symbol
      let tint: NSColor
      if presentation.isCompleted {
        tint = HaruColors.statusDone
      } else if presentation.isCanceled {
        tint = HaruColors.secondaryTone(opacity: 0.7)
      } else if presentation.isWorkflow {
        let base = presentation.tint == .secondaryLabelColor
          ? isHot ? Kind.tasks.tint : HaruColors.secondaryTone(opacity: 0.56)
          : presentation.tint
        tint = base
      } else {
        // Animate/tint only when the pointer is over the control itself, never row hover.
        tint = isHot
          ? Kind.tasks.tint
          : HaruColors.secondaryTone(opacity: 0.48)
      }
      parts[i].icon = icon(symbol, TaskRowMetrics.completionGlyph, tint)
      parts[i].appearance = .glyph
      parts[i].interaction = .command
      parts[i].cacheable = true
      parts[i].enabled = true
      parts[i].name = presentation.accessibilityLabel
      parts[i].hint = presentation.tooltip
      parts[i].detail = nil
    }
    access = nil
    if redraw { needsDisplay = true }
  }

  private func rebuild() {
    guard let w = model, let row = slot else { return }
    let key = row.id.uuidString
    let isCompact = sidebarOwner != nil
    let leading = TaskLeadingLayout(showsPriority: properties.contains(.priority), compact: isCompact)
    let maxDepth = max(0, Int((width - (isCompact ? 176 : 228)) / TaskRowMetrics.indentation))
    let depth = flatView ? 0 : min(maxDepth, TaskRowMetrics.clampedDepth(w.plan.depth[key] ?? 0))
    let identifier = properties.contains(.identifier) ? w.catalog.identifier(for: row, inList: true) : nil
    let children = w.plan.children?[key]
    let editing = w.editingRowID == row.id
    let isCollapsed = w.effectiveFolded.contains(row.id)
    closed = row.completed != nil || row.canceled != nil
    parts.removeAll(keepingCapacity: true)
    overflowProperties.removeAll(keepingCapacity: true)
    func rect(_ x: CGFloat, _ width: CGFloat, _ height: CGFloat = 24) -> CGRect {
      CGRect(x: x, y: TaskRowMetrics.rowHeight / 2 - height / 2, width: max(0, width), height: height)
    }
    // 1. Structural leading controls: selection, priority, lifecycle.
    if !row.trashed {
      parts.append(Part(target: .select,
        frame: rect(leading.rowLeading, leading.selectionLane, 24), name: "",
        appearance: .glyph, interaction: .selection, cacheable: true, enabled: false))
    }
    if !row.trashed && leading.showsPriority {
      let glyph = TaskPriorityGlyph(priority: row.priority)
      parts.append(Part(target: .property(.priority),
        frame: rect(leading.priorityX(depth: depth), TaskRowMetrics.priorityLane, 24),
        name: String(localized: "Priority: \(glyph.title)"), detail: glyph.title,
        priorityGlyph: glyph, glyphTint: glyph.nsColor,
        appearance: .glyph, interaction: .propertyEditor, cacheable: true,
        hint: String(localized: "Priority")))
    }
    if !row.trashed {
      let action = closed ? String(localized: "Reopen") : String(localized: "Complete")
      parts.append(Part(target: .complete,
        frame: rect(leading.completionX(depth: depth), TaskRowMetrics.completionLane, 24),
        name: action + " " + row.name, appearance: .glyph, interaction: .command,
        cacheable: true, hint: action))
    }
    var x = row.trashed
      ? leading.outlineX(depth: depth)
      : leading.contentX(depth: depth)

    let right = max(0, width - leading.trailingInset)
    var trailingRight = right
    let lane = w.isHistory ? CGFloat(66) : properties.contains(.created) ? style.createdLane(width: width) : 0
    if lane == 0, !row.trashed, properties.contains(.created), let date = row.created {
      overflowProperties.append(BoardChip(id: .created, title: TaskPropertyKey.created.title, icon: "",
        value: date.formatted(date: .long, time: .standard)))
    }
    if lane > 0 && !row.trashed {
      if let date = w.isHistory ? row.completed ?? row.canceled : row.created {
        let sameYear = Calendar.current.isDate(date, equalTo: .now, toGranularity: .year)
        let day = sameYear ? date.formatted(.dateTime.month().day()) : date.formatted(date: .abbreviated, time: .omitted)
        let value = w.isHistory ? date.formatted(date: .omitted, time: .shortened) : day
        let full = date.formatted(date: .long, time: .standard)
        let hint = w.isHistory ? full : String(localized: "Created \(full)")
        let label = text(value, 10.5, color: .secondaryLabelColor, digits: true)
        let size = min(lane, ceilPixel(label.size().width))
        parts.append(Part(target: w.isHistory ? .time : .property(.created),
          frame: rect(right - size, size), name: hint, label: label,
          appearance: .annotation, interaction: .informational, hint: hint))
      }
      trailingRight -= lane + 14
    }

    // 3. Critical trailing information: restore, active focus timer, reminder, recurrence.
    var suffix = [Part]()
    func suffixPart(_ target: Target, _ title: String, _ symbol: NSImage?, _ label: NSAttributedString?,
      iconGap: CGFloat = 3, hint: String? = nil) {
      let length = measuredWidth(icon: symbol, label: label, iconGap: iconGap)
      suffix.append(Part(target: target, frame: rect(0, length), name: title, icon: symbol,
        iconGap: iconGap, label: label, appearance: .annotation, interaction: .command, hint: hint))
    }
    if row.trashed {
      suffixPart(.restore, String(localized: "Restore"), nil,
        text(String(localized: "Restore"), 13, color: Kind.tasks.tint))
      suffix[suffix.count - 1].interaction = .command
      suffix[suffix.count - 1].hint = String(localized: "Restore")
    } else {
      if let start = row.focusStart {
        let seconds = max(0, Int((row.focusPausedAt ?? Date()).timeIntervalSince(start)))
        let value = seconds >= 3600 ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
          : String(format: "%d:%02d", seconds / 60, seconds % 60)
        suffixPart(.focus, value, icon("timer", 10, Kind.tasks.tint),
          text(value, 11.5, color: Kind.tasks.tint, digits: true))
      }
      if properties.contains(.reminder), row.reminder != nil || row.placeAlert != nil {
        suffixPart(.reminder, String(localized: "Reminder"), icon(row.placeAlert == nil ? "bell" : "location", 10.5, .tertiaryLabelColor), nil,
          hint: String(localized: "Reminder set"))
      }
      if properties.contains(.recurrence), row.recurrence != nil {
        suffixPart(.recurrence, String(localized: "Repeating"), icon("repeat", 10.5, .tertiaryLabelColor), nil,
          hint: String(localized: "Repeating"))
      }
    }

    // 4. Combined subtask count / disclosure control after the title.
    var disclosure: Part?
    var disclosureReserve: CGFloat = 0
    if !row.trashed, let counts = children, counts.count == 2 {
      let showsCount = properties.contains(.subtasks)
      if !flatView || showsCount {
        var part = disclosurePart(row, counts: counts, showsCount: showsCount, isCollapsed: isCollapsed)
        if !flatView && trailingRight - x - part.frame.width < 52 {
          part = disclosurePart(row, counts: counts, showsCount: false, isCollapsed: isCollapsed)
        }
        disclosure = part
        disclosureReserve = part.frame.width + 6
      }
    }

    let span = max(0, trailingRight - x - disclosureReserve)
    if let identifier {
      let label = text(identifier, 10, digits: true)
      let size = min(100, ceilPixel(label.size().width), span - 152)
      if size >= min(32, label.size().width) {
        parts.append(Part(target: .reference, frame: rect(x, size), name: identifier, label: label, hint: identifier))
        x += size + 8
      }
    }

    var annotations = [(BoardChip, Part)]()
    let fields = BoardFields(w: w, row: row, properties: properties, columnStage: nil,
      section: section, leadingControls: true)
    func chipPart(_ chip: BoardChip) -> Part {
      let image = icon(chip.icon, 11, chip.tint)
      let label = chip.value.map { text($0, 11, color: chip.id == .project ? .secondaryLabelColor : chip.tint) }
      let width = measuredWidth(icon: image, label: label, iconGap: 4, maxWidth: chip.id == .date ? 224 : 140)
      return Part(target: .property(chip.id), frame: rect(0, width, 20), name: chip.title,
        detail: chip.value, icon: image, label: label, appearance: .plainText,
        interaction: .propertyEditor, hint: chip.title)
    }
    let availability = properties.contains(.blocked) ? w.availability(for: row) : nil
    if let availability {
      let tint = availability == .blocked ? HaruColors.statusBlocked : HaruColors.statusWaiting
      let label = text(availability.title, 11, color: tint)
      let image = availability == .blocked
        ? TaskGlyphImages.blocked(size: 11.5, tint: tint, dark: style.scheme)
        : icon(availability.symbol, 11, tint)
      let width = measuredWidth(icon: image, label: label, iconGap: 4, maxWidth: 140)
      let chip = BoardChip(id: .blocked, title: availability.title, icon: availability.symbol, value: availability.title)
      annotations.append((chip, Part(target: .property(.blocked), frame: rect(0, width, 20),
        name: availability.title, icon: image, iconGap: 4, label: label,
        appearance: .annotation, interaction: .command, hint: availability.title)))
    }
    let strike = closed && !w.isHistory
    lastTitleHasStrikethrough = strike
    let title = text(row.name, 14, color: strike || row.title.isEmpty ? .secondaryLabelColor : .labelColor, strike: strike)
    let intrinsic = ceilPixel(title.size().width)
    let available = max(0, trailingRight - x - disclosureReserve)
    let scheduled = w.scope == .today || w.scope == .upcoming
    var candidates = [TaskRowLayout.Candidate]()
    var entries = [(BoardChip?, Part)]()
    var compact = [Int: Part]()
    func add(_ part: Part, _ chip: BoardChip?, importance: Int, minimum: CGFloat, flexible: Bool = false) {
      var intermediate: CGFloat?
      if let chip, [.date, .estimate, .effort].contains(chip.id) {
        var reduced = part
        switch chip.id {
        case .date:
          if let date = row.taskDate, date.timed {
            let time = date.start.formatted(date: .omitted, time: .shortened)
            let compactTime: String
            if let end = date.end, Calendar.current.isDate(date.start, inSameDayAs: end) {
              compactTime = time + "–" + end.formatted(date: .omitted, time: .shortened)
            } else {
              // A pair of clock times alone would imply a same-day appointment.
              compactTime = date.start.formatted(.dateTime.month().day()) + " " + time
                + (date.end == nil ? "" : "…")
            }
            reduced.label = text(compactTime, 11, color: chip.tint)
          } else {
            reduced.icon = nil
          }
        case .estimate, .effort:
          reduced.icon = nil
        default: break
        }
        let size = measuredWidth(icon: reduced.icon, label: reduced.label, iconGap: reduced.iconGap)
        if size < part.frame.width {
          intermediate = size
          compact[entries.count] = reduced
        }
      }
      entries.append((chip, part))
      candidates.append(.init(preferred: part.frame.width, minimum: min(minimum, part.frame.width),
        importance: importance, continuous: flexible, intermediate: intermediate))
    }
    for (chip, part) in annotations {
      let critical = chip.id == .blocked
      add(part, chip, importance: critical ? 95 : 62, minimum: critical ? 16 : 42, flexible: !critical)
    }

    let count = properties.contains(.labels) && !row.trashed ? row.tagIDs?.count ?? 0 : 0
    var tags = [Part]()
    var counters = [Part]()
    var group = TaskRowLayout.Labels(count: 0, names: [], overflow: [])
    if count > 0 {
      func tag(_ name: String, _ tint: NSColor?, index: Int) -> Part {
        let ink = tint.map { LabelAppearance.ink($0, dark: style.scheme, contrast: style.contrast) }
        let label = text(name, 11, color: ink ?? .secondaryLabelColor)
        let size = measuredWidth(icon: nil, label: label, iconGap: 0, horizontalPadding: 6, maxWidth: 112)
        return Part(target: .label(index), frame: rect(0, size, 18), name: name, label: label,
          tagTint: tint, appearance: .tintedTag, interaction: .propertyEditor, hint: name)
      }
      let ids = Array((row.tagIDs ?? []).prefix(3))
      if labelCache?.catalog != w.catalogRevision || labelCache?.ids != ids || labelCache?.task != row.id
        || labelCache?.revision != row.revision {
        labelCache = (w.catalogRevision, row.id, row.revision, ids, w.labelPrefix(for: row))
      }
      for label in labelCache?.labels ?? [] {
        tags.append(tag(label.name, label.tint, index: tags.count))
      }
      for k in 0...tags.count where k < count {
        counters.append(tag("+\(count - k)", nil, index: k))
      }
      group = .init(count: count, names: tags.map { $0.frame.width }, overflow: counters.map { $0.frame.width })
      let best = group.fit(min(240, available * 0.35))
      var placeholder = tags[0]
      placeholder.frame.size.width = best.width
      let chip = BoardChip(id: .labels, title: TaskPropertyKey.labels.title, icon: "tag", value: nil)
      add(placeholder, chip, importance: 65, minimum: counters[0].frame.width, flexible: true)
    }

    let chips = row.trashed ? [] : fields.chips(showEmpty: false)
    for chip in chips where chip.id != .date {
      let part = chipPart(chip)
      switch chip.id {
      case .project: add(part, chip, importance: 75, minimum: 52, flexible: true)
      case .milestone: add(part, chip, importance: 55, minimum: 42, flexible: true)
      default: add(part, chip, importance: scheduled && chip.id == .estimate ? 70 : 40, minimum: ceilPixel(part.label?.size().width ?? part.frame.width))
      }
    }
    if flatView && properties.contains(.parent), !row.trashed,
      let pid = w.displayedParentID(of: row), let parent = w.item(UUID(uuidString: pid)) {
      let label = text("↳ " + parent.name, 11.5, color: .tertiaryLabelColor)
      let length = min(140, ceilPixel(label.size().width))
      let part = Part(target: .parentContext, frame: rect(0, length, 18),
        name: String(localized: "Subtask of \(parent.name)"), detail: parent.name,
        label: label, appearance: .annotation, interaction: .informational,
        hint: String(localized: "Parent: \(parent.name)"))
      add(part, nil, importance: 30, minimum: 36, flexible: true)
    }
    if !row.trashed {
      for detail in TaskRowDetail.resolve(row, properties: properties, grouping: w.filter.grouping, history: w.isHistory) {
        let glyph = icon(detail.icon, 10, .secondaryLabelColor)
        let label = text(detail.value, 11)
        let size = measuredWidth(icon: glyph, label: label, iconGap: 4, maxWidth: 140)
        let part = Part(target: .detail(detail.key), frame: rect(0, size, 20), name: detail.key.title,
          detail: detail.value, icon: glyph, label: label, interaction: .informational,
          hint: detail.key.title + " · " + detail.value)
        add(part, nil, importance: 20, minimum: detail.key == .section ? 44 : size, flexible: detail.key == .section)
      }
    }
    for part in suffix {
      let critical = part.target == .focus || part.target == .restore
      add(part, nil, importance: critical ? 100 : 35, minimum: part.target == .focus ? 16 : part.frame.width)
    }
    if let date = chips.first(where: { $0.id == .date }) {
      add(chipPart(date), date, importance: 90, minimum: 16)
    }

    var hiddenDetails = [String]()
    let widths = TaskRowLayout.allocate(candidates, span: available, title: intrinsic, editing: editing)
    var cursor = trailingRight
    for i in entries.indices.reversed() {
      let (chip, original) = entries[i]
      let size = widths[i]
      guard size > 0 else {
        if let chip { overflowProperties.append(chip) }
        else { hiddenDetails.append(original.hint ?? original.name) }
        continue
      }
      if chip?.id == .labels {
        let fit = group.fit(size)
        var visible = Array(tags.prefix(fit.visible))
        if fit.visible < count { visible.append(counters[fit.visible]) }
        for var part in visible.reversed() {
          part.frame.origin.x = cursor - part.frame.width
          parts.append(part)
          cursor = part.frame.minX - 4
        }
        cursor -= 4
      } else {
        var part = original
        if size < part.frame.width {
          if let chip { overflowProperties.append(chip) }
          if let reduced = compact[i], size == candidates[i].intermediate { part = reduced }
          else if !candidates[i].continuous { part.label = nil }
        }
        part.frame = rect(cursor - size, size, part.frame.height)
        parts.append(part)
        cursor = part.frame.minX - 8
      }
    }
    lastTrailingMinX = cursor
    let budget = max(0, cursor - x - disclosureReserve)
    let length = editing ? budget : min(budget, intrinsic)
    parts.append(Part(target: .title, frame: rect(x, length, editing ? 17 : 18), name: row.name,
      detail: hiddenDetails.isEmpty ? nil : hiddenDetails.joined(separator: ", "),
      label: title, interaction: .propertyEditor, hint: intrinsic > length && !editing ? row.name : nil))
    if var disclosure {
      disclosure.frame.origin.x = x + length + 6
      parts.append(disclosure)
    }
    if style.rtl {
      for i in parts.indices { parts[i].frame.origin.x = width - parts[i].frame.maxX }
    }
    parts.sort { style.rtl ? $0.frame.minX > $1.frame.minX : $0.frame.minX < $1.frame.minX }
    // Task descriptions remain searchable, while rows show only the task
    // title and properties.
    contentHeight = TaskRowMetrics.rowHeight
    updateLeading()
    window?.invalidateCursorRects(for: self)
    needsLayout = true
  }

  // MARK: Drawing

  private func frame(_ part: Part) -> CGRect { part.frame }
  private func frame(for target: Target) -> CGRect? {
    parts.first(where: { $0.target == target }).map { frame($0) }
  }

  // Keep the row's pixel storage bounded to its current backing size.
  // Render with the same AppKit drawing code used for print and snapshots.
  override var wantsUpdateLayer: Bool { true }

  // Keep hover off the bitmap path. Update only the leading symbols and
  // the active chip. Press, keyboard focus, editing and drag use the painter.
  private var hoverFill: CALayer?
  private var controlLayers = [CALayer]()
  private var controlsSeparated = false
  private var disclosureLayer: CALayer?
  private var disclosureCountLayer: CALayer?
  private var disclosureFillLayer: CALayer?
  private var disclosureChevronLayer: CALayer?
  private var disclosureVisual: DisclosureVisual?
  private var completionLayer: CALayer?
  private var completionFillLayer: CAShapeLayer?
  private var completionRingLayer: CAShapeLayer?
  private var completionCheckLayer: CAShapeLayer?
  private var completionSymbolLayer: CALayer?
  private var completionVisual: CompletionVisual?
  private var canSeparateControls: Bool {
    !closed && focus == nil && pressed == nil &&
      panelTarget == nil && field == nil
  }

  private struct CompletionVisual: Equatable {
    let taskID: UUID
    let isCompleted: Bool
    let isCanceled: Bool
    let isWorkflow: Bool
    let isHot: Bool
    let isPressed: Bool
    let symbol: String
  }

  private func disclosurePart(_ row: Todo, counts: [Int], showsCount: Bool, isCollapsed: Bool) -> Part {
    let label = text("\(counts[0])/\(counts[1])", 10.5, color: .secondaryLabelColor, digits: true)
    let countWidth = ceilPixel(label.size().width)
    let controlWidth = showsCount ? max(28, countWidth + 10) : 24
    let expanded = !isCollapsed
    let detail = String(localized: "\(counts[0]) of \(counts[1]) direct subtasks complete")
    let activity = flatView ? String(localized: "Open task")
      : expanded ? String(localized: "Collapse subtasks") : String(localized: "Expand subtasks")
    let state = DisclosureState(complete: counts[0], total: counts[1], expanded: expanded,
      interactive: !flatView, showsCount: showsCount)
    let name: String
    if flatView {
      name = String(localized: "\(row.name), \(counts[0]) of \(counts[1]) subtasks complete")
    } else {
      let expandedText = expanded ? String(localized: "expanded") : String(localized: "collapsed")
      name = String(localized: "\(row.name), \(counts[0]) of \(counts[1]) subtasks complete, \(expandedText). \(activity)")
    }
    let frame = CGRect(x: 0, y: (TaskRowMetrics.rowHeight - 20) / 2, width: controlWidth, height: 20)
    return Part(target: .subtaskDisclosure, frame: frame, name: name,
      detail: detail, appearance: .annotation, interaction: .command, cacheable: true,
      centered: true, disclosure: state, hint: activity)
  }

  private struct DisclosureVisual {
    let state: DisclosureState
    let showsChevron: Bool
  }

  private func wantsChevron(_ state: DisclosureState) -> Bool {
    !state.showsCount || (state.interactive && (hot == .subtaskDisclosure || focus == .subtaskDisclosure))
  }

  private var disclosureInk: NSColor {
    let emphasized = !selecting && (hot == .subtaskDisclosure || pressed == .subtaskDisclosure
      || focus == .subtaskDisclosure)
    return NSColor.labelColor.withAlphaComponent(emphasized ? 0.40 : 0.24)
  }

  private func disclosureContent(_ part: Part, showChevron: Bool) -> Part {
    var visual = part
    visual.cacheable = false
    visual.interaction = .informational
    if showChevron {
      visual.label = nil
      visual.icon = icon("chevron.down",
        10, .secondaryLabelColor)
      visual.appearance = .glyph
    } else {
      visual.icon = nil
      visual.label = text("\(part.disclosure?.complete ?? 0)/\(part.disclosure?.total ?? 0)",
        10.5, color: .secondaryLabelColor, digits: true)
      visual.appearance = .annotation
    }
    visual.centered = true
    return visual
  }

  private func ensureDisclosureLayers(on host: CALayer) -> (CALayer, CALayer, CALayer, CALayer) {
    let base = disclosureLayer ?? CALayer()
    let fill = disclosureFillLayer ?? CALayer()
    let count = disclosureCountLayer ?? CALayer()
    let chevron = disclosureChevronLayer ?? CALayer()
    if disclosureLayer == nil {
      base.addSublayer(fill)
      base.addSublayer(count)
      base.addSublayer(chevron)
      disclosureChevronLayer = chevron
      disclosureLayer = base
      disclosureFillLayer = fill
      disclosureCountLayer = count
    }
    if base.superlayer !== host { host.addSublayer(base) }
    return (base, count, fill, chevron)
  }

  // Retarget an interrupted morph from the visible value, including on rapid exits.
  private func animateDisclosure(_ layer: CALayer, keyPath: String, to value: Any, animated: Bool) {
    let key = "disclosure-" + keyPath
    let start = (layer.presentation() ?? layer).value(forKeyPath: keyPath)
    layer.setValue(value, forKeyPath: keyPath)
    layer.removeAnimation(forKey: key)
    guard animated, let start, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
    let animation = CABasicAnimation(keyPath: keyPath)
    animation.fromValue = start
    animation.toValue = value
    animation.duration = 0.14
    animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
    layer.add(animation, forKey: key)
  }

  private func updateDisclosure(_ part: Part, on host: CALayer) {
    guard let state = part.disclosure else { hideDisclosure(); return }
    let (base, count, fill, chevron) = ensureDisclosureLayers(on: host)
    let show = wantsChevron(state)
    let previous = disclosureVisual
    let animate = previous?.state.showsCount == state.showsCount
    let morph = animate && previous?.showsChevron != show
    let rect = frame(part)
    base.isHidden = false
    base.frame = rect.insetBy(dx: 0, dy: 2)
    base.contentsScale = style.scale
    base.cornerRadius = state.showsCount ? 8 : 0
    base.masksToBounds = state.showsCount
    base.borderWidth = state.showsCount ? 1 / style.scale : 0
    // The clipped host owns the stationary outline. Never set frame on a scaled layer.
    for content in [count, chevron] {
      content.bounds = CGRect(origin: .zero, size: rect.size)
      content.position = CGPoint(x: base.bounds.midX, y: base.bounds.midY)
      content.contentsScale = style.scale
    }
    count.contents = state.showsCount ? chipImage(disclosureContent(part, showChevron: false)) : nil
    chevron.contents = chipImage(disclosureContent(part, showChevron: true))
    let background = NSColor.labelColor.withAlphaComponent(show && state.showsCount ? 0.09 : 0).cgColor
    if !animate || morph || base.borderColor != disclosureInk.cgColor {
      animateDisclosure(base, keyPath: "borderColor", to: disclosureInk.cgColor, animated: morph)
    }
    if !animate || morph || base.backgroundColor != background {
      animateDisclosure(base, keyPath: "backgroundColor", to: background, animated: morph)
    }
    if !animate || morph {
      for (layer, visible) in [(count, !show), (chevron, show)] {
        animateDisclosure(layer, keyPath: "opacity", to: visible ? 1.0 : 0.0, animated: morph)
        animateDisclosure(layer, keyPath: "transform.scale", to: visible ? 1.0 : 0.85, animated: morph)
      }
      animateDisclosure(fill, keyPath: "opacity", to: show ? 0.0 : 1.0, animated: morph)
    }
    if !animate || previous?.state.expanded != state.expanded {
      animateDisclosure(chevron, keyPath: "transform.rotation.z", to: state.expanded ? CGFloat.pi : 0,
        animated: animate && show)
    }
    fill.isHidden = !state.showsCount
    fill.backgroundColor = NSColor.labelColor.withAlphaComponent(0.16).cgColor
    fill.anchorPoint = CGPoint(x: style.rtl ? 1 : 0, y: 0)
    fill.position = CGPoint(x: style.rtl ? rect.width : 0, y: 0)
    let old = (fill.presentation() ?? fill).bounds.width
    let width = rect.width * state.fraction
    let changed = fill.bounds.width != width
    fill.bounds = CGRect(x: 0, y: 0, width: width, height: 16)
    if changed {
      fill.removeAnimation(forKey: "progress")
      if let previous = previous?.state, previous.showsCount && state.showsCount,
        previous.fraction != state.fraction, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
        let animation = CABasicAnimation(keyPath: "bounds.size.width")
        animation.fromValue = old
        animation.toValue = width
        animation.duration = 0.16
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        fill.add(animation, forKey: "progress")
      }
    }
    disclosureVisual = DisclosureVisual(state: state, showsChevron: show)
  }

  private func hideDisclosure() {
    disclosureLayer?.removeAllAnimations()
    disclosureCountLayer?.removeAllAnimations()
    disclosureFillLayer?.removeAllAnimations()
    disclosureChevronLayer?.removeAllAnimations()
    disclosureLayer?.isHidden = true
    disclosureVisual = nil
  }

  private func ensureCompletionLayers(on host: CALayer) -> (CALayer, CAShapeLayer, CAShapeLayer, CAShapeLayer, CALayer) {
    let base: CALayer
    if let completionLayer {
      base = completionLayer
    } else {
      base = CALayer()
      base.anchorPoint = CGPoint(x: 0.5, y: 0.5)
      base.masksToBounds = false
      completionLayer = base
    }
    if base.superlayer !== host { host.addSublayer(base) }
    let fill: CAShapeLayer
    if let completionFillLayer {
      fill = completionFillLayer
    } else {
      fill = CAShapeLayer()
      fill.strokeColor = nil
      base.addSublayer(fill)
      completionFillLayer = fill
    }
    let ring: CAShapeLayer
    if let completionRingLayer {
      ring = completionRingLayer
    } else {
      ring = CAShapeLayer()
      ring.fillColor = nil
      ring.lineWidth = 1.45
      base.addSublayer(ring)
      completionRingLayer = ring
    }
    let check: CAShapeLayer
    if let completionCheckLayer {
      check = completionCheckLayer
    } else {
      check = CAShapeLayer()
      check.fillColor = nil
      check.lineWidth = 1.7
      check.lineCap = .round
      check.lineJoin = .round
      base.addSublayer(check)
      completionCheckLayer = check
    }
    let symbol: CALayer
    if let completionSymbolLayer {
      symbol = completionSymbolLayer
    } else {
      symbol = CALayer()
      symbol.contentsGravity = .center
      base.addSublayer(symbol)
      completionSymbolLayer = symbol
    }
    return (base, fill, ring, check, symbol)
  }

  private func hideCompletionLayer() {
    completionLayer?.removeAllAnimations()
    completionFillLayer?.removeAllAnimations()
    completionRingLayer?.removeAllAnimations()
    completionCheckLayer?.removeAllAnimations()
    completionSymbolLayer?.removeAllAnimations()
    completionLayer?.isHidden = true
    completionVisual = nil
  }

  private func animateCompletion(_ targetLayer: CALayer, keyPath: String, from: Any, to: Any, duration: CFTimeInterval) {
    let animation = CABasicAnimation(keyPath: keyPath)
    animation.fromValue = from
    animation.toValue = to
    animation.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : duration
    animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
    targetLayer.add(animation, forKey: "completion-\(keyPath)")
  }

  private func updateCompletionControl(on host: CALayer) {
    guard let part = parts.first(where: { $0.target == .complete }),
      let w = model, let row = slot, let style else {
      hideCompletionLayer()
      return
    }
    let presentation = w.statePresentation(for: row)
    let isHot = hot == .complete && style.interactive && !selecting
    let isPressed = pressed == .complete && style.interactive && !selecting
    let isRegularCircular = !presentation.isWorkflow && !presentation.isCanceled

    let (base, fillLayer, ringLayer, checkLayer, symbolLayer) = ensureCompletionLayers(on: host)
    base.isHidden = false
    let r = frame(part)
    base.bounds = CGRect(origin: .zero, size: r.size)
    base.position = CGPoint(x: r.midX, y: r.midY)

    let diameter: CGFloat = 15
    let circleRect = CGRect(
      x: (r.width - diameter) / 2,
      y: (r.height - diameter) / 2,
      width: diameter,
      height: diameter
    )
    let circlePath = CGPath(ellipseIn: circleRect, transform: nil)
    fillLayer.frame = base.bounds
    fillLayer.path = circlePath
    ringLayer.frame = base.bounds
    ringLayer.path = circlePath
    checkLayer.frame = base.bounds
    let checkPath = CGMutablePath()
    let cx = circleRect.minX
    let cy = circleRect.minY
    checkPath.move(to: CGPoint(x: cx + diameter * 0.28, y: cy + diameter * 0.52))
    checkPath.addLine(to: CGPoint(x: cx + diameter * 0.44, y: cy + diameter * 0.68))
    checkPath.addLine(to: CGPoint(x: cx + diameter * 0.74, y: cy + diameter * 0.34))
    checkLayer.path = checkPath
    symbolLayer.frame = base.bounds
    symbolLayer.contentsScale = style.scale

    let accentColor = Kind.tasks.tint
    let doneColor = HaruColors.statusDone
    let neutralRingColor = HaruColors.secondaryTone(opacity: 0.48)
    let hoverFillColor = accentColor.withAlphaComponent(0.14)

    let targetRingColor: CGColor
    let targetFillColor: CGColor
    if isRegularCircular {
      if presentation.isCompleted {
        targetRingColor = doneColor.cgColor
        targetFillColor = doneColor.cgColor
      } else if isHot {
        targetRingColor = accentColor.cgColor
        targetFillColor = hoverFillColor.cgColor
      } else {
        targetRingColor = neutralRingColor.cgColor
        targetFillColor = NSColor.clear.cgColor
      }
      ringLayer.isHidden = false
      fillLayer.isHidden = false
      checkLayer.isHidden = false
      symbolLayer.isHidden = true
      symbolLayer.contents = nil
    } else {
      ringLayer.isHidden = true
      checkLayer.isHidden = true
      symbolLayer.isHidden = false
      let wfHoverFill: CGColor
      if isHot && !presentation.isCompleted && !presentation.isCanceled {
        let tint = presentation.tint == .secondaryLabelColor ? accentColor : presentation.tint
        wfHoverFill = tint.withAlphaComponent(0.14).cgColor
      } else {
        wfHoverFill = NSColor.clear.cgColor
      }
      fillLayer.isHidden = false
      targetFillColor = wfHoverFill
      targetRingColor = NSColor.clear.cgColor
      symbolLayer.contents = chipImage(part)
    }

    let previous = completionVisual
    let visual = CompletionVisual(
      taskID: row.id,
      isCompleted: presentation.isCompleted,
      isCanceled: presentation.isCanceled,
      isWorkflow: presentation.isWorkflow,
      isHot: isHot,
      isPressed: isPressed,
      symbol: presentation.symbol
    )
    completionVisual = visual
    let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    let sameTask = previous?.taskID == visual.taskID

    let oldFill = fillLayer.fillColor ?? NSColor.clear.cgColor
    let oldRing = ringLayer.strokeColor ?? neutralRingColor.cgColor
    let oldCheckOpacity = checkLayer.opacity

    fillLayer.fillColor = targetFillColor
    ringLayer.strokeColor = targetRingColor
    checkLayer.strokeColor = NSColor.white.cgColor
    checkLayer.opacity = (isRegularCircular && presentation.isCompleted) ? 1 : 0
    fillLayer.transform = CATransform3DIdentity
    base.transform = (!reduceMotion && isPressed)
      ? CATransform3DMakeScale(0.88, 0.88, 1)
      : CATransform3DIdentity

    guard sameTask, let previous else {
      base.removeAllAnimations()
      fillLayer.removeAllAnimations()
      ringLayer.removeAllAnimations()
      checkLayer.removeAllAnimations()
      return
    }

    // 1. Completion / Reopen transition
    if previous.isCompleted != visual.isCompleted {
      if visual.isCompleted {
        if !reduceMotion {
          let settle = CAKeyframeAnimation(keyPath: "transform.scale")
          settle.values = [previous.isPressed ? 0.88 : 0.96, 1.06, 1.0]
          settle.keyTimes = [0, 0.55, 1]
          settle.duration = 0.18
          settle.timingFunction = CAMediaTimingFunction(name: .easeOut)
          base.add(settle, forKey: "completion-settle")
          animateCompletion(fillLayer, keyPath: "transform.scale", from: 0.55, to: 1.0, duration: 0.18)
        }
        animateCompletion(fillLayer, keyPath: "fillColor", from: oldFill, to: targetFillColor, duration: 0.18)
        animateCompletion(ringLayer, keyPath: "strokeColor", from: oldRing, to: targetRingColor, duration: 0.18)
        animateCompletion(checkLayer, keyPath: "opacity", from: oldCheckOpacity, to: Float(1), duration: 0.18)
      } else {
        if !reduceMotion {
          animateCompletion(fillLayer, keyPath: "transform.scale", from: 1.0, to: 0.6, duration: 0.14)
        }
        animateCompletion(fillLayer, keyPath: "fillColor", from: oldFill, to: targetFillColor, duration: 0.14)
        animateCompletion(ringLayer, keyPath: "strokeColor", from: oldRing, to: targetRingColor, duration: 0.14)
        animateCompletion(checkLayer, keyPath: "opacity", from: oldCheckOpacity, to: Float(0), duration: 0.14)
      }
      return
    }

    // 2. Press down / release
    if previous.isPressed != visual.isPressed && !reduceMotion {
      let fromScale: CGFloat = previous.isPressed ? 0.88 : 1.0
      let toScale: CGFloat = visual.isPressed ? 0.88 : 1.0
      let duration: CFTimeInterval = visual.isPressed ? 0.07 : 0.10
      animateCompletion(base, keyPath: "transform.scale", from: fromScale, to: toScale, duration: duration)
    }

    // 3. Control hover enter / exit (100 ms enter, 120 ms exit)
    if previous.isHot != visual.isHot {
      let duration: CFTimeInterval = visual.isHot ? 0.10 : 0.12
      animateCompletion(fillLayer, keyPath: "fillColor", from: oldFill, to: targetFillColor, duration: duration)
      if isRegularCircular {
        animateCompletion(ringLayer, keyPath: "strokeColor", from: oldRing, to: targetRingColor, duration: duration)
      }
    }
  }

  private func updateControls() {
    guard let layer else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    if controlsSeparated && hovered && !selected && state?.highlighted != true,
      let parent = layer.superlayer {
      let fill = hoverFill ?? CALayer()
      fill.cornerRadius = 7
      fill.cornerCurve = .continuous
      fill.backgroundColor = NSColor.labelColor.withAlphaComponent(0.03).cgColor
      // Encompass the selection checkbox gutter as part of the row hover
      // background (drag previews and drop slots still use `taskVisualRect`).
      fill.frame = layer.convert(rowHighlightRect, to: parent)
      if fill.superlayer !== parent { parent.insertSublayer(fill, below: layer) }
      hoverFill = fill
    } else {
      hoverFill?.removeFromSuperlayer()
      hoverFill = nil
    }
    let disclosure = parts.first { $0.target == .subtaskDisclosure }
    var used = 0
    if controlsSeparated {
      for part in parts where part.usesControlLayer {
        if part.target == .subtaskDisclosure || part.target == .complete { continue }
        // Reserve the same layer index for the checkbox in both modes.
        // Revealing it must not shift every property to another layer.
        if used == controlLayers.count {
          let control = CALayer()
          layer.addSublayer(control)
          controlLayers.append(control)
        }
        let control = controlLayers[used]
        used += 1
        if part.target == .select && part.icon == nil {
          control.backgroundColor = nil
          control.contents = nil
          continue
        }
        if part.appearance == .capsule && !selecting && part.target == hot {
          control.cornerRadius = 12
          control.backgroundColor = NSColor.labelColor.withAlphaComponent(0.09).cgColor
        } else if control.backgroundColor != nil {
          control.backgroundColor = nil
        }
        let image = chipImage(part)
        control.contentsScale = style.scale
        control.contents = image
        control.frame = frame(part)
        control.opacity = 1
      }
    }
    while controlLayers.count > used { controlLayers.removeLast().removeFromSuperlayer() }
    updateCompletionControl(on: layer)
    // Keep the morph alive even when pressed or completed rows paint other controls inline.
    if let disclosure, focus != .subtaskDisclosure {
      updateDisclosure(disclosure, on: layer)
    } else {
      hideDisclosure()
    }
  }

  override func updateLayer() {
    guard let style else { return }
    lastBackingSize = bounds.size
    controlsSeparated = canSeparateControls && (!hovered || layer?.superlayer != nil)
    var paintedWidth: CGFloat?
    if controlsSeparated, !selected, state?.highlighted != true,
      !style.rtl, bounds.minX == 0 {
      // Compute maximum maxX across all non-control parts rather than relying on
      // array order, so trailing metadata and annotations are never clipped.
      if let maxPartX = parts.lazy
        .filter({ !$0.usesControlLayer && $0.target != .select })
        .map(\.frame.maxX)
        .max() {
        let depth = flatView ? 0 : TaskRowMetrics.clampedDepth(state?.depth ?? 0)
        let leading = TaskLeadingLayout(showsPriority: properties.contains(.priority), compact: sidebarOwner != nil)
        paintedWidth = max(ceil(maxPartX + 12), ceil(leading.contentX(depth: depth)))
      }
    }
    if !updateTaskBacking(scale: style.scale, paintedWidth: paintedWidth, paint: {
      render(bounds, excludingControls: controlsSeparated, excludingIndicators: true)
    }) { controlsSeparated = false }
    updateControls()
  }

  override func draw(_ dirtyRect: NSRect) { render(dirtyRect) }

  private func render(_ dirtyRect: NSRect, excludingControls: Bool = false, excludingIndicators: Bool = false) {
    guard style != nil, let context = NSGraphicsContext.current?.cgContext else { return }
    let rect = rowHighlightRect
    let path = selected ? selectionPath(rect) : CGPath(roundedRect: rect, cornerWidth: 7, cornerHeight: 7, transform: nil)
    let tint = Kind.tasks.tint
    if selected || state?.highlighted == true || (hovered && !excludingControls) {
      let fill = selected ? tint.withAlphaComponent(0.10)
        : NSColor.labelColor.withAlphaComponent(state?.highlighted == true ? 0.045 : 0.03)
      fill.setFill()
      context.addPath(path)
      context.fillPath()
    }
    // Completed titles already use secondary ink and strikethrough; avoid
    // stacking a global alpha wash that makes the whole row look disabled.
    let opacity: CGFloat = 1
    for part in parts where dirtyRect.intersects(frame(part)) {
      if excludingIndicators && (part.target == .complete ||
        (part.target == .subtaskDisclosure && focus != .subtaskDisclosure)) { continue }
      if excludingControls && part.usesControlLayer { continue }
      if part.target == .title && field != nil { continue }
      let r = frame(part)
      let alpha = opacity
      context.saveGState()
      context.setAlpha(alpha)
      if part.appearance == .capsule {
        if !selecting && (part.target == hot || part.target == panelTarget || part.target == pressed) {
          NSColor.labelColor.withAlphaComponent(0.09).setFill()
          NSBezierPath(roundedRect: r, xRadius: 12, yRadius: 12).fill()
        }
      }
      if focus == part.target && window?.firstResponder === self {
        NSGraphicsContext.saveGraphicsState()
        NSFocusRingPlacement.only.set()
        let radius: CGFloat = part.target == .subtaskDisclosure ? 5 : (part.appearance == .capsule ? 12 : 3)
        NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill()
        NSGraphicsContext.restoreGraphicsState()
      }
      if part.target == .subtaskDisclosure, let state = part.disclosure {
        let show = wantsChevron(state)
        if state.showsCount {
          let rect = r.insetBy(dx: 0, dy: 2)
          let pixel = 1 / style.scale
          context.saveGState()
          NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8).addClip()
          let width = show ? rect.width : rect.width * state.fraction
          context.setFillColor(NSColor.labelColor.withAlphaComponent(show ? 0.09 : 0.16).cgColor)
          context.fill(CGRect(x: style.rtl ? rect.maxX - width : rect.minX,
            y: rect.minY, width: width, height: rect.height))
          context.restoreGState()
          let outline = NSBezierPath(roundedRect: rect.insetBy(dx: pixel / 2, dy: pixel / 2),
            xRadius: 8 - pixel / 2, yRadius: 8 - pixel / 2)
          outline.lineWidth = pixel
          disclosureInk.setStroke()
          outline.stroke()
        }
        if show && state.expanded {
          context.translateBy(x: r.midX, y: r.midY)
          context.rotate(by: .pi)
          context.translateBy(x: -r.midX, y: -r.midY)
        }
        drawContent(disclosureContent(part, showChevron: show), in: r, context: context)
      } else if part.appearance == .capsule, let chip = chipImage(part) {
        // The cell is flipped. Keep the original bitmap orientation without
        // making an additional NSImage representation for each label.
        context.translateBy(x: r.minX, y: r.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(chip, in: CGRect(origin: .zero, size: r.size))
      } else {
        drawContent(part, in: r, context: context)
      }
      context.restoreGState()
    }
  }

  private func selectionPath(_ rect: CGRect) -> CGPath {
    let radius: CGFloat = 7
    let tl: CGFloat = selectedAbove ? 0 : radius
    let tr: CGFloat = selectedAbove ? 0 : radius
    let br: CGFloat = selectedBelow ? 0 : radius
    let bl: CGFloat = selectedBelow ? 0 : radius
    let path = CGMutablePath()
    path.move(to: CGPoint(x: rect.minX + tl, y: rect.minY))
    path.addLine(to: CGPoint(x: rect.maxX - tr, y: rect.minY))
    if tr > 0 { path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY + tr), control: CGPoint(x: rect.maxX, y: rect.minY)) }
    path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - br))
    if br > 0 { path.addQuadCurve(to: CGPoint(x: rect.maxX - br, y: rect.maxY), control: CGPoint(x: rect.maxX, y: rect.maxY)) }
    path.addLine(to: CGPoint(x: rect.minX + bl, y: rect.maxY))
    if bl > 0 { path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - bl), control: CGPoint(x: rect.minX, y: rect.maxY)) }
    path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + tl))
    if tl > 0 { path.addQuadCurve(to: CGPoint(x: rect.minX + tl, y: rect.minY), control: CGPoint(x: rect.minX, y: rect.minY)) }
    path.closeSubpath()
    return path
  }

  // Reuse the transparent capsule, symbol and label together. The hover fill
  // and focus ring are drawn live, independently of the cached pixels.
  private func chipImage(_ part: Part) -> CGImage? {
    let size = part.frame.size
    let key = Chip(image: part.icon, text: part.label?.string, glyph: part.priorityGlyph,
      width: size.width, height: size.height, alpha: part.alpha)
    if let image = artwork.chips[key] { return image }
    let scale = style.scale
    guard let bitmap = CGContext(data: nil, width: Int(ceil(size.width * scale)),
      height: Int(ceil(size.height * scale)), bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    bitmap.translateBy(x: 0, y: size.height * scale)
    bitmap.scaleBy(x: scale, y: -scale)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: true)
    drawContent(part, in: CGRect(origin: .zero, size: size), context: bitmap)
    NSGraphicsContext.restoreGraphicsState()
    guard let cg = bitmap.makeImage() else { return nil }
    artwork.cache(cg, for: key)
    return cg
  }

  private func drawContent(_ part: Part, in r: CGRect, context: CGContext) {
    if part.appearance == .capsule {
      NSColor.labelColor.withAlphaComponent(0.12).setStroke()
      context.addPath(CGPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), cornerWidth: r.height / 2, cornerHeight: r.height / 2, transform: nil))
      context.strokePath()
    } else if part.appearance == .tintedTag {
      let base = part.tagTint ?? NSColor.secondaryLabelColor
      base.withAlphaComponent(LabelAppearance.opacity(dark: style.scheme)).setFill()
      context.addPath(CGPath(roundedRect: r, cornerWidth: 5, cornerHeight: 5, transform: nil))
      context.fillPath()
    }
    if let glyph = part.priorityGlyph {
      let side = min(TaskRowMetrics.priorityGlyph, max(0, min(r.width, r.height)))
      let box = CGRect(x: r.midX - side / 2, y: r.midY - side / 2, width: side, height: side)
      context.saveGState()
      context.setFillColor((part.glyphTint ?? .secondaryLabelColor).cgColor)
      context.addPath(glyph.path(in: box))
      context.fillPath()
      context.restoreGState()
      return
    }
    var area = part.appearance == .tintedTag ? r.insetBy(dx: 6, dy: 0) : r
    if let image = part.icon {
      let length = image.alignmentRect.width
      let pad: CGFloat = part.appearance == .capsule ? 6 : 0
      let start = (part.label == nil || part.centered) ? (r.width - length) / 2 : pad
      let x = style.rtl ? r.maxX - start - length : r.minX + start
      let box = CGRect(x: x - image.alignmentRect.minX, y: r.midY - image.size.height / 2,
        width: image.size.width, height: image.size.height)
      image.draw(in: box, from: .zero, operation: .sourceOver, fraction: part.alpha, respectFlipped: true, hints: nil)
      let extra = start + length + part.iconGap
      area.origin.x += style.rtl ? pad : extra
      area.size.width = max(0, r.width - extra - pad)
    }
    if let label = part.label, area.width > 0 {
      let size = label.size()
      let x: CGFloat
      if part.centered {
        x = r.midX - size.width / 2
      } else {
        x = style.rtl ? max(area.minX, area.maxX - size.width) : area.minX
      }
      let y = ((area.midY - size.height / 2) * style.scale).rounded() / style.scale
      if part.target == .title && !closed && size.width > area.width {
        let font = label.attribute(.font, at: 0, effectiveRange: nil) as! NSFont
        let token = NSAttributedString(string: "…", attributes: label.attributes(at: 0, effectiveRange: nil))
        if let line = CTLineCreateTruncatedLine(CTLineCreateWithAttributedString(label), area.width,
          .end, CTLineCreateWithAttributedString(token)) {
          context.clip(to: area)
          context.translateBy(x: x, y: ((area.midY + (font.ascender + font.descender) / 2) * style.scale).rounded() / style.scale)
          context.scaleBy(x: 1, y: -1)
          context.textMatrix = .identity
          context.textPosition = .zero
          CTLineDraw(line, context)
        }
      } else {
        label.draw(with: CGRect(x: x, y: y, width: area.width, height: ceil(size.height)),
          options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
      }
    }
  }

  // MARK: Pointer and keyboard

  private func containsRow(_ point: CGPoint) -> Bool {
    guard style?.interactive == true, visibleRect.contains(point) else { return false }
    if selected { return selectionPath(rowHighlightRect).contains(point) }
    return InteractionRegion(rect: rowHighlightRect, radius: 7).contains(point)
  }

  func acceptsPointer(_ point: CGPoint) -> Bool {
    containsRow(convert(point, from: nil)) && !isHiddenOrHasHiddenAncestor
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    guard containsRow(convert(point, from: superview)) else { return nil }
    return super.hitTest(point)
  }

  private func target(at point: CGPoint) -> Target? {
    guard containsRow(point) else { return nil }
    for part in parts where frame(part).contains(point) {
      let r = frame(part)
      if part.target == .select && !part.enabled { continue }
      if part.appearance == .capsule
        && !InteractionRegion(rect: r, radius: 12).contains(point) { continue }
      if part.target == .complete {
        let hit = CGRect(x: r.midX - 10, y: r.midY - 10, width: 20, height: 20)
        if !InteractionRegion(rect: hit, radius: 10).contains(point) { continue }
      }
      return part.target
    }
    return .background
  }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func resetCursorRects() {
    guard window?.interaction.permits(.cursor, self) == true, editsTitle(NSEvent.modifierFlags),
      let frame = frame(for: .title) else { return }
    addCursorRect(frame.intersection(rowHighlightRect), cursor: .iBeam)
  }

  func editsTitle(_ flags: NSEvent.ModifierFlags) -> Bool {
    sidebarOwner == nil && !selecting && slot?.trashed == false && style?.interactive == true && field == nil
      && flags.intersection([.shift, .command, .control]).isEmpty
  }

  private func refreshHover() {
    if controlsSeparated && canSeparateControls && !needsDisplay && layer?.superlayer != nil {
      updateControls()
    } else {
      needsDisplay = true
    }
  }

  func movePointer(to point: CGPoint) {
    guard acceptsPointer(point) else { clearHover(); return }
    let entered = !hovered
    if entered { hovered = true; updateLeading(redraw: false) }
    let local = convert(point, from: nil)
    var next = target(at: local)
    // Keep the larger click target, but exclude its padding and corners from hover.
    if next == .subtaskDisclosure, let rect = frame(for: .subtaskDisclosure),
      !NSBezierPath(roundedRect: rect.insetBy(dx: 0, dy: 2), xRadius: 8, yRadius: 8).contains(local) {
      next = .background
    }
    if next == .title && field == nil {
      (editsTitle(NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags) ? NSCursor.iBeam : .arrow).set()
    }
    if next == hot {
      if entered { refreshHover() }
      return
    }
    let previous = hot
    clearTip()
    hot = next
    if previous == .complete || next == .complete {
      updateLeading(redraw: false)
    }
    refreshHover()
    guard let part = parts.first(where: { $0.target == next }), let hint = part.hint,
      !(selecting && next == .title), window != nil else { return }
    var tip = HaruTooltipContent(title: hint)
    if let w = model, let row = slot {
      switch part.target {
      case .property(let key):
        if key == .blocked {
          tip.description = w.blockedTooltipDetail(for: row)
        } else if let preview = w.propertyPreview(key, for: row) {
          tip = preview
        } else if key == .priority {
          tip.title = String(localized: "Change priority: \(part.detail ?? hint)")
        } else if key != .blocked && key != .status && key != .created {
          tip.description = part.detail
        }
      case .select, .complete, .subtaskDisclosure, .reference: return
      case .parentContext:
        if let id = w.displayedParentID(of: row), let parent = w.item(UUID(uuidString: id)) {
          tip.description = [w.stage(parent).name, w.propertyRecord(parent.collectionID)?.name]
            .compactMap { $0 }.joined(separator: " · ")
        }
      case .reminder:
        tip.title = String(localized: "Reminder")
        tip.description = row.reminder?.formatted(date: .complete, time: .shortened)
      case .label:
        tip = w.propertyPreview(.labels, for: row) ?? tip
      default: break
      }
    }
    switch part.target {
    case .property(.priority): tip.shortcut = .init("P")
    case .label, .property(.labels): tip.shortcut = .init("L")
    case .property(.status): tip.shortcut = .init("S")
    case .property(.date): tip.shortcut = .init("D")
    case .reminder: tip.shortcut = .init("H", modifiers: ["⇧"])
    default: break
    }
    tip.preferredPlacement = .top
    _ = haruRequestTooltip(id: tipID, content: tip, in: frame(part))
  }

  private func clearTip() {
    hot = nil
    haruExitTooltip(id: tipID)
  }

  func clearHover() {
    clearTip()
    if hovered { hovered = false; updateLeading(redraw: false); refreshHover() }
  }

  override func mouseDown(with event: NSEvent) {
    if event.modifierFlags.contains(.control) { rightMouseDown(with: event); return }
    guard let policy = window?.interaction, policy.permits(.activate, self),
      let target = target(at: convert(event.locationInWindow, from: nil)) else { return }
    focus = nil
    policy.capture(self) { [weak self] in
      guard let self, self.pressed != nil else { return }
      self.pressed = nil
      self.needsDisplay = true
    }
    pressed = target
    if pressed == .complete, let layer {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      updateCompletionControl(on: layer)
      CATransaction.commit()
    } else {
      needsDisplay = true
    }
  }

  override func mouseDragged(with event: NSEvent) {
    let next = target(at: convert(event.locationInWindow, from: nil))
    if next != pressed {
      let wasComplete = pressed == .complete
      pressed = nil
      if wasComplete, let layer {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updateCompletionControl(on: layer)
        CATransaction.commit()
      } else {
        needsDisplay = true
      }
    }
  }

  override func mouseUp(with event: NSEvent) {
    let previousPressed = pressed
    let point = convert(event.locationInWindow, from: nil)
    let matched = previousPressed != nil && target(at: point) == previousPressed
    pressed = nil
    window?.interaction.releasePress(self)
    if matched, let target = previousPressed {
      activate(target, modifiers: event.modifierFlags, at: point)
    }
    if previousPressed == .complete, let layer {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      updateCompletionControl(on: layer)
      CATransaction.commit()
    } else {
      needsDisplay = true
    }
  }

  private func activate(_ target: Target, modifiers: NSEvent.ModifierFlags = [], at point: CGPoint? = nil) {
    haruDismissTooltips(reason: .activated)
    guard window?.interaction.permits(.activate, self) != false, let w = model, let row = slot, style.interactive else { return }
    switch target {
    case .select:
      if w.selecting || selected || hovered || w.highlighted == row.id || focus != nil {
        w.toggleSelection(row.id, in: w.visible)
      } else { open(modifiers) }
    case .complete:
      let w = sidebarOwner ?? w
      switch w.statePresentation(for: row).interaction {
      case .toggleCompletion:
        w.toggle(row)
      case .selectWorkflowStatus:
        guard !w.selecting, !Privacy.shared.locked, let rect = frame(for: .complete) else { return }
        present(BoardCommands(w: w, row: row).editor(.status), .complete, rect)
      }
    case .focus: w.requestFocus()
    case .restore: w.trash(row)
    case .subtaskDisclosure:
      guard let part = parts.first(where: { $0.target == .subtaskDisclosure }),
        let state = part.disclosure else { return }
      if flatView || !state.interactive {
        open(modifiers)
      } else {
        w.toggleFold(row.id)
      }
    case .title:
      if sidebarOwner != nil { open(modifiers); return }
      if !modifiers.intersection([.shift, .command]).isEmpty { w.choose(row.id, in: w.visible) }
      else if w.selecting { w.toggleSelection(row.id, in: w.visible) }
      else { rename(at: point) }
    case .label:
      guard !w.selecting, !Privacy.shared.locked, let rect = frame(for: target) else { return }
      present(BoardCommands(w: w, row: row).editor(.labels), target, rect)
    case .reminder:
      if !w.selecting && !Privacy.shared.locked { w.present(.reminder, [row]) }
    case .recurrence:
      if !w.selecting && !Privacy.shared.locked { w.repeatTask = row }
    case .property(.created), .detail: return
    case .property(.blocked):
      guard let part = parts.first(where: { $0.target == target }) else { open(modifiers); return }
      guard !w.selecting, !Privacy.shared.locked else { open(modifiers); return }
      guard let condition = w.availability(for: row) else { return }
      let reason = w.plan.availabilityReasons?[row.id.uuidString]
      var actions = [BoardAction]()
      func link(_ id: String) {
        guard let other = w.item(UUID(uuidString: id)) else { return }
        actions.append(BoardAction(other.name, "arrow.right.circle") { w.jump(other) })
      }
      switch condition {
      case .blocked:
        for id in reason?.blockers ?? [] { link(id) }
        actions.append(BoardAction(String(localized: "Manage dependencies…"), "hand.raised") {
          w.present(.require, [row])
        })
      case .deferred:
        if let id = reason?.predecessor { link(id) }
      case .waiting:
        actions.append(BoardAction(String(localized: "Clear waiting"), "hourglass") {
          w.update(row.id) { $0.waiting = nil }
        })
      case .someday:
        actions.append(BoardAction(String(localized: "Clear Someday"), "circle.dashed") {
          w.update(row.id) { $0.someday = nil }
        })
      }
      let header = condition == .deferred ? String(localized: "Complete this task first") : condition.title
      present(BoardPanel(actions: actions, width: 240, header: header), target, frame(part))
    case .property(let rank):
      guard let part = parts.first(where: { $0.target == target }) else { open(modifiers); return }
      guard part.enabled, part.interaction == .propertyEditor else { return }
      guard !w.selecting, !Privacy.shared.locked else { return }
      let commands = BoardCommands(w: sidebarOwner ?? w, row: row)
      present(commands.editor(rank), target, frame(part))
    default: open(modifiers)
    }
  }

  private func open(_ modifiers: NSEvent.ModifierFlags = []) {
    guard let w = model, let row = slot else { return }
    if let owner = sidebarOwner {
      if w.selecting || !modifiers.intersection([.shift, .command]).isEmpty {
        w.toggleSelection(row.id, in: w.visible)
      } else {
        owner.endSelection()
        owner.selected = row.id
      }
      return
    }
    if !modifiers.intersection([.shift, .command]).isEmpty { w.choose(row.id, in: w.visible); return }
    if w.selecting { w.endSelection() }
    w.editingRowID = nil
    w.highlighted = nil
    w.selected = row.id
  }

  private var controls: [Target] {
    parts.filter {
      ($0.enabled || $0.interaction == .selection) && $0.interaction != .informational
        && !(selecting && $0.appearance == .capsule)
    }.map(\.target)
  }
  override var acceptsFirstResponder: Bool {
    NSApp.isFullKeyboardAccessEnabled && style?.interactive == true && NSApp.currentEvent?.type != .leftMouseDown
  }
  override func becomeFirstResponder() -> Bool {
    focus = NSApp.currentEvent?.modifierFlags.contains(.shift) == true ? controls.last : controls.first
    updateLeading()
    return true
  }
  override func resignFirstResponder() -> Bool { focus = nil; updateLeading(); return true }
  override func keyDown(with event: NSEvent) {
    if let focus, let i = controls.firstIndex(of: focus) {
      if event.keyCode == 49 || event.keyCode == 36 { activate(focus); return }
      if event.keyCode == 48 {
        let next = i + (event.modifierFlags.contains(.shift) ? -1 : 1)
        if controls.indices.contains(next) {
          self.focus = controls[next]
          if let rect = frame(for: controls[next]) { scrollToVisible(rect) }
          needsDisplay = true
          return
        }
      }
    }
    super.keyDown(with: event)
  }

  // MARK: Inline rename

  private func rename(at clickPoint: CGPoint? = nil) {
    guard let w = model, let row = slot, !row.trashed, !w.selecting else { return }
    window?.makeFirstResponder(nil)
    w.beginCellRename(row.id)
    state = TaskCellState(w, row)
    renameStarted?(row.id)
    rebuild()
    startField(row, at: clickPoint)
  }

  private func startField(_ row: Todo, at clickPoint: CGPoint? = nil) {
    guard field == nil, let rect = frame(for: .title) else { return }
    let editor = NSTextField(string: row.title)
    editor.isBordered = false
    editor.drawsBackground = false
    editor.backgroundColor = .clear
    editor.font = .systemFont(ofSize: 14)
    editor.textColor = closed ? .secondaryLabelColor : .labelColor
    editor.placeholderString = String(localized: "Task title")
    editor.usesSingleLineMode = true
    editor.cell?.isScrollable = true
    editor.focusRingType = .none
    editor.delegate = self
    access = nil
    field = editor
    editor.frame = rect.insetBy(dx: -2, dy: 0)
    addSubview(editor)
    needsDisplay = true
    DispatchQueue.main.async { [weak self, weak editor] in
      guard let self, let editor, self.field === editor, self.model?.editingRowID == self.task else { return }
      self.window?.makeFirstResponder(editor)
      // NSTextField uses the window's shared field editor. Keep that editor
      // transparent too, so the row's own background remains visible while
      // the title is being renamed.
      if let textView = editor.currentEditor() as? NSTextView {
        textView.drawsBackground = false
        if let clickPoint {
          if let container = textView.textContainer {
            textView.layoutManager?.ensureLayout(for: container)
          }
          let pointInEditor = textView.convert(clickPoint, from: self)
          let index = textView.characterIndexForInsertion(at: pointInEditor)
          textView.setSelectedRange(NSRange(location: index, length: 0))
        }
      }
    }
  }

  override func layout() {
    super.layout()
    if let field, let rect = frame(for: .title)?.insetBy(dx: -2, dy: 0), field.frame != rect { field.frame = rect }
    // `.onSetNeedsDisplay` does not invalidate `layer.contents` on bounds-size
    // changes; force a redraw whenever our backing dimensions change.
    if bounds.size != lastBackingSize {
      needsDisplay = true
    }
  }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
    if commandSelector == #selector(NSResponder.cancelOperation(_:)) { finishEditing(commit: false); return true }
    if commandSelector == #selector(NSResponder.insertNewline(_:)) { finishEditing(commit: true); return true }
    return false
  }

  func controlTextDidEndEditing(_ obj: Notification) {
    if obj.object as? NSTextField === field { finishEditing(commit: true) }
  }

  private func finishEditing(commit: Bool) {
    guard let editor = field else { return }
    field = nil
    let value = (editor.currentEditor()?.string ?? editor.stringValue).trimmingCharacters(in: .whitespacesAndNewlines)
    editor.delegate = nil
    editor.abortEditing()
    editor.removeFromSuperview()
    guard let w = model, let row = slot, w.editingRowID == row.id else { return }
    w.editingRowID = nil
    if w.highlighted == row.id { w.highlighted = nil }
    if commit, !value.isEmpty, value != row.title { w.update(row.id) { $0.title = value } }
    state = TaskCellState(w, row)
    rebuild()
  }


  override func rightMouseDown(with event: NSEvent) {
    guard acceptsPointer(event.locationInWindow), window?.interaction.permits(.activate, self) == true else { return }
    showMenu(at: convert(event.locationInWindow, from: nil))
  }

  private func showMenu(at point: CGPoint) {
    guard sidebarOwner == nil, let w = model, let row = slot, window != nil else { return }
    guard style.interactive, !Privacy.shared.locked else { return }
    clearHover()
    dismissPanel()
    let targets = w.selecting && selected ? w.selectedTasks() : [row]
    let selection = BoardAction(selected ? "Deselect" : "Select", "checkmark.square") {
      w.toggleSelection(row.id, in: w.visible)
    }
    var actions = BoardCommands(w: w, row: row, targets: targets).menu(up: nil, down: nil,
      rename: { [weak self] in self?.rename() }, selection: selection)
    if !row.trashed && targets.count == 1 {
      let hasKids = w.hasChildren(row.id)
      var add = BoardAction(String(localized: "Add subtask"), "plus.circle",
        enabled: w.canAddSubtask(to: row.id)) { w.beginInlineSubtask(for: row) }
      if !add.enabled { add.disabledReason = TaskList.taskDepthHint }
      var extras = [add]
      if hasKids && !flatView {
        let collapsed = w.effectiveFolded.contains(row.id)
        extras.append(BoardAction(
          collapsed ? String(localized: "Expand subtasks") : String(localized: "Collapse subtasks"),
          collapsed ? "chevron.down" : "chevron.right"
        ) { w.toggleFold(row.id) })
        extras.append(BoardAction(String(localized: "Expand all subtasks"), "chevron.down.2") {
          w.expandSubtree(of: row.id)
        })
        extras.append(BoardAction(String(localized: "Collapse all subtasks"), "chevron.up.2") {
          w.collapseSubtree(of: row.id)
        })
      }
      if hasKids {
        extras.append(BoardAction(String(localized: "Select subtree"), "checklist") {
          w.selectSubtree(of: [row])
        })
      }
      actions.insert(contentsOf: extras, at: 1)
    }
    let commands = BoardCommands(w: w, row: row, targets: targets)
    menuGeneration &+= 1
    let generation = menuGeneration
    menuPanel = BoardPanel.presentContextMenu(actions, at: point, in: self,
      edit: { [weak self] key in
        let editor = commands.editor(key)
        self?.menuPanel = editor
        return editor
      },
      onClose: { [weak self] in
        guard let self, self.menuGeneration == generation else { return }
        self.menuPanel = nil
        self.refreshHover()
      })
  }

  private func present(_ next: BoardPanel, _ target: Target, _ rect: CGRect) {
    dismissPanel()
    panel = next
    panelTarget = target
    next.closed = { [weak self, weak next] in
      guard let self, self.panel === next else { return }
      self.panel = nil
      self.panelTarget = nil
      self.refreshHover()
    }
    refreshHover()
    next.show(from: self, rect: rect)
  }

  private func dismissMenu() {
    menuGeneration &+= 1
    menuPanel?.close()
    menuPanel = nil
  }

  private func dismissPanel() {
    panel?.close()
    dismissMenu()
  }

  private final class CellAction: NSAccessibilityElement {
    var action: (() -> Void)?
    var menu: (() -> Void)?
    override func accessibilityPerformPress() -> Bool {
      guard let action else { return false }
      action()
      return true
    }
    override func accessibilityPerformShowMenu() -> Bool {
      guard let menu else { return false }
      menu()
      return true
    }
  }

  override func accessibilityChildren() -> [Any]? {
    if let access { return access }
    var elements = [CellAction]()
    for part in parts {
      if part.target == .title && field != nil { continue }
      let element = CellAction()
      element.setAccessibilityParent(self)
      let role: NSAccessibility.Role = switch part.target {
      case .select: .checkBox
      case .subtaskDisclosure: flatView ? .button : .disclosureTriangle
      default: part.interaction == .informational ? .staticText : .button
      }
      element.setAccessibilityRole(role)
      element.setAccessibilityLabel(part.name)
      if part.target == .title && !overflowProperties.isEmpty {
        let summary = overflowProperties.map { chip in
          if chip.id == .labels { return chip.title + " (\(slot?.tagIDs?.count ?? 0))" }
          return [chip.title, chip.value].compactMap { $0 }.joined(separator: " ")
        }
        element.setAccessibilityHelp(summary.joined(separator: ", "))
      }
      if let state = part.disclosure, state.interactive, part.target == .subtaskDisclosure {
        element.setAccessibilityValue(state.expanded ? "Expanded" : "Collapsed")
        element.setAccessibilityExpanded(state.expanded)
      } else {
        element.setAccessibilityValue(part.detail ?? "")
      }
      element.setAccessibilityFrameInParentSpace(frame(part))
      let enabled = style.interactive && (part.target == .select || part.enabled)
        && !(part.appearance == .capsule && (selecting || Privacy.shared.locked))
      element.setAccessibilityEnabled(enabled)
      let target = part.target
      if enabled && part.interaction != .informational {
        element.action = { [weak self, id = task] in
          if self?.task == id { self?.activate(target) }
        }
      }
      element.menu = { [weak self, id = task] in
        if let self, self.task == id {
          let center = self.frame(part)
          self.showMenu(at: CGPoint(x: center.midX, y: center.midY))
        }
      }
      elements.append(element)
    }
    if let field { return (elements as [Any]) + [field] }
    access = elements
    return elements
  }

  // MARK: Drag source and destination presentation

  private var dragScope: DropPresentationID? {
    guard let window, let model else { return nil }
    return DropPresentationID(windowID: window.windowNumber,
      paneID: ObjectIdentifier(model), surface: "list")
  }

  private var rowHighlightRect: CGRect {
    let inset = TaskLeadingLayout(showsPriority: properties.contains(.priority), compact: sidebarOwner != nil).rowHighlightInset
    return CGRect(x: inset, y: 0, width: max(0, width - inset * 2), height: contentHeight)
  }

  private func taskVisualRect(depth: Int, y: CGFloat, height: CGFloat) -> CGRect {
    var rect = TaskLeadingLayout(showsPriority: properties.contains(.priority), compact: sidebarOwner != nil)
      .visualRect(depth: depth, width: width, y: y, height: height)
    if style.rtl { rect.origin.x = width - rect.maxX }
    return rect
  }

  private func snapshotContentRect() -> CGRect {
    let depth = flatView ? 0 : TaskRowMetrics.clampedDepth(state?.depth ?? 0)
    return taskVisualRect(depth: depth, y: 0, height: contentHeight)
  }

  #if HARU_BENCH
  func benchmarkPreview() -> NSImage? { slot.map(listPreviewImage) }
  #endif

  private func listPreviewImage(_ row: Todo) -> NSImage {
    // Snapshot the task's visual bounds (and any contiguous expanded children
    // in outline view) so pickup, placeholder and settlement share one geometry.
    if let bundle = subtreeDragProvider?(self, dragRows) {
      pendingSubtreeDrag = bundle
      return bundle.preview
    }
    pendingSubtreeDrag = nil
    let rect = snapshotContentRect()
    if let image = NativeDragPreview.snapshot(of: self, rect: rect, padding: 10, cornerRadius: 7,
      surface: HaruColors.surfaceBase,
      outline: NSColor.labelColor.withAlphaComponent(0.08), shadow: true) {
      return image
    }
    return boardPreview(row)
  }

  private var dragRows: [Todo] {
    guard let model, let slot else { return [] }
    if selecting && selected {
      return normalizeTaskSelection(model.selectedTasks(), all: model.tasksByID)
    }
    return [slot]
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    disclosureVisual = nil
    completionVisual = nil
    needsDisplay = true
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    lastBackingSize = .zero
    needsDisplay = true
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard window != nil else { return }
    needsDisplay = true
    startTimer()
    MacDragController.shared.register(.init(view: self, direct: true,
      isEnabled: { [weak self] in self?.field == nil && self?.style?.interactive == true },
      payload: { [weak self] in self?.dragRows.map(\.referenceText).joined(separator: "\n") ?? "" },
      nativePreview: { [weak self] in
        guard let self, let row = self.slot else { return NSImage() }
        return self.listPreviewImage(row)
      },
      sourceContentRect: { [weak self] in
        guard let self else { return nil }
        return self.pendingSubtreeDrag?.contentRect ?? self.snapshotContentRect()
      },
      onBegin: { [weak self] in
        guard let self else { return }
        self.pressed = nil
        let bundle = self.pendingSubtreeDrag
        self.pendingSubtreeDrag = nil
        let rect = bundle?.contentRect ?? self.snapshotContentRect()
        DragSessionCoordinator.shared.beginTaskDrag(
          ids: self.dragRows.map(\.id),
          itemHeight: rect.height,
          itemWidth: rect.width,
          sourceKind: .listRow,
          sourceScope: self.dragScope,
          carriedDescendantIDs: bundle?.carriedDescendantIDs ?? [],
          draggedSubtreeDepth: bundle?.maxRelativeDepth ?? 0
        )
      }, onEnd: { DragSessionCoordinator.shared.endDrag(committed: $0) }), for: self)
  }

  private func resetInteraction() {
    window?.existingInteraction?.releasePress(self)
    MacDragController.shared.invalidatePress(for: self)
    dismissPanel()
    finishEditing(commit: true)
    hideDisclosure()
    hideCompletionLayer()
    timer?.invalidate()
    timer = nil
    pressed = nil
    focus = nil
    hovered = false
    pendingSubtreeDrag = nil
    haruInvalidateTooltip(id: tipID)
    clearTip()
    access = nil
  }

  override func viewWillMove(toWindow next: NSWindow?) {
    if let window, window !== next {
      hoverFill?.removeFromSuperlayer()
      hoverFill = nil
      layer?.contents = nil
      lastBackingSize = .zero
      controlsSeparated = false
      for control in controlLayers { control.removeFromSuperlayer() }
      controlLayers.removeAll()
      disclosureLayer?.removeFromSuperlayer()
      disclosureLayer = nil
      disclosureCountLayer = nil
      disclosureFillLayer = nil
      disclosureChevronLayer = nil
      disclosureVisual = nil
      completionLayer?.removeFromSuperlayer()
      completionLayer = nil
      completionFillLayer = nil
      completionRingLayer = nil
      completionCheckLayer = nil
      completionSymbolLayer = nil
      completionVisual = nil
      needsDisplay = true
      MacDragController.shared.unregister(for: self)
      resetInteraction()
    }
    super.viewWillMove(toWindow: next)
  }
}

@MainActor func taskDropValues(_ sender: NSDraggingInfo) -> [String] {
  if let local = DragSessionCoordinator.shared.localPayload { return [local] }
  return sender.draggingPasteboard.pasteboardItems?.compactMap {
    $0.string(forType: .string) ?? $0.string(forType: .URL) ?? $0.string(forType: .init("public.plain-text"))
  } ?? []
}

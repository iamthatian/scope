import AppKit
import Combine

// The cell never swaps its view hierarchy on pointer entry. Each part has
// one frame shared by drawing, mouse tracking, keyboard navigation and AX.
@MainActor final class AppKitTaskCell: NSTableCellView, NSTextFieldDelegate, NSPopoverDelegate {
  override var isFlipped: Bool { true }
  var renameStarted: ((UUID) -> Void)?
  var heightChanged: ((AppKitTaskCell, CGFloat) -> Void)?
  let presentation = TaskHoverPresentation()
  private(set) var state: TaskCellState?
  private(set) var guide = OutlineGuide.root
  private var compactSubtasks = false
  private var flatView = false
  var task: UUID? { slot?.id }
  private weak var model: TaskList?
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
  private var panelTarget: Target?
  private var timer: Timer?
  private var dragged = false
  private var gap: (before: Bool, indent: Int, nested: Bool)?
  private var excerpt: NSAttributedString?
  private var excerptFrame = CGRect.zero
  private var contentHeight: CGFloat = 34
  var measuredHeight: CGFloat { contentHeight + (gap == nil ? 0 : 32) }
  private var top: CGFloat { gap?.before == true ? 32 : 0 }
  private let tipID = UUID()
  private var parts = [Part]()
  private var access: [CellAction]?

  private enum Target: Hashable {
    case select, complete, title, fold, progress, parentContext, restore, background, reference, time, focus, reminder, recurrence
    case property(TaskLinePriority)
  }

  private struct Part {
    var target: Target
    var frame: CGRect
    var name: String
    var detail: String?
    var icon: NSImage?
    var label: NSAttributedString?
    var capsule = false
    var alpha: CGFloat = 1
    var actionable = true
    var hint: String?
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
    // Only chip strings recur frequently. Keep title and excerpt measurements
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
    let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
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

  func configure(_ w: TaskList, row: Todo, section: TaskSection, properties: Set<TaskPropertyKey>,
    compactSubtasks: Bool = false, flatView: Bool = false, guide: OutlineGuide = .root,
    width: CGFloat, artwork: Artwork, style: TaskCellStyle) {
    if task != row.id || model !== w {
      resetInteraction()
      presentation.nativeCell = nil
      presentation.preview = nil
    }
    if slot == nil {
      // Redraw a reused task independently of the full table backing store.
      wantsLayer = true
      layerContentsRedrawPolicy = .onSetNeedsDisplay
      registerForDraggedTypes([.string, .URL, .init("public.plain-text"), .init("public.text")])
      setAccessibilityElement(false)
    }
    self.model = w
    self.slot = row
    self.section = section
    self.properties = properties
    self.compactSubtasks = compactSubtasks
    self.flatView = flatView
    self.guide = flatView ? .root : guide
    self.width = width
    artwork.prepare(style)
    self.artwork = artwork
    self.style = style
    state = TaskCellState(w, row)
    presentation.nativeCell = self
    selecting = w.selecting
    selected = w.selection.contains(row.id)
    dragged = DragSessionCoordinator.shared.activeTaskIDSet.contains(row.id)
    if selecting { dismissPanel(); finishEditing(commit: true) }
    if w.editingRowID != row.id { finishEditing(commit: false) }
    rebuild()
    showProposal(DragSessionCoordinator.shared.proposal)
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
    if selecting != mode { window?.invalidateCursorRects(for: self) }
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
    guard let row = presentation.preview ?? slot else { return }
    let show = selecting || selected || hovered || state?.highlighted == true || focus != nil
    if let i = parts.firstIndex(where: { $0.target == .select }) {
      let title = selected ? String(localized: "Deselect") : String(localized: "Select")
      parts[i].name = title + " " + row.name
      parts[i].detail = selected ? String(localized: "Selected") : String(localized: "Not selected")
      parts[i].hint = title
      parts[i].actionable = show
      parts[i].icon = show ? icon(selected ? "checkmark.square.fill" : "square", TaskRowMetrics.selectionGlyph,
        selected ? boardColor(Kind.tasks.tint) : .secondaryLabelColor) : nil
      parts[i].alpha = selected ? 1 : NSColor.secondaryLabelColor.alphaComponent
    }
    if let i = parts.firstIndex(where: { $0.target == .complete }) {
      let tint = row.canceled != nil ? boardColor(HaruColors.secondaryTone(opacity: 0.7))
        : closed ? boardColor(Kind.tasks.tint).withAlphaComponent(0.85)
        : hovered ? boardColor(HaruColors.primaryTone(opacity: 0.6)) : boardColor(HaruColors.secondaryTone(opacity: 0.48))
      parts[i].icon = icon(row.breadcrumbSymbol, TaskRowMetrics.completionGlyph, tint)
    }
    access = nil
    if redraw { needsDisplay = true }
  }

  private func rebuild() {
    guard let w = model, let row = presentation.preview ?? slot else { return }
    let key = row.id.uuidString
    let depth = flatView ? 0 : TaskRowMetrics.clampedDepth(w.plan.depth[key] ?? guide.depth)
    let outlineX = TaskRowMetrics.outlineX(depth: depth)
    let identifier = properties.contains(.identifier) ? w.catalog.identifier(for: row, inList: true) : nil
    let children = w.plan.children?[key]
    let editing = w.editingRowID == row.id
    let isCollapsed = w.folded.contains(row.id)
    closed = row.completed != nil || row.canceled != nil
    parts.removeAll(keepingCapacity: true)
    func rect(_ x: CGFloat, _ width: CGFloat, _ height: CGFloat = 24) -> CGRect {
      CGRect(x: x, y: TaskRowMetrics.rowHeight / 2 - height / 2, width: max(0, width), height: height)
    }
    // 1. Permanent selection lane — independent of nesting depth.
    if !row.trashed {
      parts.append(Part(target: .select, frame: rect(TaskRowMetrics.rowLeading, TaskRowMetrics.selectionLane, 24), name: ""))
    }
    // 2. Permanent disclosure lane — reserved for leaf tasks so completion circles align.
    if !flatView && !row.trashed && !editing, let counts = children, counts.count == 2 {
      let chevron = icon(isCollapsed ? "chevron.right" : "chevron.down", TaskRowMetrics.disclosureGlyph, .secondaryLabelColor)
      let label = isCollapsed ? String(localized: "Expand subtasks of \(row.name)") : String(localized: "Collapse subtasks of \(row.name)")
      parts.append(Part(
        target: .fold,
        frame: rect(outlineX, TaskRowMetrics.disclosureLane, 24),
        name: label,
        detail: isCollapsed ? String(localized: "Collapsed") : String(localized: "Expanded"),
        icon: chevron,
        alpha: NSColor.secondaryLabelColor.alphaComponent,
        hint: isCollapsed ? String(localized: "Expand subtasks") : String(localized: "Collapse subtasks")
      ))
    }
    // 3. Permanent completion lane — aligned by depth.
    if !row.trashed {
      let action = closed ? String(localized: "Reopen") : String(localized: "Complete")
      let completionX = outlineX + TaskRowMetrics.disclosureLane
      parts.append(Part(
        target: .complete,
        frame: rect(completionX, TaskRowMetrics.completionLane, 24),
        name: action + " " + row.name,
        hint: action
      ))
    }
    var x = row.trashed
      ? (TaskRowMetrics.rowLeading + TaskRowMetrics.selectionLane + CGFloat(depth) * TaskRowMetrics.indentation)
      : TaskRowMetrics.titleX(depth: depth)
    if let identifier {
      let label = text(identifier, 10, digits: true)
      let size = ceilPixel(label.size().width)
      parts.append(Part(target: .reference, frame: rect(x, size), name: identifier, label: label, actionable: false))
      x += size + 8
    }

    var trailing = width - 24
    if !row.trashed, !properties.isEmpty {
      let available = width - (outlineX - TaskRowMetrics.outlineX(depth: 0)) - 48
      let leading: CGFloat = 190 + (identifier == nil ? 0 : 82) + (children == nil ? 0 : 42)
      let limit = max(0, min(available * 0.55, available - leading))
      let used = layoutProperties(w, row, depth: depth, limit: limit)
      if used > 0 { trailing -= used + 8 }
    }
    func suffix(_ target: Target, _ title: String, _ symbol: NSImage?, _ label: NSAttributedString?,
      hint: String? = nil, active: Bool = false) {
      let length = (symbol?.alignmentRect.width ?? 0) + ceilPixel(label?.size().width ?? 0)
        + (symbol != nil && label != nil ? 3 : 0)
      trailing -= length
      parts.append(Part(target: target, frame: rect(trailing, length), name: title, icon: symbol,
        label: label, actionable: active, hint: hint))
      trailing -= 8
    }
    if row.trashed {
      suffix(.restore, String(localized: "Restore"), nil,
        text(String(localized: "Restore"), 13, color: boardColor(Kind.tasks.tint)), active: true)
    } else {
      if row.recurrence != nil {
        suffix(.recurrence, String(localized: "Repeating"), icon("repeat", 10.5, .tertiaryLabelColor), nil,
          hint: String(localized: "Repeating"))
      }
      if row.reminder != nil {
        suffix(.reminder, String(localized: "Reminder"), icon("bell", 10.5, .tertiaryLabelColor), nil,
          hint: String(localized: "Reminder set"))
      }
      if let start = row.focusStart {
        let seconds = Int(abs(start.timeIntervalSinceNow))
        let value = seconds >= 3600 ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
          : String(format: "%d:%02d", seconds / 60, seconds % 60)
        suffix(.focus, value, icon("timer", 10, boardColor(Kind.tasks.tint)),
          text(value, 11.5, color: boardColor(Kind.tasks.tint), digits: true))
      }
      if w.isHistory, let date = row.completed ?? row.canceled {
        let value = date.formatted(date: .omitted, time: .shortened)
        suffix(.time, value, nil, text(value, 10, color: .tertiaryLabelColor, digits: true))
      }
    }
    var progress: Part?
    if !editing, properties.contains(.subtasks), let counts = children, counts.count == 2 {
      let label = text("\(counts[0])/\(counts[1])", 10.5, color: .tertiaryLabelColor, digits: true)
      let length = ceilPixel(label.size().width)
      let detail = String(localized: "\(counts[0]) of \(counts[1]) direct subtasks complete")
      progress = Part(
        target: .progress,
        frame: rect(0, length + 4, 20),
        name: detail,
        detail: detail,
        label: label,
        alpha: 1,
        actionable: !flatView,
        hint: detail
      )
    }
    // In flat views (Today, Upcoming, Search, or Flat All tasks), show lightweight
    // parent context inline next to the subtask title.
    var parentCtx: Part?
    if flatView && !editing && !row.trashed,
      let pid = row.parentID, let parentTask = w.item(UUID(uuidString: pid)) {
      let label = text("↳ " + parentTask.name, 11.5, color: .tertiaryLabelColor)
      let maxCtx: CGFloat = 140
      let length = min(maxCtx, ceilPixel(label.size().width))
      parentCtx = Part(
        target: .parentContext,
        frame: rect(0, length, 18),
        name: String(localized: "Subtask of \(parentTask.name)"),
        detail: parentTask.name,
        label: label,
        alpha: 1,
        actionable: false,
        hint: String(localized: "Parent: \(parentTask.name)")
      )
    }
    let title = text(row.name, 14, color: closed || row.title.isEmpty ? .secondaryLabelColor : .labelColor, strike: closed)
    let afterProgress = progress.map { $0.frame.width + 6 } ?? 0
    let afterParent = parentCtx.map { $0.frame.width + 8 } ?? 0
    let budget = trailing - x - (editing ? 0 : 12) - afterProgress - afterParent
    let length = editing ? max(0, budget) : min(max(0, budget), ceilPixel(title.size().width))
    parts.append(Part(target: .title, frame: rect(x, length, editing ? 17 : 18), name: row.name, label: title))
    var cursorX = x + length
    if var progress {
      progress.frame.origin.x = cursorX + 6
      cursorX = progress.frame.maxX
      parts.append(progress)
    }
    if var parentCtx, trailing - cursorX > 40 {
      parentCtx.frame.origin.x = cursorX + 8
      parentCtx.frame.size.width = min(parentCtx.frame.width, max(0, trailing - parentCtx.frame.origin.x - 8))
      if parentCtx.frame.width >= 24 { parts.append(parentCtx) }
    }
    if style.rtl {
      for i in parts.indices { parts[i].frame.origin.x = width - parts[i].frame.maxX }
    }
    parts.sort { style.rtl ? $0.frame.minX > $1.frame.minX : $0.frame.minX < $1.frame.minX }
    excerpt = nil
    if let (value, match) = w.searchPassage(row.id) {
      let label = NSMutableAttributedString(attributedString: text(value, 12))
      label.addAttributes([.font: NSFont.boldSystemFont(ofSize: 13), .foregroundColor: NSColor.labelColor], range: match)
      excerpt = label
    } else if !w.filter.titleOnly, !w.query.isEmpty, let match = Writing.occurrence(w.query, in: row.body) {
      excerpt = text(row.body.passage(around: match), 12)
    }
    contentHeight = TaskRowMetrics.rowHeight
    if let excerpt {
      let excerptX = TaskRowMetrics.titleX(depth: depth)
      let available = max(1, width - excerptX - 24)
      let size = excerpt.boundingRect(with: CGSize(width: available, height: 100),
        options: [.usesLineFragmentOrigin, .usesFontLeading])
      let height = min(32, ceilPixel(size.height))
      excerptFrame = CGRect(x: style.rtl ? 24 : excerptX, y: 33, width: available, height: height)
      contentHeight += height + 4
    }
    updateLeading()
    window?.invalidateCursorRects(for: self)
    needsLayout = true
  }

  private func layoutProperties(_ w: TaskList, _ row: Todo, depth: Int, limit: CGFloat) -> CGFloat {
    guard limit >= 24 else { return 0 }
    let source = BoardFields(w: w, row: row, properties: properties, columnStage: nil)
    let compactSubtask = compactSubtasks && depth > 0
    var candidates = [(TaskLinePriority, Part)]()
    func add(_ rank: TaskLinePriority, _ title: String, _ name: String?, _ value: String?,
      _ tint: NSColor, control: Bool = true, hint: String? = nil) {
      let size: CGFloat = control ? 12 : 10
      let image = name.flatMap { icon($0, size, tint) }
      let label = value.map { text($0, size, color: tint == .secondaryLabelColor || control ? .secondaryLabelColor : tint) }
      let labelWidth: CGFloat
      if control, let value, let cached = artwork.widths[value] {
        labelWidth = cached
      } else {
        labelWidth = ceilPixel(label?.size().width ?? 0)
        if control, let value {
          if artwork.widths.count >= 512 { artwork.widths.removeAll(keepingCapacity: true) }
          artwork.widths[value] = labelWidth
        }
      }
      let length = (image?.alignmentRect.width ?? 0) + labelWidth
        + (image != nil && label != nil ? (control ? 4 : 8) : 0) + (control ? 12 : 0)
      let width = min(140, max(control ? 24 : 0, ceilPixel(length)))
      let part = Part(target: .property(rank), frame: CGRect(x: 0, y: 5, width: width, height: 24),
        name: title, detail: value, icon: image, label: label, capsule: control,
        alpha: tint == .secondaryLabelColor ? NSColor.secondaryLabelColor.alphaComponent : 1,
        actionable: control, hint: control ? title : hint)
      // An unset flag yields first when space is tight but opens the same editor.
      let fit: TaskLinePriority = rank == .priority && value == nil ? .secondary : rank
      candidates.append((fit, part))
    }
    let parentTask = compactSubtask
      ? row.parentID.flatMap(UUID.init(uuidString:)).flatMap { w.item($0) }
      : nil
    for chip in source.chips(showEmpty: false) {
      if compactSubtask {
        // Reduce repeated default metadata in expanded subtasks while preserving
        // all populated or non-default properties (and respecting explicit settings).
        if chip.id == .priority && chip.value == nil { continue }
        if chip.id == .status {
          let s = source.stage
          if s.id == "ready" || s.id == "todo" || (row.status == nil && s.category == "ready") { continue }
        }
        if chip.id == .project, let parentTask, row.collectionID == parentTask.collectionID {
          continue
        }
      }
      add(chip.id, chip.title, chip.icon, chip.value ?? (chip.iconOnlyWhenEmpty ? nil : chip.title), chip.tint)
    }
    if properties.contains(.blocked), !closed, w.plan.blocked.contains(row.id) {
      add(.blocked, String(localized: "Blocked"), "lock.fill", String(localized: "Blocked"), boardColor(HaruColors.statusWaiting), control: false)
    }
    if !flatView && properties.contains(.parent), let id = row.parentID, let name = w.item(UUID(uuidString: id))?.name {
      add(.parent, name, "arrow.turn.down.right", name, .secondaryLabelColor, control: false)
    }
    if properties.contains(.created), let date = row.created {
      let short = Calendar.current.isDate(date, equalTo: .now, toGranularity: .year)
      let day = short ? date.formatted(.dateTime.month().day()) : date.formatted(date: .abbreviated, time: .omitted)
      let title = String(localized: "Created \(day)")
      add(.created, title, nil, title, .secondaryLabelColor, control: false, hint: date.formatted(date: .long, time: .shortened))
    }
    if !compactSubtask && source.hasEmptyProperties { add(.add, String(localized: "Add property"), "plus", nil, .secondaryLabelColor) }
    let spacing = TaskRowMetrics.propertySpacing
    var remaining = limit
    var keep = Set<TaskLinePriority>()
    for (rank, part) in candidates.sorted(by: { $0.0.rawValue > $1.0.rawValue }) {
      let next = part.frame.width + (keep.isEmpty ? 0 : spacing)
      if next <= remaining { remaining -= next; keep.insert(rank) }
    }
    let used = limit - remaining
    guard used > 0 else { return 0 }
    var x = width - 24 - used
    for (rank, part) in candidates where keep.contains(rank) {
      var placed = part
      placed.frame.origin.x = x
      parts.append(placed)
      x += part.frame.width + spacing
    }
    return used
  }

  // MARK: Drawing

  private func frame(_ part: Part) -> CGRect { part.frame.offsetBy(dx: 0, dy: top) }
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
  private var canSeparateControls: Bool {
    !closed && !dragged && focus == nil && pressed == nil &&
      panelTarget == nil && gap == nil && field == nil && presentation.preview == nil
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
      // The table extends beneath a floating inspector. Match the painter's
      // content width so the hover tint stops at the same edge as selection.
      let area = CGRect(x: 14, y: top, width: max(0, width - 28), height: contentHeight)
      fill.frame = layer.convert(area, to: parent)
      if fill.superlayer !== parent { parent.insertSublayer(fill, below: layer) }
      hoverFill = fill
    } else {
      hoverFill?.removeFromSuperlayer()
      hoverFill = nil
    }
    var used = 0
    if controlsSeparated {
      for part in parts where part.capsule || part.target == .select || part.target == .complete {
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
        if part.capsule && !selecting && part.target == hot {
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
  }

  override func updateLayer() {
    guard let style else { return }
    controlsSeparated = canSeparateControls && (!hovered || layer?.superlayer != nil)
    var paintedWidth: CGFloat?
    if controlsSeparated, !selected, state?.highlighted != true, excerpt == nil,
      !style.rtl, bounds.minX == 0 {
      // Parts are in reading order. Include symbol overhang and any trailing
      // reminder, timer or disclosure. The capsule layers keep full hit areas.
      if let last = parts.last(where: { !$0.capsule && $0.target != .select }) {
        paintedWidth = max(ceil(last.frame.maxX + 12), ceil(TaskRowMetrics.titleX(depth: guide.depth)))
      }
    }
    if !updateTaskBacking(scale: style.scale, paintedWidth: paintedWidth, paint: {
      render(bounds, excludingControls: controlsSeparated)
    }) { controlsSeparated = false }
    updateControls()
  }

  override func draw(_ dirtyRect: NSRect) { render(dirtyRect) }

  private func drawGuides(in context: CGContext, dirtyRect: NSRect) {
    guard !flatView else { return }
    let depth = TaskRowMetrics.clampedDepth(guide.depth)
    guard depth > 0, guide.visibleMask != 0 else { return }
    let pixel = 1 / style.scale
    let alpha: CGFloat = style.scheme ? 0.14 : 0.13
    NSColor.labelColor.withAlphaComponent(alpha).setFill()
    for level in 0..<depth {
      let bit = UInt64(1) << level
      guard (guide.visibleMask & bit) != 0 else { continue }
      let continues = (guide.continuationMask & bit) != 0
      let rawX = style.rtl ? width - TaskRowMetrics.guideX(level: level) : TaskRowMetrics.guideX(level: level)
      let x = (rawX * style.scale).rounded(.down) / style.scale
      let endY: CGFloat = continues ? measuredHeight : (top + contentHeight - 6)
      let line = CGRect(x: x, y: 0, width: pixel, height: max(0, endY))
      if dirtyRect.intersects(line) {
        context.fill(line)
      }
    }
  }

  private func render(_ dirtyRect: NSRect, excludingControls: Bool = false) {
    guard style != nil, let context = NSGraphicsContext.current?.cgContext else { return }
    let rect = CGRect(x: TaskRowMetrics.rowHighlightInset, y: top,
      width: max(0, width - TaskRowMetrics.rowHighlightInset * 2), height: contentHeight)
    let path = selected ? selectionPath(rect) : CGPath(roundedRect: rect, cornerWidth: 7, cornerHeight: 7, transform: nil)
    let tint = boardColor(Kind.tasks.tint)
    let nested = gap?.nested == true
    if nested || selected || state?.highlighted == true || (hovered && !excludingControls) {
      let fill = nested || selected ? tint.withAlphaComponent(nested ? 0.08 : 0.10)
        : NSColor.labelColor.withAlphaComponent(state?.highlighted == true ? 0.045 : 0.03)
      fill.setFill()
      context.addPath(path)
      context.fillPath()
    }
    // Draw non-interactive hierarchy guides above selection/hover fill and behind row content.
    drawGuides(in: context, dirtyRect: dirtyRect)
    if let gap {
      if nested {
        tint.withAlphaComponent(0.42).setStroke()
        context.addPath(path)
        context.strokePath()
      }
      let x = TaskRowMetrics.outlineX(depth: gap.indent)
      let y: CGFloat = gap.before ? 2 : contentHeight + 2
      tint.setFill()
      NSBezierPath(roundedRect: CGRect(x: x, y: y + 5, width: 2.5, height: 18), xRadius: 1.5, yRadius: 1.5).fill()
      let radius = DragDropTuning.previewCornerRadius
      let shape = NSBezierPath(roundedRect: CGRect(x: x + 6.5, y: y, width: max(0, width - x - 22.5), height: 28),
        xRadius: radius, yRadius: radius)
      tint.withAlphaComponent(nested ? 0.11 : 0.075).setFill()
      shape.fill()
      tint.withAlphaComponent(0.35).setStroke()
      if nested { shape.setLineDash([3, 2], count: 2, phase: 0) }
      shape.stroke()
    }
    let opacity: CGFloat = dragged && presentation.preview == nil ? 0.32 : closed ? 0.56 : 1
    for part in parts where dirtyRect.intersects(frame(part)) {
      if excludingControls && (part.capsule || part.target == .select || part.target == .complete) { continue }
      if part.target == .title && field != nil { continue }
      let r = frame(part)
      let alpha = opacity
      context.saveGState()
      context.setAlpha(alpha)
      if part.capsule {
        if !selecting && (part.target == hot || part.target == panelTarget || part.target == pressed) {
          NSColor.labelColor.withAlphaComponent(0.09).setFill()
          NSBezierPath(roundedRect: r, xRadius: 12, yRadius: 12).fill()
        }
      }
      if focus == part.target && window?.firstResponder === self {
        NSGraphicsContext.saveGraphicsState()
        NSFocusRingPlacement.only.set()
        let radius: CGFloat = part.capsule ? 12 : 3
        NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill()
        NSGraphicsContext.restoreGraphicsState()
      }
      if part.capsule, let chip = chipImage(part) {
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
    if let excerpt {
      context.saveGState()
      context.setAlpha(opacity)
      excerpt.draw(with: excerptFrame.offsetBy(dx: 0, dy: top), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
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
    let key = Chip(image: part.icon, text: part.label?.string, width: size.width, height: size.height, alpha: part.alpha)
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
    if part.capsule {
      NSColor.labelColor.withAlphaComponent(0.12).setStroke()
      context.addPath(CGPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), cornerWidth: r.height / 2, cornerHeight: r.height / 2, transform: nil))
      context.strokePath()
    }
    var area = r
    if let image = part.icon {
      let length = image.alignmentRect.width
      let pad: CGFloat = part.capsule ? 6 : 0
      let start = part.label == nil ? (r.width - length) / 2 : pad
      let x = style.rtl ? r.maxX - start - length : r.minX + start
      let box = CGRect(x: x - image.alignmentRect.minX, y: r.midY - image.size.height / 2,
        width: image.size.width, height: image.size.height)
      image.draw(in: box, from: .zero, operation: .sourceOver, fraction: part.alpha, respectFlipped: true, hints: nil)
      let gap: CGFloat
      switch part.target {
      case .focus: gap = 3
      case .property(.blocked), .property(.parent): gap = 8
      default: gap = 4
      }
      let extra = start + length + gap
      area.origin.x += style.rtl ? pad : extra
      area.size.width = max(0, r.width - extra - pad)
    }
    if let label = part.label, area.width > 0 {
      let size = label.size()
      let x = style.rtl ? max(area.minX, area.maxX - size.width) : area.minX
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

  private func target(at point: CGPoint) -> Target? {
    guard style?.interactive == true, bounds.contains(point), point.x < width else { return nil }
    for part in parts where frame(part).contains(point) {
      let r = frame(part)
      if part.target == .select && !part.actionable { continue }
      if part.capsule && !NSBezierPath(roundedRect: r, xRadius: 12, yRadius: 12).contains(point) { continue }
      if part.target == .complete {
        let hit = CGRect(x: r.midX - 10, y: r.midY - 10, width: 20, height: 20)
        if !NSBezierPath(ovalIn: hit).contains(point) { continue }
      }
      return part.target
    }
    return .background
  }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func resetCursorRects() {
    if !selecting, slot?.trashed == false, let frame = frame(for: .title) { addCursorRect(frame, cursor: .iBeam) }
  }

  private func refreshHover() {
    if controlsSeparated && canSeparateControls && !needsDisplay && layer?.superlayer != nil {
      updateControls()
    } else {
      needsDisplay = true
    }
  }

  func movePointer(to point: CGPoint) {
    if !hovered { hovered = true; updateLeading(redraw: false) }
    let next = target(at: convert(point, from: nil))
    guard next != hot else { return }
    clearTip()
    hot = next
    refreshHover()
    guard let part = parts.first(where: { $0.target == next }), let hint = part.hint,
      !(selecting && next == .title), window != nil else { return }
    let tip = HaruTooltipContent(title: hint, description: part.detail)
    if !haruRequestTooltip(id: tipID, content: tip, in: frame(part)) {
      toolTip = tip.nativeHelp
    }
  }

  private func clearTip() {
    hot = nil
    haruExitTooltip(id: tipID)
    if toolTip != nil { toolTip = nil }
  }

  func clearHover() {
    clearTip()
    if hovered { hovered = false; updateLeading(redraw: false); refreshHover() }
  }

  override func mouseDown(with event: NSEvent) {
    if event.modifierFlags.contains(.control) { rightMouseDown(with: event); return }
    focus = nil
    let point = convert(event.locationInWindow, from: nil)
    pressed = target(at: point)
    needsDisplay = true
  }

  override func mouseDragged(with event: NSEvent) {
    if target(at: convert(event.locationInWindow, from: nil)) != pressed { pressed = nil; needsDisplay = true }
  }

  override func mouseUp(with event: NSEvent) {
    defer { pressed = nil; needsDisplay = true }
    if let pressed, target(at: convert(event.locationInWindow, from: nil)) == pressed {
      activate(pressed, modifiers: event.modifierFlags)
    }
  }

  private func activate(_ target: Target, modifiers: NSEvent.ModifierFlags = []) {
    haruDismissTooltips(reason: .activated)
    guard let w = model, let row = slot, style.interactive else { return }
    switch target {
    case .select:
      if w.selecting || selected || hovered || w.highlighted == row.id || focus != nil {
        w.toggleSelection(row.id, in: w.visible)
      } else { open(modifiers) }
    case .complete: w.toggle(row)
    case .restore: w.trash(row)
    case .fold, .progress:
      w.toggleFold(row.id)
    case .title:
      if !modifiers.intersection([.shift, .command]).isEmpty { w.choose(row.id, in: w.visible) }
      else if w.selecting { w.toggleSelection(row.id, in: w.visible) }
      else { rename() }
    case .property(let rank):
      guard let part = parts.first(where: { $0.target == target }), part.actionable else { open(modifiers); return }
      guard !w.selecting, !Privacy.shared.locked else { return }
      let commands = BoardCommands(w: w, row: row)
      if rank == .add {
        let fields = BoardFields(w: w, row: row, properties: properties, columnStage: nil)
        let existing = Set(fields.chips(showEmpty: false).map(\.id))
        let rect = frame(part)
        let actions = fields.chips(showEmpty: true).filter { !existing.contains($0.id) }.map { chip in
          BoardAction(chip.title, chip.icon) { [weak self] in
            self?.present(commands.editor(chip.id), target, rect)
          }
        }
        present(BoardPanel(actions: actions, width: 220), target, rect)
      } else {
        present(commands.editor(rank), target, frame(part))
      }
    default: open(modifiers)
    }
  }

  private func open(_ modifiers: NSEvent.ModifierFlags = []) {
    guard let w = model, let row = slot else { return }
    if !modifiers.intersection([.shift, .command]).isEmpty { w.choose(row.id, in: w.visible); return }
    if w.selecting { w.endSelection() }
    w.editingRowID = nil
    w.highlighted = nil
    w.selected = row.id
  }

  private var controls: [Target] {
    parts.filter { $0.actionable && !(selecting && $0.capsule) }.map(\.target)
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

  private func rename() {
    guard let w = model, let row = slot, !row.trashed, !w.selecting else { return }
    window?.makeFirstResponder(nil)
    w.beginCellRename(row.id)
    state = TaskCellState(w, row)
    renameStarted?(row.id)
    rebuild()
    startField(row)
  }

  private func startField(_ row: Todo) {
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
      editor.currentEditor()?.drawsBackground = false
    }
  }

  override func layout() {
    super.layout()
    if let field, let rect = frame(for: .title)?.insetBy(dx: -2, dy: 0), field.frame != rect { field.frame = rect }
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
    if commit, !value.isEmpty, value != row.title { w.binding(row, \.title).wrappedValue = value }
    state = TaskCellState(w, row)
    rebuild()
  }


  override func rightMouseDown(with event: NSEvent) {
    showMenu(at: convert(event.locationInWindow, from: nil))
  }

  private func showMenu(at point: CGPoint) {
    guard let w = model, let row = slot else { return }
    let targets = w.selecting && selected ? w.selectedTasks() : [row]
    let selection = BoardAction(selected ? "Deselect" : "Select", "checkmark.square") {
      w.toggleSelection(row.id, in: w.visible)
    }
    var actions = BoardCommands(w: w, row: row, targets: targets).menu(up: nil, down: nil,
      rename: { [weak self] in self?.rename() }, selection: selection)
    if !row.trashed && targets.count == 1 {
      let hasKids = w.hasChildren(row.id)
      var extras = [BoardAction(String(localized: "Add subtask"), "plus.circle") {
        w.beginInlineSubtask(for: row)
      }]
      if hasKids {
        let collapsed = w.folded.contains(row.id)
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
        extras.append(BoardAction(String(localized: "Select subtree"), "checklist") {
          w.selectSubtree(of: [row])
        })
      }
      actions.insert(contentsOf: extras, at: 0)
    }
    present(BoardPanel(actions: actions, width: row.trashed ? 200 : 260), .background,
      CGRect(origin: point, size: CGSize(width: 1, height: 1)))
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

  private func dismissPanel() { panel?.close() }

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
      if part.target == .select && !part.actionable { continue }
      if part.target == .title && field != nil { continue }
      let element = CellAction()
      element.setAccessibilityParent(self)
      let role: NSAccessibility.Role = switch part.target {
      case .select: .checkBox
      case .fold: .disclosureTriangle
      default: part.actionable ? .button : .staticText
      }
      element.setAccessibilityRole(role)
      element.setAccessibilityLabel(part.name)
      element.setAccessibilityValue(part.detail ?? "")
      element.setAccessibilityFrameInParentSpace(frame(part))
      let enabled = style.interactive && !(part.capsule && (selecting || Privacy.shared.locked))
      element.setAccessibilityEnabled(enabled)
      let target = part.target
      if enabled && part.actionable {
        element.action = { [weak self, id = task] in
          if self?.task == id { self?.activate(target) }
        }
      }
      element.menu = { [weak self, id = task] in
        if let self, self.task == id { self.showMenu(at: CGPoint(x: self.width / 2, y: self.top + 17)) }
      }
      elements.append(element)
    }
    if let excerpt {
      let element = CellAction()
      element.setAccessibilityParent(self)
      element.setAccessibilityRole(.staticText)
      element.setAccessibilityLabel(excerpt.string)
      element.setAccessibilityFrameInParentSpace(excerptFrame.offsetBy(dx: 0, dy: top))
      elements.append(element)
    }
    if let field { return (elements as [Any]) + [field] }
    access = elements
    return elements
  }

  // MARK: Drag source, insertion feedback and drop destination

  private var dragRows: [Todo] {
    guard let model, let slot else { return [] }
    if selecting && selected {
      return normalizeTaskSelection(model.selectedTasks(), all: model.tasksByID)
    }
    return [slot]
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
        guard let row = self?.slot else { return NSImage() }
        return boardPreview(row)
      }, onBegin: { [weak self] in
        guard let self else { return }
        self.pressed = nil
        DragSessionCoordinator.shared.beginTaskDrag(ids: self.dragRows.map(\.id))
      }, onEnd: { DragSessionCoordinator.shared.endDrag(committed: $0) }), for: self)
  }

  private func resetInteraction() {
    dismissPanel()
    finishEditing(commit: true)
    timer?.invalidate()
    timer = nil
    pressed = nil
    focus = nil
    hovered = false
    gap = nil
    haruInvalidateTooltip(id: tipID)
    clearTip()
    access = nil
  }

  override func viewWillMove(toWindow next: NSWindow?) {
    if let window, window !== next {
      hoverFill?.removeFromSuperlayer()
      hoverFill = nil
      layer?.contents = nil
      controlsSeparated = false
      for control in controlLayers { control.removeFromSuperlayer() }
      controlLayers.removeAll()
      needsDisplay = true
      MacDragController.shared.unregister(for: self)
      resetInteraction()
    }
    super.viewWillMove(toWindow: next)
  }

  func previewChanged() { rebuild() }
  func setDragged(_ ids: [UUID]) {
    let active = task.map(ids.contains) ?? false
    if dragged != active { dragged = active; needsDisplay = true }
  }

  func showProposal(_ proposal: DropProposal) {
    let previous = gap
    if presentation.preview == nil, case .insertionGap(let id, let edge, let indent, let parent) = proposal,
      id == task?.uuidString {
      gap = (edge == .before, indent, edge == .after && parent == id)
    } else { gap = nil }
    if previous == nil && gap == nil { return }
    access = nil
    needsDisplay = true
    needsLayout = true
    heightChanged?(self, measuredHeight)
  }

  private var drop: TaskCellDrop? {
    guard let w = model, let slot else { return nil }
    return TaskCellDrop(w: w, slot: slot, section: section, height: contentHeight)
  }

  private func location(_ sender: NSDraggingInfo) -> CGPoint {
    let p = convert(sender.draggingLocation, from: nil)
    return CGPoint(x: style.rtl ? width - p.x : p.x, y: p.y)
  }
  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }
  override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
    guard let drop else { return [] }
    return drop.update(at: location(sender))
  }
  override func draggingExited(_ sender: NSDraggingInfo?) { drop?.exit() }
  override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { drop != nil }
  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    guard let drop else { return false }
    let values = taskDropValues(sender)
    guard !values.isEmpty else { return false }
    return drop.perform(values, at: location(sender))
  }
}

@MainActor private struct TaskCellDrop {
  let w: TaskList
  let slot: Todo
  let section: TaskSection?
  let height: CGFloat
  private var dragCoordinator: DragSessionCoordinator { .shared }

  private func resolveDrop(at location: CGPoint) -> TaskListDropDecision {
    let previousIndent =
      dragCoordinator.lastIndentTargetID == slot.id.uuidString
      ? dragCoordinator.lastResolvedIndent
      : nil
    let isGrouped =
      section?.stage != nil
      || section?.day != nil
      || (w.filter.grouping != nil && w.filter.grouping != "None")
    return TaskListDropResolver.resolve(
      draggedIDs: dragCoordinator.activeTaskIDSet,
      targetRow: slot,
      targetDepth: TaskRowMetrics.clampedDepth(w.plan.depth[slot.id.uuidString] ?? 0),
      rowHeight: height,
      location: location,
      allByID: w.tasksByID,
      isManuallySorted: w.filter.sort == nil,
      isGrouped: isGrouped,
      sectionID: section?.id,
      previousIndent: previousIndent,
      previousProposal: dragCoordinator.proposal
    )
  }

  @discardableResult
  func update(at location: CGPoint) -> NSDragOperation {
    let decision = resolveDrop(at: location)
    dragCoordinator.lastIndentTargetID = slot.id.uuidString
    dragCoordinator.lastResolvedIndent = decision.resolvedIndentLevel
    dragCoordinator.updateProposal(decision.proposal)
    if decision.isValid, w.hasChildren(slot.id), w.folded.contains(slot.id) {
      let id = slot.id
      let model = w
      dragCoordinator.springLoader.hover(
        id: id.uuidString,
        delay: DragDropTuning.collapsedParentExpandDelay,
        expand: {
          guard model.folded.contains(id) else { return false }
          model.setFold(id, collapsed: false)
          return true
        },
        revert: {
          model.setFold(id, collapsed: true)
        }
      )
    } else {
      dragCoordinator.springLoader.cancelHover(for: slot.id.uuidString)
    }
    return decision.isValid ? .move : []
  }

  func exit() {
    dragCoordinator.springLoader.cancelHover(for: slot.id.uuidString)
    dragCoordinator.clearProposalIfMatching { proposal in
      switch proposal {
      case .insertionGap(let targetID, _, _, _):
        return targetID == slot.id.uuidString
      case .containerHighlight(let targetID):
        return targetID == section?.id
      case .invalid:
        return true
      default:
        return false
      }
    }
  }

  func perform(_ values: [String], at location: CGPoint) -> Bool {
    let decision = resolveDrop(at: location)
    let events = w.droppedCalendarEvents(from: values)
    if !events.isEmpty {
      let ok = w.createTasks(from: events, in: section)
      dragCoordinator.endDrag(committed: ok)
      return ok
    }
    let draggedTasks = w.droppedTasks(from: values)
    if !draggedTasks.isEmpty {
      guard decision.isValid else {
        dragCoordinator.endDrag(committed: false)
        return false
      }
      let isManuallySorted = w.filter.sort == nil
      let parentChanged = draggedTasks.contains { $0.parentID != decision.targetParentID }
      let (spec, toastDestination) = w.makeMoveSpec(
        for: draggedTasks,
        to: section,
        parentID: parentChanged ? .some(decision.targetParentID) : nil,
        anchorID: decision.anchorID,
        after: decision.after,
        includeOrdering: isManuallySorted
      )
      let ok = w.commitTaskDrop(
        draggedTasks,
        spec: spec,
        actionLabel: decision.isNestingIntoTarget ? "nest" : "move",
        toastDestination: toastDestination
      )
      dragCoordinator.endDrag(committed: ok)
      return ok
    }
    let linked = w.linkDropped(values, to: slot)
    dragCoordinator.endDrag(committed: linked)
    return linked
  }
}

@MainActor func taskDropValues(_ sender: NSDraggingInfo) -> [String] {
  if let local = DragSessionCoordinator.shared.localPayload { return [local] }
  return sender.draggingPasteboard.pasteboardItems?.compactMap {
    $0.string(forType: .string) ?? $0.string(forType: .URL) ?? $0.string(forType: .init("public.plain-text"))
  } ?? []
}

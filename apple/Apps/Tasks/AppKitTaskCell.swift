import AppKit
import Combine
import SwiftUI

@MainActor struct SubtreeDragBundle {
  let preview: NSImage
  let contentRect: CGRect
  let carriedDescendantIDs: Set<UUID>
  let maxRelativeDepth: Int
}

// The cell never swaps its view hierarchy on pointer entry. Each part has
// one frame shared by drawing, mouse tracking, keyboard navigation and AX.
@MainActor final class AppKitTaskCell: NSTableCellView, NSTextFieldDelegate, NSPopoverDelegate {
  override var isFlipped: Bool { true }
  var renameStarted: ((UUID) -> Void)?
  var subtreeDragProvider: ((_ cell: AppKitTaskCell, _ roots: [Todo]) -> SubtreeDragBundle?)?
  private var pendingSubtreeDrag: SubtreeDragBundle?
  private(set) var state: TaskCellState?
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
  private var lastBackingSize: CGSize = .zero
  private var excerpt: NSAttributedString?
  private var excerptFrame = CGRect.zero
  private var contentHeight: CGFloat = 34
  var baseHeight: CGFloat { contentHeight }
  private let tipID = UUID()
  private var parts = [Part]()
  private var overflowProperties = [BoardChip]()
  private var access: [CellAction]?

  private enum Target: Hashable {
    case select, complete, title, subtaskDisclosure, parentContext, restore, background, reference, time, focus, reminder, recurrence, more
    case property(TaskLinePriority)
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
    compactSubtasks: Bool = false, flatView: Bool = false,
    width: CGFloat, artwork: Artwork, style: TaskCellStyle) {
    if task != row.id || model !== w {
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
    state = TaskCellState(w, row)
    selecting = w.selecting
    selected = w.selection.contains(row.id)
    if alphaValue != 1 { alphaValue = 1 }
    if selecting { dismissPanel(); finishEditing(commit: true) }
    if w.editingRowID != row.id { finishEditing(commit: false) }
    rebuild()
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
    guard let row = slot else { return }
    let show = selecting || selected || hovered || state?.highlighted == true || focus != nil
    if let i = parts.firstIndex(where: { $0.target == .select }) {
      let title = selected ? String(localized: "Deselect") : String(localized: "Select")
      parts[i].name = title + " " + row.name
      parts[i].detail = selected ? String(localized: "Selected") : String(localized: "Not selected")
      parts[i].hint = title
      parts[i].enabled = show
      parts[i].icon = show ? icon(selected ? "checkmark.square.fill" : "square", TaskRowMetrics.selectionGlyph,
        selected ? boardColor(Kind.tasks.tint) : .secondaryLabelColor) : nil
      parts[i].alpha = selected ? 1 : NSColor.secondaryLabelColor.alphaComponent
      parts[i].appearance = .glyph
      parts[i].interaction = .selection
      parts[i].cacheable = true
    }
    if let i = parts.firstIndex(where: { $0.target == .complete }), let w = model {
      let presentation = w.statePresentation(for: row)
      let isHot = hot == .complete
      let symbol: String
      let tint: NSColor
      if isHot && presentation.showsCompletionPreviewOnHover {
        symbol = "checkmark.circle"
        tint = boardColor(HaruColors.statusDone).withAlphaComponent(0.78)
      } else if presentation.isCompleted {
        symbol = presentation.symbol
        tint = boardColor(HaruColors.statusDone)
      } else if presentation.isCanceled {
        symbol = presentation.symbol
        tint = boardColor(HaruColors.secondaryTone(opacity: 0.7))
      } else if presentation.isWorkflow {
        symbol = presentation.symbol
        let base = presentation.tint == .secondary
          ? boardColor(HaruColors.secondaryTone(opacity: isHot ? 0.82 : 0.56))
          : boardColor(presentation.tint)
        tint = base
      } else {
        symbol = presentation.symbol
        tint = hovered
          ? boardColor(HaruColors.primaryTone(opacity: 0.6))
          : boardColor(HaruColors.secondaryTone(opacity: 0.48))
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
    if let i = parts.firstIndex(where: { $0.target == .more }) {
      let showMore = !selecting && (hovered || focus == .more || panelTarget == .more || hot == .more)
      parts[i].enabled = showMore
      parts[i].icon = showMore ? icon("ellipsis", 11, .secondaryLabelColor) : nil
    }
    access = nil
    if redraw { needsDisplay = true }
  }

  private func rebuild() {
    guard let w = model, let row = slot else { return }
    let key = row.id.uuidString
    let depth = flatView ? 0 : TaskRowMetrics.clampedDepth(w.plan.depth[key] ?? 0)
    let leading = TaskLeadingLayout(showsPriority: properties.contains(.priority))
    let identifier = properties.contains(.identifier) ? w.catalog.identifier(for: row, inList: true) : nil
    let children = w.plan.children?[key]
    let editing = w.editingRowID == row.id
    let isCollapsed = w.folded.contains(row.id)
    closed = row.completed != nil || row.canceled != nil
    parts.removeAll(keepingCapacity: true)
    overflowProperties.removeAll(keepingCapacity: true)
    func rect(_ x: CGFloat, _ width: CGFloat, _ height: CGFloat = 24) -> CGRect {
      CGRect(x: x, y: TaskRowMetrics.rowHeight / 2 - height / 2, width: max(0, width), height: height)
    }
    // 1. Structural leading controls: selection, priority, lifecycle.
    if !row.trashed {
      parts.append(Part(target: .select,
        frame: rect(TaskRowMetrics.rowLeading, TaskRowMetrics.selectionLane, 24), name: "",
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
      ? (TaskRowMetrics.rowLeading + TaskRowMetrics.selectionLane + CGFloat(depth) * TaskRowMetrics.indentation)
      : leading.contentX(depth: depth)
    if let identifier {
      let label = text(identifier, 10, digits: true)
      let size = ceilPixel(label.size().width)
      parts.append(Part(target: .reference, frame: rect(x, size), name: identifier, label: label))
      x += size + 8
    }

    // 2. Critical trailing information: timer, history and recurrence.
    var suffix = [Part]()
    func suffixPart(_ target: Target, _ title: String, _ symbol: NSImage?, _ label: NSAttributedString?,
      iconGap: CGFloat = 3, hint: String? = nil) {
      let gap = symbol != nil && label != nil ? iconGap : 0
      let length = (symbol?.alignmentRect.width ?? 0) + ceilPixel(label?.size().width ?? 0) + gap
      suffix.append(Part(target: target, frame: rect(0, length), name: title, icon: symbol,
        iconGap: iconGap, label: label, appearance: .annotation, interaction: .command, hint: hint))
    }
    if row.trashed {
      suffixPart(.restore, String(localized: "Restore"), nil,
        text(String(localized: "Restore"), 13, color: boardColor(Kind.tasks.tint)))
      suffix[suffix.count - 1].interaction = .command
      suffix[suffix.count - 1].hint = String(localized: "Restore")
    } else {
      if row.recurrence != nil {
        suffixPart(.recurrence, String(localized: "Repeating"), icon("repeat", 10.5, .tertiaryLabelColor), nil,
          hint: String(localized: "Repeating"))
      }
      if row.reminder != nil {
        suffixPart(.reminder, String(localized: "Reminder"), icon("bell", 10.5, .tertiaryLabelColor), nil,
          hint: String(localized: "Reminder set"))
      }
      if let start = row.focusStart {
        let seconds = Int(abs(start.timeIntervalSinceNow))
        let value = seconds >= 3600 ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
          : String(format: "%d:%02d", seconds / 60, seconds % 60)
        suffixPart(.focus, value, icon("timer", 10, boardColor(Kind.tasks.tint)),
          text(value, 11.5, color: boardColor(Kind.tasks.tint), digits: true))
      }
      if w.isHistory, let date = row.completed ?? row.canceled {
        let value = date.formatted(date: .omitted, time: .shortened)
        suffixPart(.time, value, nil, text(value, 10, color: .tertiaryLabelColor, digits: true))
      }
    }

    // 3. Combined subtask count / disclosure control after the title.
    var disclosure: Part?
    var disclosureReserve: CGFloat = 0
    if !row.trashed, !editing, let counts = children, counts.count == 2 {
      let showsCount = properties.contains(.subtasks)
      if !flatView || showsCount {
        let label = text("\(counts[0])/\(counts[1])", 10.5, color: .secondaryLabelColor, digits: true)
        let countWidth = ceilPixel(label.size().width)
        let controlWidth = showsCount ? max(28, countWidth + 8) : 24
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
        let part = Part(target: .subtaskDisclosure, frame: rect(0, controlWidth, 20), name: name,
          detail: detail, appearance: .annotation, interaction: .command, cacheable: true,
          centered: true, disclosure: state, hint: activity)
        disclosure = part
        disclosureReserve = controlWidth + 6
      }
    }

    // 4. Local annotations: tags, blocked state, and flat parent context.
    var annotations = [Part]()
    var parentPart: Part?
    let fields = BoardFields(w: w, row: row, properties: properties, columnStage: nil,
      section: section, leadingControls: true)
    var trailing = [(TaskLinePriority, BoardChip, Part)]()
    func chipPart(_ chip: BoardChip, annotation: Bool) -> Part {
      let isTag = chip.id == .labels
      if isTag {
        let hasColor = chip.tint != .secondaryLabelColor
        let textColor = hasColor ? chip.tint : NSColor.secondaryLabelColor
        let value = chip.value ?? (chip.iconOnlyWhenEmpty ? nil : chip.title)
        let label = value.map { text($0, 11, color: textColor) }
        let labelWidth = ceilPixel(label?.size().width ?? 0)
        let width = min(160, ceilPixel(labelWidth + 12))
        return Part(target: .property(chip.id), frame: rect(0, width, 18), name: chip.title,
          detail: chip.value, icon: nil, iconGap: 0, label: label,
          tagTint: hasColor ? chip.tint : nil,
          appearance: .tintedTag, interaction: .propertyEditor, alpha: 1,
          hint: chip.title)
      }
      let image = icon(chip.icon, 11, chip.tint)
      let value = chip.value ?? (chip.iconOnlyWhenEmpty ? nil : chip.title)
      let label = value.map {
        text($0, 11, color: chip.tint == .secondaryLabelColor ? .secondaryLabelColor : chip.tint)
      }
      let iconWidth = image?.alignmentRect.width ?? 0
      let labelWidth = ceilPixel(label?.size().width ?? 0)
      let gap: CGFloat = image != nil && label != nil ? 4 : 0
      let width = min(180, ceilPixel(iconWidth + gap + labelWidth))
      return Part(target: .property(chip.id), frame: rect(0, width, 20), name: chip.title,
        detail: chip.value, icon: image, iconGap: gap, label: label,
        appearance: annotation ? .annotation : .plainText,
        interaction: .propertyEditor, alpha: chip.tint == .secondaryLabelColor ? NSColor.secondaryLabelColor.alphaComponent : 1,
        hint: chip.title)
    }
    let parentTask = compactSubtasks && depth > 0
      ? row.parentID.flatMap(UUID.init(uuidString:)).flatMap { w.item($0) }
      : nil
    let chips = fields.chips(showEmpty: false)
    let populated = Set(chips.map(\.id))
    for chip in chips {
      if compactSubtasks && depth > 0, chip.id == .project, let parentTask,
        row.collectionID == parentTask.collectionID {
        continue
      }
      let part = chipPart(chip, annotation: chip.id == .labels)
      if chip.id == .labels {
        annotations.append(part)
      } else {
        trailing.append((chip.id, chip, part))
      }
    }
    let statePresentation = w.statePresentation(for: row)
    if !row.trashed, let statusText = statePresentation.statusLabel(mode: w.statusLabelMode),
      let stage = statePresentation.stage {
      // Lifecycle circle carries workflow color; optional status text stays neutral secondary.
      let label = text(statusText, 11, color: .secondaryLabelColor)
      let width = min(140, ceilPixel(label.size().width))
      annotations.append(Part(target: .property(.status), frame: rect(0, width, 20),
        name: TaskPropertyKey.status.title, detail: stage.name, label: label,
        appearance: .annotation, interaction: .propertyEditor, hint: String(localized: "Change status: \(stage.name)")))
    }
    if properties.contains(.blocked), !closed, w.plan.blocked.contains(row.id) {
      let blockedTint = boardColor(HaruColors.statusBlocked)
      let label = text(String(localized: "Blocked"), 11, color: blockedTint)
      let image = TaskGlyphImages.blocked(size: 11.5, tint: blockedTint, dark: style.scheme)
      let gap: CGFloat = 4
      let width = min(140, ceilPixel(image.alignmentRect.width + gap + ceilPixel(label.size().width)))
      let detail = w.blockedTooltipDetail(for: row)
      annotations.append(Part(target: .property(.blocked), frame: rect(0, width, 20),
        name: String(localized: "Blocked"), detail: detail, icon: image, iconGap: gap, label: label,
        appearance: .annotation, interaction: .command,
        hint: detail ?? String(localized: "Blocked")))
    }
    if flatView && !editing && !row.trashed,
      let pid = row.parentID, let parent = w.item(UUID(uuidString: pid)) {
      let label = text("↳ " + parent.name, 11.5, color: .tertiaryLabelColor)
      let length = min(140, ceilPixel(label.size().width))
      parentPart = Part(target: .parentContext, frame: rect(0, length, 18),
        name: String(localized: "Subtask of \(parent.name)"), detail: parent.name,
        label: label, appearance: .annotation, interaction: .informational,
        hint: String(localized: "Parent: \(parent.name)"))
    }
    if properties.contains(.created), let date = row.created {
      let short = Calendar.current.isDate(date, equalTo: .now, toGranularity: .year)
      let day = short ? date.formatted(.dateTime.month().day()) : date.formatted(date: .abbreviated, time: .omitted)
      let title = String(localized: "Created \(day)")
      let label = text(title, 10, color: .secondaryLabelColor)
      let width = min(140, ceilPixel(label.size().width))
      trailing.append((.created, BoardChip(id: .created, title: title, icon: "", value: title), Part(
        target: .property(.created), frame: rect(0, width, 20), name: title, detail: title,
        label: label, appearance: .plainText, interaction: .propertyEditor,
        hint: date.formatted(date: .long, time: .shortened))))
    }
    let afterTitleWidth = disclosureReserve
      + annotations.reduce(0) { $0 + min($1.frame.width, 140) + 6 }
      + (parentPart.map { $0.frame.width + 8 } ?? 0)
    let suffixWidth = suffix.reduce(0) { $0 + $1.frame.width + 8 }
    let right = width - 24
    let moreReserve: CGFloat = !row.trashed && !editing && !properties.isEmpty ? 22 : 0
    let propertyRight = right - moreReserve
    let readableTitle = min(180, max(84, (width - x) * 0.38))
    let propertyLimit = max(0, propertyRight - x - suffixWidth - afterTitleWidth - readableTitle - 12)
    let spacing = TaskRowMetrics.propertySpacing
    var remaining = propertyLimit
    var keep = Set<TaskLinePriority>()
    for (rank, _, part) in trailing.sorted(by: { $0.0.rawValue > $1.0.rawValue }) {
      let next = part.frame.width + (keep.isEmpty ? 0 : spacing)
      if next <= remaining {
        remaining -= next
        keep.insert(rank)
      }
    }
    let used = propertyLimit - remaining
    var propertyX = propertyRight - used
    if used > 0 {
      for (rank, _, part) in trailing where keep.contains(rank) {
        var placed = part
        placed.frame.origin.x = propertyX
        parts.append(placed)
        propertyX += part.frame.width + spacing
      }
      propertyX -= spacing
    } else {
      propertyX = propertyRight
    }
    var trailingLeft = propertyX - (used > 0 ? 8 : 0)
    for var part in suffix {
      trailingLeft -= part.frame.width
      part.frame.origin.x = trailingLeft
      parts.append(part)
      trailingLeft -= 8
    }
    // 5. Title and identifier protect readable content before optional metadata.
    let titleBudget = max(0, trailingLeft - x - 12 - afterTitleWidth)
    let title = text(row.name, 14, color: closed || row.title.isEmpty ? .secondaryLabelColor : .labelColor, strike: closed)
    let length = editing ? titleBudget : min(titleBudget, ceilPixel(title.size().width))
    parts.append(Part(target: .title, frame: rect(x, length, editing ? 17 : 18), name: row.name,
      label: title, interaction: .propertyEditor))
    var cursorX = x + length
    if var disclosure {
      disclosure.frame.origin.x = min(cursorX + 6, max(cursorX, trailingLeft - disclosure.frame.width))
      if disclosure.frame.maxX <= trailingLeft + 1 {
        parts.append(disclosure)
        cursorX = disclosure.frame.maxX
      }
    }
    for var annotation in annotations {
      annotation.frame.origin.x = cursorX + 6
      let available = trailingLeft - annotation.frame.origin.x
      guard available >= 20 else { continue }
      annotation.frame.size.width = min(annotation.frame.width, available)
      cursorX = annotation.frame.maxX
      parts.append(annotation)
    }
    if var parentPart {
      parentPart.frame.origin.x = cursorX + 8
      let available = trailingLeft - parentPart.frame.origin.x
      if available >= 24 {
        parentPart.frame.size.width = min(parentPart.frame.width, available)
        cursorX = parentPart.frame.maxX
        parts.append(parentPart)
      }
    }
    // Overflow includes both populated properties omitted by width and
    // unassigned properties that remain directly editable.
    let empty = fields.chips(showEmpty: true).filter { !populated.contains($0.id) }
    let omitted = trailing.filter { !keep.contains($0.0) }
    var overflow = [BoardChip]()
    var seen = Set<TaskLinePriority>()
    for (rank, chip, _) in omitted where seen.insert(rank).inserted { overflow.append(chip) }
    for chip in empty where seen.insert(chip.id).inserted { overflow.append(chip) }
    overflowProperties = overflow
    if !overflow.isEmpty && moreReserve > 0 {
      let more = Part(target: .more, frame: rect(right - 20, 20, 22),
        name: String(localized: "More properties"),
        icon: nil,
        appearance: .glyph, interaction: .command, cacheable: true, enabled: false,
        hint: String(localized: "More properties"))
      parts.append(more)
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
      let excerptX = TaskRowMetrics.titleX(depth: depth, showsPriority: leading.showsPriority)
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
  private var disclosureChevronLayer: CALayer?
  private var disclosureVisual: DisclosureVisual?
  private var canSeparateControls: Bool {
    !closed && focus == nil && pressed == nil &&
      panelTarget == nil && field == nil
  }

  private struct DisclosureVisual: Equatable {
    let showsChevron: Bool
    let expanded: Bool
    let complete: Int
    let total: Int
    let showsCount: Bool
  }

  private func wantsChevron(_ state: DisclosureState) -> Bool {
    guard state.showsCount else { return true }
    guard state.interactive else { return false }
    return hot == .subtaskDisclosure || focus == .subtaskDisclosure
  }

  private func disclosureContent(_ part: Part, showChevron: Bool) -> Part {
    var visual = part
    visual.cacheable = false
    visual.interaction = .informational
    if showChevron {
      visual.label = nil
      visual.icon = icon(part.disclosure?.expanded == true ? "arrowtriangle.down.fill" : "arrowtriangle.right.fill",
        8, .secondaryLabelColor)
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

  private func ensureDisclosureLayers(on host: CALayer) -> (CALayer, CALayer, CALayer) {
    let base: CALayer
    if let disclosureLayer {
      base = disclosureLayer
    } else {
      base = CALayer()
      base.cornerRadius = 5
      base.masksToBounds = false
      disclosureLayer = base
    }
    if base.superlayer !== host { host.addSublayer(base) }
    let count: CALayer
    if let disclosureCountLayer {
      count = disclosureCountLayer
    } else {
      count = CALayer()
      count.contentsGravity = .center
      base.addSublayer(count)
      disclosureCountLayer = count
    }
    let chevron: CALayer
    if let disclosureChevronLayer {
      chevron = disclosureChevronLayer
    } else {
      chevron = CALayer()
      chevron.contentsGravity = .center
      base.addSublayer(chevron)
      disclosureChevronLayer = chevron
    }
    return (base, count, chevron)
  }

  private func animateDisclosure(_ layer: CALayer, keyPath: String, from: Any, to: Any,
    duration: CFTimeInterval, rotate: Bool = false) {
    let animation = CABasicAnimation(keyPath: keyPath)
    animation.fromValue = from
    animation.toValue = to
    animation.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : duration
    animation.timingFunction = CAMediaTimingFunction(name: rotate ? .easeInEaseOut : .easeOut)
    layer.add(animation, forKey: "disclosure-\(keyPath)")
  }

  private func updateDisclosure(_ part: Part, on host: CALayer) {
    guard let state = part.disclosure else { hideDisclosure(on: host); return }
    let (base, countLayer, chevronLayer) = ensureDisclosureLayers(on: host)
    base.isHidden = !controlsSeparated
    guard controlsSeparated else { return }
    base.frame = frame(part)
    base.backgroundColor = !selecting
      && (hot == .subtaskDisclosure || pressed == .subtaskDisclosure || panelTarget == .subtaskDisclosure
        || focus == .subtaskDisclosure)
      ? NSColor.labelColor.withAlphaComponent(0.09).cgColor : nil
    countLayer.frame = base.bounds
    chevronLayer.frame = base.bounds
    countLayer.contentsScale = style.scale
    chevronLayer.contentsScale = style.scale
    let showChevron = wantsChevron(state)
    let countPart = disclosureContent(part, showChevron: false)
    let chevronPart = disclosureContent(part, showChevron: true)
    let countImage = chipImage(countPart)
    let chevronImage = chipImage(chevronPart)
    countLayer.contents = countImage
    chevronLayer.contents = chevronImage
    let visual = DisclosureVisual(showsChevron: showChevron, expanded: state.expanded,
      complete: state.complete, total: state.total, showsCount: state.showsCount)
    let previous = disclosureVisual
    disclosureVisual = visual
    let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    countLayer.transform = CATransform3DIdentity
    chevronLayer.transform = CATransform3DIdentity
    countLayer.opacity = showChevron ? 0 : 1
    chevronLayer.opacity = showChevron ? 1 : 0
    guard let previous, controlsSeparated else { return }
    let changedMorph = previous.showsChevron != visual.showsChevron
    let changedExpansion = previous.expanded != visual.expanded
    guard changedMorph || (showChevron && changedExpansion) else { return }
    let appearing = showChevron ? chevronLayer : countLayer
    let disappearing = showChevron ? countLayer : chevronLayer
    guard changedMorph else {
      // Folding changes the chevron direction in place without fading.
      if showChevron, changedExpansion {
        if reduceMotion { return }
        animateDisclosure(chevronLayer, keyPath: "transform.rotation.z",
          from: visual.expanded ? -CGFloat.pi / 2 : CGFloat.pi / 2, to: CGFloat(0),
          duration: 0.15, rotate: true)
      }
      return
    }
    if reduceMotion {
      animateDisclosure(appearing, keyPath: "opacity", from: 0, to: 1, duration: 0.08)
      animateDisclosure(disappearing, keyPath: "opacity", from: 1, to: 0, duration: 0.08)
      return
    }
    appearing.transform = CATransform3DIdentity
    disappearing.transform = CATransform3DMakeScale(0.88, 0.88, 1)
    animateDisclosure(appearing, keyPath: "opacity", from: 0, to: 1, duration: 0.12)
    animateDisclosure(appearing, keyPath: "transform.scale", from: 0.88, to: 1, duration: 0.12)
    animateDisclosure(disappearing, keyPath: "opacity", from: 1, to: 0, duration: 0.12)
    animateDisclosure(disappearing, keyPath: "transform.scale", from: 1, to: 0.88, duration: 0.12)
    if showChevron, changedExpansion {
      animateDisclosure(chevronLayer, keyPath: "transform.rotation.z",
        from: visual.expanded ? -CGFloat.pi / 2 : CGFloat.pi / 2, to: CGFloat(0),
        duration: 0.15, rotate: true)
    }
  }

  private func hideDisclosure(on host: CALayer) {
    disclosureLayer?.removeAllAnimations()
    disclosureCountLayer?.removeAllAnimations()
    disclosureChevronLayer?.removeAllAnimations()
    disclosureLayer?.isHidden = true
    disclosureVisual = nil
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
      // Begin the hover highlight at the task's visual bounds (immediately
      // before the first permanent control, excluding the selection gutter).
      let depth = flatView ? 0 : TaskRowMetrics.clampedDepth(state?.depth ?? 0)
      let area = taskVisualRect(depth: depth, y: 0, height: contentHeight)
      fill.frame = layer.convert(area, to: parent)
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
        if part.target == .subtaskDisclosure { continue }
        // Reserve the same layer index for the checkbox in both modes.
        // Revealing it must not shift every property to another layer.
        if used == controlLayers.count {
          let control = CALayer()
          layer.addSublayer(control)
          controlLayers.append(control)
        }
        let control = controlLayers[used]
        used += 1
        if (part.target == .select || part.target == .more) && part.icon == nil {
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
    if let disclosure {
      if controlsSeparated {
        updateDisclosure(disclosure, on: layer)
      } else {
        disclosureLayer?.isHidden = true
      }
    } else {
      hideDisclosure(on: layer)
    }
  }

  override func updateLayer() {
    guard let style else { return }
    lastBackingSize = bounds.size
    controlsSeparated = canSeparateControls && (!hovered || layer?.superlayer != nil)
    var paintedWidth: CGFloat?
    if controlsSeparated, !selected, state?.highlighted != true, excerpt == nil,
      !style.rtl, bounds.minX == 0 {
      // Parts are in reading order. Include symbol overhang and any trailing
      // reminder, timer or disclosure. The control layers keep full hit areas.
      if let last = parts.last(where: { !$0.usesControlLayer && $0.target != .select }) {
        let depth = flatView ? 0 : TaskRowMetrics.clampedDepth(state?.depth ?? 0)
        paintedWidth = max(ceil(last.frame.maxX + 12),
          ceil(TaskRowMetrics.titleX(depth: depth, showsPriority: properties.contains(.priority))))
      }
    }
    if !updateTaskBacking(scale: style.scale, paintedWidth: paintedWidth, paint: {
      render(bounds, excludingControls: controlsSeparated)
    }) { controlsSeparated = false }
    updateControls()
  }

  override func draw(_ dirtyRect: NSRect) { render(dirtyRect) }

  private func render(_ dirtyRect: NSRect, excludingControls: Bool = false) {
    guard style != nil, let context = NSGraphicsContext.current?.cgContext else { return }
    let depth = flatView ? 0 : TaskRowMetrics.clampedDepth(state?.depth ?? 0)
    let selectionRect = CGRect(x: TaskRowMetrics.rowHighlightInset, y: 0,
      width: max(0, width - TaskRowMetrics.rowHighlightInset * 2), height: contentHeight)
    let visualRect = taskVisualRect(depth: depth, y: 0, height: contentHeight)
    let rect = selected ? selectionRect : visualRect
    let path = selected ? selectionPath(rect) : CGPath(roundedRect: rect, cornerWidth: 7, cornerHeight: 7, transform: nil)
    let tint = boardColor(Kind.tasks.tint)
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
      if excludingControls && part.usesControlLayer { continue }
      if part.target == .title && field != nil { continue }
      let r = frame(part)
      let alpha = opacity
      context.saveGState()
      context.setAlpha(alpha)
      if part.target == .subtaskDisclosure {
        if !selecting && (part.target == hot || part.target == panelTarget || part.target == pressed) {
          NSColor.labelColor.withAlphaComponent(0.09).setFill()
          NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5).fill()
        }
      } else if part.appearance == .capsule {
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
        drawContent(disclosureContent(part, showChevron: wantsChevron(state)), in: r, context: context)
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
    if let excerpt {
      context.saveGState()
      context.setAlpha(opacity)
      excerpt.draw(with: excerptFrame, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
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
      base.withAlphaComponent(style.scheme ? 0.16 : 0.11).setFill()
      context.addPath(CGPath(roundedRect: r, cornerWidth: 5, cornerHeight: 5, transform: nil))
      context.fillPath()
    }
    if let glyph = part.priorityGlyph {
      let side = min(TaskRowMetrics.priorityGlyph, max(0, min(r.width, r.height)))
      let box = CGRect(x: r.midX - side / 2, y: r.midY - side / 2, width: side, height: side)
      context.saveGState()
      context.setFillColor((part.glyphTint ?? .secondaryLabelColor).cgColor)
      context.addPath(glyph.path(in: box).cgPath)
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

  private func target(at point: CGPoint) -> Target? {
    guard style?.interactive == true, bounds.contains(point), point.x < width else { return nil }
    for part in parts where frame(part).contains(point) {
      let r = frame(part)
      if (part.target == .select || part.target == .more) && !part.enabled { continue }
      if part.appearance == .capsule
        && !NSBezierPath(roundedRect: r, xRadius: 12, yRadius: 12).contains(point) { continue }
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
    let previous = hot
    clearTip()
    hot = next
    if previous == .complete || next == .complete || previous == .more || next == .more {
      updateLeading(redraw: false)
    }
    refreshHover()
    guard let part = parts.first(where: { $0.target == next }), let hint = part.hint,
      !(selecting && next == .title), window != nil else { return }
    let tip = HaruTooltipContent(title: hint, description: part.detail)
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
    case .complete:
      switch w.statePresentation(for: row).interaction {
      case .toggleCompletion:
        w.toggle(row)
      case .selectWorkflowStatus:
        guard !w.selecting, !Privacy.shared.locked, let rect = frame(for: .complete) else { return }
        present(BoardCommands(w: w, row: row).editor(.status), .complete, rect)
      }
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
      if !modifiers.intersection([.shift, .command]).isEmpty { w.choose(row.id, in: w.visible) }
      else if w.selecting { w.toggleSelection(row.id, in: w.visible) }
      else { rename() }
    case .more:
      guard !w.selecting, !Privacy.shared.locked, let rect = frame(for: .more) else { return }
      let commands = BoardCommands(w: w, row: row)
      let actions = overflowProperties.map { chip in
        BoardAction(chip.title, chip.icon.isEmpty ? nil : chip.icon) { [weak self] in
          guard let self else { return }
          self.present(commands.editor(chip.id), .more, rect)
        }
      }
      guard !actions.isEmpty else { return }
      present(BoardPanel(actions: actions, width: 220), .more, rect)
    case .property(.blocked):
      guard let part = parts.first(where: { $0.target == target }) else { open(modifiers); return }
      guard !w.selecting, !Privacy.shared.locked else { open(modifiers); return }
      let blockers = (row.dependencies ?? []).compactMap { UUID(uuidString: $0) }.compactMap { w.item($0) }
        .filter { $0.completed == nil && $0.canceled == nil && !$0.trashed }
      if blockers.isEmpty {
        open(modifiers)
        return
      }
      var actions = blockers.map { blocker in
        BoardAction(blocker.name, "arrow.right.circle") { [weak w] in
          w?.jump(blocker)
        }
      }
      actions.append(BoardAction(String(localized: "Manage dependencies…"), "hand.raised") { [weak w] in
        guard let w else { return }
        w.present(.require, [row])
      })
      present(BoardPanel(actions: actions, width: 240, header: String(localized: "Blocked by")), target, frame(part))
    case .property(let rank):
      guard let part = parts.first(where: { $0.target == target }) else { open(modifiers); return }
      guard part.enabled else { open(modifiers); return }
      guard !w.selecting, !Privacy.shared.locked else { return }
      let commands = BoardCommands(w: w, row: row)
      present(commands.editor(rank), target, frame(part))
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
    if commit, !value.isEmpty, value != row.title { w.binding(row, \.title).wrappedValue = value }
    state = TaskCellState(w, row)
    rebuild()
  }


  override func rightMouseDown(with event: NSEvent) {
    showMenu(at: convert(event.locationInWindow, from: nil))
  }

  private func showMenu(at point: CGPoint) {
    guard let w = model, let row = slot else { return }
    let hit = target(at: point)
    if let hit, hit == .property(.priority), let rect = frame(for: .property(.priority)) {
      present(BoardCommands(w: w, row: row).editor(.priority), hit, rect)
      return
    }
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
      if part.target == .title && field != nil { continue }
      let element = CellAction()
      element.setAccessibilityParent(self)
      let role: NSAccessibility.Role = switch part.target {
      case .select: .checkBox
      case .subtaskDisclosure: .disclosureTriangle
      default: part.interaction == .informational ? .staticText : .button
      }
      element.setAccessibilityRole(role)
      element.setAccessibilityLabel(part.name)
      if let state = part.disclosure, part.target == .subtaskDisclosure {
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
    if let excerpt {
      let element = CellAction()
      element.setAccessibilityParent(self)
      element.setAccessibilityRole(.staticText)
      element.setAccessibilityLabel(excerpt.string)
      element.setAccessibilityFrameInParentSpace(excerptFrame)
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

  private func taskVisualRect(depth: Int, y: CGFloat, height: CGFloat) -> CGRect {
    TaskLeadingLayout(showsPriority: properties.contains(.priority))
      .visualRect(depth: depth, width: width, y: y, height: height)
  }

  private func snapshotContentRect() -> CGRect {
    let depth = flatView ? 0 : TaskRowMetrics.clampedDepth(state?.depth ?? 0)
    return taskVisualRect(depth: depth, y: 0, height: contentHeight)
  }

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
      surface: boardColor(HaruColors.surfaceBase),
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
    dismissPanel()
    finishEditing(commit: true)
    disclosureLayer?.removeAllAnimations()
    disclosureCountLayer?.removeAllAnimations()
    disclosureChevronLayer?.removeAllAnimations()
    disclosureLayer?.isHidden = true
    disclosureVisual = nil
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
      disclosureChevronLayer = nil
      disclosureVisual = nil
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

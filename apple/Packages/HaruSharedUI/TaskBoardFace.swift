#if TASKS && os(macOS)
import AppKit
import SwiftUI

@MainActor struct BoardFace {
  let row: Todo
  let slot: Todo
  var paneID: ObjectIdentifier? = nil
  let showMenu: (CGPoint) -> Void
  let chips: [BoardChip]
  let created: Date?
  let expandable: Bool
  let expanded: Bool
  let editing: TaskLinePriority?
  let toggle, open, expand: () -> Void
  let edit: (TaskLinePriority, CGRect) -> Void

  func register(_ view: Face) {
    let task = slot
    let paneID = paneID
    // The card is the drag anchor. Keep the original slot even during a reorder preview.
    MacDragController.shared.register(.init(view: view, direct: true, isEnabled: { true },
      payload: { task.referenceText },
      nativePreview: { [weak view] in
        guard let view else { return boardPreview(task) }
        return cardPreview(view, task: task)
      },
      sourceView: { [weak view] in view },
      onBegin: { [weak view] in
        let scope = view?.window.map {
          DropPresentationID(windowID: $0.windowNumber, paneID: paneID, surface: "board")
        }
        DragSessionCoordinator.shared.beginTaskDrag(
          ids: [task.id],
          sourceKind: .boardCard,
          sourceScope: scope
        )
      },
      onEnd: { DragSessionCoordinator.shared.endDrag(committed: $0) }), for: view)
  }

  private func cardPreview(_ view: Face, task: Todo) -> NSImage {
    NativeDragPreview.snapshot(
      of: view,
      padding: 10,
      cornerRadius: 10,
      surface: boardColor(HaruColors.surfaceBase).withAlphaComponent(1)
    ) ?? boardPreview(task)
  }

  // A single flipped view draws the card. The same frames feed drawing,
  // pointer hit testing, keyboard focus and the accessibility tree.
  final class Trigger: NSAccessibilityElement {
    var acceptsActivation: () -> Bool = { false }
    var tip = ""
    var frame = CGRect.zero
    var activate: () -> Void = {}
    var capsule = false
    var tintedTag = false
    var tagTint: NSColor?
    var hoverOnly = false
    var active = false
    var key: TaskLinePriority?
    var symbol: NSImage?
    var label: NSAttributedString?
    var labelSize = CGSize.zero
    var desiredWidth: CGFloat = 0
    var enabled = true
    var fraction: CGFloat = 1

    override func accessibilityPerformPress() -> Bool {
      guard enabled, acceptsActivation() else { return false }
      activate()
      return true
    }

    func draw(hovered: Bool, pressed: Bool, cardHovered: Bool = false, dark: Bool = false) {
      if hoverOnly && !cardHovered && !hovered && !active && !pressed { return }
      let bounds = frame
      if tintedTag {
        let base = tagTint ?? NSColor.secondaryLabelColor
        let alpha = LabelAppearance.opacity(dark: dark, active: hovered || active || pressed)
        base.withAlphaComponent(alpha).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
      } else if capsule {
        if hovered || active || pressed {
          NSColor.labelColor.withAlphaComponent(0.09).setFill()
          NSBezierPath(roundedRect: bounds, xRadius: 12, yRadius: 12).fill()
        }
        NSColor.labelColor.withAlphaComponent(NSColor.labelColor.alphaComponent * 0.12).setStroke()
        if let ctx = NSGraphicsContext.current?.cgContext {
          ctx.addPath(boardPath(bounds.insetBy(dx: 0.5, dy: 0.5), 11.5))
          ctx.strokePath()
        }
      } else if key != nil && (hovered || active || pressed) {
        NSColor.labelColor.withAlphaComponent(0.08).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
      }
      var start: CGFloat = tintedTag ? 6 : (capsule ? 6 : 0)
      if let symbol {
        let width = symbol.alignmentRect.width
        let x = label == nil ? (bounds.width - width) / 2 : start
        let rect = CGRect(x: bounds.minX + x - symbol.alignmentRect.minX, y: bounds.midY - symbol.size.height / 2,
          width: symbol.size.width, height: symbol.size.height)
        symbol.draw(in: rect, from: .zero, operation: .sourceOver, fraction: fraction, respectFlipped: true, hints: nil)
        start = x + width + 4
      }
      if let label {
        let trailingPad: CGFloat = (tintedTag || capsule) ? 6 : 0
        let area = CGRect(x: bounds.minX + start, y: bounds.midY - labelSize.height / 2,
          width: max(0, bounds.width - start - trailingPad), height: labelSize.height)
        label.draw(with: area, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
      }
    }
  }

  final class Face: NSView, HoverTarget, TaskFocusAnchor {
    private(set) var focusTaskID: UUID?
    var tooltip: Bool { true }
    var onHoverChanged: ((Bool) -> Void)?
    private var cardHovered = false
    private var previewFields: BoardFields?
    private weak var completion: Trigger?
    private weak var taskTitle: Trigger?
    private var hovered: Trigger?
    private var down: Trigger?
    private var focus: Trigger?
    private let tipID = UUID()

    private func setCardHovered(_ value: Bool) {
      guard cardHovered != value else { return }
      cardHovered = value
      onHoverChanged?(value)
      if hoverOnlyLifecycle { needsDisplay = true }
    }

    override func viewWillMove(toWindow next: NSWindow?) {
      if let window, window !== next {
        layer?.contents = nil
        window.interaction.releasePress(self)
        WindowPointerRouter.detach(self, from: window)
        clearHover()
        haruInvalidateTooltip(id: tipID)
        down = nil
      }
      super.viewWillMove(toWindow: next)
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if let window {
        wantsLayer = true
        needsDisplay = true
        WindowPointerRouter.attach(self, to: window)
      }
    }

    private func containsCard(_ local: CGPoint) -> Bool {
      visibleRect.contains(local) && InteractionRegion(rect: bounds, radius: 10).contains(local)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
      guard containsCard(convert(point, from: superview)) else { return nil }
      return super.hitTest(point)
    }

    private func target(_ point: CGPoint) -> Trigger? {
      let local = convert(point, from: nil)
      guard containsCard(local) else { return nil }
      if let caption, caption.frame.contains(local) { return caption }
      return buttons.first { b in
        b.frame.contains(local) && (!b.capsule ||
          InteractionRegion(rect: b.frame, radius: 12).contains(local))
      }
    }

    func movePointer(to point: CGPoint) {
      guard containsCard(convert(point, from: nil)) else { clearHover(); return }
      setCardHovered(true)
      let next = target(point)
      guard next !== hovered else { return }
      haruExitTooltip(id: tipID)
      if hovered != nil { hovered = nil; needsDisplay = true }
      guard let next else { return }
      if next === caption, let created {
        next.tip = created.formatted(date: .long, time: .shortened)
      }
      hovered = next
      needsDisplay = true
      guard next !== completion, next !== taskTitle || (next.label?.size().width ?? 0) > next.frame.width else { return }
      var tip = HaruTooltipContent(title: next.tip)
      if let key = next.key, let source = previewFields,
        let preview = source.w.propertyPreview(key, for: source.row) {
        tip = preview
      }
      tip.preferredPlacement = .top
      _ = haruRequestTooltip(id: tipID, content: tip, in: next.frame)
    }

    func clearHover() {
      setCardHovered(false)
      haruExitTooltip(id: tipID)
      if hovered != nil { hovered = nil; needsDisplay = true }
    }

    func exitTooltip() {
      clearHover()
    }

    private var showMenu: ((CGPoint) -> Void)?
    override func rightMouseDown(with event: NSEvent) {
      guard bounds.width > 0, bounds.height > 0 else { return }
      let p = convert(event.locationInWindow, from: nil)
      showMenu?(p)
    }

    override func accessibilityPerformShowMenu() -> Bool {
      guard let showMenu else { return false }
      showMenu(CGPoint(x: bounds.midX, y: bounds.midY))
      return true
    }

    override func mouseDown(with event: NSEvent) {
      if event.modifierFlags.contains(.control) { rightMouseDown(with: event); return }
      guard let policy = window?.interaction, policy.permits(.activate, self) else { return }
      policy.capture(self) { [weak self] in self?.down = nil; self?.needsDisplay = true }
      down = target(event.locationInWindow)
      needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
      if target(event.locationInWindow) !== down { down = nil; needsDisplay = true }
    }

    override func mouseUp(with event: NSEvent) {
      defer { window?.interaction.releasePress(self); down = nil; needsDisplay = true }
      if let down, down === target(event.locationInWindow), down.enabled { down.activate() }
    }

    override var acceptsFirstResponder: Bool { NSApp.isFullKeyboardAccessEnabled }
    override func becomeFirstResponder() -> Bool {
      focus = NSApp.currentEvent?.modifierFlags.contains(.shift) == true ? buttons.last : buttons[trash ? 1 : 0]
      needsDisplay = true
      return true
    }
    override func resignFirstResponder() -> Bool {
      focus = nil
      needsDisplay = true
      return true
    }
    override func keyDown(with event: NSEvent) {
      if let focus, let i = buttons.firstIndex(where: { $0 === focus }) {
        if event.keyCode == 49 && focus.enabled { focus.activate(); return }
        if event.keyCode == 48 {
          let next = i + (event.modifierFlags.contains(.shift) ? -1 : 1)
          if buttons.indices.contains(next), !trash || next != 0 {
            self.focus = buttons[next]
            scrollToVisible(buttons[next].frame)
            needsDisplay = true
            return
          }
        }
      }
      super.keyDown(with: event)
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { updateTaskBacking { paint(bounds) } }
    override func draw(_ dirtyRect: NSRect) { paint(dirtyRect) }

    private func paint(_ dirtyRect: NSRect) {
      guard buttons.count >= 2 else { return }
      if let caption, let text = caption.label, dirtyRect.intersects(caption.frame) {
        // Direct caption drawing caused a large allocation during the
        // first transaction flush. Keep only a label-sized backing image.
        let rect = caption.frame
        if captionImage?.size != rect.size {
          captionImage = NSImage(size: rect.size, flipped: true) { _ in
            text.draw(at: .zero)
            return true
          }
        }
        captionImage?.draw(in: rect)
      }
      for b in buttons where dirtyRect.intersects(b.frame) {
        if b === buttons[hasPriority ? 2 : 1], identifierLabel != nil || parentLabel != nil || badges != nil {
          let x = titleFrame.minX
          func line(_ text: NSAttributedString?, _ y: CGFloat) {
            text?.draw(with: CGRect(x: x, y: y, width: titleFrame.width, height: 13),
              options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
          }
          line(identifierLabel, 12)
          b.label?.draw(with: titleFrame, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
          line(parentLabel, titleFrame.maxY + 5)
          line(badges, titleFrame.maxY + (parentLabel == nil ? 5 : 22))
        } else {
          b.draw(hovered: b === hovered, pressed: b === down, cardHovered: cardHovered || focus === b, dark: isDark)
        }
        if b === focus {
          NSGraphicsContext.saveGraphicsState()
          NSFocusRingPlacement.only.set()
          NSBezierPath(roundedRect: b.frame, xRadius: b.capsule ? 12 : 3, yRadius: b.capsule ? 12 : 3).fill()
          NSGraphicsContext.restoreGraphicsState()
        }
      }
    }

    override var isFlipped: Bool { true }
    private var buttons: [Trigger] = []
    private var trash = false
    private var hasPriority = false
    private var hoverOnlyLifecycle = false
    private var isDark = false
    private var rtl = false
    private var identifierLabel: NSAttributedString?
    private var parentLabel: NSAttributedString?
    private var badges: NSAttributedString?
    private var titleFrame = CGRect.zero
    private var hasDate = false
    private var caption: Trigger?
    private var captionImage: NSImage?
    private var created: Date?
    private var frames = [CGRect]()
    private var measured: CGSize?
    private var scale: CGFloat = 2

    // Symbol configurations are immutable. Bound the set of custom stage
    // colors and never cache a task, editor binding or label string.
    private struct Symbol: Hashable {
      let name: String
      let size: CGFloat
      let tint: NSColor
      let scheme: Bool
      let scale: CGFloat
    }
    private static var symbols: [Symbol: NSImage] = [:]
    private static let heading = NSFont.systemFont(ofSize: 14, weight: .medium)
    private static let callout = NSFont.systemFont(ofSize: 12)

    private func roundUp(_ n: CGFloat) -> CGFloat { ceil(n * scale) / scale }

    func configure(_ face: BoardFace, environment: BoardStyle, fields: BoardFields) {
      if focusTaskID != face.slot.id {
        if let window { WindowPointerRouter.geometryChanged(in: window) }
        window?.interaction.releasePress(self)
        MacDragController.shared.invalidatePress(for: self)
        clearHover()
      }
      focusTaskID = face.slot.id
      showMenu = environment.isEnabled ? face.showMenu : nil
      scale = environment.displayScale
      var next = 0
      func trigger(_ title: String, _ detail: String? = nil, action: @escaping () -> Void) -> Trigger {
        if next == buttons.count {
          let button = Trigger()
          button.acceptsActivation = { [weak self] in
            guard let self else { return false }
            return self.window?.interaction.permits(.activate, self) == true
          }
          button.setAccessibilityRole(.button)
          button.setAccessibilityParent(self)
          buttons.append(button)
        }
        let b = buttons[next]
        next += 1
        let tip = [title, detail].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
        if b.tip != tip {
          if down === b { window?.interaction.releasePress(self) }
          if hovered === b { clearHover() }
        }
        b.tip = tip
        b.setAccessibilityLabel(title)
        b.setAccessibilityValue(detail ?? "")
        b.activate = action
        b.enabled = environment.isEnabled
        b.setAccessibilityEnabled(b.enabled)
        return b
      }
      func image(_ name: String, size: CGFloat, tint: NSColor) -> NSImage? {
        let key = Symbol(name: name, size: size, tint: tint, scheme: environment.dark, scale: scale)
        if let result = Self.symbols[key] { return result }
        let color = tint == .secondaryLabelColor ? NSColor.secondaryLabelColor.withAlphaComponent(1) : tint
        let config = NSImage.SymbolConfiguration(pointSize: size, weight: .regular)
          .applying(.init(paletteColors: [color]))
          // Preserve the transparent checkmark inside a filled circle.
          .applying(.preferringMonochrome())
        let result = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config)
        if Self.symbols.count == 128 { Self.symbols.removeAll(keepingCapacity: true) }
        Self.symbols[key] = result
        return result
      }
      let row = face.row
      let closed = row.completed != nil || row.canceled != nil
      isDark = environment.dark
      rtl = environment.rtl
      trash = row.trashed
      // On board cards, omit empty priority placeholders so simple cards stay uncluttered.
      hasPriority = !trash && fields.properties.contains(.priority) && (row.priority ?? 0) > 0
      // When grouped by status, the column heading already communicates status;
      // reveal the completion/status control on hover/focus instead of repeating it on every resting card.
      hoverOnlyLifecycle = !trash && fields.columnStage != nil && !closed
      identifierLabel = fields.identifier
      parentLabel = fields.parent
      badges = fields.badges
      if hasPriority {
        let glyph = fields.priorityGlyph
        let priority = trigger("Change priority: \(glyph.title)", action: {})
        priority.setAccessibilityLabel("Priority: \(glyph.title)")
        priority.symbol = TaskGlyphImages.priority(glyph, size: 12, scale: scale)
        priority.capsule = false
        priority.tintedTag = false
        priority.hoverOnly = false
        priority.fraction = environment.isEnabled ? 1 : 0.35
        priority.enabled = environment.isEnabled
        priority.key = TaskLinePriority.priority
        priority.active = face.editing == TaskLinePriority.priority
        priority.desiredWidth = 18
        priority.activate = { [weak priority, edit = face.edit] in
          if let priority { edit(.priority, priority.frame) }
        }
      }
      let statePresentation = fields.statePresentation
      let check = trigger(statePresentation.tooltip, action: {})
      completion = check
      check.setAccessibilityLabel(statePresentation.accessibilityLabel)
      check.capsule = false
      check.tintedTag = false
      check.hoverOnly = hoverOnlyLifecycle
      check.key = nil
      check.activate = { [weak check, edit = face.edit, toggle = face.toggle] in
        switch statePresentation.interaction {
        case .toggleCompletion:
          toggle()
        case .selectWorkflowStatus:
          if let check { edit(.status, check.frame) }
        }
      }
      let lifecycleTint: NSColor = if statePresentation.isCompleted {
        boardColor(HaruColors.statusDone)
      } else if statePresentation.isCanceled {
        .secondaryLabelColor
      } else if statePresentation.isWorkflow && statePresentation.tint != .secondary {
        boardColor(statePresentation.tint)
      } else {
        .secondaryLabelColor
      }
      check.symbol = image(statePresentation.symbol, size: 15, tint: lifecycleTint)
      check.enabled = !trash && environment.isEnabled
      previewFields = fields
      let title = trigger(row.name, action: face.open)
      taskTitle = title
      title.capsule = false
      title.tintedTag = false
      title.hoverOnly = false
      title.key = nil
      title.setAccessibilityValue([identifierLabel?.string, parentLabel?.string, badges?.string].compactMap { $0 }.joined(separator: ", "))
      check.fraction = closed || (statePresentation.isWorkflow && statePresentation.tint != .secondary)
        ? 1 : NSColor.secondaryLabelColor.alphaComponent
      var attrs: [NSAttributedString.Key: Any] = [.font: Self.heading,
        .foregroundColor: closed || row.title.isEmpty ? NSColor.secondaryLabelColor : NSColor.labelColor]
      if closed {
        attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        attrs[.strikethroughColor] = NSColor.secondaryLabelColor
      }
      title.label = NSAttributedString(string: row.name, attributes: attrs)
      for chip in face.chips {
        let key = chip.id
        let button = trigger(chip.title, chip.value, action: {})
        button.activate = { [weak button, edit = face.edit] in
          if let button { edit(key, button.frame) }
        }
        let isTag = key == .labels
        button.capsule = false
        button.tintedTag = isTag
        button.hoverOnly = false
        let hasColor = chip.tint != .secondaryLabelColor
        button.tagTint = isTag && hasColor ? chip.tint : nil
        button.fraction = hasColor ? 1 : NSColor.secondaryLabelColor.alphaComponent
        button.key = key
        button.active = face.editing == key
        button.symbol = isTag ? nil : image(chip.icon, size: 11, tint: chip.tint)
        let text = chip.value ?? (chip.iconOnlyWhenEmpty ? nil : chip.title)
        let textColor: NSColor = if isTag && hasColor {
          boardColor(LabelAppearance.ink(Color(nsColor: chip.tint), dark: environment.dark,
            contrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast))
        } else { hasColor && key != .project ? chip.tint : .secondaryLabelColor }
        button.label = text.map { NSAttributedString(string: $0, attributes: [
          .font: NSFont.systemFont(ofSize: 11, weight: isTag ? .medium : .regular),
          .foregroundColor: textColor]) }
        button.labelSize = button.label?.size() ?? .zero
        if isTag {
          button.desiredWidth = min(148, max(24, roundUp(button.labelSize.width) + 12))
        } else {
          let iconWidth = button.symbol?.alignmentRect.width ?? 0
          let textWidth = text == nil ? 0 : roundUp(button.labelSize.width) + (iconWidth > 0 ? 4 : 0)
          button.desiredWidth = min(148, max(18, iconWidth + textWidth + 2))
        }
      }
      if face.expandable {
        let button = trigger(face.expanded ? String(localized: "Hide empty properties") :
          String(localized: "Add property"), action: face.expand)
        button.capsule = true
        button.fraction = face.expanded ? 1 : NSColor.secondaryLabelColor.alphaComponent
        button.key = nil
        button.active = false
        button.symbol = image(face.expanded ? "minus" : "plus", size: 12,
          tint: face.expanded ? boardColor(Kind.tasks.tint) : .secondaryLabelColor)
        button.label = nil
        button.desiredWidth = 24
      }
      if buttons.count > next {
        down = nil
        clearHover()
        buttons.removeLast(buttons.count - next)
        if let focus, !buttons.contains(focus) { self.focus = buttons.last }
      }
      captionImage = nil
      hasDate = face.created != nil
      if let date = face.created {
        let short = Calendar.current.isDate(date, equalTo: .now, toGranularity: .year)
        let day = short ? date.formatted(.dateTime.month().day()) : date.formatted(date: .abbreviated, time: .omitted)
        let label = String(localized: "Created \(day)", locale: environment.locale)
        let footer = caption ?? Trigger()
        footer.setAccessibilityRole(.staticText)
        footer.setAccessibilityParent(self)
        footer.setAccessibilityValue(label)
        footer.enabled = false
        if created != date && hovered === footer { clearHover() }
        created = date
        footer.label = NSAttributedString(string: label, attributes: [
          .font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.secondaryLabelColor])
        footer.labelSize = footer.label?.size() ?? .zero
        caption = footer
        setAccessibilityChildren(Array(buttons.dropFirst(trash ? 1 : 0)) + [footer])
      } else {
        if let caption, hovered === caption { clearHover() }
        created = nil
        caption = nil
        setAccessibilityChildren(Array(buttons.dropFirst(trash ? 1 : 0)))
      }
      measured = nil
      needsLayout = true
      needsDisplay = true
    }

    func setEditor(_ key: TaskLinePriority?) {
      for button in buttons { button.active = key != nil && button.key == key }
      needsDisplay = true
    }

    func measure(_ width: CGFloat) -> CGSize {
      if let measured, measured.width == width { return measured }
      frames.removeAll(keepingCapacity: true)
      let pad: CGFloat = 12
      let priorityLead: CGFloat = hasPriority ? 20 : 0
      let checkIndex = hasPriority ? 1 : 0
      let titleIndex = checkIndex + 1
      let checkSize: CGFloat = max(18, buttons[checkIndex].symbol?.alignmentRect.width ?? 0)
      let leadingCheck = !trash && !hoverOnlyLifecycle
      let titleX = pad + priorityLead + (leadingCheck ? checkSize + 7 : 0)
      let trailingReserve: CGFloat = hoverOnlyLifecycle ? (checkSize + 4) : 0
      let titleWidth = max(0, width - titleX - pad - trailingReserve)
      let size = buttons[titleIndex].label?.boundingRect(with: CGSize(width: titleWidth, height: 120),
        options: .usesLineFragmentOrigin).size ?? .zero
      let lineHeight = ceil(Self.heading.ascender - Self.heading.descender)
      let titleHeight = min(3 * lineHeight, roundUp(size.height))
      let extra = CGFloat([identifierLabel, parentLabel, badges].compactMap { $0 }.count) * 17
      titleFrame = CGRect(x: rtl ? pad + trailingReserve : titleX, y: identifierLabel == nil ? pad : pad + 17,
        width: titleWidth, height: titleHeight)
      if hasPriority { frames.append(CGRect(x: pad, y: pad + 1, width: 18, height: 18)) }
      if trash {
        frames.append(.zero)
      } else if hoverOnlyLifecycle {
        frames.append(CGRect(x: width - pad - checkSize, y: pad, width: checkSize, height: checkSize))
      } else {
        frames.append(CGRect(x: pad + priorityLead, y: pad, width: checkSize, height: checkSize))
      }
      frames.append(CGRect(x: titleX, y: pad, width: titleWidth, height: titleHeight + extra))
      var bottom = pad + max(leadingCheck ? checkSize : 0, titleHeight + extra)
      let trailingChips = buttons.dropFirst(titleIndex + 1)
      if !trailingChips.isEmpty {
        var x: CGFloat = pad
        var y = bottom + 8
        let chipHeight: CGFloat = 18
        for b in trailingChips {
          if x > pad && x + b.desiredWidth > width - pad { x = pad; y += chipHeight + 5 }
          frames.append(CGRect(x: x, y: y, width: b.desiredWidth, height: chipHeight))
          x += b.desiredWidth + 8
          bottom = y + chipHeight
        }
      }
      if hasDate { bottom += 8 + 13 }
      if rtl {
        for i in frames.indices { frames[i].origin.x = width - frames[i].maxX }
      }
      let result = CGSize(width: width, height: bottom + pad)
      measured = result
      return result
    }

    override func layout() {
      super.layout()
      guard buttons.count >= 2 else { return }
      _ = measure(bounds.width)
      if let caption {
        let size = caption.labelSize
        caption.frame = CGRect(x: 12, y: bounds.height - 12 - roundUp(size.height),
          width: min(max(0, bounds.width - 24), roundUp(size.width)), height: roundUp(size.height))
        if rtl { caption.frame.origin.x = bounds.width - 12 - caption.frame.width }
        caption.setAccessibilityFrameInParentSpace(CGRect(x: caption.frame.minX, y: 12,
          width: caption.frame.width, height: caption.frame.height))
      }
      for (i, button) in buttons.enumerated() {
        button.frame = frames[i]
        // Accessibility always uses a bottom-left origin, including
        // when the backing view draws top to bottom.
        let rect = frames[i]
        button.setAccessibilityFrameInParentSpace(CGRect(x: rect.minX, y: bounds.height - rect.maxY,
          width: rect.width, height: rect.height))
      }
    }
  }
}
#endif

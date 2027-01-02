#if TASKS && os(macOS)
import AppKit

private enum TaskMenuMetrics {
  static let rowHeight = HaruMetrics.Menu.rowHeight
  static let rowGap = HaruMetrics.Menu.padding / 2
  static let indent = HaruMetrics.Menu.padding * 2
  static let spacing = HaruMetrics.Menu.iconTextSpacing
  static let actionSize = HaruMetrics.minHitTarget
}

@MainActor final class TaskOrderControls: NSView {
  override var isFlipped: Bool { true }
  private let width: CGFloat
  private let sortLabel = NSTextField(labelWithString: String(localized: "Sort by"))
  private let groupLabel = NSTextField(labelWithString: String(localized: "Group by"))
  private let sort = HaruBoardPopup()
  private let grouping = HaruBoardPopup()
  private let sorts = ["", "priority", "date", "effort", "duration", "modified"]
  private let groupings = ["", "Tag", "Status", "Priority", "Project", "Section", "Milestone"]

  init(_ session: SidebarSession, width: CGFloat) {
    self.width = width
    super.init(frame: .zero)
    for label in [sortLabel, groupLabel] {
      label.font = HaruTypography.menuAction
      label.textColor = HaruColors.menuText
      label.lineBreakMode = .byTruncatingTail
      label.setAccessibilityElement(false)
      addSubview(label)
    }
    sort.options = [
      String(localized: "Default"), String(localized: "Priority"), String(localized: "Due date"),
      String(localized: "Effort"), String(localized: "Duration"), String(localized: "Modified"),
    ]
    sort.selection = sorts.firstIndex(of: session.criteria.sort ?? "") ?? 0
    sort.tip = String(localized: "Sort by")
    sort.onChange = { [weak self] index in
      guard let self, self.sorts.indices.contains(index) else { return }
      session.criteria.sort = index == 0 ? nil : self.sorts[index]
    }
    addSubview(sort)
    grouping.options = [String(localized: "Default")]
      + groupings.dropFirst().map { Kind.tasks.groupingDisplayName($0) }
    grouping.selection = groupings.firstIndex(of: session.criteria.grouping ?? "") ?? 0
    grouping.tip = String(localized: "Group by")
    grouping.onChange = { [weak self] index in
      guard let self, self.groupings.indices.contains(index) else { return }
      session.criteria.grouping = index == 0 ? nil : self.groupings[index]
    }
    addSubview(grouping)
  }
  required init?(coder: NSCoder) { fatalError("Programmatic task order controls") }

  var preferredHeight: CGFloat {
    TaskMenuMetrics.rowHeight * 2 + TaskMenuMetrics.rowGap
  }

  override func layout() {
    super.layout()
    let rtl = userInterfaceLayoutDirection == .rightToLeft
    let labelWidth = min(HaruMetrics.propertyLabelWidth, floor(bounds.width * 0.32))
    let controlX = labelWidth + TaskMenuMetrics.spacing
    let controlWidth = max(0, bounds.width - controlX)
    let rows: [(NSTextField, HaruBoardPopup)] = [(sortLabel, sort), (groupLabel, grouping)]
    for (index, pair) in rows.enumerated() {
      let y = CGFloat(index) * (TaskMenuMetrics.rowHeight + TaskMenuMetrics.rowGap)
      pair.0.frame = CGRect(x: rtl ? bounds.width - labelWidth : 0, y: y,
        width: labelWidth, height: TaskMenuMetrics.rowHeight)
      pair.1.frame = CGRect(x: rtl ? 0 : controlX, y: y, width: controlWidth,
        height: TaskMenuMetrics.rowHeight)
    }
  }
}

/// Native rule builder for the sidebar's contextual filter menu. Rows are
/// measured deterministically so the owning menu panel can size to its content
/// and resize in place when the active rule changes shape.
@MainActor final class TaskRuleControls: NSView {
  override var isFlipped: Bool { true }
  private let catalog: Catalog
  private let width: CGFloat
  private var rule: TaskRule?
  private var slots: [NSView] = []
  var onChange: ((TaskRule?) -> Void)?
  var onHeightChange: (() -> Void)?

  private static let fields = [
    "available", "blocked", "blocking", "waiting", "recurring", "parent", "subtask", "tag",
    "status", "collectionID", "milestoneID", "priority", "effort", "duration", "reserved", "date", "modified",
  ]
  private var fieldNames: [String] {
    [
      String(localized: "Available"), String(localized: "Blocked"), String(localized: "Blocking others"),
      String(localized: "Waiting"), String(localized: "Recurring"), String(localized: "Has subtasks"),
      String(localized: "Is a subtask"), String(localized: "Label"), String(localized: "Status"),
      String(localized: "List"), String(localized: "Milestone"), String(localized: "Priority"),
      String(localized: "Effort"), String(localized: "Duration"), String(localized: "Reserved minutes"),
      String(localized: "Due date"), String(localized: "Last modified"),
    ]
  }

  init(catalog: Catalog, width: CGFloat) {
    self.catalog = catalog
    self.width = width
    super.init(frame: CGRect(x: 0, y: 0, width: width, height: 0))
  }
  required init?(coder: NSCoder) { fatalError("Programmatic task rule controls") }

  var preferredHeight: CGFloat {
    guard !slots.isEmpty else { return 0 }
    return CGFloat(slots.count) * TaskMenuMetrics.rowHeight
      + CGFloat(max(0, slots.count - 1)) * TaskMenuMetrics.rowGap
  }

  func setRule(_ rule: TaskRule?) {
    self.rule = rule
    rebuild()
  }

  private func rebuild() {
    subviews.forEach { $0.removeFromSuperview() }
    slots.removeAll(keepingCapacity: true)
    if let rule {
      appendNode(rule, path: [], depth: 0)
      appendAction(String(localized: "Clear all conditions"), symbol: "trash", indent: 0) { [weak self] in
        self?.rule = nil
        self?.onChange?(nil)
        self?.rebuild()
      }
    } else {
      appendAction(String(localized: "Add custom condition"), symbol: "plus", indent: 0) { [weak self] in
        guard let self else { return }
        let next = TaskRule(op: "all", children: [TaskRule()])
        self.rule = next
        self.onChange?(next)
        self.rebuild()
      }
    }
    layoutSlots()
    onHeightChange?()
  }

  private func layoutSlots() {
    let step = TaskMenuMetrics.rowHeight + TaskMenuMetrics.rowGap
    var y: CGFloat = 0
    for slot in slots {
      slot.frame = CGRect(x: 0, y: y, width: width, height: TaskMenuMetrics.rowHeight)
      y += step
      slot.needsLayout = true
    }
    setFrameSize(CGSize(width: width, height: preferredHeight))
  }

  private func appendSlot(_ content: NSView, indent: CGFloat) {
    let slot = TaskRuleIndentSlot(content: content, indent: indent, width: width)
    slots.append(slot)
    addSubview(slot)
  }

  private func appendAction(_ title: String, symbol: String, indent: CGFloat, run: @escaping () -> Void) {
    let row = BoardMenuItem(title, symbol: symbol, click: run)
    row.onHover = { [weak row] in row?.keyboardHighlighted = true }
    row.onHoverEnd = { [weak row] in row?.keyboardHighlighted = false }
    appendSlot(row, indent: indent)
  }

  private func appendNode(_ node: TaskRule, path: [Int], depth: Int) {
    let indent = CGFloat(depth) * TaskMenuMetrics.indent
    if let children = node.children {
      let header = RuleGroupHeaderRow(
        width: width - indent, excluded: node.exclude, matchAny: node.op == "any",
        showsOptions: !path.isEmpty,
        onMatch: { [weak self] any in
          self?.mutate(at: path, structural: false) { $0.op = any ? "any" : "all" }
        },
        onAddCondition: { [weak self] in
          self?.mutate(at: path, structural: true) { $0.children?.append(TaskRule()) }
        },
        onOptions: { [weak self] button in self?.presentOptions(for: path, isGroup: true, from: button) }
      )
      appendSlot(header, indent: indent)
      for (index, child) in children.enumerated() {
        appendNode(child, path: path + [index], depth: depth + 1)
      }
    } else {
      appendLeaf(node, path: path, depth: depth)
    }
  }

  private func appendLeaf(_ node: TaskRule, path: [Int], depth: Int) {
    let indent = CGFloat(depth) * TaskMenuMetrics.indent
    let contentWidth = width - indent
    let names = fieldNames
    let fieldIndex = Self.fields.firstIndex(of: node.field) ?? 0
    let field = HaruBoardPopup()
    field.options = names
    field.selection = fieldIndex
    field.tip = String(localized: "Field")
    field.onChange = { [weak self] index in
      guard let self, Self.fields.indices.contains(index) else { return }
      let nextField = Self.fields[index]
      self.mutate(at: path, structural: true) { rule in
        rule.field = nextField
        rule.op = "is"
        rule.value = switch nextField {
        case "priority", "effort": "3"
        case "duration", "reserved": "15"
        case "status": "ready"
        case "date", "modified", "start", "planned": "0"
        default: ""
        }
      }
    }
    let options: BoardButton? = path.isEmpty ? nil : optionsButton(for: path, isGroup: false)
    appendSlot(RulePopupRow(
      width: contentWidth, popups: [field], leadingText: node.exclude ? String(localized: "Not") : nil,
      trailing: options, placeholderHint: String(localized: "Field")
    ), indent: indent)

    var valueChoices: [(String, String)] = []
    var valueLabel = String(localized: "Value")
    switch node.field {
    case "priority", "duration", "reserved", "effort", "date", "modified", "start", "planned":
      let isDate = ["date", "modified", "start", "planned"].contains(node.field)
      let codes = isDate ? ["is", "before", "through", "after", "empty"] : ["is", "min", "max", "empty"]
      let labels = isDate
        ? [String(localized: "On"), String(localized: "Before"), String(localized: "On or before"),
          String(localized: "After"), String(localized: "Unset")]
        : [String(localized: "Is"), String(localized: "At least"), String(localized: "At most"),
          String(localized: "Unset")]
      let op = HaruBoardPopup()
      op.options = labels
      op.selection = codes.firstIndex(of: node.op) ?? 0
      op.tip = String(localized: "Operator")
      op.onChange = { [weak self] index in
        guard codes.indices.contains(index) else { return }
        self?.mutate(at: path, structural: true) { $0.op = codes[index] }
      }
      appendSlot(RulePopupRow(width: contentWidth, popups: [op], placeholderHint: String(localized: "Operator")),
        indent: indent)
      if node.op == "empty" { return }
      if node.field == "priority" {
        valueLabel = String(localized: "Priority")
        valueChoices = [
          ("3", String(localized: "High")), ("2", String(localized: "Medium")), ("1", String(localized: "Low")),
        ]
      } else {
        let placeholder = isDate ? String(localized: "Days from today") : String(localized: "Amount")
        appendSlot(RuleTextRow(width: contentWidth, placeholder: placeholder, value: node.value,
          accessibilityLabel: placeholder) { [weak self] text in
            guard let value = Int(text) else { return }
            self?.mutate(at: path, structural: false) { $0.value = String(value) }
          }, indent: indent)
        return
      }
    case "tag", "collectionID":
      valueLabel = node.field == "tag" ? String(localized: "Label") : String(localized: "List")
      valueChoices = catalog.groups(node.field == "tag" ? .tag : .project).map { ($0.id, $0.name) }
    case "status":
      var seen = Set<String>()
      valueChoices = (Stage.standard + catalog.groups(.project).flatMap { $0.planning?.stages ?? [] })
        .filter { seen.insert($0.id).inserted }.map { ($0.id, $0.name) }
    case "milestoneID":
      valueChoices = catalog.groups(.project).flatMap { project in
        (project.planning?.milestones ?? []).map { ($0.id, project.name + " / " + $0.name) }
      }
    default:
      return
    }
    guard !valueChoices.isEmpty else { return }
    let choices = [("", String(localized: "Choose…"))] + valueChoices
    let value = HaruBoardPopup()
    value.options = choices.map(\.1)
    value.selection = choices.firstIndex { $0.0 == node.value } ?? 0
    value.tip = valueLabel
    value.onChange = { [weak self] index in
      guard choices.indices.contains(index) else { return }
      self?.mutate(at: path, structural: false) { $0.value = choices[index].0 }
    }
    appendSlot(RulePopupRow(width: contentWidth, popups: [value], placeholderHint: valueLabel), indent: indent)
  }

  private func optionsButton(for path: [Int], isGroup: Bool) -> BoardButton {
    let label = String(localized: "Condition options")
    let button = BoardButton("", symbol: "ellipsis.circle") {}
    button.alignment = .center
    button.setAccessibilityLabel(label)
    button.haruTip = .init(title: label)
    button.contentTintColor = HaruColors.menuSecondaryText
    button.click = { [weak self, weak button] in
      guard let button else { return }
      self?.presentOptions(for: path, isGroup: isGroup, from: button)
    }
    return button
  }

  private func presentOptions(for path: [Int], isGroup: Bool, from button: NSView) {
    guard let rule, let index = path.last else { return }
    let excluded = Self.node(in: rule, at: path)?.exclude == true
    let actions = [
      BoardAction(
        excluded ? String(localized: "Include") : String(localized: "Exclude"), "minus.circle"
      ) { [weak self] in
        self?.mutate(at: path, structural: true) { $0.exclude.toggle() }
      },
      BoardAction(
        isGroup ? String(localized: "Remove group") : String(localized: "Remove condition"), "trash"
      ) { [weak self] in
        guard let self else { return }
        let parent = Array(path.dropLast())
        self.mutate(at: parent, structural: true) { $0.children?.remove(at: index) }
      },
    ]
    BoardPanel.presentContextMenu(
      actions, at: CGPoint(x: 0, y: button.bounds.height), in: button,
      width: HaruMetrics.Menu.compactWidth)
  }

  private func mutate(at path: [Int], structural: Bool, _ body: (inout TaskRule) -> Void) {
    guard var current = rule else { return }
    current = Self.updating(current, at: path, body)
    rule = current
    onChange?(current)
    if structural { rebuild() }
  }

  private static func node(in rule: TaskRule, at path: [Int]) -> TaskRule? {
    var current = rule
    for index in path {
      guard let children = current.children, children.indices.contains(index) else { return nil }
      current = children[index]
    }
    return current
  }

  private static func updating(
    _ rule: TaskRule, at path: [Int], _ body: (inout TaskRule) -> Void
  ) -> TaskRule {
    var copy = rule
    if let first = path.first {
      if copy.children == nil { copy.children = [] }
      if copy.children!.indices.contains(first) {
        copy.children![first] = updating(copy.children![first], at: Array(path.dropFirst()), body)
      }
    } else {
      body(&copy)
    }
    return copy
  }
}

private final class TaskRuleIndentSlot: NSView {
  let content: NSView
  let indent: CGFloat
  override var isFlipped: Bool { true }

  init(content: NSView, indent: CGFloat, width: CGFloat) {
    self.content = content
    self.indent = indent
    super.init(frame: CGRect(x: 0, y: 0, width: width, height: TaskMenuMetrics.rowHeight))
    addSubview(content)
  }
  required init?(coder: NSCoder) { fatalError("Programmatic rule slot") }

  override func layout() {
    super.layout()
    content.frame = CGRect(x: indent, y: 0, width: max(0, bounds.width - indent),
      height: bounds.height)
  }
  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    guard indent > 0 else { return }
    HaruColors.accent.withAlphaComponent(0.35).setFill()
    NSRect(x: indent - HaruMetrics.Menu.padding, y: 2, width: 2, height: max(0, bounds.height - 4)).fill()
  }
}

private final class RulePopupRow: NSView {
  override var isFlipped: Bool { true }
  private let width: CGFloat
  private let popups: [HaruBoardPopup]
  private let leading: NSTextField?
  private let trailing: BoardButton?
  private let gap = TaskMenuMetrics.spacing
  private let buttonSize = TaskMenuMetrics.actionSize

  init(
    width: CGFloat, popups: [HaruBoardPopup], leadingText: String? = nil,
    trailing: BoardButton? = nil, placeholderHint: String
  ) {
    self.width = width
    self.popups = popups
    self.trailing = trailing
    if let leadingText {
      let label = NSTextField(labelWithString: leadingText)
      label.font = HaruTypography.menuHint
      label.textColor = HaruColors.validationWarning
      label.setAccessibilityElement(false)
      leading = label
    } else {
      leading = nil
    }
    super.init(frame: CGRect(x: 0, y: 0, width: width, height: TaskMenuMetrics.rowHeight))
    if let leading { addSubview(leading) }
    for popup in popups { addSubview(popup) }
    if let trailing { addSubview(trailing) }
    setAccessibilityRole(.group)
    setAccessibilityLabel(placeholderHint)
  }
  required init?(coder: NSCoder) { fatalError("Programmatic rule row") }

  override func layout() {
    super.layout()
    let rtl = userInterfaceLayoutDirection == .rightToLeft
    var left: CGFloat = 0
    var right = bounds.width
    if let leading {
      let textWidth = ceil((leading.stringValue as NSString).size(withAttributes: [.font: leading.font!]).width)
      let width = min(textWidth, max(0, bounds.width / 3))
      leading.frame = CGRect(x: rtl ? right - width : left, y: 0, width: width, height: bounds.height)
      if rtl { right -= width + gap } else { left += width + gap }
    }
    if let trailing {
      let x = rtl ? left : right - buttonSize
      trailing.frame = CGRect(x: x, y: round((bounds.height - buttonSize) / 2),
        width: buttonSize, height: buttonSize)
      if rtl { left += buttonSize + gap } else { right -= buttonSize + gap }
    }
    let available = max(0, right - left - gap * CGFloat(max(0, popups.count - 1)))
    let each = popups.isEmpty ? 0 : available / CGFloat(popups.count)
    for (index, popup) in popups.enumerated() {
      let offset = CGFloat(index) * (each + gap)
      popup.frame = CGRect(x: rtl ? right - offset - each : left + offset, y: 0,
        width: each, height: bounds.height)
    }
  }
}

private final class RuleGroupHeaderRow: NSView {
  override var isFlipped: Bool { true }
  private let width: CGFloat
  private let popup = HaruBoardPopup()
  private let matchLabel = NSTextField(labelWithString: String(localized: "Match"))
  private let notLabel: NSTextField?
  private let addButton = BoardButton("", symbol: "plus") {}
  private let options: BoardButton?
  private let onOptions: ((NSView) -> Void)?
  private let buttonSize = TaskMenuMetrics.actionSize
  private let gap = TaskMenuMetrics.spacing

  init(
    width: CGFloat, excluded: Bool, matchAny: Bool, showsOptions: Bool,
    onMatch: @escaping (Bool) -> Void, onAddCondition: @escaping () -> Void,
    onOptions: @escaping (NSView) -> Void
  ) {
    self.width = width
    self.onOptions = onOptions
    if excluded {
      let label = NSTextField(labelWithString: String(localized: "Not"))
      label.font = HaruTypography.menuHint
      label.textColor = HaruColors.validationWarning
      label.setAccessibilityElement(false)
      notLabel = label
    } else {
      notLabel = nil
    }
    if showsOptions {
      let label = String(localized: "Condition options")
      let button = BoardButton("", symbol: "ellipsis.circle") {}
      button.alignment = .center
      button.setAccessibilityLabel(label)
      button.haruTip = .init(title: label)
      button.contentTintColor = HaruColors.menuSecondaryText
      options = button
    } else {
      options = nil
    }
    super.init(frame: CGRect(x: 0, y: 0, width: width, height: TaskMenuMetrics.rowHeight))
    matchLabel.font = HaruTypography.menuAction
    matchLabel.textColor = HaruColors.menuSecondaryText
    matchLabel.lineBreakMode = .byTruncatingTail
    matchLabel.setAccessibilityElement(false)
    addSubview(matchLabel)
    popup.options = [String(localized: "Match all"), String(localized: "Match any")]
    popup.selection = matchAny ? 1 : 0
    popup.tip = String(localized: "Match")
    popup.onChange = { index in onMatch(index == 1) }
    addSubview(popup)
    addButton.alignment = .center
    let addLabel = String(localized: "Add condition")
    addButton.setAccessibilityLabel(addLabel)
    addButton.haruTip = .init(title: addLabel)
    addButton.contentTintColor = HaruColors.menuSecondaryText
    addButton.click = onAddCondition
    addSubview(addButton)
    if let notLabel { addSubview(notLabel) }
    if let options {
      addSubview(options)
      options.click = { [weak self, weak options] in
        guard let self, let options else { return }
        self.onOptions?(options)
      }
    }
  }
  required init?(coder: NSCoder) { fatalError("Programmatic rule group") }

  override func layout() {
    super.layout()
    let rtl = userInterfaceLayoutDirection == .rightToLeft
    var left: CGFloat = 0
    var right = bounds.width
    func textWidth(_ field: NSTextField) -> CGFloat {
      ceil((field.stringValue as NSString).size(withAttributes: [.font: field.font!]).width)
    }
    if let notLabel {
      let width = textWidth(notLabel)
      notLabel.frame = CGRect(x: rtl ? right - width : left, y: 0, width: width, height: bounds.height)
      if rtl { right -= width + gap } else { left += width + gap }
    }
    let matchWidth = textWidth(matchLabel)
    matchLabel.frame = CGRect(x: rtl ? right - matchWidth : left, y: 0, width: matchWidth, height: bounds.height)
    if rtl { right -= matchWidth + gap } else { left += matchWidth + gap }
    var buttons: [NSView] = [addButton]
    if let options { buttons.append(options) }
    for button in buttons {
      let x = rtl ? left : right - buttonSize
      button.frame = CGRect(x: x, y: round((bounds.height - buttonSize) / 2),
        width: buttonSize, height: buttonSize)
      if rtl { left += buttonSize + gap } else { right -= buttonSize + gap }
    }
    let popupWidth = max(0, right - left)
    popup.frame = CGRect(x: rtl ? right - popupWidth : left, y: 0, width: popupWidth, height: bounds.height)
  }
}

private final class RuleTextRow: NSView {
  override var isFlipped: Bool { true }
  private let width: CGFloat
  private let field: RuleTextField
  private let inset = HaruMetrics.Menu.rowInset

  init(width: CGFloat, placeholder: String, value: String, accessibilityLabel: String,
    onChange: @escaping (String) -> Void) {
    self.width = width
    field = RuleTextField(placeholder: placeholder, value: value, onChange: onChange)
    super.init(frame: CGRect(x: 0, y: 0, width: width, height: TaskMenuMetrics.rowHeight))
    field.setAccessibilityLabel(accessibilityLabel)
    addSubview(field)
  }
  required init?(coder: NSCoder) { fatalError("Programmatic rule value") }

  override func layout() {
    super.layout()
    field.frame = bounds.insetBy(dx: inset, dy: 2)
  }
}

private final class RuleTextField: NSTextField, NSTextFieldDelegate {
  var onChange: ((String) -> Void)?

  init(placeholder: String, value: String, onChange: @escaping (String) -> Void) {
    self.onChange = onChange
    super.init(frame: .zero)
    isBordered = false
    drawsBackground = false
    focusRingType = .none
    font = HaruTypography.menuAction
    textColor = HaruColors.menuText
    stringValue = value
    placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [
      .font: HaruTypography.menuAction, .foregroundColor: HaruColors.menuDisabledText,
    ])
    wantsLayer = true
    layer?.cornerRadius = HaruMetrics.Menu.rowRadius
    layer?.cornerCurve = .continuous
    layer?.masksToBounds = true
    delegate = self
    updateChrome()
  }
  required init?(coder: NSCoder) { fatalError("Programmatic rule text field") }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    updateChrome()
  }
  private func updateChrome() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer?.backgroundColor = HaruColors.surfaceInput.cgColor
      layer?.borderWidth = HaruMetrics.borderWidth
      layer?.borderColor = (currentEditor() != nil ? HaruColors.focusRing : HaruColors.menuBorder).cgColor
    }
  }
  override func becomeFirstResponder() -> Bool {
    let result = super.becomeFirstResponder()
    updateChrome()
    return result
  }
  override func resignFirstResponder() -> Bool {
    let result = super.resignFirstResponder()
    updateChrome()
    return result
  }
  func controlTextDidBeginEditing(_ obj: Notification) { updateChrome() }
  func controlTextDidEndEditing(_ obj: Notification) { updateChrome() }
  func controlTextDidChange(_ obj: Notification) { onChange?(stringValue) }
}
#endif

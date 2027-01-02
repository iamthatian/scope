#if TASKS && os(iOS)
import UIKit

class PhoneTaskSurface: UIView, UIDragInteractionDelegate, UIContextMenuInteractionDelegate {
  var menu: (() -> UIMenu)?
  var dragRows: (() -> [Todo])?
  var scope: DropPresentationID?
  var kind: TaskDragSourceKind = .other
  var suppressed = false { didSet { alpha = suppressed ? 0 : 1 } }
  private var token: UInt64?

  override init(frame: CGRect) {
    super.init(frame: frame)
    let drag = UIDragInteraction(delegate: self)
    drag.isEnabled = true
    addInteraction(drag)
    addInteraction(UIContextMenuInteraction(delegate: self))
  }
  required init?(coder: NSCoder) { nil }

  func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
    configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
    guard let menu, !Privacy.shared.locked else { return nil }
    return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in menu() }
  }

  func dragInteraction(_ interaction: UIDragInteraction, itemsForBeginning session: UIDragSession) -> [UIDragItem] {
    guard !Privacy.shared.locked, let rows = dragRows?(), !rows.isEmpty else { return [] }
    let value = rows.map(\.referenceText).joined(separator: "\n")
    let drag = DragSessionCoordinator.shared
    drag.beginTaskDrag(ids: rows.map(\.id), itemHeight: bounds.height, itemWidth: bounds.width,
      sourceKind: kind, sourceScope: scope)
    token = drag.session
    drag.localPayload = value
    drag.beginDragging()
    let item = UIDragItem(itemProvider: NSItemProvider(object: value as NSString))
    item.localObject = value
    return [item]
  }

  func dragInteraction(_ interaction: UIDragInteraction, sessionAllowsMoveOperation session: UIDragSession) -> Bool { true }

  func dragInteraction(_ interaction: UIDragInteraction, session: UIDragSession, didEndWith operation: UIDropOperation) {
    let drag = DragSessionCoordinator.shared
    guard token == drag.session else { return }
    token = nil
    drag.localPayload = nil
    drag.endDrag(committed: operation == .move || operation == .copy)
  }
}

final class PhoneBoardCard: PhoneTaskSurface {
  override func sizeThatFits(_ size: CGSize) -> CGSize {
    CGSize(width: size.width, height: suppressed ? 1 : arrange(size.width, place: false))
  }

  private let propertyEditor = PhoneTaskPropertyEditor()
  private let completion = UIButton(type: .system)
  private let detail = UIControl()
  private let identifier = UILabel(), title = UILabel(), parentName = UILabel()
  private let status = UILabel(), created = UILabel()
  private let strip = PhonePropertyStrip.Strip()
  private var source: TaskInlineProperties?
  private weak var tips: TooltipCoordinator?
  private var enabled = true
  private var expanded = false
  private var active: TaskLinePriority?
  private var controls = [PropertyControl]()
  private var open: (() -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .systemBackground
    layer.cornerRadius = 10
    layer.borderColor = UIColor.separator.cgColor
    layer.borderWidth = 0.5
    layer.shadowOpacity = 0.04
    layer.shadowOffset = CGSize(width: 0, height: 1)
    layer.shadowRadius = 2
    kind = .boardCard
    for view in [completion, detail, strip, created] as [UIView] { addSubview(view) }
    for label in [identifier, title, parentName, status] { detail.addSubview(label) }
    for label in [identifier, parentName, status, created] { label.textColor = .secondaryLabel }
    title.numberOfLines = 2
    title.lineBreakMode = .byTruncatingTail
    detail.isAccessibilityElement = true
    detail.accessibilityTraits = .button
    detail.addTarget(self, action: #selector(activate), for: .touchUpInside)
    completion.setPreferredSymbolConfiguration(.init(pointSize: 16), forImageIn: .normal)
    completion.imageView?.contentMode = .scaleAspectFit
    completion.addTarget(self, action: #selector(toggle), for: .touchUpInside)
    for view in [completion, detail, created] as [UIView] {
      view.isUserInteractionEnabled = true
      view.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
    }
  }
  required init?(coder: NSCoder) { nil }

  @objc private func hover(_ gesture: UIHoverGestureRecognizer) {
    guard let view = gesture.view, let source else { return }
    let id = ObjectIdentifier(view)
    if gesture.state == .began {
      let text = view === created ? source.row.created?.formatted(date: .long, time: .shortened)
        : view === detail ? source.row.name : completion.accessibilityHint
      if let text {
        tips?.request(id: id, content: .init(title: text, description: nil),
          anchorRect: view.convert(view.bounds, to: window))
      }
    } else if gesture.state == .ended || gesture.state == .cancelled {
      tips?.pointerExited(id: id)
    }
  }
  override func willMove(toWindow window: UIWindow?) {
    if window == nil {
      propertyEditor.dismiss()
      for view in [completion, detail, created] as [UIView] {
        tips?.invalidateTrigger(id: ObjectIdentifier(view))
      }
    }
    super.willMove(toWindow: window)
  }
  @objc private func activate() { open?() }
  @objc private func toggle() {
    guard let source, !Privacy.shared.locked, !source.row.trashed else { return }
    let presentation = source.w.statePresentation(for: source.row)
    switch presentation.interaction {
    case .toggleCompletion:
      if UIAccessibility.isReduceMotionEnabled { source.w.toggle(source.row) }
      else {
        UIView.transition(with: completion, duration: 0.16, options: .transitionCrossDissolve) {
          source.w.toggle(source.row)
        }
      }
    case .selectWorkflowStatus: break
    }
  }

  func update(_ value: TaskInlineProperties, enabled: Bool, tips: TooltipCoordinator?,
              _ open: @escaping () -> Void) {
    let row = value.row, w = value.w, properties = value.properties
    if source?.row.id != row.id { propertyEditor.dismiss(); active = nil; expanded = false }
    source = value
    self.enabled = enabled
    self.tips = tips
    self.open = open
    let closed = row.completed != nil || row.canceled != nil
    let statePresentation = w.statePresentation(for: row)
    if case .selectWorkflowStatus = statePresentation.interaction {
      completion.menu = UIMenu(children: w.availableStages(for: row).map { stage in
        UIAction(title: stage.name, image: UIImage(systemName: stage.symbol),
          state: statePresentation.stage?.id == stage.id ? .on : .off) { _ in
          if statePresentation.stage?.id != stage.id { w.change([row], "stage", .stage(stage)) }
        }
      })
      completion.showsMenuAsPrimaryAction = true
    } else {
      completion.menu = nil
      completion.showsMenuAsPrimaryAction = false
    }
    completion.isHidden = row.trashed
    completion.isEnabled = enabled && !Privacy.shared.locked
    completion.setImage(UIImage(systemName: statePresentation.symbol), for: .normal)
    completion.tintColor = statePresentation.nativeTint
    completion.accessibilityHint = statePresentation.tooltip
    completion.accessibilityLabel = statePresentation.accessibilityLabel
    let caption = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection)
    identifier.font = .monospacedDigitSystemFont(ofSize: caption.pointSize, weight: .regular)
    identifier.text = properties.contains(.identifier) ? w.catalog.identifier(for: row, inList: true) : nil
    title.font = .systemFont(ofSize: 14, weight: .medium)
    title.textColor = closed || row.title.isEmpty ? .secondaryLabel : .label
    title.attributedText = NSAttributedString(string: row.name, attributes: closed
      ? [.strikethroughStyle: NSUnderlineStyle.single.rawValue, .strikethroughColor: UIColor.secondaryLabel] : [:])
    func labeled(_ symbol: String, _ text: String, _ color: UIColor = .secondaryLabel) -> NSAttributedString {
      let attachment = NSTextAttachment()
      attachment.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(font: caption))?
        .withTintColor(color, renderingMode: .alwaysOriginal)
      let line = NSMutableAttributedString(attachment: attachment)
      line.append(NSAttributedString(string: "  " + text, attributes: [.font: caption, .foregroundColor: color]))
      return line
    }
    let parent = properties.contains(.parent) ? row.parentID.flatMap { w.item(UUID(uuidString: $0))?.name } : nil
    parentName.attributedText = parent.map { labeled("arrow.turn.down.right", $0) }
    let condition = properties.contains(.blocked) ? w.availability(for: row) : nil
    let progress = properties.contains(.subtasks) ? w.plan.children?[row.id.uuidString].map { "\($0[0])/\($0[1])" } : nil
    let line = NSMutableAttributedString()
    let waiting = condition?.title
    if let condition, condition != .blocked {
      line.append(labeled(condition.symbol, condition.title))
    } else if let waiting {
      let color = HaruColors.nativeBlocked
      let attachment = NSTextAttachment()
      let barrier = TaskBlockedGlyph.uiImage(size: 11, color: color)
      attachment.image = barrier
      attachment.bounds = CGRect(x: 0, y: -1.5, width: barrier.size.width, height: barrier.size.height)
      line.append(NSAttributedString(attachment: attachment))
      line.append(NSAttributedString(string: " " + waiting, attributes: [.font: caption, .foregroundColor: color]))
    }
    if let progress {
      if condition != nil { line.append(NSAttributedString(string: "  ", attributes: [.font: caption])) }
      line.append(labeled("checklist", progress))
    }
    status.attributedText = line
    detail.accessibilityIdentifier = "haru.board.\(row.id)"
    completion.accessibilityIdentifier = "haru.board.complete.\(row.id)"
    detail.accessibilityLabel = [identifier.text, row.name, parent, waiting, progress].compactMap { $0 }.joined(separator: ", ")
    created.font = caption
    created.text = nil
    if let date = row.created, properties.contains(.created) {
      let day = Calendar.current.isDate(date, equalTo: .now, toGranularity: .year)
        ? date.formatted(.dateTime.month().day()) : date.formatted(date: .abbreviated, time: .omitted)
      created.text = String(localized: "Created \(day)")
    }
    strip.isHidden = row.trashed
    configureStrip()
    if let active, !controls.contains(where: { $0.id == active }) { propertyEditor.dismiss() }
    setNeedsLayout()
  }

  private func configureStrip() {
    guard let source, !strip.isHidden else { controls = []; return }
    controls = PhonePropertyStrip.configure(strip, source: source, expanded: expanded,
      active: active, enabled: enabled && !Privacy.shared.locked, tooltip: tips) { [weak self] key, rect in
        guard let self, !Privacy.shared.locked else { return }
        if key == .add {
          self.expanded.toggle()
          self.configureStrip()
          self.setNeedsLayout()
          var parent = self.superview
          while let view = parent {
            if let collection = view as? UICollectionView {
              collection.collectionViewLayout.invalidateLayout()
              break
            }
            parent = view.superview
          }
          return
        }
        guard self.controls.contains(where: { $0.id == key }) else { return }
        self.propertyEditor.dismiss()
        self.active = key
        self.configureStrip()
        var anchor = rect
        if self.effectiveUserInterfaceLayoutDirection == .rightToLeft {
          anchor.origin.x += self.strip.bounds.width - rect.width
        }
        self.propertyEditor.show(key, library: source.w, row: source.row, from: self.strip, rect: anchor) {
          [weak self] in self?.active = nil; self?.configureStrip()
        }
      }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: 10).cgPath
    _ = arrange(bounds.width, place: true)
  }
  func arrange(_ width: CGFloat, place: Bool) -> CGFloat {
    let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
    let available = max(0, width - 22)
    let leading: CGFloat = completion.isHidden ? 0 : 28
    let textWidth = max(0, available - leading)
    var height: CGFloat = 0
    for label in [identifier, title, parentName, status] {
      let visible = label === title || !(label.text ?? "").isEmpty
      if place { label.isHidden = !visible }
      guard visible else { continue }
      if height > 0 { height += 6 }
      let h = ceil(label.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude)).height)
      if place { label.frame = CGRect(x: 0, y: height, width: textWidth, height: h) }
      height += h
    }
    if place {
      completion.frame = CGRect(x: rtl ? width - 31 : 11, y: 11, width: 20, height: 44)
      detail.frame = CGRect(x: rtl ? 11 : leading + 11, y: 11, width: textWidth, height: height)
    }
    var y = 11 + max(height, completion.isHidden ? 0 : 44)
    if !strip.isHidden {
      let size = strip.arrange(available, place: false)
      y += 8
      if place { strip.frame = CGRect(x: 11, y: y, width: available, height: size.height) }
      y += size.height
    }
    if created.text != nil {
      y += 8
      let h = ceil(created.font.lineHeight)
      if place { created.frame = CGRect(x: 11, y: y, width: available, height: h) }
      y += h
    } else if place { created.frame = .zero }
    return y + 11
  }
}
#endif

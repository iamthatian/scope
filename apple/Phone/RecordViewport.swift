import UIKit

/// A reused cell retains its labels and controls. Menus and property editors
/// are created on demand, outside the scroll and sizing paths.
final class PhoneRecordCell: UICollectionViewListCell, UIDragInteractionDelegate, UIDropInteractionDelegate, UIEditMenuInteractionDelegate {
  private weak var library: AppModel?
  private var rowID: UUID?
  private weak var tooltip: TooltipCoordinator?
  private var open: ((UUID) -> Void)?
  private lazy var actions = UIEditMenuInteraction(delegate: self)
  private var card = false
  private var selecting = false
  private var inset: CGFloat = 0
  private let detail = UIControl()
  private let title = UILabel()
  private let preview = UILabel()
  private let accessory = UIImageView()
  private var separatorIndent: NSLayoutConstraint!
  private var dragArea = CGRect.zero
  private var tooltipID: UUID?
  #if JOURNAL
    private let weekday = UILabel()
    private let day = UILabel()
    private let time = UILabel()
    private let thumbnail = UIImageView()
    private var imageKey: String?
    private var load: Task<Void, Never>?
    private var badges: [UILabel] = []
  #else
    private let pin = UIImageView()
    private let metadata = UILabel()
    private let folder = UILabel()
  #endif
  #if TASKS
    private let identifier = UILabel()
    private let duration = UILabel()
    private let completion = UIButton(type: .system)
    private let subtasks = UIButton(type: .system)
    private let strip = PhonePropertyStrip.Strip()
    private let propertyEditor = PhoneTaskPropertyEditor()
    private var controls: [PropertyControl] = []
    private var expanded = false
    private var active: TaskLinePriority?
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    automaticallyUpdatesBackgroundConfiguration = false
    backgroundConfiguration = .clear()
    contentView.addSubview(detail)
    separatorIndent = separatorLayoutGuide.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16)
    separatorIndent.isActive = true
    isAccessibilityElement = false
    detail.isAccessibilityElement = true
    detail.addTarget(self, action: #selector(activate), for: .touchUpInside)
    for view in [title, preview, accessory] as [UIView] { detail.addSubview(view) }
    preview.textColor = .secondaryLabel
    #if JOURNAL
      for view in [weekday, day, time, thumbnail] as [UIView] { detail.addSubview(view) }
      weekday.textAlignment = .center
      day.textAlignment = .center
      time.textColor = .secondaryLabel
      thumbnail.contentMode = .scaleAspectFill
      thumbnail.layer.cornerRadius = 7
      thumbnail.clipsToBounds = true
      thumbnail.backgroundColor = UIColor(HaruColors.primaryTone(opacity: 0.06))
    #else
      detail.addSubview(pin)
      detail.addSubview(folder)
      detail.addSubview(metadata)
      folder.textColor = .secondaryLabel
      metadata.textColor = .secondaryLabel
    #endif
    #if TASKS
      detail.addSubview(identifier)
      detail.addSubview(duration)
      identifier.textColor = .secondaryLabel
      duration.textColor = .secondaryLabel
      contentView.addSubview(completion)
      contentView.addSubview(subtasks)
      contentView.addSubview(strip)
      completion.addTarget(self, action: #selector(toggleTask), for: .touchUpInside)
      subtasks.addTarget(self, action: #selector(toggleSubtasks), for: .touchUpInside)
      subtasks.tintColor = .secondaryLabel
    #endif
    #if NOTES
      NotificationCenter.default.addObserver(self, selector: #selector(discardOffscreenText),
        name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
    #endif
    registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitLegibilityWeight.self,
                             UITraitDisplayScale.self, UITraitLayoutDirection.self]) {
      (cell: PhoneRecordCell, _: UITraitCollection) in
      cell.fittedLabels.removeAll(keepingCapacity: true)
      cell.setNeedsLayout()
    }
    let drag = UIDragInteraction(delegate: self)
    drag.isEnabled = true
    detail.addInteraction(drag)
    contentView.addInteraction(UIDropInteraction(delegate: self))
    contentView.addInteraction(actions)
    let hold = UILongPressGestureRecognizer(target: self, action: #selector(showActions(_:)))
    contentView.addGestureRecognizer(hold)
    let click = UITapGestureRecognizer(target: self, action: #selector(showActions(_:)))
    click.buttonMaskRequired = .secondary
    click.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
    contentView.addGestureRecognizer(click)
    if UIDevice.current.userInterfaceIdiom != .phone {
      contentView.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
    }
  }

  required init?(coder: NSCoder) { nil }

  #if NOTES
    private var needsText = false

    @objc private func discardOffscreenText() {
      guard window == nil, !needsText else { return }
      fittedLabels.removeAll()
      needsText = true
      for label in [title, preview, metadata, folder] {
        label.attributedText = nil
        label.text = nil
      }
      detail.accessibilityLabel = nil
      detail.accessibilityCustomActions = nil
    }
  #endif

  override func prepareForReuse() {
    super.prepareForReuse()
    fittedLabels.removeAll(keepingCapacity: true)
    clearHover()
    rowID = nil
    dragArea = .zero
    open = nil
    actions.dismissMenu()
    #if TASKS
      propertyEditor.dismiss()
      controls.removeAll(keepingCapacity: true)
      expanded = false
      active = nil
    #elseif JOURNAL
      load?.cancel()
      imageKey = nil
      thumbnail.image = nil
    #endif
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window == nil {
      actions.dismissMenu()
      clearHover()
      #if TASKS
        propertyEditor.dismiss()
      #endif
    }
    #if NOTES
      // A prefetched cell may return without prepareForReuse or another bind.
      if window != nil, needsText, let library, let row = library.item(rowID) {
        bind(library, row: row, card: card, enabled: detail.isEnabled, tooltip: tooltip, open: open)
      }
    #endif
  }

  @objc private func activate() {
    guard let rowID, library?.item(rowID) != nil else { return }
    open?(rowID)
  }

  @objc private func showActions(_ gesture: UIGestureRecognizer) {
    guard gesture.state == .began || (gesture is UITapGestureRecognizer && gesture.state == .ended) else { return }
    _ = presentActions()
  }

  private func presentActions() -> Bool {
    guard let row = library?.item(rowID), !row.trashed || selecting else { return false }
    actions.presentEditMenu(with: .init(identifier: row.id as NSUUID,
      sourcePoint: CGPoint(x: contentView.bounds.midX, y: contentView.bounds.midY)))
    return true
  }

  func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                           suggestedActions: [UIMenuElement]) -> UIMenu? {
    guard let w = library, let row = w.item(rowID), configuration.identifier as? UUID == row.id,
          !row.trashed || selecting else { return nil }
    let selected = selecting && w.selection.contains(row.id)
    let toggle = UIAction(title: selected ? String(localized: "Deselect") : String(localized: "Select"),
      image: UIImage(systemName: "checkmark.square")) { _ in w.toggleSelection(row.id, in: w.visible) }
    if selecting {
      let range = UIAction(title: String(localized: "Select through here"),
        image: UIImage(systemName: "arrow.up.and.down")) { _ in w.selectRange(to: row.id, in: w.visible) }
      return UIMenu(children: [range, toggle])
    }
    var items: [UIMenuElement] = []
    #if TASKS
      let closed = row.completed != nil || row.canceled != nil
      items.append(UIAction(title: closed ? String(localized: "Reopen") : String(localized: "Complete"),
        image: UIImage(systemName: closed ? "arrow.uturn.backward.circle" : "checkmark.circle")) { _ in w.toggle(row) })
      items.append(UIMenu(title: String(localized: "Change status"), image: UIImage(systemName: "circle.dashed"),
        children: w.availableStages(for: row).map { option in
          UIAction(title: option.name) { _ in w.change([row], "stage", .stage(option)) }
        }))
    #endif
    items.append(toggle)
    items.append(UIAction(title: String(localized: "Move to Trash"), image: UIImage(systemName: "trash"),
      attributes: .destructive) { _ in w.trash(row) })
    return UIMenu(children: items)
  }

  @objc private func hover(_ gesture: UIHoverGestureRecognizer) {
    guard gesture.state == .began, let row = library?.item(rowID) else {
      if gesture.state == .ended || gesture.state == .cancelled { clearHover() }
      return
    }
    var target: UIView = detail
    var label = row.name
    #if TASKS
      if completion.frame.contains(gesture.location(in: contentView)) {
        target = completion
        label = row.completed == nil && row.canceled == nil ? String(localized: "Complete") : String(localized: "Reopen")
      } else if subtasks.frame.contains(gesture.location(in: contentView)), !subtasks.isHidden {
        target = subtasks
        label = String(localized: "Show subtasks")
      }
    #endif
    if card { contentView.backgroundColor = UIColor.label.withAlphaComponent(0.045) }
    let id = UUID()
    tooltipID = id
    tooltip?.request(id: id, content: .init(title: label), anchorRect: target.convert(target.bounds, to: window))
  }

  private func clearHover() {
    guard let id = tooltipID else { return }
    tooltip?.invalidateTrigger(id: id)
    tooltipID = nil
    contentView.backgroundColor = .clear
  }

  func dragInteraction(_ interaction: UIDragInteraction, itemsForBeginning session: UIDragSession) -> [UIDragItem] {
    guard dragArea.contains(session.location(in: detail)), let current = library?.item(rowID) else { return [] }
    let ref = current.referenceText
    let scope = DropPresentationID(surface: "record-viewport")
    DragSessionCoordinator.shared.beginReferenceDrag(payload: ref, sourceScope: scope)
    DragSessionCoordinator.shared.beginDragging()
    let item = UIDragItem(itemProvider: NSItemProvider(object: ref as NSString))
    item.localObject = ref
    return [item]
  }

  func dragInteraction(_ interaction: UIDragInteraction, previewForLifting item: UIDragItem,
    session: UIDragSession) -> UITargetedDragPreview? {
    guard let payload = item.localObject as? String, payload == library?.item(rowID)?.referenceText,
      detail.window != nil, detail.bounds.width > 1, detail.bounds.height > 1 else { return nil }
    let parameters = UIDragPreviewParameters()
    #if NOTES
      parameters.backgroundColor = .systemBackground
    #else
      parameters.backgroundColor = .clear
    #endif
    parameters.visiblePath = UIBezierPath(roundedRect: detail.bounds,
      cornerRadius: DragDropTuning.previewCornerRadius)
    return UITargetedDragPreview(view: detail, parameters: parameters)
  }

  func dragInteraction(_ interaction: UIDragInteraction, session: UIDragSession,
    didEndWith operation: UIDropOperation) {
    DragSessionCoordinator.shared.endDrag(committed: operation == .copy || operation == .move)
  }

  func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
    guard let row = library?.item(rowID), !row.trashed, row.revision > 0 else { return false }
    if let local = session.items.first?.localObject as? String,
       local.caseInsensitiveCompare(row.referenceText) == .orderedSame { return false }
    return session.items.count == 1 && session.canLoadObjects(ofClass: NSString.self)
  }

  func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
    UIDropProposal(operation: dropInteraction(interaction, canHandle: session) ? .copy : .cancel)
  }

  func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
    guard dropInteraction(interaction, canHandle: session), let library, let rowID else { return }
    session.loadObjects(ofClass: NSString.self) { [weak library] values in
      guard let library, let row = library.item(rowID) else { return }
      guard let text = values.first as? String,
        text.caseInsensitiveCompare(row.referenceText) != .orderedSame else { return }
      _ = library.linkDropped([text], to: row)
    }
  }

  func bind(_ library: AppModel, row: Row, card: Bool, enabled: Bool, tooltip: TooltipCoordinator?,
            open: ((UUID) -> Void)?) {
    fittedLabels.removeAll(keepingCapacity: true)
    if rowID != row.id || selecting != library.selecting || self.card != card {
      actions.dismissMenu()
      clearHover()
      #if TASKS
        propertyEditor.dismiss()
        expanded = false
        active = nil
      #endif
    }
    #if NOTES
      needsText = false
    #endif
    self.library = library
    self.open = open
    self.card = card
    self.tooltip = tooltip
    selecting = library.selecting
    rowID = row.id
    let selected = selecting && library.selection.contains(row.id)
    let accent = UIColor(library.kind.tint)
    let accessible = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    var color = UIColor.clear
    inset = 0
    #if TASKS
      inset = 10 * CGFloat(min(accessible ? 1 : 3, library.plan.depth[row.id.uuidString] ?? 0))
      if library.highlighted == row.id { color = accent.withAlphaComponent(0.12) }
    #endif
    if selected && !card { color = accent.withAlphaComponent(0.14) }
    backgroundConfiguration?.backgroundColor = color
    detail.layer.cornerRadius = card ? 10 : 0
    let cardSelected = card && (selecting ? selected : library.selected == row.id)
    detail.backgroundColor = card
      ? (cardSelected ? accent.withAlphaComponent(0.16) : UIColor(HaruColors.secondaryTone(opacity: 0.08)))
      : .clear
    detail.isEnabled = enabled
    detail.accessibilityIdentifier = "haru.row.\(row.id)"
    detail.accessibilityTraits = selected || cardSelected ? [.button, .selected] : .button
    detail.accessibilityCustomActions = (row.trashed && !selecting) ? [] : [
      UIAccessibilityCustomAction(name: String(localized: "Show actions")) { [weak self] _ in
        self?.presentActions() ?? false
      }
    ]
    accessory.isHidden = card && !selecting
    accessory.tintColor = selecting ? (selected ? accent : .secondaryLabel) : .tertiaryLabel
    let image = selecting ? (selected ? "checkmark.square.fill" : "square") : "chevron.forward"
    #if TASKS
      let arrow = font(.caption1)
    #else
      let arrow = font(.footnote, .semibold)
    #endif
    accessory.image = symbol(image, selecting ? font(.title3) : arrow)
    preview.attributedText = nil
    preview.text = nil
    title.attributedText = nil
    title.text = row.name
    let match = library.searchPassage(row.id)
    #if JOURNAL
      configureJournal(library, row, match: match)
    #else
      pin.isHidden = !row.pinned
      pin.image = row.pinned ? symbol("pin.fill", font(card ? .headline : .caption1)) : nil
      pin.tintColor = card ? .label : accent
      metadata.text = nil
      folder.text = nil
      folder.attributedText = nil
      folder.font = font(.caption1)
      metadata.font = font(.caption1)
      preview.font = font(card ? .callout : .subheadline)
      #if TASKS
        configureTask(library, row, accessible: accessible)
        preview.numberOfLines = match == nil ? 1 : 2
        if match == nil && !row.body.isEmpty {
          let text = row.body.passage(matching: library.query)
          if let first = text.firstIndex(where: \.isNewline) {
            preview.text = String(text[..<first]) + (text.index(after: first) < text.endIndex ? "…" : "")
          } else { preview.text = text }
        }
      #else
        title.font = font(.headline)
        title.numberOfLines = 2
        preview.numberOfLines = card ? 4 : 2
        if match == nil { preview.text = row.listPreview(matching: library.query) }
        metadata.text = card ? row.modified.formatted(date: .abbreviated, time: .omitted) : row.modified.formatted(.dateTime.month().day())
        if !card, let id = row.collectionID { folder.attributedText = labeled("folder", library.catalog.label(id), font: folder.font) }
      #endif
      var labels = [String]()
      if row.pinned { labels.append(String(localized: "Pinned")) }
      #if TASKS
        if let id = identifier.text { labels.append(id) }
      #endif
      labels.append(row.name)
      if let body = match?.0 ?? preview.text { labels.append(body) }
      if let folderName = row.collectionID, !card { labels.append(library.catalog.label(folderName)) }
      if let info = metadata.text { labels.append(info) }
      detail.accessibilityLabel = labels.joined(separator: ", ")
    #endif
    if let (text, range) = match {
      let excerpt = NSMutableAttributedString(string: text, attributes: [.font: preview.font!, .foregroundColor: UIColor.secondaryLabel])
      excerpt.addAttributes([.font: font(.body, .bold), .foregroundColor: UIColor.label], range: range)
      preview.attributedText = excerpt
    }
    preview.isHidden = preview.text?.isEmpty != false
    if window != nil, abs(measure(width: bounds.width, place: false) - bounds.height) > 0.1 {
      invalidateIntrinsicContentSize()
    }
    setNeedsLayout()
  }

  private func font(_ style: UIFont.TextStyle, _ weight: UIFont.Weight? = nil, mono: Bool = false) -> UIFont {
    let base = UIFont.preferredFont(forTextStyle: style, compatibleWith: traitCollection)
    if mono { return .monospacedDigitSystemFont(ofSize: base.pointSize, weight: weight ?? .regular) }
    if let weight { return .systemFont(ofSize: base.pointSize, weight: weight) }
    return base
  }

  private func symbol(_ name: String, _ font: UIFont) -> UIImage? {
    UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(font: font))
  }

  private func labeled(_ icon: String, _ text: String, font: UIFont) -> NSAttributedString {
    let attachment = NSTextAttachment()
    attachment.image = symbol(icon, font)?.withTintColor(.secondaryLabel, renderingMode: .alwaysOriginal)
    let string = NSMutableAttributedString(attachment: attachment)
    string.append(NSAttributedString(string: "  " + text, attributes: [.font: font, .foregroundColor: UIColor.secondaryLabel]))
    return string
  }

  #if TASKS
    @objc private func toggleTask() {
      guard let library, let row = library.item(rowID), !row.trashed else { return }
      if library.statePresentation(for: row).interaction == .toggleCompletion { library.toggle(row) }
    }

    @objc private func toggleSubtasks() {
      guard let library, let rowID else { return }
      if !library.folded.insert(rowID).inserted { library.folded.remove(rowID) }
    }

    private func configureTask(_ w: TaskList, _ row: Todo, accessible: Bool) {
      let properties = w.listProperties
      let done = row.completed != nil
      let statePresentation = w.statePresentation(for: row)
      completion.setPreferredSymbolConfiguration(.init(font: font(.title2)), forImageIn: .normal)
      completion.setImage(UIImage(systemName: statePresentation.symbol), for: .normal)
      completion.tintColor = statePresentation.tint == .secondary ? .secondaryLabel : UIColor(statePresentation.tint)
      completion.isEnabled = !row.trashed && detail.isEnabled
      completion.accessibilityLabel = statePresentation.accessibilityLabel
      completion.showsMenuAsPrimaryAction = statePresentation.interaction == .selectWorkflowStatus
      completion.menu = completion.showsMenuAsPrimaryAction ? UIMenu(children: [
        UIDeferredMenuElement.uncached { [weak w, id = row.id] finish in
          guard let w, let current = w.item(id) else { finish([]); return }
          let selected = w.statePresentation(for: current).stage?.id
          finish(w.availableStages(for: current).map { stage in
            let image = UIImage(systemName: stage.symbol)?.withTintColor(UIColor(stage.tint), renderingMode: .alwaysOriginal)
            return UIAction(title: stage.name, image: image, state: selected == stage.id ? .on : .off) { _ in
              if selected != stage.id { w.change([current], "stage", .stage(stage)) }
            }
          })
        }
      ]) : nil
      if let counts = w.plan.children?[row.id.uuidString], counts.count == 2 {
        subtasks.isHidden = false
        let face = font(.caption1, mono: true)
        let disclosure = w.folded.contains(row.id) ? "arrowtriangle.forward.fill" : "arrowtriangle.down.fill"
        subtasks.setImage(UIImage(systemName: disclosure, withConfiguration: UIImage.SymbolConfiguration(pointSize: 8)), for: .normal)
        subtasks.titleLabel?.font = face
        subtasks.setTitle(properties.contains(.subtasks) ? " \(counts[0])/\(counts[1])" : nil, for: .normal)
        subtasks.accessibilityLabel = "\(counts[0]) of \(counts[1]) subtasks complete. Toggle subtasks"
      } else { subtasks.isHidden = true }
      identifier.font = font(.caption1, mono: true)
      identifier.text = row.trashed || properties.contains(.identifier)
        ? w.catalog.identifier(for: row, inList: true) : nil
      title.font = font(.body)
      title.numberOfLines = 0
      if done {
        title.attributedText = NSAttributedString(string: row.name,
          attributes: [.strikethroughStyle: NSUnderlineStyle.single.rawValue])
      }
      duration.font = font(.caption1, mono: true)
      duration.text = row.trashed ? row.estimate.map { "\($0) min" } : nil
      if row.trashed {
        if let id = row.collectionID { folder.attributedText = labeled("folder", w.catalog.label(id), font: folder.font) }
        let summary = TaskDates(row: row, scope: w.scope, sectionDate: w.headingDay(for: row))
        metadata.text = summary.summary
        metadata.font = font(.callout)
        metadata.numberOfLines = 0
        metadata.textColor = summary.overdue ? UIColor(HaruColors.statusOverdue) : .secondaryLabel
      }
      configureStrip(w, row)
    }

    private func configureStrip(_ w: TaskList, _ row: Todo) {
      let properties = w.listProperties
      strip.isHidden = row.trashed || properties.isEmpty
      guard !strip.isHidden else { controls.removeAll(); return }
      let enabled = detail.isEnabled && !w.selecting && !Privacy.shared.locked
      let source = TaskInlineProperties(w: w, row: row, properties: properties, inList: true)
      controls = PhonePropertyStrip.configure(strip, source: source, expanded: expanded,
        active: active, enabled: enabled, tooltip: tooltip) { [weak self] key, rect in self?.property(key, rect: rect) }
      if let active, !controls.contains(where: { $0.id == active }) { propertyEditor.dismiss() }
    }

    private func property(_ key: TaskLinePriority, rect: CGRect) {
      guard let library, let row = library.item(rowID), !library.selecting, !row.trashed, !Privacy.shared.locked else { return }
      if key == .add {
        expanded.toggle()
        configureStrip(library, row)
        invalidateIntrinsicContentSize()
        setNeedsLayout()
        return
      }
      guard controls.contains(where: { $0.id == key }) else { return }
      active = key
      configureStrip(library, row)
      var anchor = rect
      if effectiveUserInterfaceLayoutDirection == .rightToLeft {
        anchor.origin.x += strip.bounds.width - anchor.width
      }
      propertyEditor.show(key, library: library, row: row, from: strip, rect: anchor) { [weak self] in
        guard let self, let library = self.library, let row = library.item(self.rowID) else { return }
        self.active = nil
        self.configureStrip(library, row)
      }
    }
  #endif

  #if JOURNAL
    private func configureJournal(_ w: Diary, _ row: Entry, match: (String, NSRange)?) {
      let color: UIColor = Calendar.current.isDateInToday(row.date) ? UIColor(Kind.journal.tint) : .secondaryLabel
      weekday.font = font(.caption2, .semibold)
      weekday.text = row.date.formatted(.dateTime.weekday(.abbreviated))
      weekday.textColor = color
      day.font = font(.title3, .bold, mono: true)
      day.text = row.date.formatted(.dateTime.day())
      day.textColor = color
      time.font = font(.caption2, mono: true)
      time.text = row.date.formatted(date: .omitted, time: .shortened)
      title.font = font(.callout, .semibold)
      preview.font = font(.callout)
      preview.numberOfLines = 2
      let body = match?.0 ?? row.cleanPreview(matching: w.query)
      if match == nil { preview.text = twoLinePreview(body) }
      let moods = row.resolvedMoods
      let place = row.primaryPlaceLabel
      var description = [row.name, time.text ?? "", body]
      var count = 0
      func badge(_ value: String, mood: Bool, location: Bool = false) {
        if badges.count <= count {
          let label = UILabel()
          label.clipsToBounds = true
          badges.append(label)
          detail.addSubview(label)
        }
        let label = badges[count]
        count += 1
        label.isHidden = false
        label.font = font(.caption2, mood ? .medium : .regular)
        label.textColor = mood ? UIColor(Kind.journal.tint) : .secondaryLabel
        label.backgroundColor = mood ? UIColor(Kind.journal.tint.opacity(0.12)) : .clear
        label.textAlignment = mood ? .center : .natural
        label.attributedText = nil
        if location { label.attributedText = labeled("mappin", value, font: label.font) }
        else { label.text = value }
        description.append(value)
      }
      for item in moods.prefix(2) { badge(item.mood, mood: true) }
      if moods.count > 2 { badge("+\(moods.count - 2)", mood: false) }
      if let place, !place.isEmpty { badge(place, mood: false, location: true) }
      for label in badges.dropFirst(count) { label.isHidden = true }
      detail.accessibilityLabel = description.joined(separator: ", ")
      let key = row.orderedAttachments.first { $0.kind == .image }?.key
      thumbnail.isHidden = key == nil
      guard key != imageKey else { return }
      imageKey = key
      load?.cancel()
      thumbnail.image = nil
      guard let key else { return }
      let id = row.id
      let scale = traitCollection.displayScale
      load = Task { [weak self, weak w] in
        guard let w else { return }
        let image = await EntryThumbnail.load(key, id: id, from: w, scale: scale)
        guard !Task.isCancelled, self?.rowID == id, self?.imageKey == key, let image else { return }
        self?.thumbnail.image = UIImage(cgImage: image)
      }
    }
  #endif

  override func preferredLayoutAttributesFitting(_ attributes: UICollectionViewLayoutAttributes)
    -> UICollectionViewLayoutAttributes {
    guard let copy = attributes.copy() as? UICollectionViewLayoutAttributes else { return attributes }
    copy.size.height = measure(width: attributes.size.width, place: false)
    return copy
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    _ = measure(width: contentView.bounds.width, place: true)
  }

  // Fitting and placement share one measurement per label for the current binding.
  private var fittedLabels: [ObjectIdentifier: (limit: CGFloat, size: CGSize)] = [:]

  private func measure(width: CGFloat, place: Bool) -> CGFloat {
    guard width > 0 else { return 1 }
    let scale = max(traitCollection.displayScale, 1)
    func pixel(_ n: CGFloat) -> CGFloat { (n * scale).rounded() / scale }
    func size(_ label: UILabel, _ limit: CGFloat = 10000) -> CGSize {
      guard label.text?.isEmpty == false, limit > 0 else { return .zero }
      let key = ObjectIdentifier(label)
      if let hit = fittedLabels[key], hit.limit == limit { return hit.size }
      let fitted = label.sizeThatFits(CGSize(width: limit, height: .greatestFiniteMagnitude))
      let result = CGSize(width: min(limit, fitted.width), height: fitted.height)
      fittedLabels[key] = (limit, result)
      return result
    }
    let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
    var inside = width
    func put(_ view: UIView, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) {
      guard place else { return }
      let extent = view.superview === detail ? inside : width
      let left = rtl ? extent - x - w : x
      view.frame = CGRect(x: pixel(left), y: pixel(y), width: max(0, w), height: max(0, h))
    }
    let accessible = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    var left: CGFloat = card ? 0 : 16
    var margin: CGFloat = 8
    if #available(iOS 26, *) { margin = 15 }
    if card { margin = 0 }
    #if TASKS
      margin = 6
      left = 8 + inset
      let check = max(44, completion.imageView?.image?.size.width ?? 0)
      let toggle = subtasks.isHidden ? 0 : subtasks.sizeThatFits(.init(width: width, height: 44)).width
      left += check + 6
      if toggle > 0 { left += toggle + 6 }
    #endif
    if place && separatorIndent.constant != left { separatorIndent.constant = left }
    inside = max(0, width - left - (card ? 0 : 16))
    let arrow = accessory.image?.size ?? .zero
    let arrowWidth = selecting ? max(36, arrow.width) : arrow.width
    let gap: CGFloat = selecting ? 20 : 8
    #if TASKS
      let trailing: CGFloat = 0
    #else
      let trailing: CGFloat = selecting ? 0 : 2
    #endif
    let end = max(0, inside - (card ? 10 : arrowWidth + gap + trailing))
    var y: CGFloat = 0
    #if JOURNAL
      let stamp = max(32, max(size(weekday).width, size(day).width))
      let weekdayH = size(weekday).height
      let dayH = size(day).height
      put(weekday, 0, 0, stamp, weekdayH)
      put(day, 0, weekdayH + 2, stamp, dayH)
      if place { dragArea = weekday.frame.union(day.frame) }
      let start = stamp + 12
      let available = max(0, end - start - (thumbnail.isHidden ? 0 : 56))
      let clock = size(time, available)
      let lineWidth = max(0, available - clock.width - 10)
      let heading = size(title, lineWidth)
      let lineHeight = heading.height
      put(title, start, 0, heading.width, lineHeight)
      let baseline = max(0, (lineHeight-title.font.lineHeight)/2 + title.font.ascender - time.font.ascender)
      put(time, start + available - clock.width, baseline, clock.width, clock.height)
      y = max(lineHeight, baseline + clock.height)
      if !preview.isHidden {
        y += 4
        let text = size(preview, available)
        put(preview, start, y, text.width, text.height)
        y += text.height
      }
      var x = start
      var badgesH: CGFloat = 0
      for badge in badges where !badge.isHidden {
        let measured = size(badge)
        let mood = badge.textAlignment == .center
        let w = max(0, min(measured.width + (mood ? 12 : 0), start + available - x))
        let h = measured.height + (mood ? 4 : 0)
        if place { badge.layer.cornerRadius = mood ? h/2 : 0 }
        put(badge, x, y + 5 + (mood ? 0 : 2), w, h)
        x += w + 6
        badgesH = max(badgesH, h)
      }
      if badgesH > 0 { y += 5 + badgesH }
      if !thumbnail.isHidden { put(thumbnail, end - 44, 0, 44, 44); y = max(y, 44) }
      y = max(y, weekdayH + dayH + 2)
    #else
      #if TASKS
        let pad: CGFloat = 2
      #else
        let pad: CGFloat = card ? 10 : 4
      #endif
      let start: CGFloat = card ? 10 : 0
      let available = max(0, end - start)
      var tx = start
      let pinSize = pin.image?.size ?? .zero
      if !pin.isHidden { tx += pinSize.width + 8 }
      var right = card && selecting ? end - arrow.width - 6 : end
      #if TASKS
        let code = size(identifier, max(0, (end - tx) * 0.5))
        if code.width > 0 { tx += code.width + 8 }
        let estimate = size(duration, max(0, end - tx))
        if !accessible && estimate.width > 0 { right -= estimate.width + 8 }
      #endif
      let titleW = max(0, right - tx)
      let titleSize = size(title, titleW)
      let titleH = max(titleSize.height, pinSize.height)
      y = pad
      put(title, tx, y, titleSize.width, titleH)
      if place { dragArea = title.frame }
      if !pin.isHidden { put(pin, start, y + (titleH - pinSize.height)/2, pinSize.width, pinSize.height) }
      #if TASKS
        put(identifier, tx - code.width - 8, y + (titleH-code.height)/2, code.width, code.height)
        if !accessible { put(duration, end - estimate.width, y + (titleH-estimate.height)/2, estimate.width, estimate.height) }
      #endif
      y += titleH
      if !preview.isHidden {
        y += 6
        let text = size(preview, available)
        put(preview, start, y, text.width, text.height)
        y += text.height
      }
      let info = size(metadata, available)
      let group = size(folder, available)
      if card {
        y = max(150 - info.height, y + 16)
        put(metadata, start, y, info.width, info.height)
        y += info.height
      } else if accessible {
        for field in [folder, metadata] {
          let measured = size(field, available)
          if measured.height > 0 { y += 6 }
          put(field, start, y, available, measured.height)
          y += measured.height
        }
        #if TASKS
          if estimate.height > 0 { y += 6 }
          put(duration, start, y, available, estimate.height)
          y += estimate.height
        #endif
      } else {
        let space: CGFloat = group.width > 0 && info.width > 0 ? 8 : 0
        let groupW = min(group.width, max(0, available - info.width - space))
        let h = max(info.height, group.height)
        if h > 0 { y += 6 }
        put(folder, start, y, groupW, h)
        put(metadata, start + groupW + space, y, min(info.width, available - groupW - space), h)
        y += h
      }
      y += pad
    #endif
    let linkH = max(y, selecting ? 44 : 0)
    put(detail, left, margin, inside, linkH)
    if card && selecting {
      put(accessory, max(0, inside - 10 - arrow.width), 10, arrow.width, arrow.height)
    } else if !card {
      put(accessory, inside - trailing - (arrowWidth + arrow.width)/2,
        (linkH - arrow.height)/2, arrow.width, arrow.height)
    }
    var total = linkH
    #if TASKS
      if !strip.isHidden {
        let properties = strip.arrange(inside, place: false)
        put(strip, left, margin + linkH + 5, inside, properties.height)
        total += 5 + properties.height
      }
      total = max(total, check)
      put(completion, inset + 8, margin + (total - check)/2, check, check)
      if toggle > 0 { put(subtasks, inset + 8 + check + 6, margin + (total - 44)/2, toggle, 44) }
      if place && linkH < check && strip.isHidden { put(detail, left, margin + (total - linkH)/2, inside, linkH) }
    #endif
    return max(44, pixel(2 * margin + total))
  }
}

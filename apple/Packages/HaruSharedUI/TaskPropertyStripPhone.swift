#if TASKS && os(iOS)
  import SwiftUI
  import UIKit

  @MainActor struct PhonePropertyStrip {
    let source: TaskInlineProperties
    let expanded: Bool

    fileprivate struct Item: Hashable {
      let key: TaskLinePriority
      let title: String
      let value: String?
      let text: String?
      let icon: String?
      var glyph: TaskPriorityGlyph? = nil
      let tint: Color
      var caption = false
    }

    private func descriptors(_ chips: [PropertyControl]) -> [Item] {
      var items = chips.map { chip in
        Item(
          key: chip.id, title: chip.title, value: chip.value,
          text: chip.value ?? (chip.iconOnlyWhenEmpty ? nil : chip.title), icon: chip.icon,
          glyph: chip.priorityGlyph, tint: chip.tint)
      }
      let row = source.row
      let properties = source.properties
      let w = source.w
      if source.inList {
        if properties.contains(.blocked), let condition = w.availability(for: row) {
          let title = condition.title
          items.append(
            Item(
              key: .blocked, title: title, value: nil, text: title, icon: condition.symbol,
              tint: HaruColors.statusWaiting, caption: true))
        }
        if w.isFlatSubtaskView, properties.contains(.parent), let id = row.parentID,
          let title = w.item(UUID(uuidString: id))?.name
        {
          items.append(
            Item(
              key: .parent, title: title, value: nil, text: title, icon: "arrow.turn.down.right",
              tint: .secondary, caption: true))
        }
        for detail in TaskRowDetail.resolve(row, properties: properties, grouping: w.filter.grouping, history: w.isHistory) {
          items.append(Item(key: .secondary, title: detail.key.title, value: detail.value,
            text: detail.value, icon: detail.icon, tint: .secondary, caption: true))
        }
        if properties.contains(.recurrence), row.recurrence != nil {
          items.append(Item(key: .secondary, title: TaskPropertyKey.recurrence.title, value: nil,
            text: nil, icon: "repeat", tint: .secondary, caption: true))
        }
        if properties.contains(.reminder), row.reminder != nil || row.placeAlert != nil {
          items.append(Item(key: .secondary, title: TaskPropertyKey.reminder.title, value: nil,
            text: nil, icon: row.placeAlert == nil ? "bell" : "location", tint: .secondary, caption: true))
        }
        if properties.contains(.created), let date = row.created {
          let short = Calendar.current.isDate(date, equalTo: .now, toGranularity: .year)
          let day =
            short
            ? date.formatted(.dateTime.month().day())
            : date.formatted(date: .abbreviated, time: .omitted)
          items.append(
            Item(
              key: .created, title: date.formatted(date: .long, time: .shortened), value: nil,
              text: String(localized: "Created \(day)"), icon: nil, tint: .secondary, caption: true)
          )
        }
      }
      if source.hasEmptyProperties {
        items.append(
          Item(
            key: .add,
            title: expanded
              ? String(localized: "Hide empty properties") : String(localized: "Add property"),
            value: nil, text: nil, icon: expanded ? "minus" : "plus",
            tint: expanded ? Kind.tasks.tint : .secondary))
      }
      return items
    }

    static func configure(_ strip: Strip, source: TaskInlineProperties, expanded: Bool,
      active: TaskLinePriority?, enabled: Bool, tooltip: TooltipCoordinator?,
      action: @escaping (TaskLinePriority, CGRect) -> Void
    ) -> [PropertyControl] {
      let chips = source.propertyChips(showEmpty: expanded, properties: source.properties)
      let items = PhonePropertyStrip(source: source, expanded: expanded).descriptors(chips)
      strip.action = action
      strip.tooltip = tooltip
      strip.isUserInteractionEnabled = enabled
      strip.alpha = enabled ? 1 : 0.55
      while strip.buttons.count > items.count { strip.buttons.removeLast().removeFromSuperview() }
      for (index, item) in items.enumerated() {
        if index == strip.buttons.count {
          let button = Chip(frame: .zero)
          strip.buttons.append(button)
          strip.addSubview(button)
        }
        let button = strip.buttons[index]
        button.apply(item, traits: strip.traitCollection)
        button.isEnabled = enabled && !item.caption
        button.isSelected = item.key == active
      }
      strip.setNeedsLayout()
      return chips
    }

    final class Strip: UIView {
      var action: ((TaskLinePriority, CGRect) -> Void)?
      weak var tooltip: TooltipCoordinator?
      fileprivate var buttons: [Chip] = []
      override func layoutSubviews() {
        super.layoutSubviews()
        _ = arrange(bounds.width, place: true)
      }
      func arrange(_ width: CGFloat, place: Bool) -> CGSize {
        var first = 0
        var y: CGFloat = 0
        var widest: CGFloat = 0
        while first < buttons.count {
          var last = first
          var x: CGFloat = 0
          var height: CGFloat = 0
          while last < buttons.count {
            let size = buttons[last].size
            let start = last == first ? 0 : x + 4
            if last > first && start + size.width > width { break }
            x = start + size.width
            height = max(height, size.height)
            last += 1
          }
          if first > 0 { y += 5 }
          if place {
            var offset: CGFloat = 0
            for i in first..<last {
              let size = buttons[i].size
              let left =
                effectiveUserInterfaceLayoutDirection == .rightToLeft
                ? width - offset - size.width : offset
              buttons[i].frame = CGRect(
                origin: CGPoint(x: left, y: y + (height - size.height) / 2), size: size)
              offset += size.width + 4
            }
          }
          widest = max(widest, x)
          y += height
          first = last
        }
        return CGSize(width: min(width, widest), height: y)
      }
    }

    fileprivate final class Chip: UIControl {
      private var item: Item?
      private var symbol: UIImage?
      private var text: NSAttributedString?
      private var font: UIFont?
      private var hovering = false
      var size: CGSize = .zero
      private var strip: Strip? { superview as? Strip }
      override var isSelected: Bool { didSet { if isSelected != oldValue { updateImage() } } }
      override var isHighlighted: Bool { didSet { updateImage() } }

      override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        isAccessibilityElement = true
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self,
          UITraitDisplayScale.self, UITraitLayoutDirection.self]) { (button: Chip, _: UITraitCollection) in
          button.updateImage()
        }
        addTarget(self, action: #selector(activate), for: .touchUpInside)
        if UIDevice.current.userInterfaceIdiom != .phone {
          addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
        }
      }
      required init?(coder: NSCoder) { nil }
      @objc private func activate() {
        guard isEnabled, let item, let strip else { return }
        var rect = frame
        if strip.effectiveUserInterfaceLayoutDirection == .rightToLeft {
          rect.origin.x = rect.maxX - strip.bounds.width
        }
        strip.action?(item.key, rect)
      }
      override func accessibilityActivate() -> Bool {
        guard isEnabled else { return false }
        activate()
        return true
      }
      @objc private func hover(_ recognizer: UIHoverGestureRecognizer) {
        guard let item else { return }
        let id = ObjectIdentifier(self)
        if recognizer.state == .began {
          hovering = true
          strip?.tooltip?.request(
            id: id, content: .init(title: item.title, description: item.value),
            anchorRect: convert(bounds, to: window))
        } else if recognizer.state == .ended || recognizer.state == .cancelled {
          hovering = false
          strip?.tooltip?.pointerExited(id: id)
        }
        updateImage()
      }
      override func willMove(toWindow newWindow: UIWindow?) {
        if newWindow == nil && hovering {
          strip?.tooltip?.invalidateTrigger(id: ObjectIdentifier(self))
          hovering = false
        }
        super.willMove(toWindow: newWindow)
      }

      func apply(_ next: Item, traits: UITraitCollection) {
        let style: UIFont.TextStyle = next.caption ? .caption1 : .callout
        let type = UIFont.preferredFont(forTextStyle: style, compatibleWith: traits)
        guard next != item || font != type else { return }
        item = next
        font = type
        accessibilityLabel = next.caption ? (next.text ?? next.title) : next.title
        accessibilityValue = next.value
        accessibilityTraits = next.caption ? .staticText : .button
        if next.key == .blocked && next.text == TaskAvailability.blocked.title {
          symbol = TaskBlockedGlyph.uiImage(size: 13, color: UIColor(next.tint))
        } else if let glyph = next.glyph {
          symbol = glyph.image(size: 14)
        } else {
          symbol = next.icon.flatMap {
            UIImage(systemName: $0, withConfiguration: UIImage.SymbolConfiguration(font: type))
          }
        }
        let color: UIColor = if next.key == .labels {
          UIColor { traits in
            UIColor(LabelAppearance.ink(next.tint, dark: traits.userInterfaceStyle == .dark,
              contrast: traits.accessibilityContrast == .high))
          }
        } else { next.caption ? UIColor(next.tint) : .secondaryLabel }
        text = next.text.map {
          NSAttributedString(string: $0, attributes: [.font: type, .foregroundColor: color])
        }
        let spacing: CGFloat = symbol != nil && text != nil ? (next.caption ? 8 : 4) : 0
        let width = (symbol?.size.width ?? 0) + spacing + ceil(text?.size().width ?? 0)
        if next.key == .add {
          size = CGSize(width: 24, height: 24)
        } else if next.caption {
          size = CGSize(
            width: next.key == .parent ? min(width, 140) : width, height: ceil(type.lineHeight))
        } else {
          size = CGSize(
            width: min(140, max(24, width + 12)), height: max(24, ceil(type.lineHeight)))
        }
        updateImage()
      }

      // Most cells have the same few status, priority and add controls.
      // Share immutable pixels, never the editor, row, or action.
      private struct Key: Hashable {
        let item: Item
        let font: UIFont
        let scale: CGFloat
        let dark, contrast, rtl, active: Bool
      }
      private static var images = [Key: CGImage]()
      private static var bytes = 0
      private func updateImage() {
        guard let item, let font, size.width > 0, size.height > 0 else { return }
        let traits = traitCollection
        let key = Key(item: item, font: font, scale: max(1, traits.displayScale),
          dark: traits.userInterfaceStyle == .dark, contrast: traits.accessibilityContrast == .high,
          rtl: effectiveUserInterfaceLayoutDirection == .rightToLeft,
          active: isSelected || isHighlighted || hovering)
        if let image = Self.images[key] { layer.contents = image; return }
        let format = UIGraphicsImageRendererFormat(for: traits)
        format.scale = key.scale
        let bounds = CGRect(origin: .zero, size: size)
        var result: CGImage?
        traits.performAsCurrent {
          result = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            self.paint(item, in: bounds)
          }.cgImage
        }
        guard let image = result else { return }
        let bytes = image.bytesPerRow * image.height
        if Self.bytes + bytes > 1_048_576 { Self.images.removeAll(); Self.bytes = 0 }
        if bytes <= 1_048_576 { Self.images[key] = image; Self.bytes += bytes }
        layer.contents = image
      }

      private func paint(_ item: Item, in bounds: CGRect) {
        if item.key == .labels {
          UIColor(item.tint).withAlphaComponent(LabelAppearance.opacity(
            dark: traitCollection.userInterfaceStyle == .dark, active: isHighlighted || hovering)).setFill()
          UIBezierPath(roundedRect: bounds, cornerRadius: 5).fill()
        } else if !item.caption {
          let capsule = UIBezierPath(
            roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerRadius: bounds.height / 2)
          if isSelected || isHighlighted || hovering {
            UIColor(HaruColors.primaryTone(opacity: 0.09)).setFill()
            capsule.fill()
          }
          UIColor(HaruColors.primaryTone(opacity: 0.12)).setStroke()
          capsule.stroke()
        }
        let inset: CGFloat = item.caption ? 0 : 6
        let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
        var start = inset
        if let symbol {
          let x =
            text == nil
            ? (bounds.width - symbol.size.width) / 2
            : rtl ? bounds.width - inset - symbol.size.width : inset
          symbol.withTintColor(UIColor(item.tint), renderingMode: .alwaysOriginal)
            .draw(at: CGPoint(x: x, y: (bounds.height - symbol.size.height) / 2))
          start += symbol.size.width + (item.caption ? 8 : 4)
        }
        if let text {
          let area = CGRect(
            x: rtl ? inset : start, y: (bounds.height - ceil(text.size().height)) / 2,
            width: max(0, bounds.width - inset - start), height: bounds.height)
          text.draw(
            with: area, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
        }
      }
    }
  }

  /// The visible cell owns dismissal. Resolve the task again at commit time so
  /// edits from another window cannot be overwritten by an old row snapshot.
  @MainActor final class PhoneTaskPropertyEditor: NSObject, UIPopoverPresentationControllerDelegate {
    private weak var panel: UINavigationController?
    private var closed: (() -> Void)?

    func show(_ key: TaskLinePriority, library: TaskList, row: Todo, from anchor: UIView, rect: CGRect,
              onDismiss: @escaping () -> Void) {
      dismiss()
      var next: UIResponder? = anchor
      while let responder = next, !(responder is UIViewController) { next = responder.next }
      guard let parent = next as? UIViewController, anchor.window != nil,
            parent.presentedViewController == nil else { onDismiss(); return }
      let body: UIViewController
      if key == .date {
        body = PhoneScheduleEditor(library: library, row: row) { [weak self] in self?.dismiss() }
      } else {
        body = PhoneTaskChoices(key, library: library, row: row) { [weak self] in self?.dismiss() }
      }
      let navigation = UINavigationController(rootViewController: body)
      navigation.modalPresentationStyle = .popover
      navigation.preferredContentSize = CGSize(width: 340, height: key == .date ? 490 : 420)
      navigation.popoverPresentationController?.sourceView = anchor
      navigation.popoverPresentationController?.sourceRect = rect
      navigation.popoverPresentationController?.delegate = self
      navigation.presentationController?.delegate = self
      navigation.popoverPresentationController?.adaptiveSheetPresentationController.detents = [.medium(), .large()]
      body.navigationItem.leftBarButtonItem = UIBarButtonItem(
        systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.dismiss() })
      panel = navigation
      closed = onDismiss
      parent.present(navigation, animated: true)
    }

    func dismiss() {
      let current = panel
      panel = nil
      let notify = closed
      closed = nil
      current?.dismiss(animated: false)
      notify?()
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
      if presentationController.presentedViewController === panel { dismiss() }
    }
  }

  private final class PhoneTaskChoices: UITableViewController, UISearchBarDelegate {
    private struct Choice {
      let title: String
      var symbol: String?
      var tint: UIColor?
      var selected = false
      let choose: () -> Void
    }

    private let key: TaskLinePriority
    private let w: TaskList
    private let id: UUID
    private var choices = [Choice]()
    private let search = UISearchBar()
    private var creating: String?

    private let close: () -> Void

    init(_ key: TaskLinePriority, library: TaskList, row: Todo, close: @escaping () -> Void) {
      self.close = close
      self.key = key
      w = library
      id = row.id
      super.init(style: .plain)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
      super.viewDidLoad()
      tableView.keyboardDismissMode = .onDrag
      if key == .priority { tableView.accessibilityIdentifier = "haru.priority.choices" }
      tableView.register(UITableViewCell.self, forCellReuseIdentifier: "option")
      if key == .project || key == .labels {
        search.delegate = self
        search.placeholder = key == .project ? String(localized: "Search projects…") : String(localized: "Search or create label…")
        search.sizeToFit()
        tableView.tableHeaderView = search
      }
      reload()
    }


    private func reload() {
      guard let row = w.item(id) else { close(); return }
      let query = (search.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      choices.removeAll(keepingCapacity: true)
      switch key {
      case .priority:
        title = TaskPropertyKey.priority.title
        for level in [3, 2, 1, 0] {
          let glyph = TaskPriorityGlyph(priority: level)
          choices.append(Choice(title: glyph.title, symbol: level == 0 ? "flag.slash" : "flag.fill",
            tint: UIColor(glyph.color), selected: (row.priority ?? 0) == level) { [weak self] in
            self?.commit { w, current in w.change([current], "priority", level == 0 ? nil : .number(level)) }
          })
        }
      case .estimate:
        title = TaskPropertyKey.estimate.title
        for minutes in [10, 15, 25, 30, 45, 60, 90, 120] {
          choices.append(Choice(title: formatTaskDuration(minutes), selected: row.estimate == minutes) { [weak self] in
            self?.commit { w, current in w.update(current.id) { $0.estimate = minutes } }
          })
        }
        if row.estimate != nil {
          choices.append(Choice(title: String(localized: "Clear estimate")) { [weak self] in
            self?.commit { w, current in w.update(current.id) { $0.estimate = nil } }
          })
        }
      case .effort:
        title = TaskPropertyKey.effort.title
        let scale = w.effectiveScale(for: row) == "Fibonacci" ? [1, 2, 3, 5, 8, 13] : [1, 2, 3, 4, 5]
        for points in [0] + scale {
          choices.append(Choice(title: points == 0 ? String(localized: "Clear effort") : "\(points) pt",
            selected: (row.effort ?? 0) == points) { [weak self] in
            self?.commit { w, current in w.update(current.id) { $0.effort = points == 0 ? nil : points } }
          })
        }
      case .milestone:
        title = TaskPropertyKey.milestone.title
        let options = [("", String(localized: "No milestone"))] + (w.project(row)?.milestones ?? []).map { ($0.id, $0.name) }
        for (id, name) in options {
          choices.append(Choice(title: name, selected: (row.milestoneID ?? "") == id) { [weak self] in
            self?.commit { w, current in w.change([current], "milestone", id.isEmpty ? nil : .project(id)) }
          })
        }
      case .project:
        title = TaskPropertyKey.project.title
        for option in w.destinationOptions() where query.isEmpty ||
          ([option.title] + option.keywords).contains(where: { $0.localizedCaseInsensitiveContains(query) }) {
          let target = option.id == "__inbox__" ? nil : option.id
          choices.append(Choice(title: option.parentID == nil ? option.title : w.catalog.label(option.id),
            symbol: option.systemImage, tint: option.color.map { UIColor($0) }, selected: target == row.collectionID) { [weak self] in
            self?.commit { w, current in if target != current.collectionID { w.assign(current, to: target) } }
          })
        }
      case .labels:
        title = TaskPropertyKey.labels.title
        if let creating {
          title = String(localized: "Choose color")
          choices.append(Choice(title: creating, symbol: "chevron.left") { [weak self] in
            self?.creating = nil
            self?.reload()
          })
          for color in TagColor.quick {
            choices.append(Choice(title: color.label, symbol: "circle.fill", tint: UIColor(color.swiftUIColor)) { [weak self] in
              self?.create(creating, color: color)
            })
          }
        } else {
          let labels = w.catalog.labels()
          for tag in labels where query.isEmpty || tag.name.localizedCaseInsensitiveContains(query)
            || w.catalog.label(tag.id).localizedCaseInsensitiveContains(query) {
            choices.append(Choice(title: w.catalog.label(tag.id), symbol: tag.color == nil ? "tag" : "circle.fill",
              tint: TagColor.resolved(tag.color).map { UIColor($0) }, selected: row.tagIDs?.contains(tag.id) == true) { [weak self] in
              self?.toggle(tag)
            })
          }
          if !query.isEmpty && !labels.contains(where: { $0.name.localizedCaseInsensitiveCompare(query) == .orderedSame }) {
            choices.append(Choice(title: String(localized: "Create “\(query)”"), symbol: "plus") { [weak self] in
              self?.search.resignFirstResponder()
              self?.creating = query
              self?.reload()
            })
          }
          choices.append(Choice(title: String(localized: "Manage labels…"), symbol: "gearshape") { [weak self] in
            guard let self else { return }
            close()
            w.managingLabels = true
          })
        }
      default: break
      }
      tableView.reloadData()
    }

    private func commit(_ change: (TaskList, Todo) -> Void) {
      if let row = w.item(id), !row.trashed, !Privacy.shared.locked { change(w, row) }
      close()
    }

    private func create(_ name: String, color: TagColor) {
      guard !Privacy.shared.locked, let tag = w.createTag(LabelCreationRequest(name: name, colorID: color.rawValue)) else {
        navigationItem.prompt = w.error ?? String(localized: "Couldn’t assign this label.")
        return
      }
      creating = nil
      search.text = ""
      if w.item(id)?.tagIDs?.contains(tag.id) == true { reload() } else { toggle(tag) }
    }

    private func toggle(_ tag: CollectionRecord) {
      guard let row = w.item(id), !row.trashed, !Privacy.shared.locked else { close(); return }
      let applied = row.tagIDs?.contains(tag.id) == true
      navigationItem.prompt = w.organize([row], applied ? "untag" : "tag", name: tag.id)
        ? nil : w.error ?? String(localized: "Couldn’t assign this label.")
      reload()
    }

    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
      creating = nil
      navigationItem.prompt = nil
      reload()
    }

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
      let query = (searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      guard !query.isEmpty else { return }
      if let match = choices.first(where: { $0.title.localizedCaseInsensitiveCompare(query) == .orderedSame })
        ?? choices.first(where: { $0.symbol == "plus" }) ?? choices.first { match.choose() }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { choices.count }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
      let cell = tableView.dequeueReusableCell(withIdentifier: "option", for: indexPath)
      let option = choices[indexPath.row]
      var content = cell.defaultContentConfiguration()
      content.text = option.title
      content.image = option.symbol.flatMap { UIImage(systemName: $0) }
      content.imageProperties.tintColor = option.tint
      cell.accessoryType = option.selected ? .checkmark : .none
      cell.contentConfiguration = content
      return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
      tableView.deselectRow(at: indexPath, animated: true)
      choices[indexPath.row].choose()
    }
  }
  private final class PhoneScheduleEditor: UIViewController {
    private let w: TaskList
    private let id: UUID
    private let close: () -> Void
    private var draft: TaskDateDraft
    private let range = UISegmentedControl(items: [String(localized: "Date"), String(localized: "Range")])
    private let timed = UISwitch()
    private let first = UIDatePicker()
    private let last = UIDatePicker()
    private let query = UITextField()
    private let preview = UILabel()

    init(library: TaskList, row: Todo, close: @escaping () -> Void) {
      self.close = close
      w = library
      id = row.id
      draft = TaskDateDraft(row.taskDate)
      super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
      super.viewDidLoad()
      view.backgroundColor = .systemBackground
      title = TaskPropertyKey.date.title
      navigationItem.rightBarButtonItem = UIBarButtonItem(title: String(localized: "Apply"),
        primaryAction: UIAction { [weak self] _ in self?.apply() })
      range.selectedSegmentIndex = draft.range ? 1 : 0
      timed.isOn = draft.timed
      let label = UILabel()
      label.text = String(localized: "Include time")
      label.numberOfLines = 0
      timed.accessibilityLabel = label.text
      let includeTime = UIStackView(arrangedSubviews: [label, timed])
      includeTime.alignment = .center
      for (picker, name, value) in [(first, String(localized: "From"), draft.first),
                                    (last, String(localized: "To"), draft.last)] {
        picker.accessibilityLabel = name
        picker.preferredDatePickerStyle = .compact
        picker.date = value
      }
      for control in [range, timed, first, last] as [UIControl] {
        control.addTarget(self, action: #selector(changed), for: .valueChanged)
      }
      query.placeholder = String(localized: "Enter a date")
      query.borderStyle = .roundedRect
      query.returnKeyType = .done
      query.addTarget(self, action: #selector(apply), for: .editingDidEndOnExit)
      query.addTarget(self, action: #selector(refresh), for: .editingChanged)
      preview.numberOfLines = 0
      preview.font = .preferredFont(forTextStyle: .callout)
      preview.adjustsFontForContentSizeCategory = true
      let clear = UIButton(type: .system)
      clear.setTitle(String(localized: "Clear"), for: .normal)
      clear.addAction(UIAction { [weak self] _ in self?.commit(nil) }, for: .touchUpInside)
      let stack = UIStackView(arrangedSubviews: [range, query, includeTime, first, last, preview, clear])
      stack.axis = .vertical
      stack.spacing = 14
      let scroll = UIScrollView()
      scroll.translatesAutoresizingMaskIntoConstraints = false
      stack.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(scroll)
      scroll.addSubview(stack)
      let content = scroll.contentLayoutGuide
      NSLayoutConstraint.activate([
        scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
        scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
        scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
        scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
        stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
        stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
        stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
        stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
        stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32),
      ])
      changed()
    }

    @objc private func changed() {
      query.text = nil
      draft.range = range.selectedSegmentIndex == 1
      draft.timed = timed.isOn
      first.datePickerMode = draft.timed ? .dateAndTime : .date
      last.datePickerMode = first.datePickerMode
      last.isHidden = !draft.range
      draft.first = first.date
      draft.last = last.date
      refresh()
    }

    private var value: TaskDate? {
      let text = query.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      guard !text.isEmpty else {
        if draft.range && draft.last < draft.first && !Calendar.current.isDate(draft.first, inSameDayAs: draft.last) { return nil }
        return draft.value
      }
      if let date = InputPlan.read(text, .tasks, "capture", [])?.fields.taskDate { return date }
      guard let parsed = HaruDateInputParser.parseDetailed(text, reference: .now, calendar: .current) else { return nil }
      return TaskDate(parsed.date, timed: parsed.hasTime)
    }

    @objc private func refresh() {
      let date = value
      preview.text = date?.label ?? ((query.text ?? "").isEmpty
        ? String(localized: "End must follow start") : String(localized: "Could not interpret date."))
      preview.textColor = date == nil ? .systemRed : .secondaryLabel
      navigationItem.rightBarButtonItem?.isEnabled = date != nil
    }

    @objc private func apply() {
      if let value { commit(value) }
    }

    private func commit(_ date: TaskDate?) {
      guard let row = w.item(id), !row.trashed, !Privacy.shared.locked else { close(); return }
      if w.change([row], "schedule", date.map(TaskValue.taskDate)) { close() }
      else { navigationItem.prompt = w.error }
    }
  }
#endif

import Foundation

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

// MARK: - HaruReferencePicker

#if os(macOS)
  /// Native AppKit searchable domain-object reference picker for projects, parent tasks,
  /// dependencies, notes, notebooks, and cross-app references.
  final class HaruReferencePicker<ID: Hashable>: NSView {
    var selection: ID? { didSet { refreshTrigger() } }
    var options: [HaruSelectionOption<ID>] { didSet { refreshTrigger() } }
    var recentIDs: [ID]
    var onQueryChanged: ((String) async throws -> [HaruSelectionOption<ID>])?
    var onClear: (() -> Void)?
    var onCreateNew: ((String) -> Void)?
    var onSelect: (ID) -> Void

    private let label: String
    private let placeholder: String
    private let missingLabel: String
    private let searchPlaceholder: String
    private let popoverWidth: CGFloat
    private let trigger: HaruSelectionTrigger
    private var popover: NSPopover?
    private var asyncResults: [HaruSelectionOption<ID>]?
    private var collapsedIDs: Set<ID> = []
    private var searchTask: Task<Void, Never>?

    init(
      label: String,
      selection: ID?,
      options: [HaruSelectionOption<ID>],
      recentIDs: [ID] = [],
      placeholder: String = "Select…",
      missingLabel: String = "Missing reference",
      searchPlaceholder: String = "Search…",
      variant: HaruInputVariant = .inline,
      scale: HaruControlScale = .compact,
      popoverWidth: CGFloat = HaruMetrics.Menu.width,
      expand: Bool = false,
      onQueryChanged: ((String) async throws -> [HaruSelectionOption<ID>])? = nil,
      onClear: (() -> Void)? = nil,
      onCreateNew: ((String) -> Void)? = nil,
      onSelect: @escaping (ID) -> Void
    ) {
      self.label = label
      self.selection = selection
      self.options = options
      self.recentIDs = recentIDs
      self.placeholder = placeholder
      self.missingLabel = missingLabel
      self.searchPlaceholder = searchPlaceholder
      self.popoverWidth = popoverWidth
      self.onQueryChanged = onQueryChanged
      self.onClear = onClear
      self.onCreateNew = onCreateNew
      self.onSelect = onSelect
      self.trigger = HaruSelectionTrigger(
        accessibilityTitle: label,
        valueTitle: placeholder,
        isPlaceholder: true,
        variant: variant,
        scale: scale,
        expand: expand
      )
      super.init(frame: .zero)
      trigger.onPress = { [weak self] in self?.togglePopover() }
      trigger.translatesAutoresizingMaskIntoConstraints = false
      addSubview(trigger)
      NSLayoutConstraint.activate([
        trigger.leadingAnchor.constraint(equalTo: leadingAnchor),
        trigger.trailingAnchor.constraint(equalTo: trailingAnchor),
        trigger.topAnchor.constraint(equalTo: topAnchor),
        trigger.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
      refreshTrigger()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var selectedOption: HaruSelectionOption<ID>? {
      guard let selection else { return nil }
      return options.first(where: { $0.id == selection })
        ?? asyncResults?.first(where: { $0.id == selection })
    }

    private func refreshTrigger() {
      let chosen = selectedOption
      let isMissing = selection != nil && chosen == nil
      trigger.valueTitle = chosen?.title ?? (selection != nil ? missingLabel : placeholder)
      trigger.isPlaceholder = selection == nil
      trigger.systemImage = isMissing ? "exclamationmark.triangle" : chosen?.systemImage
      trigger.iconColor = isMissing ? HaruColors.validationWarning : chosen?.color
      trigger.dotColor = (chosen?.systemImage == nil && !isMissing) ? chosen?.color : nil
      trigger.isActive = popover?.isShown ?? false
    }

    private func displayedOptions(for query: String) -> [HaruSelectionOption<ID>] {
      let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
      let base: [HaruSelectionOption<ID>]
      if let asyncResults, !trimmed.isEmpty {
        base = asyncResults
      } else if trimmed.isEmpty {
        if recentIDs.isEmpty {
          base = options
        } else {
          let recentSet = Set(recentIDs)
          let recents = recentIDs.compactMap { id in options.first(where: { $0.id == id }) }
          let rest = options.filter { !recentSet.contains($0.id) }
          base = recents + rest
        }
      } else {
        let state = HaruSelectionState<ID>(query: query)
        base = state.filteredOptions(from: options).map { option in
          guard let parentID = option.parentID,
            let parent = options.first(where: { $0.id == parentID })
          else { return option }
          var result = option
          result.subtitle = parent.title
          return result
        }
      }
      guard trimmed.isEmpty else { return base }
      let hidden = Set(base.compactMap { option -> ID? in
        var parent = option.parentID
        var visited = Set<ID>()
        while let id = parent, visited.insert(id).inserted {
          if collapsedIDs.contains(id) { return option.id }
          parent = options.first(where: { $0.id == id })?.parentID
        }
        return nil
      })
      return base.filter { !hidden.contains($0.id) }
    }

    private func depth(of option: HaruSelectionOption<ID>) -> Int {
      var depth = 0
      var parent = option.parentID
      var visited = Set<ID>()
      while let id = parent, visited.insert(id).inserted {
        depth += 1
        parent = options.first(where: { $0.id == id })?.parentID
      }
      return depth
    }

    private func togglePopover() {
      if let popover, popover.isShown {
        closePopover()
        return
      }
      let vc = NSViewController()
      vc.view = makePopoverBody()
      let pop = NSPopover()
      pop.behavior = .transient
      pop.contentViewController = vc
      pop.show(relativeTo: trigger.bounds, of: trigger, preferredEdge: .maxY)
      popover = pop
      refreshTrigger()
    }

    private func closePopover() {
      searchTask?.cancel()
      asyncResults = nil
      popover?.close()
      popover = nil
      refreshTrigger()
    }

    private func makePopoverBody() -> NSView {
      let root = NSStackView()
      root.orientation = .vertical
      root.alignment = .leading
      root.spacing = HaruMetrics.Menu.searchGap
      root.translatesAutoresizingMaskIntoConstraints = false

      let listStack = NSStackView()
      listStack.orientation = .vertical
      listStack.alignment = .leading
      listStack.spacing = HaruMetrics.Menu.rowSpacing
      listStack.translatesAutoresizingMaskIntoConstraints = false

      let footerStack = NSStackView()
      footerStack.orientation = .horizontal
      footerStack.alignment = .centerY
      footerStack.translatesAutoresizingMaskIntoConstraints = false

      var currentQuery = ""
      let parents = Set(options.compactMap(\.parentID))

      func rebuild() {
        for v in listStack.arrangedSubviews {
          listStack.removeArrangedSubview(v)
          v.removeFromSuperview()
        }
        for v in footerStack.arrangedSubviews {
          footerStack.removeArrangedSubview(v)
          v.removeFromSuperview()
        }

        let visible = displayedOptions(for: currentQuery)
        let browsing = currentQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        if visible.isEmpty {
          let empty = NSTextField(labelWithString: browsing ? "No items available" : "No matching items")
          empty.font = HaruTypography.supporting
          empty.textColor = HaruColors.textTertiary
          listStack.addArrangedSubview(empty)
        } else {
          for option in visible {
            let row = HaruSelectionRow(
              option: option,
              isSelected: selection == option.id,
              isHighlighted: false,
              hierarchyDepth: browsing ? depth(of: option) : 0,
              hasChildren: browsing && parents.contains(option.id),
              isExpanded: !collapsedIDs.contains(option.id),
              onDisclosure: { [weak self] in
                guard let self else { return }
                if self.collapsedIDs.contains(option.id) {
                  self.collapsedIDs.remove(option.id)
                } else {
                  self.collapsedIDs.insert(option.id)
                }
                rebuild()
              },
              onSelect: { [weak self] in
                self?.selection = option.id
                self?.onSelect(option.id)
                self?.closePopover()
              }
            )
            listStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
          }
        }

        let trimmed = currentQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let canCreate = onCreateNew != nil && !trimmed.isEmpty
          && !visible.contains(where: { $0.title.localizedCaseInsensitiveCompare(trimmed) == .orderedSame })

        if canCreate, let onCreateNew {
          let btn = HaruButton("Create \"\(trimmed)\"", systemImage: "plus", variant: .ghost, scale: .compact) { [weak self] in
            onCreateNew(trimmed)
            self?.closePopover()
          }
          footerStack.addArrangedSubview(btn)
        }
        if let onClear, selection != nil {
          let btn = HaruButton("Clear", variant: .ghost, scale: .compact) { [weak self] in
            self?.selection = nil
            onClear()
            self?.closePopover()
          }
          footerStack.addArrangedSubview(btn)
        }
        footerStack.isHidden = footerStack.arrangedSubviews.isEmpty
      }

      let search = HaruSearchField(placeholder: searchPlaceholder, variant: .inline, scale: .compact)
      search.onEscape = { [weak self] in self?.closePopover() }
      search.onChange = { [weak self] newQuery in
        currentQuery = newQuery
        guard let self else { return }
        self.searchTask?.cancel()
        let trimmed = newQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let onQueryChanged = self.onQueryChanged else {
          rebuild()
          return
        }
        if trimmed.isEmpty {
          self.asyncResults = nil
          rebuild()
          return
        }
        self.searchTask = Task { @MainActor [weak self] in
          try? await Task.sleep(for: .milliseconds(120))
          guard !Task.isCancelled, let self else { return }
          if let fetched = try? await onQueryChanged(trimmed), !Task.isCancelled {
            self.asyncResults = fetched
            rebuild()
          }
        }
      }

      root.addArrangedSubview(search)
      search.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
      root.addArrangedSubview(listStack)
      listStack.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
      root.addArrangedSubview(footerStack)
      footerStack.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

      rebuild()

      let container = NSView()
      container.addSubview(root)
      NSLayoutConstraint.activate([
        container.widthAnchor.constraint(equalToConstant: popoverWidth),
        root.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: HaruMetrics.Menu.padding),
        root.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -HaruMetrics.Menu.padding),
        root.topAnchor.constraint(equalTo: container.topAnchor, constant: HaruMetrics.Menu.padding),
        root.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -HaruMetrics.Menu.padding),
      ])
      return container
    }
  }
#else
  /// Native UIKit searchable domain-object reference picker.
  final class HaruReferencePicker<ID: Hashable>: UIView {
    var selection: ID? { didSet { refreshTrigger() } }
    var options: [HaruSelectionOption<ID>] { didSet { refreshTrigger() } }
    var recentIDs: [ID]
    var onQueryChanged: ((String) async throws -> [HaruSelectionOption<ID>])?
    var onClear: (() -> Void)?
    var onCreateNew: ((String) -> Void)?
    var onSelect: (ID) -> Void

    private let placeholder: String
    private let missingLabel: String
    private let searchPlaceholder: String
    private let trigger: HaruSelectionTrigger

    init(
      label: String,
      selection: ID?,
      options: [HaruSelectionOption<ID>],
      recentIDs: [ID] = [],
      placeholder: String = "Select…",
      missingLabel: String = "Missing reference",
      searchPlaceholder: String = "Search…",
      variant: HaruInputVariant = .inline,
      scale: HaruControlScale = .compact,
      popoverWidth: CGFloat = HaruMetrics.Menu.width,
      expand: Bool = false,
      onQueryChanged: ((String) async throws -> [HaruSelectionOption<ID>])? = nil,
      onClear: (() -> Void)? = nil,
      onCreateNew: ((String) -> Void)? = nil,
      onSelect: @escaping (ID) -> Void
    ) {
      self.selection = selection
      self.options = options
      self.recentIDs = recentIDs
      self.placeholder = placeholder
      self.missingLabel = missingLabel
      self.searchPlaceholder = searchPlaceholder
      self.onQueryChanged = onQueryChanged
      self.onClear = onClear
      self.onCreateNew = onCreateNew
      self.onSelect = onSelect
      self.trigger = HaruSelectionTrigger(
        accessibilityTitle: label,
        valueTitle: placeholder,
        isPlaceholder: true,
        variant: variant,
        scale: scale,
        expand: expand
      )
      super.init(frame: .zero)
      trigger.onPress = { [weak self] in self?.presentSheet() }
      trigger.translatesAutoresizingMaskIntoConstraints = false
      addSubview(trigger)
      NSLayoutConstraint.activate([
        trigger.leadingAnchor.constraint(equalTo: leadingAnchor),
        trigger.trailingAnchor.constraint(equalTo: trailingAnchor),
        trigger.topAnchor.constraint(equalTo: topAnchor),
        trigger.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
      refreshTrigger()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func refreshTrigger() {
      let chosen = selection.flatMap { id in options.first(where: { $0.id == id }) }
      let isMissing = selection != nil && chosen == nil
      trigger.valueTitle = chosen?.title ?? (selection != nil ? missingLabel : placeholder)
      trigger.isPlaceholder = selection == nil
      trigger.systemImage = isMissing ? "exclamationmark.triangle" : chosen?.systemImage
      trigger.iconColor = isMissing ? HaruColors.validationWarning : chosen?.color
      trigger.dotColor = (chosen?.systemImage == nil && !isMissing) ? chosen?.color : nil
    }

    private func presentSheet() {
      guard let presenter = nearestViewController() else { return }
      let sheet = UIViewController()
      sheet.view.backgroundColor = HaruColors.surfacePopover

      let root = UIStackView()
      root.axis = .vertical
      root.spacing = 8
      root.translatesAutoresizingMaskIntoConstraints = false

      let listStack = UIStackView()
      listStack.axis = .vertical
      listStack.spacing = 4

      func populate(query: String) {
        for v in listStack.arrangedSubviews {
          listStack.removeArrangedSubview(v)
          v.removeFromSuperview()
        }
        let state = HaruSelectionState<ID>(query: query)
        let visible = state.filteredOptions(from: options)
        for option in visible {
          let row = HaruSelectionRow(
            option: option,
            isSelected: selection == option.id,
            onSelect: { [weak self, weak sheet] in
              self?.selection = option.id
              self?.onSelect(option.id)
              sheet?.dismiss(animated: true)
            }
          )
          listStack.addArrangedSubview(row)
        }
      }

      let search = HaruSearchField(placeholder: searchPlaceholder, variant: .subtle, scale: .compact)
      search.onChange = { populate(query: $0) }
      root.addArrangedSubview(search)
      populate(query: "")
      root.addArrangedSubview(listStack)

      if let onClear, selection != nil {
        let btn = HaruButton("Clear", variant: .ghost, scale: .compact) { [weak self, weak sheet] in
          self?.selection = nil
          onClear()
          sheet?.dismiss(animated: true)
        }
        root.addArrangedSubview(btn)
      }

      let scroll = UIScrollView()
      scroll.translatesAutoresizingMaskIntoConstraints = false
      scroll.addSubview(root)
      sheet.view.addSubview(scroll)
      NSLayoutConstraint.activate([
        scroll.leadingAnchor.constraint(equalTo: sheet.view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
        scroll.trailingAnchor.constraint(equalTo: sheet.view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
        scroll.topAnchor.constraint(equalTo: sheet.view.safeAreaLayoutGuide.topAnchor, constant: 12),
        scroll.bottomAnchor.constraint(equalTo: sheet.view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
        root.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
        root.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
        root.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
        root.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
        root.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
      ])
      sheet.modalPresentationStyle = .pageSheet
      if let detent = sheet.sheetPresentationController {
        detent.detents = [.medium(), .large()]
      }
      presenter.present(sheet, animated: true)
    }

    private func nearestViewController() -> UIViewController? {
      var responder: UIResponder? = next
      while let current = responder {
        if let vc = current as? UIViewController { return vc }
        responder = current.next
      }
      return nil
    }
  }
#endif

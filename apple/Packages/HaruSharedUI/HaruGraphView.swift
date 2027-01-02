import Combine
import CoreGraphics
import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

#if os(macOS)
  #if TASKS
    final class GraphSheet: NSView {
      private let graphView: HaruGraphView

      init(
        w: AppModel, focus: UUID? = nil, projection: GraphProjection,
        embeddedOpen: ((Row) -> Void)? = nil
      ) {
        graphView = HaruGraphView(
          w: w, projection: projection, focus: focus, embeddedOpen: embeddedOpen)
        super.init(frame: .zero)
        addSubview(graphView)
      }

      required init?(coder: NSCoder) { nil }

      override var isFlipped: Bool { true }
      override func layout() {
        super.layout()
        graphView.frame = bounds
      }
    }
  #else
    final class GraphSheet: NSViewController {
      private let w: AppModel
      private let focus: UUID?
      private let projection: GraphProjection
      private let embeddedOpen: ((Row) -> Void)?

      init(
        w: AppModel, focus: UUID? = nil, projection: GraphProjection,
        embeddedOpen: ((Row) -> Void)? = nil
      ) {
        self.w = w
        self.focus = focus
        self.projection = projection
        self.embeddedOpen = embeddedOpen
        super.init(nibName: nil, bundle: nil)
        title = "Connections"
        preferredContentSize = CGSize(width: 940, height: 620)
      }

      required init?(coder: NSCoder) { nil }

      override func loadView() {
        let root = NSView(frame: CGRect(x: 0, y: 0, width: 940, height: 620))
        view = root

        let header = NSStackView()
        header.orientation = .horizontal
        header.alignment = .centerY
        header.translatesAutoresizingMaskIntoConstraints = false

        let heading = NSTextField(labelWithString: "Connections")
        heading.font = .systemFont(ofSize: 15, weight: .semibold)
        let done = NSButton(title: "Done", target: self, action: #selector(closeSheet))
        done.bezelStyle = .rounded
        header.addArrangedSubview(heading)
        header.addArrangedSubview(NSView())
        header.addArrangedSubview(done)

        let graphView = HaruGraphView(
          w: w, projection: projection, focus: focus, embeddedOpen: embeddedOpen,
          dismissAction: { [weak self] in self?.closeSheet() })
        graphView.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(header)
        root.addSubview(graphView)
        NSLayoutConstraint.activate([
          header.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
          header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
          header.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
          graphView.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 6),
          graphView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 8),
          graphView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8),
          graphView.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -8),
        ])
      }

      @objc private func closeSheet() {
        if let window = view.window, let parent = window.sheetParent {
          parent.endSheet(window)
        } else if presentingViewController != nil {
          dismiss(nil)
        } else {
          view.window?.close()
        }
      }
    }
  #endif
#else
  final class GraphSheet: UIViewController {
    private let w: AppModel
    private let focus: UUID?
    private let projection: GraphProjection
    private let embeddedOpen: ((Row) -> Void)?
    private var graphView: HaruGraphView?

    init(
      w: AppModel, focus: UUID? = nil, projection: GraphProjection,
      embeddedOpen: ((Row) -> Void)? = nil
    ) {
      self.w = w
      self.focus = focus
      self.projection = projection
      self.embeddedOpen = embeddedOpen
      super.init(nibName: nil, bundle: nil)
      title = "Connections"
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
      super.viewDidLoad()
      view.backgroundColor = HaruColors.surfaceBase
      #if !TASKS
        navigationItem.rightBarButtonItem = UIBarButtonItem(
          title: "Done", style: .done, target: self, action: #selector(closeSheet))
      #endif
      let graph = HaruGraphView(
        w: w, projection: projection, focus: focus, embeddedOpen: embeddedOpen,
        dismissAction: { [weak self] in self?.closeSheet() })
      graph.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(graph)
      NSLayoutConstraint.activate([
        graph.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
        graph.leadingAnchor.constraint(equalTo: view.leadingAnchor),
        graph.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        graph.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      ])
      graphView = graph
    }

    @objc private func closeSheet() {
      dismiss(animated: true)
    }
  }
#endif

private struct GraphOptions: Equatable, Codable {
  var projection: GraphProjection
  var focus: String?
  var depth = 2
  var dependencies = true
  var references = true
  var hierarchy = false
  var otherApps = true
  var completed = true
  var isolated = false
  var generation = 0

  var relations: [String] {
    if projection == .dependencies { return ["blocks"] }
    var values = references ? ["references", "related", "derivedFrom", "duplicateOf"] : []
    if dependencies { values.append("blocks") }
    if hierarchy { values.append("parentOf") }
    return values
  }
}

private struct GraphMenu: Identifiable {
  let id = UUID()
  let key: String
  let point: CGPoint
  var dropped = [UUID]()
  var connecting = false
  var target: String?
  var input = false
}

#if TASKS && os(macOS)
private final class GraphDropStage: NSView {
  var onDropStrings: (([String], CGPoint) -> Bool)?

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    registerForDraggedTypes([.string])
  }

  required init?(coder: NSCoder) { nil }
  override var isFlipped: Bool { true }

  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    sender.draggingPasteboard.canReadObject(forClasses: [NSString.self], options: nil)
      ? .link : []
  }

  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    guard
      let strings = sender.draggingPasteboard.readObjects(
        forClasses: [NSString.self], options: nil) as? [String],
      !strings.isEmpty
    else { return false }
    let point = convert(sender.draggingLocation, from: nil)
    return onDropStrings?(strings, point) ?? false
  }
}
#endif

final class HaruGraphView: ChartSurface {
  let w: AppModel
  let embeddedOpen: ((Row) -> Void)?
  var dismissAction: (() -> Void)?

  private let base: String
  private var options: GraphOptions {
    didSet {
      if oldValue != options {
        updateControls()
        scheduleLoad()
      }
    }
  }
  private let scene = GraphInteraction()
  private var graph: GraphSnapshot?
  private var message: String? {
    didSet { updateMessageLabel() }
  }
  private var searching = false {
    didSet { updateFindBarVisibility() }
  }
  private var query = ""
  private var index = 0
  private var minimap = false {
    didSet { canvas?.update(tint: w.kind.tint, minimap: minimap) }
  }
  private var arrange = false
  private var resetKeys = Set<String>()
  private var ready = false

  private struct Search: Equatable {
    let query: String
    let layout: UUID
  }
  private var result: Search?
  private var found = [String]()
  private var search: Search { Search(query: query, layout: scene.layout.identity) }
  private var matches: [String] { result == search ? found : [] }

  private var loadTask: Task<Void, Never>?
  private var searchTask: Task<Void, Never>?
  private var subscriptions = Set<AnyCancellable>()
  private var lastItemSnapshot = 0
  private var lastRecordCount = 0
  private var lastVisibleIDs: [UUID] = []

  // UI elements
  #if os(macOS)
    private let controlsBar = NSStackView()
    private let messageLabel = NSTextField(labelWithString: "")
    #if TASKS
      private let stage = GraphDropStage()
      private let projectionSegments = NSSegmentedControl(
        labels: ["Dependencies", "Connections"], trackingMode: .selectOne, target: nil, action: nil)
    #else
      private let stage = FlippedView()
    #endif
    private let emptyContainer = NSStackView()
    private let showUnconnectedButton = NSButton(title: "Show unconnected", target: nil, action: nil)
    private let spinner = NSProgressIndicator()
    private let findContainer = NSVisualEffectView()
    private let findField = NSSearchField()
    private let matchCountLabel = NSTextField(labelWithString: "0")
    private let nextMatchButton = NSButton()
    private var optionsButton: NSButton!
    private var optionsPopover: NSPopover?
    private var keyMonitor: Any?
  #else
    private let controlsBar = UIStackView()
    private let messageLabel = UILabel()
    private let stage = UIView()
    private let emptyContainer = UIStackView()
    private let showUnconnectedButton = UIButton(type: .system)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let findContainer = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
    private let findField = UITextField()
    private let matchCountLabel = UILabel()
    private let nextMatchButton = UIButton(type: .system)
    private var optionsButton: UIButton!
    #if TASKS
      private var backButton: UIButton?
      private var projectionSegments: UISegmentedControl?
      private var projectionMenuButton: UIButton?
    #endif
    private var zoomOutButton: UIButton?
    private var zoomInButton: UIButton?
  #endif
  private var canvas: GraphCanvas?

  #if os(macOS)
    private final class FlippedView: NSView {
      override var isFlipped: Bool { true }
    }
  #endif

  init(
    w: AppModel, projection: GraphProjection, focus: UUID? = nil,
    embeddedOpen: ((Row) -> Void)? = nil,
    dismissAction: (() -> Void)? = nil
  ) {
    self.w = w
    self.embeddedOpen = embeddedOpen
    self.dismissAction = dismissAction
    let key = "Graph.v2." + w.kind.rawValue + "." + (focus?.uuidString ?? w.viewKey)
    self.base = key
    let saved = w.graphPositions[key].flatMap {
      try? JSONDecoder().decode(GraphOptions.self, from: $0)
    }
    self.options =
      saved
      ?? GraphOptions(
        projection: projection == .dependencies ? .dependencies : .all,
        focus: focus?.uuidString, dependencies: projection != .backlinks,
        hierarchy: focus != nil && w.kind == .tasks)
    super.init(frame: .zero)
    setupUI()
    observeModel()
  }

  required init?(coder: NSCoder) { nil }

  deinit {
    loadTask?.cancel()
    searchTask?.cancel()
    #if os(macOS)
      if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    #endif
  }

  private var focusKey: String? { options.focus.map { w.kind.rawValue + "/" + $0 } }
  private var layered: Bool { options.projection == .dependencies }
  private var scope: String {
    base + "." + options.projection.rawValue + "." + (options.focus ?? "")
  }

  // MARK: - Model observation

  private func observeModel() {
    lastItemSnapshot = w.items.count
    lastRecordCount = w.catalog.records.count
    #if TASKS
      lastVisibleIDs = w.visible.map(\.id)
    #endif

    w.objectWillChange
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in
        guard let self else { return }
        var changed = false
        if self.w.items.count != self.lastItemSnapshot {
          self.lastItemSnapshot = self.w.items.count
          changed = true
        }
        if self.w.catalog.records.count != self.lastRecordCount {
          self.lastRecordCount = self.w.catalog.records.count
          changed = true
        }
        #if TASKS
          let visibleIDs = self.w.visible.map(\.id)
          if visibleIDs != self.lastVisibleIDs {
            self.lastVisibleIDs = visibleIDs
            changed = true
          }
        #endif
        if changed {
          self.options.generation += 1
        }
      }
      .store(in: &subscriptions)

    Privacy.shared.$locked
      .receive(on: DispatchQueue.main)
      .sink { [weak self] locked in
        guard let self else { return }
        if locked {
          self.teardown()
          self.controlsBar.isHidden = true
          self.stage.isHidden = true
          if self.embeddedOpen == nil { self.dismissAction?() }
        } else {
          self.controlsBar.isHidden = false
          self.stage.isHidden = false
          self.scheduleLoad()
        }
      }
      .store(in: &subscriptions)
  }

  // MARK: - UI Setup

  private func setupUI() {
    #if os(macOS)
      setupMacUI()
    #else
      setupIOSUI()
    #endif
    updateControls()
    updateMessageLabel()
    updateStageVisibility()
    updateFindBarVisibility()
  }

  #if os(macOS)
    override var isFlipped: Bool { true }

    private func makeMacIconButton(
      symbol: String, tooltip: String, action: Selector
    ) -> NSButton {
      let button = NSButton()
      button.isBordered = false
      button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)
      button.toolTip = tooltip
      button.target = self
      button.action = action
      button.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        button.widthAnchor.constraint(equalToConstant: 26),
        button.heightAnchor.constraint(equalToConstant: 24),
      ])
      return button
    }

    private func setupMacUI() {
      controlsBar.orientation = .horizontal
      controlsBar.alignment = .centerY
      controlsBar.spacing = 8
      controlsBar.translatesAutoresizingMaskIntoConstraints = false

      #if TASKS
        projectionSegments.target = self
        projectionSegments.action = #selector(macProjectionChanged)
        controlsBar.addArrangedSubview(projectionSegments)
      #else
        let titleLabel = NSTextField(labelWithString: "Connections")
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        controlsBar.addArrangedSubview(titleLabel)
      #endif

      let spacer = NSView()
      spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
      controlsBar.addArrangedSubview(spacer)

      controlsBar.addArrangedSubview(
        makeMacIconButton(symbol: "minus", tooltip: "Zoom out", action: #selector(zoomOut)))
      controlsBar.addArrangedSubview(
        makeMacIconButton(symbol: "plus", tooltip: "Zoom in", action: #selector(zoomIn)))
      controlsBar.addArrangedSubview(
        makeMacIconButton(
          symbol: "arrow.up.left.and.arrow.down.right", tooltip: "Fit graph",
          action: #selector(fitGraph)))
      controlsBar.addArrangedSubview(
        makeMacIconButton(
          symbol: "magnifyingglass", tooltip: String(localized: "Find in graph"),
          action: #selector(openFind)))
      optionsButton = makeMacIconButton(
        symbol: "slider.horizontal.3", tooltip: "Graph options", action: #selector(toggleOptions))
      controlsBar.addArrangedSubview(optionsButton)

      messageLabel.font = .systemFont(ofSize: 11)
      messageLabel.textColor = HaruColors.textSecondary
      messageLabel.alignment = .center
      messageLabel.translatesAutoresizingMaskIntoConstraints = false

      stage.wantsLayer = true
      stage.layer?.masksToBounds = true
      stage.translatesAutoresizingMaskIntoConstraints = false
      #if TASKS
        stage.onDropStrings = { [weak self] values, point in
          guard let self, let key = self.scene.hit(point), let target = self.task(key) else {
            return false
          }
          let rows = self.w.droppedTasks(from: values)
          guard !rows.isEmpty, !rows.contains(where: { $0.id == target.id }) else { return false }
          self.presentMenu(GraphMenu(key: key, point: point, dropped: rows.map(\.id), connecting: true))
          return true
        }
      #endif

      let emptyText = NSTextField(labelWithString: "No visible connections")
      emptyText.textColor = HaruColors.textSecondary
      showUnconnectedButton.bezelStyle = .rounded
      showUnconnectedButton.target = self
      showUnconnectedButton.action = #selector(showUnconnectedTapped)
      emptyContainer.orientation = .vertical
      emptyContainer.alignment = .centerX
      emptyContainer.spacing = 10
      emptyContainer.translatesAutoresizingMaskIntoConstraints = false
      emptyContainer.addArrangedSubview(emptyText)
      emptyContainer.addArrangedSubview(showUnconnectedButton)
      stage.addSubview(emptyContainer)

      spinner.style = .spinning
      spinner.controlSize = .small
      spinner.translatesAutoresizingMaskIntoConstraints = false
      stage.addSubview(spinner)

      // Find bar overlay
      findContainer.material = .popover
      findContainer.blendingMode = .withinWindow
      findContainer.state = .followsWindowActiveState
      findContainer.wantsLayer = true
      findContainer.layer?.cornerRadius = 9
      findContainer.layer?.masksToBounds = true
      findContainer.translatesAutoresizingMaskIntoConstraints = false

      findField.placeholderString = String(localized: "Find in graph")
      findField.delegate = self
      findField.translatesAutoresizingMaskIntoConstraints = false

      matchCountLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
      matchCountLabel.textColor = HaruColors.textSecondary
      matchCountLabel.setContentHuggingPriority(.required, for: .horizontal)

      nextMatchButton.isBordered = false
      nextMatchButton.image = NSImage(
        systemSymbolName: "chevron.down", accessibilityDescription: "Next match")
      nextMatchButton.toolTip = String(localized: "Next match")
      nextMatchButton.target = self
      nextMatchButton.action = #selector(nextMatchAction)

      let closeFindButton = NSButton()
      closeFindButton.isBordered = false
      closeFindButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close")
      closeFindButton.toolTip = String(localized: "Close")
      closeFindButton.target = self
      closeFindButton.action = #selector(closeFindAction)

      let findStack = NSStackView(views: [
        findField, matchCountLabel, nextMatchButton, closeFindButton,
      ])
      findStack.orientation = .horizontal
      findStack.alignment = .centerY
      findStack.spacing = 6
      findStack.translatesAutoresizingMaskIntoConstraints = false
      findContainer.addSubview(findStack)
      stage.addSubview(findContainer)

      addSubview(controlsBar)
      addSubview(messageLabel)
      addSubview(stage)

      NSLayoutConstraint.activate([
        controlsBar.topAnchor.constraint(equalTo: topAnchor, constant: 6),
        controlsBar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
        controlsBar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),

        messageLabel.topAnchor.constraint(equalTo: controlsBar.bottomAnchor, constant: 4),
        messageLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
        messageLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),

        stage.topAnchor.constraint(equalTo: messageLabel.bottomAnchor, constant: 4),
        stage.leadingAnchor.constraint(equalTo: leadingAnchor),
        stage.trailingAnchor.constraint(equalTo: trailingAnchor),
        stage.bottomAnchor.constraint(equalTo: bottomAnchor),

        emptyContainer.centerXAnchor.constraint(equalTo: stage.centerXAnchor),
        emptyContainer.centerYAnchor.constraint(equalTo: stage.centerYAnchor),
        showUnconnectedButton.widthAnchor.constraint(equalToConstant: 180),

        spinner.centerXAnchor.constraint(equalTo: stage.centerXAnchor),
        spinner.centerYAnchor.constraint(equalTo: stage.centerYAnchor),

        findContainer.topAnchor.constraint(equalTo: stage.topAnchor, constant: 10),
        findContainer.trailingAnchor.constraint(equalTo: stage.trailingAnchor, constant: -10),
        findContainer.widthAnchor.constraint(equalToConstant: 280),
        findStack.topAnchor.constraint(equalTo: findContainer.topAnchor, constant: 6),
        findStack.leadingAnchor.constraint(equalTo: findContainer.leadingAnchor, constant: 6),
        findStack.trailingAnchor.constraint(equalTo: findContainer.trailingAnchor, constant: -6),
        findStack.bottomAnchor.constraint(equalTo: findContainer.bottomAnchor, constant: -6),
      ])

      keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
        guard let self, self.window?.isKeyWindow == true else { return event }
        if event.modifierFlags.contains(.command),
          event.charactersIgnoringModifiers?.lowercased() == "f"
        {
          self.openFind()
          return nil
        }
        return event
      }
    }

    override func layout() {
      super.layout()
      canvas?.frame = stage.bounds
      let sz = stage.bounds.size
      scene.size = sz
      let nextReady = sz.width > 1 && sz.height > 1
      if nextReady && !ready {
        ready = true
        scheduleLoad()
      }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      super.viewWillMove(toWindow: newWindow)
      if newWindow == nil { teardown() }
    }
  #else
    private func makeIOSIconButton(
      symbol: String, accessibilityLabel: String, action: Selector
    ) -> UIButton {
      let button = UIButton(type: .system)
      button.setImage(UIImage(systemName: symbol), for: .normal)
      button.accessibilityLabel = accessibilityLabel
      button.addTarget(self, action: action, for: .touchUpInside)
      button.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 32),
        button.heightAnchor.constraint(equalToConstant: 32),
      ])
      return button
    }

    private func setupIOSUI() {
      controlsBar.axis = .horizontal
      controlsBar.alignment = .center
      controlsBar.spacing = 8
      controlsBar.translatesAutoresizingMaskIntoConstraints = false

      #if TASKS
        let back = makeIOSIconButton(
          symbol: "chevron.left", accessibilityLabel: "Back to task",
          action: #selector(returnToTaskTapped))
        backButton = back
        controlsBar.addArrangedSubview(back)

        let segments = UISegmentedControl(items: ["Dependencies", "Connections"])
        segments.addTarget(self, action: #selector(iosProjectionChanged), for: .valueChanged)
        projectionSegments = segments
        controlsBar.addArrangedSubview(segments)

        let menuBtn = UIButton(type: .system)
        menuBtn.showsMenuAsPrimaryAction = true
        projectionMenuButton = menuBtn
        controlsBar.addArrangedSubview(menuBtn)
      #else
        let titleLabel = UILabel()
        titleLabel.text = "Connections"
        titleLabel.font = .preferredFont(forTextStyle: .headline)
        controlsBar.addArrangedSubview(titleLabel)
      #endif

      let spacer = UIView()
      spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
      controlsBar.addArrangedSubview(spacer)

      let zOut = makeIOSIconButton(
        symbol: "minus", accessibilityLabel: "Zoom out", action: #selector(zoomOut))
      let zIn = makeIOSIconButton(
        symbol: "plus", accessibilityLabel: "Zoom in", action: #selector(zoomIn))
      zoomOutButton = zOut
      zoomInButton = zIn
      controlsBar.addArrangedSubview(zOut)
      controlsBar.addArrangedSubview(zIn)

      controlsBar.addArrangedSubview(
        makeIOSIconButton(
          symbol: "arrow.up.left.and.arrow.down.right", accessibilityLabel: "Fit graph",
          action: #selector(fitGraph)))
      controlsBar.addArrangedSubview(
        makeIOSIconButton(
          symbol: "magnifyingglass", accessibilityLabel: String(localized: "Find in graph"),
          action: #selector(openFind)))
      optionsButton = makeIOSIconButton(
        symbol: "slider.horizontal.3", accessibilityLabel: "Graph options",
        action: #selector(toggleOptions))
      controlsBar.addArrangedSubview(optionsButton)

      messageLabel.font = .preferredFont(forTextStyle: .caption1)
      messageLabel.textColor = HaruColors.textSecondary
      messageLabel.textAlignment = .center
      messageLabel.numberOfLines = 0
      messageLabel.translatesAutoresizingMaskIntoConstraints = false

      stage.clipsToBounds = true
      stage.translatesAutoresizingMaskIntoConstraints = false

      let emptyText = UILabel()
      emptyText.text = "No visible connections"
      emptyText.textColor = HaruColors.textSecondary
      showUnconnectedButton.setTitle("Show unconnected", for: .normal)
      showUnconnectedButton.addTarget(
        self, action: #selector(showUnconnectedTapped), for: .touchUpInside)
      emptyContainer.axis = .vertical
      emptyContainer.alignment = .center
      emptyContainer.spacing = 10
      emptyContainer.translatesAutoresizingMaskIntoConstraints = false
      emptyContainer.addArrangedSubview(emptyText)
      emptyContainer.addArrangedSubview(showUnconnectedButton)
      stage.addSubview(emptyContainer)

      spinner.translatesAutoresizingMaskIntoConstraints = false
      stage.addSubview(spinner)

      // Find bar overlay
      findContainer.layer.cornerRadius = 9
      findContainer.clipsToBounds = true
      findContainer.translatesAutoresizingMaskIntoConstraints = false

      findField.placeholder = String(localized: "Find in graph")
      findField.borderStyle = .roundedRect
      findField.returnKeyType = .search
      findField.clearButtonMode = .whileEditing
      findField.addTarget(self, action: #selector(iosFindChanged), for: .editingChanged)
      findField.addTarget(self, action: #selector(nextMatchAction), for: .editingDidEndOnExit)
      findField.translatesAutoresizingMaskIntoConstraints = false

      matchCountLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
      matchCountLabel.textColor = HaruColors.textSecondary
      matchCountLabel.setContentHuggingPriority(.required, for: .horizontal)

      nextMatchButton.setImage(UIImage(systemName: "chevron.down"), for: .normal)
      nextMatchButton.accessibilityLabel = String(localized: "Next match")
      nextMatchButton.addTarget(self, action: #selector(nextMatchAction), for: .touchUpInside)

      let closeBtn = UIButton(type: .system)
      closeBtn.setImage(UIImage(systemName: "xmark"), for: .normal)
      closeBtn.accessibilityLabel = String(localized: "Close")
      closeBtn.addTarget(self, action: #selector(closeFindAction), for: .touchUpInside)

      let findStack = UIStackView(arrangedSubviews: [
        findField, matchCountLabel, nextMatchButton, closeBtn,
      ])
      findStack.axis = .horizontal
      findStack.alignment = .center
      findStack.spacing = 6
      findStack.translatesAutoresizingMaskIntoConstraints = false
      findContainer.contentView.addSubview(findStack)
      stage.addSubview(findContainer)

      addSubview(controlsBar)
      addSubview(messageLabel)
      addSubview(stage)

      NSLayoutConstraint.activate([
        controlsBar.topAnchor.constraint(equalTo: topAnchor, constant: 6),
        controlsBar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
        controlsBar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),

        messageLabel.topAnchor.constraint(equalTo: controlsBar.bottomAnchor, constant: 4),
        messageLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
        messageLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),

        stage.topAnchor.constraint(equalTo: messageLabel.bottomAnchor, constant: 4),
        stage.leadingAnchor.constraint(equalTo: leadingAnchor),
        stage.trailingAnchor.constraint(equalTo: trailingAnchor),
        stage.bottomAnchor.constraint(equalTo: bottomAnchor),

        emptyContainer.centerXAnchor.constraint(equalTo: stage.centerXAnchor),
        emptyContainer.centerYAnchor.constraint(equalTo: stage.centerYAnchor),

        spinner.centerXAnchor.constraint(equalTo: stage.centerXAnchor),
        spinner.centerYAnchor.constraint(equalTo: stage.centerYAnchor),

        findContainer.topAnchor.constraint(equalTo: stage.topAnchor, constant: 10),
        findContainer.trailingAnchor.constraint(equalTo: stage.trailingAnchor, constant: -10),
        findContainer.widthAnchor.constraint(equalToConstant: 280),
        findStack.topAnchor.constraint(equalTo: findContainer.contentView.topAnchor, constant: 6),
        findStack.leadingAnchor.constraint(
          equalTo: findContainer.contentView.leadingAnchor, constant: 6),
        findStack.trailingAnchor.constraint(
          equalTo: findContainer.contentView.trailingAnchor, constant: -6),
        findStack.bottomAnchor.constraint(
          equalTo: findContainer.contentView.bottomAnchor, constant: -6),
      ])
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      canvas?.frame = stage.bounds
      let sz = stage.bounds.size
      scene.size = sz
      let nextReady = sz.width > 1 && sz.height > 1
      if nextReady && !ready {
        ready = true
        scheduleLoad()
      }
      updateControls()
    }

    override func willMove(toWindow newWindow: UIWindow?) {
      super.willMove(toWindow: newWindow)
      if newWindow == nil { teardown() }
    }
  #endif

  // MARK: - UI state updates

  private func updateControls() {
    #if os(macOS)
      #if TASKS
        projectionSegments.selectedSegment = options.projection == .dependencies ? 0 : 1
      #endif
      showUnconnectedButton.isEnabled = !options.isolated
    #else
      let compact = traitCollection.horizontalSizeClass == .compact
      zoomOutButton?.isHidden = compact
      zoomInButton?.isHidden = compact
      #if TASKS
        backButton?.isHidden = options.focus == nil
        let isDeps = options.projection == .dependencies
        projectionSegments?.isHidden = compact
        projectionSegments?.selectedSegmentIndex = isDeps ? 0 : 1
        projectionMenuButton?.isHidden = !compact
        projectionMenuButton?.setTitle(isDeps ? "Dependencies" : "Connections", for: .normal)
        projectionMenuButton?.menu = UIMenu(children: [
          UIAction(
            title: "Dependencies", image: UIImage(systemName: "arrow.triangle.branch"),
            state: isDeps ? .on : .off
          ) { [weak self] _ in self?.options.projection = .dependencies },
          UIAction(
            title: "Connections",
            image: UIImage(systemName: "point.3.connected.trianglepath.dotted"),
            state: !isDeps ? .on : .off
          ) { [weak self] _ in self?.options.projection = .all },
        ])
      #endif
      showUnconnectedButton.isEnabled = !options.isolated
    #endif
  }

  private func updateMessageLabel() {
    #if os(macOS)
      messageLabel.stringValue = message ?? ""
    #else
      messageLabel.text = message
    #endif
    messageLabel.isHidden = message == nil
  }

  private func updateStageVisibility() {
    let hasNodes = graph != nil && !scene.layout.keys.isEmpty
    if hasNodes {
      if canvas == nil {
        let view = GraphCanvas(
          scene: scene, tint: w.kind.tint, minimap: minimap,
          action: { [weak self] in self?.handle($0) },
          selectionChanged: { [weak self] in self?.updateSelection($0) })
        view.frame = stage.bounds
        #if os(macOS)
          stage.addSubview(view, positioned: .below, relativeTo: findContainer)
        #else
          stage.insertSubview(view, belowSubview: findContainer)
        #endif
        canvas = view
      }
      canvas?.isHidden = false
      emptyContainer.isHidden = true
      #if os(macOS)
        spinner.stopAnimation(nil)
      #else
        spinner.stopAnimating()
      #endif
      spinner.isHidden = true
    } else {
      canvas?.isHidden = true
      if graph != nil {
        emptyContainer.isHidden = false
        #if os(macOS)
          spinner.stopAnimation(nil)
        #else
          spinner.stopAnimating()
        #endif
        spinner.isHidden = true
      } else if message == nil {
        emptyContainer.isHidden = true
        spinner.isHidden = false
        #if os(macOS)
          spinner.startAnimation(nil)
        #else
          spinner.startAnimating()
        #endif
      } else {
        emptyContainer.isHidden = true
        #if os(macOS)
          spinner.stopAnimation(nil)
        #else
          spinner.stopAnimating()
        #endif
        spinner.isHidden = true
      }
    }
  }

  private func updateFindBarVisibility() {
    findContainer.isHidden = !searching
    updateMatchDisplay()
    if searching {
      #if os(macOS)
        window?.makeFirstResponder(findField)
      #else
        findField.becomeFirstResponder()
      #endif
    }
  }

  private func updateMatchDisplay() {
    let count = matches.count
    #if os(macOS)
      matchCountLabel.stringValue = "\(count)"
      nextMatchButton.isEnabled = count > 0
    #else
      matchCountLabel.text = "\(count)"
      nextMatchButton.isEnabled = count > 0
    #endif
  }

  // MARK: - Actions

  #if TASKS
    #if os(macOS)
      @objc private func macProjectionChanged() {
        options.projection = projectionSegments.selectedSegment == 0 ? .dependencies : .all
      }
    #else
      @objc private func returnToTaskTapped() { w.returnToGraphTask() }
      @objc private func iosProjectionChanged() {
        options.projection = projectionSegments?.selectedSegmentIndex == 0 ? .dependencies : .all
      }
    #endif
  #endif

  @objc private func zoomOut() {
    scene.camera.zoom(scene.camera.scale / 1.25, at: scene.midpoint)
    scene.redraw()
  }

  @objc private func zoomIn() {
    scene.camera.zoom(scene.camera.scale * 1.25, at: scene.midpoint)
    scene.redraw()
  }

  @objc private func fitGraph() { scene.fit() }
  @objc private func openFind() { searching = true }
  @objc private func showUnconnectedTapped() { options.isolated = true }
  @objc private func nextMatchAction() { next() }
  @objc private func closeFindAction() { closeFind() }

  #if os(iOS)
    @objc private func iosFindChanged() {
      query = findField.text ?? ""
      scheduleSearch()
    }
  #endif

  @objc private func toggleOptions() {
    #if os(macOS)
      if let pop = optionsPopover, pop.isShown {
        pop.performClose(nil)
        return
      }
      let controller = buildMacPreferencesController()
      let pop = NSPopover()
      pop.behavior = .transient
      pop.contentViewController = controller
      pop.show(relativeTo: optionsButton.bounds, of: optionsButton, preferredEdge: .maxY)
      optionsPopover = pop
    #else
      presentIOSPreferences()
    #endif
  }

  // MARK: - Find

  private func scheduleSearch() {
    searchTask?.cancel()
    let request = search
    let layout = scene.layout
    searchTask = Task { [weak self] in
      guard
        let keys = try? await Self.graphResult({ layout.matchingKeys(request.query) }),
        let self, request == self.search, self.searching, !Privacy.shared.locked, !Task.isCancelled
      else { return }
      self.index = 0
      self.found = keys
      self.result = request
      self.scene.matches = Set(keys)
      self.scene.redraw()
      self.updateMatchDisplay()
    }
  }

  private func next() {
    let keys = matches
    guard !keys.isEmpty else { return }
    scene.locate(keys[index % keys.count])
    index += 1
  }

  private func closeFind() {
    searchTask?.cancel()
    searching = false
    query = ""
    #if os(macOS)
      findField.stringValue = ""
    #else
      findField.text = ""
      findField.resignFirstResponder()
    #endif
    found = []
    result = nil
    scene.matches = []
    scene.redraw()
    updateMatchDisplay()
  }

  // MARK: - Persistence & Teardown

  private func updateSelection(_ keys: Set<String>) {
    #if TASKS
      let ids = Set(
        keys.compactMap { scene.layout.nodes[$0]?.ref }.filter { $0.domain == .tasks }.map(\.id))
      if ids != w.graphSelection { w.graphSelection = ids }
    #endif
  }

  private func remember() {
    guard !scene.scope.isEmpty else { return }
    let state = GraphMemory(
      camera: scene.camera, selection: scene.selection, positions: scene.layout.boxes)
    w.graphPositions[scene.scope] = try? JSONEncoder().encode(state)
  }

  private func savePins() {
    GraphTrace.measure("Persistence") {
      guard !scene.scope.isEmpty else { return }
      UserDefaults.standard.set(try? JSONEncoder().encode(scene.pins), forKey: scene.scope)
    }
  }

  private func teardown() {
    GraphTrace.measure("Teardown") {
      loadTask?.cancel()
      searchTask?.cancel()
      if scene.dragging { scene.cancel() }
      remember()
      w.graphPositions[base] = try? JSONEncoder().encode(options)
      scene.revision += 1
      scene.scope = ""
      scene.geometry = GraphGeometry(GraphLayout())
      graph = nil
      #if os(macOS)
        optionsPopover?.performClose(nil)
      #endif
      closeFind()
    }
  }

  // MARK: - Loading

  private static func graphResult<Value: Sendable>(
    _ work: @escaping @Sendable () async throws -> Value
  ) async throws -> Value {
    let results = AsyncThrowingStream<Value, Error> { continuation in
      let worker = Task.detached(priority: .userInitiated) {
        do {
          try Task.checkCancellation()
          let result = try await work()
          continuation.yield(result)
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in worker.cancel() }
    }
    for try await result in results {
      try Task.checkCancellation()
      return result
    }
    throw CancellationError()
  }

  private func scheduleLoad() {
    guard ready && !Privacy.shared.locked else { return }
    loadTask?.cancel()
    loadTask = Task { [weak self] in
      await self?.load()
    }
  }

  private func load() async {
    do {
      var ids: [String]?
      #if TASKS
        if options.focus == nil { ids = w.visible.map { $0.id.uuidString } }
      #endif
      let request = try Storage.Request(
        w.kind,
        .graph(
          projection: options.projection.rawValue,
          focus: options.focus, depth: UInt8(options.focus == nil ? 1 : options.depth),
          direction: "both",
          flow: "spatial", hideCompleted: false, projectId: nil, ids: ids,
          relations: options.relations,
          domains: options.otherApps ? nil : [w.kind.rawValue]))
      let raw = try await Self.graphResult { try await GraphReader.shared.read(request) }
      #if TASKS
        let snapshot =
          options.projection == .all && options.relations.contains("related")
          ? raw.includingHabits(w.catalog) : raw
      #else
        let snapshot = raw
      #endif
      try Task.checkCancellation()
      let key = scope
      let focus = focusKey
      let config = options
      let switching = scene.scope != key
      let memory = w.graphPositions[key].flatMap {
        try? JSONDecoder().decode(GraphMemory.self, from: $0)
      }
      let saved =
        UserDefaults.standard.data(forKey: key).flatMap {
          try? JSONDecoder().decode([String: CGPoint].self, from: $0)
        } ?? [:]
      while !Task.isCancelled {
        while scene.dragging { try await Task.sleep(for: .milliseconds(35)) }
        let revision = scene.revision
        let prior = switching ? memory?.positions ?? [:] : scene.layout.boxes
        let previous = arrange ? [:] : prior.filter { !resetKeys.contains($0.key) }
        let pins = switching ? saved : scene.pins
        let aspect = scene.size.width / max(1, scene.size.height)
        let geometry = try await Self.graphResult {
          let layout = GraphTrace.measure("Layout") {
            GraphLayout(
              snapshot, focus: focus, aspect: aspect, isolated: config.isolated,
              hideCompleted: !config.completed, previous: previous, pins: pins)
          }
          return GraphGeometry(layout)
        }
        guard !Task.isCancelled, !Privacy.shared.locked, config == options else { return }
        if revision != scene.revision || scene.dragging { continue }
        if switching { remember() }
        let wasEmpty = scene.layout.keys.isEmpty
        scene.scope = key
        scene.revision += 1
        scene.geometry = geometry
        scene.pins = pins
        scene.edge = nil
        scene.hover = nil
        scene.critical = []
        if switching { scene.selection = memory?.selection ?? Set([focus].compactMap { $0 }) }
        scene.selection.formIntersection(geometry.layout.keys)
        scene.matches = []
        updateSelection(scene.selection)
        if switching, let camera = memory?.camera {
          scene.camera = camera
        } else if switching || arrange || wasEmpty {
          scene.fit()
        }
        arrange = false
        resetKeys = []
        graph = snapshot
        message =
          snapshot.truncated
          ? "Showing a limited graph. Focus on an item to explore more."
          : geometry.layout.hiddenPrerequisites.isEmpty
            ? nil : "✓ marks a hidden completed prerequisite"
        updateStageVisibility()
        scene.redraw()
        if searching { scheduleSearch() }
        break
      }
    } catch {
      guard !Task.isCancelled else { return }
      graph = nil
      message = error.localizedDescription
      updateStageVisibility()
    }
  }

  // MARK: - Graph actions

  private func handle(_ action: GraphAction) {
    switch action {
    case .save:
      savePins()
    case .open(let key):
      open(key)
    case .menu(let key, let point):
      if !scene.selection.contains(key) {
        scene.selection = [key]
        scene.redraw()
      }
      presentMenu(GraphMenu(key: key, point: point))
    case .connect(let key, let target, let input, let point):
      #if TASKS
        if layered, let target {
          connect(key, target, input ? .require : .blocks)
        } else {
          presentMenu(GraphMenu(key: key, point: point, connecting: true, target: target, input: input))
        }
      #endif
    case .remove(let i):
      #if TASKS
        if scene.layout.edges.indices.contains(i) { remove(scene.layout.edges[i]) }
      #endif
    }
  }

  private func open(_ key: String) {
    #if TASKS
      if let node = scene.layout.nodes[key], node.state == "habit",
        let habit = w.catalog.activeGroup(node.id)
      {
        if embeddedOpen == nil { dismissAction?() }
        w.openHabit(habit)
        return
      }
    #endif
    guard let n = scene.layout.nodes[key], let ref = n.ref, n.state != "unavailable" else { return }
    if ref.domain == w.kind, let embeddedOpen, let row = w.item(ref.id) {
      embeddedOpen(row)
      return
    }
    if ref.domain == w.kind, let url = URL(string: ref.address) {
      dismissAction?()
      w.receive(url)
      #if JOURNAL
        w.reviewTarget = ref.id
      #endif
    } else {
      #if os(macOS)
        w.follow(ref)
      #else
        if let url = URL(string: ref.address) { UIApplication.shared.open(url) }
      #endif
    }
  }

  private func menuEntries(for item: GraphMenu) -> [(String, () -> Void)] {
    let key = item.key
    var entries: [(String, () -> Void)] = []
    func add(_ title: String, _ perform: @escaping () -> Void) {
      entries.append((title, perform))
    }
    if !item.connecting, let node = scene.layout.nodes[key] {
      add("Open") { [weak self] in self?.open(key) }
      if node.domain == w.kind && node.revision != nil && key != focusKey {
        add("Focus here") { [weak self] in
          guard let self else { return }
          #if TASKS
            self.w.showGraph(UUID(uuidString: node.id))
          #else
            self.options.focus = node.id
          #endif
        }
      }
      if scene.pins[key] != nil {
        add("Unpin") { [weak self] in
          self?.scene.pins[key] = nil
          self?.savePins()
        }
      }
      add(scene.selection.count > 1 ? "Arrange selection" : "Reset position") { [weak self] in
        guard let self else { return }
        self.resetKeys = self.scene.selection
        for k in self.resetKeys { self.scene.pins[k] = nil }
        self.savePins()
        self.options.generation += 1
      }
    }
    #if TASKS
      if let row = task(key) {
        if !item.dropped.isEmpty {
          func relate(_ tool: TaskTool) {
            let sources = item.dropped.compactMap { w.item($0) }
            guard sources.count == item.dropped.count, let target = task(key) else {
              message = "Choose available tasks."
              return
            }
            if !w.connectTasks(sources, to: target, tool: tool) { message = w.error }
          }
          if item.dropped.count == 1 { add("Blocks") { relate(.blocks) } }
          add("Blocked by") { relate(.require) }
          add("Related to") { relate(.related) }
          add("Set as parent") { relate(.parent) }
        } else if !item.connecting {
          #if os(macOS)
            if w.canOpenBeside {
              add("Open beside") { [weak self] in self?.w.openBeside(.task(row.id)) }
            }
          #endif
          add("Add connection…") { [weak self] in
            guard let self else { return }
            self.w.present(self.layered ? .require : .related, [row])
          }
          add(row.completed == nil ? "Complete" : "Reopen") { [weak self] in
            self?.w.toggle(row)
          }
        } else if let target = item.target {
          add("Blocks") { [weak self] in self?.connect(key, target, .blocks) }
          add("Blocked by") { [weak self] in self?.connect(key, target, .require) }
          add("Related to") { [weak self] in self?.connect(key, target, .related) }
          add("Set as parent") { [weak self] in self?.connect(key, target, .parent) }
        } else {
          add("Connect to an existing task…") { [weak self] in
            guard let self else { return }
            self.w.present(self.layered ? (item.input ? .require : .blocks) : .related, [row])
          }
          add("Create a connected task…") { [weak self] in
            guard let self else { return }
            self.w.present(
              self.layered ? (item.input ? .createBlocking : .createBlocked) : .createRelated,
              [row])
          }
        }
      }
    #endif
    return entries
  }

  private func presentMenu(_ item: GraphMenu) {
    let entries = menuEntries(for: item)
    guard !entries.isEmpty else { return }
    #if os(macOS)
      let menu = NSMenu()
      for (title, perform) in entries {
        let menuItem = CallbackMenuItem(title: title, perform: perform)
        menu.addItem(menuItem)
      }
      menu.popUp(positioning: nil, at: item.point, in: stage)
    #else
      guard let host = nearestViewController() else { return }
      let sheet = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
      for (title, perform) in entries {
        sheet.addAction(UIAlertAction(title: title, style: .default) { _ in perform() })
      }
      sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
      if let pop = sheet.popoverPresentationController {
        pop.sourceView = stage
        pop.sourceRect = CGRect(origin: item.point, size: CGSize(width: 1, height: 1))
      }
      host.present(sheet, animated: true)
    #endif
  }

  // MARK: - Preferences Popover

  #if os(macOS)
    private final class CallbackMenuItem: NSMenuItem {
      private let performBlock: () -> Void
      init(title: String, perform: @escaping () -> Void) {
        self.performBlock = perform
        super.init(title: title, action: #selector(invoke), keyEquivalent: "")
        self.target = self
      }
      required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
      @objc private func invoke() { performBlock() }
    }

    private final class ActionControlTarget: NSObject {
      let perform: (Any) -> Void
      init(_ perform: @escaping (Any) -> Void) { self.perform = perform }
      @objc func fire(_ sender: Any) { perform(sender) }
    }

    private func buildMacPreferencesController() -> NSViewController {
      let controller = NSViewController()
      var targets: [ActionControlTarget] = []
      let stack = NSStackView()
      stack.orientation = .vertical
      stack.alignment = .leading
      stack.spacing = 10
      stack.translatesAutoresizingMaskIntoConstraints = false

      func addToggle(_ title: String, value: Bool, onChange: @escaping (Bool) -> Void) {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 13)
        let toggle = NSSwitch()
        toggle.state = value ? .on : .off
        let target = ActionControlTarget { sender in
          if let sw = sender as? NSSwitch { onChange(sw.state == .on) }
        }
        targets.append(target)
        toggle.target = target
        toggle.action = #selector(ActionControlTarget.fire(_:))
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(label)
        row.addArrangedSubview(spacer)
        row.addArrangedSubview(toggle)
        row.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
      }

      func addAction(_ title: String, perform: @escaping () -> Void) {
        let button = NSButton(title: title, target: nil, action: nil)
        button.isBordered = false
        button.alignment = .natural
        let target = ActionControlTarget { _ in perform() }
        targets.append(target)
        button.target = target
        button.action = #selector(ActionControlTarget.fire(_:))
        stack.addArrangedSubview(button)
      }

      if options.focus != nil {
        let seg = NSSegmentedControl(
          labels: ["1 hop", "2 hops", "3 hops"], trackingMode: .selectOne, target: nil, action: nil)
        seg.selectedSegment = max(0, min(2, options.depth - 1))
        let target = ActionControlTarget { [weak self] sender in
          if let s = sender as? NSSegmentedControl { self?.options.depth = s.selectedSegment + 1 }
        }
        targets.append(target)
        seg.target = target
        seg.action = #selector(ActionControlTarget.fire(_:))
        stack.addArrangedSubview(seg)
      }

      addToggle("Completed tasks", value: options.completed) { [weak self] in
        self?.options.completed = $0
      }
      if !layered {
        #if TASKS
          addToggle("Dependencies", value: options.dependencies) { [weak self] in
            self?.options.dependencies = $0
          }
          addToggle("Task hierarchy", value: options.hierarchy) { [weak self] in
            self?.options.hierarchy = $0
          }
          addToggle("References and related items", value: options.references) { [weak self] in
            self?.options.references = $0
          }
        #endif
        addToggle("Other Haru apps", value: options.otherApps) { [weak self] in
          self?.options.otherApps = $0
        }
      }
      addToggle("Show unconnected", value: options.isolated) { [weak self] in
        self?.options.isolated = $0
      }
      addToggle("Minimap", value: minimap) { [weak self] in self?.minimap = $0 }

      addAction("Arrange graph") { [weak self] in
        self?.arrange = true
        self?.options.generation += 1
        self?.optionsPopover?.performClose(nil)
      }
      addAction("Reset layout") { [weak self] in
        guard let self else { return }
        self.scene.pins = [:]
        self.savePins()
        self.arrange = true
        self.options.generation += 1
        self.optionsPopover?.performClose(nil)
      }

      if let graph {
        if let minutes = graph.criticalMinutes {
          addAction("Critical path · \(minutes) min") { [weak self] in
            guard let self else { return }
            self.scene.critical = self.scene.critical.isEmpty ? Set(graph.criticalPath) : []
            self.scene.redraw()
          }
        }
        #if TASKS
          for edge in graph.conflicts {
            let targetTitle = scene.layout.nodes[edge.target]?.title ?? edge.target
            addAction("Remove ignored cycle · " + targetTitle) { [weak self] in
              self?.remove(edge)
            }
          }
        #endif
        let tasks = scene.layout.nodes.values.filter { $0.domain == .tasks }.count
        let stats = NSTextField(
          labelWithString:
            "\(tasks) tasks · \(scene.layout.keys.count - tasks) other items · \(scene.layout.edges.count) links"
        )
        stats.font = .systemFont(ofSize: 11)
        stats.textColor = HaruColors.textSecondary
        stack.addArrangedSubview(stats)
      }

      let container = RetainerView(targets: targets)
      container.addSubview(stack)
      NSLayoutConstraint.activate([
        stack.topAnchor.constraint(equalTo: container.topAnchor, constant: 14),
        stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
        stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
        stack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -14),
        container.widthAnchor.constraint(equalToConstant: 258),
      ])
      controller.view = container
      return controller
    }

    private final class RetainerView: NSView {
      private let targets: [ActionControlTarget]
      init(targets: [ActionControlTarget]) {
        self.targets = targets
        super.init(frame: .zero)
      }
      required init?(coder: NSCoder) { nil }
    }
  #else
    private func nearestViewController() -> UIViewController? {
      var responder: UIResponder? = self
      while let next = responder {
        if let vc = next as? UIViewController { return vc }
        responder = next.next
      }
      return nil
    }

    private func presentIOSPreferences() {
      guard let host = nearestViewController() else { return }
      let sheet = UIAlertController(title: "Graph options", message: nil, preferredStyle: .actionSheet)
      func addToggle(_ title: String, value: Bool, onChange: @escaping (Bool) -> Void) {
        let label = (value ? "✓ " : "") + title
        sheet.addAction(UIAlertAction(title: label, style: .default) { _ in onChange(!value) })
      }
      if options.focus != nil {
        let nextDepth = options.depth >= 3 ? 1 : options.depth + 1
        sheet.addAction(
          UIAlertAction(title: "Depth: \(options.depth) hop(s) → \(nextDepth)", style: .default) {
            [weak self] _ in self?.options.depth = nextDepth
          })
      }
      addToggle("Completed tasks", value: options.completed) { [weak self] in
        self?.options.completed = $0
      }
      if !layered {
        #if TASKS
          addToggle("Dependencies", value: options.dependencies) { [weak self] in
            self?.options.dependencies = $0
          }
          addToggle("Task hierarchy", value: options.hierarchy) { [weak self] in
            self?.options.hierarchy = $0
          }
          addToggle("References and related items", value: options.references) { [weak self] in
            self?.options.references = $0
          }
        #endif
        addToggle("Other Haru apps", value: options.otherApps) { [weak self] in
          self?.options.otherApps = $0
        }
      }
      addToggle("Show unconnected", value: options.isolated) { [weak self] in
        self?.options.isolated = $0
      }
      addToggle("Minimap", value: minimap) { [weak self] in self?.minimap = $0 }
      sheet.addAction(
        UIAlertAction(title: "Arrange graph", style: .default) { [weak self] _ in
          self?.arrange = true
          self?.options.generation += 1
        })
      sheet.addAction(
        UIAlertAction(title: "Reset layout", style: .default) { [weak self] _ in
          guard let self else { return }
          self.scene.pins = [:]
          self.savePins()
          self.arrange = true
          self.options.generation += 1
        })
      if let graph {
        if let minutes = graph.criticalMinutes {
          sheet.addAction(
            UIAlertAction(title: "Critical path · \(minutes) min", style: .default) {
              [weak self] _ in
              guard let self else { return }
              self.scene.critical = self.scene.critical.isEmpty ? Set(graph.criticalPath) : []
              self.scene.redraw()
            })
        }
        #if TASKS
          for edge in graph.conflicts {
            let targetTitle = scene.layout.nodes[edge.target]?.title ?? edge.target
            sheet.addAction(
              UIAlertAction(title: "Remove ignored cycle · " + targetTitle, style: .destructive) {
                [weak self] _ in self?.remove(edge)
              })
          }
        #endif
        let tasks = scene.layout.nodes.values.filter { $0.domain == .tasks }.count
        sheet.message =
          "\(tasks) tasks · \(scene.layout.keys.count - tasks) other items · \(scene.layout.edges.count) links"
      }
      sheet.addAction(UIAlertAction(title: "Close", style: .cancel))
      if let pop = sheet.popoverPresentationController {
        pop.sourceView = optionsButton
        pop.sourceRect = optionsButton.bounds
      }
      host.present(sheet, animated: true)
    }
  #endif

  // MARK: - Task operations

  #if TASKS
    private func task(_ key: String) -> Todo? {
      guard let node = scene.layout.nodes[key], node.domain == .tasks,
        let row = w.item(UUID(uuidString: node.id)),
        !row.trashed, row.revision == node.revision
      else { return nil }
      return row
    }

    private func connect(_ key: String, _ target: String, _ tool: TaskTool) {
      guard let a = task(key), let b = task(target), a.id != b.id else {
        message = "Choose two available tasks."
        return
      }
      if !w.connectTasks([a], to: b, tool: tool) { message = w.error }
    }

    private func remove(_ e: GraphSnapshot.Edge) {
      let conflict = graph?.conflicts.contains(e) == true
      guard e.target.hasPrefix("Tasks/"),
        let b = task(e.target)
          ?? (conflict ? w.item(UUID(uuidString: String(e.target.dropFirst(6)))) : nil),
        !b.trashed
      else {
        message = "Edit the original reference in its source."
        return
      }
      if e.dependency {
        w.change([b], "release", .project(String(e.source.dropFirst("Tasks/".count))))
      } else if let a = task(e.source) {
        if e.hierarchy && b.parentID == a.id.uuidString {
          w.change([b], "parent")
        } else if e.kind == "related",
          let link = a.links.first(where: { $0.target == b.ref && $0.relation == .related })
        {
          w.organize([a], "unlink", name: link.id.uuidString)
        } else {
          message = "Edit the original reference in its source."
        }
      }
    }
  #endif
}

#if os(macOS)
extension HaruGraphView: NSSearchFieldDelegate {
  func controlTextDidChange(_ obj: Notification) {
    query = findField.stringValue
    scheduleSearch()
  }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    if selector == #selector(NSResponder.cancelOperation(_:)) {
      closeFind()
      return true
    }
    if selector == #selector(NSResponder.insertNewline(_:)) {
      next()
      return true
    }
    return false
  }
}
#endif

#if NOTES
  import Combine
  import Foundation
  import ImageIO
  import PhotosUI
  import UniformTypeIdentifiers
  #if os(macOS)
    import AppKit
  #else
    import PencilKit
    import UIKit
  #endif

  // MARK: - NoteViewMenu

  #if os(macOS)
    final class NoteViewMenu: NSButton {
      private let w: Notebook
      private var cancellables = Set<AnyCancellable>()

      init(w: Notebook) {
        self.w = w
        super.init(frame: .zero)
        isBordered = false
        bezelStyle = .regularSquare
        imagePosition = .imageOnly
        toolTip = String(localized: "Display options")
        setAccessibilityLabel(String(localized: "Display options"))
        target = self
        action = #selector(showMenu)
        refresh()
        w.objectWillChange
          .receive(on: RunLoop.main)
          .sink { [weak self] _ in DispatchQueue.main.async { self?.refresh() } }
          .store(in: &cancellables)
      }

      required init?(coder: NSCoder) { nil }

      private func refresh() {
        image = NSImage(
          systemSymbolName: w.gallery ? "square.grid.2x2" : "list.bullet",
          accessibilityDescription: String(localized: "Display options")
        )
      }

      @objc private func showMenu() {
        let menu = NSMenu(title: String(localized: "Display options"))
        if w.scope != .trash {
          menu.addItem(.sectionHeader(title: String(localized: "Layout")))
          menu.addItem(makeItem(String(localized: "List"), symbol: "list.bullet", checked: !w.gallery) {
            [weak w] in w?.gallery = false
          })
          menu.addItem(makeItem(String(localized: "Gallery"), symbol: "square.grid.2x2", checked: w.gallery) {
            [weak w] in w?.gallery = true
          })
          menu.addItem(.separator())
        }
        menu.addItem(.sectionHeader(title: String(localized: "Sort notes")))
        let sorts = [
          ("recent", String(localized: "Recently edited"), "clock"),
          ("oldest", String(localized: "Oldest first"), "clock.arrow.circlepath"),
          ("title", String(localized: "Title"), "textformat.abc"),
          ("manual", String(localized: "Manual"), "line.3.horizontal"),
        ]
        for (id, title, symbol) in sorts {
          menu.addItem(makeItem(title, symbol: symbol, checked: w.sort == id) { [weak w] in
            w?.sort = id
          })
        }
        menu.addItem(.separator())
        if w.scope != .trash {
          menu.addItem(makeItem(String(localized: "Use as Default for Notes")) { [weak w] in
            w?.useViewAsDefault()
          })
        }
        menu.addItem(makeItem(String(localized: "Reset View to Default")) { [weak w] in
          w?.resetView()
        })
        menu.popUp(positioning: nil, at: CGPoint(x: 0, y: bounds.height), in: self)
      }

      private func makeItem(
        _ title: String, symbol: String? = nil, checked: Bool = false,
        perform: @escaping () -> Void
      ) -> NSMenuItem {
        let item = MenuClosureItem(title: title, perform: perform)
        item.state = checked ? .on : .off
        if let symbol {
          item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        return item
      }
    }
  #else
    final class NoteViewMenu: UIButton {
      private let w: Notebook
      private var cancellables = Set<AnyCancellable>()

      init(w: Notebook) {
        self.w = w
        super.init(frame: CGRect(x: 0, y: 0, width: 32, height: 32))
        showsMenuAsPrimaryAction = true
        accessibilityLabel = String(localized: "Display options")
        refresh()
        w.objectWillChange
          .receive(on: RunLoop.main)
          .sink { [weak self] _ in DispatchQueue.main.async { self?.refresh() } }
          .store(in: &cancellables)
      }

      required init?(coder: NSCoder) { nil }

      private func refresh() {
        setImage(
          UIImage(systemName: w.gallery ? "square.grid.2x2" : "list.bullet"), for: .normal)
        var sections: [UIMenuElement] = []
        if w.scope != .trash {
          sections.append(
            UIMenu(
              title: String(localized: "Layout"),
              options: .displayInline,
              children: [
                UIAction(
                  title: String(localized: "List"),
                  image: UIImage(systemName: "list.bullet"),
                  state: !w.gallery ? .on : .off
                ) { [weak w] _ in w?.gallery = false },
                UIAction(
                  title: String(localized: "Gallery"),
                  image: UIImage(systemName: "square.grid.2x2"),
                  state: w.gallery ? .on : .off
                ) { [weak w] _ in w?.gallery = true },
              ]
            ))
        }
        let sorts = [
          ("recent", String(localized: "Recently edited"), "clock"),
          ("oldest", String(localized: "Oldest first"), "clock.arrow.circlepath"),
          ("title", String(localized: "Title"), "textformat.abc"),
          ("manual", String(localized: "Manual"), "line.3.horizontal"),
        ]
        sections.append(
          UIMenu(
            title: String(localized: "Sort notes"),
            options: .displayInline,
            children: sorts.map { id, title, symbol in
              UIAction(
                title: title,
                image: UIImage(systemName: symbol),
                state: w.sort == id ? .on : .off
              ) { [weak w] _ in w?.sort = id }
            }
          ))
        var defaults: [UIAction] = []
        if w.scope != .trash {
          defaults.append(
            UIAction(title: String(localized: "Use as Default for Notes")) { [weak w] _ in
              w?.useViewAsDefault()
            })
        }
        defaults.append(
          UIAction(title: String(localized: "Reset View to Default")) { [weak w] _ in
            w?.resetView()
          })
        sections.append(UIMenu(options: .displayInline, children: defaults))
        menu = UIMenu(children: sections)
      }
    }
  #endif

  // MARK: - Shared Board Support Types

  private enum BoardMode: String, CaseIterable {
    case pan, draw, erase, select
    var icon: String {
      switch self {
      case .pan: return "hand.draw"
      case .draw: return "pencil.tip"
      case .erase: return "eraser"
      case .select: return "rectangle.dashed"
      }
    }
  }

  private func inkColor(_ name: String?) -> ChartColor {
    HaruColors.namedColor(name ?? "") ?? HaruColors.textPrimary
  }

  private struct CardDraft {
    let id: String
    let original: BoardCard?
    var text: String
  }

  #if os(iOS)
    private struct InkDraft {
      let id: String
      let original: BoardCard?
      let drawing: PKDrawing
    }
  #endif

  private final class BoardLayout {
    let boxes: [String: CanvasBox]
    var groups = [String: Set<String>]()
    private var previous: (Set<String>, CanvasAlignment.Targets)?

    init(_ scene: GraphSnapshot, _ cards: [String: BoardCard]) {
      boxes = Dictionary(uniqueKeysWithValues: scene.nodes.map { ($0.key, scene.placement($0)) })
      for (key, card) in cards {
        if let id = card.groupID { groups[id, default: []].insert(key) }
      }
    }

    func targets(excluding keys: Set<String>) -> CanvasAlignment.Targets {
      if let previous, previous.0 == keys { return previous.1 }
      let targets = CanvasAlignment.Targets(
        boxes.compactMap { keys.contains($0.key) ? nil : $0.value.bounds })
      previous = (keys, targets)
      return targets
    }
  }

  private enum BoardThumbnailDecoder {
    nonisolated static func thumbnail(_ bytes: Data) -> CGImage? {
      guard let src = CGImageSourceCreateWithData(bytes as CFData, nil) else { return nil }
      return CGImageSourceCreateThumbnailAtIndex(
        src, 0,
        [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceThumbnailMaxPixelSize: 1024,
          kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary
      )
    }
  }

  #if os(macOS)
    private final class MenuClosureItem: NSMenuItem {
      private let perform: () -> Void
      init(title: String, perform: @escaping () -> Void) {
        self.perform = perform
        super.init(title: title, action: #selector(invoke), keyEquivalent: "")
        target = self
      }
      required init(coder: NSCoder) { fatalError() }
      @objc private func invoke() { perform() }
    }

    private final class BoardActionButton: NSButton {
      private let perform: () -> Void
      init(
        title: String = "",
        symbol: String? = nil,
        tint: NSColor? = nil,
        tooltip: String? = nil,
        perform: @escaping () -> Void
      ) {
        self.perform = perform
        super.init(frame: .zero)
        self.title = title
        bezelStyle = .rounded
        controlSize = .small
        if let symbol, let img = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip ?? title)
        {
          if let tint {
            let cfg = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
              .applying(.init(paletteColors: [tint]))
            image = img.withSymbolConfiguration(cfg)
          } else {
            image = img
          }
          imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        }
        if let tint { contentTintColor = tint }
        toolTip = tooltip ?? (title.isEmpty ? nil : title)
        setAccessibilityLabel(tooltip ?? title)
        target = self
        action = #selector(pressed)
      }
      required init?(coder: NSCoder) { nil }
      @objc private func pressed() { perform() }
    }
  #endif

  // MARK: - BoardPhotoView

  private final class BoardPhotoView: ChartSurface {
    private let w: Notebook
    private let noteID: UUID
    private let key: String
    private var loadTask: Task<Void, Never>?

    #if os(macOS)
      private let imageView = NSImageView()
      private let spinner = NSProgressIndicator()
      private let retryButton = NSButton()
    #else
      private let imageView = UIImageView()
      private let spinner = UIActivityIndicatorView(style: .medium)
      private let retryButton = UIButton(type: .system)
    #endif

    init(w: Notebook, id: UUID, key: String) {
      self.w = w
      self.noteID = id
      self.key = key
      super.init(frame: .zero)
      setup()
      load()
    }

    required init?(coder: NSCoder) { nil }

    deinit {
      loadTask?.cancel()
    }

    private func setup() {
      #if os(macOS)
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.translatesAutoresizingMaskIntoConstraints = false
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.translatesAutoresizingMaskIntoConstraints = false
        retryButton.title = "Retry image"
        retryButton.bezelStyle = .rounded
        retryButton.controlSize = .small
        retryButton.target = self
        retryButton.action = #selector(retryTapped)
        retryButton.isHidden = true
        retryButton.translatesAutoresizingMaskIntoConstraints = false
      #else
        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        spinner.translatesAutoresizingMaskIntoConstraints = false
        retryButton.setTitle("Retry image", for: .normal)
        retryButton.addTarget(self, action: #selector(retryTapped), for: .touchUpInside)
        retryButton.isHidden = true
        retryButton.translatesAutoresizingMaskIntoConstraints = false
      #endif
      addSubview(imageView)
      addSubview(spinner)
      addSubview(retryButton)
      NSLayoutConstraint.activate([
        imageView.topAnchor.constraint(equalTo: topAnchor),
        imageView.bottomAnchor.constraint(equalTo: bottomAnchor),
        imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
        imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
        spinner.centerXAnchor.constraint(equalTo: centerXAnchor),
        spinner.centerYAnchor.constraint(equalTo: centerYAnchor),
        retryButton.centerXAnchor.constraint(equalTo: centerXAnchor),
        retryButton.centerYAnchor.constraint(equalTo: centerYAnchor),
      ])
    }

    @objc private func retryTapped() { load() }

    private func load() {
      loadTask?.cancel()
      retryButton.isHidden = true
      imageView.image = nil
      #if os(macOS)
        spinner.isHidden = false
        spinner.startAnimation(nil)
      #else
        spinner.startAnimating()
      #endif
      let w = self.w
      let noteID = self.noteID
      let key = self.key
      loadTask = Task { @MainActor [weak self] in
        do {
          let data = try w.file(key, for: noteID)
          let decode = Task.detached(priority: .utility) {
            BoardThumbnailDecoder.thumbnail(data)
          }
          let decoded = await withTaskCancellationHandler(
            operation: { await decode.value }, onCancel: { decode.cancel() })
          guard !Task.isCancelled, let self else { return }
          #if os(macOS)
            self.spinner.stopAnimation(nil)
            self.spinner.isHidden = true
            if let decoded {
              self.imageView.image = NSImage(
                cgImage: decoded, size: NSSize(width: decoded.width, height: decoded.height))
            } else {
              self.retryButton.isHidden = false
            }
          #else
            self.spinner.stopAnimating()
            if let decoded {
              self.imageView.image = UIImage(cgImage: decoded)
            } else {
              self.retryButton.isHidden = false
            }
          #endif
        } catch {
          guard !Task.isCancelled, let self else { return }
          #if os(macOS)
            self.spinner.stopAnimation(nil)
            self.spinner.isHidden = true
          #else
            self.spinner.stopAnimating()
          #endif
          self.retryButton.isHidden = false
        }
      }
    }
  }

  // MARK: - BoardTileView

  private final class BoardTileView: ChartSurface {
    let key: String
    private let w: Notebook
    private let noteID: UUID
    private var node: GraphSnapshot.Node
    private var card: BoardCard?
    private var zoom: CGFloat
    private var isInk: Bool
    private var active: Bool
    private var activeBorder: CAShapeLayer?
    private let onSelect: () -> Void
    private let onDoubleTap: () -> Void
    private let onDragUpdate: (CGSize) -> Void
    private let onDragEnd: (CGSize) -> Void
    private var dragOrigin = CGPoint.zero
    private var dragging = false

    private struct ContentKey: Equatable {
      let title: String
      let isInk: Bool
      let ink: [[CGFloat]]?
      let weight: CGFloat?
      let pigment: String?
      let pressure: [CGFloat]?
      let note: String?
      let image: String?
      let width: CGFloat?
      let height: CGFloat?
      let large: Bool
    }
    private var contentKey: ContentKey?

    init(
      w: Notebook,
      noteID: UUID,
      node: GraphSnapshot.Node,
      card: BoardCard?,
      active: Bool,
      zoom: CGFloat,
      onSelect: @escaping () -> Void,
      onDoubleTap: @escaping () -> Void,
      onDragUpdate: @escaping (CGSize) -> Void,
      onDragEnd: @escaping (CGSize) -> Void
    ) {
      self.key = node.key
      self.w = w
      self.noteID = noteID
      self.node = node
      self.card = card
      self.zoom = zoom
      self.isInk = node.stroke != nil
      self.active = active
      self.onSelect = onSelect
      self.onDoubleTap = onDoubleTap
      self.onDragUpdate = onDragUpdate
      self.onDragEnd = onDragEnd
      super.init(frame: .zero)
      configure(node: node, card: card, active: active, zoom: zoom)
    }

    required init?(coder: NSCoder) { nil }

    func configure(node: GraphSnapshot.Node, card: BoardCard?, active: Bool, zoom: CGFloat) {
      self.node = node
      self.card = card
      self.zoom = zoom
      let next = ContentKey(
        title: node.title,
        isInk: node.stroke != nil,
        ink: card?.ink ?? node.ink,
        weight: card?.weight ?? node.weight,
        pigment: card?.pigment ?? node.pigment,
        pressure: card?.pressure ?? node.pressure,
        note: card?.note,
        image: card?.image,
        width: node.objectWidth,
        height: node.objectHeight,
        large: zoom < 0.6
      )
      let contentChanged = next != contentKey
      let activeChanged = active != self.active
      self.active = active
      if contentChanged {
        contentKey = next
        rebuildContent()
      } else if activeChanged {
        applyActive()
      }
    }

    #if os(macOS)
      override var isFlipped: Bool { true }

      /// Subviews only receive events they actually handle (the retry button).
      /// Everything else selects or drags through the tile.
      override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit is NSButton ? hit : self
      }
    #endif

    private func rebuildContent() {
      for view in subviews { view.removeFromSuperview() }
      activeBorder?.removeFromSuperlayer()
      activeBorder = nil
      #if !os(macOS)
        for gesture in gestureRecognizers ?? [] { removeGestureRecognizer(gesture) }
      #endif
      isInk = node.stroke != nil

      if isInk {
        #if os(macOS)
          wantsLayer = true
          layer?.backgroundColor = nil
          layer?.borderWidth = 0
          layer?.cornerRadius = 0
          layer?.shadowOpacity = 0
        #else
          backgroundColor = .clear
          layer.borderWidth = 0
          layer.cornerRadius = 0
          layer.shadowOpacity = 0
        #endif
        let source = node
        let drawing = NativeDrawing { context, _, _ in CanvasPaint.ink(source, in: context) }
        drawing.translatesAutoresizingMaskIntoConstraints = false
        addSubview(drawing)
        NSLayoutConstraint.activate([
          drawing.topAnchor.constraint(equalTo: topAnchor),
          drawing.bottomAnchor.constraint(equalTo: bottomAnchor),
          drawing.leadingAnchor.constraint(equalTo: leadingAnchor),
          drawing.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        #if os(macOS)
          setAccessibilityLabel("Ink stroke")
          setAccessibilityRole(.button)
        #else
          isAccessibilityElement = true
          accessibilityLabel = "Ink stroke"
          accessibilityTraits = .button
          let tap = UITapGestureRecognizer(target: self, action: #selector(iosTapped))
          let pan = UIPanGestureRecognizer(target: self, action: #selector(iosPanned(_:)))
          addGestureRecognizer(tap)
          addGestureRecognizer(pan)
        #endif
        applyActive()
        return
      }

      // Standard / pinned / image card
      #if os(macOS)
        wantsLayer = true
        layer?.backgroundColor = cardFill.cgColor
        layer?.cornerRadius = 12

        let grip = NSImageView()
        if let img = NSImage(systemSymbolName: "line.3.horizontal", accessibilityDescription: "Drag")
        {
          let cfg = NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)
            .applying(.init(paletteColors: [HaruColors.textSecondary]))
          grip.image = img.withSymbolConfiguration(cfg)
        }
        grip.translatesAutoresizingMaskIntoConstraints = false
        addSubview(grip)

        let bodyView: NSView
        if let imageKey = card?.image {
          let photo = BoardPhotoView(w: w, id: noteID, key: imageKey)
          photo.setAccessibilityLabel(node.title)
          bodyView = photo
        } else {
          let label = NSTextField(wrappingLabelWithString: node.title)
          label.font = zoom < 0.6 ? .systemFont(ofSize: 18, weight: .bold) : HaruTypography.body
          label.textColor = HaruColors.textPrimary
          label.alignment = .left
          bodyView = label
        }
        bodyView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bodyView)

        NSLayoutConstraint.activate([
          grip.topAnchor.constraint(equalTo: topAnchor, constant: 8),
          grip.centerXAnchor.constraint(equalTo: centerXAnchor),
          grip.heightAnchor.constraint(equalToConstant: 20),

          bodyView.topAnchor.constraint(equalTo: grip.bottomAnchor, constant: 4),
          bodyView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
          bodyView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
          bodyView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
        ])
      #else
        backgroundColor = cardFill
        layer.cornerRadius = 12

        let grip = UIImageView(image: UIImage(systemName: "line.3.horizontal"))
        grip.tintColor = HaruColors.textSecondary
        grip.contentMode = .center
        grip.isUserInteractionEnabled = true
        grip.translatesAutoresizingMaskIntoConstraints = false
        let pan = UIPanGestureRecognizer(target: self, action: #selector(iosPanned(_:)))
        grip.addGestureRecognizer(pan)
        addSubview(grip)

        let bodyView: UIView
        if let imageKey = card?.image {
          let photo = BoardPhotoView(w: w, id: noteID, key: imageKey)
          photo.accessibilityLabel = node.title
          bodyView = photo
        } else {
          let label = UILabel()
          label.text = node.title
          label.font =
            zoom < 0.6
            ? .systemFont(ofSize: 20, weight: .bold) : .preferredFont(forTextStyle: .body)
          label.textColor = HaruColors.textPrimary
          label.numberOfLines = 0
          bodyView = label
        }
        bodyView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bodyView)

        NSLayoutConstraint.activate([
          grip.topAnchor.constraint(equalTo: topAnchor, constant: 6),
          grip.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
          grip.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
          grip.heightAnchor.constraint(equalToConstant: 28),

          bodyView.topAnchor.constraint(equalTo: grip.bottomAnchor, constant: 4),
          bodyView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
          bodyView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
          bodyView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
        ])

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(iosDoubleTapped))
        doubleTap.numberOfTapsRequired = 2
        let singleTap = UITapGestureRecognizer(target: self, action: #selector(iosTapped))
        singleTap.require(toFail: doubleTap)
        addGestureRecognizer(doubleTap)
        addGestureRecognizer(singleTap)
      #endif
      applyActive()
    }

    private var cardFill: ChartColor {
      card?.note == nil
        ? (HaruColors.namedColor("yellow") ?? HaruColors.textSecondary).withAlphaComponent(0.18)
        : Kind.notes.tint.withAlphaComponent(0.14)
    }

    func refreshAppearance() {
      if isInk {
        activeBorder?.strokeColor = Kind.notes.tint.cgColor
        return
      }
      #if os(macOS)
        layer?.backgroundColor = cardFill.cgColor
      #else
        backgroundColor = cardFill
      #endif
      applyActive()
    }

    private func applyActive() {
      if isInk {
        if active, activeBorder == nil {
          let border = CAShapeLayer()
          border.strokeColor = Kind.notes.tint.cgColor
          border.fillColor = nil
          border.lineDashPattern = [4, 3]
          border.lineWidth = 1.5
          #if os(macOS)
            wantsLayer = true
            layer?.addSublayer(border)
          #else
            layer.addSublayer(border)
          #endif
          border.frame = CGRect(
            x: 0, y: 0, width: node.objectWidth ?? 220, height: node.objectHeight ?? 154)
          border.path = CGPath(rect: border.bounds, transform: nil)
          activeBorder = border
        } else if !active {
          activeBorder?.removeFromSuperlayer()
          activeBorder = nil
        }
        return
      }
      let stroke: ChartColor =
        active ? Kind.notes.tint : HaruColors.secondaryTone(opacity: 0.22)
      #if os(macOS)
        wantsLayer = true
        layer?.borderWidth = active ? 2 : 1
        layer?.borderColor = stroke.cgColor
        layer?.shadowColor = HaruColors.blackOverlay(opacity: active ? 0.14 : 0.06).cgColor
        layer?.shadowOpacity = 1
        layer?.shadowRadius = active ? 6 : 3
        layer?.shadowOffset = CGSize(width: 0, height: -2)
      #else
        layer.borderWidth = active ? 2 : 1
        layer.borderColor = stroke.cgColor
        layer.shadowColor = HaruColors.blackOverlay(opacity: active ? 0.14 : 0.06).cgColor
        layer.shadowOpacity = 1
        layer.shadowRadius = active ? 6 : 3
        layer.shadowOffset = CGSize(width: 0, height: 2)
      #endif
    }

    #if os(macOS)
      override func mouseDown(with event: NSEvent) {
        dragOrigin = event.locationInWindow
        let local = convert(event.locationInWindow, from: nil)
        dragging = isInk || local.y <= 34
        if event.clickCount == 2 && !isInk {
          onDoubleTap()
        } else {
          onSelect()
        }
      }

      override func mouseDragged(with event: NSEvent) {
        guard dragging else { return }
        let current = event.locationInWindow
        let delta = CGSize(width: current.x - dragOrigin.x, height: dragOrigin.y - current.y)
        onDragUpdate(delta)
      }

      override func mouseUp(with event: NSEvent) {
        guard dragging else { return }
        dragging = false
        let current = event.locationInWindow
        let delta = CGSize(width: current.x - dragOrigin.x, height: dragOrigin.y - current.y)
        onDragEnd(delta)
      }
    #else
      @objc private func iosTapped() { onSelect() }
      @objc private func iosDoubleTapped() { onDoubleTap() }

      @objc private func iosPanned(_ gesture: UIPanGestureRecognizer) {
        let translation = gesture.translation(in: window)
        let size = CGSize(width: translation.x, height: translation.y)
        switch gesture.state {
        case .began, .changed:
          onDragUpdate(CGSize(width: size.width.rounded(), height: size.height.rounded()))
        case .ended:
          onDragEnd(size)
        case .cancelled, .failed:
          onDragEnd(.zero)
        default:
          break
        }
      }
    #endif
  }

  // MARK: - BoardEditorController

  #if os(macOS)
    private final class BoardEditorController: NSViewController, NSTextViewDelegate {
      private var draft: CardDraft
      private let commit: (String) -> Bool
      private let textView = NSTextView()
      private let warningLabel = NSTextField(
        wrappingLabelWithString: "Card changed elsewhere. Copy your text before closing.")
      private let saveButton = NSButton()

      init(draft: CardDraft, commit: @escaping (String) -> Bool) {
        self.draft = draft
        self.commit = commit
        super.init(nibName: nil, bundle: nil)
        title = "Card text"
        preferredContentSize = CGSize(width: 340, height: 240)
      }

      required init?(coder: NSCoder) { nil }

      override func loadView() {
        let root = NSView(frame: CGRect(x: 0, y: 0, width: 340, height: 240))
        view = root

        let label = NSTextField(labelWithString: "Card text")
        label.font = HaruTypography.sectionCaption
        label.textColor = HaruColors.textSecondary
        label.translatesAutoresizingMaskIntoConstraints = false

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = true
        scroll.backgroundColor = HaruColors.surfaceBase
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 8
        scroll.layer?.borderWidth = 0.75
        scroll.layer?.borderColor = HaruColors.borderSubtle.cgColor
        scroll.translatesAutoresizingMaskIntoConstraints = false

        textView.string = draft.text
        textView.font = HaruTypography.body
        textView.textColor = HaruColors.textPrimary
        textView.drawsBackground = false
        textView.isRichText = false
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.delegate = self
        scroll.documentView = textView

        warningLabel.font = .systemFont(ofSize: 11)
        warningLabel.textColor = HaruColors.statusOverdue
        warningLabel.isHidden = true
        warningLabel.translatesAutoresizingMaskIntoConstraints = false

        let cancelButton = NSButton(title: "Cancel", target: self, action: #selector(cancelPressed))
        cancelButton.bezelStyle = .rounded

        saveButton.title = "Save"
        saveButton.bezelStyle = .rounded
        saveButton.keyEquivalent = "\r"
        saveButton.target = self
        saveButton.action = #selector(savePressed)

        let buttons = NSStackView(views: [cancelButton, NSView(), saveButton])
        buttons.orientation = .horizontal
        buttons.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(label)
        root.addSubview(scroll)
        root.addSubview(warningLabel)
        root.addSubview(buttons)

        NSLayoutConstraint.activate([
          label.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
          label.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
          scroll.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 6),
          scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
          scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
          scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 140),
          warningLabel.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 6),
          warningLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
          warningLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
          buttons.topAnchor.constraint(equalTo: warningLabel.bottomAnchor, constant: 10),
          buttons.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
          buttons.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
          buttons.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
        ])
        refreshSaveEnabled()
      }

      override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(textView)
      }

      func textDidChange(_ notification: Notification) {
        draft.text = textView.string
        refreshSaveEnabled()
      }

      private func refreshSaveEnabled() {
        saveButton.isEnabled =
          !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
          && draft.text.utf8.count <= 65536
      }

      @objc private func cancelPressed() { closeSheet() }

      @objc private func savePressed() {
        if commit(draft.text) {
          closeSheet()
        } else {
          warningLabel.isHidden = false
        }
      }

      private func closeSheet() {
        if let window = view.window, let parent = window.sheetParent {
          parent.endSheet(window)
        } else {
          dismiss(nil)
        }
      }
    }
  #else
    private final class BoardEditorController: UIViewController, UITextViewDelegate {
      private var draft: CardDraft
      private let commit: (String) -> Bool
      private let textView = UITextView()
      private let warningLabel = UILabel()
      private var saveBarButton: UIBarButtonItem!

      init(draft: CardDraft, commit: @escaping (String) -> Bool) {
        self.draft = draft
        self.commit = commit
        super.init(nibName: nil, bundle: nil)
        title = "Card text"
      }

      required init?(coder: NSCoder) { nil }

      override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = HaruColors.surfaceBase
        navigationItem.leftBarButtonItem = UIBarButtonItem(
          barButtonSystemItem: .cancel, target: self, action: #selector(cancelPressed))
        saveBarButton = UIBarButtonItem(
          barButtonSystemItem: .save, target: self, action: #selector(savePressed))
        navigationItem.rightBarButtonItem = saveBarButton

        textView.text = draft.text
        textView.font = HaruTypography.body
        textView.textColor = HaruColors.textPrimary
        textView.backgroundColor = HaruColors.surfaceSidebar
        textView.layer.cornerRadius = 10
        textView.textContainerInset = UIEdgeInsets(top: 10, left: 8, bottom: 10, right: 8)
        textView.delegate = self
        textView.translatesAutoresizingMaskIntoConstraints = false

        warningLabel.text = "Card changed elsewhere. Copy your text before closing."
        warningLabel.font = .preferredFont(forTextStyle: .caption1)
        warningLabel.textColor = HaruColors.statusOverdue
        warningLabel.numberOfLines = 0
        warningLabel.isHidden = true
        warningLabel.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(textView)
        view.addSubview(warningLabel)
        NSLayoutConstraint.activate([
          textView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 14),
          textView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
          textView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
          textView.heightAnchor.constraint(equalToConstant: 180),
          warningLabel.topAnchor.constraint(equalTo: textView.bottomAnchor, constant: 8),
          warningLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
          warningLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
        ])
        refreshSaveEnabled()
      }

      override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        textView.becomeFirstResponder()
      }

      func textViewDidChange(_ textView: UITextView) {
        draft.text = textView.text ?? ""
        refreshSaveEnabled()
      }

      private func refreshSaveEnabled() {
        saveBarButton.isEnabled =
          !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
          && draft.text.utf8.count <= 65536
      }

      @objc private func cancelPressed() { dismiss(animated: true) }

      @objc private func savePressed() {
        if commit(draft.text) {
          dismiss(animated: true)
        } else {
          warningLabel.isHidden = false
        }
      }
    }
  #endif

  // MARK: - NoteBoard

  #if os(macOS)
    final class NoteBoard: NSViewController, PHPickerViewControllerDelegate {
      let w: Notebook
      let id: UUID
      let embedded: Bool

      private let privacy = Privacy.shared
      private var selected: String?
      private var group = Set<String>()
      private var mode = BoardMode.pan
      private var pigment = "ink"
      private var weight: CGFloat = 3
      private var cached: GraphSnapshot?
      private var layout: BoardLayout?
      private var snapping = true
      private var transform: CanvasDelta?
      private var multiselect = false
      private var scale: CGFloat = 1
      private var magnification: CGFloat = 1
      private var pendingMove: (String, CGSize)?
      private var move: (String, CGSize)?
      private var showMap = false
      private var jump = 0
      private var connecting: String?
      private var cancellables = Set<AnyCancellable>()

      private var rootStack = NSStackView()
      private var controlsBar = NSStackView()
      private var errorLabel = NSTextField(wrappingLabelWithString: "")
      private var stageContainer = NSView()
      private var viewport: GraphViewport?
      private var emptyState = NSView()
      private var statusContainer = NSView()
      private var statusStack = NSStackView()
      private var activeSheet: NSWindow?
      private let tileViews = NSHashTable<BoardTileView>.weakObjects()

      private var zoom: CGFloat { min(2, max(0.25, scale * magnification)) }
      private var cards: [String: BoardCard] { w.item(id)?.board ?? [:] }

      init(w: Notebook, id: UUID, embedded: Bool = false) {
        self.w = w
        self.id = id
        self.embedded = embedded
        super.init(nibName: nil, bundle: nil)
        title = "Whiteboard"
        if !embedded { preferredContentSize = CGSize(width: 900, height: 640) }
      }

      required init?(coder: NSCoder) { nil }

      private final class BoardRootView: NSView {
        var onAppearanceChange: (() -> Void)?
        override func viewDidChangeEffectiveAppearance() {
          super.viewDidChangeEffectiveAppearance()
          onAppearanceChange?()
        }
      }

      override func loadView() {
        let root = BoardRootView(frame: CGRect(x: 0, y: 0, width: 900, height: 640))
        root.onAppearanceChange = { [weak self] in
          guard let self else { return }
          self.statusContainer.layer?.backgroundColor = HaruColors.surfaceSidebar.cgColor
          self.statusContainer.layer?.borderColor = HaruColors.primaryTone(opacity: 0.08).cgColor
          for tile in self.tileViews.allObjects { tile.refreshAppearance() }
          self.refreshBoard()
        }
        view = root

        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 10
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(rootStack)

        if !embedded {
          let sheetHeader = NSStackView()
          sheetHeader.orientation = .horizontal
          sheetHeader.alignment = .centerY
          let heading = NSTextField(labelWithString: "Whiteboard")
          heading.font = .systemFont(ofSize: 15, weight: .semibold)
          let done = BoardActionButton(title: "Done") { [weak self] in self?.closeBoard() }
          sheetHeader.addArrangedSubview(heading)
          sheetHeader.addArrangedSubview(NSView())
          sheetHeader.addArrangedSubview(done)
          rootStack.addArrangedSubview(sheetHeader)
          sheetHeader.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true
        }

        controlsBar.orientation = .horizontal
        controlsBar.alignment = .centerY
        controlsBar.spacing = 8
        controlsBar.translatesAutoresizingMaskIntoConstraints = false
        rootStack.addArrangedSubview(controlsBar)
        controlsBar.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true

        errorLabel.font = .systemFont(ofSize: 11)
        errorLabel.textColor = HaruColors.validationError
        errorLabel.isHidden = true
        rootStack.addArrangedSubview(errorLabel)
        errorLabel.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true

        stageContainer.translatesAutoresizingMaskIntoConstraints = false
        let pinch = NSMagnificationGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        stageContainer.addGestureRecognizer(pinch)
        rootStack.addArrangedSubview(stageContainer)
        stageContainer.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true
        stageContainer.setContentHuggingPriority(.defaultLow, for: .vertical)

        buildEmptyState()

        statusContainer.wantsLayer = true
        statusContainer.layer?.backgroundColor = HaruColors.surfaceSidebar.cgColor
        statusContainer.layer?.cornerRadius = 10
        statusContainer.layer?.borderWidth = 1
        statusContainer.layer?.borderColor = HaruColors.primaryTone(opacity: 0.08).cgColor
        statusContainer.translatesAutoresizingMaskIntoConstraints = false

        statusStack.orientation = .horizontal
        statusStack.alignment = .centerY
        statusStack.spacing = 8
        statusStack.translatesAutoresizingMaskIntoConstraints = false
        statusContainer.addSubview(statusStack)
        NSLayoutConstraint.activate([
          statusStack.topAnchor.constraint(equalTo: statusContainer.topAnchor, constant: 8),
          statusStack.bottomAnchor.constraint(equalTo: statusContainer.bottomAnchor, constant: -8),
          statusStack.leadingAnchor.constraint(equalTo: statusContainer.leadingAnchor, constant: 12),
          statusStack.trailingAnchor.constraint(
            equalTo: statusContainer.trailingAnchor, constant: -12),
        ])
        rootStack.addArrangedSubview(statusContainer)
        statusContainer.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true

        NSLayoutConstraint.activate([
          rootStack.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
          rootStack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
          rootStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
          rootStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
        ])

        bind()
        rebuildScene()
      }

      private func buildEmptyState() {
        emptyState.translatesAutoresizingMaskIntoConstraints = false
        let v = NSStackView()
        v.orientation = .vertical
        v.alignment = .centerX
        v.spacing = 8
        v.translatesAutoresizingMaskIntoConstraints = false

        let icon = NSImageView()
        if let img = NSImage(systemSymbolName: "square.on.square", accessibilityDescription: nil) {
          icon.image = img.withSymbolConfiguration(
            NSImage.SymbolConfiguration(pointSize: 32, weight: .regular))
        }
        let heading = NSTextField(labelWithString: "Empty whiteboard")
        heading.font = .systemFont(ofSize: 16, weight: .semibold)
        let desc = NSTextField(
          wrappingLabelWithString: "Add a card, pin another note, or switch to Draw to sketch freely."
        )
        desc.font = HaruTypography.supporting
        desc.textColor = HaruColors.textSecondary
        desc.alignment = .center
        let add = BoardActionButton(
          title: "Add card", symbol: "plus", tint: Kind.notes.tint
        ) { [weak self] in
          self?.presentCardEditor(CardDraft(id: UUID().uuidString, original: nil, text: ""))
        }
        v.addArrangedSubview(icon)
        v.addArrangedSubview(heading)
        v.addArrangedSubview(desc)
        v.addArrangedSubview(add)
        emptyState.addSubview(v)
        NSLayoutConstraint.activate([
          v.centerXAnchor.constraint(equalTo: emptyState.centerXAnchor),
          v.centerYAnchor.constraint(equalTo: emptyState.centerYAnchor),
          v.widthAnchor.constraint(lessThanOrEqualToConstant: 360),
        ])
      }

      private func bind() {
        w.objectWillChange
          .receive(on: RunLoop.main)
          .sink { [weak self] _ in self?.rebuildScene() }
          .store(in: &cancellables)
        w.$error
          .receive(on: RunLoop.main)
          .sink { [weak self] message in
            guard let self else { return }
            self.errorLabel.stringValue = message ?? ""
            self.errorLabel.isHidden = message == nil
          }
          .store(in: &cancellables)
        w.objectWillChange
          .receive(on: RunLoop.main)
          .sink { [weak self] _ in DispatchQueue.main.async { self?.refreshControls() } }
          .store(in: &cancellables)
        privacy.$locked
          .receive(on: RunLoop.main)
          .sink { [weak self] locked in
            guard let self, locked else { return }
            if let sheet = self.activeSheet {
              self.view.window?.endSheet(sheet)
              self.activeSheet = nil
            }
            if !self.embedded { self.closeBoard() }
            self.refreshAll()
          }
          .store(in: &cancellables)
      }

      private func closeBoard() {
        if let window = view.window, let parent = window.sheetParent {
          parent.endSheet(window)
        } else {
          dismiss(nil)
        }
      }

      @objc private func handlePinch(_ gesture: NSMagnificationGestureRecognizer) {
        switch gesture.state {
        case .began, .changed:
          magnification = max(0.25, 1 + gesture.magnification)
          refreshBoard()
          refreshControls()
        case .ended, .cancelled:
          scale = min(2, max(0.25, scale * max(0.25, 1 + gesture.magnification)))
          magnification = 1
          refreshBoard()
          refreshControls()
        default:
          break
        }
      }

      private func rebuildScene() {
        let snapshot = scene()
        cached = snapshot
        layout = BoardLayout(snapshot, cards)
        transform = nil
        group.formIntersection(cards.keys)
        if let key = selected, cards[key] == nil { selected = nil }
        refreshAll()
      }

      private func refreshAll() {
        let available = !privacy.locked && (w.item(id).map { !$0.trashed } ?? false)
        controlsBar.isHidden = !available
        stageContainer.isHidden = !available
        statusContainer.isHidden = !available
        guard available else { return }
        refreshControls()
        refreshBoard()
        refreshStatusBar()
      }

      private func refreshControls() {
        for v in controlsBar.arrangedSubviews {
          controlsBar.removeArrangedSubview(v)
          v.removeFromSuperview()
        }

        let addCard = BoardActionButton(
          title: "Card", symbol: "plus", tint: Kind.notes.tint,
          tooltip: String(localized: "Add text card")
        ) { [weak self] in
          self?.presentCardEditor(CardDraft(id: UUID().uuidString, original: nil, text: ""))
        }

        let imageBtn = BoardActionButton(
          title: "Image", symbol: "photo", tooltip: String(localized: "Image")
        ) { [weak self] in
          self?.showImageMenu()
        }

        let pinBtn = BoardActionButton(
          title: "Pin note", symbol: "pin", tooltip: String(localized: "Pin note")
        ) { [weak self] in
          self?.showPinNoteMenu()
        }

        let modeSeg = NSSegmentedControl()
        modeSeg.segmentCount = BoardMode.allCases.count
        for (idx, item) in BoardMode.allCases.enumerated() {
          modeSeg.setLabel(item.rawValue.capitalized, forSegment: idx)
        }
        modeSeg.selectedSegment = BoardMode.allCases.firstIndex(of: mode) ?? 0
        modeSeg.controlSize = .small
        modeSeg.target = self
        modeSeg.action = #selector(modeChanged(_:))

        controlsBar.addArrangedSubview(addCard)
        controlsBar.addArrangedSubview(imageBtn)
        controlsBar.addArrangedSubview(pinBtn)
        controlsBar.addArrangedSubview(NSView())
        controlsBar.addArrangedSubview(modeSeg)

        if mode == .draw {
          let penBtn = BoardActionButton(
            title: "\(Int(weight))pt", symbol: "circle.fill", tint: inkColor(pigment),
            tooltip: String(localized: "Pen color and width")
          ) { [weak self] in
            self?.showPenMenu()
          }
          controlsBar.addArrangedSubview(penBtn)
        } else if mode == .pan {
          let multiBtn = BoardActionButton(
            symbol: multiselect ? "checkmark.circle.fill" : "checkmark.circle",
            tint: multiselect ? Kind.notes.tint : HaruColors.textSecondary,
            tooltip: String(localized: "Select multiple")
          ) { [weak self] in
            guard let self else { return }
            self.multiselect.toggle()
            if self.multiselect {
              self.group = self.selectionKeys
              self.selected = nil
              self.connecting = nil
            } else {
              self.group = []
            }
            self.refreshAll()
          }
          controlsBar.addArrangedSubview(multiBtn)
        }

        controlsBar.addArrangedSubview(NSView())

        let undoBtn = BoardActionButton(
          symbol: "arrow.uturn.backward", tooltip: String(localized: "Undo")
        ) { [weak w] in w?.reverseChange() }
        undoBtn.isEnabled = w.actionName != nil && !w.hasDrafts

        let redoBtn = BoardActionButton(
          symbol: "arrow.uturn.forward", tooltip: String(localized: "Redo")
        ) { [weak w] in w?.reverseChange(redo: true) }
        redoBtn.isEnabled = w.redoName != nil && !w.hasDrafts

        let zoomOutBtn = BoardActionButton(
          symbol: "minus.magnifyingglass", tooltip: String(localized: "Zoom out")
        ) { [weak self] in
          guard let self else { return }
          self.scale = max(0.25, self.scale / 1.25)
          self.refreshControls()
          self.refreshBoard()
        }

        let zoomBtn = BoardActionButton(
          title: "\(Int(zoom * 100))%", tooltip: String(localized: "\(Int(zoom * 100))%")
        ) { [weak self] in
          self?.showZoomMenu()
        }

        let zoomInBtn = BoardActionButton(
          symbol: "plus.magnifyingglass", tooltip: String(localized: "Zoom in")
        ) { [weak self] in
          guard let self else { return }
          self.scale = min(2, self.scale * 1.25)
          self.refreshControls()
          self.refreshBoard()
        }

        for btn in [undoBtn, redoBtn, zoomOutBtn, zoomBtn, zoomInBtn] {
          controlsBar.addArrangedSubview(btn)
        }
      }

      @objc private func modeChanged(_ sender: NSSegmentedControl) {
        guard BoardMode.allCases.indices.contains(sender.selectedSegment) else { return }
        mode = BoardMode.allCases[sender.selectedSegment]
        connecting = nil
        if mode != .pan {
          multiselect = false
          selected = nil
          group = []
        }
        refreshAll()
      }

      private func showPinNoteMenu() {
        let menu = NSMenu(title: "Pin note")
        let notes = w.items.filter { !$0.trashed && $0.id != id }
        for note in notes {
          menu.addItem(
            MenuClosureItem(title: note.name) { [weak self] in
              guard let self else { return }
              var card = self.newCard()
              card.note = note.id.uuidString
              let key = UUID().uuidString
              self.save(key, card)
              self.mode = .pan
              self.multiselect = false
              self.group = []
              self.selected = key
              self.refreshAll()
            })
        }
        if notes.isEmpty {
          let item = NSMenuItem(title: "No other notes", action: nil, keyEquivalent: "")
          item.isEnabled = false
          menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
      }

      private func showPenMenu() {
        let menu = NSMenu(title: "Pen")
        menu.addItem(.sectionHeader(title: "Color"))
        for color in ["ink", "blue", "red", "green"] {
          let item = MenuClosureItem(title: color.capitalized) { [weak self] in
            self?.pigment = color
            self?.refreshControls()
            self?.refreshBoard()
          }
          item.state = pigment == color ? .on : .off
          menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: "Width"))
        for w in [2, 3, 6, 12] {
          let item = MenuClosureItem(title: "\(w) pt") { [weak self] in
            self?.weight = CGFloat(w)
            self?.refreshControls()
            self?.refreshBoard()
          }
          item.state = Int(weight) == w ? .on : .off
          menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
      }

      private func showZoomMenu() {
        let menu = NSMenu(title: "Zoom")
        menu.addItem(
          MenuClosureItem(title: "Actual size (100%)") { [weak self] in
            self?.scale = 1
            self?.refreshControls()
            self?.refreshBoard()
          })
        menu.addItem(
          MenuClosureItem(title: "Find on board") { [weak self] in
            self?.presentFindCard()
          })
        menu.addItem(.separator())
        let snapItem = MenuClosureItem(title: "Snap and show guides") { [weak self] in
          self?.snapping.toggle()
          self?.refreshBoard()
        }
        snapItem.state = snapping ? .on : .off
        menu.addItem(snapItem)

        let mapItem = MenuClosureItem(title: "Minimap") { [weak self] in
          self?.showMap.toggle()
          self?.refreshBoard()
        }
        mapItem.state = showMap ? .on : .off
        menu.addItem(mapItem)

        let zoomSel = MenuClosureItem(title: "Zoom to selection") { [weak self] in
          guard let self else { return }
          self.scale = 1
          self.jump += 1
          self.refreshControls()
          self.refreshBoard()
        }
        zoomSel.isEnabled = selected != nil
        menu.addItem(zoomSel)
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
      }

      private func showImageMenu() {
        let menu = NSMenu(title: String(localized: "Image"))
        menu.addItem(
          MenuClosureItem(title: String(localized: "Photo Library")) { [weak self] in
            self?.presentPhotoPicker()
          })
        menu.addItem(
          MenuClosureItem(title: String(localized: "Choose file…")) { [weak self] in
            self?.chooseImageFile()
          })
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
      }

      private func presentPhotoPicker() {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 1
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        presentAsSheet(picker)
      }

      func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        dismiss(picker)
        guard let provider = results.first?.itemProvider,
          provider.hasItemConformingToTypeIdentifier(UTType.image.identifier)
        else { return }
        provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) {
          [weak self] data, error in
          Task { @MainActor [weak self] in
            guard let self else { return }
            if let error {
              self.w.error = error.localizedDescription
            } else if let data {
              await self.addImage(data, "Photo")
            } else {
              self.w.error = "Unable to load the selected photo."
            }
          }
        }
      }

      private func chooseImageFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.begin { [weak self] response in
          guard response == .OK, let url = panel.url, let self else { return }
          do {
            guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size <= 32 * 1024 * 1024
            else {
              self.w.error = "Choose an image up to 32 MiB."
              return
            }
            let data = try Data(contentsOf: url)
            let name = url.lastPathComponent
            Task { await self.addImage(data, name) }
          } catch {
            self.w.error = error.localizedDescription
          }
        }
      }

      private func presentCardEditor(_ draft: CardDraft) {
        guard let hostWindow = view.window else { return }
        let editor = BoardEditorController(draft: draft) { [weak self] text in
          guard let self, self.cards[draft.id] == draft.original else { return false }
          var card = draft.original ?? self.newCard()
          card.text = text
          self.save(draft.id, card)
          self.mode = .pan
          self.multiselect = false
          self.group = []
          self.selected = draft.id
          self.refreshAll()
          return true
        }
        let sheet = NSWindow(contentViewController: editor)
        sheet.isReleasedWhenClosed = false
        sheet.setContentSize(editor.preferredContentSize)
        activeSheet = sheet
        hostWindow.beginSheet(sheet) { [weak self] _ in self?.activeSheet = nil }
      }

      private func presentFindCard() {
        guard !privacy.locked, let cached, let hostWindow = view.window else { return }
        let nav = GraphNavigator(graph: cached, title: "Find on board") { [weak self] node in
          guard let self else { return }
          self.mode = .pan
          self.multiselect = false
          self.connecting = nil
          self.group = []
          self.selected = node.key
          self.scale = 1
          self.jump += 1
          self.refreshAll()
        }
        let sheet = NSWindow(contentViewController: nav)
        sheet.isReleasedWhenClosed = false
        sheet.setContentSize(nav.preferredContentSize)
        activeSheet = sheet
        hostWindow.beginSheet(sheet) { [weak self] _ in self?.activeSheet = nil }
      }

      private func showConflictAlert() {
        let alert = NSAlert()
        alert.messageText = "The board changed. Try again."
        alert.addButton(withTitle: "OK")
        if let window = view.window {
          alert.beginSheetModal(for: window)
        } else {
          alert.runModal()
        }
      }

      private func refreshBoard() {
        if cards.isEmpty && mode != .draw {
          viewport?.removeFromSuperview()
          viewport = nil
          if emptyState.superview == nil {
            stageContainer.addSubview(emptyState)
            NSLayoutConstraint.activate([
              emptyState.topAnchor.constraint(equalTo: stageContainer.topAnchor),
              emptyState.bottomAnchor.constraint(equalTo: stageContainer.bottomAnchor),
              emptyState.leadingAnchor.constraint(equalTo: stageContainer.leadingAnchor),
              emptyState.trailingAnchor.constraint(equalTo: stageContainer.trailingAnchor),
            ])
          }
          return
        }

        emptyState.removeFromSuperview()
        let needsRefresh = selected.map { layout?.boxes[$0] == nil } ?? false
        let snapshot = !needsRefresh ? (cached ?? scene()) : scene()
        if let viewport {
          viewport.update(
            graph: snapshot,
            selection: selected,
            focus: nil,
            zoom: zoom,
            highlight: [:],
            tint: Kind.notes.tint,
            boardMode: true,
            minimap: showMap,
            jump: jump,
            tool: inputTool,
            motion: projection,
            selectionSet: selectionKeys,
            handles: { [weak self] cam in self?.handles(cam) }
          )
        } else {
          let vp = GraphViewport(
            graph: snapshot,
            selection: selected,
            focus: nil,
            zoom: zoom,
            highlight: [:],
            tint: Kind.notes.tint,
            select: { [weak self] key in
              self?.choose(key)
              self?.scale = 1
              self?.refreshAll()
            },
            boardMode: true,
            minimap: showMap,
            jump: jump,
            tool: inputTool,
            motion: projection,
            selectionSet: selectionKeys,
            handles: { [weak self] cam in self?.handles(cam) },
            card: { [weak self] node in
              guard let self else { return NSView() }
              return self.makeTile(node)
            }
          )
          vp.translatesAutoresizingMaskIntoConstraints = false
          stageContainer.addSubview(vp)
          NSLayoutConstraint.activate([
            vp.topAnchor.constraint(equalTo: stageContainer.topAnchor),
            vp.bottomAnchor.constraint(equalTo: stageContainer.bottomAnchor),
            vp.leadingAnchor.constraint(equalTo: stageContainer.leadingAnchor),
            vp.trailingAnchor.constraint(equalTo: stageContainer.trailingAnchor),
          ])
          viewport = vp
        }
        refreshTiles(for: snapshot)
      }

      private func refreshTiles(for snapshot: GraphSnapshot) {
        let nodes = Dictionary(uniqueKeysWithValues: snapshot.nodes.map { ($0.key, $0) })
        let activeKeys = selectionKeys
        for tile in tileViews.allObjects {
          guard let node = nodes[tile.key] else { continue }
          tile.configure(
            node: node, card: cards[tile.key], active: activeKeys.contains(tile.key), zoom: zoom)
        }
      }

      private func makeTile(_ node: GraphSnapshot.Node) -> ChartSurface {
        let key = node.key
        let original = cards[key]
        let active = selectionKeys.contains(key)
        let tile = BoardTileView(
          w: w,
          noteID: id,
          node: node,
          card: original,
          active: active,
          zoom: zoom,
          onSelect: { [weak self] in
            self?.choose(key)
            self?.refreshAll()
          },
          onDoubleTap: { [weak self] in
            guard let self else { return }
            let current = self.cards[key]
            if let note = current?.note,
              let row = self.w.item(UUID(uuidString: note)), !row.trashed
            {
              if !self.embedded { self.closeBoard() }
              self.w.reveal(row)
            } else if let card = current, card.ink == nil, card.image == nil {
              self.presentCardEditor(CardDraft(id: key, original: card, text: card.text))
            }
          },
          onDragUpdate: { [weak self] delta in
            guard let self else { return }
            self.move = (key, delta)
            self.refreshBoard()
          },
          onDragEnd: { [weak self] delta in
            guard let self else { return }
            self.move = nil
            self.commitDrag(key: key, translation: delta)
          }
        )
        tileViews.add(tile)
        return tile
      }

      private func refreshStatusBar() {
        for v in statusStack.arrangedSubviews {
          statusStack.removeArrangedSubview(v)
          v.removeFromSuperview()
        }

        if mode != .pan {
          let icon = NSImageView()
          if let img = NSImage(systemSymbolName: mode.icon, accessibilityDescription: nil) {
            let cfg = NSImage.SymbolConfiguration(pointSize: 12, weight: .regular)
              .applying(.init(paletteColors: [Kind.notes.tint]))
            icon.image = img.withSymbolConfiguration(cfg)
          }
          let text = NSTextField(
            labelWithString: mode == .select
              ? "Drag a box around objects to select them."
              : mode == .draw ? "Draw freely on the canvas." : "Drag over ink strokes to erase."
          )
          text.font = HaruTypography.compactControl
          text.textColor = HaruColors.textSecondary
          let done = BoardActionButton(title: "Done") { [weak self] in
            self?.mode = .pan
            self?.refreshAll()
          }
          statusStack.addArrangedSubview(icon)
          statusStack.addArrangedSubview(text)
          statusStack.addArrangedSubview(NSView())
          statusStack.addArrangedSubview(done)
        } else if multiselect {
          let countLabel = NSTextField(labelWithString: "\(group.count) selected")
          countLabel.font = HaruTypography.compactControlMedium
          let groupBtn = BoardActionButton(title: "Group") { [weak self] in
            guard let self else { return }
            self.updateSelection(self.group, groupID: UUID().uuidString)
          }
          groupBtn.isEnabled = group.count >= 2
          statusStack.addArrangedSubview(countLabel)
          statusStack.addArrangedSubview(groupBtn)
          if group.contains(where: { cards[$0]?.groupID != nil }) {
            statusStack.addArrangedSubview(
              BoardActionButton(title: "Ungroup") { [weak self] in
                guard let self else { return }
                self.updateSelection(self.group)
              })
          }
          statusStack.addArrangedSubview(
            BoardActionButton(title: "Select all") { [weak self] in
              guard let self else { return }
              self.group = Set(self.cards.keys)
              self.refreshAll()
            })
          statusStack.addArrangedSubview(
            BoardActionButton(title: "Clear") { [weak self] in
              self?.group = []
              self?.refreshAll()
            })
          statusStack.addArrangedSubview(NSView())
          let removeBtn = BoardActionButton(title: "Remove") { [weak self] in
            guard let self else { return }
            self.remove(self.group)
            self.refreshAll()
          }
          removeBtn.isEnabled = !group.isEmpty
          statusStack.addArrangedSubview(removeBtn)
          statusStack.addArrangedSubview(
            BoardActionButton(title: "Done", tint: Kind.notes.tint) { [weak self] in
              self?.multiselect = false
              self?.group = []
              self?.refreshAll()
            })
        } else if connecting != nil {
          let label = NSTextField(labelWithString: "Click a destination card to connect.")
          label.font = HaruTypography.compactControl
          label.textColor = Kind.notes.tint
          let cancel = BoardActionButton(title: "Cancel") { [weak self] in
            self?.connecting = nil
            self?.refreshAll()
          }
          statusStack.addArrangedSubview(label)
          statusStack.addArrangedSubview(NSView())
          statusStack.addArrangedSubview(cancel)
        } else if let key = selected, let card = cards[key] {
          if card.groupID != nil {
            statusStack.addArrangedSubview(
              BoardActionButton(title: "Ungroup") { [weak self] in
                guard let self else { return }
                self.updateSelection(self.selectionKeys)
              })
          }
          if let note = card.note {
            statusStack.addArrangedSubview(
              BoardActionButton(
                title: "Open note", symbol: "arrow.up.right", tint: Kind.notes.tint
              ) { [weak self] in
                guard let self, let row = self.w.item(UUID(uuidString: note)), !row.trashed else {
                  return
                }
                if !self.embedded { self.closeBoard() }
                self.w.reveal(row)
              })
          } else if card.ink == nil && card.image == nil {
            statusStack.addArrangedSubview(
              BoardActionButton(title: "Edit", symbol: "pencil", tint: Kind.notes.tint) {
                [weak self] in
                self?.presentCardEditor(CardDraft(id: key, original: card, text: card.text))
              })
          }
          if card.target != nil {
            statusStack.addArrangedSubview(
              BoardActionButton(title: "Disconnect", symbol: "link.badge.minus") { [weak self] in
                var next = card
                next.target = nil
                self?.save(key, next)
              })
          } else if card.ink == nil && cards.count > 1 {
            statusStack.addArrangedSubview(
              BoardActionButton(title: "Connect", symbol: "link.badge.plus") { [weak self] in
                self?.connecting = key
                self?.refreshAll()
              })
          }
          statusStack.addArrangedSubview(NSView())
          statusStack.addArrangedSubview(
            BoardActionButton(title: "Remove", symbol: "trash") { [weak self] in
              guard let self else { return }
              if card.groupID != nil {
                self.remove(self.selectionKeys)
              } else {
                self.save(key, nil)
              }
              self.selected = nil
              self.refreshAll()
            })
        } else {
          let hint = NSTextField(
            labelWithString: "Click a card to select, double-click to edit, or drag its top bar to move."
          )
          hint.font = .systemFont(ofSize: 11)
          hint.textColor = HaruColors.textSecondary
          statusStack.addArrangedSubview(hint)
        }
      }

      // MARK: Shared Board Logic

      private var inputTool: CanvasTool? {
        guard mode != .pan else { return nil }
        return CanvasTool(
          mode: mode == .draw ? .ink : mode == .erase ? .erase : .marquee,
          color: inkColor(pigment), weight: weight
        ) { [weak self] points, hits, pressure in
          guard let self else { return }
          switch self.mode {
          case .draw:
            guard let first = points.first else { return }
            let pad = self.weight / 2 + 2
            let x = max(0, (points.map(\.x).min() ?? first.x) - pad)
            let y = max(0, (points.map(\.y).min() ?? first.y) - pad)
            var path = points.map { [$0.x - x, $0.y - y] }
            if path.count < 2 || path.allSatisfy({ $0 == path.first }) {
              path = [[first.x - x, first.y - y], [first.x - x + 0.01, first.y - y]]
            }
            self.save(
              UUID().uuidString,
              BoardCard(
                text: "", x: x, y: y, ink: path, weight: self.weight, pigment: self.pigment,
                pressure: pressure?.count == path.count ? pressure : nil))
          case .erase:
            self.remove(hits)
          case .select:
            self.mode = .pan
            self.group = self.expanded(hits)
            self.multiselect = true
            self.refreshAll()
          case .pan: break
          }
        }
      }

      private func choose(_ key: String) {
        if multiselect {
          let members = expanded([key])
          if group.contains(key) { group.subtract(members) } else { group.formUnion(members) }
          return
        }
        if let source = connecting, source != key, var card = cards[source], cards[key]?.ink == nil {
          card.target = key
          save(source, card)
          connecting = nil
        }
        selected = key
      }

      private func expanded(_ keys: Set<String>) -> Set<String> {
        var result = keys
        var seen = Set<String>()
        let values = cards
        for key in keys {
          if let id = values[key]?.groupID, seen.insert(id).inserted,
            let members = layout?.groups[id]
          {
            result.formUnion(members)
          }
        }
        return result
      }

      private var selectionKeys: Set<String> {
        if multiselect { return group }
        return selected.map { expanded([$0]) } ?? []
      }

      private func updateSelection(
        _ keys: Set<String>, delta: CanvasDelta? = nil, groupID: String? = nil
      ) {
        guard !privacy.locked, var row = w.item(id), !row.trashed, var values = row.board,
          let layout, !keys.isEmpty
        else { return }
        for key in keys {
          guard var card = values[key], let box = layout.boxes[key] else { return }
          if let delta {
            let next = box.applying(delta)
            guard (0...100000).contains(next.rect.minX), (0...100000).contains(next.rect.minY)
            else {
              w.error = "Move the selection farther from the board edge first."
              return
            }
            card.x = next.rect.minX
            card.y = next.rect.minY
            card.scale = min(10, max(0.1, next.scale))
            card.rotation = next.angle
          } else {
            card.groupID = groupID
          }
          values[key] = card
        }
        row.board = values
        w.save(row)
      }

      private func handles(_ camera: CanvasCamera) -> CanvasHandles? {
        guard mode == .pan, connecting == nil, move == nil, pendingMove == nil,
          let layout
        else { return nil }
        let keys = selectionKeys
        guard !keys.isEmpty else { return nil }
        return CanvasHandles(
          camera: camera,
          boxes: keys.compactMap { layout.boxes[$0] },
          snap: snapping,
          preview: transform,
          onPreview: { [weak self] delta in
            self?.transform = delta
            self?.refreshBoard()
          },
          commit: { [weak self] delta in
            self?.transform = nil
            self?.updateSelection(keys, delta: delta)
          }
        )
      }

      private var projection: BoardMotion? {
        if let transform { return BoardMotion(keys: selectionKeys, dx: 0, dy: 0, delta: transform) }
        return (move ?? pendingMove).map { motion(cards, $0.0, $0.1) }
      }

      private func commitDrag(key: String, translation: CGSize) {
        guard var row = w.item(id), !privacy.locked, !row.trashed, let values = row.board else {
          return
        }
        let shift = motion(values, key, translation)
        guard shift.dx != 0 || shift.dy != 0 else {
          refreshBoard()
          return
        }
        var positions = [String: [CGFloat]]()
        for k in shift.keys {
          guard let card = values[k] else { continue }
          positions[k] = [card.x + shift.dx, card.y + shift.dy]
        }
        guard !positions.isEmpty else { return }
        guard row.revision > 0, !w.hasDrafts else {
          for (k, point) in positions {
            row.board?[k]?.x = point[0]
            row.board?[k]?.y = point[1]
          }
          w.save(row)
          return
        }
        let edit = Storage.BoardEdit(positions: positions)
        let noteID = row.id
        let revision = row.revision
        let modified = Date()
        if !w.submitDrop(
          action: "edit details",
          preview: { [weak self] in
            self?.pendingMove = (key, translation)
            self?.refreshBoard()
          },
          write: {
            try Storage.editBoard(noteID, revision: revision, edit: edit, modified: modified)
          },
          finish: { [weak self] _ in
            self?.pendingMove = nil
            self?.refreshBoard()
          })
        {
          showConflictAlert()
        }
      }

      private static func displacement(_ delta: CGSize, zoom: CGFloat, x: CGFloat, y: CGFloat)
        -> CGSize
      {
        CGSize(
          width: min(100000 - x, max(-x, delta.width / zoom)),
          height: min(100000 - y, max(-y, delta.height / zoom)))
      }

      private func motion(_ values: [String: BoardCard], _ key: String, _ delta: CGSize)
        -> BoardMotion
      {
        let keys = group.contains(key) ? group : expanded([key])
        var dx = delta.width / zoom
        var dy = delta.height / zoom
        var guides: CanvasAlignment?
        if snapping, let layout, delta != .zero {
          let bounds = keys.reduce(CGRect.null) { $0.union(layout.boxes[$1]?.bounds ?? .null) }
          if !bounds.isNull {
            let match = layout.targets(excluding: keys).align(bounds, dx: dx, dy: dy, zoom: zoom)
            guides = match
            dx = match.dx
            dy = match.dy
          }
        }
        for k in keys {
          guard let c = values[k] else { continue }
          let bounded = Self.displacement(CGSize(width: dx, height: dy), zoom: 1, x: c.x, y: c.y)
          dx = bounded.width
          dy = bounded.height
        }
        return BoardMotion(
          keys: keys, dx: dx, dy: dy,
          guideX: guides?.dx == dx ? guides?.guideX : nil,
          guideY: guides?.dy == dy ? guides?.guideY : nil)
      }

      private func addImage(_ data: Data, _ name: String) async {
        guard data.count <= 32 * 1024 * 1024 else {
          w.error = "Choose an image up to 32 MiB."
          return
        }
        guard await Task.detached(operation: { BoardThumbnailDecoder.thumbnail(data) != nil }).value
        else {
          w.error = "Unsupported image."
          return
        }
        guard !Task.isCancelled, view.window != nil, !privacy.locked,
          let row = w.item(id), !row.trashed
        else { return }
        do {
          var card = newCard()
          card.image = String(try w.stageFile(data, for: id).dropFirst("haru-file:".count))
          card.text = name
          let key = UUID().uuidString
          save(key, card)
          mode = .pan
          multiselect = false
          group = []
          selected = key
          refreshAll()
        } catch {
          w.error = error.localizedDescription
        }
      }

      private func remove(_ keys: Set<String>) {
        guard !keys.isEmpty, !privacy.locked, var row = w.item(id), !row.trashed,
          var values = row.board
        else { return }
        for key in keys { values[key] = nil }
        for (key, card) in values where card.target.map(keys.contains) == true {
          values[key]?.target = nil
        }
        row.board = values.isEmpty ? nil : values
        w.save(row)
        group.subtract(keys)
      }

      private func newCard() -> BoardCard {
        let anchor = selected.flatMap { cards[$0] }
        var card = BoardCard(text: "", x: anchor.map { $0.x + 260 } ?? 300, y: anchor?.y ?? 300)
        if card.x > 100000 { card.x = 300 }
        let existing = cards.values
        while existing.contains(where: { abs($0.x - card.x) < 220 && abs($0.y - card.y) < 154 }) {
          card.y += 190
          if card.y > 100000 {
            card.y = 300
            card.x += 260
          }
          if card.x > 100000 { break }
        }
        return card
      }

      private func save(_ key: String, _ card: BoardCard?) {
        guard !privacy.locked, var row = w.item(id), !row.trashed else { return }
        var next = row.board ?? [:]
        next[key] = card
        if card == nil {
          for source in next.keys where next[source]?.target == key { next[source]?.target = nil }
        }
        row.board = next.isEmpty ? nil : next
        w.save(row)
      }

      private func scene() -> GraphSnapshot {
        let values = cards
        var nodes = [GraphSnapshot.Node]()
        var edges = [GraphSnapshot.Edge]()
        var width: CGFloat = 1600
        var height: CGFloat = 1200
        let document = CanvasDocument.whiteboard(id: id, cards: values)
        nodes.reserveCapacity(values.count)
        var links = [(String, String)]()
        for element in document.elements {
          let key = element.id
          let x = element.x
          let y = element.y
          let title: String
          switch element.content {
          case .connector(let source, let target):
            if values[source]?.ink == nil { links.append((source, target)) }
            continue
          case .ink(let ink, let pressure, let weight, let pigment, _, _):
            nodes.append(
              .init(
                key: key, id: key, title: "Ink", state: "ink", domain: .notes,
                revision: nil, x: x, y: y, objectWidth: element.width, objectHeight: element.height,
                weight: weight, ink: ink, pigment: pigment, pressure: pressure,
                scale: element.scale, rotation: element.rotation))
            width = max(width, x + element.width + 600)
            height = max(height, y + element.height + 600)
            continue
          case .reference(let ref, _):
            if let note = w.item(UUID(uuidString: ref)), !note.trashed {
              title = note.name
            } else {
              title = "Unavailable note"
            }
          case .text(let value), .image(_, _, let value):
            title = value
          case .shape:
            continue
          }
          nodes.append(
            .init(
              key: key, id: key, title: title, state: "linked", domain: .notes,
              revision: nil, x: x, y: y, scale: element.scale, rotation: element.rotation))
          width = max(width, x + element.width + 600)
          height = max(height, y + element.height + 600)
        }
        var placements = [String: CanvasBox]()
        for node in nodes {
          let box = CanvasBox(
            rect: CGRect(
              x: node.x, y: node.y, width: node.objectWidth ?? 220,
              height: node.objectHeight ?? 154),
            scale: node.scale ?? 1, angle: node.rotation ?? 0)
          width = max(width, box.bounds.maxX + 600)
          height = max(height, box.bounds.maxY + 600)
          if !links.isEmpty { placements[node.key] = box }
        }
        for (source, target) in links {
          guard let a = placements[source], let b = placements[target] else { continue }
          edges.append(
            .init(
              source: source, target: target, kind: "related", context: nil,
              blocking: false, points: BoardMotion.route(a, b)))
        }
        return GraphSnapshot(
          nodes: nodes, edges: edges, conflicts: [], width: width, height: height,
          cardWidth: 220, cardHeight: 154, ready: [], order: [], criticalPath: [],
          criticalMinutes: nil, truncated: false)
      }
    }
  #else
    final class NoteBoard: UIViewController, PHPickerViewControllerDelegate,
      UIDocumentPickerDelegate
    {
      let w: Notebook
      let id: UUID
      let embedded: Bool

      private let privacy = Privacy.shared
      private var selected: String?
      private var group = Set<String>()
      private var mode = BoardMode.pan
      private var pigment = "ink"
      private var weight: CGFloat = 3
      private var cached: GraphSnapshot?
      private var layout: BoardLayout?
      private var snapping = true
      private var transform: CanvasDelta?
      private var multiselect = false
      private var scale: CGFloat = 1
      private var magnification: CGFloat = 1
      private var pendingMove: (String, CGSize)?
      private var move: (String, CGSize)?
      private var showMap = false
      private var jump = 0
      private var connecting: String?
      private var cancellables = Set<AnyCancellable>()

      private let rootStack = UIStackView()
      private let controlsScroll = UIScrollView()
      private let controlsBar = UIStackView()
      private let errorLabel = UILabel()
      private let stageContainer = UIView()
      private var viewport: GraphViewport?
      private let emptyState = UIView()
      private let statusContainer = UIView()
      private let statusScroll = UIScrollView()
      private let statusStack = UIStackView()
      private let tileViews = NSHashTable<BoardTileView>.weakObjects()

      private var zoom: CGFloat { min(2, max(0.25, scale * magnification)) }
      private var cards: [String: BoardCard] { w.item(id)?.board ?? [:] }

      init(w: Notebook, id: UUID, embedded: Bool = false) {
        self.w = w
        self.id = id
        self.embedded = embedded
        super.init(nibName: nil, bundle: nil)
        title = "Whiteboard"
      }

      required init?(coder: NSCoder) { nil }

      override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = HaruColors.surfaceBase
        view.tintColor = Kind.notes.tint

        if !embedded {
          navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "Done", style: .done, target: self, action: #selector(closeBoard))
        }

        rootStack.axis = .vertical
        rootStack.alignment = .fill
        rootStack.spacing = 10
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(rootStack)

        controlsScroll.showsHorizontalScrollIndicator = false
        controlsScroll.translatesAutoresizingMaskIntoConstraints = false
        controlsBar.axis = .horizontal
        controlsBar.alignment = .center
        controlsBar.spacing = 8
        controlsBar.translatesAutoresizingMaskIntoConstraints = false
        controlsScroll.addSubview(controlsBar)
        NSLayoutConstraint.activate([
          controlsBar.topAnchor.constraint(equalTo: controlsScroll.contentLayoutGuide.topAnchor),
          controlsBar.bottomAnchor.constraint(
            equalTo: controlsScroll.contentLayoutGuide.bottomAnchor),
          controlsBar.leadingAnchor.constraint(
            equalTo: controlsScroll.contentLayoutGuide.leadingAnchor),
          controlsBar.trailingAnchor.constraint(
            equalTo: controlsScroll.contentLayoutGuide.trailingAnchor),
          controlsBar.heightAnchor.constraint(equalTo: controlsScroll.frameLayoutGuide.heightAnchor),
          controlsScroll.heightAnchor.constraint(equalToConstant: 40),
        ])
        rootStack.addArrangedSubview(controlsScroll)

        errorLabel.font = .preferredFont(forTextStyle: .caption1)
        errorLabel.textColor = HaruColors.validationError
        errorLabel.numberOfLines = 0
        errorLabel.isHidden = true
        rootStack.addArrangedSubview(errorLabel)

        stageContainer.translatesAutoresizingMaskIntoConstraints = false
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        stageContainer.addGestureRecognizer(pinch)
        rootStack.addArrangedSubview(stageContainer)

        buildEmptyState()

        statusContainer.backgroundColor = HaruColors.surfaceSidebar
        statusContainer.layer.cornerRadius = 10
        statusContainer.layer.borderWidth = 1
        statusContainer.layer.borderColor = HaruColors.primaryTone(opacity: 0.08).cgColor

        statusScroll.showsHorizontalScrollIndicator = false
        statusScroll.translatesAutoresizingMaskIntoConstraints = false
        statusStack.axis = .horizontal
        statusStack.alignment = .center
        statusStack.spacing = 8
        statusStack.translatesAutoresizingMaskIntoConstraints = false
        statusScroll.addSubview(statusStack)
        statusContainer.addSubview(statusScroll)
        NSLayoutConstraint.activate([
          statusScroll.topAnchor.constraint(equalTo: statusContainer.topAnchor, constant: 6),
          statusScroll.bottomAnchor.constraint(equalTo: statusContainer.bottomAnchor, constant: -6),
          statusScroll.leadingAnchor.constraint(
            equalTo: statusContainer.leadingAnchor, constant: 10),
          statusScroll.trailingAnchor.constraint(
            equalTo: statusContainer.trailingAnchor, constant: -10),
          statusScroll.heightAnchor.constraint(equalToConstant: 36),
          statusStack.topAnchor.constraint(equalTo: statusScroll.contentLayoutGuide.topAnchor),
          statusStack.bottomAnchor.constraint(
            equalTo: statusScroll.contentLayoutGuide.bottomAnchor),
          statusStack.leadingAnchor.constraint(
            equalTo: statusScroll.contentLayoutGuide.leadingAnchor),
          statusStack.trailingAnchor.constraint(
            equalTo: statusScroll.contentLayoutGuide.trailingAnchor),
          statusStack.heightAnchor.constraint(equalTo: statusScroll.frameLayoutGuide.heightAnchor),
        ])
        rootStack.addArrangedSubview(statusContainer)

        NSLayoutConstraint.activate([
          rootStack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
          rootStack.bottomAnchor.constraint(
            equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -10),
          rootStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
          rootStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
        ])

        bind()
        rebuildScene()
      }

      private func buildEmptyState() {
        emptyState.translatesAutoresizingMaskIntoConstraints = false
        let v = UIStackView()
        v.axis = .vertical
        v.alignment = .center
        v.spacing = 8
        v.translatesAutoresizingMaskIntoConstraints = false

        let icon = UIImageView(
          image: UIImage(
            systemName: "square.on.square",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 32)))
        icon.tintColor = HaruColors.textSecondary
        let heading = UILabel()
        heading.text = "Empty whiteboard"
        heading.font = .preferredFont(forTextStyle: .headline)
        let desc = UILabel()
        desc.text = "Add a card, pin another note, or switch to Draw to sketch freely."
        desc.font = HaruTypography.supporting
        desc.textColor = HaruColors.textSecondary
        desc.textAlignment = .center
        desc.numberOfLines = 0

        var addCfg = UIButton.Configuration.filled()
        addCfg.title = "Add card"
        addCfg.image = UIImage(systemName: "plus")
        addCfg.imagePadding = 6
        addCfg.baseBackgroundColor = Kind.notes.tint
        let addBtn = UIButton(
          configuration: addCfg,
          primaryAction: UIAction { [weak self] _ in
            self?.presentCardEditor(CardDraft(id: UUID().uuidString, original: nil, text: ""))
          })
        v.addArrangedSubview(icon)
        v.addArrangedSubview(heading)
        v.addArrangedSubview(desc)
        v.addArrangedSubview(addBtn)
        emptyState.addSubview(v)
        NSLayoutConstraint.activate([
          v.centerXAnchor.constraint(equalTo: emptyState.centerXAnchor),
          v.centerYAnchor.constraint(equalTo: emptyState.centerYAnchor),
          v.leadingAnchor.constraint(greaterThanOrEqualTo: emptyState.leadingAnchor, constant: 24),
          v.trailingAnchor.constraint(lessThanOrEqualTo: emptyState.trailingAnchor, constant: -24),
        ])
      }

      private func bind() {
        w.objectWillChange
          .receive(on: RunLoop.main)
          .sink { [weak self] _ in self?.rebuildScene() }
          .store(in: &cancellables)
        w.$error
          .receive(on: RunLoop.main)
          .sink { [weak self] message in
            guard let self else { return }
            self.errorLabel.text = message
            self.errorLabel.isHidden = message == nil
          }
          .store(in: &cancellables)
        w.objectWillChange
          .receive(on: RunLoop.main)
          .sink { [weak self] _ in DispatchQueue.main.async { self?.refreshControls() } }
          .store(in: &cancellables)
        privacy.$locked
          .receive(on: RunLoop.main)
          .sink { [weak self] locked in
            guard let self, locked else { return }
            if self.presentedViewController != nil { self.dismiss(animated: false) }
            if !self.embedded { self.dismiss(animated: true) }
            self.refreshAll()
          }
          .store(in: &cancellables)
      }

      override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle
        else { return }
        let traits = traitCollection
        traits.performAsCurrent {
          statusContainer.layer.borderColor = HaruColors.primaryTone(opacity: 0.08).cgColor
          for tile in tileViews.allObjects { tile.refreshAppearance() }
        }
        refreshControls()
      }

      @objc private func closeBoard() { dismiss(animated: true) }

      @objc private func handlePinch(_ gesture: UIPinchGestureRecognizer) {
        switch gesture.state {
        case .began, .changed:
          magnification = gesture.scale
          refreshBoard()
          refreshControls()
        case .ended, .cancelled:
          scale = min(2, max(0.25, scale * gesture.scale))
          magnification = 1
          refreshBoard()
          refreshControls()
        default:
          break
        }
      }

      private func rebuildScene() {
        let snapshot = scene()
        cached = snapshot
        layout = BoardLayout(snapshot, cards)
        transform = nil
        group.formIntersection(cards.keys)
        if let key = selected, cards[key] == nil { selected = nil }
        refreshAll()
      }

      private func refreshAll() {
        let available = !privacy.locked && (w.item(id).map { !$0.trashed } ?? false)
        controlsScroll.isHidden = !available
        stageContainer.isHidden = !available
        statusContainer.isHidden = !available
        guard available else { return }
        refreshControls()
        refreshBoard()
        refreshStatusBar()
      }

      private func makePillButton(
        title: String? = nil, symbol: String? = nil, tint: UIColor? = nil,
        active: Bool = false, action: (() -> Void)? = nil
      ) -> UIButton {
        var cfg = active ? UIButton.Configuration.tinted() : UIButton.Configuration.gray()
        cfg.title = title
        cfg.image = symbol.flatMap { UIImage(systemName: $0) }
        cfg.imagePadding = 4
        cfg.buttonSize = .small
        cfg.cornerStyle = .capsule
        if let tint { cfg.baseForegroundColor = tint }
        if let action {
          return UIButton(configuration: cfg, primaryAction: UIAction { _ in action() })
        }
        return UIButton(configuration: cfg)
      }

      private func refreshControls() {
        for v in controlsBar.arrangedSubviews {
          controlsBar.removeArrangedSubview(v)
          v.removeFromSuperview()
        }

        let addCard = makePillButton(title: "Card", symbol: "plus", tint: Kind.notes.tint) {
          [weak self] in
          self?.presentCardEditor(CardDraft(id: UUID().uuidString, original: nil, text: ""))
        }

        let imageBtn = makePillButton(title: "Image", symbol: "photo")
        imageBtn.showsMenuAsPrimaryAction = true
        imageBtn.menu = UIMenu(children: [
          UIAction(title: "Sketch", image: UIImage(systemName: "pencil.tip")) { [weak self] _ in
            self?.presentHandwriting(
              InkDraft(id: UUID().uuidString, original: nil, drawing: PKDrawing()))
          },
          UIAction(title: "Photo Library", image: UIImage(systemName: "photo.on.rectangle")) {
            [weak self] _ in self?.presentPhotoPicker()
          },
          UIAction(title: "Choose file…", image: UIImage(systemName: "folder")) { [weak self] _ in
            self?.presentFilePicker()
          },
        ])

        let pinBtn = makePillButton(title: "Pin note", symbol: "pin")
        pinBtn.showsMenuAsPrimaryAction = true
        let otherNotes = w.items.filter { !$0.trashed && $0.id != id }
        pinBtn.menu = UIMenu(
          children: otherNotes.map { note in
            UIAction(title: note.name) { [weak self] _ in
              guard let self else { return }
              var card = self.newCard()
              card.note = note.id.uuidString
              let key = UUID().uuidString
              self.save(key, card)
              self.mode = .pan
              self.multiselect = false
              self.group = []
              self.selected = key
              self.refreshAll()
            }
          })

        let modeSeg = UISegmentedControl(items: BoardMode.allCases.map { $0.rawValue.capitalized })
        modeSeg.selectedSegmentIndex = BoardMode.allCases.firstIndex(of: mode) ?? 0
        modeSeg.addTarget(self, action: #selector(modeChanged(_:)), for: .valueChanged)

        controlsBar.addArrangedSubview(addCard)
        controlsBar.addArrangedSubview(imageBtn)
        controlsBar.addArrangedSubview(pinBtn)
        controlsBar.addArrangedSubview(modeSeg)

        if mode == .draw {
          let penBtn = makePillButton(
            title: "\(Int(weight))pt", symbol: "circle.fill", tint: inkColor(pigment))
          penBtn.showsMenuAsPrimaryAction = true
          penBtn.menu = UIMenu(children: [
            UIMenu(
              title: "Color", options: .displayInline,
              children: ["ink", "blue", "red", "green"].map { color in
                UIAction(title: color.capitalized, state: pigment == color ? .on : .off) {
                  [weak self] _ in
                  self?.pigment = color
                  self?.refreshControls()
                  self?.refreshBoard()
                }
              }),
            UIMenu(
              title: "Width", options: .displayInline,
              children: [2, 3, 6, 12].map { w in
                UIAction(title: "\(w) pt", state: Int(weight) == w ? .on : .off) {
                  [weak self] _ in
                  self?.weight = CGFloat(w)
                  self?.refreshControls()
                  self?.refreshBoard()
                }
              }),
          ])
          controlsBar.addArrangedSubview(penBtn)
        } else if mode == .pan {
          let multiBtn = makePillButton(
            symbol: multiselect ? "checkmark.circle.fill" : "checkmark.circle",
            tint: multiselect ? Kind.notes.tint : HaruColors.textSecondary,
            active: multiselect
          ) { [weak self] in
            guard let self else { return }
            self.multiselect.toggle()
            if self.multiselect {
              self.group = self.selectionKeys
              self.selected = nil
              self.connecting = nil
            } else {
              self.group = []
            }
            self.refreshAll()
          }
          controlsBar.addArrangedSubview(multiBtn)
        }

        let undoBtn = makePillButton(symbol: "arrow.uturn.backward") { [weak w] in
          w?.reverseChange()
        }
        undoBtn.isEnabled = w.actionName != nil && !w.hasDrafts

        let redoBtn = makePillButton(symbol: "arrow.uturn.forward") { [weak w] in
          w?.reverseChange(redo: true)
        }
        redoBtn.isEnabled = w.redoName != nil && !w.hasDrafts

        let zoomOutBtn = makePillButton(symbol: "minus.magnifyingglass") { [weak self] in
          guard let self else { return }
          self.scale = max(0.25, self.scale / 1.25)
          self.refreshControls()
          self.refreshBoard()
        }

        let zoomBtn = makePillButton(title: "\(Int(zoom * 100))%")
        zoomBtn.showsMenuAsPrimaryAction = true
        zoomBtn.menu = UIMenu(children: [
          UIAction(title: "Actual size (100%)") { [weak self] _ in
            self?.scale = 1
            self?.refreshControls()
            self?.refreshBoard()
          },
          UIAction(title: "Find on board", image: UIImage(systemName: "magnifyingglass")) {
            [weak self] _ in self?.presentFindCard()
          },
          UIAction(title: "Snap and show guides", state: snapping ? .on : .off) { [weak self] _ in
            self?.snapping.toggle()
            self?.refreshControls()
            self?.refreshBoard()
          },
          UIAction(title: "Minimap", state: showMap ? .on : .off) { [weak self] _ in
            self?.showMap.toggle()
            self?.refreshControls()
            self?.refreshBoard()
          },
          UIAction(
            title: "Zoom to selection",
            attributes: selected == nil ? .disabled : []
          ) { [weak self] _ in
            guard let self else { return }
            self.scale = 1
            self.jump += 1
            self.refreshControls()
            self.refreshBoard()
          },
        ])

        let zoomInBtn = makePillButton(symbol: "plus.magnifyingglass") { [weak self] in
          guard let self else { return }
          self.scale = min(2, self.scale * 1.25)
          self.refreshControls()
          self.refreshBoard()
        }

        for btn in [undoBtn, redoBtn, zoomOutBtn, zoomBtn, zoomInBtn] {
          controlsBar.addArrangedSubview(btn)
        }
      }

      @objc private func modeChanged(_ sender: UISegmentedControl) {
        guard BoardMode.allCases.indices.contains(sender.selectedSegmentIndex) else { return }
        mode = BoardMode.allCases[sender.selectedSegmentIndex]
        connecting = nil
        if mode != .pan {
          multiselect = false
          selected = nil
          group = []
        }
        refreshAll()
      }

      private func presentCardEditor(_ draft: CardDraft) {
        let editor = BoardEditorController(draft: draft) { [weak self] text in
          guard let self, self.cards[draft.id] == draft.original else { return false }
          var card = draft.original ?? self.newCard()
          card.text = text
          self.save(draft.id, card)
          self.mode = .pan
          self.multiselect = false
          self.group = []
          self.selected = draft.id
          self.refreshAll()
          return true
        }
        present(UINavigationController(rootViewController: editor), animated: true)
      }

      private func presentHandwriting(_ value: InkDraft) {
        guard !privacy.locked else { return }
        let editor = HandwritingEditor(drawing: value.drawing) { [weak self] drawing, preview in
          guard let self, !self.privacy.locked, let row = self.w.item(self.id), !row.trashed,
            self.cards[value.id] == value.original
          else {
            throw CocoaError(.fileWriteFileExists)
          }
          let source = drawing.dataRepresentation()
          guard source.count <= 32 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
          var card = value.original ?? self.newCard()
          card.text = String(localized: "Sketch")
          card.drawing = String(
            try self.w.stageFile(source, for: self.id).dropFirst("haru-file:".count))
          card.image = String(
            try self.w.stageFile(preview, for: self.id).dropFirst("haru-file:".count))
          self.save(value.id, card)
          guard self.w.error == nil, self.cards[value.id] == card else {
            throw CocoaError(.fileWriteUnknown)
          }
          self.mode = .pan
          self.group = []
          self.multiselect = false
          self.selected = value.id
          self.refreshAll()
        }
        let nav = UINavigationController(rootViewController: editor)
        nav.modalPresentationStyle = .fullScreen
        present(nav, animated: true)
      }

      private func presentPhotoPicker() {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 1
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        present(picker, animated: true)
      }

      func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let provider = results.first?.itemProvider,
          provider.hasItemConformingToTypeIdentifier(UTType.image.identifier)
        else { return }
        provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) {
          [weak self] data, error in
          Task { @MainActor [weak self] in
            guard let self else { return }
            if let error {
              self.w.error = error.localizedDescription
            } else if let data {
              await self.addImage(data, "Photo")
            } else {
              self.w.error = "Unable to load the selected photo."
            }
          }
        }
      }

      private func presentFilePicker() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.image])
        picker.delegate = self
        present(picker, animated: true)
      }

      func documentPicker(
        _ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]
      ) {
        guard let url = urls.first else { return }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
          guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
            size <= 32 * 1024 * 1024
          else {
            w.error = "Choose an image up to 32 MiB."
            return
          }
          let data = try Data(contentsOf: url)
          let name = url.lastPathComponent
          Task { await addImage(data, name) }
        } catch {
          w.error = error.localizedDescription
        }
      }

      private func presentFindCard() {
        guard !privacy.locked, let cached else { return }
        let nav = GraphNavigator(graph: cached, title: "Find on board") { [weak self] node in
          guard let self else { return }
          self.mode = .pan
          self.multiselect = false
          self.connecting = nil
          self.group = []
          self.selected = node.key
          self.scale = 1
          self.jump += 1
          self.refreshAll()
        }
        present(UINavigationController(rootViewController: nav), animated: true)
      }

      private func showConflictAlert() {
        let alert = UIAlertController(
          title: "The board changed. Try again.", message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
      }

      private func refreshBoard() {
        if cards.isEmpty && mode != .draw {
          viewport?.removeFromSuperview()
          viewport = nil
          if emptyState.superview == nil {
            stageContainer.addSubview(emptyState)
            NSLayoutConstraint.activate([
              emptyState.topAnchor.constraint(equalTo: stageContainer.topAnchor),
              emptyState.bottomAnchor.constraint(equalTo: stageContainer.bottomAnchor),
              emptyState.leadingAnchor.constraint(equalTo: stageContainer.leadingAnchor),
              emptyState.trailingAnchor.constraint(equalTo: stageContainer.trailingAnchor),
            ])
          }
          return
        }

        emptyState.removeFromSuperview()
        let needsRefresh = selected.map { layout?.boxes[$0] == nil } ?? false
        let snapshot = !needsRefresh ? (cached ?? scene()) : scene()
        if let viewport {
          viewport.update(
            graph: snapshot,
            selection: selected,
            focus: nil,
            zoom: zoom,
            highlight: [:],
            tint: Kind.notes.tint,
            boardMode: true,
            minimap: showMap,
            jump: jump,
            tool: inputTool,
            motion: projection,
            selectionSet: selectionKeys,
            handles: { [weak self] cam in self?.handles(cam) }
          )
        } else {
          let vp = GraphViewport(
            graph: snapshot,
            selection: selected,
            focus: nil,
            zoom: zoom,
            highlight: [:],
            tint: Kind.notes.tint,
            select: { [weak self] key in
              self?.choose(key)
              self?.scale = 1
              self?.refreshAll()
            },
            boardMode: true,
            minimap: showMap,
            jump: jump,
            tool: inputTool,
            motion: projection,
            selectionSet: selectionKeys,
            handles: { [weak self] cam in self?.handles(cam) },
            card: { [weak self] node in
              guard let self else { return UIView() }
              return self.makeTile(node)
            }
          )
          vp.translatesAutoresizingMaskIntoConstraints = false
          stageContainer.addSubview(vp)
          NSLayoutConstraint.activate([
            vp.topAnchor.constraint(equalTo: stageContainer.topAnchor),
            vp.bottomAnchor.constraint(equalTo: stageContainer.bottomAnchor),
            vp.leadingAnchor.constraint(equalTo: stageContainer.leadingAnchor),
            vp.trailingAnchor.constraint(equalTo: stageContainer.trailingAnchor),
          ])
          viewport = vp
        }
        refreshTiles(for: snapshot)
      }

      private func refreshTiles(for snapshot: GraphSnapshot) {
        let nodes = Dictionary(uniqueKeysWithValues: snapshot.nodes.map { ($0.key, $0) })
        let activeKeys = selectionKeys
        for tile in tileViews.allObjects {
          guard let node = nodes[tile.key] else { continue }
          tile.configure(
            node: node, card: cards[tile.key], active: activeKeys.contains(tile.key), zoom: zoom)
        }
      }

      private func makeTile(_ node: GraphSnapshot.Node) -> ChartSurface {
        let key = node.key
        let original = cards[key]
        let active = selectionKeys.contains(key)
        let tile = BoardTileView(
          w: w,
          noteID: id,
          node: node,
          card: original,
          active: active,
          zoom: zoom,
          onSelect: { [weak self] in
            self?.choose(key)
            self?.refreshAll()
          },
          onDoubleTap: { [weak self] in
            guard let self else { return }
            let current = self.cards[key]
            if let note = current?.note,
              let row = self.w.item(UUID(uuidString: note)), !row.trashed
            {
              if !self.embedded { self.dismiss(animated: true) }
              self.w.reveal(row)
            } else if let card = current, card.ink == nil, card.image == nil {
              self.presentCardEditor(CardDraft(id: key, original: card, text: card.text))
            }
          },
          onDragUpdate: { [weak self] delta in
            guard let self else { return }
            self.move = (key, delta)
            self.refreshBoard()
          },
          onDragEnd: { [weak self] delta in
            guard let self else { return }
            self.move = nil
            self.commitDrag(key: key, translation: delta)
          }
        )
        tileViews.add(tile)
        return tile
      }

      private func refreshStatusBar() {
        for v in statusStack.arrangedSubviews {
          statusStack.removeArrangedSubview(v)
          v.removeFromSuperview()
        }

        if mode != .pan {
          let icon = UIImageView(image: UIImage(systemName: mode.icon))
          icon.tintColor = Kind.notes.tint
          let label = UILabel()
          label.text =
            mode == .select
            ? "Drag a box around objects to select them."
            : mode == .draw ? "Draw freely on the canvas." : "Drag over ink strokes to erase."
          label.font = .preferredFont(forTextStyle: .callout)
          label.textColor = HaruColors.textSecondary
          let done = makePillButton(title: "Done") { [weak self] in
            self?.mode = .pan
            self?.refreshAll()
          }
          statusStack.addArrangedSubview(icon)
          statusStack.addArrangedSubview(label)
          statusStack.addArrangedSubview(done)
        } else if multiselect {
          let countLabel = UILabel()
          countLabel.text = "\(group.count) selected"
          countLabel.font = .preferredFont(forTextStyle: .callout)
          statusStack.addArrangedSubview(countLabel)

          let groupBtn = makePillButton(title: "Group") { [weak self] in
            guard let self else { return }
            self.updateSelection(self.group, groupID: UUID().uuidString)
          }
          groupBtn.isEnabled = group.count >= 2
          statusStack.addArrangedSubview(groupBtn)

          if group.contains(where: { cards[$0]?.groupID != nil }) {
            statusStack.addArrangedSubview(
              makePillButton(title: "Ungroup") { [weak self] in
                guard let self else { return }
                self.updateSelection(self.group)
              })
          }
          statusStack.addArrangedSubview(
            makePillButton(title: "Select all") { [weak self] in
              guard let self else { return }
              self.group = Set(self.cards.keys)
              self.refreshAll()
            })
          statusStack.addArrangedSubview(
            makePillButton(title: "Clear") { [weak self] in
              self?.group = []
              self?.refreshAll()
            })
          let removeBtn = makePillButton(title: "Remove", tint: .systemRed) { [weak self] in
            guard let self else { return }
            self.remove(self.group)
            self.refreshAll()
          }
          removeBtn.isEnabled = !group.isEmpty
          statusStack.addArrangedSubview(removeBtn)
          statusStack.addArrangedSubview(
            makePillButton(title: "Done", tint: Kind.notes.tint, active: true) { [weak self] in
              self?.multiselect = false
              self?.group = []
              self?.refreshAll()
            })
        } else if connecting != nil {
          let label = UILabel()
          label.text = "Tap a destination card to connect."
          label.font = .preferredFont(forTextStyle: .callout)
          label.textColor = Kind.notes.tint
          statusStack.addArrangedSubview(label)
          statusStack.addArrangedSubview(
            makePillButton(title: "Cancel") { [weak self] in
              self?.connecting = nil
              self?.refreshAll()
            })
        } else if let key = selected, let card = cards[key] {
          if card.groupID != nil {
            statusStack.addArrangedSubview(
              makePillButton(title: "Ungroup") { [weak self] in
                guard let self else { return }
                self.updateSelection(self.selectionKeys)
              })
          }
          if let note = card.note {
            statusStack.addArrangedSubview(
              makePillButton(
                title: "Open note", symbol: "arrow.up.right", tint: Kind.notes.tint, active: true
              ) { [weak self] in
                guard let self, let row = self.w.item(UUID(uuidString: note)), !row.trashed else {
                  return
                }
                if !self.embedded { self.dismiss(animated: true) }
                self.w.reveal(row)
              })
          } else if card.ink == nil && card.image == nil {
            statusStack.addArrangedSubview(
              makePillButton(
                title: "Edit", symbol: "pencil", tint: Kind.notes.tint, active: true
              ) { [weak self] in
                self?.presentCardEditor(CardDraft(id: key, original: card, text: card.text))
              })
          }
          if let source = card.drawing {
            statusStack.addArrangedSubview(
              makePillButton(
                title: "Edit", symbol: "pencil.tip", tint: Kind.notes.tint, active: true
              ) { [weak self] in
                guard let self else { return }
                do {
                  let bytes = try self.w.file(source, for: self.id)
                  let drawing = try PKDrawing(data: bytes)
                  guard
                    drawing.requiredContentVersion.rawValue <= PKContentVersion.version2.rawValue
                  else { throw CocoaError(.fileReadUnsupportedScheme) }
                  self.presentHandwriting(InkDraft(id: key, original: card, drawing: drawing))
                } catch {
                  self.w.error = error.localizedDescription
                }
              })
          }
          if card.target != nil {
            statusStack.addArrangedSubview(
              makePillButton(title: "Disconnect", symbol: "link.badge.minus") { [weak self] in
                var next = card
                next.target = nil
                self?.save(key, next)
              })
          } else if card.ink == nil && cards.count > 1 {
            statusStack.addArrangedSubview(
              makePillButton(title: "Connect", symbol: "link.badge.plus") { [weak self] in
                self?.connecting = key
                self?.refreshAll()
              })
          }
          statusStack.addArrangedSubview(
            makePillButton(title: "Remove", symbol: "trash", tint: .systemRed) { [weak self] in
              guard let self else { return }
              if card.groupID != nil {
                self.remove(self.selectionKeys)
              } else {
                self.save(key, nil)
              }
              self.selected = nil
              self.refreshAll()
            })
        } else {
          let hint = UILabel()
          hint.text = "Tap a card to select, double-tap to edit, or drag its top bar to move."
          hint.font = .preferredFont(forTextStyle: .caption1)
          hint.textColor = HaruColors.textSecondary
          statusStack.addArrangedSubview(hint)
        }
      }

      // MARK: Shared Board Logic

      private var inputTool: CanvasTool? {
        guard mode != .pan else { return nil }
        return CanvasTool(
          mode: mode == .draw ? .ink : mode == .erase ? .erase : .marquee,
          color: inkColor(pigment), weight: weight
        ) { [weak self] points, hits, pressure in
          guard let self else { return }
          switch self.mode {
          case .draw:
            guard let first = points.first else { return }
            let pad = self.weight / 2 + 2
            let x = max(0, (points.map(\.x).min() ?? first.x) - pad)
            let y = max(0, (points.map(\.y).min() ?? first.y) - pad)
            var path = points.map { [$0.x - x, $0.y - y] }
            if path.count < 2 || path.allSatisfy({ $0 == path.first }) {
              path = [[first.x - x, first.y - y], [first.x - x + 0.01, first.y - y]]
            }
            self.save(
              UUID().uuidString,
              BoardCard(
                text: "", x: x, y: y, ink: path, weight: self.weight, pigment: self.pigment,
                pressure: pressure?.count == path.count ? pressure : nil))
          case .erase:
            self.remove(hits)
          case .select:
            self.mode = .pan
            self.group = self.expanded(hits)
            self.multiselect = true
            self.refreshAll()
          case .pan: break
          }
        }
      }

      private func choose(_ key: String) {
        if multiselect {
          let members = expanded([key])
          if group.contains(key) { group.subtract(members) } else { group.formUnion(members) }
          return
        }
        if let source = connecting, source != key, var card = cards[source], cards[key]?.ink == nil {
          card.target = key
          save(source, card)
          connecting = nil
        }
        selected = key
      }

      private func expanded(_ keys: Set<String>) -> Set<String> {
        var result = keys
        var seen = Set<String>()
        let values = cards
        for key in keys {
          if let id = values[key]?.groupID, seen.insert(id).inserted,
            let members = layout?.groups[id]
          {
            result.formUnion(members)
          }
        }
        return result
      }

      private var selectionKeys: Set<String> {
        if multiselect { return group }
        return selected.map { expanded([$0]) } ?? []
      }

      private func updateSelection(
        _ keys: Set<String>, delta: CanvasDelta? = nil, groupID: String? = nil
      ) {
        guard !privacy.locked, var row = w.item(id), !row.trashed, var values = row.board,
          let layout, !keys.isEmpty
        else { return }
        for key in keys {
          guard var card = values[key], let box = layout.boxes[key] else { return }
          if let delta {
            let next = box.applying(delta)
            guard (0...100000).contains(next.rect.minX), (0...100000).contains(next.rect.minY)
            else {
              w.error = "Move the selection farther from the board edge first."
              return
            }
            card.x = next.rect.minX
            card.y = next.rect.minY
            card.scale = min(10, max(0.1, next.scale))
            card.rotation = next.angle
          } else {
            card.groupID = groupID
          }
          values[key] = card
        }
        row.board = values
        w.save(row)
      }

      private func handles(_ camera: CanvasCamera) -> CanvasHandles? {
        guard mode == .pan, connecting == nil, move == nil, pendingMove == nil,
          let layout
        else { return nil }
        let keys = selectionKeys
        guard !keys.isEmpty else { return nil }
        return CanvasHandles(
          camera: camera,
          boxes: keys.compactMap { layout.boxes[$0] },
          snap: snapping,
          preview: transform,
          onPreview: { [weak self] delta in
            self?.transform = delta
            self?.refreshBoard()
          },
          commit: { [weak self] delta in
            self?.transform = nil
            self?.updateSelection(keys, delta: delta)
          }
        )
      }

      private var projection: BoardMotion? {
        if let transform { return BoardMotion(keys: selectionKeys, dx: 0, dy: 0, delta: transform) }
        return (move ?? pendingMove).map { motion(cards, $0.0, $0.1) }
      }

      private func commitDrag(key: String, translation: CGSize) {
        guard var row = w.item(id), !privacy.locked, !row.trashed, let values = row.board else {
          return
        }
        let shift = motion(values, key, translation)
        guard shift.dx != 0 || shift.dy != 0 else {
          refreshBoard()
          return
        }
        var positions = [String: [CGFloat]]()
        for k in shift.keys {
          guard let card = values[k] else { continue }
          positions[k] = [card.x + shift.dx, card.y + shift.dy]
        }
        guard !positions.isEmpty else { return }
        guard row.revision > 0, !w.hasDrafts else {
          for (k, point) in positions {
            row.board?[k]?.x = point[0]
            row.board?[k]?.y = point[1]
          }
          w.save(row)
          return
        }
        let edit = Storage.BoardEdit(positions: positions)
        let noteID = row.id
        let revision = row.revision
        let modified = Date()
        if !w.submitDrop(
          action: "edit details",
          preview: { [weak self] in
            self?.pendingMove = (key, translation)
            self?.refreshBoard()
          },
          write: {
            try Storage.editBoard(noteID, revision: revision, edit: edit, modified: modified)
          },
          finish: { [weak self] _ in
            self?.pendingMove = nil
            self?.refreshBoard()
          })
        {
          showConflictAlert()
        }
      }

      private static func displacement(_ delta: CGSize, zoom: CGFloat, x: CGFloat, y: CGFloat)
        -> CGSize
      {
        CGSize(
          width: min(100000 - x, max(-x, delta.width / zoom)),
          height: min(100000 - y, max(-y, delta.height / zoom)))
      }

      private func motion(_ values: [String: BoardCard], _ key: String, _ delta: CGSize)
        -> BoardMotion
      {
        let keys = group.contains(key) ? group : expanded([key])
        var dx = delta.width / zoom
        var dy = delta.height / zoom
        var guides: CanvasAlignment?
        if snapping, let layout, delta != .zero {
          let bounds = keys.reduce(CGRect.null) { $0.union(layout.boxes[$1]?.bounds ?? .null) }
          if !bounds.isNull {
            let match = layout.targets(excluding: keys).align(bounds, dx: dx, dy: dy, zoom: zoom)
            guides = match
            dx = match.dx
            dy = match.dy
          }
        }
        for k in keys {
          guard let c = values[k] else { continue }
          let bounded = Self.displacement(CGSize(width: dx, height: dy), zoom: 1, x: c.x, y: c.y)
          dx = bounded.width
          dy = bounded.height
        }
        return BoardMotion(
          keys: keys, dx: dx, dy: dy,
          guideX: guides?.dx == dx ? guides?.guideX : nil,
          guideY: guides?.dy == dy ? guides?.guideY : nil)
      }

      private func addImage(_ data: Data, _ name: String) async {
        guard data.count <= 32 * 1024 * 1024 else {
          w.error = "Choose an image up to 32 MiB."
          return
        }
        guard await Task.detached(operation: { BoardThumbnailDecoder.thumbnail(data) != nil }).value
        else {
          w.error = "Unsupported image."
          return
        }
        guard !Task.isCancelled, view.window != nil, !privacy.locked,
          let row = w.item(id), !row.trashed
        else { return }
        do {
          var card = newCard()
          card.image = String(try w.stageFile(data, for: id).dropFirst("haru-file:".count))
          card.text = name
          let key = UUID().uuidString
          save(key, card)
          mode = .pan
          multiselect = false
          group = []
          selected = key
          refreshAll()
        } catch {
          w.error = error.localizedDescription
        }
      }

      private func remove(_ keys: Set<String>) {
        guard !keys.isEmpty, !privacy.locked, var row = w.item(id), !row.trashed,
          var values = row.board
        else { return }
        for key in keys { values[key] = nil }
        for (key, card) in values where card.target.map(keys.contains) == true {
          values[key]?.target = nil
        }
        row.board = values.isEmpty ? nil : values
        w.save(row)
        group.subtract(keys)
      }

      private func newCard() -> BoardCard {
        let anchor = selected.flatMap { cards[$0] }
        var card = BoardCard(text: "", x: anchor.map { $0.x + 260 } ?? 300, y: anchor?.y ?? 300)
        if card.x > 100000 { card.x = 300 }
        let existing = cards.values
        while existing.contains(where: { abs($0.x - card.x) < 220 && abs($0.y - card.y) < 154 }) {
          card.y += 190
          if card.y > 100000 {
            card.y = 300
            card.x += 260
          }
          if card.x > 100000 { break }
        }
        return card
      }

      private func save(_ key: String, _ card: BoardCard?) {
        guard !privacy.locked, var row = w.item(id), !row.trashed else { return }
        var next = row.board ?? [:]
        next[key] = card
        if card == nil {
          for source in next.keys where next[source]?.target == key { next[source]?.target = nil }
        }
        row.board = next.isEmpty ? nil : next
        w.save(row)
      }

      private func scene() -> GraphSnapshot {
        let values = cards
        var nodes = [GraphSnapshot.Node]()
        var edges = [GraphSnapshot.Edge]()
        var width: CGFloat = 1600
        var height: CGFloat = 1200
        let document = CanvasDocument.whiteboard(id: id, cards: values)
        nodes.reserveCapacity(values.count)
        var links = [(String, String)]()
        for element in document.elements {
          let key = element.id
          let x = element.x
          let y = element.y
          let title: String
          switch element.content {
          case .connector(let source, let target):
            if values[source]?.ink == nil { links.append((source, target)) }
            continue
          case .ink(let ink, let pressure, let weight, let pigment, _, _):
            nodes.append(
              .init(
                key: key, id: key, title: "Ink", state: "ink", domain: .notes,
                revision: nil, x: x, y: y, objectWidth: element.width, objectHeight: element.height,
                weight: weight, ink: ink, pigment: pigment, pressure: pressure,
                scale: element.scale, rotation: element.rotation))
            width = max(width, x + element.width + 600)
            height = max(height, y + element.height + 600)
            continue
          case .reference(let ref, _):
            if let note = w.item(UUID(uuidString: ref)), !note.trashed {
              title = note.name
            } else {
              title = "Unavailable note"
            }
          case .text(let value), .image(_, _, let value):
            title = value
          case .shape:
            continue
          }
          nodes.append(
            .init(
              key: key, id: key, title: title, state: "linked", domain: .notes,
              revision: nil, x: x, y: y, scale: element.scale, rotation: element.rotation))
          width = max(width, x + element.width + 600)
          height = max(height, y + element.height + 600)
        }
        var placements = [String: CanvasBox]()
        for node in nodes {
          let box = CanvasBox(
            rect: CGRect(
              x: node.x, y: node.y, width: node.objectWidth ?? 220,
              height: node.objectHeight ?? 154),
            scale: node.scale ?? 1, angle: node.rotation ?? 0)
          width = max(width, box.bounds.maxX + 600)
          height = max(height, box.bounds.maxY + 600)
          if !links.isEmpty { placements[node.key] = box }
        }
        for (source, target) in links {
          guard let a = placements[source], let b = placements[target] else { continue }
          edges.append(
            .init(
              source: source, target: target, kind: "related", context: nil,
              blocking: false, points: BoardMotion.route(a, b)))
        }
        return GraphSnapshot(
          nodes: nodes, edges: edges, conflicts: [], width: width, height: height,
          cardWidth: 220, cardHeight: 154, ready: [], order: [], criticalPath: [],
          criticalMinutes: nil, truncated: false)
      }
    }
  #endif
#endif

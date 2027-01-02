#if TASKS
import AppKit
import ImageIO
import CryptoKit

// The attachment remains a normal PNG for other clients. Its source travels
// with the preview through draft staging, sync and attachment replacement.
struct SketchBoard: Equatable {
  enum Tool: String, Codable, CaseIterable {
    case select = "cursorarrow", hand = "hand.raised", pen = "pencil.tip", marker = "highlighter"
    case box = "square", oval = "circle", line = "line.diagonal", arrow = "arrow.up.right"
    case text = "textformat", erase = "eraser"
  }
  struct Mark: Equatable, Identifiable {
    var id = UUID().uuidString
    var translation = CGPoint.zero
    var tool: Tool
    var points: [CGPoint]
    var width: CGFloat
    var color: Int
    var text = ""
    var groupID: String?
    var scale, rotation: CGFloat?

    var placement: CanvasBox {
      CanvasBox(rect: localBounds.offsetBy(dx: translation.x, dy: translation.y),
                scale: scale ?? 1, angle: rotation ?? 0)
    }
    var bounds: CGRect { placement.bounds }
    mutating func apply(_ delta: CanvasDelta) {
      let box = placement
      let next = box.applying(delta)
      translation.x += next.rect.midX - box.rect.midX
      translation.y += next.rect.midY - box.rect.midY
      scale = min(10, max(0.1, next.scale))
      rotation = next.angle
    }

    private var localBounds: CGRect {
      guard let first = points.first else { return .zero }
      if tool == .text {
        return CGRect(origin: first, size: (text as NSString).size(withAttributes: [
          .font: NSFont.systemFont(ofSize: 18 + width * 2)]))
      }
      return points.reduce(CGRect(origin: first, size: .zero)) {
        $0.union(CGRect(origin: $1, size: .zero))
      }
    }

    func draw(_ context: CGContext) {
      guard let a = points.first, let b = points.last else { return }
      context.saveGState()
      defer { context.restoreGState() }
      if scale != nil || rotation != nil { context.concatenate(placement.transform) }
      context.translateBy(x: translation.x, y: translation.y)
      let ink = SketchBoard.inks[color]
      if tool == .text {
        (text as NSString).draw(at: a, withAttributes: [
          .font: NSFont.systemFont(ofSize: 18 + width * 2), .foregroundColor: ink])
        return
      }
      CanvasPaint.stroke(outline(a, b), in: context,
        color: ink.withAlphaComponent(tool == .marker ? 0.34 : 1).cgColor, width: strokeWidth)
    }

    private var strokeWidth: CGFloat { tool == .marker ? width + 14 : width }

    func hit(_ point: CGPoint, tolerance: CGFloat) -> Bool {
      guard let a = points.first, let b = points.last else { return false }
      let box = placement
      let point = box.local(point)
      let tolerance = tolerance / box.scale
      if tool == .text { return box.rect.insetBy(dx: -tolerance, dy: -tolerance).contains(point) }
      let local = CGPoint(x: point.x - translation.x, y: point.y - translation.y)
      return outline(a, b).copy(strokingWithWidth: strokeWidth + 2 * tolerance,
        lineCap: .round, lineJoin: .round, miterLimit: 10).contains(local, using: .winding)
    }

    private func outline(_ a: CGPoint, _ b: CGPoint) -> CGPath {
      let path = CGMutablePath()
      path.move(to: a)
      switch tool {
      case .box: path.addRoundedRect(in: localBounds, cornerWidth: 6, cornerHeight: 6)
      case .oval: path.addEllipse(in: localBounds)
      case .arrow:
        path.addLine(to: b)
        let angle = atan2(b.y - a.y, b.x - a.x)
        for direction in [angle - 0.5, angle + 0.5] {
          path.move(to: b)
          path.addLine(to: CGPoint(x: b.x - cos(direction) * 18, y: b.y - sin(direction) * 18))
        }
      default:
        for point in points.dropFirst() { path.addLine(to: point) }
        path.addLine(to: CGPoint(x: b.x + 0.01, y: b.y))
      }
      return path
    }
  }

  static let inks: [NSColor] = [.black, .systemRed, .systemOrange, .systemGreen, .systemBlue, .systemPurple]
  static let filename = "Whiteboard.haru.png"
  private static let prefix = "haru-canvas-v1:"
  private static let legacyPrefix = "haru-board-v1:"
  private static let pigments = ["black", "red", "orange", "green", "blue", "purple"]
  private struct Legacy: Decodable {
    struct Item: Decodable {
      let tool: Tool
      let points: [CGPoint]
      let width: CGFloat
      let color: Int
      let text: String
    }
    let marks: [Item]
  }
  var id = UUID().uuidString
  var marks: [Mark] = []

  func document() throws -> CanvasDocument {
    let elements = try marks.enumerated().map { index, mark -> CanvasDocument.Element in
      guard Self.pigments.indices.contains(mark.color),
            !mark.points.isEmpty else { throw CocoaError(.fileWriteUnknown) }
      let color = Self.pigments[mark.color]
      let points = mark.points.map { [$0.x, $0.y] }
      let content: CanvasDocument.Content
      switch mark.tool {
      case .pen, .marker:
        content = .ink(points: points, pressure: nil, weight: mark.width, pigment: color,
                       marker: mark.tool == .marker, text: mark.text)
      case .select, .hand, .erase:
        throw CocoaError(.fileWriteUnknown)
      default:
        let shape: CanvasDocument.Shape
        switch mark.tool {
        case .box: shape = .rectangle
        case .oval: shape = .ellipse
        case .line: shape = .line
        case .arrow: shape = .arrow
        default: shape = .label
        }
        content = .shape(kind: shape, points: points, weight: mark.width, pigment: color, text: mark.text)
      }
      let box = mark.placement.rect
      // A legacy mark's samples are already in page coordinates. Its local
      // transform starts at identity, preserving fractional and negative points.
      return .init(id: mark.id, order: Int64(index), x: mark.translation.x, y: mark.translation.y, width: box.width,
                   height: box.height, content: content, groupID: mark.groupID,
                   scale: mark.scale, rotation: mark.rotation)
    }
    return CanvasDocument(id: id, mode: .sketch, background: .white,
                          extent: [1280, 720], elements: elements)
  }

  private static func fromDocument(_ document: CanvasDocument) -> Self? {
    guard document.mode == .sketch, document.extent == [1280, 720],
          document.background == .white else { return nil }
    var marks = [Mark]()
    for element in document.elements {
      let tool: Tool, samples: [[CGFloat]], width: CGFloat, pigment: String, text: String
      switch element.content {
      case .ink(let points, nil, let weight, let color, let marker, let value):
        tool = marker ? .marker : .pen
        (samples, width, pigment, text) = (points, weight, color, value)
      case .shape(let kind, let points, let weight, let color, let value):
        switch kind {
        case .rectangle: tool = .box
        case .ellipse: tool = .oval
        case .line: tool = .line
        case .arrow: tool = .arrow
        case .label: tool = .text
        }
        (samples, width, pigment, text) = (points, weight, color, value)
      default: return nil // Keep unsupported artwork as a preview.
      }
      guard let color = pigments.firstIndex(of: pigment) else { return nil }
      let points = samples.map { CGPoint(x: $0[0], y: $0[1]) }
      marks.append(Mark(id: element.id, translation: CGPoint(x: element.x, y: element.y),
                        tool: tool, points: points, width: width, color: color, text: text,
                        groupID: element.groupID, scale: element.scale, rotation: element.rotation))
    }
    return Self(id: document.id, marks: marks)
  }

  static func read(_ data: Data) -> Self? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let png = info[kCGImagePropertyPNGDictionary] as? [CFString: Any],
      let value = png[kCGImagePropertyPNGDescription] as? String,
      value.utf8.count < 16000000 else { return nil }
    let board: Self
    if value.hasPrefix(prefix),
       let bytes = Data(base64Encoded: String(value.dropFirst(prefix.count))),
       let doc = try? CanvasDocument.read(bytes), let decoded = fromDocument(doc) {
      board = decoded
    } else if value.hasPrefix(legacyPrefix),
       let bytes = Data(base64Encoded: String(value.dropFirst(legacyPrefix.count))),
       let legacy = try? JSONDecoder().decode(Legacy.self, from: bytes) {
      let marks = legacy.marks.enumerated().map { i, item in
        Mark(id: "mark-\(i)", tool: item.tool, points: item.points, width: item.width,
             color: item.color, text: item.text)
      }
      let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
      board = Self(id: "sketch-" + digest, marks: marks)
    } else { return nil }
    guard board.marks.allSatisfy({ inks.indices.contains($0.color) && (1...16).contains($0.width)
      && ![Tool.hand, .select, .erase].contains($0.tool)
      && !$0.points.isEmpty && $0.points.allSatisfy { abs($0.x) < 1e7 && abs($0.y) < 1e7 } })
    else { return nil }
    return board
  }

  var extent: CGRect {
    guard let first = marks.first else { return CGRect(x: 0, y: 0, width: 1280, height: 720) }
    return marks.dropFirst().reduce(first.bounds) { $0.union($1.bounds) }.insetBy(dx: -54, dy: -54)
  }

  @MainActor func png() -> Data? {
    let box = extent
    let scale = min(1280 / box.width, 720 / box.height, 2)
    guard let context = CGContext(data: nil, width: 1280, height: 720, bitsPerComponent: 8,
      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.translateBy(x: 0, y: 720)
    context.scaleBy(x: 1, y: -1)
    context.setFillColor(NSColor.white.cgColor)
    context.fill(CGRect(x: 0, y: 0, width: 1280, height: 720))
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
    if marks.isEmpty {
      let prompt = "Click to start drawing" as NSString
      let style: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 32), .foregroundColor: NSColor.gray]
      let size = prompt.size(withAttributes: style)
      prompt.draw(at: CGPoint(x: 640 - size.width/2, y: 360 - size.height/2), withAttributes: style)
    }
    CanvasCamera(origin: CGPoint(x: 640 - box.midX * scale, y: 360 - box.midY * scale),
                 zoom: scale).apply(to: context)
    for mark in marks { mark.draw(context) }
    let result = NSMutableData()
    guard let image = context.makeImage(),
      let dest = CGImageDestinationCreateWithData(result, "public.png" as CFString, 1, nil),
      let bytes = try? JSONEncoder().encode(document()) else { return nil }
    let source = Self.prefix + bytes.base64EncodedString()
    CGImageDestinationAddImage(dest, image, [kCGImagePropertyPNGDictionary: [
      kCGImagePropertyPNGDescription: source]] as CFDictionary)
    guard CGImageDestinationFinalize(dest), Self.read(result as Data) == self else { return nil }
    return result as Data
  }
}

final class PencilSheet: NSView {
  private var board: SketchBoard
  let save: (Data) -> Void
  let cancel: () -> Void
  private var tool = SketchBoard.Tool.pen
  private var color = 0
  private var width = 3.0
  private var scale: CGFloat = 1
  private var center = CGPoint.zero
  private var history = [SketchBoard]()
  private var redo = [SketchBoard]()
  private var before: SketchBoard?
  private var start = CGPoint.zero
  private var selected = Set<String>()
  private var multiple = false
  private var snapping = true
  private var preview: CanvasDelta?
  private var guides: CanvasAlignment?
  private var targets: CanvasAlignment.Targets?
  private var dragBounds = CGRect.null
  private var anchor = CGPoint.zero
  private var fitted = false
  private let tools = NSSegmentedControl()
  private let inks = NSPopUpButton()
  private let weights = NSPopUpButton()
  private let zoom = NSButton()
  private let undoButton = NSButton()
  private let redoButton = NSButton()
  private let selectionMenu = NSPopUpButton(frame: .zero, pullsDown: true)
  private let snapButton = NSButton()
  private let multiButton = NSButton()
  private let top = NSStackView()
  private let bottom = NSStackView()
  private var transforming: Bool?

  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }

  init(board: SketchBoard, save: @escaping (Data) -> Void, cancel: @escaping () -> Void) {
    self.board = board
    self.save = save
    self.cancel = cancel
    super.init(frame: .zero)
    appearance = NSAppearance(named: .aqua)
    buildControls()
    refresh()
  }

  required init?(coder: NSCoder) { nil }

  private func record(_ old: SketchBoard) {
    guard old != board else { return }
    history.append(old)
    if history.count > 60 { history.removeFirst() }
    redo.removeAll()
  }

  private var selection: [SketchBoard.Mark] {
    board.marks.filter { selected.contains($0.id) }
  }

  private func editSelected(_ edit: (inout SketchBoard.Mark) -> Void) {
    let old = board
    for i in board.marks.indices where selected.contains(board.marks[i].id) { edit(&board.marks[i]) }
    record(old)
  }

  private func reorder(front: Bool) {
    let old = board
    let rest = board.marks.filter { !selected.contains($0.id) }
    board.marks = front ? rest + selection : selection + rest
    record(old)
  }

  private func duplicate() {
    let old = board
    var groups = [String: String]()
    let copies = selection.map { source in
      var copy = source
      copy.id = UUID().uuidString
      if let id = source.groupID {
        if groups[id] == nil { groups[id] = UUID().uuidString }
        copy.groupID = groups[id]
      }
      copy.translation.x += 16
      copy.translation.y += 16
      return copy
    }
    board.marks.append(contentsOf: copies)
    selected = Set(copies.map(\.id))
    record(old)
  }

  private func beginSelection(at point: CGPoint) {
    guard let hit = board.marks.last(where: { $0.hit(point, tolerance: 7 / scale) }) else {
      selected = []
      return
    }
    let keys = Set(board.marks.compactMap { mark in
      mark.id == hit.id || (hit.groupID != nil && hit.groupID == mark.groupID) ? mark.id : nil
    })
    if multiple { selected.formSymmetricDifference(keys) }
    else if !selected.contains(hit.id) { selected = keys }
    dragBounds = selection.reduce(CGRect.null) { $0.union($1.bounds) }
    if snapping {
      targets = CanvasAlignment.Targets(board.marks.compactMap {
        selected.contains($0.id) ? nil : $0.bounds
      })
    }
  }

  private func fit(_ size: CGSize) {
    let box = board.extent
    center = CGPoint(x: box.midX, y: box.midY)
    scale = min(1, max(0.01, min(size.width / box.width, (size.height - 112) / box.height)))
  }

  private func camera(_ size: CGSize) -> CanvasCamera {
    CanvasCamera(origin: CGPoint(x: size.width/2 - center.x * scale,
                                 y: size.height/2 - center.y * scale), zoom: scale)
  }

  private func updateStroke(_ location: CGPoint) {
    let point = camera(bounds.size).world(location)
    let first = before == nil
    if first {
      before = board
      start = center
      if tool != .select { selected = [] }
    }
    let dx = (location.x - anchor.x) / scale, dy = (location.y - anchor.y) / scale
    switch tool {
    case .hand: center = CGPoint(x: start.x - dx, y: start.y - dy)
    case .erase:
      if let i = board.marks.lastIndex(where: { $0.hit(point, tolerance: 7 / scale) }) {
        board.marks.remove(at: i)
      }
    case .select:
      if first { beginSelection(at: point) }
      guard !multiple, !selected.isEmpty, let before else { return }
      guides = dx == 0 && dy == 0 ? nil : targets?.align(dragBounds, dx: dx, dy: dy, zoom: scale)
      for i in board.marks.indices where selected.contains(board.marks[i].id) {
        let origin = before.marks[i].translation
        board.marks[i].translation = CGPoint(x: origin.x + (guides?.dx ?? dx),
                                            y: origin.y + (guides?.dy ?? dy))
      }
    case .text: start = point
    default:
      if first {
        board.marks.append(.init(tool: tool, points: [point], width: width, color: color))
      } else if let i = board.marks.indices.last {
        if tool == .pen || tool == .marker { board.marks[i].points.append(point) }
        else { board.marks[i].points = [board.marks[i].points[0], point] }
      }
    }
  }

  private func buildControls() {
    for row in [top, bottom] {
      row.orientation = .horizontal
      row.alignment = .centerY
      row.spacing = 6
      row.translatesAutoresizingMaskIntoConstraints = false
      addSubview(row)
    }
    NSLayoutConstraint.activate([
      top.topAnchor.constraint(equalTo: topAnchor, constant: 12),
      top.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
      top.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
      bottom.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
      bottom.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
      bottom.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
    ])
    top.addArrangedSubview(NSButton(title: String(localized: "Cancel"), target: self, action: #selector(discard)))
    top.addArrangedSubview(NSView())
    tools.segmentCount = SketchBoard.Tool.allCases.count
    tools.trackingMode = .selectOne
    for (i, item) in SketchBoard.Tool.allCases.enumerated() {
      let name = String(describing: item).capitalized
      tools.setImage(NSImage(systemSymbolName: item.rawValue, accessibilityDescription: name), forSegment: i)
      tools.setToolTip(name, forSegment: i)
      tools.setWidth(27, forSegment: i)
    }
    tools.selectedSegment = SketchBoard.Tool.allCases.firstIndex(of: .pen) ?? 0
    tools.target = self
    tools.action = #selector(pickTool)
    top.addArrangedSubview(tools)
    for (i, name) in ["Black", "Red", "Orange", "Green", "Blue", "Purple"].enumerated() {
      inks.addItem(withTitle: name)
      let swatch = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
        SketchBoard.inks[i].setFill()
        NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
        return true
      }
      inks.lastItem?.image = swatch
    }
    inks.imagePosition = .imageOnly
    inks.setAccessibilityLabel(String(localized: "Ink"))
    inks.target = self
    inks.action = #selector(pickInk)
    top.addArrangedSubview(inks)
    weights.addItems(withTitles: ["1 pt", "3 pt", "6 pt", "12 pt"])
    weights.selectItem(at: 1)
    weights.setAccessibilityLabel(String(localized: "Width"))
    weights.target = self
    weights.action = #selector(pickInk)
    top.addArrangedSubview(weights)
    top.addArrangedSubview(NSView())
    let submit = NSButton(title: String(localized: "Save"), target: self, action: #selector(saveDrawing))
    submit.bezelColor = .controlAccentColor
    top.addArrangedSubview(submit)

    func button(_ button: NSButton, _ label: String, _ action: Selector, symbol: String? = nil) {
      button.bezelStyle = .rounded
      button.target = self
      button.action = action
      button.toolTip = label
      if let symbol {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        button.imagePosition = .imageOnly
      } else { button.title = label }
      bottom.addArrangedSubview(button)
    }
    button(NSButton(), String(localized: "Zoom out"), #selector(zoomOut), symbol: "minus")
    button(zoom, String(localized: "Fit drawing"), #selector(fitBoard))
    button(NSButton(), String(localized: "Zoom in"), #selector(zoomIn), symbol: "plus")
    button(undoButton, String(localized: "Undo"), #selector(undoEdit), symbol: "arrow.uturn.backward")
    button(redoButton, String(localized: "Redo"), #selector(redoEdit), symbol: "arrow.uturn.forward")
    undoButton.keyEquivalent = "z"
    undoButton.keyEquivalentModifierMask = .command
    redoButton.keyEquivalent = "z"
    redoButton.keyEquivalentModifierMask = [.command, .shift]
    bottom.addArrangedSubview(NSView())
    button(snapButton, String(localized: "Snap"), #selector(toggleSnap))
    button(multiButton, String(localized: "Select multiple"), #selector(toggleMulti))
    for control in [multiButton, snapButton] { control.setButtonType(.pushOnPushOff) }
    bottom.addArrangedSubview(selectionMenu)
  }

  override func layout() {
    super.layout()
    if !fitted, bounds.width > 0, bounds.height > 112 {
      fitted = true
      fitBoard()
    }
  }

  private func refresh() {
    zoom.title = "\(Int(scale * 100))%"
    undoButton.isEnabled = before == nil && !history.isEmpty
    redoButton.isEnabled = before == nil && !redo.isEmpty
    multiButton.state = multiple ? .on : .off
    snapButton.state = snapping ? .on : .off
    multiButton.isHidden = tool != .select
    snapButton.isHidden = tool != .select
    selectionMenu.isHidden = selected.isEmpty || tool != .select
    if !selectionMenu.isHidden {
      selectionMenu.removeAllItems()
      selectionMenu.addItem(withTitle: String(localized: "Selection"))
      func item(_ title: String, _ action: Selector) {
        selectionMenu.addItem(withTitle: title)
        selectionMenu.lastItem?.target = self
        selectionMenu.lastItem?.action = action
      }
      if selected.count > 1 { item(String(localized: "Group"), #selector(group)) }
      if selection.contains(where: { $0.groupID != nil }) { item(String(localized: "Ungroup"), #selector(ungroup)) }
      if !multiple {
        item(String(localized: "Enlarge selection"), #selector(enlarge))
        item(String(localized: "Shrink selection"), #selector(shrink))
        item(String(localized: "Rotate clockwise"), #selector(clockwise))
        item(String(localized: "Rotate counterclockwise"), #selector(counterclockwise))
      }
      item(String(localized: "Bring to Front"), #selector(front))
      item(String(localized: "Send to Back"), #selector(back))
      item(String(localized: "Duplicate"), #selector(copySelection))
      item(String(localized: "Delete"), #selector(deleteSelection))
      selectionMenu.isEnabled = before == nil
    }
    needsDisplay = true
  }

  @objc private func pickTool() {
    tool = SketchBoard.Tool.allCases[tools.selectedSegment]
    multiple = false
    selected = []
    refresh()
  }

  @objc private func pickInk() {
    color = inks.indexOfSelectedItem
    width = [1.0, 3, 6, 12][weights.indexOfSelectedItem]
  }

  @objc private func zoomIn() { scale = min(8, scale * 1.25); refresh() }
  @objc private func zoomOut() { scale = max(0.01, scale / 1.25); refresh() }
  @objc private func fitBoard() { fit(bounds.size); refresh() }
  @objc private func toggleMulti() { multiple.toggle(); refresh() }
  @objc private func toggleSnap() { snapping.toggle(); refresh() }
  @objc private func front() { reorder(front: true); refresh() }
  @objc private func back() { reorder(front: false); refresh() }
  @objc private func copySelection() { duplicate(); refresh() }
  @objc private func enlarge() { adjust(factor: 1.1) }
  @objc private func shrink() { adjust(factor: 1/1.1) }
  @objc private func clockwise() { adjust(angle: .pi/12) }
  @objc private func counterclockwise() { adjust(angle: -.pi/12) }

  private func adjust(factor: CGFloat = 1, angle: CGFloat = 0) {
    guard let handles else { return }
    let pivot = CGPoint(x: handles.rect.midX, y: handles.rect.midY)
    let scale = min(handles.limits.upperBound, max(handles.limits.lowerBound, factor))
    editSelected { $0.apply(CanvasDelta(pivot: pivot, factor: scale, angle: angle)) }
    refresh()
  }

  @objc private func group() {
    let id = UUID().uuidString
    editSelected { $0.groupID = id }
    multiple = false
    refresh()
  }
  @objc private func ungroup() { editSelected { $0.groupID = nil }; selected = []; refresh() }
  @objc private func deleteSelection() {
    let old = board
    board.marks.removeAll { selected.contains($0.id) }
    selected = []
    record(old)
    refresh()
  }

  @objc private func undoEdit() {
    guard before == nil, let old = history.popLast() else { return }
    redo.append(board)
    board = old
    selected = []
    refresh()
  }

  @objc private func redoEdit() {
    guard before == nil, let next = redo.popLast() else { return }
    history.append(board)
    board = next
    selected = []
    refresh()
  }

  @objc private func discard() { cancel() }

  @objc private func saveDrawing() {
    if let bytes = board.png() { save(bytes); return }
    let alert = NSAlert()
    alert.messageText = String(localized: "Could not encode the drawing")
    if let window { alert.beginSheetModal(for: window) }
  }

  private func addLabel() {
    guard let window else { return }
    let alert = NSAlert()
    alert.messageText = String(localized: "Text")
    let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
    input.placeholderString = alert.messageText
    alert.accessoryView = input
    alert.window.initialFirstResponder = input
    alert.addButton(withTitle: String(localized: "Add"))
    alert.addButton(withTitle: String(localized: "Cancel"))
    alert.beginSheetModal(for: window) { [weak self] response in
      guard let self, response == .alertFirstButtonReturn, !input.stringValue.isEmpty else { return }
      let old = board
      board.marks.append(.init(tool: .text, points: [start], width: width, color: color, text: input.stringValue))
      record(old)
      refresh()
    }
  }

  private struct Handles {
    let rect: CGRect
    let axis: CGFloat
    let limits: ClosedRange<CGFloat>
    let frame: CGRect
    let transform: CGAffineTransform

    init(_ boxes: [CanvasBox], camera: CanvasCamera, preview: CanvasDelta?) {
      if boxes.count == 1 {
        var box = boxes[0]
        axis = box.angle
        box.angle = 0
        rect = box.bounds
      } else {
        axis = 0
        rect = boxes.reduce(CGRect.null) { $0.union($1.bounds) }
      }
      let scales = boxes.map(\.scale)
      limits = min(1, 0.1 / (scales.min() ?? 1))...max(1, 10 / (scales.max() ?? 1))
      let factor = camera.zoom * (preview?.factor ?? 1)
      let w = rect.width * factor + 16, h = rect.height * factor + 16
      frame = CGRect(x: -w/2, y: -h/2, width: w, height: h)
      transform = CGAffineTransform(translationX: camera.origin.x + rect.midX * camera.zoom,
        y: camera.origin.y + rect.midY * camera.zoom).rotated(by: axis + (preview?.angle ?? 0))
    }

    func position(resize: Bool) -> CGPoint {
      let local = resize ? CGPoint(x: frame.maxX, y: frame.maxY) : CGPoint(x: 0, y: frame.minY - 28)
      return local.applying(transform)
    }
  }

  private var handles: Handles? {
    guard tool == .select, !multiple, !selected.isEmpty else { return nil }
    return Handles(selection.map(\.placement), camera: camera(bounds.size), preview: preview)
  }

  override func draw(_ dirtyRect: NSRect) {
    guard let context = NSGraphicsContext.current?.cgContext else { return }
    NSColor.white.setFill()
    dirtyRect.fill()
    let view = camera(bounds.size)
    context.saveGState()
    view.apply(to: context)
    for var mark in board.marks {
      if let preview, selected.contains(mark.id) { mark.apply(preview) }
      mark.draw(context)
      if multiple && selected.contains(mark.id) {
        context.setStrokeColor(NSColor.systemBlue.cgColor)
        context.stroke(mark.bounds.insetBy(dx: -4/scale, dy: -4/scale), width: 1/scale)
      }
    }
    context.restoreGState()
    if let guides {
      context.saveGState()
      context.setStrokeColor(NSColor.systemPink.cgColor)
      context.setLineDash(phase: 0, lengths: [5, 3])
      if let x = guides.guideX {
        let p = x * scale + view.origin.x
        context.move(to: CGPoint(x: p, y: 0))
        context.addLine(to: CGPoint(x: p, y: bounds.height))
      }
      if let y = guides.guideY {
        let p = y * scale + view.origin.y
        context.move(to: CGPoint(x: 0, y: p))
        context.addLine(to: CGPoint(x: bounds.width, y: p))
      }
      context.strokePath()
      context.restoreGState()
    }
    if let handles {
      context.saveGState()
      context.concatenate(handles.transform)
      context.setStrokeColor(NSColor.controlAccentColor.cgColor)
      context.setLineDash(phase: 0, lengths: [5, 3])
      context.stroke(handles.frame)
      context.restoreGState()
      for resize in [false, true] {
        let point = handles.position(resize: resize)
        let circle = CGRect(x: point.x - 13, y: point.y - 13, width: 26, height: 26)
        context.setFillColor(NSColor.controlAccentColor.cgColor)
        context.fillEllipse(in: circle)
        context.setStrokeColor(NSColor.white.cgColor)
        context.strokeEllipse(in: circle)
        let symbol = resize ? "arrow.up.left.and.arrow.down.right" : "rotate.right"
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
          .withSymbolConfiguration(.init(paletteColors: [.white]))
        image?.draw(in: circle.insetBy(dx: 6, dy: 6), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
      }
    }
  }

  override func mouseDown(with event: NSEvent) {
    window?.makeFirstResponder(self)
    anchor = convert(event.locationInWindow, from: nil)
    if let handles {
      for resize in [true, false] {
        let point = handles.position(resize: resize)
        if hypot(anchor.x - point.x, anchor.y - point.y) <= 20 {
          transforming = resize
          before = board
          refresh()
          return
        }
      }
    }
    updateStroke(anchor)
    refresh()
  }

  override func mouseDragged(with event: NSEvent) {
    guard before != nil else { return }
    let point = convert(event.locationInWindow, from: nil)
    if let resize = transforming, let handles {
      preview = .gesture(handles.rect, resize: resize,
        drag: CGSize(width: point.x - anchor.x, height: point.y - anchor.y),
        zoom: scale, snap: snapping, limits: handles.limits, axis: handles.axis)
    } else { updateStroke(point) }
    needsDisplay = true
  }

  override func mouseUp(with event: NSEvent) {
    guard let before else { return }
    if let preview, preview.factor != 1 || preview.angle != 0 {
      for i in board.marks.indices where selected.contains(board.marks[i].id) {
        board.marks[i].apply(preview)
      }
    }
    record(before)
    endGesture()
    if tool == .text { addLabel() }
  }

  private func endGesture() {
    before = nil
    transforming = nil
    preview = nil
    targets = nil
    guides = nil
    refresh()
  }

  override func resignFirstResponder() -> Bool {
    if let before {
      board = before
      if tool == .hand { center = start }
      endGesture()
    }
    return super.resignFirstResponder()
  }

  override func keyDown(with event: NSEvent) {
    if event.keyCode == 51 && !selected.isEmpty && before == nil { deleteSelection() }
    else { super.keyDown(with: event) }
  }
}
#endif

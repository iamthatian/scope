#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

// A deliberately small drawing language. Only parse expanded text, never
// evaluate TeX, run a subprocess, or resolve a resource from the document.
@MainActor final class TikZ {
  private struct Scanner {
    var rest: Substring
    mutating func space() {
      while rest.first?.isWhitespace == true { rest.removeFirst() }
    }
    mutating func take(_ token: String) -> Bool {
      space()
      guard rest.hasPrefix(token) else { return false }
      rest.removeFirst(token.count)
      return true
    }
    mutating func group(_ open: Character, _ close: Character) -> String? {
      guard take(String(open)) else { return nil }
      let start = rest.startIndex
      var depth = 1
      while let c = rest.first {
        let end = rest.startIndex
        rest.removeFirst()
        if c == "\\" && !rest.isEmpty {
          rest.removeFirst()
          continue
        }
        if c == open { depth += 1 }
        if c == close { depth -= 1 }
        if depth == 0 {
          return String(rest.base[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
      }
      return nil
    }
    mutating func options() -> [String: String] {
      var result: [String: String] = [:]
      for part in (group("[", "]") ?? "").split(separator: ",") {
        let pair = part.components(separatedBy: "=").map { $0.trimmingCharacters(in: .whitespaces) }
        result[pair[0]] = pair.count > 1 ? pair[1] : ""
      }
      return result
    }
  }

  private typealias Style = [String: String]
  private var nodes: [String: CGRect] = [:]
  private var bounds = CGRect.null
  private var layers: [(CGContext) -> Void] = []
  private var labels: [(CGContext) -> Void] = []
  private var unit: CGFloat = 46
  private var size: CGFloat = 16
  private static func number(_ s: String?) -> CGFloat? {
    guard let s, let d = Double(s.trimmingCharacters(in: .whitespaces)), abs(d) <= 10000 else {
      return nil
    }
    return CGFloat(d)
  }
  private func length(_ s: String?) -> CGFloat? {
    guard let s else { return nil }
    for (suffix, factor) in ["pt": unit / 28.45, "cm": unit, "mm": unit / 10, "in": unit * 2.54]
    where s.hasSuffix(suffix) {
      return Self.number(String(s.dropLast(2))).map { $0 * factor }
    }
    return Self.number(s).map { $0 * unit }
  }
  private static func color(_ name: String) -> CGColor? {
    let parts = name.components(separatedBy: "!")
    let colors = [
      "red": 0xe34444, "green": 0x25a15c, "blue": 0x246beb, "purple": 0x9145cc,
      "orange": 0xf48a22, "gray": 0x888888, "black": 0, "white": 0xffffff, "yellow": 0xffdf22,
      "teal": 0x009999, "cyan": 0x00ccee, "magenta": 0xdd00aa, "brown": 0x996633, "pink": 0xff7799,
    ]
    guard let rgb = colors[parts[0]] else { return nil }
    let p = parts.count > 1 ? min(1, max(0, (number(parts[1]) ?? 100) / 100)) : 1
    let other = parts.count > 2 ? colors[parts[2]] ?? 0xffffff : 0xffffff
    func channel(_ shift: Int) -> CGFloat {
      let a = CGFloat((rgb >> shift) & 255)
      let b = CGFloat((other >> shift) & 255)
      return (a * p + b * (1 - p)) / 255
    }
    return CGColor(red: channel(16), green: channel(8), blue: channel(0), alpha: 1)
  }

  private func paint(_ path: CGPath, _ style: Style, stroke: Bool, fill: Bool, front: Bool = false)
  {
    guard !path.isEmpty else { return }
    let width = min(
      12,
      max(
        0.3,
        length(style["line width"])
          ?? (style["very thick"] != nil ? 3 : style["thick"] != nil ? 2 : 1.2)))
    bounds = bounds.union(path.boundingBoxOfPath.insetBy(dx: -width, dy: -width))
    let base =
      style["color"].flatMap(Self.color) ?? style.keys.sorted().compactMap(Self.color).first
    let line = style["draw"].flatMap(Self.color) ?? base
    let background = style["fill"].flatMap(Self.color) ?? base
    let draw = (stroke || style["draw"] != nil) && style["draw"] != "none"
    let solid = (fill || style["fill"] != nil) && style["fill"] != "none"
    let layer: (CGContext) -> Void = { ctx in
      #if os(macOS)
        let ink = NSColor.labelColor.cgColor
      #else
        let ink = UIColor.label.cgColor
      #endif
      ctx.saveGState()
      ctx.setAlpha(min(1, max(0, Self.number(style["opacity"]) ?? 1)))
      ctx.setLineWidth(width)
      ctx.setLineJoin(.round)
      if style["dashed"] != nil { ctx.setLineDash(phase: 0, lengths: [6, 4]) }
      if style["dotted"] != nil { ctx.setLineDash(phase: 0, lengths: [1, 3]) }
      if solid {
        ctx.setFillColor(background ?? ink)
        ctx.addPath(path)
        ctx.fillPath()
      }
      if draw {
        ctx.setStrokeColor(line ?? ink)
        ctx.addPath(path)
        ctx.strokePath()
      }
      ctx.restoreGState()
    }
    if front { labels.append(layer) } else { layers.append(layer) }
  }

  private func point(_ scan: inout Scanner, from origin: CGPoint) -> CGRect? {
    let relative = scan.take("++") || scan.take("+")
    guard let raw = scan.group("(", ")") else { return nil }
    if let node = nodes[raw] { return node }
    let polar = raw.contains(":")
    let pair = raw.components(separatedBy: polar ? ":" : ",")
    guard pair.count == 2, let r = length(pair[1]) else { return nil }
    var p = relative ? origin : .zero
    if polar, let angle = Self.number(pair[0]) {
      p.x += r * cos(angle * .pi / 180)
      p.y -= r * sin(angle * .pi / 180)
    } else if let x = length(pair[0]) {
      p.x += x
      p.y -= r
    } else {
      return nil
    }
    return CGRect(origin: p, size: .zero)
  }

  private func node(_ scan: inout Scanner, at current: CGPoint, style: Style) -> Bool {
    let name = scan.group("(", ")")
    let style = style.merging(scan.options()) { _, new in new }
    var p = current
    if scan.take("at") {
      guard let target = point(&scan, from: p) else { return false }
      p = target.centerPoint
    }
    let resolved = style.merging(scan.options()) { _, new in new }
    return label(&scan, center: p, name: name, style: resolved)
  }

  private func label(_ scan: inout Scanner, center: CGPoint, name: String?, style: Style) -> Bool {
    var p = center
    guard let text = scan.group("{", "}"), text.utf8.count <= 2048 else { return false }
    let math = text.contains("$") || text.contains("\\")
    let label =
      (math ? EquationBox.formula(text, size: size) : nil) ?? EquationBox.glyph(text, size: size)
    let height = label.ascent + label.descent
    let pad = max(0, length(style["inner sep"]) ?? 5)
    let minimum = length(style["minimum size"]) ?? 0
    var w = max(label.width + pad * 2, minimum, length(style["minimum width"]) ?? 0)
    var h = max(height + pad * 2, minimum, length(style["minimum height"]) ?? 0)
    let circle = style["circle"] != nil
    if circle {
      w = max(w, h)
      h = w
    }
    for key in style.keys {
      let parts = key.split(separator: " ")
      if parts.contains("above") { p.y -= h / 2 }
      if parts.contains("below") { p.y += h / 2 }
      if parts.contains("left") { p.x -= w / 2 }
      if parts.contains("right") { p.x += w / 2 }
    }
    let rect = CGRect(x: p.x - w / 2, y: p.y - h / 2, width: w, height: h)
    if let name { nodes[name] = rect }
    let border =
      circle || style["ellipse"] != nil
      ? CGPath(ellipseIn: rect, transform: nil)
      : CGPath(
        roundedRect: rect, cornerWidth: style["rounded corners"] == nil ? 0 : 5,
        cornerHeight: style["rounded corners"] == nil ? 0 : 5, transform: nil)
    paint(border, style, stroke: false, fill: false, front: true)
    labels.append { _ in
      label.draw(rect.midX - label.width / 2, rect.midY - height / 2 + label.ascent)
    }
    return true
  }

  private func arrow(_ end: CGPoint, from start: CGPoint, style: Style) {
    let angle = atan2(end.y - start.y, end.x - start.x)
    let head = CGMutablePath()
    head.move(to: end)
    for delta: CGFloat in [-0.38, 0.38] {
      head.addLine(
        to: CGPoint(x: end.x - 9 * cos(angle + delta), y: end.y - 9 * sin(angle + delta)))
    }
    head.closeSubpath()
    var ink = style
    ink["fill"] = style["draw"] ?? ""
    ink["draw"] = "none"
    paint(head, ink, stroke: false, fill: true)
  }

  private func command(_ scan: inout Scanner) -> Bool {
    guard
      let verb = ["filldraw", "draw", "path", "fill", "node", "coordinate"].first(where: {
        scan.take($0)
      })
    else { return false }
    let style = scan.options()
    if verb == "node" { return node(&scan, at: .zero, style: style) }
    if verb == "coordinate" {
      guard let name = scan.group("(", ")"), scan.take("at"),
        let position = point(&scan, from: .zero)
      else { return false }
      nodes[name] = position
      return true
    }
    guard var last = point(&scan, from: .zero) else { return false }
    var p = last.centerPoint
    let path = CGMutablePath()
    path.move(to: p)
    var first: (CGPoint, CGPoint)?
    var final: (CGPoint, CGPoint)?
    for _ in 0..<512 {
      if scan.take(";") || scan.rest.isEmpty { break }
      if scan.take("node") {
        let opts = scan.options()
        guard node(&scan, at: p, style: opts) else { return false }
        continue
      }
      if scan.take("arc") {
        let options = scan.options()
        let parts = scan.group("(", ")")?.components(separatedBy: ":") ?? []
        guard let start = Self.number(parts.count == 3 ? parts[0] : options["start angle"]),
          let end = Self.number(parts.count == 3 ? parts[1] : options["end angle"]),
          let r = length(parts.count == 3 ? parts[2] : options["radius"]), r > 0,
          abs(end - start) <= 360
        else { return false }
        let angle = -start * .pi / 180
        let center = CGPoint(x: p.x - r * cos(angle), y: p.y - r * sin(angle))
        path.addArc(
          center: center, radius: r, startAngle: angle, endAngle: -end * .pi / 180,
          clockwise: end > start)
        p = path.currentPoint
        last = CGRect(origin: p, size: .zero)
        let sign: CGFloat = end > start ? 1 : -1
        let theta = end * .pi / 180
        final = (p, CGPoint(x: p.x + sign * sin(theta), y: p.y + sign * cos(theta)))
        continue
      }
      if scan.take("ellipse") {
        let opts = scan.options()
        let radii = scan.group("(", ")")?.components(separatedBy: " and ") ?? []
        guard let rx = length(radii.count == 2 ? radii[0] : opts["x radius"]),
          let ry = length(radii.count == 2 ? radii[1] : opts["y radius"]),
          rx > 0, ry > 0
        else { return false }
        path.addEllipse(in: CGRect(x: p.x - rx, y: p.y - ry, width: 2 * rx, height: 2 * ry))
        continue
      }
      if scan.take("circle") {
        let options = scan.options()
        guard let r = length(options["radius"] ?? scan.group("(", ")")), r > 0 else { return false }
        path.addEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
        continue
      }
      let line = scan.take("--") || scan.take("to") || scan.take("edge")
      if line && scan.take("cycle") {
        path.closeSubpath()
        continue
      }
      let rectangle = !line && scan.take("rectangle")
      let grid = !line && scan.take("grid")
      var a: CGPoint?
      var b: CGPoint?
      if scan.take("..") {
        guard scan.take("controls"), let c = point(&scan, from: p) else { return false }
        a = c.centerPoint
        b = scan.take("and") ? point(&scan, from: p)?.centerPoint : a
        guard b != nil, scan.take("..") else { return false }
      }
      let middle = scan.take("node") ? scan.options() : nil
      let middleText = middle == nil ? nil : scan.group("{", "}")
      guard let target = point(&scan, from: p) else { return false }
      let q = target.centerPoint
      if rectangle || grid {
        let rect = CGRect(
          x: min(p.x, q.x), y: min(p.y, q.y), width: abs(p.x - q.x), height: abs(p.y - q.y))
        if grid {
          let step = max(1, length(style["step"]) ?? unit)
          guard rect.width + rect.height < 256 * step else { return false }
          for x in stride(from: rect.minX, through: rect.maxX, by: Double(step)) {
            path.move(to: CGPoint(x: x, y: rect.minY))
            path.addLine(to: CGPoint(x: x, y: rect.maxY))
          }
          for y in stride(from: rect.minY, through: rect.maxY, by: Double(step)) {
            path.move(to: CGPoint(x: rect.minX, y: y))
            path.addLine(to: CGPoint(x: rect.maxX, y: y))
          }
        } else {
          path.addRect(rect)
        }
      } else if line || a != nil {
        let start = last.border(toward: a ?? q)
        let end = target.border(toward: b ?? p)
        if start != path.currentPoint { path.move(to: start) }
        if let a, let b {
          path.addCurve(to: end, control1: a, control2: b)
        } else {
          path.addLine(to: end)
        }
        if first == nil { first = (start, a ?? end) }
        final = (end, b ?? start)
        if let middle, let middleText {
          var label = Scanner(rest: "{\(middleText)}"[...])
          let t = Self.number(middle["pos"]) ?? 0.5
          guard
            node(
              &label, at: CGPoint(x: p.x + (q.x - p.x) * t, y: p.y + (q.y - p.y) * t), style: middle
            )
          else { return false }
        }
      } else {
        path.move(to: q)
      }
      p = q
      last = target
    }
    paint(path, style, stroke: verb.contains("draw"), fill: verb.contains("fill"))
    if let first, style.keys.contains(where: { $0.hasPrefix("<-") }) {
      arrow(first.0, from: first.1, style: style)
    }
    if let final,
      style.keys.contains(where: { $0.hasSuffix("->") || $0 == "-stealth" || $0 == "-latex" })
    {
      arrow(final.0, from: final.1, style: style)
    }
    return true
  }

  static func recognizes(_ source: String) -> Bool {
    source.range(
      of:
        #"\\(?:begin\{(?:tikzpicture|tikzcd|circuitikz|axis|semilogxaxis|semilogyaxis|loglogaxis)\}|(?:tikz|draw|filldraw|fill|node|coordinate|path)\b)"#,
      options: .regularExpression) != nil
  }

  static func render(_ source: String, size: CGFloat) -> EquationBox? {
    var scan = Scanner(rest: source[...])
    let env = scan.take(#"\begin{tikzpicture}"#)
    let short = !env && scan.take(#"\tikz"#)
    guard
      env || short || source.hasPrefix(#"\draw"#) || source.hasPrefix(#"\node"#)
        || source.hasPrefix(#"\fill"#) || source.hasPrefix(#"\coordinate"#)
        || source.hasPrefix(#"\path"#)
    else { return nil }
    let picture = TikZ()
    picture.size = size
    picture.unit *= min(10, max(0.01, number(scan.options()["scale"]) ?? 1))
    let grouped = short && scan.take("{")
    for _ in 0..<512 {
      while scan.take(";") {}
      if scan.rest.isEmpty || (env && scan.take(#"\end{tikzpicture}"#))
        || (grouped && scan.take("}"))
      {
        break
      }
      guard scan.take("\\") || short, picture.command(&scan), picture.labels.count < 1024 else {
        return nil
      }
    }
    _ = scan.take(";")
    scan.space()
    let rect = picture.bounds.insetBy(dx: -10, dy: -10)
    guard scan.rest.isEmpty, !rect.isNull, rect.width < 4096, rect.height < 1400 else { return nil }
    let layers = picture.layers + picture.labels
    return EquationBox(width: rect.width, ascent: rect.height, descent: 0) { x, y in
      #if os(macOS)
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
      #else
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
      #endif
      ctx.saveGState()
      ctx.translateBy(x: x - rect.minX, y: y - rect.maxY)
      for layer in layers { layer(ctx) }
      ctx.restoreGState()
    }
  }
}

extension CGRect {
  fileprivate var centerPoint: CGPoint { CGPoint(x: midX, y: midY) }
  fileprivate func border(toward p: CGPoint) -> CGPoint {
    guard width > 0, height > 0 else { return centerPoint }
    let dx = p.x - midX
    let dy = p.y - midY
    let factor = max(1, 2 * abs(dx) / width, 2 * abs(dy) / height)
    return CGPoint(x: midX + dx / factor, y: midY + dy / factor)
  }
}

import AppKit

@main struct Showcase {
  @MainActor static func main() throws {
    precondition(
      ProcessInfo.processInfo.environment["HARU_TEST_DIR"]?.hasPrefix("/tmp/haru-showcase.") == true
    )
    _ = NSApplication.shared
    let now = Date()
    #if TASKS
      for (i, name) in [
        "Buy ginger and pears at the market", "Send Minji the print proofs",
        "Pick up film from the lab", "Walk the Seoul City Wall trail", "Book a table for Saturday",
        "Write a postcard to Grandma", "Water the rosemary",
      ].enumerated() {
        try Storage.write(
          Todo(
            title: name, body: i == 3 ? "Start at Hyehwamun before sunset." : "", taskDate: TaskDate(now),
            estimate: [15, 30, 10, 60, 5, 15, 5][i], pinned: i == 1, revision: 1))
      }
    #elseif NOTES
      let notes = [
        (
          "Winter in Seoul",
          "A slow walk through Seochon, with two stops for tea.\n\n**Morning**\nMeet at Gyeongbokgung Station, exit 2. Follow the stone wall north to the little bookshop on the corner.\n\n**Afternoon**\nWalk up to the valley while the light is still good. Bring the small camera and a spare roll of film.\n\n**On the way home**\nPick up a box of yakgwa at Tongin Market."
        ),
        (
          "Pear and ginger tea",
          "Slice the pear thinly and leave the skin on. Add a spoonful of honey."
        ),
        ("Reading list", "The White Book · Han Kang\nThe Vegetarian · Han Kang"),
        ("Film log · December", "Portra 400, winter light along the Han River."),
        ("Pottery studio", "Ask about the celadon glaze and the January workshop."),
      ]
      for (i, note) in notes.enumerated().reversed() {
        try Storage.write(Note(title: note.0, body: note.1, pinned: i == 0, revision: 1))
      }
    #else
      for i in [5, 3, 1, 0] {
        let day = Calendar.current.date(byAdding: .day, value: -i, to: now)!
        try Storage.write(
          Entry(
            date: day, favorite: i == 0,
            body: i == 0
              ? "The first snow came quietly. By the time I opened the curtains, every roof on the hill had a thin white edge.\n\nI took the long way to the market. Outside the bakery, a little boy was trying to catch flakes on the sleeve of his coat. I stood there for a minute and tried it too.\n\nTonight the kitchen smells like pears and ginger."
              : [
                1:
                  "Folded dumplings with Mum. She still seals three in the time it takes me to make one.",
                3:
                  "Stopped at the secondhand bookshop on the hill. I found a map tucked inside a book of poems.",
                5: "An early walk before breakfast. The river had frozen at the edges.",
              ][i]!, revision: 1))
      }
    #endif
    let w = AppModel()
    #if TASKS
      w.browse(.today)
    #elseif JOURNAL
      w.jump(now)
    #else
      w.selected = w.visible.first(where: { $0.pinned })?.id
    #endif
    precondition(w.ready && !w.visible.isEmpty)
    let name = "Haru" + Product.kind.rawValue
    try render(Product(w: w), width: max(Product.width, 960), height: 760, name: name)
    #if JOURNAL
      w.history = true
      w.browse()
    #endif
    try render(CompactPreview(w: w), width: 393, height: 852, name: name + "-Compact")
  }

  @MainActor static func render(
    _ content: NSView, width: CGFloat, height: CGFloat, name: String
  ) throws {
    let rect = CGRect(x: 0, y: 0, width: width, height: height)
    content.frame = rect
    let window = NSWindow(
      contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: .aqua)
    window.contentView = content
    window.display()
    RunLoop.main.run(until: Date().addingTimeInterval(0.45))
    content.layoutSubtreeIfNeeded()
    let bitmap = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: Int(content.bounds.width) * 2,
      pixelsHigh: Int(content.bounds.height) * 2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
      isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    bitmap.size = content.bounds.size
    content.cacheDisplay(in: content.bounds, to: bitmap)
    try bitmap.representation(using: .png, properties: [:])!.write(
      to: URL(fileURLWithPath: "build/showcase/\(name).png"))
  }
}

// This renders the compact content on macOS. Native iOS navigation and
// keyboard presentation must be verified on a simulator or device.
@MainActor
private final class CompactPreview: NSView {
  init(w: AppModel) {
    super.init(frame: .zero)
    wantsLayer = true
    layer?.backgroundColor = HaruColors.surfaceBase.cgColor

    let root = NSStackView()
    root.orientation = .vertical
    root.alignment = .leading
    root.spacing = 14
    root.translatesAutoresizingMaskIntoConstraints = false

    let signature = NSStackView()
    signature.orientation = .horizontal
    signature.alignment = .centerY
    signature.spacing = 6
    if let icon = NSImage(systemSymbolName: w.kind.symbol, accessibilityDescription: nil) {
      let imageView = NSImageView(image: icon)
      imageView.contentTintColor = w.kind.tint
      signature.addArrangedSubview(imageView)
    }
    let brand = NSTextField(labelWithString: "Haru \(w.kind.rawValue)")
    brand.font = .systemFont(ofSize: 13, weight: .semibold)
    brand.textColor = w.kind.tint
    signature.addArrangedSubview(brand)
    root.addArrangedSubview(signature)

    let heading = CompactHeading(
      w: w, title: w.kind == .tasks ? "Today" : w.kind == .journal ? "Entries" : "Notes")
    root.addArrangedSubview(heading)
    heading.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

    #if TASKS
      let quickAdd = NSView()
      quickAdd.wantsLayer = true
      quickAdd.layer?.backgroundColor = w.kind.tint.withAlphaComponent(0.10).cgColor
      quickAdd.layer?.cornerRadius = 14
      let quickStack = NSStackView()
      quickStack.orientation = .horizontal
      quickStack.alignment = .centerY
      quickStack.spacing = 8
      quickStack.translatesAutoresizingMaskIntoConstraints = false
      if let plus = NSImage(systemSymbolName: "plus", accessibilityDescription: nil) {
        let plusView = NSImageView(image: plus)
        plusView.contentTintColor = HaruColors.textPrimary
        quickStack.addArrangedSubview(plusView)
      }
      let prompt = NSTextField(labelWithString: "What needs to be done?")
      prompt.font = .systemFont(ofSize: 13.5)
      prompt.textColor = HaruColors.textSecondary
      quickStack.addArrangedSubview(prompt)
      quickAdd.addSubview(quickStack)
      NSLayoutConstraint.activate([
        quickStack.topAnchor.constraint(equalTo: quickAdd.topAnchor, constant: 14),
        quickStack.bottomAnchor.constraint(equalTo: quickAdd.bottomAnchor, constant: -14),
        quickStack.leadingAnchor.constraint(equalTo: quickAdd.leadingAnchor, constant: 14),
        quickStack.trailingAnchor.constraint(lessThanOrEqualTo: quickAdd.trailingAnchor, constant: -14),
      ])
      root.addArrangedSubview(quickAdd)
      quickAdd.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
    #endif

    let rowsStack = NSStackView()
    rowsStack.orientation = .vertical
    rowsStack.alignment = .leading
    rowsStack.spacing = 4

    for row in w.visible {
      let rowView = NSStackView()
      rowView.orientation = .horizontal
      rowView.alignment = .centerY
      rowView.spacing = 8

      #if TASKS
        if let circle = NSImage(systemSymbolName: "circle", accessibilityDescription: nil) {
          let button = NSButton(image: circle, target: nil, action: nil)
          button.isBordered = false
          button.contentTintColor = w.kind.tint
          button.translatesAutoresizingMaskIntoConstraints = false
          NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 44),
            button.heightAnchor.constraint(equalToConstant: 44),
          ])
          rowView.addArrangedSubview(button)
        }
      #endif

      let item = CompactItem(w: w, row: row)
      rowView.addArrangedSubview(item)
      rowsStack.addArrangedSubview(rowView)
      rowView.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true

      let divider = NSView()
      divider.wantsLayer = true
      divider.layer?.backgroundColor = HaruColors.divider.cgColor
      divider.heightAnchor.constraint(equalToConstant: 1).isActive = true
      rowsStack.addArrangedSubview(divider)
      divider.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
    }

    root.addArrangedSubview(rowsStack)
    rowsStack.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

    addSubview(root)
    NSLayoutConstraint.activate([
      root.topAnchor.constraint(equalTo: topAnchor, constant: 20),
      root.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
      root.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
      root.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -20),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }
}

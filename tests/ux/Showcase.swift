import AppKit
import SwiftUI

@main struct Showcase {
  @MainActor static func main() throws {
    precondition(
      ProcessInfo.processInfo.environment["HARU_TEST_DIR"]?.hasPrefix("/tmp/haru-showcase.") == true
    )
    _ = NSApplication.shared
    precondition(HaruLandscape.illustration != nil, "Missing product illustration")
    let now = Date()
    #if TASKS
      for (i, name) in [
        "Buy ginger and pears at the market", "Send Minji the print proofs",
        "Pick up film from the lab", "Walk the Seoul City Wall trail", "Book a table for Saturday",
        "Write a postcard to Grandma", "Water the rosemary",
      ].enumerated() {
        try Storage.write(
          Todo(
            title: name, body: i == 3 ? "Start at Hyehwamun before sunset." : "", planned: now,
            duration: [15, 30, 10, 60, 5, 15, 5][i], pinned: i == 1, revision: 1))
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
    try render(Root(w: w), width: max(Product.width, 960), height: 760, name: name)
    #if JOURNAL
      w.history = true
      w.browse()
    #endif
    try render(CompactPreview(w: w), width: 393, height: 852, name: name + "-Compact")
  }

  @MainActor static func render<Content: View>(
    _ content: Content, width: CGFloat, height: CGFloat, name: String
  ) throws {
    let host = NSHostingView(rootView: content)
    let rect = CGRect(x: 0, y: 0, width: width, height: height)
    let window = NSWindow(
      contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: .aqua)
    window.contentView = host
    window.display()
    RunLoop.main.run(until: Date().addingTimeInterval(0.45))
    host.layoutSubtreeIfNeeded()
    let bitmap = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: Int(host.bounds.width) * 2,
      pixelsHigh: Int(host.bounds.height) * 2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
      isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    bitmap.size = host.bounds.size
    host.cacheDisplay(in: host.bounds, to: bitmap)
    try bitmap.representation(using: .png, properties: [:])!.write(
      to: URL(fileURLWithPath: "build/showcase/\(name).png"))
  }
}

// This renders the compact content on macOS. Native iOS navigation and
// keyboard presentation must be verified on a simulator or device.
private struct CompactPreview: View {
  @ObservedObject var w: AppModel
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HaruSignature(kind: w.kind)
      CompactHeading(
        w: w, title: w.kind == .tasks ? "Today" : w.kind == .journal ? "Entries" : "Notes")
      #if TASKS
        HStack {
          Image(systemName: "plus")
          TextField("Add a task", text: $w.capture).textFieldStyle(.plain)
        }.padding(14).background(w.kind.tint.opacity(0.10), in: .rect(cornerRadius: 14))
      #endif
      ScrollView {
        VStack(spacing: 4) {
          ForEach(w.visible) { row in
            HStack {
              #if TASKS
                Button {
                  w.toggle(row)
                } label: {
                  Image(systemName: "circle").font(.title2).frame(width: 44, height: 44)
                }.buttonStyle(.plain).foregroundStyle(.tint)
              #endif
              CompactItem(w: w, row: row)
            }
            Divider()
          }
        }
      }
    }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(Paper()).tint(w.kind.tint)
  }
}

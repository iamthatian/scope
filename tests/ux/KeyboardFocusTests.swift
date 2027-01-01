import AppKit
import SwiftUI

// Run in a macOS login session. Only the fixture window receives synthetic events.
@main @MainActor
struct KeyboardFocusTests {
  private struct Fixture: View {
    var body: some View {
      VStack(spacing: 12) {
        Button("First") {}.buttonStyle(.plain)
        Button("Second") {}.buttonStyle(.plain)
        Button("Third") {}.buttonStyle(.plain)
      }
      .frame(width: 240, height: 120)
      .background(Color.black)
      .haruKeyboardFocus(accent: .green)
    }
  }

  static func main() {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.finishLaunching()
    let host = NSHostingView(rootView: Fixture())
    let window = NSPanel(contentRect: NSRect(x: -3000, y: 120, width: 240, height: 120),
                          styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
    window.contentView = host
    window.makeKeyAndOrderFront(nil)
    window.makeKey()

    func settle() {
      let end = Date().addingTimeInterval(0.12)
      while Date() < end {
        if let event = app.nextEvent(matching: .any, until: end, inMode: .default, dequeue: true) {
          app.sendEvent(event)
        }
        app.updateWindows()
      }
    }

    func tab(reverse: Bool = false) {
      precondition(window.isKeyWindow, "Focus test requires an active window")
      let character = reverse ? "\u{19}" : "\t"
      let event = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: reverse ? .shift : [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, characters: character, charactersIgnoringModifiers: character,
        isARepeat: false, keyCode: 48)!
      app.sendEvent(event)
      let release = NSEvent.keyEvent(
        with: .keyUp, location: .zero, modifierFlags: event.modifierFlags,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, characters: character, charactersIgnoringModifiers: character,
        isARepeat: false, keyCode: 48)!
      app.sendEvent(release)
      settle()
    }

    // The fixture is monochrome. A colored pixel indicates a focus decoration.
    func highlight() -> CGRect {
      let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
      host.cacheDisplay(in: host.bounds, to: bitmap)
      var result = CGRect.null
      for y in 0..<bitmap.pixelsHigh {
        for x in 0..<bitmap.pixelsWide {
          guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
          if c.alphaComponent > 0.2 && c.saturationComponent > 0.35 && c.brightnessComponent > 0.25 {
            precondition(c.greenComponent > c.blueComponent, "Unexpected system focus color")
            result = result.union(CGRect(x: x, y: y, width: 1, height: 1))
          }
        }
      }
      return result
    }

    settle()
    precondition(highlight().isNull, "Automatic focus must be silent")
    tab()
    let forward = highlight()
    precondition(!forward.isNull && forward.width < host.bounds.width, "Tab must outline one button")
    tab()
    let second = highlight()
    precondition(!second.isNull && second.midY != forward.midY, "A second Tab must advance")
    tab(reverse: true)
    let backward = highlight()
    precondition(backward == forward, "Shift-Tab must return to the previous button")
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      app.postEvent(NSEvent.mouseEvent(
        with: type, location: CGPoint(x: 10, y: 10), modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!, atStart: false)
    }
    settle()
    precondition(highlight().isNull, "Pointer input must clear keyboard decoration")
    tab()
    precondition(!highlight().isNull, "Keyboard navigation must resume after a click")
    window.selectNextKeyView(nil)
    settle()
    precondition(highlight().isNull, "Programmatic traversal must be silent")
    print("PASS keyboard focus")
  }
}

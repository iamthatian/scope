#if os(macOS)
import AppKit
import Carbon

// Register exactly one chord. No keyboard monitoring or accessibility permission.
@MainActor final class QuickCapture {
  static let shared = QuickCapture()
  private var hotKey: EventHotKeyRef?
  private var handler: EventHandlerRef?
  private var action: (() -> Void)?
  var enabled: Bool { hotKey != nil }
  func configure(_ enable: Bool, action: @escaping () -> Void) -> Bool {
    if !enable {
      if let hotKey { UnregisterEventHotKey(hotKey) }
      hotKey = nil
      self.action = nil
      return true
    }
    self.action = action
    if handler == nil {
      var type = EventTypeSpec(
        eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
      let status = InstallEventHandler(
        GetApplicationEventTarget(),
        { _, event, _ in
          var id = EventHotKeyID()
          guard
            GetEventParameter(
              event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
              nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr, id.signature == 0x4841_5255
          else { return OSStatus(eventNotHandledErr) }
          DispatchQueue.main.async { QuickCapture.shared.action?() }
          return noErr
        }, 1, &type, nil, &handler)
      guard status == noErr else { return false }
    }
    guard hotKey == nil else { return true }
    let key = Product.kind == .notes ? kVK_ANSI_N : Product.kind == .tasks ? kVK_ANSI_T : kVK_ANSI_J
    return RegisterEventHotKey(
      UInt32(key), UInt32(controlKey | optionKey | cmdKey),
      EventHotKeyID(signature: 0x4841_5255, id: 1), GetApplicationEventTarget(), 0, &hotKey)
      == noErr
  }
}
#endif

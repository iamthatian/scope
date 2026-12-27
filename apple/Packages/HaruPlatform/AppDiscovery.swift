import Foundation

#if os(macOS)
  import AppKit
#elseif os(iOS)
  import UIKit
#endif

extension Kind {
  static var isTest: Bool { Bundle.main.object(forInfoDictionaryKey: "HaruTestDirectory") != nil }
  var scheme: String {
    "haru-" + rawValue.lowercased()
      + (Self.isTest
        ? "-"
          + (Bundle.main.bundleIdentifier?.split(separator: "-").last.map(String.init) ?? "test")
        : "")
  }
  @MainActor var isInstalled: Bool {
    #if os(macOS)
      return application != nil
    #else
      guard let url = URL(string: scheme + "://") else { return false }
      return UIApplication.shared.canOpenURL(url)
    #endif
  }
  #if os(macOS)
    var application: URL? {
      let id = "dev.ianpark." + scheme
      let sibling = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent(
        "Haru" + rawValue + ".app")
      if Bundle(url: sibling)?.bundleIdentifier == id { return sibling }
      return NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
    }
  #endif
}

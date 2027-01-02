#if os(macOS)
  import AppKit

  extension Notification.Name {
    /// Posted by content hosted in `NativeModalHost` when its preferred presentation
    /// size changes. The notification object is the hosted content view.
    static let nativePresentationContentSizeDidChange = Notification.Name(
      "HaruNativePresentationContentSizeDidChange")
  }

  /// Content that computes its own height for a proposed width.
  @MainActor protocol NativePresentationSized: AnyObject {
    func presentationSize(forWidth width: CGFloat, maxHeight: CGFloat) -> CGSize
  }

  /// Lets a hosted content view opt out of drawing its own surface chrome when
  /// the shared presentation host supplies the card/background.
  @MainActor protocol NativePresentationHosted: AnyObject {
    var isHostedInNativePresentation: Bool { get set }
  }
#endif

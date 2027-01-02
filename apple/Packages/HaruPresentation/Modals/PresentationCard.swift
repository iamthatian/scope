#if os(macOS)
  import AppKit

  /// Card chrome owned by the shared presentation host: surface color, corners,
  /// border, material, and shadow. Content is clipped inside the card.
  @MainActor final class PresentationCard: NSView {
    private let clip = NSView()
    private let material = NSVisualEffectView()
    private(set) var content: NSView?
    private(set) var chrome = PresentationChrome.none

    override init(frame frameRect: NSRect) {
      super.init(frame: frameRect)
      wantsLayer = true
      layer?.masksToBounds = false
      clip.wantsLayer = true
      addSubview(clip)
      material.blendingMode = .behindWindow
      material.material = .popover
      material.state = .active
      material.isHidden = true
      clip.addSubview(material)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    var contentBounds: CGRect { bounds }

    func setContent(_ view: NSView?) {
      if let old = content, old !== view { old.removeFromSuperview() }
      content = view
      guard let view else { return }
      if view.superview !== clip { clip.addSubview(view) }
      view.frame = clip.bounds
      view.autoresizingMask = [.width, .height]
    }

    func apply(_ next: PresentationChrome) {
      chrome = next
      material.isHidden = !next.usesMaterial
      refreshColors()
      layer?.shadowOpacity = Float(next.shadowOpacity)
      layer?.shadowRadius = next.shadowRadius
      layer?.shadowOffset = CGSize(width: 0, height: -next.shadowOffsetY)
      layer?.shadowColor = NSColor.black.cgColor
      updateShadowPath()
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      refreshColors()
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard window != nil else { return }
      refreshColors()
      layer?.shadowOpacity = Float(chrome.shadowOpacity)
      layer?.shadowRadius = chrome.shadowRadius
      layer?.shadowOffset = CGSize(width: 0, height: -chrome.shadowOffsetY)
      layer?.shadowColor = NSColor.black.cgColor
      updateShadowPath()
    }

    override func layout() {
      super.layout()
      clip.frame = bounds
      material.frame = clip.bounds
      content?.frame = clip.bounds
      updateShadowPath()
    }

    private func refreshColors() {
      effectiveAppearance.performAsCurrentDrawingAppearance {
        let radius = chrome.cornerRadius
        clip.layer?.cornerRadius = radius
        clip.layer?.cornerCurve = .continuous
        clip.layer?.masksToBounds =
          (chrome.surface != .none || chrome.usesMaterial) && chrome.clipsContent
        let surface: NSColor
        switch chrome.surface {
        case .none: surface = .clear
        case .surfaceBase: surface = HaruColors.surfaceBase
        case .surfacePopover: surface = HaruColors.surfacePopover
        case .surfaceSecondary: surface = HaruColors.surfaceSecondary
        case .surfaceCard: surface = HaruColors.surfaceCard
        }
        clip.layer?.backgroundColor = surface.cgColor
        switch chrome.border {
        case .none:
          clip.layer?.borderWidth = 0
          clip.layer?.borderColor = NSColor.clear.cgColor
        case .primary(let opacity):
          clip.layer?.borderWidth = 0.75
          clip.layer?.borderColor = HaruColors.primaryTone(opacity: opacity).cgColor
        case .subtle:
          clip.layer?.borderWidth = 0.75
          clip.layer?.borderColor = HaruColors.borderSubtle.cgColor
        }
      }
    }

    private func updateShadowPath() {
      guard chrome.shadowOpacity > 0, !bounds.isEmpty else {
        layer?.shadowPath = nil
        return
      }
      layer?.shadowPath = CGPath(
        roundedRect: bounds,
        cornerWidth: chrome.cornerRadius,
        cornerHeight: chrome.cornerRadius,
        transform: nil
      )
    }
  }
#endif

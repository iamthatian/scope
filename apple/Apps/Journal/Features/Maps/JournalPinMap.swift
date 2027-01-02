#if JOURNAL
  import MapKit
  #if os(macOS)
    import AppKit
  #else
    import UIKit
  #endif

  /// Native MapKit view that keeps the user's map camera and one movable annotation across updates.
  @MainActor final class JournalPinMap: MKMapView {
    var onSelect: ((CLLocationCoordinate2D) -> Void)?
    private let marker = MKPointAnnotation()
    private var installed = false

    init(
      pin: CLLocationCoordinate2D? = nil,
      authorized: Bool = false,
      select: @escaping (CLLocationCoordinate2D) -> Void
    ) {
      self.onSelect = select
      super.init(frame: .zero)
      marker.title = String(localized: "Selected")
      #if os(macOS)
        let tap = NSClickGestureRecognizer(target: self, action: #selector(pick(_:)))
      #else
        let tap = UITapGestureRecognizer(target: self, action: #selector(pick(_:)))
        tap.cancelsTouchesInView = false
      #endif
      addGestureRecognizer(tap)
      update(pin: pin, authorized: authorized)
    }

    required init?(coder: NSCoder) { nil }

    #if os(macOS)
      @objc private func pick(_ click: NSClickGestureRecognizer) {
        choose(click.location(in: self))
      }
    #else
      @objc private func pick(_ tap: UITapGestureRecognizer) {
        choose(tap.location(in: self))
      }
    #endif

    private func choose(_ point: CGPoint) {
      let coordinate = convert(point, toCoordinateFrom: self)
      if CLLocationCoordinate2DIsValid(coordinate) {
        onSelect?(coordinate)
      }
    }

    func update(pin: CLLocationCoordinate2D?, authorized: Bool) {
      if showsUserLocation != authorized {
        showsUserLocation = authorized
      }
      if let pin {
        marker.coordinate = pin
        if !installed {
          addAnnotation(marker)
          installed = true
          setCenter(pin, animated: false)
        }
      } else if installed {
        removeAnnotation(marker)
        installed = false
      }
    }
  }
#endif

#if JOURNAL
import MapKit
import SwiftUI

/// Keep the user's map camera and one movable annotation across editor updates.
struct JournalPinMap {
  let pin: CLLocationCoordinate2D?
  let authorized: Bool
  let select: (CLLocationCoordinate2D) -> Void

  @MainActor final class Coordinator: NSObject {
    var value: JournalPinMap
    private let marker = MKPointAnnotation()
    private var installed = false
    init(_ model: JournalPinMap) { value = model }

    func makeMap() -> MKMapView {
      let map = MKMapView(frame: .zero)
      marker.title = String(localized: "Selected")
      #if os(macOS)
      let tap = NSClickGestureRecognizer(target: self, action: #selector(pick))
      #else
      let tap = UITapGestureRecognizer(target: self, action: #selector(pick))
      tap.cancelsTouchesInView = false
      #endif
      map.addGestureRecognizer(tap)
      return map
    }

    #if os(macOS)
    @objc private func pick(_ click: NSClickGestureRecognizer) {
      guard let map = click.view as? MKMapView else { return }
      choose(map, click.location(in: map))
    }
    #else
    @objc private func pick(_ tap: UITapGestureRecognizer) {
      guard let map = tap.view as? MKMapView else { return }
      choose(map, tap.location(in: map))
    }
    #endif
    private func choose(_ map: MKMapView, _ point: CGPoint) {
      let coordinate = map.convert(point, toCoordinateFrom: map)
      if CLLocationCoordinate2DIsValid(coordinate) { value.select(coordinate) }
    }

    func update(_ map: MKMapView, _ next: JournalPinMap) {
      value = next
      if map.showsUserLocation != next.authorized { map.showsUserLocation = next.authorized }
      if let pin = next.pin {
        marker.coordinate = pin
        if !installed {
          map.addAnnotation(marker)
          installed = true
          map.setCenter(pin, animated: false)
        }
      } else if installed {
        map.removeAnnotation(marker)
        installed = false
      }
    }
  }
  @MainActor func makeCoordinator() -> Coordinator { Coordinator(self) }
}

#if os(macOS)
extension JournalPinMap: NSViewRepresentable {
  func makeNSView(context: Context) -> MKMapView { context.coordinator.makeMap() }
  func updateNSView(_ map: MKMapView, context: Context) { context.coordinator.update(map, self) }
}
#else
extension JournalPinMap: UIViewRepresentable {
  func makeUIView(context: Context) -> MKMapView { context.coordinator.makeMap() }
  func updateUIView(_ map: MKMapView, context: Context) { context.coordinator.update(map, self) }
}
#endif
#endif

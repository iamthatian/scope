#if TASKS && os(iOS)
  import SwiftUI
  import MapKit
  private final class RegionDraft: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var showing = false
    @Published var pin: CLLocationCoordinate2D?
    @Published var radius = 200
    @Published var leaving = false
    @Published var authorized = false
    let manager = CLLocationManager()
    override init() {
      super.init()
      manager.delegate = self
    }
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
      authorized = [.authorizedWhenInUse, .authorizedAlways].contains(manager.authorizationStatus)
    }
  }
  struct PlaceReminderButton: View {
    @ObservedObject var w: TaskList
    let row: Todo
    @StateObject private var draft = RegionDraft()
    @Environment(\.scenePhase) private var phase
    var body: some View {
      Button(row.placeAlert == nil ? "Set place reminder" : "Edit place reminder") {
        draft.pin = row.placeAlert.map { .init(latitude: $0.latitude, longitude: $0.longitude) }
        draft.radius = row.placeAlert?.radius ?? 200
        draft.leaving = row.placeAlert?.leaving ?? false
        draft.showing = true
      }.sheet(isPresented: $draft.showing) {
        NavigationStack {
          Form {
            Section("Tap the map to choose a place") {
              MapReader { reader in
                Map {
                  if let point = draft.pin {
                    Marker("Reminder", coordinate: point)
                    MapCircle(center: point, radius: Double(draft.radius)).foregroundStyle(
                      .blue.opacity(0.18))
                  }
                }.onTapGesture { point in draft.pin = reader.convert(point, from: .local) }
              }.frame(height: 280)
              Picker("When", selection: $draft.leaving) {
                Text("Arriving").tag(false)
                Text("Leaving").tag(true)
              }
              Stepper("Within \(draft.radius) m", value: $draft.radius, in: 100...2000, step: 100)
            }
            Text(
              "The selected place syncs with this task. iOS checks the region on authorized devices until you close the task or remove the reminder. Haru does not record visits."
            )
            if !draft.authorized {
              Button("Allow place reminders") {
                if draft.manager.authorizationStatus == .notDetermined {
                  draft.manager.requestWhenInUseAuthorization()
                } else if let url = URL(string: UIApplication.openSettingsURLString) {
                  UIApplication.shared.open(url)
                }
              }
            }
            if row.placeAlert != nil {
              Button("Remove reminder", role: .destructive) {
                w.binding(row, \.placeAlert).wrappedValue = nil
                draft.showing = false
              }
            }
          }.navigationTitle("Place reminder").toolbar {
            ToolbarItem(placement: .cancellationAction) {
              Button("Cancel") { draft.showing = false }
            }
            ToolbarItem(placement: .confirmationAction) {
              Button("Save") {
                if let pin = draft.pin {
                  w.binding(row, \.placeAlert).wrappedValue = PlaceAlert(
                    latitude: pin.latitude, longitude: pin.longitude, radius: draft.radius,
                    leaving: draft.leaving)
                  draft.showing = false
                }
              }.disabled(!draft.authorized || draft.pin == nil)
            }
          }
        }
      }
      .onChange(of: phase) { if phase == .active { w.recordsChanged() } }
    }
  }
#endif

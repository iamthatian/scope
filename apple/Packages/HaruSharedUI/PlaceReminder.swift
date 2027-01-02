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
      HaruButton(row.placeAlert == nil ? "Set place reminder" : "Edit place reminder") {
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
                      HaruColors.statusActive.opacity(0.18))
                  }
                }.onTapGesture { point in draft.pin = reader.convert(point, from: .local) }
              }.frame(height: 280)
              LabeledContent("When") {
                HaruSelect(
                  label: "When",
                  selection: draft.leaving,
                  options: [
                    HaruSelectionOption(id: false, title: "Arriving", systemImage: "arrow.down.to.line"),
                    HaruSelectionOption(id: true, title: "Leaving", systemImage: "arrow.up.from.line"),
                  ],
                  variant: .subtle,
                  scale: .compact,
                  popoverID: "place-reminder-when"
                ) { draft.leaving = $0 }
              }
              HaruNumberField(
                title: "Within", value: Double(draft.radius), range: 100...2000,
                step: 100, unit: "m", showSteppers: true
              ) { draft.radius = Int($0) }
            }
            Text(
              "The selected place syncs with this task. iOS checks the region on authorized devices until you close the task or remove the reminder. Haru does not record visits."
            )
            if !draft.authorized {
              HaruButton("Allow place reminders") {
                if draft.manager.authorizationStatus == .notDetermined {
                  draft.manager.requestWhenInUseAuthorization()
                } else if let url = URL(string: UIApplication.openSettingsURLString) {
                  UIApplication.shared.open(url)
                }
              }
            }
            if row.placeAlert != nil {
              HaruButton("Remove reminder", role: .destructive) {
                w.update(row.id) { $0.placeAlert = nil }
                draft.showing = false
              }
            }
          }.navigationTitle("Place reminder").toolbar {
            ToolbarItem(placement: .cancellationAction) {
              HaruButton("Cancel") { draft.showing = false }
            }
            ToolbarItem(placement: .confirmationAction) {
              HaruButton("Save") {
                if let pin = draft.pin {
                  let alert = PlaceAlert(
                    latitude: pin.latitude, longitude: pin.longitude, radius: draft.radius,
                    leaving: draft.leaving)
                  w.update(row.id) { $0.placeAlert = alert }
                  draft.showing = false
                }
              }.disabled(!draft.authorized || draft.pin == nil)
            }
          }
        }.haruTooltipHost()
      }
      .onChange(of: phase) { if phase == .active { w.recordsChanged() } }
    }
  }
#endif

#if JOURNAL
  import CoreLocation
  import MapKit
  import SwiftUI
  #if os(macOS)
    import AppKit
  #else
    import UIKit
  #endif

  // MARK: - Inline Entry Metadata Bar

  struct EntryMetadataBar: View {
    @ObservedObject var w: Diary
    let row: Entry
    @SwiftUI.State private var showingMood = false
    @SwiftUI.State private var showingActivities = false
    @SwiftUI.State private var showingPlace = false

    private var moods: [MoodObservation] { row.resolvedMoods }
    private var activities: [String] { row.activities ?? [] }
    private var places: [PlaceEntry] { row.resolvedPlaces }

    var body: some View {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 8) {
          // Mood dropdown
          Button {
            showingMood.toggle()
          } label: {
            HaruSelectionTrigger(
              accessibilityTitle: "Mood",
              valueTitle: moodSummary,
              isPlaceholder: moods.isEmpty,
              systemImage: "face.smiling",
              iconColor: moods.isEmpty ? HaruColors.textSecondary : Kind.journal.tint,
              variant: .subtle,
              scale: .compact,
              isActive: showingMood
            )
          }
          .buttonStyle(.plain)
          .disabled(row.trashed)
          .haruTooltip(String(localized: "Record moods for this entry"))
          .haruAnchoredPopover(id: "journal-mood-\(row.id)", isPresented: $showingMood, edge: .bottom) {
            MoodPicker(w: w, row: row)
          }

          // Activities dropdown
          Button {
            showingActivities.toggle()
          } label: {
            HaruSelectionTrigger(
              accessibilityTitle: "Activities",
              valueTitle: activitySummary,
              isPlaceholder: activities.isEmpty,
              systemImage: "figure.walk",
              iconColor: activities.isEmpty ? HaruColors.textSecondary : Kind.journal.tint,
              variant: .subtle,
              scale: .compact,
              isActive: showingActivities
            )
          }
          .buttonStyle(.plain)
          .disabled(row.trashed)
          .haruTooltip(String(localized: "Select activities for this entry"))
          .haruAnchoredPopover(id: "journal-activities-\(row.id)", isPresented: $showingActivities, edge: .bottom) {
            ActivityPicker(w: w, row: row)
          }

          // Location dropdown
          Button {
            showingPlace.toggle()
          } label: {
            HaruSelectionTrigger(
              accessibilityTitle: "Location",
              valueTitle: placeSummary,
              isPlaceholder: places.isEmpty,
              systemImage: "mappin.and.ellipse",
              iconColor: places.isEmpty ? HaruColors.textSecondary : Kind.journal.tint,
              variant: .subtle,
              scale: .compact,
              isActive: showingPlace
            )
          }
          .buttonStyle(.plain)
          .disabled(row.trashed)
          .haruTooltip(String(localized: "Select or search a location"))
          .haruAnchoredPopover(id: "journal-place-\(row.id)", isPresented: $showingPlace, edge: .bottom) {
            PlacePicker(w: w, row: row)
          }
        }
      }
      .frame(minHeight: HaruMetrics.controlHeight)
      .haruDomainTheme(.journal)
      .haruPresentationScope()
    }

    private var moodSummary: String {
      guard !moods.isEmpty else { return "Mood" }
      if moods.count == 1 { return moods[0].mood }
      return "\(moods[0].mood) +\(moods.count - 1)"
    }

    private var activitySummary: String {
      guard !activities.isEmpty else { return "Activities" }
      if activities.count == 1 { return activities[0] }
      return "\(activities[0]) +\(activities.count - 1)"
    }

    private var placeSummary: String {
      guard !places.isEmpty else { return "Location" }
      if places.count == 1 { return places[0].name }
      return "\(places[0].name) +\(places.count - 1)"
    }
  }

  // MARK: - MoodPicker (Multi-emotion timestamped observations)

  struct MoodPicker: View {
    @ObservedObject var w: Diary
    let row: Entry
    @SwiftUI.State private var search = ""
    @FocusState private var searchFocused: Bool

    static let presets = [
      "Calm", "Happy", "Grateful", "Excited",
      "Anxious", "Frustrated", "Sad", "Exhausted",
    ]

    private var current: [MoodObservation] {
      w.item(row.id)?.resolvedMoods ?? row.resolvedMoods
    }

    private var candidates: [String] {
      var seen = Set<String>()
      var list: [String] = []
      for m in Self.presets + w.recentMoods {
        let key = m.lowercased()
        if seen.insert(key).inserted { list.append(m) }
      }
      let q = search.trimmingCharacters(in: .whitespacesAndNewlines)
      if q.isEmpty { return list }
      return list.filter { $0.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 12) {
        HStack {
          Text("Feelings")
            .font(.subheadline.weight(.semibold))
          Text("· Select multiple")
            .font(.caption)
            .foregroundStyle(.secondary)
          Spacer()
          if !current.isEmpty {
            HaruButton("Clear") { w.setMoods([], for: row) }
              .buttonStyle(.haru(.ghost, scale: .compact))
          }
        }

        HaruSearchField(
          text: $search,
          placeholder: "Search or add feeling…",
          variant: .subtle,
          scale: .compact,
          autoFocus: true,
          onSubmit: {
            let trimmed = search.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            addObservation(trimmed)
            search = ""
          }
        )

        // Feeling chips grid
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 6)], spacing: 6) {
          ForEach(candidates, id: \.self) { feeling in
            let selected = current.contains { $0.mood.caseInsensitiveCompare(feeling) == .orderedSame }
            Button {
              toggle(feeling)
            } label: {
              HStack(spacing: 4) {
                Text(feeling)
                  .font(.callout)
                  .lineLimit(1)
                if selected {
                  Image(systemName: "checkmark")
                    .font(.caption2.weight(.bold))
                }
              }
              .frame(maxWidth: .infinity)
              .padding(.horizontal, 8)
              .padding(.vertical, 6)
              .foregroundStyle(selected ? HaruColors.onPrimaryAction : Color.primary)
              .background(
                selected ? Kind.journal.stamp : HaruColors.primaryTone(opacity: 0.06),
                in: .rect(cornerRadius: 8)
              )
            }
            .buttonStyle(.plain)
            .haruTooltip(feeling)
          }
        }

        let trimmed = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty
          && !candidates.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame })
        {
          Button {
            addObservation(trimmed)
            search = ""
          } label: {
            Label("Add \"\(trimmed)\"", systemImage: "plus.circle.fill")
              .font(.callout.weight(.medium))
              .foregroundStyle(Kind.journal.tint)
          }
          .buttonStyle(.plain)
          .haruTooltip("Add \"\(trimmed)\"")
        }

        if !current.isEmpty {
          Divider()
          VStack(alignment: .leading, spacing: 6) {
            Text("Recorded observations")
              .font(.caption.weight(.semibold))
              .foregroundStyle(.secondary)
            ForEach(current) { obs in
              HStack(spacing: 8) {
                Text(obs.mood).font(.callout.weight(.medium))
                Spacer()
                Text(obs.recordedAt.formatted(date: .omitted, time: .shortened))
                  .font(.caption.monospacedDigit())
                  .foregroundStyle(.secondary)
                Button {
                  remove(obs)
                } label: {
                  Image(systemName: "xmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .haruTooltip(String(localized: "Remove \(obs.mood)"))
                .accessibilityLabel("Remove \(obs.mood)")
              }
            }
          }
        }

        Text("Multiple timestamped observations can belong to one entry.")
          .font(.caption2)
          .foregroundStyle(.secondary)
      }
      .padding(14)
      .frame(width: 300)
      .onAppear { searchFocused = true }
    }

    private func toggle(_ feeling: String) {
      var list = current
      if let idx = list.firstIndex(where: { $0.mood.caseInsensitiveCompare(feeling) == .orderedSame }) {
        list.remove(at: idx)
      } else {
        list.append(MoodObservation(mood: feeling, recordedAt: Date()))
      }
      w.setMoods(list, for: row)
    }

    private func addObservation(_ feeling: String) {
      var list = current
      list.append(MoodObservation(mood: feeling, recordedAt: Date()))
      w.setMoods(list, for: row)
    }

    private func remove(_ obs: MoodObservation) {
      let list = current.filter { $0.id != obs.id }
      w.setMoods(list, for: row)
    }
  }

  // MARK: - ActivityPicker (Reusable multi-select activities)

  struct ActivityPicker: View {
    @ObservedObject var w: Diary
    let row: Entry
    @SwiftUI.State private var search = ""
    @FocusState private var searchFocused: Bool

    static let presets = [
      "Walking", "Reading", "Coffee", "Cooking",
      "Workout", "Family", "Friends", "Writing",
      "Travel", "Music", "Rest", "Work",
    ]

    private var current: [String] {
      w.item(row.id)?.activities ?? row.activities ?? []
    }

    private var suggestions: [String] {
      var seen = Set<String>()
      var result: [String] = []
      for act in w.knownActivities + Self.presets {
        let key = act.lowercased()
        if seen.insert(key).inserted { result.append(act) }
      }
      let q = search.trimmingCharacters(in: .whitespacesAndNewlines)
      if q.isEmpty { return result }
      return result.filter { $0.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 12) {
        HStack {
          Text("Activities")
            .font(.subheadline.weight(.semibold))
          Spacer()
          if !current.isEmpty {
            HaruButton("Clear") { w.setActivities([], for: row) }
              .buttonStyle(.haru(.ghost, scale: .compact))
          }
        }

        HaruSearchField(
          text: $search,
          placeholder: "Search or add activity…",
          variant: .subtle,
          scale: .compact,
          autoFocus: true,
          onSubmit: {
            let trimmed = search.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            add(trimmed)
            search = ""
          }
        )

        ScrollView {
          LazyVGrid(columns: [GridItem(.adaptive(minimum: 94), spacing: 6)], spacing: 6) {
            ForEach(suggestions, id: \.self) { activity in
              let selected = current.contains { $0.caseInsensitiveCompare(activity) == .orderedSame }
              Button {
                toggle(activity)
              } label: {
                HStack(spacing: 4) {
                  Text(activity)
                    .font(.callout)
                    .lineLimit(1)
                  if selected {
                    Image(systemName: "checkmark")
                      .font(.caption2.weight(.bold))
                  }
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .foregroundStyle(selected ? HaruColors.onPrimaryAction : Color.primary)
                .background(
                  selected ? Kind.journal.stamp : HaruColors.primaryTone(opacity: 0.06),
                  in: .rect(cornerRadius: 8)
                )
              }
              .buttonStyle(.plain)
              .haruTooltip(activity)
            }
          }
        }
        .frame(maxHeight: 220)
        .fixedSize(horizontal: false, vertical: true)

        let trimmed = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty
          && !suggestions.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame })
        {
          Button {
            add(trimmed)
            search = ""
          } label: {
            Label("Add \"\(trimmed)\"", systemImage: "plus.circle.fill")
              .font(.callout.weight(.medium))
              .foregroundStyle(Kind.journal.tint)
          }
          .buttonStyle(.plain)
          .haruTooltip("Add \"\(trimmed)\"")
        }
      }
      .padding(14)
      .frame(width: 300)
      .onAppear { searchFocused = true }
    }

    private func toggle(_ activity: String) {
      var list = current
      if let idx = list.firstIndex(where: { $0.caseInsensitiveCompare(activity) == .orderedSame }) {
        list.remove(at: idx)
      } else {
        list.append(activity)
      }
      w.setActivities(list, for: row)
    }

    private func add(_ activity: String) {
      var list = current
      if !list.contains(where: { $0.caseInsensitiveCompare(activity) == .orderedSame }) {
        list.append(activity)
        w.setActivities(list, for: row)
      }
    }
  }

  // MARK: - Place Autocomplete Helper (MKLocalSearchCompleter)

  @MainActor
  private final class PlaceSearchModel: NSObject, ObservableObject, MKLocalSearchCompleterDelegate {
    @Published var query = "" {
      didSet {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
          completions = []
        } else {
          completer.queryFragment = trimmed
        }
      }
    }
    @Published var completions: [MKLocalSearchCompletion] = []
    @Published var resolving = false
    private let completer = MKLocalSearchCompleter()

    override init() {
      super.init()
      completer.delegate = self
      completer.resultTypes = [.pointOfInterest, .address]
    }

    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
      let results = Array(completer.results.prefix(6))
      Task { @MainActor in
        self.completions = results
      }
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
      Task { @MainActor in
        self.completions = []
      }
    }

    func resolve(_ completion: MKLocalSearchCompletion) async -> PlaceEntry {
      resolving = true
      defer { resolving = false }
      let request = MKLocalSearch.Request(completion: completion)
      let search = MKLocalSearch(request: request)
      if let response = try? await search.start(), let item = response.mapItems.first {
        let coord: CLLocationCoordinate2D
        let resolvedAddress: String?
        if #available(macOS 26.0, iOS 26.0, *) {
          coord = item.location.coordinate
          resolvedAddress = completion.subtitle.isEmpty ? item.address?.shortAddress : completion.subtitle
        } else {
          coord = item.placemark.coordinate
          resolvedAddress = completion.subtitle.isEmpty ? item.placemark.title : completion.subtitle
        }
        let name = item.name ?? completion.title
        return PlaceEntry(
          name: name,
          address: resolvedAddress,
          latitude: coord.latitude,
          longitude: coord.longitude,
          recordedAt: Date()
        )
      }
      return PlaceEntry(
        name: completion.title,
        address: completion.subtitle.isEmpty ? nil : completion.subtitle,
        recordedAt: Date()
      )
    }
  }

  // MARK: - Current Location Resolver (One-Shot CoreLocation + Reverse Geocoding)

  @MainActor
  private final class CurrentLocationModel: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var locating = false
    @Published var errorMessage: String?
    @Published var needsSettings = false
    @Published var isAuthorized = false

    private let manager = CLLocationManager()
    private var pendingRequest = false
    private var onResolved: ((PlaceEntry) -> Void)?

    override init() {
      super.init()
      manager.delegate = self
      manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
      isAuthorized = Self.authorized(manager.authorizationStatus)
    }

    private static func authorized(_ status: CLAuthorizationStatus) -> Bool {
      #if os(macOS)
        return status == .authorizedAlways
      #else
        return status == .authorizedWhenInUse || status == .authorizedAlways
      #endif
    }

    func requestCurrentLocation(onResolved: @escaping (PlaceEntry) -> Void) {
      self.onResolved = onResolved
      errorMessage = nil
      needsSettings = false

      let status = manager.authorizationStatus
      isAuthorized = Self.authorized(status)

      switch status {
      case .notDetermined:
        locating = true
        pendingRequest = true
        manager.requestWhenInUseAuthorization()
      case .denied, .restricted:
        locating = false
        pendingRequest = false
        needsSettings = true
        #if os(macOS)
          errorMessage = "Location access is off. Allow it in System Settings to use your current location."
        #else
          errorMessage = "Location access is off. Allow it in Settings to use your current location."
        #endif
      default:
        if Self.authorized(status) {
          locating = true
          pendingRequest = false
          manager.requestLocation()
        } else {
          locating = false
          needsSettings = true
          errorMessage = "Location access is unavailable."
        }
      }
    }

    func openLocationSettings() {
      #if os(macOS)
        if let url = URL(
          string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices")
        {
          NSWorkspace.shared.open(url)
        }
      #else
        if let url = URL(string: UIApplication.openSettingsURLString) {
          UIApplication.shared.open(url)
        }
      #endif
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
      let status = manager.authorizationStatus
      Task { @MainActor in
        self.isAuthorized = Self.authorized(status)
        guard self.pendingRequest else { return }
        switch status {
        case .notDetermined:
          break
        case .denied, .restricted:
          self.pendingRequest = false
          self.locating = false
          self.needsSettings = true
          #if os(macOS)
            self.errorMessage = "Location access was denied. Enable it in System Settings."
          #else
            self.errorMessage = "Location access was denied. Enable it in Settings."
          #endif
        default:
          self.pendingRequest = false
          if Self.authorized(status) {
            self.manager.requestLocation()
          } else {
            self.locating = false
            self.needsSettings = true
            self.errorMessage = "Location access is unavailable."
          }
        }
      }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
      guard let location = locations.last else { return }
      Task { @MainActor in
        guard self.locating else { return }
        let place = await Self.reverseGeocode(location)
        self.locating = false
        self.errorMessage = nil
        self.needsSettings = false
        self.onResolved?(place)
        self.onResolved = nil
      }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
      let clCode = (error as? CLError)?.code
      Task { @MainActor in
        guard self.locating || self.pendingRequest else { return }
        self.locating = false
        self.pendingRequest = false
        if clCode == .denied {
          self.needsSettings = true
          #if os(macOS)
            self.errorMessage = "Location access is off. Allow it in System Settings."
          #else
            self.errorMessage = "Location access is off. Allow it in Settings."
          #endif
        } else {
          self.errorMessage = "Couldn't get your current location. Try again or pick on the map."
        }
      }
    }

    private static func reverseGeocode(_ location: CLLocation) async -> PlaceEntry {
      let coord = location.coordinate
      if #available(macOS 26.0, iOS 26.0, *) {
        if let request = MKReverseGeocodingRequest(location: location),
          let mapItems = try? await request.mapItems,
          let item = mapItems.first
        {
          let rawName = item.name?.trimmingCharacters(in: .whitespacesAndNewlines)
          let shortAddress = item.address?.shortAddress?.trimmingCharacters(in: .whitespacesAndNewlines)
          let fullAddress = item.address?.fullAddress.trimmingCharacters(in: .whitespacesAndNewlines)
          let name =
            (rawName?.isEmpty == false ? rawName : nil)
            ?? (shortAddress?.isEmpty == false ? shortAddress : nil)
            ?? "Current Location"
          let addressCandidate =
            (shortAddress?.isEmpty == false && shortAddress != name) ? shortAddress : fullAddress
          let address = (addressCandidate?.isEmpty == false && addressCandidate != name) ? addressCandidate : nil
          return PlaceEntry(
            name: name,
            address: address,
            latitude: coord.latitude,
            longitude: coord.longitude,
            recordedAt: Date()
          )
        }
      } else {
        let geocoder = CLGeocoder()
        if let placemark = try? await geocoder.reverseGeocodeLocation(location).first {
          let name =
            placemark.name
            ?? placemark.locality
            ?? placemark.subAdministrativeArea
            ?? "Current Location"
          let parts = [
            placemark.thoroughfare,
            placemark.subLocality,
            placemark.locality,
            placemark.administrativeArea,
          ].compactMap { $0 }.filter { !$0.isEmpty }
          let joined = parts.isEmpty ? nil : parts.joined(separator: ", ")
          return PlaceEntry(
            name: name,
            address: joined == name ? nil : joined,
            latitude: coord.latitude,
            longitude: coord.longitude,
            recordedAt: Date()
          )
        }
      }
      return PlaceEntry(
        name: "Current Location",
        address: String(format: "%.5f, %.5f", coord.latitude, coord.longitude),
        latitude: coord.latitude,
        longitude: coord.longitude,
        recordedAt: Date()
      )
    }
  }

  // MARK: - PlacePicker (Autocomplete, Current Location, Saved Places, Map Selection, Korea External Maps)

  struct PlacePicker: View {
    @ObservedObject var w: Diary
    let row: Entry
    @StateObject private var searcher = PlaceSearchModel()
    @StateObject private var locator = CurrentLocationModel()
    @SwiftUI.State private var showingMap = false
    @SwiftUI.State private var customPin: CLLocationCoordinate2D?
    @SwiftUI.State private var linkText = ""
    @SwiftUI.State private var showingLinkInput = false
    @SwiftUI.State private var linkError: String?
    @FocusState private var searchFocused: Bool

    private var current: [PlaceEntry] {
      w.item(row.id)?.resolvedPlaces ?? row.resolvedPlaces
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          Text("Location")
            .font(.subheadline.weight(.semibold))
          Spacer()
          if !current.isEmpty {
            HaruButton("Clear") { w.setPlaces([], for: row) }
              .buttonStyle(.borderless)
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }

        // Search input
        HStack(spacing: 6) {
          Image(systemName: "magnifyingglass")
            .font(.caption)
            .foregroundStyle(.secondary)
          TextField("Search place or address…", text: $searcher.query)
            .textFieldStyle(.plain)
            .focused($searchFocused)
            .onSubmit {
              let trimmed = searcher.query.trimmingCharacters(in: .whitespacesAndNewlines)
              guard !trimmed.isEmpty else { return }
              if let parsed = MapProviderAdapter.parseSharedLink(trimmed) {
                addPlace(parsed)
              } else {
                addPlace(PlaceEntry(name: trimmed, recordedAt: Date()))
              }
              searcher.query = ""
            }
          if searcher.resolving {
            ProgressView().controlSize(.mini)
          } else if !searcher.query.isEmpty {
            Button {
              searcher.query = ""
            } label: {
              Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }.buttonStyle(.plain)
            .haruTooltip(String(localized: "Clear search"))
          }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(.quaternary.opacity(0.45), in: .rect(cornerRadius: 8))

        // One-tap current location action
        Button {
          locator.requestCurrentLocation { place in
            if let lat = place.latitude, let lon = place.longitude, place.hasCoordinate {
              customPin = CLLocationCoordinate2D(latitude: lat, longitude: lon)
            }
            addPlace(place)
          }
        } label: {
          HStack(spacing: 6) {
            if locator.locating {
              ProgressView().controlSize(.mini)
            } else {
              Image(systemName: "location.fill")
                .font(.caption)
            }
            Text(locator.locating ? "Getting current location…" : "Use Current Location")
              .font(.callout.weight(.medium))
            Spacer()
          }
          .foregroundStyle(Kind.journal.tint)
          .padding(.horizontal, 10)
          .padding(.vertical, 7)
          .background(Kind.journal.tint.opacity(0.1), in: .rect(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .haruTooltip(String(localized: "Use current location"))
        .disabled(locator.locating)

        if let errorMessage = locator.errorMessage {
          VStack(alignment: .leading, spacing: 6) {
            Text(errorMessage)
              .font(.caption2)
              .foregroundStyle(.secondary)
            if locator.needsSettings {
              HaruButton("Open Settings") {
                locator.openLocationSettings()
              }
              .buttonStyle(.bordered)
              .controlSize(.mini)
            }
          }
          .padding(8)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(HaruColors.primaryTone(opacity: 0.045), in: .rect(cornerRadius: 8))
        }

        ScrollView {
          VStack(alignment: .leading, spacing: 8) {
            // Selected places on this entry
            if !current.isEmpty {
              VStack(alignment: .leading, spacing: 6) {
                Text("Attached places")
                  .font(.caption.weight(.semibold))
                  .foregroundStyle(.secondary)
                ForEach(current) { place in
                  HStack(spacing: 8) {
                    Image(systemName: "mappin.circle.fill")
                      .foregroundStyle(Kind.journal.tint)
                    VStack(alignment: .leading, spacing: 1) {
                      Text(place.name).font(.callout.weight(.medium)).lineLimit(1)
                      if let address = place.address, !address.isEmpty {
                        Text(address).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                      }
                    }
                    Spacer()
                    HStack(spacing: 4) {
                      Button {
                        MapProviderAdapter.open(place)
                      } label: {
                        Image(systemName: "arrow.up.right.square")
                          .font(.caption)
                          .foregroundStyle(.secondary)
                      }
                      .haruTooltip(String(localized: "Open in \(MapProviderAdapter.preferredProvider.displayName)"))
                      .accessibilityLabel("Open in \(MapProviderAdapter.preferredProvider.displayName)")
                      HaruActionPopover {
                        ForEach(ExternalMapProvider.allCases) { provider in
                          HaruButton("Open in \(provider.displayName)", systemImage: provider.systemImage) {
                            MapProviderAdapter.open(place, provider: provider)
                          }
                        }
                      } label: {
                        Image(systemName: "chevron.down").font(.caption)
                      }
                      .haruTooltip(String(localized: "Choose map app"))
                      .accessibilityLabel("Choose map app")
                    }
                    .fixedSize()
                    .haruTooltip(String(localized: "Open in \(MapProviderAdapter.preferredProvider.displayName)"))

                    Button {
                      removePlace(place)
                    } label: {
                      Image(systemName: "xmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .haruTooltip(String(localized: "Remove location"))
                  }
                  .padding(.horizontal, 8)
                  .padding(.vertical, 6)
                  .background(HaruColors.primaryTone(opacity: 0.045), in: .rect(cornerRadius: 8))
                }
              }
            }

            // Autocomplete results
            if !searcher.completions.isEmpty {
              VStack(alignment: .leading, spacing: 4) {
                Text("Suggestions")
                  .font(.caption.weight(.semibold))
                  .foregroundStyle(.secondary)
                ForEach(searcher.completions, id: \.self) { completion in
                  Button {
                    Task {
                      let resolved = await searcher.resolve(completion)
                      addPlace(resolved)
                      searcher.query = ""
                    }
                  } label: {
                    VStack(alignment: .leading, spacing: 1) {
                      Text(completion.title).font(.callout).foregroundStyle(.primary).lineLimit(1)
                      if !completion.subtitle.isEmpty {
                        Text(completion.subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                      }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
                  }
                  .buttonStyle(.plain)
                  .haruTooltip(completion.title)
                }
              }
            } else if !searcher.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
              let trimmed = searcher.query.trimmingCharacters(in: .whitespacesAndNewlines)
              Button {
                if let parsed = MapProviderAdapter.parseSharedLink(trimmed) {
                  addPlace(parsed)
                } else {
                  addPlace(PlaceEntry(name: trimmed, recordedAt: Date()))
                }
                searcher.query = ""
              } label: {
                Label("Use \"\(trimmed)\"", systemImage: "plus.circle.fill")
                  .font(.callout.weight(.medium))
                  .foregroundStyle(Kind.journal.tint)
              }
              .buttonStyle(.plain)
              .haruTooltip("Use \"\(trimmed)\"")
            }

            // Recent / saved places
            if searcher.query.isEmpty && !w.savedPlaces.isEmpty {
              VStack(alignment: .leading, spacing: 4) {
                Text("Recent places")
                  .font(.caption.weight(.semibold))
                  .foregroundStyle(.secondary)
                ForEach(w.savedPlaces.prefix(6)) { saved in
                  Button {
                    var copy = saved
                    copy.id = UUID().uuidString
                    copy.recordedAt = Date()
                    addPlace(copy)
                  } label: {
                    HStack(spacing: 6) {
                      Image(systemName: "clock.arrow.circlepath")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                      Text(saved.name).font(.callout).foregroundStyle(.primary).lineLimit(1)
                      Spacer()
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
                  }
                  .buttonStyle(.plain)
                  .haruTooltip(saved.name)
                }
              }
            }
          }
        }
        .frame(maxHeight: 220)
        .fixedSize(horizontal: false, vertical: true)

        Divider()

        // Secondary actions: Pick on map / Paste Naver, Kakao, Google or Apple Maps link
        HStack(spacing: 10) {
          Button {
            withAnimation(.snappy(duration: 0.2)) { showingMap.toggle() }
          } label: {
            Label(showingMap ? "Hide map" : "Pick on map", systemImage: "map")
              .font(.caption.weight(.medium))
          }
          .buttonStyle(.bordered)
          .haruTooltip(showingMap ? "Hide map" : "Pick on map")
          .controlSize(.small)

          Button {
            withAnimation(.snappy(duration: 0.2)) { showingLinkInput.toggle() }
          } label: {
            Label("Paste map link", systemImage: "link")
              .font(.caption.weight(.medium))
          }
          .buttonStyle(.bordered)
          .haruTooltip(String(localized: "Paste map link"))
          .controlSize(.small)
        }

        if showingLinkInput {
          VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 6) {
              HaruTextField(
                title: "Map URL",
                text: $linkText,
                placeholder: "Naver, Kakao, Google, or Apple Maps URL…",
                variant: .subtle,
                scale: .compact,
                showClearButton: true,
                validation: linkError.map { .error($0) } ?? .valid
              )
              HaruButton("Add") {
                if let parsed = MapProviderAdapter.parseSharedLink(linkText) {
                  addPlace(parsed)
                  linkText = ""
                  linkError = nil
                  showingLinkInput = false
                } else {
                  linkError = "Paste a valid Naver Map, KakaoMap, Google Maps, or Apple Maps link."
                }
              }
              .buttonStyle(.haru(.primary, scale: .compact))
              .disabled(linkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
          }
        }

        if showingMap {
          MapReader { reader in
            Map {
              if locator.isAuthorized {
                UserAnnotation()
              }
              if let point = customPin {
                Marker("Selected", coordinate: point)
              }
            }
            .onTapGesture { location in
              guard let point = reader.convert(location, from: .local) else { return }
              customPin = point
              let label =
                searcher.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "Pinned Location"
                : searcher.query.trimmingCharacters(in: .whitespacesAndNewlines)
              addPlace(
                PlaceEntry(
                  name: label,
                  latitude: point.latitude,
                  longitude: point.longitude,
                  recordedAt: Date()
                ))
            }
          }
          .frame(height: 170)
          .clipShape(.rect(cornerRadius: 8))
        }
      }
      .padding(14)
      .frame(width: 330)
      .onAppear { searchFocused = true }
    }

    private func addPlace(_ place: PlaceEntry) {
      var list = current
      if let idx = list.firstIndex(where: { $0.name.caseInsensitiveCompare(place.name) == .orderedSame }) {
        list[idx] = place
      } else {
        list.append(place)
      }
      w.setPlaces(list, for: row)
    }

    private func removePlace(_ place: PlaceEntry) {
      let list = current.filter { $0.id != place.id }
      w.setPlaces(list, for: row)
    }
  }
#endif

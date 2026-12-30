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
    private enum Field: Int { case mood, activities, place }
    @SwiftUI.State private var field: Field?
    @SwiftUI.State private var anchor = CGRect.zero

    private var moods: [MoodObservation] { row.resolvedMoods }
    private var activities: [String] { row.activities ?? [] }
    private var places: [PlaceEntry] { row.resolvedPlaces }

    var body: some View {
      let rows = [
        trigger(String(localized: "Mood"), moodSummary, moods.isEmpty, "face.smiling",
          String(localized: "Record moods for this entry")),
        trigger(String(localized: "Activities"), activitySummary, activities.isEmpty, "figure.walk",
          String(localized: "Select activities for this entry")),
        trigger(String(localized: "Location"), placeSummary, places.isEmpty, "mappin.and.ellipse",
          String(localized: "Select or search a location"))
      ]
      JournalControls(groups: [.init(rows: rows)]) { index, rect in
        anchor = rect
        field = Field(rawValue: index)
      }
      .disabled(row.trashed || Privacy.shared.locked)
      .haruAnchoredPopover(id: "journal-metadata-\(row.id)",
        isPresented: Binding(get: { field != nil }, set: { if !$0 { field = nil } }),
        anchor: .rect(.rect(anchor))) {
          switch field {
          case .mood: MoodPicker(w: w, row: row)
          case .activities: ActivityPicker(w: w, row: row)
          case .place: PlacePicker(w: w, row: row)
          case nil: EmptyView()
          }
        }
      .environment(\.nativeInspectorControls, true)
      .haruDomainTheme(.journal)
      .haruPresentationScope()
    }

    private func trigger(_ label: String, _ value: String, _ empty: Bool, _ symbol: String,
                         _ help: String) -> JournalControls.Row {
      .init(choice: NativeChoice(label: label, title: empty ? label : value, symbol: symbol,
        tint: empty ? HaruColors.textSecondary : Kind.journal.tint, placeholder: empty), help: help)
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

        PopoverField(text: $search, placeholder: "Search or add feeling…", search: true,
          submit: {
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
            PopoverOption(title: feeling, selected: selected, accent: Kind.journal.tint) { toggle(feeling) }
              .background(selected ? Kind.journal.tint.opacity(0.16) : HaruColors.primaryTone(opacity: 0.06),
                in: .rect(cornerRadius: 8))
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

        PopoverField(text: $search, placeholder: "Search or add activity…", search: true,
          submit: {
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
              PopoverOption(title: activity, selected: selected, accent: Kind.journal.tint) { toggle(activity) }
                .background(selected ? Kind.journal.tint.opacity(0.16) : HaruColors.primaryTone(opacity: 0.06),
                  in: .rect(cornerRadius: 8))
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
        completions = []
        if trimmed.isEmpty {
          completer.cancel()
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
      let fragment = completer.queryFragment
      let results = Array(completer.results.prefix(6))
      Task { @MainActor in
        guard !fragment.isEmpty, self.query.trimmingCharacters(in: .whitespacesAndNewlines) == fragment else { return }
        self.completions = results
      }
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
      let fragment = completer.queryFragment
      Task { @MainActor in
        guard self.query.trimmingCharacters(in: .whitespacesAndNewlines) == fragment else { return }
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

  enum JournalLocationAccess {
    case ask, locate, settings, unavailable

    init(_ status: CLAuthorizationStatus) {
      switch status {
      case .notDetermined: self = .ask
      case .restricted, .denied: self = .settings
      case .authorizedAlways: self = .locate
      #if !os(macOS)
      case .authorizedWhenInUse: self = .locate
      #endif
      default: self = .unavailable
      }
    }
  }

  @MainActor
  private final class CurrentLocationModel: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var locating = false
    @Published var errorMessage: String?
    @Published var needsSettings = false
    @Published var isAuthorized = false

    private let manager = CLLocationManager()
    private var pendingRequest = false
    private var requestID = UUID()
    private var onResolved: ((PlaceEntry) -> Void)?

    override init() {
      super.init()
      manager.delegate = self
      manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
      isAuthorized = JournalLocationAccess(manager.authorizationStatus) == .locate
    }

    func cancel() {
      requestID = UUID()
      pendingRequest = false
      onResolved = nil
      locating = false
      manager.stopUpdatingLocation()
    }

    func requestCurrentLocation(onResolved: @escaping (PlaceEntry) -> Void) {
      requestID = UUID()
      self.onResolved = onResolved
      errorMessage = nil
      needsSettings = false

      locating = true
      applyAccess(JournalLocationAccess(manager.authorizationStatus), userInitiated: true)
    }

    private func applyAccess(_ access: JournalLocationAccess, userInitiated: Bool) {
      isAuthorized = access == .locate
      guard locating else { return }
      switch access {
      case .ask:
        guard userInitiated else { return }
        pendingRequest = true
        manager.requestWhenInUseAuthorization()
      case .locate:
        guard userInitiated || pendingRequest else { return }
        pendingRequest = false
        manager.requestLocation()
      case .settings, .unavailable:
        cancel()
        needsSettings = true
        #if os(macOS)
          let denied = "Location access is off. Allow it in System Settings to use your current location."
        #else
          let denied = "Location access is off. Allow it in Settings to use your current location."
        #endif
        errorMessage = access == .settings ? denied : "Location access is unavailable."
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
      Task { @MainActor in
        self.applyAccess(JournalLocationAccess(self.manager.authorizationStatus), userInitiated: false)
      }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
      guard let location = locations.last else { return }
      Task { @MainActor in
        guard self.locating, self.isAuthorized else { return }
        let request = self.requestID
        let place = await Self.reverseGeocode(location)
        guard self.locating, self.requestID == request, self.isAuthorized else { return }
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
        self.cancel()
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
    @SwiftUI.State private var resolution: Task<Void, Never>?

    private var current: [PlaceEntry] { w.item(row.id)?.resolvedPlaces ?? [] }
    private var query: String { searcher.query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func submitQuery() {
      guard !query.isEmpty else { return }
      addPlace(MapProviderAdapter.parseSharedLink(query) ?? PlaceEntry(name: query, recordedAt: Date()))
      searcher.query = ""
    }

    private func submitLink() {
      guard let place = MapProviderAdapter.parseSharedLink(linkText) else {
        linkError = "Paste a valid Naver Map, KakaoMap, Google Maps, or Apple Maps link."
        return
      }
      addPlace(place)
      linkText = ""
      linkError = nil
      showingLinkInput = false
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          Text("Location").font(.subheadline.weight(.semibold))
          Spacer()
          if !current.isEmpty {
            let clear = String(localized: "Clear")
            NativeChoice(label: clear, title: clear, action: {
              customPin = nil
              w.setPlaces([], for: row)
            })
          }
        }
        HStack {
          PopoverField(text: $searcher.query, placeholder: String(localized: "Search place or address…"),
            search: true, submit: submitQuery)
          if searcher.resolving { ProgressView().controlSize(.mini) }
        }
        let locate = locator.locating ? String(localized: "Getting current location…") : String(localized: "Use Current Location")
        NativeChoice(label: locate, title: locate, symbol: "location.fill", tint: Kind.journal.tint,
          expand: true, action: {
            locator.requestCurrentLocation { place in
              if let lat = place.latitude, let lon = place.longitude, place.hasCoordinate {
                customPin = CLLocationCoordinate2D(latitude: lat, longitude: lon)
              }
              addPlace(place)
            }
          })
          .background(Kind.journal.tint.opacity(0.1), in: .rect(cornerRadius: 8))
          .disabled(locator.locating)
        if let message = locator.errorMessage {
          Text(message).font(.caption2).foregroundStyle(.secondary)
          if locator.needsSettings {
            let title = String(localized: "Open Settings")
            NativeChoice(label: title, title: title, action: locator.openLocationSettings)
          }
        }
        let groups = placeGroups
        if !groups.isEmpty { JournalControls(groups: groups) }
        Divider()
        HStack {
          let mapTitle = showingMap ? String(localized: "Hide map") : String(localized: "Pick on map")
          NativeChoice(label: mapTitle, title: mapTitle, symbol: "map", action: { showingMap.toggle() })
          let paste = String(localized: "Paste map link")
          NativeChoice(label: paste, title: paste, symbol: "link", action: { showingLinkInput.toggle() })
        }
        if showingLinkInput {
          HStack {
            PopoverField(text: $linkText, placeholder: "Naver, Kakao, Google, or Apple Maps URL…",
              label: String(localized: "Map URL"), submit: submitLink)
              .onChange(of: linkText) { linkError = nil }
            let add = String(localized: "Add")
            NativeChoice(label: add, title: add, action: submitLink)
              .disabled(linkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          }
          if let linkError { HaruFieldMessage(validation: .error(linkError)) }
        }
        if showingMap {
          JournalPinMap(pin: customPin, authorized: locator.isAuthorized) { point in
            customPin = point
            addPlace(PlaceEntry(name: query.isEmpty ? "Pinned Location" : query,
              latitude: point.latitude, longitude: point.longitude, recordedAt: Date()))
          }
          .frame(height: 170)
          .clipShape(.rect(cornerRadius: 8))
        }
      }
      .padding(14)
      .frame(width: 330)
      .disabled(w.item(row.id)?.trashed != false || Privacy.shared.locked)
      .onChange(of: searcher.query) { resolution?.cancel() }
      .onDisappear {
        resolution?.cancel()
        locator.cancel()
      }
    }

    private var placeGroups: [JournalControls.Group] {
      var groups = [JournalControls.Group]()
      if !current.isEmpty {
        groups.append(.init(heading: String(localized: "Attached places"), rows: current.map(attached)))
      }
      if !searcher.completions.isEmpty {
        let rows = searcher.completions.map { completion in
          JournalControls.Row(choice: NativeChoice(label: completion.title, title: completion.title,
            subtitle: completion.subtitle.isEmpty ? nil : completion.subtitle, action: {
              let submitted = query
              resolution?.cancel()
              resolution = Task {
                let place = await searcher.resolve(completion)
                guard !Task.isCancelled, submitted == query else { return }
                addPlace(place)
                searcher.query = ""
              }
            }), available: !searcher.resolving)
        }
        groups.append(.init(heading: String(localized: "Suggestions"), rows: rows))
      } else if !query.isEmpty {
        let title = String(localized: "Use \"\(query)\"")
        groups.append(.init(rows: [.init(choice: NativeChoice(label: title, title: title,
          symbol: "plus.circle.fill", tint: Kind.journal.tint, action: submitQuery))]))
      } else {
        let rows = w.savedPlaces.prefix(6).map { place in
          JournalControls.Row(choice: NativeChoice(label: place.name, title: place.name,
            symbol: "clock.arrow.circlepath", action: {
              var copy = place
              copy.id = UUID().uuidString
              copy.recordedAt = Date()
              addPlace(copy)
            }))
        }
        if !rows.isEmpty { groups.append(.init(heading: String(localized: "Recent places"), rows: rows)) }
      }
      return groups
    }

    private func attached(_ place: PlaceEntry) -> JournalControls.Row {
      let open = String(localized: "Open in \(MapProviderAdapter.preferredProvider.displayName)")
      let menus = ExternalMapProvider.allCases.map { provider in
        NativeChoice.Item(title: String(localized: "Open in \(provider.displayName)"), symbol: provider.systemImage) {
          MapProviderAdapter.open(place, provider: provider)
        }
      }
      return .init(choice: NativeChoice(label: "\(place.name), \(open)", title: place.name, subtitle: place.address,
        symbol: "mappin.circle.fill", tint: Kind.journal.tint, action: { MapProviderAdapter.open(place) }),
        help: open, accessories: [
          NativeChoice(label: String(localized: "Choose map app"), title: "", symbol: "chevron.down", items: menus),
          NativeChoice(label: String(localized: "Remove location"), title: "", symbol: "xmark.circle.fill",
            action: { removePlace(place) })
        ])
    }

    private func addPlace(_ place: PlaceEntry) {
      guard w.item(row.id)?.trashed == false, !Privacy.shared.locked else { return }
      var list = current
      if let idx = list.firstIndex(where: { $0.name.caseInsensitiveCompare(place.name) == .orderedSame }) {
        list[idx] = place
      } else {
        list.append(place)
      }
      w.setPlaces(list, for: row)
    }

    private func removePlace(_ place: PlaceEntry) {
      if place.latitude == customPin?.latitude && place.longitude == customPin?.longitude { customPin = nil }
      let list = current.filter { $0.id != place.id }
      w.setPlaces(list, for: row)
    }
  }
#endif

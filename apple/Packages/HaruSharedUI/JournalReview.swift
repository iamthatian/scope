#if JOURNAL
  import SwiftUI
  import EventKit
  import MapKit

  private final class ReflectionDraft: ObservableObject {
    struct Fields: Encodable { var mood, activities, place: String }
    @Published var mapping = false
    @Published var point: CLLocationCoordinate2D?
    @Published var fields: Fields
    init(_ row: Entry) {
      fields = Fields(
        mood: row.mood ?? "", activities: (row.activities ?? []).joined(separator: ", "),
        place: row.place ?? "")
    }
  }
  struct ReflectionEditor: View {
    @ObservedObject var w: Diary
    let row: Entry
    @StateObject private var draft: ReflectionDraft
    @Environment(\.dismiss) private var dismiss
    init(w: Diary, row: Entry) {
      self.w = w
      self.row = row
      _draft = StateObject(wrappedValue: ReflectionDraft(row))
    }
    var body: some View {
      NavigationStack {
        Form {
          TextField("Mood", text: $draft.fields.mood)
          TextField("Activities, separated by commas", text: $draft.fields.activities)
          TextField("Place", text: $draft.fields.place)
          Toggle("Choose a map pin", isOn: $draft.mapping)
          if draft.mapping {
            Text(
              "Tap to include coordinates in the place field. These sync and export with the entry. Delete the coordinates to remove the pin."
            ).font(.caption)
            MapReader { reader in
              Map { if let point = draft.point { Marker("Place", coordinate: point) } }
                .onTapGesture { location in
                  guard let point = reader.convert(location, from: .local) else { return }
                  draft.point = point
                  let name = draft.fields.place.components(separatedBy: " @ ").first ?? ""
                  draft.fields.place =
                    (name.isEmpty ? "Pin" : name) + " @ "
                    + String(
                      format: "%.5f,%.5f", locale: Locale(identifier: "en_US_POSIX"),
                      point.latitude, point.longitude)
                }
            }.frame(height: 210)
          }
          Text(
            "All fields are optional. The place is a label you enter. Journal does not track your location."
          ).font(.caption)
          if let error = w.error { Text(error).foregroundStyle(.red) }
        }.formStyle(.grouped).navigationTitle("Reflection").toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
          ToolbarItem(placement: .confirmationAction) {
            Button("Save") {
              do {
                let data = String(decoding: try JSONEncoder().encode(draft.fields), as: UTF8.self)
                if w.organize([row], "reflect", data: data) { dismiss() }
              } catch { w.error = error.localizedDescription }
            }
          }
        }
      }
      #if os(macOS)
        .frame(width: 440, height: draft.mapping ? 610 : 370)
      #endif
    }
  }

  struct JournalReport: Decodable {
    struct Pin: Decodable, Identifiable {
      let id: UUID
      let label: String
      let latitude, longitude: Double
    }
    var pins: [Pin]?
    var ids = [UUID]()
    var counts = [Int]()
    var words = 0
    var days = 0
    var moods = [String: Int]()
    var places = [String: Int]()
    var activities = [String: Int]()
    var media = Set<UUID>()
    static func load(
      boundaries: [Date], journal: String?, mood: String = "", activity: String = "",
      place: String = ""
    ) throws -> Self {
      var req = try Storage.Request(.journal, "journalReview")
      req.boundaries = boundaries
      req.name = journal
      req.mood = mood
      req.activity = activity
      req.place = place
      guard let result = try Storage.perform(req, as: Self.self).rows?.first else {
        throw CocoaError(.fileReadCorruptFile)
      }
      return result
    }
  }
  private final class ReviewDraft: ObservableObject {
    enum Period: String, CaseIterable {
      case week = "Week"
      case month = "Month"
      case year = "Year"
      var component: Calendar.Component {
        switch self {
        case .week: .weekOfYear
        case .month: .month
        case .year: .year
        }
      }
    }
    @Published var period = Period.month
    @Published var date = Date()
    @Published var mood = ""
    @Published var activity = ""
    @Published var place = ""
    @Published var mapping = false
    @Published var gallery = false
    @Published var completed = [TaskPreview]()
    let daySource = EntityRef(domain: .journal, id: UUID())
    @Published var report = JournalReport()
    @Published var edges = [Date]()
    @Published var exporting = false
    @Published var message: String?
    var document: MarkdownBundle?
  }
  struct JournalReview: View {
    @ObservedObject var w: Diary
    @StateObject private var draft = ReviewDraft()
    @StateObject private var events = AppleCalendar()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    var records: [Entry] {
      let byID = Dictionary(uniqueKeysWithValues: w.items.map { ($0.id, $0) })
      return draft.report.ids.compactMap { byID[$0] }.filter {
        !draft.gallery || draft.report.media.contains($0.id)
      }
    }
    var body: some View {
      NavigationStack {
        List {
          NavigationLink("Habits and important dates") { JournalTracking(w: w) }
          Section(w.journalID.map { w.catalog.label($0) } ?? "All journals") {
            Picker("Period", selection: $draft.period) {
              ForEach(ReviewDraft.Period.allCases, id: \.self) { p in Text(p.rawValue).tag(p) }
            }.pickerStyle(.segmented)
            DatePicker("Containing", selection: $draft.date, displayedComponents: .date)
            filters
            Text(
              "\(draft.report.ids.count) entries · \(draft.report.days) days · \(draft.report.words) words"
            ).font(.headline)
            heatmap
            if let message = draft.message { Text(message).foregroundStyle(.red) }
          }
          if let pins = draft.report.pins, !pins.isEmpty {
            Section("Places") {
              Toggle("Show entry map", isOn: $draft.mapping)
              if draft.mapping {
                Map {
                  ForEach(pins) { pin in
                    Annotation(
                      pin.label,
                      coordinate: CLLocationCoordinate2D(
                        latitude: pin.latitude, longitude: pin.longitude)
                    ) {
                      Button {
                        if let entry = w.item(pin.id) { open(entry) }
                      } label: {
                        Image(systemName: "mappin.circle.fill").font(.title)
                      }.buttonStyle(.plain).accessibilityLabel(pin.label)
                    }
                  }
                }.frame(height: 245).id(draft.report.ids)
              }
            }
          }
          #if os(iOS)
            DaySuggestions(day: draft.date).id(draft.date)
          #endif
          Section("Completed tasks · " + draft.date.formatted(date: .abbreviated, time: .omitted)) {
            Toggle("Show completed tasks for this day", isOn: $w.dailyContext)
            if w.dailyContext {
              if draft.completed.isEmpty { Text("No completed tasks").foregroundStyle(.secondary) }
              ForEach(draft.completed) { task in
                Label(task.title, systemImage: "checkmark.circle")
              }
            }
          }
          Section("Apple Calendar · " + draft.date.formatted(date: .abbreviated, time: .omitted)) {
            if events.connected {
              ForEach(events.events) { event in
                HStack {
                  if !event.allDay { Text(event.start, style: .time) }
                  Text(event.title)
                }
              }
              if events.events.isEmpty { Text("No events") }
              Button("Disconnect") { events.disconnect() }
            } else {
              Button("Show this day’s events") { Task { await events.connect() } }
              Text("Events are visible only during this review and are excluded from exports.")
                .font(.caption)
            }
            if let error = events.error { Text(error).foregroundStyle(.red) }
          }
          Section {
            Toggle("Only entries with media", isOn: $draft.gallery)
            Button("Export \(records.count) as Markdown…") {
              do {
                draft.document = try w.markdown(records)
                draft.exporting = true
              } catch { draft.message = error.localizedDescription }
            }.disabled(records.isEmpty)
            PrintExport(rows: records)
            ForEach(records) { row in
              VStack(alignment: .leading) {
                Button(row.date.formatted(date: .abbreviated, time: .shortened)) { open(row) }
                Text(row.body).lineLimit(2)
                if draft.gallery { ImageStrip(library: w, row: row) }
              }
            }
          }
        }.navigationTitle("Journal review").toolbar { Button("Done") { dismiss() } }
      }
      #if os(macOS)
        .frame(width: 560, height: 640)
      #endif
      .onAppear {
        draft.date = w.day
        load(reset: true)
      }
      .onChange(of: w.dailyContext) {
        w.refreshTasks(force: true)
        load()
      }
      .onChange(of: draft.period) { load(reset: true) }
      .onChange(of: draft.date) { load(reset: true) }
      .onChange(of: [draft.mood, draft.activity, draft.place]) { load() }
      .onChange(of: w.items) { load() }
      .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in
        events.refresh()
      }
      .onChange(of: phase) { if phase == .active { events.refresh() } }
      .onDisappear { events.disconnect() }
      .fileExporter(
        isPresented: $draft.exporting, document: draft.document, contentType: .folder,
        defaultFilename: "Journal"
      ) { result in
        draft.document = nil
        if case .failure(let error) = result { draft.message = error.localizedDescription }
      }
    }
    @ViewBuilder private var filters: some View {
      picker("Mood", draft.report.moods, $draft.mood)
      picker("Activity", draft.report.activities, $draft.activity)
      picker("Place", draft.report.places, $draft.place)
    }
    @ViewBuilder private func picker(
      _ title: String, _ options: [String: Int], _ choice: Binding<String>
    ) -> some View {
      if !options.isEmpty || !choice.wrappedValue.isEmpty {
        Picker(title, selection: choice) {
          Text("All").tag("")
          ForEach(options.keys.sorted(), id: \.self) { key in
            Text("\(key) (\(options[key] ?? 0))").tag(key)
          }
        }
      }
    }
    private var heatmap: some View {
      let cols = draft.period == .year ? 21 : 7
      let offset =
        draft.edges.first.map {
          (Calendar.current.component(.weekday, from: $0) - Calendar.current.firstWeekday + 7) % 7
        } ?? 0
      return LazyVGrid(
        columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: cols), spacing: 3
      ) {
        ForEach(0..<offset, id: \.self) { _ in Color.clear.frame(height: 2) }
        ForEach(draft.report.counts.indices, id: \.self) { i in
          if draft.edges.indices.contains(i) {
            let day = draft.edges[i]
            let n = draft.report.counts[i]
            Button {
              w.jump(day)
              dismiss()
            } label: {
              RoundedRectangle(cornerRadius: 3).fill(
                n == 0
                  ? Color.secondary.opacity(0.1)
                  : Color.accentColor.opacity(min(1, 0.32 + Double(n) * 0.16))
              ).frame(height: cols == 7 ? 26 : 12)
                .overlay { if cols == 7 { Text(day, format: .dateTime.day()).font(.caption) } }
            }.buttonStyle(.plain).accessibilityLabel(
              "\(day.formatted(date:.long,time:.omitted)), \(n) entries")
          }
        }
      }
    }
    private func open(_ row: Entry) {
      w.filter = SearchFilter()
      w.jump(row.date)
      w.selected = row.id
      w.reviewTarget = row.id
      dismiss()
    }
    private func load(reset: Bool = false) {
      if reset {
        draft.mood = ""
        draft.activity = ""
        draft.place = ""
      }
      let cal = Calendar.current
      guard let span = cal.dateInterval(of: draft.period.component, for: draft.date) else { return }
      let length = cal.dateComponents([.day], from: span.start, to: span.end).day ?? 0
      let days = (0...length).compactMap { cal.date(byAdding: .day, value: $0, to: span.start) }
      events.date = draft.date
      draft.completed = []
      do {
        if w.dailyContext,
          Kind.tasks.isInstalled
            || FileManager.default.fileExists(
              atPath: (try? Storage.Request(.tasks, "load").path) ?? "")
        {
          // A transient source requests the day alone, without including links from a different entry.
          draft.completed =
            try TaskAccess.previews(for: draft.daySource, day: draft.date).rows ?? []
        }
        draft.report = try JournalReport.load(
          boundaries: days, journal: w.journalID, mood: draft.mood, activity: draft.activity,
          place: draft.place)
        draft.edges = days
        draft.message = nil
      } catch {
        draft.report = JournalReport()
        draft.message = error.localizedDescription
      }
    }
  }
#endif

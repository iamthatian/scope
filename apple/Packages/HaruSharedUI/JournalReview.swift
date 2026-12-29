#if JOURNAL
  import SwiftUI
  import UniformTypeIdentifiers

  // MARK: - Rust Domain Report Projection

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
      let req = try Storage.Request(
        .journal,
        .journalReview(
          boundaries: boundaries.map(\.timeIntervalSinceReferenceDate), name: journal, mood: mood,
          activity: activity, place: place))
      guard let result = try Storage.perform(req, as: Self.self).rows?.first else {
        throw CocoaError(.fileReadCorruptFile)
      }
      return result
    }
  }

  // MARK: - EntryPreview (Timeline & Calendar Row)

  // Retain a character after the second line break so Text still truncates
  // at line two. Avoid shaping every later paragraph of a long entry.
  func twoLinePreview(_ text: String) -> String {
    guard let first = text.firstIndex(where: \.isNewline),
      let second = text[text.index(after: first)...].firstIndex(where: \.isNewline)
    else { return text }
    let next = text.index(after: second)
    return next == text.endIndex ? text : String(text[...next])
  }

  struct EntryPreview: View {
    @ObservedObject var w: Diary
    let entry: Entry

    private var firstImageKey: String? {
      entry.orderedAttachments.first(where: { $0.kind == .image })?.key
    }

    var body: some View {
      HStack(alignment: .top, spacing: 12) {
        VStack(spacing: 2) {
          Text(entry.date, format: .dateTime.weekday(.abbreviated))
            .font(.caption2.weight(.semibold))
          Text(entry.date, format: .dateTime.day())
            .font(.title3.bold().monospacedDigit())
        }
        .foregroundStyle(
          Calendar.current.isDateInToday(entry.date) ? Kind.journal.tint : Color.secondary
        )
        .frame(minWidth: 32)
        .draggable(entry.referenceText)

        VStack(alignment: .leading, spacing: 4) {
          HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(entry.name)
              .font(.callout.weight(.semibold))
              .foregroundStyle(.primary)
              .lineLimit(1)
            Spacer(minLength: 4)
            Text(entry.date, style: .time)
              .font(.caption2.monospacedDigit())
              .foregroundStyle(.secondary)
          }

          if let excerpt = w.excerpt(entry.id) {
            excerpt
              .font(.callout)
              .foregroundStyle(.secondary)
              .lineLimit(2)
              .multilineTextAlignment(.leading)
          } else {
            let preview = entry.cleanPreview(matching: w.query)
            if !preview.isEmpty {
              Text(twoLinePreview(preview))
                .accessibilityLabel(Text(preview))
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            }
          }

          let moods = entry.resolvedMoods
          let place = entry.primaryPlaceLabel
          if !moods.isEmpty || place != nil {
            HStack(spacing: 6) {
              ForEach(moods.prefix(2)) { obs in
                Text(obs.mood)
                  .font(.caption2.weight(.medium))
                  .padding(.horizontal, 6)
                  .padding(.vertical, 2)
                  .background(Kind.journal.tint.opacity(0.12), in: Capsule())
                  .foregroundStyle(Kind.journal.tint)
              }
              if moods.count > 2 {
                Text("+\(moods.count - 2)")
                  .font(.caption2)
                  .foregroundStyle(.secondary)
              }
              if let place, !place.isEmpty {
                Label(place, systemImage: "mappin")
                  .font(.caption2)
                  .foregroundStyle(.secondary)
                  .lineLimit(1)
              }
            }
            .padding(.top, 1)
          }
        }

        if let imageKey = firstImageKey {
          EntryMiniThumb(library: w, rowID: entry.id, key: imageKey)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
      .accessibilityElement(children: .combine)
    }
  }

  private struct EntryMiniThumb: View {
    @ObservedObject var library: Diary
    let rowID: UUID
    let key: String
    @SwiftUI.State private var image: Image?

    var body: some View {
      Group {
        if let image {
          image
            .resizable()
            .scaledToFill()
        } else {
          HaruColors.primaryTone(opacity: 0.06)
        }
      }
      .frame(width: 44, height: 44)
      .clipShape(.rect(cornerRadius: 7))
      .task(id: key) {
        if let data = try? library.file(key, for: rowID) {
          #if os(macOS)
            if let ns = NSImage(data: data) { image = Image(nsImage: ns) }
          #else
            if let ui = UIImage(data: data) { image = Image(uiImage: ui) }
          #endif
        }
      }
    }
  }

  // MARK: - JournalCalendar (Week / Month / Year + Integrated Insights)

  private final class CalendarInsightState: ObservableObject {
    enum Period: String, CaseIterable, Identifiable {
      case week = "Week"
      case month = "Month"
      case year = "Year"
      var id: String { rawValue }
      var component: Calendar.Component {
        switch self {
        case .week: .weekOfYear
        case .month: .month
        case .year: .year
        }
      }
    }

    @Published var period: Period = .month
    @Published var focusDate = Date()
    @Published var selectedDay = Date()
    @Published var report = JournalReport()
    @Published var edges: [Date] = []
    @Published var moodFilter = ""
    @Published var activityFilter = ""
    @Published var placeFilter = ""
    @Published var exporting = false
    @Published var message: String?
    var document: MarkdownBundle?
  }

  struct JournalCalendar: View {
    @ObservedObject var w: Diary
    let open: (Entry) -> Void
    let write: (Date) -> Void
    @StateObject private var state = CalendarInsightState()
    private let calendar = Calendar.current

    @SwiftUI.State private var loadedKey: String?

    private func rememberCalendar() {
      guard let key = loadedKey else { return }
      w.calendarPositions[key] = (state.focusDate, state.selectedDay, state.period.rawValue)
    }

    private func restoreCalendar() {
      loadedKey = w.viewKey
      let prior = w.calendarPositions[w.viewKey]
      state.focusDate = prior?.focus ?? w.displayedDay
      state.selectedDay = prior?.day ?? w.displayedDay
      state.period = prior.flatMap { CalendarInsightState.Period(rawValue: $0.period) } ?? .month
      loadReport(resetFilters: true)
    }

    var body: some View {
      // Share one snapshot across the grid, totals, and selected-day list.
      let span = calendar.dateInterval(of: state.period.component, for: state.focusDate)
      let selected = calendar.dateInterval(of: .day, for: state.selectedDay)
      // A restored selection can be outside the currently displayed period.
      let entries = w.scopedEntries.lazy.filter { entry in
        (span.map { entry.date >= $0.start && entry.date < $0.end } ?? true)
          || (selected.map { entry.date >= $0.start && entry.date < $0.end } ?? false)
      }
      let days = Dictionary(grouping: entries) { calendar.startOfDay(for: $0.date) }
      ScrollView {
        VStack(alignment: .leading, spacing: 20) {
          headerBar

          switch state.period {
          case .week:
            weekView(days)
          case .month:
            monthView(days)
          case .year:
            yearView(days)
          }

          insightsSection

          entriesSection(days)
        }
        .padding(20)
        .frame(maxWidth: 960, alignment: .leading)
        .frame(maxWidth: .infinity)
      }
      .background(Paper())
      .onAppear { restoreCalendar() }
      .onDisappear { rememberCalendar() }
      .onChange(of: state.period) { loadReport(resetFilters: true) }
      .onChange(of: state.focusDate) { loadReport(resetFilters: false) }
      .onChange(of: w.viewKey) {
        rememberCalendar()
        restoreCalendar()
      }
      .onChange(of: w.items) { loadReport(resetFilters: false) }
      .onChange(of: [state.moodFilter, state.activityFilter, state.placeFilter]) {
        loadReport(resetFilters: false)
      }
      .fileExporter(
        isPresented: $state.exporting, document: state.document, contentType: .folder,
        defaultFilename: "Journal-\(state.period.rawValue)"
      ) { result in
        state.document = nil
        if case .failure(let error) = result { state.message = error.localizedDescription }
      }
    }

    // MARK: Header

    private var headerBar: some View {
      VStack(alignment: .leading, spacing: 10) {
        HStack(spacing: 8) {
          VStack(alignment: .leading, spacing: 2) {
            Text(periodTitle)
              .font(.title3.bold())
            Text(w.journalID.map { w.catalog.label($0) } ?? "All journals")
              .font(.caption)
              .foregroundStyle(.secondary)
          }

          Spacer()

          HStack(spacing: 4) {
            Button {
              shift(-1)
            } label: {
              Image(systemName: "chevron.left")
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.bordered)
            .haruTooltip(String(localized: "Previous month"))
            .controlSize(.small)
            .accessibilityLabel("Previous \(state.period.rawValue.lowercased())")

            HaruButton("Today") {
              let now = Date()
              state.focusDate = now
              state.selectedDay = now
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button {
              shift(1)
            } label: {
              Image(systemName: "chevron.right")
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.bordered)
            .haruTooltip(String(localized: "Next month"))
            .controlSize(.small)
            .accessibilityLabel("Next \(state.period.rawValue.lowercased())")
          }
        }

        HaruSegmentedTabs(
          items: CalendarInsightState.Period.allCases.map { .init($0, title: $0.rawValue) },
          selection: $state.period,
          tint: Kind.journal.tint,
          expand: true
        )
      }
    }

    private var periodTitle: String {
      switch state.period {
      case .week:
        if let span = calendar.dateInterval(of: .weekOfYear, for: state.focusDate),
          let end = calendar.date(byAdding: .day, value: -1, to: span.end)
        {
          return "\(span.start.formatted(.dateTime.month(.abbreviated).day())) – \(end.formatted(.dateTime.month(.abbreviated).day().year()))"
        }
        return state.focusDate.formatted(.dateTime.month(.wide).year())
      case .month:
        return state.focusDate.formatted(.dateTime.month(.wide).year())
      case .year:
        return state.focusDate.formatted(.dateTime.year())
      }
    }

    // MARK: Week View (Daily entries, distinct emotional observations, activities)

    private func weekView(_ entriesByDay: [Date: [Entry]]) -> some View {
      let start = calendar.dateInterval(of: .weekOfYear, for: state.focusDate)?.start ?? state.focusDate
      let days = (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
      return LazyVGrid(
        columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 7), spacing: 8
      ) {
        ForEach(days, id: \.self) { day in
          weekDayCard(for: day, entriesByDay: entriesByDay)
        }
      }
    }

    private func weekDayCard(for day: Date, entriesByDay: [Date: [Entry]]) -> some View {
      let dayKey = calendar.startOfDay(for: day)
      let dayEntries = entriesByDay[dayKey] ?? []
      let selected = calendar.isDate(day, inSameDayAs: state.selectedDay)
      let isToday = calendar.isDateInToday(day)
      // Keep multiple moods recorded on the same day distinct (never averaged).
      let distinctMoods = Array(dayEntries.flatMap(\.resolvedMoods))
      let chipBackground: Color = selected ? HaruColors.onDarkSurface.opacity(0.22) : Kind.journal.tint.opacity(0.12)
      let chipForeground: Color = selected ? HaruColors.onPrimaryAction : Kind.journal.tint
      let borderColor: Color =
        isToday && !selected ? Kind.journal.tint.opacity(0.55) : HaruColors.primaryTone(opacity: 0.08)

      return Button {
        state.selectedDay = day
      } label: {
        VStack(alignment: .leading, spacing: 6) {
          HStack {
            Text(day, format: .dateTime.weekday(.abbreviated))
              .font(.caption.weight(.semibold))
              .foregroundStyle(selected ? HaruColors.onDarkSurfaceStrongText : .secondary)
            Spacer()
            Text(day, format: .dateTime.day())
              .font(.headline.monospacedDigit())
              .foregroundStyle(selected ? HaruColors.onPrimaryAction : isToday ? Kind.journal.tint : .primary)
          }

          if !dayEntries.isEmpty {
            Text(dayEntries.count == 1 ? "1 entry" : "\(dayEntries.count) entries")
              .font(.caption2.weight(.medium))
              .foregroundStyle(selected ? HaruColors.onDarkSurfaceFullText : Kind.journal.tint)
          } else {
            Text("—")
              .font(.caption2)
              .foregroundStyle(selected ? HaruColors.onDarkSurfaceSubtleText : .secondary)
          }

          if !distinctMoods.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
              ForEach(distinctMoods.prefix(3)) { obs in
                Text(obs.mood)
                  .font(.caption2)
                  .lineLimit(1)
                  .padding(.horizontal, 5)
                  .padding(.vertical, 1)
                  .background(chipBackground, in: Capsule())
                  .foregroundStyle(chipForeground)
              }
              if distinctMoods.count > 3 {
                Text("+\(distinctMoods.count - 3) more")
                  .font(.caption2)
                  .foregroundStyle(selected ? HaruColors.onDarkSurfaceMuted : .secondary)
              }
            }
          }
          Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, minHeight: 112, alignment: .topLeading)
        .background(
          selected ? AnyShapeStyle(Kind.journal.stamp) : AnyShapeStyle(Paper(sidebar: true)),
          in: .rect(cornerRadius: 12)
        )
        .overlay(
          RoundedRectangle(cornerRadius: 12)
            .stroke(borderColor, lineWidth: 1)
        )
      }
      .buttonStyle(.plain).haruTooltip(day.formatted(date: .complete, time: .omitted))
    }

    // MARK: Month View (Calendar Grid with density indicators)

    private func monthView(_ entriesByDay: [Date: [Entry]]) -> some View {
      let monthStart = calendar.dateInterval(of: .month, for: state.focusDate)?.start ?? state.focusDate
      let leading = (calendar.component(.weekday, from: monthStart) - calendar.firstWeekday + 7) % 7
      let count = calendar.range(of: .day, in: .month, for: state.focusDate)?.count ?? 0
      let monthDays = (0..<count).compactMap { calendar.date(byAdding: .day, value: $0, to: monthStart) }

      return VStack(alignment: .leading, spacing: 10) {
        LazyVGrid(
          columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 6
        ) {
          ForEach(1...7, id: \.self) { i in
            Text(calendar.shortStandaloneWeekdaySymbols[(calendar.firstWeekday - 2 + i) % 7])
              .font(.caption.weight(.semibold))
              .foregroundStyle(.secondary)
              .frame(maxWidth: .infinity)
          }

          ForEach((-leading)..<0, id: \.self) { _ in
            Color.clear.frame(height: 1)
          }

          ForEach(monthDays, id: \.self) { day in
            let dayKey = calendar.startOfDay(for: day)
            let dayEntries = entriesByDay[dayKey] ?? []
            let n = dayEntries.count
            let selected = calendar.isDate(day, inSameDayAs: state.selectedDay)
            let isToday = calendar.isDateInToday(day)
            let moods = dayEntries.flatMap(\.resolvedMoods)

            Button {
              state.selectedDay = day
            } label: {
              VStack(spacing: 4) {
                Text(day, format: .dateTime.day())
                  .font(.system(size: 13.5, weight: selected || isToday || n > 0 ? .semibold : .regular))
                  .monospacedDigit()

                HStack(spacing: 3) {
                  ForEach(0..<min(n, 3), id: \.self) { _ in
                    Circle()
                      .fill(selected ? HaruColors.onPrimaryAction : Kind.journal.tint)
                      .frame(width: 4.5, height: 4.5)
                  }
                }
                .frame(height: 5)

                if let firstMood = moods.first {
                  Text(moods.count > 1 ? "\(firstMood.mood) +\(moods.count - 1)" : firstMood.mood)
                    .font(.system(size: 9.5))
                    .lineLimit(1)
                    .foregroundStyle(selected ? HaruColors.onDarkSurfaceFullText : .secondary)
                }
              }
              .frame(maxWidth: .infinity, minHeight: 54)
              .padding(.vertical, 4)
              .foregroundStyle(selected ? HaruColors.onPrimaryAction : isToday ? Kind.journal.tint : Color.primary)
              .background(
                selected
                  ? Kind.journal.stamp
                  : n > 0
                    ? Kind.journal.tint.opacity(min(0.22, 0.06 + Double(n) * 0.04))
                    : Color.clear,
                in: .rect(cornerRadius: 10)
              )
              .overlay(
                RoundedRectangle(cornerRadius: 10)
                  .stroke(
                    isToday && !selected ? Kind.journal.tint.opacity(0.55) : HaruColors.primaryTone(opacity: 0.05),
                    lineWidth: 1)
              )
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .haruTooltip(day.formatted(date: .complete, time: .omitted))
            .accessibilityLabel(day.formatted(date: .complete, time: .omitted))
            .accessibilityValue("\(n) entries")
          }
        }
      }
      .padding(14)
      .background(Paper(sidebar: true), in: .rect(cornerRadius: 14))
      .overlay(
        RoundedRectangle(cornerRadius: 14).stroke(HaruColors.primaryTone(opacity: 0.08), lineWidth: 1)
      )
    }

    // MARK: Year View (Year-at-a-glance 12-month density grid)

    private func yearView(_ entriesByDay: [Date: [Entry]]) -> some View {
      let yearStart = calendar.dateInterval(of: .year, for: state.focusDate)?.start ?? state.focusDate
      let months = (0..<12).compactMap { calendar.date(byAdding: .month, value: $0, to: yearStart) }

      return LazyVGrid(
        columns: [GridItem(.adaptive(minimum: 195), spacing: 12)], spacing: 12
      ) {
        ForEach(months, id: \.self) { monthDate in
          let monthDaysCount = calendar.range(of: .day, in: .month, for: monthDate)?.count ?? 0
          let monthStart = calendar.dateInterval(of: .month, for: monthDate)?.start ?? monthDate
          let monthLeading = (calendar.component(.weekday, from: monthStart) - calendar.firstWeekday + 7) % 7
          let daysInMonth = (0..<monthDaysCount).compactMap {
            calendar.date(byAdding: .day, value: $0, to: monthStart)
          }
          let totalEntries = daysInMonth.reduce(0) { $0 + (entriesByDay[calendar.startOfDay(for: $1)]?.count ?? 0) }

          VStack(alignment: .leading, spacing: 8) {
            HStack {
              Button {
                state.focusDate = monthStart
                state.selectedDay = monthStart
                state.period = .month
              } label: {
                Text(monthDate, format: .dateTime.month(.wide))
                  .font(.subheadline.weight(.semibold))
              }
              .buttonStyle(.plain)
              .haruTooltip(monthDate.formatted(.dateTime.month(.wide).year()))
              Spacer()
              if totalEntries > 0 {
                Text("\(totalEntries)")
                  .font(.caption.monospacedDigit())
                  .foregroundStyle(Kind.journal.tint)
              }
            }

            LazyVGrid(
              columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 2
            ) {
              ForEach((-monthLeading)..<0, id: \.self) { _ in
                Color.clear.frame(height: 12)
              }
              ForEach(daysInMonth, id: \.self) { day in
                let n = entriesByDay[calendar.startOfDay(for: day)]?.count ?? 0
                Button {
                  state.selectedDay = day
                  state.focusDate = day
                } label: {
                  RoundedRectangle(cornerRadius: 2.5)
                    .fill(
                      n == 0
                        ? HaruColors.secondaryTone(opacity: 0.11)
                        : Kind.journal.tint.opacity(min(1.0, 0.35 + Double(n) * 0.2))
                    )
                    .frame(height: 12)
                }
                .buttonStyle(.plain)
                .haruTooltip(day.formatted(date: .abbreviated, time: .omitted), description: String(localized: "\(n) entries"))
              }
            }
          }
          .padding(12)
          .background(Paper(sidebar: true), in: .rect(cornerRadius: 12))
          .overlay(
            RoundedRectangle(cornerRadius: 12).stroke(HaruColors.primaryTone(opacity: 0.08), lineWidth: 1)
          )
        }
      }
    }

    // MARK: Integrated Insights Section (Absorbed from Review)

    private var insightsSection: some View {
      VStack(alignment: .leading, spacing: 14) {
        HStack {
          Text("\(state.period.rawValue) insights")
            .font(.headline)
          Spacer()
          if !state.moodFilter.isEmpty || !state.activityFilter.isEmpty || !state.placeFilter.isEmpty {
            HaruButton("Clear filters") {
              state.moodFilter = ""
              state.activityFilter = ""
              state.placeFilter = ""
            }
            .buttonStyle(.borderless)
            .font(.caption)
            .foregroundStyle(Kind.journal.tint)
          }
        }

        // Stat cards
        HStack(spacing: 10) {
          statCard("Entries", value: "\(state.report.ids.count)", icon: "doc.text.fill")
          statCard("Active days", value: "\(state.report.days)", icon: "calendar")
          statCard("Words", value: state.report.words.formatted(), icon: "text.word.spacing")
        }

        // Distribution chips: Emotions, Activities, Frequently Visited Places
        if !state.report.moods.isEmpty || !state.report.activities.isEmpty || !state.report.places.isEmpty {
          VStack(alignment: .leading, spacing: 10) {
            if !state.report.moods.isEmpty {
              distributionRow(
                title: "Emotions",
                icon: "face.smiling",
                counts: state.report.moods,
                selection: $state.moodFilter
              )
            }
            if !state.report.activities.isEmpty {
              distributionRow(
                title: "Activities",
                icon: "figure.walk",
                counts: state.report.activities,
                selection: $state.activityFilter
              )
            }
            if !state.report.places.isEmpty {
              distributionRow(
                title: "Places",
                icon: "mappin.and.ellipse",
                counts: state.report.places,
                selection: $state.placeFilter
              )
            }
          }
        }

        if let message = state.message {
          Text(message).font(.caption).foregroundStyle(HaruColors.validationError)
        }
      }
      .padding(16)
      .background(Paper(sidebar: true), in: .rect(cornerRadius: 14))
      .overlay(
        RoundedRectangle(cornerRadius: 14).stroke(HaruColors.primaryTone(opacity: 0.08), lineWidth: 1)
      )
    }

    private func statCard(_ title: String, value: String, icon: String) -> some View {
      VStack(alignment: .leading, spacing: 4) {
        Label(title, systemImage: icon)
          .font(.caption)
          .foregroundStyle(.secondary)
        Text(value)
          .font(.title2.bold().monospacedDigit())
      }
      .padding(10)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(Paper(), in: .rect(cornerRadius: 10))
      .overlay(
        RoundedRectangle(cornerRadius: 10).stroke(HaruColors.primaryTone(opacity: 0.06), lineWidth: 1)
      )
    }

    private func distributionRow(
      title: String, icon: String, counts: [String: Int], selection: Binding<String>
    ) -> some View {
      let sorted = counts.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
      return VStack(alignment: .leading, spacing: 6) {
        Label(title, systemImage: icon)
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 6) {
            ForEach(sorted, id: \.key) { key, count in
              let active = selection.wrappedValue.caseInsensitiveCompare(key) == .orderedSame
              Button {
                selection.wrappedValue = active ? "" : key
              } label: {
                HStack(spacing: 4) {
                  Text(key)
                  Text("\(count)")
                    .font(.caption2.monospacedDigit())
                    .opacity(0.75)
                }
                .font(.caption.weight(.medium))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .foregroundStyle(active ? HaruColors.onPrimaryAction : Color.primary)
                .background(
                  active ? Kind.journal.stamp : HaruColors.primaryTone(opacity: 0.06),
                  in: Capsule()
                )
              }
              .buttonStyle(.plain)
              .haruTooltip(key)
            }
          }
        }
      }
    }

    // MARK: Entries Section

    private func entriesSection(_ entriesByDay: [Date: [Entry]]) -> some View {
      let hasFilter = !state.moodFilter.isEmpty || !state.activityFilter.isEmpty || !state.placeFilter.isEmpty
      let periodEntries = w.orderedItems(state.report.ids)
      let selectedDayEntries = entriesByDay[calendar.startOfDay(for: state.selectedDay)] ?? []
      let displayEntries = (state.period == .year || hasFilter) ? periodEntries : selectedDayEntries

      return VStack(alignment: .leading, spacing: 10) {
        HStack {
          if state.period == .year || hasFilter {
            Text("Entries (\(displayEntries.count))")
              .font(.headline)
          } else {
            Text(state.selectedDay, format: .dateTime.weekday(.wide).month(.wide).day())
              .font(.headline)
          }
          Spacer()
          if !periodEntries.isEmpty {
            HaruButton("Export Markdown…", systemImage: "square.and.arrow.up") {
              do {
                state.document = try w.markdown(periodEntries)
                state.exporting = true
              } catch { state.message = error.localizedDescription }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            PrintExport(rows: periodEntries)
          }
          HaruButton("New entry", systemImage: "square.and.pencil") {
            write(state.selectedDay)
          }
          .buttonStyle(.borderedProminent)
          .controlSize(.small)
        }

        if displayEntries.isEmpty {
          Text(hasFilter ? "No entries match the selected filters." : "No entries on this day.")
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.vertical, 8)
        } else {
          LazyVStack(spacing: 8) {
            ForEach(displayEntries) { entry in
              Button {
                open(entry)
              } label: {
                let isSelected = w.selected == entry.id
                EntryPreview(w: w, entry: entry)
                  .padding(10)
                  .background(
                    isSelected ? AnyShapeStyle(Kind.journal.tint.opacity(0.12)) : AnyShapeStyle(Paper(sidebar: true)),
                    in: .rect(cornerRadius: 10)
                  )
                  .overlay(
                    RoundedRectangle(cornerRadius: 10)
                      .stroke(
                        isSelected ? Kind.journal.tint.opacity(0.5) : HaruColors.primaryTone(opacity: 0.07),
                        lineWidth: 1)
                  )
              }
              .buttonStyle(.plain)
              .haruTooltip(String(localized: "Open entry"))
            }
          }
        }
      }
    }

    // MARK: Helpers

    private func shift(_ delta: Int) {
      if let next = calendar.date(byAdding: state.period.component, value: delta, to: state.focusDate) {
        state.focusDate = next
        state.selectedDay = next
      }
    }

    private func loadReport(resetFilters: Bool) {
      if resetFilters {
        state.moodFilter = ""
        state.activityFilter = ""
        state.placeFilter = ""
      }
      guard let span = calendar.dateInterval(of: state.period.component, for: state.focusDate) else { return }
      let length = calendar.dateComponents([.day], from: span.start, to: span.end).day ?? 0
      let days = (0...length).compactMap { calendar.date(byAdding: .day, value: $0, to: span.start) }
      do {
        state.report = try JournalReport.load(
          boundaries: days,
          journal: w.journalID,
          mood: state.moodFilter,
          activity: state.activityFilter,
          place: state.placeFilter
        )
        state.edges = days
        state.message = nil
      } catch {
        state.report = JournalReport()
        state.message = error.localizedDescription
      }
    }
  }
#endif

#if JOURNAL
  import Combine
  import Foundation
  import UniformTypeIdentifiers
  #if os(macOS)
    import AppKit
  #else
    import UIKit
  #endif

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

  // MARK: - Two-Line Preview Helper

  // Retain a character after the second line break so text still truncates
  // at line two. Avoid shaping every later paragraph of a long entry.
  func twoLinePreview(_ text: String) -> String {
    guard let first = text.firstIndex(where: \.isNewline),
      let second = text[text.index(after: first)...].firstIndex(where: \.isNewline)
    else { return text }
    let next = text.index(after: second)
    return next == text.endIndex ? text : String(text[...next])
  }

  // MARK: - Calendar Period

  private enum CalendarPeriod: Int, CaseIterable {
    case week = 0
    case month = 1
    case year = 2

    var title: String {
      switch self {
      case .week: "Week"
      case .month: "Month"
      case .year: "Year"
      }
    }

    init?(rawTitle: String) {
      switch rawTitle {
      case "Week": self = .week
      case "Month": self = .month
      case "Year": self = .year
      default: return nil
      }
    }

    var component: Calendar.Component {
      switch self {
      case .week: .weekOfYear
      case .month: .month
      case .year: .year
      }
    }
  }

  // MARK: - EntryPreview (Timeline & Calendar Row)

  #if os(macOS)
    private final class ReviewFlippedView: NSView {
      override var isFlipped: Bool { true }
      var fill: NSColor = .clear { didSet { needsDisplay = true } }
      var cornerRadius: CGFloat = 0 { didSet { needsDisplay = true } }
      var borderColor: NSColor? { didSet { needsDisplay = true } }
      override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(
          roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
          xRadius: cornerRadius,
          yRadius: cornerRadius
        )
        if fill != .clear {
          fill.setFill()
          path.fill()
        }
        if let borderColor {
          borderColor.setStroke()
          path.lineWidth = 1
          path.stroke()
        }
      }
    }

    private final class ReviewTapButton: NSButton {
      var onTap: (() -> Void)?
      var fillColor: NSColor = .clear { didSet { needsDisplay = true } }
      var strokeColor: NSColor? { didSet { needsDisplay = true } }
      var radius: CGFloat = 10 { didSet { needsDisplay = true } }

      override var isFlipped: Bool { true }

      init(onTap: @escaping () -> Void) {
        self.onTap = onTap
        super.init(frame: .zero)
        isBordered = false
        title = ""
        target = self
        action = #selector(pressed)
      }

      required init?(coder: NSCoder) { nil }

      @objc private func pressed() { onTap?() }

      override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        if fillColor != .clear {
          fillColor.setFill()
          path.fill()
        }
        if let strokeColor {
          strokeColor.setStroke()
          path.lineWidth = 1
          path.stroke()
        }
        super.draw(dirtyRect)
      }
    }

    @MainActor final class EntryPreview: NSView {
      private let weekdayLabel = NSTextField(labelWithString: "")
      private let dayLabel = NSTextField(labelWithString: "")
      private let titleLabel = NSTextField(labelWithString: "")
      private let timeLabel = NSTextField(labelWithString: "")
      private let previewLabel = NSTextField(wrappingLabelWithString: "")
      private let metaLabel = NSTextField(labelWithString: "")
      private let thumbView = NSImageView()
      private var thumbTask: Task<Void, Never>?
      private var hasPreview = false
      private var hasMeta = false
      private var hasThumb = false

      override var isFlipped: Bool { true }

      init(w: Diary, entry: Entry) {
        super.init(frame: .zero)
        let isToday = Calendar.current.isDateInToday(entry.date)
        let dateTint = isToday ? Kind.journal.tint : HaruColors.textSecondary

        weekdayLabel.stringValue = entry.date.formatted(.dateTime.weekday(.abbreviated))
        weekdayLabel.font = .systemFont(ofSize: 10, weight: .semibold)
        weekdayLabel.textColor = dateTint
        weekdayLabel.alignment = .center

        dayLabel.stringValue = entry.date.formatted(.dateTime.day())
        dayLabel.font = .monospacedDigitSystemFont(ofSize: 17, weight: .bold)
        dayLabel.textColor = dateTint
        dayLabel.alignment = .center

        titleLabel.stringValue = entry.name
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = HaruColors.textPrimary
        titleLabel.lineBreakMode = .byTruncatingTail

        timeLabel.stringValue = entry.date.formatted(date: .omitted, time: .shortened)
        timeLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        timeLabel.textColor = HaruColors.textSecondary
        timeLabel.alignment = .right

        let excerptText: String
        if let excerpt = w.excerpt(entry.id) {
          excerptText = String(excerpt.characters)
        } else {
          let preview = entry.cleanPreview(matching: w.query)
          excerptText = preview.isEmpty ? "" : twoLinePreview(preview)
        }
        hasPreview = !excerptText.isEmpty
        previewLabel.stringValue = excerptText
        previewLabel.font = .systemFont(ofSize: 12.5)
        previewLabel.textColor = HaruColors.textSecondary
        previewLabel.maximumNumberOfLines = 2
        previewLabel.lineBreakMode = .byTruncatingTail
        previewLabel.isHidden = !hasPreview

        let moods = entry.resolvedMoods
        let place = entry.primaryPlaceLabel
        var parts: [String] = moods.prefix(2).map(\.mood)
        if moods.count > 2 { parts.append("+\(moods.count - 2)") }
        if let place, !place.isEmpty { parts.append("📍 \(place)") }
        hasMeta = !parts.isEmpty
        metaLabel.stringValue = parts.joined(separator: "  ·  ")
        metaLabel.font = .systemFont(ofSize: 11, weight: .medium)
        metaLabel.textColor = moods.isEmpty ? HaruColors.textSecondary : Kind.journal.tint
        metaLabel.lineBreakMode = .byTruncatingTail
        metaLabel.isHidden = !hasMeta

        if let imageKey = entry.orderedAttachments.first(where: { $0.kind == .image })?.key {
          hasThumb = true
          thumbView.wantsLayer = true
          thumbView.layer?.cornerRadius = 7
          thumbView.layer?.masksToBounds = true
          thumbView.layer?.backgroundColor = HaruColors.primaryTone(opacity: 0.06).cgColor
          thumbView.imageScaling = .scaleProportionallyUpOrDown
          let scale = NSScreen.main?.backingScaleFactor ?? 2
          thumbTask = Task { @MainActor [weak thumbView] in
            let image = await EntryThumbnail.load(imageKey, id: entry.id, from: w, scale: scale)
            guard !Task.isCancelled, let image, let thumbView else { return }
            thumbView.image = NSImage(cgImage: image, size: NSSize(width: 44, height: 44))
          }
        } else {
          thumbView.isHidden = true
        }

        for sub in [weekdayLabel, dayLabel, titleLabel, timeLabel, previewLabel, metaLabel, thumbView] {
          addSubview(sub)
        }
      }

      required init?(coder: NSCoder) { nil }

      deinit {
        thumbTask?.cancel()
      }

      override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { thumbTask?.cancel() }
        super.viewWillMove(toWindow: newWindow)
      }

      var preferredHeight: CGFloat {
        var h: CGFloat = 20
        if hasPreview { h += 34 }
        if hasMeta { h += 18 }
        return max(48, h)
      }

      override func layout() {
        super.layout()
        let w = bounds.width
        weekdayLabel.frame = CGRect(x: 0, y: 2, width: 34, height: 13)
        dayLabel.frame = CGRect(x: 0, y: 15, width: 34, height: 22)

        let thumbReserve: CGFloat = hasThumb ? 56 : 0
        let contentX: CGFloat = 46
        let contentW = max(0, w - contentX - thumbReserve)

        timeLabel.frame = CGRect(x: contentX + max(0, contentW - 58), y: 2, width: 58, height: 15)
        titleLabel.frame = CGRect(x: contentX, y: 0, width: max(0, contentW - 64), height: 18)

        var y: CGFloat = 21
        if hasPreview {
          previewLabel.frame = CGRect(x: contentX, y: y, width: contentW, height: 32)
          y += 34
        }
        if hasMeta {
          metaLabel.frame = CGRect(x: contentX, y: y, width: contentW, height: 16)
        }
        if hasThumb {
          thumbView.frame = CGRect(x: w - 44, y: 2, width: 44, height: 44)
        }
      }
    }
  #else
    @MainActor final class EntryPreview: UIView {
      private var thumbTask: Task<Void, Never>?

      init(w: Diary, entry: Entry) {
        super.init(frame: .zero)
        let row = UIStackView()
        row.axis = .horizontal
        row.alignment = .top
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
          row.topAnchor.constraint(equalTo: topAnchor),
          row.leadingAnchor.constraint(equalTo: leadingAnchor),
          row.trailingAnchor.constraint(equalTo: trailingAnchor),
          row.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        let isToday = Calendar.current.isDateInToday(entry.date)
        let dateTint = isToday ? Kind.journal.tint : HaruColors.textSecondary

        let dateCol = UIStackView()
        dateCol.axis = .vertical
        dateCol.alignment = .center
        dateCol.spacing = 2
        dateCol.translatesAutoresizingMaskIntoConstraints = false
        dateCol.widthAnchor.constraint(greaterThanOrEqualToConstant: 34).isActive = true

        let wd = UILabel()
        wd.text = entry.date.formatted(.dateTime.weekday(.abbreviated))
        wd.font = .preferredFont(forTextStyle: .caption2)
        wd.textColor = dateTint
        let day = UILabel()
        day.text = entry.date.formatted(.dateTime.day())
        day.font = .monospacedDigitSystemFont(ofSize: 19, weight: .bold)
        day.textColor = dateTint
        dateCol.addArrangedSubview(wd)
        dateCol.addArrangedSubview(day)
        row.addArrangedSubview(dateCol)

        let bodyCol = UIStackView()
        bodyCol.axis = .vertical
        bodyCol.spacing = 4

        let headerRow = UIStackView()
        headerRow.axis = .horizontal
        headerRow.spacing = 6
        let title = UILabel()
        title.text = entry.name
        title.font = .preferredFont(forTextStyle: .callout)
        title.textColor = HaruColors.textPrimary
        title.numberOfLines = 1
        let time = UILabel()
        time.text = entry.date.formatted(date: .omitted, time: .shortened)
        time.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        time.textColor = HaruColors.textSecondary
        time.setContentHuggingPriority(.required, for: .horizontal)
        headerRow.addArrangedSubview(title)
        headerRow.addArrangedSubview(time)
        bodyCol.addArrangedSubview(headerRow)

        let excerptText: String
        if let excerpt = w.excerpt(entry.id) {
          excerptText = String(excerpt.characters)
        } else {
          let preview = entry.cleanPreview(matching: w.query)
          excerptText = preview.isEmpty ? "" : twoLinePreview(preview)
        }
        if !excerptText.isEmpty {
          let body = UILabel()
          body.text = excerptText
          body.font = .preferredFont(forTextStyle: .callout)
          body.textColor = HaruColors.textSecondary
          body.numberOfLines = 2
          bodyCol.addArrangedSubview(body)
        }

        let moods = entry.resolvedMoods
        let place = entry.primaryPlaceLabel
        if !moods.isEmpty || (place?.isEmpty == false) {
          let metaRow = UIStackView()
          metaRow.axis = .horizontal
          metaRow.spacing = 6
          metaRow.alignment = .center
          for obs in moods.prefix(2) {
            let chip = UILabel()
            chip.text = "  \(obs.mood)  "
            chip.font = .preferredFont(forTextStyle: .caption2)
            chip.textColor = Kind.journal.tint
            chip.backgroundColor = Kind.journal.tint.withAlphaComponent(0.12)
            chip.layer.cornerRadius = 8
            chip.clipsToBounds = true
            metaRow.addArrangedSubview(chip)
          }
          if moods.count > 2 {
            let more = UILabel()
            more.text = "+\(moods.count - 2)"
            more.font = .preferredFont(forTextStyle: .caption2)
            more.textColor = HaruColors.textSecondary
            metaRow.addArrangedSubview(more)
          }
          if let place, !place.isEmpty {
            let placeLbl = UILabel()
            placeLbl.text = "📍 \(place)"
            placeLbl.font = .preferredFont(forTextStyle: .caption2)
            placeLbl.textColor = HaruColors.textSecondary
            placeLbl.lineBreakMode = .byTruncatingTail
            metaRow.addArrangedSubview(placeLbl)
          }
          metaRow.addArrangedSubview(UIView())
          bodyCol.addArrangedSubview(metaRow)
        }

        row.addArrangedSubview(bodyCol)

        if let imageKey = entry.orderedAttachments.first(where: { $0.kind == .image })?.key {
          let thumb = UIImageView()
          thumb.contentMode = .scaleAspectFill
          thumb.clipsToBounds = true
          thumb.layer.cornerRadius = 7
          thumb.backgroundColor = HaruColors.primaryTone(opacity: 0.06)
          thumb.translatesAutoresizingMaskIntoConstraints = false
          NSLayoutConstraint.activate([
            thumb.widthAnchor.constraint(equalToConstant: 44),
            thumb.heightAnchor.constraint(equalToConstant: 44),
          ])
          thumbTask = Task { @MainActor [weak thumb] in
            let image = await EntryThumbnail.load(imageKey, id: entry.id, from: w, scale: 2)
            guard !Task.isCancelled, let image, let thumb else { return }
            thumb.image = UIImage(cgImage: image)
          }
          row.addArrangedSubview(thumb)
        }
      }

      required init?(coder: NSCoder) { nil }

      deinit {
        thumbTask?.cancel()
      }

      override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { thumbTask?.cancel() }
      }
    }
  #endif

  // MARK: - JournalCalendar (Week / Month / Year + Integrated Insights)

  #if os(macOS)
    @MainActor final class JournalCalendar: NSView {
      private let w: Diary
      private let open: (Entry) -> Void
      private let write: (Date) -> Void
      private let calendar = Calendar.current

      private var period: CalendarPeriod = .month
      private var focusDate = Date()
      private var selectedDay = Date()
      private var report = JournalReport()
      private var moodFilter = ""
      private var activityFilter = ""
      private var placeFilter = ""
      private var exporting = false
      private var message: String?
      private var loadedKey: String?
      private var cancellables = Set<AnyCancellable>()

      private let scrollView = NSScrollView()
      private let docView = ReviewFlippedView()
      private var lastLayoutWidth: CGFloat = 0

      override var isFlipped: Bool { true }

      init(w: Diary, open: @escaping (Entry) -> Void, write: @escaping (Date) -> Void) {
        self.w = w
        self.open = open
        self.write = write
        super.init(frame: .zero)

        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.documentView = docView
        addSubview(scrollView)

        restoreCalendar()

        w.objectWillChange
          .receive(on: DispatchQueue.main)
          .sink { [weak self] _ in
            guard let self else { return }
            if self.loadedKey != self.w.viewKey {
              self.rememberCalendar()
              self.restoreCalendar()
            } else {
              self.loadReport(resetFilters: false)
              self.rebuild()
            }
          }
          .store(in: &cancellables)
      }

      required init?(coder: NSCoder) { nil }

      override func viewWillMove(toSuperview newSuperview: NSView?) {
        super.viewWillMove(toSuperview: newSuperview)
        if newSuperview == nil { rememberCalendar() }
      }

      override func draw(_ dirtyRect: NSRect) {
        HaruColors.surfaceBase.setFill()
        dirtyRect.fill()
      }

      override func layout() {
        super.layout()
        scrollView.frame = bounds
        let width = scrollView.contentSize.width
        if abs(width - lastLayoutWidth) > 1 {
          lastLayoutWidth = width
          rebuild()
        }
      }

      private func rememberCalendar() {
        guard let key = loadedKey else { return }
        w.calendarPositions[key] = (focusDate, selectedDay, period.title)
      }

      private func restoreCalendar() {
        loadedKey = w.viewKey
        let prior = w.calendarPositions[w.viewKey]
        focusDate = prior?.focus ?? w.displayedDay
        selectedDay = prior?.day ?? w.displayedDay
        period = prior.flatMap { CalendarPeriod(rawTitle: $0.period) } ?? .month
        loadReport(resetFilters: true)
        rebuild()
      }

      private func shift(_ delta: Int) {
        if let next = calendar.date(byAdding: period.component, value: delta, to: focusDate) {
          focusDate = next
          selectedDay = next
          loadReport(resetFilters: false)
          rebuild()
        }
      }

      private func loadReport(resetFilters: Bool) {
        if resetFilters {
          moodFilter = ""
          activityFilter = ""
          placeFilter = ""
        }
        guard let span = calendar.dateInterval(of: period.component, for: focusDate) else { return }
        let length = calendar.dateComponents([.day], from: span.start, to: span.end).day ?? 0
        let days = (0...length).compactMap { calendar.date(byAdding: .day, value: $0, to: span.start) }
        do {
          report = try JournalReport.load(
            boundaries: days,
            journal: w.journalID,
            mood: moodFilter,
            activity: activityFilter,
            place: placeFilter
          )
          message = nil
        } catch {
          report = JournalReport()
          message = error.localizedDescription
        }
      }

      private var periodTitle: String {
        switch period {
        case .week:
          if let span = calendar.dateInterval(of: .weekOfYear, for: focusDate),
            let end = calendar.date(byAdding: .day, value: -1, to: span.end)
          {
            return "\(span.start.formatted(.dateTime.month(.abbreviated).day())) – \(end.formatted(.dateTime.month(.abbreviated).day().year()))"
          }
          return focusDate.formatted(.dateTime.month(.wide).year())
        case .month:
          return focusDate.formatted(.dateTime.month(.wide).year())
        case .year:
          return focusDate.formatted(.dateTime.year())
        }
      }

      @objc private func segmentChanged(_ sender: NSSegmentedControl) {
        guard let next = CalendarPeriod(rawValue: sender.selectedSegment) else { return }
        period = next
        loadReport(resetFilters: true)
        rebuild()
      }

      private func rebuild() {
        docView.subviews.forEach { $0.removeFromSuperview() }
        let totalW = max(320, scrollView.contentSize.width)
        let pad: CGFloat = 20
        let contentW = min(960, max(280, totalW - pad * 2))
        let x0 = floor((totalW - contentW) / 2)
        var y = pad

        // Snapshot entries for current span + selected day
        let span = calendar.dateInterval(of: period.component, for: focusDate)
        let selectedSpan = calendar.dateInterval(of: .day, for: selectedDay)
        let scoped = w.scopedEntries.filter { entry in
          (span.map { entry.date >= $0.start && entry.date < $0.end } ?? true)
            || (selectedSpan.map { entry.date >= $0.start && entry.date < $0.end } ?? false)
        }
        let entriesByDay = Dictionary(grouping: scoped) { calendar.startOfDay(for: $0.date) }

        // 1. Header Bar
        let titleLbl = NSTextField(labelWithString: periodTitle)
        titleLbl.font = .systemFont(ofSize: 18, weight: .bold)
        titleLbl.textColor = HaruColors.textPrimary
        titleLbl.frame = CGRect(x: x0, y: y, width: contentW - 160, height: 24)
        docView.addSubview(titleLbl)

        let subLbl = NSTextField(labelWithString: w.journalID.map { w.catalog.label($0) } ?? "All journals")
        subLbl.font = .systemFont(ofSize: 11.5)
        subLbl.textColor = HaruColors.textSecondary
        subLbl.frame = CGRect(x: x0, y: y + 24, width: contentW - 160, height: 15)
        docView.addSubview(subLbl)

        let prevBtn = ReviewTapButton { [weak self] in self?.shift(-1) }
        prevBtn.image = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: nil)
        prevBtn.contentTintColor = HaruColors.textPrimary
        prevBtn.fillColor = HaruColors.surfaceSecondary
        prevBtn.radius = 6
        prevBtn.toolTip = String(localized: "Previous \(period.title.lowercased())")
        prevBtn.frame = CGRect(x: x0 + contentW - 122, y: y + 6, width: 26, height: 24)
        docView.addSubview(prevBtn)

        let todayBtn = ReviewTapButton { [weak self] in
          guard let self else { return }
          let now = Date()
          self.focusDate = now
          self.selectedDay = now
          self.loadReport(resetFilters: false)
          self.rebuild()
        }
        todayBtn.title = String(localized: "Today")
        todayBtn.font = .systemFont(ofSize: 12, weight: .medium)
        todayBtn.contentTintColor = HaruColors.textPrimary
        todayBtn.fillColor = HaruColors.surfaceSecondary
        todayBtn.radius = 6
        todayBtn.frame = CGRect(x: x0 + contentW - 92, y: y + 6, width: 60, height: 24)
        docView.addSubview(todayBtn)

        let nextBtn = ReviewTapButton { [weak self] in self?.shift(1) }
        nextBtn.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)
        nextBtn.contentTintColor = HaruColors.textPrimary
        nextBtn.fillColor = HaruColors.surfaceSecondary
        nextBtn.radius = 6
        nextBtn.toolTip = String(localized: "Next \(period.title.lowercased())")
        nextBtn.frame = CGRect(x: x0 + contentW - 28, y: y + 6, width: 26, height: 24)
        docView.addSubview(nextBtn)

        y += 48

        let seg = NSSegmentedControl(
          labels: CalendarPeriod.allCases.map(\.title),
          trackingMode: .selectOne,
          target: self,
          action: #selector(segmentChanged(_:))
        )
        seg.selectedSegment = period.rawValue
        seg.frame = CGRect(x: x0, y: y, width: contentW, height: 26)
        docView.addSubview(seg)
        y += 42

        // 2. Period Grid
        switch period {
        case .week:
          y = buildWeekGrid(entriesByDay: entriesByDay, x: x0, y: y, width: contentW)
        case .month:
          y = buildMonthGrid(entriesByDay: entriesByDay, x: x0, y: y, width: contentW)
        case .year:
          y = buildYearGrid(entriesByDay: entriesByDay, x: x0, y: y, width: contentW)
        }
        y += 20

        // 3. Insights Section
        y = buildInsightsSection(x: x0, y: y, width: contentW)
        y += 20

        // 4. Entries Section
        y = buildEntriesSection(entriesByDay: entriesByDay, x: x0, y: y, width: contentW)

        docView.frame = CGRect(x: 0, y: 0, width: totalW, height: max(scrollView.contentSize.height, y + pad))
      }

      private func buildWeekGrid(entriesByDay: [Date: [Entry]], x: CGFloat, y: CGFloat, width: CGFloat) -> CGFloat {
        let start = calendar.dateInterval(of: .weekOfYear, for: focusDate)?.start ?? focusDate
        let days = (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
        let gap: CGFloat = 8
        let cardW = floor((width - gap * 6) / 7)
        let cardH: CGFloat = 118

        for (i, day) in days.enumerated() {
          let dayKey = calendar.startOfDay(for: day)
          let dayEntries = entriesByDay[dayKey] ?? []
          let selected = calendar.isDate(day, inSameDayAs: selectedDay)
          let isToday = calendar.isDateInToday(day)
          let distinctMoods = Array(dayEntries.flatMap(\.resolvedMoods))

          let card = ReviewTapButton { [weak self] in
            self?.selectedDay = day
            self?.rebuild()
          }
          card.fillColor = selected ? Kind.journal.stamp : HaruColors.surfaceSidebar
          card.strokeColor = isToday && !selected
            ? Kind.journal.tint.withAlphaComponent(0.55)
            : HaruColors.primaryTone(opacity: 0.08)
          card.radius = 12
          card.toolTip = day.formatted(date: .complete, time: .omitted)
          card.setAccessibilityLabel(day.formatted(date: .complete, time: .omitted))
          card.setAccessibilityValue(String(localized: "\(dayEntries.count) entries"))
          card.frame = CGRect(x: x + CGFloat(i) * (cardW + gap), y: y, width: cardW, height: cardH)

          let wd = NSTextField(labelWithString: day.formatted(.dateTime.weekday(.abbreviated)))
          wd.font = .systemFont(ofSize: 11, weight: .semibold)
          wd.textColor = selected ? HaruColors.onDarkSurfaceStrongText : HaruColors.textSecondary
          wd.frame = CGRect(x: 8, y: 8, width: cardW - 36, height: 14)
          card.addSubview(wd)

          let num = NSTextField(labelWithString: day.formatted(.dateTime.day()))
          num.font = .monospacedDigitSystemFont(ofSize: 14, weight: .bold)
          num.textColor = selected ? HaruColors.onPrimaryAction : (isToday ? Kind.journal.tint : HaruColors.textPrimary)
          num.alignment = .right
          num.frame = CGRect(x: cardW - 32, y: 6, width: 24, height: 18)
          card.addSubview(num)

          let countLbl = NSTextField(
            labelWithString: dayEntries.isEmpty ? "—" : (dayEntries.count == 1 ? "1 entry" : "\(dayEntries.count) entries")
          )
          countLbl.font = .systemFont(ofSize: 10.5, weight: dayEntries.isEmpty ? .regular : .medium)
          countLbl.textColor = dayEntries.isEmpty
            ? (selected ? HaruColors.onDarkSurfaceSubtleText : HaruColors.textSecondary)
            : (selected ? HaruColors.onDarkSurfaceFullText : Kind.journal.tint)
          countLbl.frame = CGRect(x: 8, y: 28, width: cardW - 16, height: 14)
          card.addSubview(countLbl)

          var my: CGFloat = 46
          for obs in distinctMoods.prefix(3) {
            let chip = NSTextField(labelWithString: " \(obs.mood) ")
            chip.font = .systemFont(ofSize: 10)
            chip.textColor = selected ? HaruColors.onPrimaryAction : Kind.journal.tint
            chip.wantsLayer = true
            chip.layer?.backgroundColor = (selected
              ? HaruColors.onDarkSurface.withAlphaComponent(0.22)
              : Kind.journal.tint.withAlphaComponent(0.12)).cgColor
            chip.layer?.cornerRadius = 6
            chip.lineBreakMode = .byTruncatingTail
            chip.frame = CGRect(x: 8, y: my, width: max(20, cardW - 16), height: 15)
            card.addSubview(chip)
            my += 18
          }
          if distinctMoods.count > 3 {
            let more = NSTextField(labelWithString: "+\(distinctMoods.count - 3) more")
            more.font = .systemFont(ofSize: 9.5)
            more.textColor = selected ? HaruColors.onDarkSurfaceMuted : HaruColors.textSecondary
            more.frame = CGRect(x: 8, y: my, width: cardW - 16, height: 13)
            card.addSubview(more)
          }

          docView.addSubview(card)
        }
        return y + cardH
      }

      private func buildMonthGrid(entriesByDay: [Date: [Entry]], x: CGFloat, y: CGFloat, width: CGFloat) -> CGFloat {
        let monthStart = calendar.dateInterval(of: .month, for: focusDate)?.start ?? focusDate
        let leading = (calendar.component(.weekday, from: monthStart) - calendar.firstWeekday + 7) % 7
        let count = calendar.range(of: .day, in: .month, for: focusDate)?.count ?? 0
        let monthDays = (0..<count).compactMap { calendar.date(byAdding: .day, value: $0, to: monthStart) }

        let pad: CGFloat = 14
        let inner = width - pad * 2
        let gapX: CGFloat = 4
        let gapY: CGFloat = 6
        let cellW = floor((inner - gapX * 6) / 7)
        let cellH: CGFloat = 54
        let totalCells = leading + monthDays.count
        let rows = (totalCells + 6) / 7
        let containerH = pad * 2 + 22 + CGFloat(rows) * cellH + CGFloat(max(0, rows - 1)) * gapY

        let container = ReviewFlippedView()
        container.fill = HaruColors.surfaceSidebar
        container.cornerRadius = 14
        container.borderColor = HaruColors.primaryTone(opacity: 0.08)
        container.frame = CGRect(x: x, y: y, width: width, height: containerH)
        docView.addSubview(container)

        for i in 0..<7 {
          let symbol = calendar.shortStandaloneWeekdaySymbols[(calendar.firstWeekday - 1 + i) % 7]
          let lbl = NSTextField(labelWithString: symbol)
          lbl.font = .systemFont(ofSize: 11, weight: .semibold)
          lbl.textColor = HaruColors.textSecondary
          lbl.alignment = .center
          lbl.frame = CGRect(x: pad + CGFloat(i) * (cellW + gapX), y: pad, width: cellW, height: 16)
          container.addSubview(lbl)
        }

        let gridTop = pad + 22
        for (index, day) in monthDays.enumerated() {
          let slot = leading + index
          let col = slot % 7
          let row = slot / 7
          let dayKey = calendar.startOfDay(for: day)
          let dayEntries = entriesByDay[dayKey] ?? []
          let n = dayEntries.count
          let selected = calendar.isDate(day, inSameDayAs: selectedDay)
          let isToday = calendar.isDateInToday(day)
          let moods = dayEntries.flatMap(\.resolvedMoods)

          let btn = ReviewTapButton { [weak self] in
            self?.selectedDay = day
            self?.rebuild()
          }
          btn.radius = 10
          btn.fillColor = selected
            ? Kind.journal.stamp
            : (n > 0 ? Kind.journal.tint.withAlphaComponent(min(0.22, 0.06 + Double(n) * 0.04)) : .clear)
          btn.strokeColor = isToday && !selected
            ? Kind.journal.tint.withAlphaComponent(0.55)
            : HaruColors.primaryTone(opacity: 0.05)
          btn.toolTip = day.formatted(date: .complete, time: .omitted)
          btn.setAccessibilityLabel(day.formatted(date: .complete, time: .omitted))
          btn.setAccessibilityValue("\(n) entries")
          btn.frame = CGRect(
            x: pad + CGFloat(col) * (cellW + gapX),
            y: gridTop + CGFloat(row) * (cellH + gapY),
            width: cellW,
            height: cellH
          )

          let num = NSTextField(labelWithString: day.formatted(.dateTime.day()))
          num.font = .monospacedDigitSystemFont(ofSize: 13.5, weight: (selected || isToday || n > 0) ? .semibold : .regular)
          num.textColor = selected ? HaruColors.onPrimaryAction : (isToday ? Kind.journal.tint : HaruColors.textPrimary)
          num.alignment = .center
          num.frame = CGRect(x: 2, y: 5, width: cellW - 4, height: 18)
          btn.addSubview(num)

          let dotCount = min(n, 3)
          if dotCount > 0 {
            let dotSize: CGFloat = 4.5
            let dotGap: CGFloat = 3
            let totalDotsW = CGFloat(dotCount) * dotSize + CGFloat(dotCount - 1) * dotGap
            let startX = floor((cellW - totalDotsW) / 2)
            for d in 0..<dotCount {
              let dot = NSView(frame: CGRect(x: startX + CGFloat(d) * (dotSize + dotGap), y: 26, width: dotSize, height: dotSize))
              dot.wantsLayer = true
              dot.layer?.cornerRadius = dotSize / 2
              dot.layer?.backgroundColor = (selected ? HaruColors.onPrimaryAction : Kind.journal.tint).cgColor
              btn.addSubview(dot)
            }
          }

          if let firstMood = moods.first {
            let moodLbl = NSTextField(
              labelWithString: moods.count > 1 ? "\(firstMood.mood) +\(moods.count - 1)" : firstMood.mood
            )
            moodLbl.font = .systemFont(ofSize: 9.5)
            moodLbl.textColor = selected ? HaruColors.onDarkSurfaceFullText : HaruColors.textSecondary
            moodLbl.alignment = .center
            moodLbl.lineBreakMode = .byTruncatingTail
            moodLbl.frame = CGRect(x: 4, y: 35, width: cellW - 8, height: 14)
            btn.addSubview(moodLbl)
          }

          container.addSubview(btn)
        }

        return y + containerH
      }

      private func buildYearGrid(entriesByDay: [Date: [Entry]], x: CGFloat, y: CGFloat, width: CGFloat) -> CGFloat {
        let yearStart = calendar.dateInterval(of: .year, for: focusDate)?.start ?? focusDate
        let months = (0..<12).compactMap { calendar.date(byAdding: .month, value: $0, to: yearStart) }
        let gap: CGFloat = 12
        let cols = max(1, Int(floor((width + gap) / (195 + gap))))
        let cardW = floor((width - gap * CGFloat(cols - 1)) / CGFloat(cols))
        let cardH: CGFloat = 124

        for (idx, monthDate) in months.enumerated() {
          let col = idx % cols
          let row = idx / cols
          let monthDaysCount = calendar.range(of: .day, in: .month, for: monthDate)?.count ?? 0
          let monthStart = calendar.dateInterval(of: .month, for: monthDate)?.start ?? monthDate
          let monthLeading = (calendar.component(.weekday, from: monthStart) - calendar.firstWeekday + 7) % 7
          let daysInMonth = (0..<monthDaysCount).compactMap {
            calendar.date(byAdding: .day, value: $0, to: monthStart)
          }
          let totalEntries = daysInMonth.reduce(0) { $0 + (entriesByDay[calendar.startOfDay(for: $1)]?.count ?? 0) }

          let card = ReviewFlippedView()
          card.fill = HaruColors.surfaceSidebar
          card.cornerRadius = 12
          card.borderColor = HaruColors.primaryTone(opacity: 0.08)
          card.frame = CGRect(
            x: x + CGFloat(col) * (cardW + gap),
            y: y + CGFloat(row) * (cardH + gap),
            width: cardW,
            height: cardH
          )

          let titleBtn = ReviewTapButton { [weak self] in
            self?.focusDate = monthStart
            self?.selectedDay = monthStart
            self?.period = .month
            self?.loadReport(resetFilters: true)
            self?.rebuild()
          }
          titleBtn.title = monthDate.formatted(.dateTime.month(.wide))
          titleBtn.font = .systemFont(ofSize: 13, weight: .semibold)
          titleBtn.contentTintColor = HaruColors.textPrimary
          titleBtn.alignment = .left
          titleBtn.frame = CGRect(x: 12, y: 8, width: cardW - 56, height: 18)
          card.addSubview(titleBtn)

          if totalEntries > 0 {
            let cnt = NSTextField(labelWithString: "\(totalEntries)")
            cnt.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            cnt.textColor = Kind.journal.tint
            cnt.alignment = .right
            cnt.frame = CGRect(x: cardW - 44, y: 10, width: 32, height: 15)
            card.addSubview(cnt)
          }

          let innerW = cardW - 24
          let cellGap: CGFloat = 2
          let sqW = floor((innerW - cellGap * 6) / 7)
          let sqH: CGFloat = 12
          for (dIdx, day) in daysInMonth.enumerated() {
            let slot = monthLeading + dIdx
            let c = slot % 7
            let r = slot / 7
            let n = entriesByDay[calendar.startOfDay(for: day)]?.count ?? 0
            let sq = ReviewTapButton { [weak self] in
              self?.selectedDay = day
              self?.focusDate = day
              self?.rebuild()
            }
            sq.radius = 2.5
            sq.fillColor = n == 0
              ? HaruColors.secondaryTone(opacity: 0.11)
              : Kind.journal.tint.withAlphaComponent(min(1.0, 0.35 + Double(n) * 0.2))
            sq.toolTip = "\(day.formatted(date: .abbreviated, time: .omitted)) · \(n) entries"
            sq.setAccessibilityLabel(day.formatted(date: .abbreviated, time: .omitted))
            sq.setAccessibilityValue(String(localized: "\(n) entries"))
            sq.frame = CGRect(
              x: 12 + CGFloat(c) * (sqW + cellGap),
              y: 34 + CGFloat(r) * (sqH + cellGap),
              width: sqW,
              height: sqH
            )
            card.addSubview(sq)
          }

          docView.addSubview(card)
        }

        let rows = (months.count + cols - 1) / cols
        return y + CGFloat(rows) * cardH + CGFloat(max(0, rows - 1)) * gap
      }

      private func buildInsightsSection(x: CGFloat, y: CGFloat, width: CGFloat) -> CGFloat {
        let pad: CGFloat = 16
        let inner = width - pad * 2
        let container = ReviewFlippedView()
        container.fill = HaruColors.surfaceSidebar
        container.cornerRadius = 14
        container.borderColor = HaruColors.primaryTone(opacity: 0.08)
        docView.addSubview(container)

        var cy = pad
        let title = NSTextField(labelWithString: "\(period.title) insights")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.textColor = HaruColors.textPrimary
        title.frame = CGRect(x: pad, y: cy, width: inner - 90, height: 20)
        container.addSubview(title)

        if !moodFilter.isEmpty || !activityFilter.isEmpty || !placeFilter.isEmpty {
          let clearBtn = ReviewTapButton { [weak self] in
            guard let self else { return }
            self.moodFilter = ""
            self.activityFilter = ""
            self.placeFilter = ""
            self.loadReport(resetFilters: false)
            self.rebuild()
          }
          clearBtn.title = String(localized: "Clear filters")
          clearBtn.font = .systemFont(ofSize: 11.5, weight: .medium)
          clearBtn.contentTintColor = Kind.journal.tint
          clearBtn.alignment = .right
          clearBtn.frame = CGRect(x: width - pad - 88, y: cy, width: 88, height: 20)
          container.addSubview(clearBtn)
        }
        cy += 30

        // 3 stat cards
        let stats: [(String, String)] = [
          ("Entries", "\(report.ids.count)"),
          ("Active days", "\(report.days)"),
          ("Words", report.words.formatted()),
        ]
        let statGap: CGFloat = 10
        let statW = floor((inner - statGap * 2) / 3)
        let statH: CGFloat = 56
        for (i, stat) in stats.enumerated() {
          let box = ReviewFlippedView()
          box.fill = HaruColors.surfaceBase
          box.cornerRadius = 10
          box.borderColor = HaruColors.primaryTone(opacity: 0.06)
          box.frame = CGRect(x: pad + CGFloat(i) * (statW + statGap), y: cy, width: statW, height: statH)

          let lbl = NSTextField(labelWithString: stat.0)
          lbl.font = .systemFont(ofSize: 11)
          lbl.textColor = HaruColors.textSecondary
          lbl.frame = CGRect(x: 10, y: 8, width: statW - 20, height: 14)
          box.addSubview(lbl)

          let val = NSTextField(labelWithString: stat.1)
          val.font = .monospacedDigitSystemFont(ofSize: 20, weight: .bold)
          val.textColor = HaruColors.textPrimary
          val.frame = CGRect(x: 10, y: 24, width: statW - 20, height: 24)
          box.addSubview(val)

          container.addSubview(box)
        }
        cy += statH + 14

        // Distribution chip rows
        if !report.moods.isEmpty {
          cy = addDistributionRow(
            in: container,
            title: "Emotions",
            counts: report.moods,
            activeKey: moodFilter,
            x: pad,
            y: cy,
            width: inner
          ) { [weak self] next in
            self?.moodFilter = next
            self?.loadReport(resetFilters: false)
            self?.rebuild()
          }
        }
        if !report.activities.isEmpty {
          cy = addDistributionRow(
            in: container,
            title: "Activities",
            counts: report.activities,
            activeKey: activityFilter,
            x: pad,
            y: cy,
            width: inner
          ) { [weak self] next in
            self?.activityFilter = next
            self?.loadReport(resetFilters: false)
            self?.rebuild()
          }
        }
        if !report.places.isEmpty {
          cy = addDistributionRow(
            in: container,
            title: "Places",
            counts: report.places,
            activeKey: placeFilter,
            x: pad,
            y: cy,
            width: inner
          ) { [weak self] next in
            self?.placeFilter = next
            self?.loadReport(resetFilters: false)
            self?.rebuild()
          }
        }

        if let message {
          let err = NSTextField(wrappingLabelWithString: message)
          err.font = .systemFont(ofSize: 11.5)
          err.textColor = HaruColors.validationError
          err.frame = CGRect(x: pad, y: cy, width: inner, height: 20)
          container.addSubview(err)
          cy += 24
        }

        let totalH = cy + pad
        container.frame = CGRect(x: x, y: y, width: width, height: totalH)
        return y + totalH
      }

      private func addDistributionRow(
        in container: NSView,
        title: String,
        counts: [String: Int],
        activeKey: String,
        x: CGFloat,
        y: CGFloat,
        width: CGFloat,
        onSelect: @escaping (String) -> Void
      ) -> CGFloat {
        let heading = NSTextField(labelWithString: title)
        heading.font = .systemFont(ofSize: 11, weight: .semibold)
        heading.textColor = HaruColors.textSecondary
        heading.frame = CGRect(x: x, y: y, width: width, height: 15)
        container.addSubview(heading)

        let sorted = counts.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
        let rowScroll = NSScrollView(frame: CGRect(x: x, y: y + 19, width: width, height: 28))
        rowScroll.drawsBackground = false
        rowScroll.hasHorizontalScroller = false
        let chipDoc = ReviewFlippedView()
        var cx: CGFloat = 0
        for (key, count) in sorted {
          let active = activeKey.caseInsensitiveCompare(key) == .orderedSame
          let label = "\(key) \(count)"
          let sz = (label as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11.5, weight: .medium)])
          let bw = ceil(sz.width) + 20
          let btn = ReviewTapButton { onSelect(active ? "" : key) }
          btn.title = label
          btn.font = .systemFont(ofSize: 11.5, weight: .medium)
          btn.contentTintColor = active ? HaruColors.onPrimaryAction : HaruColors.textPrimary
          btn.fillColor = active ? Kind.journal.stamp : HaruColors.primaryTone(opacity: 0.06)
          btn.radius = 12
          btn.toolTip = key
          btn.frame = CGRect(x: cx, y: 2, width: bw, height: 24)
          chipDoc.addSubview(btn)
          cx += bw + 6
        }
        chipDoc.frame = CGRect(x: 0, y: 0, width: max(width, cx), height: 28)
        rowScroll.documentView = chipDoc
        container.addSubview(rowScroll)
        return y + 54
      }

      private func buildEntriesSection(
        entriesByDay: [Date: [Entry]],
        x: CGFloat,
        y: CGFloat,
        width: CGFloat
      ) -> CGFloat {
        let hasFilter = !moodFilter.isEmpty || !activityFilter.isEmpty || !placeFilter.isEmpty
        let periodEntries = w.orderedItems(report.ids)
        let selectedDayEntries = entriesByDay[calendar.startOfDay(for: selectedDay)] ?? []
        let displayEntries = (period == .year || hasFilter) ? periodEntries : selectedDayEntries

        var cy = y
        let newW: CGFloat = 86
        let printW: CGFloat = 58
        let pdfW: CGFloat = 132
        let mdW: CGFloat = 122
        let controlsW = newW + (periodEntries.isEmpty ? 0 : printW + pdfW + mdW + 18)
        let headingText = (period == .year || hasFilter)
          ? "Entries (\(displayEntries.count))"
          : selectedDay.formatted(.dateTime.weekday(.wide).month(.wide).day())
        let heading = NSTextField(labelWithString: headingText)
        heading.font = .systemFont(ofSize: 15, weight: .semibold)
        heading.textColor = HaruColors.textPrimary
        heading.frame = CGRect(
          x: x, y: cy + 2, width: max(0, width - controlsW - 14), height: 20)
        docView.addSubview(heading)

        var rightX = x + width

        let newBtn = ReviewTapButton { [weak self] in
          guard let self else { return }
          self.write(self.selectedDay)
        }
        newBtn.title = String(localized: "New entry")
        newBtn.font = .systemFont(ofSize: 12, weight: .semibold)
        newBtn.contentTintColor = HaruColors.onPrimaryAction
        newBtn.fillColor = Kind.journal.stamp
        newBtn.radius = 6
        rightX -= newW
        newBtn.frame = CGRect(x: rightX, y: cy, width: newW, height: 24)
        docView.addSubview(newBtn)

        if !periodEntries.isEmpty {
          let printBtn = ReviewTapButton { [weak self] in
            do {
              try PrintDocument.printRows(periodEntries)
            } catch {
              self?.message = error.localizedDescription
              self?.rebuild()
            }
          }
          printBtn.title = String(localized: "Print…")
          printBtn.font = .systemFont(ofSize: 11.5, weight: .medium)
          printBtn.contentTintColor = HaruColors.textPrimary
          printBtn.fillColor = HaruColors.surfaceSecondary
          printBtn.radius = 6
          rightX -= printW + 6
          printBtn.frame = CGRect(x: rightX, y: cy, width: printW, height: 24)
          docView.addSubview(printBtn)

          let pdfBtn = ReviewTapButton { [weak self] in
            guard let self else { return }
            do {
              let doc = try PrintDocument(PrintDocument.pages(for: periodEntries))
              SettingsUI.exportData(
                from: self, data: doc.data, filename: "Haru Journal.pdf", type: .pdf
              ) { [weak self] result in
                if case .failure(let error) = result {
                  self?.message = error.localizedDescription
                  self?.rebuild()
                }
              }
            } catch {
              self.message = error.localizedDescription
              self.rebuild()
            }
          }
          pdfBtn.title = String(localized: "Export text PDF…")
          pdfBtn.font = .systemFont(ofSize: 11.5, weight: .medium)
          pdfBtn.contentTintColor = HaruColors.textPrimary
          pdfBtn.fillColor = HaruColors.surfaceSecondary
          pdfBtn.radius = 6
          rightX -= pdfW + 6
          pdfBtn.frame = CGRect(x: rightX, y: cy, width: pdfW, height: 24)
          docView.addSubview(pdfBtn)

          let mdBtn = ReviewTapButton { [weak self] in
            guard let self, !self.exporting else { return }
            self.exporting = true
            Task { @MainActor [weak self] in
              guard let self else { return }
              defer { self.exporting = false }
              do {
                _ = try await self.w.exportMarkdown(periodEntries, named: "Journal-\(self.period.title)")
              } catch {
                self.message = error.localizedDescription
                self.rebuild()
              }
            }
          }
          mdBtn.title = String(localized: "Export Markdown…")
          mdBtn.font = .systemFont(ofSize: 11.5, weight: .medium)
          mdBtn.contentTintColor = HaruColors.textPrimary
          mdBtn.fillColor = HaruColors.surfaceSecondary
          mdBtn.radius = 6
          rightX -= mdW + 6
          mdBtn.frame = CGRect(x: rightX, y: cy, width: mdW, height: 24)
          docView.addSubview(mdBtn)
        }

        cy += 34

        if displayEntries.isEmpty {
          let empty = NSTextField(
            labelWithString: hasFilter ? "No entries match the selected filters." : "No entries on this day."
          )
          empty.font = .systemFont(ofSize: 13)
          empty.textColor = HaruColors.textSecondary
          empty.frame = CGRect(x: x, y: cy + 4, width: width, height: 20)
          docView.addSubview(empty)
          return cy + 30
        }

        for entry in displayEntries {
          let isSelected = w.selected == entry.id
          let preview = EntryPreview(w: w, entry: entry)
          let rowH = preview.preferredHeight + 20
          let btn = ReviewTapButton { [weak self] in self?.open(entry) }
          btn.fillColor = isSelected ? Kind.journal.tint.withAlphaComponent(0.12) : HaruColors.surfaceSidebar
          btn.strokeColor = isSelected
            ? Kind.journal.tint.withAlphaComponent(0.5)
            : HaruColors.primaryTone(opacity: 0.07)
          btn.radius = 10
          btn.toolTip = String(localized: "Open entry")
          btn.frame = CGRect(x: x, y: cy, width: width, height: rowH)
          preview.frame = CGRect(x: 10, y: 10, width: max(0, width - 20), height: preview.preferredHeight)
          btn.addSubview(preview)
          docView.addSubview(btn)
          cy += rowH + 8
        }

        return cy
      }
    }
  #else
    @MainActor final class JournalCalendar: UIViewController {
      private let w: Diary
      private let open: (Entry) -> Void
      private let write: (Date) -> Void
      private let calendar = Calendar.current

      private var period: CalendarPeriod = .month
      private var focusDate = Date()
      private var selectedDay = Date()
      private var report = JournalReport()
      private var moodFilter = ""
      private var activityFilter = ""
      private var placeFilter = ""
      private var exporting = false
      private var message: String?
      private var loadedKey: String?
      private var needsRefresh = false
      private var isVisible = false
      private var cancellables = Set<AnyCancellable>()
      private var sections = [UIView]()

      private let scrollView = UIScrollView()
      private let stack = UIStackView()
      private let daySuggestions = DaySuggestions(day: Date())

      init(w: Diary, open: @escaping (Entry) -> Void, write: @escaping (Date) -> Void) {
        self.w = w
        self.open = open
        self.write = write
        super.init(nibName: nil, bundle: nil)
      }

      required init?(coder: NSCoder) { nil }

      override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = HaruColors.surfaceBase

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        NSLayoutConstraint.activate([
          scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
          scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
          scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
          scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        stack.axis = .vertical
        stack.spacing = 20
        stack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(stack)
        NSLayoutConstraint.activate([
          stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 16),
          stack.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: 16),
          stack.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -16),
          stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -24),
        ])

        daySuggestions.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(daySuggestions)
        restoreCalendar()

        w.objectWillChange
          .receive(on: DispatchQueue.main)
          .sink { [weak self] _ in
            guard let self else { return }
            if !self.isVisible || self.viewIfLoaded?.window == nil {
              self.needsRefresh = true
            } else {
              self.modelChanged()
            }
          }
          .store(in: &cancellables)
      }

      override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        isVisible = true
        if needsRefresh {
          needsRefresh = false
          modelChanged()
        }
        daySuggestions.resume()
      }

      override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        isVisible = false
        rememberCalendar()
        daySuggestions.cancelPending()
      }

      private func modelChanged() {
        if loadedKey != w.viewKey {
          rememberCalendar()
          restoreCalendar()
        } else {
          loadReport(resetFilters: false)
          rebuild()
        }
      }

      private func rememberCalendar() {
        guard let key = loadedKey else { return }
        w.calendarPositions[key] = (focusDate, selectedDay, period.title)
      }

      private func restoreCalendar() {
        loadedKey = w.viewKey
        let prior = w.calendarPositions[w.viewKey]
        focusDate = prior?.focus ?? w.displayedDay
        selectedDay = prior?.day ?? w.displayedDay
        period = prior.flatMap { CalendarPeriod(rawTitle: $0.period) } ?? .month
        loadReport(resetFilters: true)
        rebuild()
      }

      private func shift(_ delta: Int) {
        if let next = calendar.date(byAdding: period.component, value: delta, to: focusDate) {
          focusDate = next
          selectedDay = next
          loadReport(resetFilters: false)
          rebuild()
        }
      }

      private func loadReport(resetFilters: Bool) {
        if resetFilters {
          moodFilter = ""
          activityFilter = ""
          placeFilter = ""
        }
        guard let span = calendar.dateInterval(of: period.component, for: focusDate) else { return }
        let length = calendar.dateComponents([.day], from: span.start, to: span.end).day ?? 0
        let days = (0...length).compactMap { calendar.date(byAdding: .day, value: $0, to: span.start) }
        do {
          report = try JournalReport.load(
            boundaries: days,
            journal: w.journalID,
            mood: moodFilter,
            activity: activityFilter,
            place: placeFilter
          )
          message = nil
        } catch {
          report = JournalReport()
          message = error.localizedDescription
        }
      }

      private var periodTitle: String {
        switch period {
        case .week:
          if let span = calendar.dateInterval(of: .weekOfYear, for: focusDate),
            let end = calendar.date(byAdding: .day, value: -1, to: span.end)
          {
            return "\(span.start.formatted(.dateTime.month(.abbreviated).day())) – \(end.formatted(.dateTime.month(.abbreviated).day().year()))"
          }
          return focusDate.formatted(.dateTime.month(.wide).year())
        case .month:
          return focusDate.formatted(.dateTime.month(.wide).year())
        case .year:
          return focusDate.formatted(.dateTime.year())
        }
      }

      private func rebuild() {
        for view in sections { view.removeFromSuperview() }
        sections.removeAll(keepingCapacity: true)

        let span = calendar.dateInterval(of: period.component, for: focusDate)
        let selectedSpan = calendar.dateInterval(of: .day, for: selectedDay)
        let scoped = w.scopedEntries.filter { entry in
          (span.map { entry.date >= $0.start && entry.date < $0.end } ?? true)
            || (selectedSpan.map { entry.date >= $0.start && entry.date < $0.end } ?? false)
        }
        let entriesByDay = Dictionary(grouping: scoped) { calendar.startOfDay(for: $0.date) }

        addSection(makeHeader())

        switch period {
        case .week:
          addSection(makeWeekGrid(entriesByDay))
        case .month:
          addSection(makeMonthGrid(entriesByDay))
        case .year:
          addSection(makeYearGrid(entriesByDay))
        }

        addSection(makeInsightsSection())
        addSection(makeEntriesSection(entriesByDay))
        daySuggestions.setDay(selectedDay)
      }

      private func addSection(_ view: UIView) {
        stack.insertArrangedSubview(view, at: sections.count)
        sections.append(view)
      }

      private func makeHeader() -> UIView {
        let box = UIStackView()
        box.axis = .vertical
        box.spacing = 10

        let top = UIStackView()
        top.axis = .horizontal
        top.alignment = .center
        top.spacing = 8

        let titles = UIStackView()
        titles.axis = .vertical
        titles.spacing = 2
        let t = UILabel()
        t.text = periodTitle
        t.font = .preferredFont(forTextStyle: .title3)
        t.textColor = HaruColors.textPrimary
        let sub = UILabel()
        sub.text = w.journalID.map { w.catalog.label($0) } ?? "All journals"
        sub.font = .preferredFont(forTextStyle: .caption1)
        sub.textColor = HaruColors.textSecondary
        titles.addArrangedSubview(t)
        titles.addArrangedSubview(sub)
        top.addArrangedSubview(titles)

        let prev = UIButton(type: .system, primaryAction: UIAction { [weak self] _ in self?.shift(-1) })
        prev.setImage(UIImage(systemName: "chevron.left"), for: .normal)
        prev.accessibilityLabel = "Previous \(period.title.lowercased())"

        let today = UIButton(type: .system, primaryAction: UIAction { [weak self] _ in
          guard let self else { return }
          let now = Date()
          self.focusDate = now
          self.selectedDay = now
          self.loadReport(resetFilters: false)
          self.rebuild()
        })
        today.setTitle(String(localized: "Today"), for: .normal)
        today.tintColor = Kind.journal.tint

        let next = UIButton(type: .system, primaryAction: UIAction { [weak self] _ in self?.shift(1) })
        next.setImage(UIImage(systemName: "chevron.right"), for: .normal)
        next.accessibilityLabel = "Next \(period.title.lowercased())"

        for btn in [prev, today, next] {
          btn.setContentHuggingPriority(.required, for: .horizontal)
          top.addArrangedSubview(btn)
        }
        box.addArrangedSubview(top)

        let seg = UISegmentedControl(items: CalendarPeriod.allCases.map(\.title))
        seg.selectedSegmentIndex = period.rawValue
        seg.addAction(UIAction { [weak self, weak seg] _ in
          guard let self, let seg, let next = CalendarPeriod(rawValue: seg.selectedSegmentIndex) else { return }
          self.period = next
          self.loadReport(resetFilters: true)
          self.rebuild()
        }, for: .valueChanged)
        box.addArrangedSubview(seg)
        return box
      }

      private func makeWeekGrid(_ entriesByDay: [Date: [Entry]]) -> UIView {
        let start = calendar.dateInterval(of: .weekOfYear, for: focusDate)?.start ?? focusDate
        let days = (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
        let row = UIStackView()
        row.axis = .horizontal
        row.spacing = 6
        row.distribution = .fillEqually

        for day in days {
          let dayKey = calendar.startOfDay(for: day)
          let dayEntries = entriesByDay[dayKey] ?? []
          let selected = calendar.isDate(day, inSameDayAs: selectedDay)
          let isToday = calendar.isDateInToday(day)

          let card = UIButton(type: .custom, primaryAction: UIAction { [weak self] _ in
            self?.selectedDay = day
            self?.rebuild()
          })
          card.backgroundColor = selected ? Kind.journal.stamp : HaruColors.surfaceSidebar
          card.layer.cornerRadius = 10
          card.layer.borderWidth = 1
          card.layer.borderColor = (isToday && !selected
            ? Kind.journal.tint.withAlphaComponent(0.55)
            : HaruColors.primaryTone(opacity: 0.08)).cgColor

          card.accessibilityLabel = day.formatted(date: .complete, time: .omitted)
          card.accessibilityValue = String(localized: "\(dayEntries.count) entries")

          let inner = UIStackView()
          inner.axis = .vertical
          inner.alignment = .center
          inner.spacing = 4
          inner.isUserInteractionEnabled = false
          inner.translatesAutoresizingMaskIntoConstraints = false
          card.addSubview(inner)
          NSLayoutConstraint.activate([
            inner.topAnchor.constraint(equalTo: card.topAnchor, constant: 8),
            inner.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 4),
            inner.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -4),
            inner.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -8),
          ])

          let wd = UILabel()
          wd.text = day.formatted(.dateTime.weekday(.abbreviated))
          wd.font = .preferredFont(forTextStyle: .caption2)
          wd.textColor = selected ? HaruColors.onDarkSurfaceStrongText : HaruColors.textSecondary
          let num = UILabel()
          num.text = day.formatted(.dateTime.day())
          num.font = .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
          num.textColor = selected ? HaruColors.onPrimaryAction : (isToday ? Kind.journal.tint : HaruColors.textPrimary)
          let cnt = UILabel()
          cnt.text = dayEntries.isEmpty ? "—" : "\(dayEntries.count)"
          cnt.font = .preferredFont(forTextStyle: .caption2)
          cnt.textColor = selected ? HaruColors.onDarkSurfaceFullText : Kind.journal.tint

          inner.addArrangedSubview(wd)
          inner.addArrangedSubview(num)
          inner.addArrangedSubview(cnt)

          let distinctMoods = Array(dayEntries.flatMap(\.resolvedMoods))
          for obs in distinctMoods.prefix(3) {
            let chip = UILabel()
            chip.text = " \(obs.mood) "
            chip.font = .systemFont(ofSize: 9.5, weight: .medium)
            chip.textColor = selected ? HaruColors.onPrimaryAction : Kind.journal.tint
            chip.backgroundColor = selected
              ? HaruColors.onDarkSurface.withAlphaComponent(0.22)
              : Kind.journal.tint.withAlphaComponent(0.12)
            chip.layer.cornerRadius = 6
            chip.clipsToBounds = true
            chip.lineBreakMode = .byTruncatingTail
            inner.addArrangedSubview(chip)
          }
          if distinctMoods.count > 3 {
            let more = UILabel()
            more.text = "+\(distinctMoods.count - 3) more"
            more.font = .systemFont(ofSize: 9)
            more.textColor = selected ? HaruColors.onDarkSurfaceMuted : HaruColors.textSecondary
            inner.addArrangedSubview(more)
          }
          row.addArrangedSubview(card)
        }
        return row
      }

      private func makeMonthGrid(_ entriesByDay: [Date: [Entry]]) -> UIView {
        let monthStart = calendar.dateInterval(of: .month, for: focusDate)?.start ?? focusDate
        let leading = (calendar.component(.weekday, from: monthStart) - calendar.firstWeekday + 7) % 7
        let count = calendar.range(of: .day, in: .month, for: focusDate)?.count ?? 0
        let monthDays = (0..<count).compactMap { calendar.date(byAdding: .day, value: $0, to: monthStart) }

        let card = UIView()
        card.backgroundColor = HaruColors.surfaceSidebar
        card.layer.cornerRadius = 14
        card.layer.borderWidth = 1
        card.layer.borderColor = HaruColors.primaryTone(opacity: 0.08).cgColor

        let grid = UIStackView()
        grid.axis = .vertical
        grid.spacing = 6
        grid.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(grid)
        NSLayoutConstraint.activate([
          grid.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
          grid.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
          grid.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
          grid.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12),
        ])

        let wdRow = UIStackView()
        wdRow.axis = .horizontal
        wdRow.spacing = 4
        wdRow.distribution = .fillEqually
        for i in 0..<7 {
          let lbl = UILabel()
          lbl.text = calendar.shortStandaloneWeekdaySymbols[(calendar.firstWeekday - 1 + i) % 7]
          lbl.font = .preferredFont(forTextStyle: .caption2)
          lbl.textColor = HaruColors.textSecondary
          lbl.textAlignment = .center
          wdRow.addArrangedSubview(lbl)
        }
        grid.addArrangedSubview(wdRow)

        let totalSlots = leading + monthDays.count
        let totalRows = (totalSlots + 6) / 7
        for r in 0..<totalRows {
          let row = UIStackView()
          row.axis = .horizontal
          row.spacing = 4
          row.distribution = .fillEqually
          for c in 0..<7 {
            let slot = r * 7 + c
            let dayIdx = slot - leading
            guard dayIdx >= 0 && dayIdx < monthDays.count else {
              row.addArrangedSubview(UIView())
              continue
            }
            let day = monthDays[dayIdx]
            let dayEntries = entriesByDay[calendar.startOfDay(for: day)] ?? []
            let n = dayEntries.count
            let selected = calendar.isDate(day, inSameDayAs: selectedDay)
            let isToday = calendar.isDateInToday(day)

            let btn = UIButton(type: .custom, primaryAction: UIAction { [weak self] _ in
              self?.selectedDay = day
              self?.rebuild()
            })
            btn.backgroundColor = selected
              ? Kind.journal.stamp
              : (n > 0 ? Kind.journal.tint.withAlphaComponent(min(0.22, 0.06 + Double(n) * 0.04)) : .clear)
            btn.layer.cornerRadius = 8
            btn.layer.borderWidth = 1
            btn.layer.borderColor = (isToday && !selected
              ? Kind.journal.tint.withAlphaComponent(0.55)
              : HaruColors.primaryTone(opacity: 0.05)).cgColor
            btn.translatesAutoresizingMaskIntoConstraints = false
            btn.heightAnchor.constraint(equalToConstant: 58).isActive = true

            let cell = UIStackView()
            cell.axis = .vertical
            cell.alignment = .center
            cell.spacing = 1
            cell.isUserInteractionEnabled = false
            cell.translatesAutoresizingMaskIntoConstraints = false
            btn.addSubview(cell)
            NSLayoutConstraint.activate([
              cell.topAnchor.constraint(equalTo: btn.topAnchor, constant: 5),
              cell.leadingAnchor.constraint(equalTo: btn.leadingAnchor, constant: 2),
              cell.trailingAnchor.constraint(equalTo: btn.trailingAnchor, constant: -2),
              cell.bottomAnchor.constraint(lessThanOrEqualTo: btn.bottomAnchor, constant: -4),
            ])

            let num = UILabel()
            num.text = day.formatted(.dateTime.day())
            num.font = .monospacedDigitSystemFont(ofSize: 13.5, weight: (selected || isToday || n > 0) ? .semibold : .regular)
            num.textColor = selected ? HaruColors.onPrimaryAction : (isToday ? Kind.journal.tint : HaruColors.textPrimary)
            num.textAlignment = .center
            cell.addArrangedSubview(num)

            let dots = UILabel()
            dots.text = n > 0 ? String(repeating: "•", count: min(n, 3)) : " "
            dots.font = .systemFont(ofSize: 10, weight: .bold)
            dots.textColor = selected ? HaruColors.onPrimaryAction : Kind.journal.tint
            dots.textAlignment = .center
            cell.addArrangedSubview(dots)

            let moods = dayEntries.flatMap(\.resolvedMoods)
            if let first = moods.first {
              let mood = UILabel()
              mood.text = moods.count > 1 ? "\(first.mood) +\(moods.count - 1)" : first.mood
              mood.font = .systemFont(ofSize: 9.5)
              mood.textColor = selected ? HaruColors.onDarkSurfaceFullText : HaruColors.textSecondary
              mood.textAlignment = .center
              mood.lineBreakMode = .byTruncatingTail
              cell.addArrangedSubview(mood)
            }

            btn.accessibilityLabel = day.formatted(date: .complete, time: .omitted)
            btn.accessibilityValue = String(localized: "\(n) entries")
            row.addArrangedSubview(btn)
          }
          grid.addArrangedSubview(row)
        }
        return card
      }

      private func makeYearGrid(_ entriesByDay: [Date: [Entry]]) -> UIView {
        let yearStart = calendar.dateInterval(of: .year, for: focusDate)?.start ?? focusDate
        let months = (0..<12).compactMap { calendar.date(byAdding: .month, value: $0, to: yearStart) }

        let outer = UIStackView()
        outer.axis = .vertical
        outer.spacing = 10

        var idx = 0
        while idx < months.count {
          let row = UIStackView()
          row.axis = .horizontal
          row.spacing = 10
          row.distribution = .fillEqually
          for c in 0..<2 {
            let pos = idx + c
            if pos < months.count {
              let monthDate = months[pos]
              let monthStart = calendar.dateInterval(of: .month, for: monthDate)?.start ?? monthDate
              let count = calendar.range(of: .day, in: .month, for: monthDate)?.count ?? 0
              let days = (0..<count).compactMap { calendar.date(byAdding: .day, value: $0, to: monthStart) }
              let total = days.reduce(0) { $0 + (entriesByDay[calendar.startOfDay(for: $1)]?.count ?? 0) }

              let card = UIView()
              card.backgroundColor = HaruColors.surfaceSidebar
              card.layer.cornerRadius = 10
              card.layer.borderWidth = 1
              card.layer.borderColor = HaruColors.primaryTone(opacity: 0.08).cgColor
              card.translatesAutoresizingMaskIntoConstraints = false

              let column = UIStackView()
              column.axis = .vertical
              column.spacing = 8
              column.translatesAutoresizingMaskIntoConstraints = false
              card.addSubview(column)
              NSLayoutConstraint.activate([
                card.heightAnchor.constraint(equalToConstant: 138),
                column.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
                column.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
                column.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
                column.bottomAnchor.constraint(lessThanOrEqualTo: card.bottomAnchor, constant: -12),
              ])

              let header = UIStackView()
              header.axis = .horizontal
              header.alignment = .center
              header.distribution = .equalSpacing
              let name = UIButton(type: .system)
              name.setTitle(monthDate.formatted(.dateTime.month(.wide)), for: .normal)
              name.titleLabel?.font = .preferredFont(forTextStyle: .subheadline)
              name.setTitleColor(HaruColors.textPrimary, for: .normal)
              name.contentHorizontalAlignment = .leading
              name.accessibilityLabel = monthDate.formatted(.dateTime.month(.wide).year())
              name.addAction(
                UIAction { [weak self] _ in
                  self?.focusDate = monthStart
                  self?.selectedDay = monthStart
                  self?.period = .month
                  self?.loadReport(resetFilters: true)
                  self?.rebuild()
                }, for: .touchUpInside)
              let cnt = UILabel()
              cnt.text = total > 0 ? "\(total)" : ""
              cnt.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
              cnt.textColor = Kind.journal.tint
              cnt.setContentHuggingPriority(.required, for: .horizontal)
              header.addArrangedSubview(name)
              header.addArrangedSubview(cnt)
              column.addArrangedSubview(header)

              let grid = UIStackView()
              grid.axis = .vertical
              grid.spacing = 2
              let monthLeading = (calendar.component(.weekday, from: monthStart) - calendar.firstWeekday + 7) % 7
              let totalSlots = monthLeading + days.count
              let totalRows = (totalSlots + 6) / 7
              for r in 0..<totalRows {
                let gridRow = UIStackView()
                gridRow.axis = .horizontal
                gridRow.spacing = 2
                gridRow.distribution = .fillEqually
                for c in 0..<7 {
                  let slot = r * 7 + c
                  let dayIdx = slot - monthLeading
                  guard dayIdx >= 0 && dayIdx < days.count else {
                    gridRow.addArrangedSubview(UIView())
                    continue
                  }
                  let day = days[dayIdx]
                  let n = entriesByDay[calendar.startOfDay(for: day)]?.count ?? 0
                  let btn = UIButton(type: .custom)
                  btn.backgroundColor = n == 0
                    ? HaruColors.secondaryTone(opacity: 0.11)
                    : Kind.journal.tint.withAlphaComponent(min(1.0, 0.35 + Double(n) * 0.2))
                  btn.layer.cornerRadius = 2.5
                  btn.translatesAutoresizingMaskIntoConstraints = false
                  btn.heightAnchor.constraint(equalToConstant: 12).isActive = true
                  btn.accessibilityLabel = day.formatted(date: .abbreviated, time: .omitted)
                  btn.accessibilityValue = String(localized: "\(n) entries")
                  btn.addAction(
                    UIAction { [weak self] _ in
                      self?.selectedDay = day
                      self?.focusDate = day
                      self?.rebuild()
                    }, for: .touchUpInside)
                  gridRow.addArrangedSubview(btn)
                }
                grid.addArrangedSubview(gridRow)
              }
              column.addArrangedSubview(grid)
              row.addArrangedSubview(card)
            } else {
              row.addArrangedSubview(UIView())
            }
          }
          outer.addArrangedSubview(row)
          idx += 2
        }
        return outer
      }

      private func makeInsightsSection() -> UIView {
        let card = UIView()
        card.backgroundColor = HaruColors.surfaceSidebar
        card.layer.cornerRadius = 14
        card.layer.borderWidth = 1
        card.layer.borderColor = HaruColors.primaryTone(opacity: 0.08).cgColor

        let inner = UIStackView()
        inner.axis = .vertical
        inner.spacing = 12
        inner.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(inner)
        NSLayoutConstraint.activate([
          inner.topAnchor.constraint(equalTo: card.topAnchor, constant: 14),
          inner.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
          inner.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
          inner.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14),
        ])

        let header = UIStackView()
        header.axis = .horizontal
        let title = UILabel()
        title.text = "\(period.title) insights"
        title.font = .preferredFont(forTextStyle: .headline)
        title.textColor = HaruColors.textPrimary
        header.addArrangedSubview(title)
        if !moodFilter.isEmpty || !activityFilter.isEmpty || !placeFilter.isEmpty {
          let clear = UIButton(type: .system, primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            self.moodFilter = ""
            self.activityFilter = ""
            self.placeFilter = ""
            self.loadReport(resetFilters: false)
            self.rebuild()
          })
          clear.setTitle(String(localized: "Clear filters"), for: .normal)
          clear.tintColor = Kind.journal.tint
          clear.setContentHuggingPriority(.required, for: .horizontal)
          header.addArrangedSubview(clear)
        }
        inner.addArrangedSubview(header)

        let statsRow = UIStackView()
        statsRow.axis = .horizontal
        statsRow.spacing = 8
        statsRow.distribution = .fillEqually
        for (lbl, val) in [("Entries", "\(report.ids.count)"), ("Active days", "\(report.days)"), ("Words", report.words.formatted())] {
          let box = UIView()
          box.backgroundColor = HaruColors.surfaceBase
          box.layer.cornerRadius = 10
          let s = UIStackView()
          s.axis = .vertical
          s.spacing = 2
          s.translatesAutoresizingMaskIntoConstraints = false
          box.addSubview(s)
          NSLayoutConstraint.activate([
            s.topAnchor.constraint(equalTo: box.topAnchor, constant: 8),
            s.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 10),
            s.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -10),
            s.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -8),
          ])
          let l = UILabel()
          l.text = lbl
          l.font = .preferredFont(forTextStyle: .caption2)
          l.textColor = HaruColors.textSecondary
          let v = UILabel()
          v.text = val
          v.font = .monospacedDigitSystemFont(ofSize: 18, weight: .bold)
          v.textColor = HaruColors.textPrimary
          s.addArrangedSubview(l)
          s.addArrangedSubview(v)
          statsRow.addArrangedSubview(box)
        }
        inner.addArrangedSubview(statsRow)

        if !report.moods.isEmpty {
          inner.addArrangedSubview(makeDistributionRow("Emotions", counts: report.moods, activeKey: moodFilter) { [weak self] in
            self?.moodFilter = $0
            self?.loadReport(resetFilters: false)
            self?.rebuild()
          })
        }
        if !report.activities.isEmpty {
          inner.addArrangedSubview(makeDistributionRow("Activities", counts: report.activities, activeKey: activityFilter) { [weak self] in
            self?.activityFilter = $0
            self?.loadReport(resetFilters: false)
            self?.rebuild()
          })
        }
        if !report.places.isEmpty {
          inner.addArrangedSubview(makeDistributionRow("Places", counts: report.places, activeKey: placeFilter) { [weak self] in
            self?.placeFilter = $0
            self?.loadReport(resetFilters: false)
            self?.rebuild()
          })
        }

        if let message {
          let err = UILabel()
          err.text = message
          err.font = .preferredFont(forTextStyle: .caption1)
          err.textColor = HaruColors.validationError
          err.numberOfLines = 0
          inner.addArrangedSubview(err)
        }

        return card
      }

      private func makeDistributionRow(
        _ title: String,
        counts: [String: Int],
        activeKey: String,
        onSelect: @escaping (String) -> Void
      ) -> UIView {
        let box = UIStackView()
        box.axis = .vertical
        box.spacing = 6
        let heading = UILabel()
        heading.text = title
        heading.font = .preferredFont(forTextStyle: .caption1)
        heading.textColor = HaruColors.textSecondary
        box.addArrangedSubview(heading)

        let scroller = UIScrollView()
        scroller.showsHorizontalScrollIndicator = false
        scroller.translatesAutoresizingMaskIntoConstraints = false
        scroller.heightAnchor.constraint(equalToConstant: 32).isActive = true
        let row = UIStackView()
        row.axis = .horizontal
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false
        scroller.addSubview(row)
        NSLayoutConstraint.activate([
          row.topAnchor.constraint(equalTo: scroller.contentLayoutGuide.topAnchor),
          row.leadingAnchor.constraint(equalTo: scroller.contentLayoutGuide.leadingAnchor),
          row.trailingAnchor.constraint(equalTo: scroller.contentLayoutGuide.trailingAnchor),
          row.bottomAnchor.constraint(equalTo: scroller.contentLayoutGuide.bottomAnchor),
          row.heightAnchor.constraint(equalTo: scroller.frameLayoutGuide.heightAnchor),
        ])

        let sorted = counts.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
        for (key, count) in sorted {
          let active = activeKey.caseInsensitiveCompare(key) == .orderedSame
          var cfg = UIButton.Configuration.filled()
          cfg.title = "\(key) \(count)"
          cfg.cornerStyle = .capsule
          cfg.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10)
          cfg.baseBackgroundColor = active ? Kind.journal.stamp : HaruColors.primaryTone(opacity: 0.06)
          cfg.baseForegroundColor = active ? HaruColors.onPrimaryAction : HaruColors.textPrimary
          cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .preferredFont(forTextStyle: .caption1)
            return out
          }
          let btn = UIButton(configuration: cfg, primaryAction: UIAction { _ in onSelect(active ? "" : key) })
          row.addArrangedSubview(btn)
        }
        box.addArrangedSubview(scroller)
        return box
      }

      private func makeEntriesSection(_ entriesByDay: [Date: [Entry]]) -> UIView {
        let hasFilter = !moodFilter.isEmpty || !activityFilter.isEmpty || !placeFilter.isEmpty
        let periodEntries = w.orderedItems(report.ids)
        let selectedDayEntries = entriesByDay[calendar.startOfDay(for: selectedDay)] ?? []
        let displayEntries = (period == .year || hasFilter) ? periodEntries : selectedDayEntries

        let section = UIStackView()
        section.axis = .vertical
        section.spacing = 10

        let header = UIStackView()
        header.axis = .horizontal
        header.alignment = .center
        header.spacing = 8

        let heading = UILabel()
        heading.text = (period == .year || hasFilter)
          ? "Entries (\(displayEntries.count))"
          : selectedDay.formatted(.dateTime.weekday(.wide).month(.wide).day())
        heading.font = .preferredFont(forTextStyle: .headline)
        heading.textColor = HaruColors.textPrimary
        header.addArrangedSubview(heading)

        var newCfg = UIButton.Configuration.filled()
        newCfg.title = String(localized: "New entry")
        newCfg.baseBackgroundColor = Kind.journal.stamp
        newCfg.baseForegroundColor = HaruColors.onPrimaryAction
        newCfg.buttonSize = .small
        let newBtn = UIButton(configuration: newCfg, primaryAction: UIAction { [weak self] _ in
          guard let self else { return }
          self.write(self.selectedDay)
        })
        newBtn.setContentHuggingPriority(.required, for: .horizontal)
        header.addArrangedSubview(newBtn)
        section.addArrangedSubview(header)

        if !periodEntries.isEmpty {
          let actions = UIStackView()
          actions.axis = .horizontal
          actions.spacing = 8
          var mdConfig = UIButton.Configuration.tinted()
          mdConfig.title = String(localized: "Export Markdown…")
          mdConfig.image = UIImage(systemName: "square.and.arrow.up")
          mdConfig.imagePadding = 6
          mdConfig.buttonSize = .small
          let mdBtn = UIButton(configuration: mdConfig, primaryAction: UIAction { [weak self] _ in
            guard let self, !self.exporting else { return }
            self.exporting = true
            Task { @MainActor [weak self] in
              guard let self else { return }
              defer { self.exporting = false }
              do {
                _ = try await self.w.exportMarkdown(
                  periodEntries, named: "Journal-\(self.period.title)")
              } catch {
                self.message = error.localizedDescription
                self.rebuild()
              }
            }
          })
          mdBtn.accessibilityLabel = String(localized: "Export Markdown…")
          actions.addArrangedSubview(mdBtn)
          actions.addArrangedSubview(UIView())
          section.addArrangedSubview(actions)
          section.addArrangedSubview(PrintExport(rows: periodEntries))
        }

        if displayEntries.isEmpty {
          let empty = UILabel()
          empty.text = hasFilter ? "No entries match the selected filters." : "No entries on this day."
          empty.font = .preferredFont(forTextStyle: .callout)
          empty.textColor = HaruColors.textSecondary
          section.addArrangedSubview(empty)
        } else {
          for entry in displayEntries {
            let isSelected = w.selected == entry.id
            let card = UIButton(type: .custom, primaryAction: UIAction { [weak self] _ in
              self?.open(entry)
            })
            card.backgroundColor = isSelected ? Kind.journal.tint.withAlphaComponent(0.12) : HaruColors.surfaceSidebar
            card.layer.cornerRadius = 10
            card.layer.borderWidth = 1
            card.layer.borderColor = (isSelected
              ? Kind.journal.tint.withAlphaComponent(0.5)
              : HaruColors.primaryTone(opacity: 0.07)).cgColor

            let preview = EntryPreview(w: w, entry: entry)
            preview.isUserInteractionEnabled = false
            preview.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(preview)
            NSLayoutConstraint.activate([
              preview.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
              preview.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
              preview.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
              preview.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10),
            ])
            section.addArrangedSubview(card)
          }
        }
        return section
      }
    }
  #endif
#endif

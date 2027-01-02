#if JOURNAL
  import Combine
  import MapKit
  #if os(macOS)
    import AppKit
  #else
    import UIKit
  #endif

  // MARK: - Map Data Models

  private struct MappedMemory: Identifiable {
    let id: String
    let entry: Entry
    let place: PlaceEntry
    let coordinate: CLLocationCoordinate2D
  }

  private struct MemoryCluster: Identifiable {
    let id: String
    let coordinate: CLLocationCoordinate2D
    let items: [MappedMemory]
    var isCluster: Bool { items.count > 1 }
  }

  private enum MapDateFilter: Int, CaseIterable {
    case allTime = 0
    case thisMonth = 1
    case thisYear = 2
    case custom = 3

    var title: String {
      switch self {
      case .allTime: String(localized: "All time")
      case .thisMonth: String(localized: "This month")
      case .thisYear: String(localized: "This year")
      case .custom: String(localized: "Custom")
      }
    }
  }

  private final class ClusterAnnotation: NSObject, MKAnnotation {
    let cluster: MemoryCluster
    var coordinate: CLLocationCoordinate2D { cluster.coordinate }
    var title: String? {
      cluster.isCluster ? "\(cluster.items.count) entries" : cluster.items[0].place.name
    }
    init(_ cluster: MemoryCluster) {
      self.cluster = cluster
    }
  }

  @MainActor private func computeMemories(
    in w: Diary,
    filter: MapDateFilter,
    customStart: Date,
    customEnd: Date
  ) -> [MappedMemory] {
    let cal = Calendar.current
    let now = Date()
    let entries = w.scopedEntries.filter { entry in
      switch filter {
      case .allTime:
        return true
      case .thisMonth:
        return cal.isDate(entry.date, equalTo: now, toGranularity: .month)
      case .thisYear:
        return cal.isDate(entry.date, equalTo: now, toGranularity: .year)
      case .custom:
        let start = cal.startOfDay(for: min(customStart, customEnd))
        let end = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: max(customStart, customEnd))) ?? now
        return entry.date >= start && entry.date < end
      }
    }

    var result: [MappedMemory] = []
    for entry in entries {
      for place in entry.resolvedPlaces {
        guard let lat = place.latitude, let lon = place.longitude, place.hasCoordinate else { continue }
        result.append(
          MappedMemory(
            id: "\(entry.id.uuidString):\(place.id)",
            entry: entry,
            place: place,
            coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon)
          )
        )
      }
    }
    return result
  }

  private func computeClusters(_ memories: [MappedMemory], span: MKCoordinateSpan) -> [MemoryCluster] {
    let latStep = max(span.latitudeDelta / 12.0, 0.002)
    let lonStep = max(span.longitudeDelta / 12.0, 0.002)
    var buckets: [String: [MappedMemory]] = [:]
    for mem in memories {
      let gx = Int((mem.coordinate.latitude / latStep).rounded())
      let gy = Int((mem.coordinate.longitude / lonStep).rounded())
      buckets["\(gx):\(gy)", default: []].append(mem)
    }
    return buckets.values.map { group in
      let avgLat = group.map(\.coordinate.latitude).reduce(0, +) / Double(group.count)
      let avgLon = group.map(\.coordinate.longitude).reduce(0, +) / Double(group.count)
      let sorted = group.sorted { $0.entry.date > $1.entry.date }
      return MemoryCluster(
        id: sorted.map(\.id).joined(separator: "|"),
        coordinate: CLLocationCoordinate2D(latitude: avgLat, longitude: avgLon),
        items: sorted
      )
    }
  }

  private func regionFitting(_ memories: [MappedMemory]) -> MKCoordinateRegion? {
    guard !memories.isEmpty else { return nil }
    var minLat = memories[0].coordinate.latitude
    var maxLat = minLat
    var minLon = memories[0].coordinate.longitude
    var maxLon = minLon
    for mem in memories {
      minLat = min(minLat, mem.coordinate.latitude)
      maxLat = max(maxLat, mem.coordinate.latitude)
      minLon = min(minLon, mem.coordinate.longitude)
      maxLon = max(maxLon, mem.coordinate.longitude)
    }
    let center = CLLocationCoordinate2D(
      latitude: (minLat + maxLat) / 2,
      longitude: (minLon + maxLon) / 2
    )
    let span = MKCoordinateSpan(
      latitudeDelta: max(0.04, (maxLat - minLat) * 1.45),
      longitudeDelta: max(0.04, (maxLon - minLon) * 1.45)
    )
    return MKCoordinateRegion(center: center, span: span)
  }

  // MARK: - macOS Implementation

  #if os(macOS)
    private final class MapsFlippedView: NSView {
      override var isFlipped: Bool { true }
      var fill: NSColor = .clear { didSet { needsDisplay = true } }
      var cornerRadius: CGFloat = 0 { didSet { needsDisplay = true } }
      var borderColor: NSColor? { didSet { needsDisplay = true } }
      override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: cornerRadius, yRadius: cornerRadius)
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

    private final class ClusterMarkerView: MKAnnotationView {
      private let badge = NSTextField(labelWithString: "")
      private let pinImage = NSImageView()

      override init(annotation: (any MKAnnotation)?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        wantsLayer = true
        frame = CGRect(x: 0, y: 0, width: 32, height: 32)
        badge.alignment = .center
        badge.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .bold)
        badge.textColor = HaruColors.onPrimaryAction
        badge.wantsLayer = true
        badge.layer?.cornerRadius = 15
        badge.layer?.borderWidth = 2
        badge.layer?.borderColor = HaruColors.onDarkSurface.cgColor
        addSubview(badge)
        addSubview(pinImage)
        configure(with: annotation)
      }

      required init?(coder: NSCoder) { nil }

      func configure(with annotation: (any MKAnnotation)?) {
        self.annotation = annotation
        guard let item = annotation as? ClusterAnnotation else { return }
        if item.cluster.isCluster {
          pinImage.isHidden = true
          badge.isHidden = false
          badge.stringValue = "\(item.cluster.items.count)"
          badge.layer?.backgroundColor = Kind.journal.stamp.cgColor
          badge.frame = CGRect(x: 1, y: 1, width: 30, height: 30)
          toolTip = String(localized: "Show entries")
          setAccessibilityLabel(String(localized: "\(item.cluster.items.count) entries"))
        } else {
          badge.isHidden = true
          pinImage.isHidden = false
          let cfg = NSImage.SymbolConfiguration(pointSize: 22, weight: .medium)
            .applying(.init(paletteColors: [HaruColors.onPrimaryAction, Kind.journal.tint]))
          pinImage.image = NSImage(systemSymbolName: "mappin.circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(cfg)
          pinImage.frame = CGRect(x: 2, y: 2, width: 28, height: 28)
          toolTip = item.cluster.items[0].place.name
          setAccessibilityLabel(item.cluster.items[0].place.name)
        }
        setAccessibilityRole(.button)
      }
    }

    @MainActor final class JournalMaps: NSView, MKMapViewDelegate {
      private let w: Diary
      private let open: (Entry) -> Void
      private var dateFilter: MapDateFilter = .allTime
      private var customStart = Calendar.current.date(byAdding: .month, value: -3, to: Date()) ?? Date()
      private var customEnd = Date()
      private var currentSpan = MKCoordinateSpan(latitudeDelta: 8, longitudeDelta: 8)
      private var selectedCluster: MemoryCluster?
      private var lastJournalID: String?
      private var hasFittedCamera = false
      private var cancellables = Set<AnyCancellable>()

      private let header = MapsFlippedView()
      private let segmented = NSSegmentedControl(
        labels: MapDateFilter.allCases.map(\.title),
        trackingMode: .selectOne,
        target: nil,
        action: nil
      )
      private let startPicker = NSDatePicker()
      private let rangeDash = NSTextField(labelWithString: "–")
      private let endPicker = NSDatePicker()
      private let countLabel = NSTextField(labelWithString: "")
      private let divider = MapsFlippedView()
      private let mapView = MKMapView(frame: .zero)
      private let emptyBox = MapsFlippedView()
      private let emptyIcon = NSImageView()
      private let emptyTitle = NSTextField(labelWithString: String(localized: "No Mapped Entries"))
      private let emptyBody = NSTextField(
        wrappingLabelWithString: String(
          localized: "Add a location to any entry using the Location dropdown. Haru never tracks your location in the background."
        )
      )

      private let cardEffect = NSVisualEffectView()
      private let cardContent = MapsFlippedView()
      private let cardTitle = NSTextField(labelWithString: "")
      private let cardClose = NSButton()
      private let cardScroll = NSScrollView()
      private let cardDoc = MapsFlippedView()
      private var menuActions: [() -> Void] = []

      override var isFlipped: Bool { true }

      init(w: Diary, open: @escaping (Entry) -> Void) {
        self.w = w
        self.open = open
        self.lastJournalID = w.journalID
        super.init(frame: .zero)
        setupUI()
        w.objectWillChange
          .receive(on: DispatchQueue.main)
          .sink { [weak self] _ in self?.handleModelChange() }
          .store(in: &cancellables)
        reloadData(fitCamera: true)
      }

      required init?(coder: NSCoder) { nil }

      override func draw(_ dirtyRect: NSRect) {
        HaruColors.surfaceBase.setFill()
        dirtyRect.fill()
      }

      private func setupUI() {
        header.fill = HaruColors.surfaceBase
        addSubview(header)

        segmented.selectedSegment = 0
        segmented.target = self
        segmented.action = #selector(filterChanged)
        header.addSubview(segmented)

        for picker in [startPicker, endPicker] {
          picker.datePickerElements = .yearMonthDay
          picker.datePickerStyle = .textFieldAndStepper
          picker.target = self
          picker.action = #selector(customDatesChanged)
          header.addSubview(picker)
        }
        startPicker.dateValue = customStart
        endPicker.dateValue = customEnd

        rangeDash.font = .systemFont(ofSize: 12)
        rangeDash.textColor = HaruColors.textSecondary
        header.addSubview(rangeDash)

        countLabel.font = .systemFont(ofSize: 11.5)
        countLabel.textColor = HaruColors.textSecondary
        countLabel.alignment = .right
        header.addSubview(countLabel)

        divider.fill = HaruColors.divider
        addSubview(divider)

        mapView.delegate = self
        addSubview(mapView)

        emptyBox.fill = HaruColors.surfaceBase
        addSubview(emptyBox)
        emptyIcon.image = NSImage(systemSymbolName: "map", accessibilityDescription: nil)?
          .withSymbolConfiguration(.init(pointSize: 34, weight: .light))
        emptyIcon.contentTintColor = HaruColors.textTertiary
        emptyTitle.font = .systemFont(ofSize: 16, weight: .semibold)
        emptyTitle.textColor = HaruColors.textPrimary
        emptyTitle.alignment = .center
        emptyBody.font = .systemFont(ofSize: 12.5)
        emptyBody.textColor = HaruColors.textSecondary
        emptyBody.alignment = .center
        for sub in [emptyIcon, emptyTitle, emptyBody] { emptyBox.addSubview(sub) }

        cardEffect.material = .popover
        cardEffect.blendingMode = .withinWindow
        cardEffect.state = .active
        cardEffect.wantsLayer = true
        cardEffect.layer?.cornerRadius = 14
        cardEffect.layer?.masksToBounds = true
        cardEffect.layer?.borderWidth = 1
        cardEffect.layer?.borderColor = HaruColors.primaryTone(opacity: 0.1).cgColor
        cardEffect.isHidden = true
        addSubview(cardEffect)

        cardContent.fill = .clear
        cardEffect.addSubview(cardContent)

        cardTitle.font = .systemFont(ofSize: 13, weight: .semibold)
        cardTitle.lineBreakMode = .byTruncatingTail
        cardContent.addSubview(cardTitle)

        cardClose.isBordered = false
        cardClose.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: nil)?
          .withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
        cardClose.contentTintColor = HaruColors.textSecondary
        cardClose.target = self
        cardClose.action = #selector(dismissCard)
        cardClose.setAccessibilityLabel(String(localized: "Close"))
        cardContent.addSubview(cardClose)

        cardScroll.drawsBackground = false
        cardScroll.hasVerticalScroller = true
        cardScroll.autohidesScrollers = true
        cardScroll.documentView = cardDoc
        cardContent.addSubview(cardScroll)
      }

      private func handleModelChange() {
        let journalChanged = lastJournalID != w.journalID
        lastJournalID = w.journalID
        if journalChanged {
          selectedCluster = nil
          hasFittedCamera = false
        }
        reloadData(fitCamera: journalChanged || !hasFittedCamera)
      }

      @objc private func filterChanged() {
        dateFilter = MapDateFilter(rawValue: segmented.selectedSegment) ?? .allTime
        selectedCluster = nil
        reloadData(fitCamera: true)
      }

      @objc private func customDatesChanged() {
        customStart = startPicker.dateValue
        customEnd = endPicker.dateValue
        selectedCluster = nil
        reloadData(fitCamera: true)
      }

      @objc private func dismissCard() {
        selectedCluster = nil
        for ann in mapView.selectedAnnotations {
          mapView.deselectAnnotation(ann, animated: false)
        }
        rebuildCard()
      }

      private func reloadData(fitCamera: Bool) {
        let memories = computeMemories(
          in: w,
          filter: dateFilter,
          customStart: customStart,
          customEnd: customEnd
        )
        countLabel.stringValue = memories.count == 1 ? "1 pinned entry" : "\(memories.count) pinned entries"

        let customVisible = dateFilter == .custom
        startPicker.isHidden = !customVisible
        rangeDash.isHidden = !customVisible
        endPicker.isHidden = !customVisible

        let empty = memories.isEmpty
        emptyBox.isHidden = !empty
        mapView.isHidden = empty
        if empty {
          selectedCluster = nil
          cardEffect.isHidden = true
          mapView.removeAnnotations(mapView.annotations)
          needsLayout = true
          return
        }

        if fitCamera, let region = regionFitting(memories) {
          hasFittedCamera = true
          currentSpan = region.span
          mapView.setRegion(region, animated: false)
        }

        rebuildAnnotations(memories)
        rebuildCard()
        needsLayout = true
      }

      private func rebuildAnnotations(_ memories: [MappedMemory]) {
        mapView.removeAnnotations(mapView.annotations)
        let clusters = computeClusters(memories, span: currentSpan)
        mapView.addAnnotations(clusters.map(ClusterAnnotation.init))
      }

      func mapView(_ mapView: MKMapView, viewFor annotation: any MKAnnotation) -> MKAnnotationView? {
        guard let clusterAnn = annotation as? ClusterAnnotation else { return nil }
        let id = "JournalCluster"
        let view = (mapView.dequeueReusableAnnotationView(withIdentifier: id) as? ClusterMarkerView)
          ?? ClusterMarkerView(annotation: clusterAnn, reuseIdentifier: id)
        view.configure(with: clusterAnn)
        return view
      }

      func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
        guard let clusterAnn = view.annotation as? ClusterAnnotation else { return }
        let cluster = clusterAnn.cluster
        if cluster.isCluster && currentSpan.latitudeDelta > 0.05 {
          let nextSpan = MKCoordinateSpan(
            latitudeDelta: max(currentSpan.latitudeDelta * 0.35, 0.01),
            longitudeDelta: max(currentSpan.longitudeDelta * 0.35, 0.01)
          )
          mapView.setRegion(MKCoordinateRegion(center: cluster.coordinate, span: nextSpan), animated: true)
        }
        selectedCluster = cluster
        rebuildCard()
      }

      func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
        currentSpan = mapView.region.span
        let memories = computeMemories(
          in: w,
          filter: dateFilter,
          customStart: customStart,
          customEnd: customEnd
        )
        rebuildAnnotations(memories)
      }

      private func rebuildCard() {
        guard let cluster = selectedCluster else {
          cardEffect.isHidden = true
          return
        }
        cardEffect.isHidden = false
        if cluster.isCluster {
          cardTitle.stringValue = "\(cluster.items.count) entries nearby"
          cardTitle.textColor = HaruColors.textPrimary
        } else {
          cardTitle.stringValue = cluster.items[0].place.name
          cardTitle.textColor = Kind.journal.tint
        }

        cardDoc.subviews.forEach { $0.removeFromSuperview() }
        menuActions.removeAll()
        let cardInnerW: CGFloat = 312
        var y: CGFloat = 0

        for item in cluster.items.prefix(8) {
          let rowCard = MapsFlippedView()
          rowCard.fill = HaruColors.surfaceBase
          rowCard.cornerRadius = 10
          rowCard.borderColor = HaruColors.primaryTone(opacity: 0.06)

          let title = NSTextField(labelWithString: item.entry.name)
          title.font = .systemFont(ofSize: 13, weight: .semibold)
          title.textColor = HaruColors.textPrimary
          title.lineBreakMode = .byTruncatingTail
          title.frame = CGRect(x: 10, y: 10, width: cardInnerW - 120, height: 17)
          rowCard.addSubview(title)

          let date = NSTextField(
            labelWithString: item.entry.date.formatted(date: .abbreviated, time: .shortened)
          )
          date.font = .systemFont(ofSize: 10.5)
          date.textColor = HaruColors.textSecondary
          date.alignment = .right
          date.frame = CGRect(x: cardInnerW - 110, y: 11, width: 100, height: 15)
          rowCard.addSubview(date)

          var ry: CGFloat = 31
          let excerpt = item.entry.cleanPreview()
          if !excerpt.isEmpty {
            let desc = NSTextField(wrappingLabelWithString: twoLinePreview(excerpt))
            desc.font = .systemFont(ofSize: 11.5)
            desc.textColor = HaruColors.textSecondary
            desc.maximumNumberOfLines = 2
            desc.frame = CGRect(x: 10, y: ry, width: cardInnerW - 20, height: 30)
            rowCard.addSubview(desc)
            ry += 34
          }

          let openIdx = menuActions.count
          menuActions.append { [weak self] in self?.open(item.entry) }
          let openBtn = NSButton(title: String(localized: "Open Entry"), target: self, action: #selector(invokeAction(_:)))
          openBtn.tag = openIdx
          openBtn.bezelStyle = .rounded
          openBtn.controlSize = .small
          openBtn.contentTintColor = Kind.journal.tint
          openBtn.frame = CGRect(x: 10, y: ry, width: 92, height: 22)
          rowCard.addSubview(openBtn)

          let mapIdx = menuActions.count
          menuActions.append { MapProviderAdapter.open(item.place) }
          let mapBtn = NSButton(
            title: "Open in \(MapProviderAdapter.preferredProvider.displayName)",
            target: self,
            action: #selector(invokeAction(_:))
          )
          mapBtn.tag = mapIdx
          mapBtn.bezelStyle = .rounded
          mapBtn.controlSize = .small
          mapBtn.frame = CGRect(x: 108, y: ry, width: cardInnerW - 148, height: 22)
          rowCard.addSubview(mapBtn)

          let menuIdx = menuActions.count
          menuActions.append { [weak self, weak mapBtn] in
            guard let self, let anchor = mapBtn else { return }
            self.showProviderMenu(for: item.place, anchoredTo: anchor)
          }
          let chooser = NSButton(title: "▾", target: self, action: #selector(invokeAction(_:)))
          chooser.tag = menuIdx
          chooser.bezelStyle = .rounded
          chooser.controlSize = .small
          chooser.setAccessibilityLabel(String(localized: "Choose map app"))
          chooser.frame = CGRect(x: cardInnerW - 36, y: ry, width: 26, height: 22)
          rowCard.addSubview(chooser)

          let rowH = ry + 32
          rowCard.frame = CGRect(x: 0, y: y, width: cardInnerW, height: rowH)
          cardDoc.addSubview(rowCard)
          y += rowH + 8
        }

        cardDoc.frame = CGRect(x: 0, y: 0, width: cardInnerW, height: max(0, y - 8))
        needsLayout = true
      }

      @objc private func invokeAction(_ sender: NSButton) {
        guard sender.tag >= 0 && sender.tag < menuActions.count else { return }
        menuActions[sender.tag]()
      }

      private func showProviderMenu(for place: PlaceEntry, anchoredTo view: NSView) {
        let menu = NSMenu(title: String(localized: "Choose map app"))
        for provider in ExternalMapProvider.allCases {
          let item = NSMenuItem(
            title: String(localized: "Open in \(provider.displayName)"),
            action: #selector(openProviderItem(_:)),
            keyEquivalent: ""
          )
          item.target = self
          item.representedObject = (place, provider)
          item.image = NSImage(systemSymbolName: provider.systemImage, accessibilityDescription: nil)
          menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: CGPoint(x: 0, y: view.bounds.maxY), in: view)
      }

      @objc private func openProviderItem(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? (PlaceEntry, ExternalMapProvider) else { return }
        MapProviderAdapter.open(pair.0, provider: pair.1)
      }

      override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        let headerH: CGFloat = dateFilter == .custom ? 74 : 44
        header.frame = CGRect(x: 0, y: 0, width: w, height: headerH)
        segmented.frame = CGRect(x: 14, y: 10, width: min(360, max(200, w - 160)), height: 24)
        countLabel.frame = CGRect(x: max(14, w - 140), y: 13, width: 126, height: 18)
        if dateFilter == .custom {
          startPicker.frame = CGRect(x: 14, y: 42, width: 118, height: 22)
          rangeDash.frame = CGRect(x: 136, y: 44, width: 12, height: 18)
          endPicker.frame = CGRect(x: 152, y: 42, width: 118, height: 22)
        }
        divider.frame = CGRect(x: 0, y: headerH, width: w, height: 1)
        let mapFrame = CGRect(x: 0, y: headerH + 1, width: w, height: max(0, h - headerH - 1))
        mapView.frame = mapFrame
        emptyBox.frame = mapFrame

        let centerY = mapFrame.height / 2
        emptyIcon.frame = CGRect(x: (w - 44) / 2, y: centerY - 62, width: 44, height: 44)
        emptyTitle.frame = CGRect(x: 24, y: centerY - 12, width: max(0, w - 48), height: 22)
        emptyBody.frame = CGRect(x: max(24, (w - 380) / 2), y: centerY + 14, width: min(380, max(0, w - 48)), height: 42)

        if !cardEffect.isHidden, let cluster = selectedCluster {
          let cardW: CGFloat = min(340, max(260, w - 32))
          let scrollMax: CGFloat = cluster.isCluster ? 260 : 140
          let scrollH = min(scrollMax, max(80, cardDoc.frame.height))
          let cardH = scrollH + 54
          cardEffect.frame = CGRect(
            x: max(16, w - cardW - 16),
            y: max(headerH + 16, h - cardH - 16),
            width: cardW,
            height: cardH
          )
          cardContent.frame = cardEffect.bounds
          cardTitle.frame = CGRect(x: 14, y: 12, width: cardW - 50, height: 20)
          cardClose.frame = CGRect(x: cardW - 34, y: 10, width: 22, height: 22)
          cardScroll.frame = CGRect(x: 14, y: 40, width: cardW - 28, height: scrollH)
        }
      }
    }
  #else
    private final class ClusterMarkerView: MKAnnotationView {
      private let badge = UILabel()
      private let pinImage = UIImageView()

      override init(annotation: (any MKAnnotation)?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = CGRect(x: 0, y: 0, width: 34, height: 34)
        badge.textAlignment = .center
        badge.font = .monospacedDigitSystemFont(ofSize: 12, weight: .bold)
        badge.textColor = HaruColors.onPrimaryAction
        badge.layer.cornerRadius = 15
        badge.layer.masksToBounds = true
        badge.layer.borderWidth = 2
        badge.layer.borderColor = HaruColors.onDarkSurface.cgColor
        addSubview(badge)
        addSubview(pinImage)
        configure(with: annotation)
      }

      required init?(coder: NSCoder) { nil }

      func configure(with annotation: (any MKAnnotation)?) {
        self.annotation = annotation
        guard let item = annotation as? ClusterAnnotation else { return }
        if item.cluster.isCluster {
          pinImage.isHidden = true
          badge.isHidden = false
          badge.text = "\(item.cluster.items.count)"
          badge.backgroundColor = Kind.journal.stamp
          badge.frame = CGRect(x: 2, y: 2, width: 30, height: 30)
          accessibilityLabel = String(localized: "\(item.cluster.items.count) entries")
        } else {
          badge.isHidden = true
          pinImage.isHidden = false
          let cfg = UIImage.SymbolConfiguration(pointSize: 24, weight: .medium)
            .applying(UIImage.SymbolConfiguration(paletteColors: [HaruColors.onPrimaryAction, Kind.journal.tint]))
          pinImage.image = UIImage(systemName: "mappin.circle.fill", withConfiguration: cfg)
          pinImage.frame = CGRect(x: 2, y: 2, width: 30, height: 30)
          accessibilityLabel = item.cluster.items[0].place.name
        }
        accessibilityTraits = .button
      }
    }

    @MainActor final class JournalMaps: UIViewController, MKMapViewDelegate {
      private let w: Diary
      private let open: (Entry) -> Void
      private var dateFilter: MapDateFilter = .allTime
      private var customStart = Calendar.current.date(byAdding: .month, value: -3, to: Date()) ?? Date()
      private var customEnd = Date()
      private var currentSpan = MKCoordinateSpan(latitudeDelta: 8, longitudeDelta: 8)
      private var selectedCluster: MemoryCluster?
      private var lastJournalID: String?
      private var hasFittedCamera = false
      private var needsReload = false
      private var isVisible = false
      private var cancellables = Set<AnyCancellable>()

      private let headerStack = UIStackView()
      private let segmented = UISegmentedControl(items: MapDateFilter.allCases.map(\.title))
      private let customRow = UIStackView()
      private let startPicker = UIDatePicker()
      private let endPicker = UIDatePicker()
      private let countLabel = UILabel()
      private let mapView = MKMapView()
      private let emptyStack = UIStackView()

      private let cardEffect = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
      private let cardTitle = UILabel()
      private let cardScroll = UIScrollView()
      private let cardList = UIStackView()
      private var cardHeightConstraint: NSLayoutConstraint?

      init(w: Diary, open: @escaping (Entry) -> Void) {
        self.w = w
        self.open = open
        self.lastJournalID = w.journalID
        super.init(nibName: nil, bundle: nil)
      }

      required init?(coder: NSCoder) { nil }

      override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = HaruColors.surfaceBase
        setupUI()
        w.objectWillChange
          .receive(on: DispatchQueue.main)
          .sink { [weak self] _ in
            guard let self else { return }
            if !self.isVisible || self.viewIfLoaded?.window == nil {
              self.needsReload = true
            } else {
              self.handleModelChange()
            }
          }
          .store(in: &cancellables)
        reloadData(fitCamera: true)
      }

      override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        isVisible = true
        if needsReload {
          needsReload = false
          handleModelChange()
        }
      }

      override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        isVisible = false
      }

      private func setupUI() {
        headerStack.axis = .vertical
        headerStack.spacing = 8
        headerStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(headerStack)

        segmented.selectedSegmentIndex = 0
        segmented.addTarget(self, action: #selector(filterChanged), for: .valueChanged)
        headerStack.addArrangedSubview(segmented)

        customRow.axis = .horizontal
        customRow.spacing = 8
        customRow.alignment = .center
        for picker in [startPicker, endPicker] {
          picker.datePickerMode = .date
          picker.preferredDatePickerStyle = .compact
          picker.addTarget(self, action: #selector(customDatesChanged), for: .valueChanged)
        }
        startPicker.date = customStart
        endPicker.date = customEnd
        let dash = UILabel()
        dash.text = "–"
        dash.textColor = HaruColors.textSecondary
        customRow.addArrangedSubview(startPicker)
        customRow.addArrangedSubview(dash)
        customRow.addArrangedSubview(endPicker)
        customRow.addArrangedSubview(UIView())
        headerStack.addArrangedSubview(customRow)

        countLabel.font = .preferredFont(forTextStyle: .caption1)
        countLabel.textColor = HaruColors.textSecondary
        countLabel.textAlignment = .right
        headerStack.addArrangedSubview(countLabel)

        let divider = UIView()
        divider.backgroundColor = HaruColors.divider
        divider.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(divider)

        mapView.delegate = self
        mapView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(mapView)

        emptyStack.axis = .vertical
        emptyStack.alignment = .center
        emptyStack.spacing = 8
        emptyStack.translatesAutoresizingMaskIntoConstraints = false
        let icon = UIImageView(image: UIImage(systemName: "map"))
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 36, weight: .light)
        icon.tintColor = HaruColors.textTertiary
        let emptyTitle = UILabel()
        emptyTitle.text = String(localized: "No Mapped Entries")
        emptyTitle.font = .preferredFont(forTextStyle: .headline)
        emptyTitle.textColor = HaruColors.textPrimary
        let emptyBody = UILabel()
        emptyBody.text = String(
          localized: "Add a location to any entry using the Location dropdown. Haru never tracks your location in the background."
        )
        emptyBody.font = .preferredFont(forTextStyle: .subheadline)
        emptyBody.textColor = HaruColors.textSecondary
        emptyBody.textAlignment = .center
        emptyBody.numberOfLines = 0
        emptyStack.addArrangedSubview(icon)
        emptyStack.addArrangedSubview(emptyTitle)
        emptyStack.addArrangedSubview(emptyBody)
        view.addSubview(emptyStack)

        cardEffect.layer.cornerRadius = 14
        cardEffect.clipsToBounds = true
        cardEffect.layer.borderWidth = 1
        cardEffect.layer.borderColor = HaruColors.primaryTone(opacity: 0.1).cgColor
        cardEffect.translatesAutoresizingMaskIntoConstraints = false
        cardEffect.isHidden = true
        view.addSubview(cardEffect)

        let cardHeader = UIStackView()
        cardHeader.axis = .horizontal
        cardHeader.alignment = .center
        cardHeader.spacing = 8
        cardHeader.translatesAutoresizingMaskIntoConstraints = false
        cardTitle.font = .preferredFont(forTextStyle: .subheadline)
        cardTitle.numberOfLines = 1
        let closeBtn = UIButton(type: .system, primaryAction: UIAction { [weak self] _ in
          self?.dismissCard()
        })
        closeBtn.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        closeBtn.tintColor = HaruColors.textSecondary
        closeBtn.accessibilityLabel = String(localized: "Close")
        closeBtn.setContentHuggingPriority(.required, for: .horizontal)
        cardHeader.addArrangedSubview(cardTitle)
        cardHeader.addArrangedSubview(closeBtn)
        cardEffect.contentView.addSubview(cardHeader)

        cardScroll.translatesAutoresizingMaskIntoConstraints = false
        cardEffect.contentView.addSubview(cardScroll)
        cardList.axis = .vertical
        cardList.spacing = 8
        cardList.translatesAutoresizingMaskIntoConstraints = false
        cardScroll.addSubview(cardList)

        let cardH = cardEffect.heightAnchor.constraint(equalToConstant: 200)
        cardHeightConstraint = cardH

        NSLayoutConstraint.activate([
          headerStack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
          headerStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
          headerStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),

          divider.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: 10),
          divider.leadingAnchor.constraint(equalTo: view.leadingAnchor),
          divider.trailingAnchor.constraint(equalTo: view.trailingAnchor),
          divider.heightAnchor.constraint(equalToConstant: 1),

          mapView.topAnchor.constraint(equalTo: divider.bottomAnchor),
          mapView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
          mapView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
          mapView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

          emptyStack.centerYAnchor.constraint(equalTo: mapView.centerYAnchor),
          emptyStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 32),
          emptyStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -32),

          cardEffect.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
          cardEffect.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
          cardEffect.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -14),
          cardH,

          cardHeader.topAnchor.constraint(equalTo: cardEffect.contentView.topAnchor, constant: 12),
          cardHeader.leadingAnchor.constraint(equalTo: cardEffect.contentView.leadingAnchor, constant: 14),
          cardHeader.trailingAnchor.constraint(equalTo: cardEffect.contentView.trailingAnchor, constant: -14),

          cardScroll.topAnchor.constraint(equalTo: cardHeader.bottomAnchor, constant: 8),
          cardScroll.leadingAnchor.constraint(equalTo: cardEffect.contentView.leadingAnchor, constant: 12),
          cardScroll.trailingAnchor.constraint(equalTo: cardEffect.contentView.trailingAnchor, constant: -12),
          cardScroll.bottomAnchor.constraint(equalTo: cardEffect.contentView.bottomAnchor, constant: -12),

          cardList.topAnchor.constraint(equalTo: cardScroll.contentLayoutGuide.topAnchor),
          cardList.leadingAnchor.constraint(equalTo: cardScroll.frameLayoutGuide.leadingAnchor),
          cardList.trailingAnchor.constraint(equalTo: cardScroll.frameLayoutGuide.trailingAnchor),
          cardList.bottomAnchor.constraint(equalTo: cardScroll.contentLayoutGuide.bottomAnchor),
        ])
      }

      private func handleModelChange() {
        let journalChanged = lastJournalID != w.journalID
        lastJournalID = w.journalID
        if journalChanged {
          selectedCluster = nil
          hasFittedCamera = false
        }
        reloadData(fitCamera: journalChanged || !hasFittedCamera)
      }

      @objc private func filterChanged() {
        dateFilter = MapDateFilter(rawValue: segmented.selectedSegmentIndex) ?? .allTime
        selectedCluster = nil
        reloadData(fitCamera: true)
      }

      @objc private func customDatesChanged() {
        customStart = startPicker.date
        customEnd = endPicker.date
        selectedCluster = nil
        reloadData(fitCamera: true)
      }

      private func dismissCard() {
        selectedCluster = nil
        for ann in mapView.selectedAnnotations {
          mapView.deselectAnnotation(ann, animated: false)
        }
        rebuildCard()
      }

      private func reloadData(fitCamera: Bool) {
        let memories = computeMemories(
          in: w,
          filter: dateFilter,
          customStart: customStart,
          customEnd: customEnd
        )
        countLabel.text = memories.count == 1 ? "1 pinned entry" : "\(memories.count) pinned entries"
        customRow.isHidden = dateFilter != .custom

        let empty = memories.isEmpty
        emptyStack.isHidden = !empty
        mapView.isHidden = empty
        if empty {
          selectedCluster = nil
          cardEffect.isHidden = true
          mapView.removeAnnotations(mapView.annotations)
          return
        }

        if fitCamera, let region = regionFitting(memories) {
          hasFittedCamera = true
          currentSpan = region.span
          mapView.setRegion(region, animated: false)
        }

        rebuildAnnotations(memories)
        rebuildCard()
      }

      private func rebuildAnnotations(_ memories: [MappedMemory]) {
        mapView.removeAnnotations(mapView.annotations)
        let clusters = computeClusters(memories, span: currentSpan)
        mapView.addAnnotations(clusters.map(ClusterAnnotation.init))
      }

      func mapView(_ mapView: MKMapView, viewFor annotation: any MKAnnotation) -> MKAnnotationView? {
        guard let clusterAnn = annotation as? ClusterAnnotation else { return nil }
        let id = "JournalCluster"
        let view = (mapView.dequeueReusableAnnotationView(withIdentifier: id) as? ClusterMarkerView)
          ?? ClusterMarkerView(annotation: clusterAnn, reuseIdentifier: id)
        view.configure(with: clusterAnn)
        return view
      }

      func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
        guard let clusterAnn = view.annotation as? ClusterAnnotation else { return }
        let cluster = clusterAnn.cluster
        if cluster.isCluster && currentSpan.latitudeDelta > 0.05 {
          let nextSpan = MKCoordinateSpan(
            latitudeDelta: max(currentSpan.latitudeDelta * 0.35, 0.01),
            longitudeDelta: max(currentSpan.longitudeDelta * 0.35, 0.01)
          )
          mapView.setRegion(MKCoordinateRegion(center: cluster.coordinate, span: nextSpan), animated: true)
        }
        selectedCluster = cluster
        rebuildCard()
      }

      func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
        currentSpan = mapView.region.span
        let memories = computeMemories(
          in: w,
          filter: dateFilter,
          customStart: customStart,
          customEnd: customEnd
        )
        rebuildAnnotations(memories)
      }

      private func rebuildCard() {
        guard let cluster = selectedCluster else {
          cardEffect.isHidden = true
          return
        }
        cardEffect.isHidden = false
        if cluster.isCluster {
          cardTitle.text = "\(cluster.items.count) entries nearby"
          cardTitle.textColor = HaruColors.textPrimary
        } else {
          cardTitle.text = cluster.items[0].place.name
          cardTitle.textColor = Kind.journal.tint
        }

        cardList.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for item in cluster.items.prefix(8) {
          let box = UIView()
          box.backgroundColor = HaruColors.surfaceBase
          box.layer.cornerRadius = 10

          let inner = UIStackView()
          inner.axis = .vertical
          inner.spacing = 6
          inner.translatesAutoresizingMaskIntoConstraints = false
          box.addSubview(inner)
          NSLayoutConstraint.activate([
            inner.topAnchor.constraint(equalTo: box.topAnchor, constant: 10),
            inner.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 10),
            inner.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -10),
            inner.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -10),
          ])

          let topRow = UIStackView()
          topRow.axis = .horizontal
          topRow.spacing = 6
          let name = UILabel()
          name.text = item.entry.name
          name.font = .preferredFont(forTextStyle: .callout)
          name.textColor = HaruColors.textPrimary
          let date = UILabel()
          date.text = item.entry.date.formatted(date: .abbreviated, time: .shortened)
          date.font = .preferredFont(forTextStyle: .caption2)
          date.textColor = HaruColors.textSecondary
          date.setContentHuggingPriority(.required, for: .horizontal)
          topRow.addArrangedSubview(name)
          topRow.addArrangedSubview(date)
          inner.addArrangedSubview(topRow)

          let excerpt = item.entry.cleanPreview()
          if !excerpt.isEmpty {
            let desc = UILabel()
            desc.text = twoLinePreview(excerpt)
            desc.font = .preferredFont(forTextStyle: .caption1)
            desc.textColor = HaruColors.textSecondary
            desc.numberOfLines = 2
            inner.addArrangedSubview(desc)
          }

          let actions = UIStackView()
          actions.axis = .horizontal
          actions.spacing = 8

          var openCfg = UIButton.Configuration.filled()
          openCfg.title = String(localized: "Open Entry")
          openCfg.baseBackgroundColor = Kind.journal.stamp
          openCfg.baseForegroundColor = HaruColors.onPrimaryAction
          openCfg.buttonSize = .small
          let openBtn = UIButton(configuration: openCfg, primaryAction: UIAction { [weak self] _ in
            self?.open(item.entry)
          })

          var mapCfg = UIButton.Configuration.tinted()
          mapCfg.title = "Open in \(MapProviderAdapter.preferredProvider.displayName)"
          mapCfg.image = UIImage(systemName: "arrow.up.right.square")
          mapCfg.imagePadding = 4
          mapCfg.buttonSize = .small
          let mapBtn = UIButton(configuration: mapCfg, primaryAction: UIAction { _ in
            MapProviderAdapter.open(item.place)
          })

          var chooseCfg = UIButton.Configuration.tinted()
          chooseCfg.image = UIImage(systemName: "chevron.down")
          chooseCfg.buttonSize = .small
          let chooseBtn = UIButton(configuration: chooseCfg)
          chooseBtn.accessibilityLabel = String(localized: "Choose map app")
          chooseBtn.showsMenuAsPrimaryAction = true
          chooseBtn.menu = UIMenu(
            children: ExternalMapProvider.allCases.map { provider in
              UIAction(
                title: String(localized: "Open in \(provider.displayName)"),
                image: UIImage(systemName: provider.systemImage)
              ) { _ in
                MapProviderAdapter.open(item.place, provider: provider)
              }
            }
          )

          actions.addArrangedSubview(openBtn)
          actions.addArrangedSubview(mapBtn)
          actions.addArrangedSubview(chooseBtn)
          inner.addArrangedSubview(actions)

          cardList.addArrangedSubview(box)
        }
        cardHeightConstraint?.constant = cluster.isCluster ? 280 : 185
      }
    }
  #endif
#endif

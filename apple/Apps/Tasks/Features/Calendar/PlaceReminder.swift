#if TASKS
import Foundation
import MapKit
#if os(macOS)
import AppKit
#else
import UIKit
#endif

func placeReminderSummary(_ alert: PlaceAlert) -> String {
  let direction = alert.leaving ? String(localized: "Leaving") : String(localized: "Arriving")
  return String(localized: "\(direction) · \(alert.radius) m")
}

private func placeReminderAuthorized(_ status: CLAuthorizationStatus) -> Bool {
  #if os(iOS)
  [.authorizedAlways, .authorizedWhenInUse].contains(status)
  #else
  status == .authorizedAlways
  #endif
}

private func placeReminderSettingsURL() -> URL? {
  #if os(macOS)
  URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices")
  #else
  URL(string: UIApplication.openSettingsURLString)
  #endif
}

private func placeReminderExplanation() -> String {
  String(
    localized:
      "The selected place syncs with this task. iOS checks the region on authorized devices until you close the task or remove the reminder. Haru does not record visits."
  )
}

private func placeReminderPermissionDetail(_ status: CLAuthorizationStatus) -> String {
  switch status {
  case .notDetermined:
    String(localized: "Allow place reminders so iOS can check this location region.")
  case .denied, .restricted:
    String(localized: "Location access is off. Allow it in Settings to use place reminders.")
  default:
    ""
  }
}

#if os(iOS)

@MainActor final class PlaceReminderController: UIViewController, CLLocationManagerDelegate, MKMapViewDelegate {
  private let w: TaskList
  private let id: UUID
  private let manager = CLLocationManager()
  private let mapView = MKMapView()
  private let whenControl = UISegmentedControl(items: [
    String(localized: "Arriving"), String(localized: "Leaving"),
  ])
  private let radiusSlider = UISlider()
  private let radiusLabel = UILabel()
  private let explanationLabel = UILabel()
  private let statusLabel = UILabel()
  private let authButton = UIButton(type: .system)
  private let removeButton = UIButton(type: .system)
  private var activeObserver: NSObjectProtocol?
  private var annotation: MKPointAnnotation?
  private var overlay: MKCircle?
  private var pin: CLLocationCoordinate2D?
  private var radius = 200
  private var leaving = false
  private var authorized = false
  private var canEdit = true
  private var hasCentered = false

  init(w: TaskList, row: Todo) {
    self.w = w
    self.id = row.id
    super.init(nibName: nil, bundle: nil)
    if let alert = row.placeAlert {
      pin = CLLocationCoordinate2D(latitude: alert.latitude, longitude: alert.longitude)
      radius = min(2000, max(100, alert.radius))
      leaving = alert.leaving
    }
    canEdit = !row.trashed && !w.isReadOnly(row.id)
    manager.delegate = self
    manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    authorized = placeReminderAuthorized(manager.authorizationStatus)
  }

  required init?(coder: NSCoder) { nil }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = HaruColors.surfaceBase
    title = String(localized: "Place reminder")
    navigationItem.leftBarButtonItem = UIBarButtonItem(
      title: String(localized: "Cancel"), style: .plain,
      target: self, action: #selector(cancelTapped))
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      title: String(localized: "Save"), style: .done,
      target: self, action: #selector(saveTapped))
    buildLayout()
    activeObserver = NotificationCenter.default.addObserver(
      forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
    ) { [weak self] _ in
      Task { @MainActor [weak self] in self?.applicationBecameActive() }
    }
    refreshMap()
    refreshControls()
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    centerMapIfNeeded()
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    stopObserving()
  }

  private func stopObserving() {
    if let activeObserver {
      NotificationCenter.default.removeObserver(activeObserver)
      self.activeObserver = nil
    }
  }

  private func buildLayout() {
    let scroll = UIScrollView()
    scroll.translatesAutoresizingMaskIntoConstraints = false
    scroll.keyboardDismissMode = .interactive
    view.addSubview(scroll)

    let stack = UIStackView()
    stack.axis = .vertical
    stack.spacing = 14
    stack.translatesAutoresizingMaskIntoConstraints = false
    scroll.addSubview(stack)

    let prompt = UILabel()
    prompt.text = String(localized: "Tap the map to choose a place")
    prompt.font = HaruTypography.controlMedium
    prompt.adjustsFontForContentSizeCategory = true
    prompt.textColor = HaruColors.textPrimary
    prompt.numberOfLines = 0
    stack.addArrangedSubview(prompt)

    mapView.delegate = self
    mapView.translatesAutoresizingMaskIntoConstraints = false
    mapView.layer.cornerRadius = 10
    mapView.layer.masksToBounds = true
    mapView.isAccessibilityElement = true
    mapView.accessibilityLabel = String(localized: "Map")
    mapView.accessibilityHint = String(localized: "Tap the map to choose a place")
    let tap = UITapGestureRecognizer(target: self, action: #selector(mapTapped(_:)))
    tap.cancelsTouchesInView = false
    mapView.addGestureRecognizer(tap)
    stack.addArrangedSubview(mapView)
    mapView.heightAnchor.constraint(equalToConstant: 280).isActive = true

    whenControl.selectedSegmentIndex = leaving ? 1 : 0
    whenControl.accessibilityLabel = String(localized: "When")
    whenControl.addTarget(self, action: #selector(whenChanged), for: .valueChanged)
    stack.addArrangedSubview(propertyLine(
      title: String(localized: "When"), control: whenControl))

    radiusSlider.minimumValue = 100
    radiusSlider.maximumValue = 2000
    radiusSlider.value = Float(radius)
    radiusSlider.isContinuous = true
    radiusSlider.accessibilityLabel = String(localized: "Within")
    radiusSlider.addTarget(self, action: #selector(radiusChanged), for: .valueChanged)
    radiusLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
    radiusLabel.textColor = HaruColors.textSecondary
    radiusLabel.textAlignment = .right
    radiusLabel.widthAnchor.constraint(equalToConstant: 58).isActive = true
    radiusLabel.accessibilityTraits = [.staticText, .updatesFrequently]
    let radiusRow = UIStackView(arrangedSubviews: [radiusSlider, radiusLabel])
    radiusRow.axis = .horizontal
    radiusRow.alignment = .center
    radiusRow.spacing = 8
    stack.addArrangedSubview(propertyLine(
      title: String(localized: "Within"), control: radiusRow))

    explanationLabel.text = placeReminderExplanation()
    explanationLabel.font = HaruTypography.supporting
    explanationLabel.adjustsFontForContentSizeCategory = true
    explanationLabel.textColor = HaruColors.textSecondary
    explanationLabel.numberOfLines = 0
    stack.addArrangedSubview(explanationLabel)

    statusLabel.font = HaruTypography.supporting
    statusLabel.adjustsFontForContentSizeCategory = true
    statusLabel.textColor = HaruColors.validationWarning
    statusLabel.numberOfLines = 0
    stack.addArrangedSubview(statusLabel)

    var authConfig = UIButton.Configuration.tinted()
    authConfig.title = String(localized: "Allow place reminders")
    authConfig.image = UIImage(systemName: "location")
    authConfig.imagePadding = 8
    authConfig.baseForegroundColor = HaruColors.textPrimary
    authConfig.cornerStyle = .medium
    authButton.configuration = authConfig
    authButton.addTarget(self, action: #selector(allowTapped), for: .touchUpInside)
    authButton.heightAnchor.constraint(greaterThanOrEqualToConstant: HaruMetrics.minHitTarget).isActive = true
    stack.addArrangedSubview(authButton)

    var removeConfig = UIButton.Configuration.plain()
    removeConfig.title = String(localized: "Remove reminder")
    removeConfig.image = UIImage(systemName: "trash")
    removeConfig.imagePadding = 8
    removeConfig.baseForegroundColor = .systemRed
    removeButton.configuration = removeConfig
    removeButton.addTarget(self, action: #selector(removeTapped), for: .touchUpInside)
    removeButton.heightAnchor.constraint(greaterThanOrEqualToConstant: HaruMetrics.minHitTarget).isActive = true
    stack.addArrangedSubview(removeButton)

    NSLayoutConstraint.activate([
      scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
      scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
      stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
      stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
      stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 12),
      stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -20),
      stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32),
    ])
    removeButton.isHidden = w.item(id)?.placeAlert == nil
  }

  private func propertyLine(title: String, control: UIView) -> UIStackView {
    let label = UILabel()
    label.text = title
    label.font = HaruTypography.propertyLabel
    label.adjustsFontForContentSizeCategory = true
    label.textColor = HaruColors.textSecondary
    label.setContentHuggingPriority(.required, for: .horizontal)
    label.widthAnchor.constraint(equalToConstant: HaruMetrics.propertyLabelWidth).isActive = true
    control.setContentHuggingPriority(.defaultLow, for: .horizontal)
    let line = UIStackView(arrangedSubviews: [label, control])
    line.axis = .horizontal
    line.alignment = .center
    line.spacing = 8
    return line
  }

  private func centerMapIfNeeded() {
    guard !hasCentered else { return }
    hasCentered = true
    if let pin {
      let span = max(1000, Double(radius) * 6)
      mapView.setRegion(
        MKCoordinateRegion(center: pin, latitudinalMeters: span, longitudinalMeters: span), animated: false)
    } else {
      mapView.setRegion(
        MKCoordinateRegion(
          center: CLLocationCoordinate2D(latitude: 20, longitude: 0),
          span: MKCoordinateSpan(latitudeDelta: 100, longitudeDelta: 100)),
        animated: false)
    }
  }

  private func refreshMap() {
    if let annotation {
      mapView.removeAnnotation(annotation)
      self.annotation = nil
    }
    if let overlay {
      mapView.removeOverlay(overlay)
      self.overlay = nil
    }
    guard let pin else { return }
    let point = MKPointAnnotation()
    point.coordinate = pin
    point.title = String(localized: "Reminder")
    mapView.addAnnotation(point)
    annotation = point
    let circle = MKCircle(center: pin, radius: CLLocationDistance(radius))
    mapView.addOverlay(circle)
    overlay = circle
  }

  private func refreshControls() {
    let row = w.item(id)
    let status = manager.authorizationStatus
    authButton.isHidden = authorized
    statusLabel.isHidden = authorized
    if !authorized {
      statusLabel.text = placeReminderPermissionDetail(status)
    } else if !canEdit {
      statusLabel.text = String(localized: "This task is read-only.")
      statusLabel.isHidden = false
    } else {
      statusLabel.text = nil
    }
    radiusLabel.text = "\(radius) m"
    radiusSlider.value = Float(radius)
    radiusSlider.accessibilityValue = "\(radius) m"
    whenControl.selectedSegmentIndex = leaving ? 1 : 0
    navigationItem.rightBarButtonItem?.isEnabled = canEdit && authorized && pin != nil
    removeButton.isHidden = row?.placeAlert == nil
    removeButton.isEnabled = canEdit
    mapView.accessibilityValue = pin.map {
      "\(String(format: "%.4f", $0.latitude)), \(String(format: "%.4f", $0.longitude))"
    }
  }

  @objc private func mapTapped(_ tap: UITapGestureRecognizer) {
    let coordinate = mapView.convert(tap.location(in: mapView), toCoordinateFrom: mapView)
    guard CLLocationCoordinate2DIsValid(coordinate) else { return }
    pin = coordinate
    refreshMap()
    refreshControls()
  }

  @objc private func whenChanged() {
    leaving = whenControl.selectedSegmentIndex == 1
  }

  @objc private func radiusChanged() {
    radius = min(2000, max(100, Int((radiusSlider.value / 100).rounded()) * 100))
    refreshMap()
    refreshControls()
  }

  @objc private func allowTapped() {
    if manager.authorizationStatus == .notDetermined {
      manager.requestWhenInUseAuthorization()
    } else if let url = placeReminderSettingsURL() {
      UIApplication.shared.open(url)
    }
  }

  @objc private func cancelTapped() {
    stopObserving()
    dismiss(animated: true)
  }

  @objc private func saveTapped() {
    guard canEdit, authorized, let pin, let current = w.item(id), !current.trashed, !w.isReadOnly(id) else {
      refreshControls()
      return
    }
    w.update(id) {
      $0.placeAlert = PlaceAlert(
        latitude: pin.latitude, longitude: pin.longitude, radius: radius, leaving: leaving)
    }
    stopObserving()
    dismiss(animated: true)
  }

  @objc private func removeTapped() {
    guard canEdit, let current = w.item(id), !current.trashed, !w.isReadOnly(id) else {
      refreshControls()
      return
    }
    w.update(id) { $0.placeAlert = nil }
    stopObserving()
    dismiss(animated: true)
  }

  private func applicationBecameActive() {
    let next = placeReminderAuthorized(manager.authorizationStatus)
    let changed = next != authorized
    authorized = next
    refreshControls()
    if changed { w.recordsChanged() }
  }

  nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    Task { @MainActor [weak self] in
      guard let self else { return }
      let next = placeReminderAuthorized(self.manager.authorizationStatus)
      let changed = next != self.authorized
      self.authorized = next
      self.refreshControls()
      if changed { self.w.recordsChanged() }
    }
  }

  func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
    guard let circle = overlay as? MKCircle else { return MKOverlayRenderer(overlay: overlay) }
    let renderer = MKCircleRenderer(circle: circle)
    renderer.fillColor = HaruColors.statusActive.withAlphaComponent(0.18)
    renderer.strokeColor = HaruColors.statusActive.withAlphaComponent(0.7)
    renderer.lineWidth = 1.5
    return renderer
  }
}

#else

@MainActor final class PlaceReminderController: NSViewController, CLLocationManagerDelegate, MKMapViewDelegate {
  private let w: TaskList
  private let id: UUID
  private let manager = CLLocationManager()
  private let mapView = MKMapView()
  private let whenControl: NSSegmentedControl
  private let radiusSlider = NSSlider()
  private let radiusLabel = NSTextField(labelWithString: "")
  private let explanationLabel = NSTextField(wrappingLabelWithString: "")
  private let statusLabel = NSTextField(wrappingLabelWithString: "")
  private let authButton = NSButton()
  private let removeButton = NSButton()
  private let saveButton = NSButton()
  private var activeObserver: NSObjectProtocol?
  private var annotation: MKPointAnnotation?
  private var overlay: MKCircle?
  private var pin: CLLocationCoordinate2D?
  private var radius = 200
  private var leaving = false
  private var authorized = false
  private var canEdit = true
  private var hasCentered = false

  init(w: TaskList, row: Todo) {
    self.w = w
    self.id = row.id
    whenControl = NSSegmentedControl(
      labels: [String(localized: "Arriving"), String(localized: "Leaving")],
      trackingMode: .selectOne, target: nil, action: nil)
    super.init(nibName: nil, bundle: nil)
    if let alert = row.placeAlert {
      pin = CLLocationCoordinate2D(latitude: alert.latitude, longitude: alert.longitude)
      radius = min(2000, max(100, alert.radius))
      leaving = alert.leaving
    }
    canEdit = !row.trashed && !w.isReadOnly(row.id)
    manager.delegate = self
    manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    authorized = placeReminderAuthorized(manager.authorizationStatus)
    preferredContentSize = CGSize(width: 460, height: 680)
    title = String(localized: "Place reminder")
  }

  required init?(coder: NSCoder) { nil }

  override func loadView() {
    let root = DesktopSurface(HaruColors.surfaceBase)
    root.frame = NSRect(origin: .zero, size: preferredContentSize)
    view = root

    let stack = NSStackView()
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 12
    stack.translatesAutoresizingMaskIntoConstraints = false
    root.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
      stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
      stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
      stack.bottomAnchor.constraint(lessThanOrEqualTo: root.bottomAnchor, constant: -20),
    ])

    let prompt = NSTextField(labelWithString: String(localized: "Tap the map to choose a place"))
    prompt.font = HaruTypography.controlMedium
    prompt.textColor = HaruColors.textPrimary
    stack.addArrangedSubview(prompt)

    mapView.delegate = self
    mapView.wantsLayer = true
    mapView.layer?.cornerRadius = 10
    mapView.layer?.masksToBounds = true
    mapView.translatesAutoresizingMaskIntoConstraints = false
    mapView.setAccessibilityLabel(String(localized: "Map"))
    mapView.setAccessibilityHelp(String(localized: "Tap the map to choose a place"))
    let click = NSClickGestureRecognizer(target: self, action: #selector(mapClicked(_:)))
    mapView.addGestureRecognizer(click)
    stack.addArrangedSubview(mapView)
    mapView.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    mapView.heightAnchor.constraint(equalToConstant: 280).isActive = true

    whenControl.selectedSegment = leaving ? 1 : 0
    whenControl.target = self
    whenControl.action = #selector(whenChanged)
    whenControl.setAccessibilityLabel(String(localized: "When"))
    stack.addArrangedSubview(propertyLine(title: String(localized: "When"), control: whenControl))

    radiusSlider.minValue = 100
    radiusSlider.maxValue = 2000
    radiusSlider.doubleValue = Double(radius)
    radiusSlider.isContinuous = true
    radiusSlider.target = self
    radiusSlider.action = #selector(radiusChanged)
    radiusSlider.setAccessibilityLabel(String(localized: "Within"))
    radiusSlider.translatesAutoresizingMaskIntoConstraints = false
    radiusLabel.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .regular)
    radiusLabel.textColor = HaruColors.textSecondary
    radiusLabel.alignment = .right
    radiusLabel.translatesAutoresizingMaskIntoConstraints = false
    let radiusRow = NSStackView(views: [radiusSlider, radiusLabel])
    radiusRow.orientation = .horizontal
    radiusRow.alignment = .centerY
    radiusRow.spacing = 8
    radiusLabel.widthAnchor.constraint(equalToConstant: 58).isActive = true
    stack.addArrangedSubview(propertyLine(title: String(localized: "Within"), control: radiusRow))

    explanationLabel.stringValue = placeReminderExplanation()
    explanationLabel.font = HaruTypography.supporting
    explanationLabel.textColor = HaruColors.textSecondary
    explanationLabel.translatesAutoresizingMaskIntoConstraints = false
    stack.addArrangedSubview(explanationLabel)
    explanationLabel.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

    statusLabel.font = HaruTypography.supporting
    statusLabel.textColor = HaruColors.validationWarning
    statusLabel.translatesAutoresizingMaskIntoConstraints = false
    stack.addArrangedSubview(statusLabel)
    statusLabel.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

    authButton.title = String(localized: "Allow place reminders")
    authButton.image = NSImage(systemSymbolName: "location", accessibilityDescription: nil)
    authButton.imagePosition = .imageLeading
    authButton.bezelStyle = .rounded
    authButton.target = self
    authButton.action = #selector(allowTapped)
    stack.addArrangedSubview(authButton)

    removeButton.title = String(localized: "Remove reminder")
    removeButton.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
    removeButton.imagePosition = .imageLeading
    removeButton.bezelStyle = .rounded
    removeButton.contentTintColor = HaruColors.validationError
    removeButton.target = self
    removeButton.action = #selector(removeTapped)
    stack.addArrangedSubview(removeButton)

    let spacer = NSView()
    spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
    let cancelButton = NSButton(title: String(localized: "Cancel"), target: self, action: #selector(cancelTapped))
    cancelButton.bezelStyle = .rounded
    cancelButton.keyEquivalent = "\u{1b}"
    saveButton.title = String(localized: "Save")
    saveButton.bezelStyle = .rounded
    saveButton.bezelColor = HaruColors.primaryAction
    saveButton.contentTintColor = HaruColors.onPrimaryAction
    saveButton.keyEquivalent = "\r"
    saveButton.target = self
    saveButton.action = #selector(saveTapped)
    let footer = NSStackView(views: [spacer, cancelButton, saveButton])
    footer.orientation = .horizontal
    footer.alignment = .centerY
    footer.spacing = 8
    stack.addArrangedSubview(footer)
    footer.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

    activeObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
    ) { [weak self] _ in
      Task { @MainActor [weak self] in self?.applicationBecameActive() }
    }
    refreshMap()
    refreshControls()
  }

  override func viewDidAppear() {
    super.viewDidAppear()
    centerMapIfNeeded()
  }

  override func viewWillDisappear() {
    super.viewWillDisappear()
    stopObserving()
  }

  private func stopObserving() {
    if let activeObserver {
      NotificationCenter.default.removeObserver(activeObserver)
      self.activeObserver = nil
    }
  }

  private func propertyLine(title: String, control: NSView) -> NSStackView {
    let label = NSTextField(labelWithString: title)
    label.font = HaruTypography.propertyLabel
    label.textColor = HaruColors.textSecondary
    label.translatesAutoresizingMaskIntoConstraints = false
    label.widthAnchor.constraint(equalToConstant: HaruMetrics.propertyLabelWidth).isActive = true
    let line = NSStackView(views: [label, control])
    line.orientation = .horizontal
    line.alignment = .centerY
    line.spacing = 8
    line.translatesAutoresizingMaskIntoConstraints = false
    line.widthAnchor.constraint(equalToConstant: preferredContentSize.width - 40).isActive = true
    control.setContentHuggingPriority(.defaultLow, for: .horizontal)
    return line
  }

  private func centerMapIfNeeded() {
    guard !hasCentered else { return }
    hasCentered = true
    if let pin {
      let span = max(1000, Double(radius) * 6)
      mapView.setRegion(
        MKCoordinateRegion(center: pin, latitudinalMeters: span, longitudinalMeters: span), animated: false)
    } else {
      mapView.setRegion(
        MKCoordinateRegion(
          center: CLLocationCoordinate2D(latitude: 20, longitude: 0),
          span: MKCoordinateSpan(latitudeDelta: 100, longitudeDelta: 100)),
        animated: false)
    }
  }

  private func refreshMap() {
    if let annotation {
      mapView.removeAnnotation(annotation)
      self.annotation = nil
    }
    if let overlay {
      mapView.removeOverlay(overlay)
      self.overlay = nil
    }
    guard let pin else { return }
    let point = MKPointAnnotation()
    point.coordinate = pin
    point.title = String(localized: "Reminder")
    mapView.addAnnotation(point)
    annotation = point
    let circle = MKCircle(center: pin, radius: CLLocationDistance(radius))
    mapView.addOverlay(circle)
    overlay = circle
  }

  private func refreshControls() {
    let row = w.item(id)
    let status = manager.authorizationStatus
    authButton.isHidden = authorized
    statusLabel.isHidden = authorized
    if !authorized {
      statusLabel.stringValue = placeReminderPermissionDetail(status)
    } else if !canEdit {
      statusLabel.stringValue = String(localized: "This task is read-only.")
      statusLabel.isHidden = false
    } else {
      statusLabel.stringValue = ""
    }
    radiusLabel.stringValue = "\(radius) m"
    radiusSlider.doubleValue = Double(radius)
    radiusSlider.setAccessibilityValue("\(radius) m")
    whenControl.selectedSegment = leaving ? 1 : 0
    saveButton.isEnabled = canEdit && authorized && pin != nil
    removeButton.isHidden = row?.placeAlert == nil
    removeButton.isEnabled = canEdit
    mapView.setAccessibilityValue(pin.map {
      "\(String(format: "%.4f", $0.latitude)), \(String(format: "%.4f", $0.longitude))"
    })
  }

  @objc private func mapClicked(_ click: NSClickGestureRecognizer) {
    let coordinate = mapView.convert(click.location(in: mapView), toCoordinateFrom: mapView)
    guard CLLocationCoordinate2DIsValid(coordinate) else { return }
    pin = coordinate
    refreshMap()
    refreshControls()
  }

  @objc private func whenChanged() {
    leaving = whenControl.selectedSegment == 1
  }

  @objc private func radiusChanged() {
    radius = min(2000, max(100, Int((radiusSlider.doubleValue / 100).rounded()) * 100))
    refreshMap()
    refreshControls()
  }

  @objc private func allowTapped() {
    if manager.authorizationStatus == .notDetermined {
      manager.requestWhenInUseAuthorization()
    } else if let url = placeReminderSettingsURL() {
      NSWorkspace.shared.open(url)
    }
  }

  @objc private func cancelTapped() {
    closeSheet()
  }

  @objc private func saveTapped() {
    guard canEdit, authorized, let pin, let current = w.item(id), !current.trashed, !w.isReadOnly(id) else {
      refreshControls()
      return
    }
    w.update(id) {
      $0.placeAlert = PlaceAlert(
        latitude: pin.latitude, longitude: pin.longitude, radius: radius, leaving: leaving)
    }
    closeSheet()
  }

  @objc private func removeTapped() {
    guard canEdit, let current = w.item(id), !current.trashed, !w.isReadOnly(id) else {
      refreshControls()
      return
    }
    w.update(id) { $0.placeAlert = nil }
    closeSheet()
  }

  private func closeSheet() {
    stopObserving()
    if let window = view.window, let parent = window.sheetParent {
      parent.endSheet(window)
    } else {
      dismiss(nil)
    }
  }

  private func applicationBecameActive() {
    let next = placeReminderAuthorized(manager.authorizationStatus)
    let changed = next != authorized
    authorized = next
    refreshControls()
    if changed { w.recordsChanged() }
  }

  nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    Task { @MainActor [weak self] in
      guard let self else { return }
      let next = placeReminderAuthorized(self.manager.authorizationStatus)
      let changed = next != self.authorized
      self.authorized = next
      self.refreshControls()
      if changed { self.w.recordsChanged() }
    }
  }

  func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
    guard let circle = overlay as? MKCircle else { return MKOverlayRenderer(overlay: overlay) }
    let renderer = MKCircleRenderer(circle: circle)
    renderer.fillColor = HaruColors.statusActive.withAlphaComponent(0.18)
    renderer.strokeColor = HaruColors.statusActive.withAlphaComponent(0.7)
    renderer.lineWidth = 1.5
    return renderer
  }
}

#endif
#endif

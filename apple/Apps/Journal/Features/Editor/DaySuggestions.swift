#if os(iOS) && JOURNAL
  import HealthKit
  import Photos
  import UIKit

  /// Read-only day context for Journal review. Health and Photos results are
  /// displayed locally and never enter the persistence bridge or exports.
  @MainActor
  final class DaySuggestions: UIView {
    private let health = HKHealthStore()
    private var day: Date
    private var stepsTask: Task<Void, Never>?
    private var photosTask: Task<Void, Never>?
    private var generation = 0
    private var photoCells: [DayPhotoCell] = []

    private let contentStack = UIStackView()
    private let titleLabel = UILabel()
    private let privacyLabel = UILabel()
    private let stepsButton = UIButton(type: .system)
    private let photosButton = UIButton(type: .system)
    private let stepsLabel = UILabel()
    private let photoStatusLabel = UILabel()
    private let photoScroll = UIScrollView()
    private let photoStack = UIStackView()

    init(day: Date) {
      self.day = day
      super.init(frame: .zero)
      backgroundColor = HaruColors.surfaceSidebar
      layer.cornerRadius = 14
      layer.borderWidth = 1
      layer.borderColor = HaruColors.primaryTone(opacity: 0.08).cgColor

      titleLabel.font = .preferredFont(forTextStyle: .headline)
      titleLabel.textColor = HaruColors.textPrimary
      titleLabel.adjustsFontForContentSizeCategory = true
      titleLabel.numberOfLines = 0
      titleLabel.accessibilityTraits = .header

      privacyLabel.font = .preferredFont(forTextStyle: .caption1)
      privacyLabel.textColor = HaruColors.textSecondary
      privacyLabel.adjustsFontForContentSizeCategory = true
      privacyLabel.numberOfLines = 0
      privacyLabel.text = String(
        localized: "Preview only. Health and Photos data stay out of your entries and exports.")

      configure(stepsButton, title: String(localized: "Show steps from Health"), symbol: "figure.walk")
      stepsButton.addAction(
        UIAction { [weak self] _ in self?.loadSteps() }, for: .touchUpInside)
      configure(
        photosButton, title: String(localized: "Show photos taken this day"), symbol: "photo.on.rectangle")
      photosButton.addAction(
        UIAction { [weak self] _ in self?.loadPhotos() }, for: .touchUpInside)

      stepsLabel.font = .preferredFont(forTextStyle: .callout)
      stepsLabel.textColor = HaruColors.textPrimary
      stepsLabel.numberOfLines = 0
      stepsLabel.isHidden = true

      photoStatusLabel.font = .preferredFont(forTextStyle: .caption1)
      photoStatusLabel.textColor = HaruColors.textSecondary
      photoStatusLabel.numberOfLines = 0
      photoStatusLabel.isHidden = true

      photoScroll.showsHorizontalScrollIndicator = false
      photoScroll.translatesAutoresizingMaskIntoConstraints = false
      photoStack.axis = .horizontal
      photoStack.spacing = 8
      photoStack.translatesAutoresizingMaskIntoConstraints = false
      photoScroll.addSubview(photoStack)
      NSLayoutConstraint.activate([
        photoStack.topAnchor.constraint(equalTo: photoScroll.contentLayoutGuide.topAnchor),
        photoStack.leadingAnchor.constraint(equalTo: photoScroll.contentLayoutGuide.leadingAnchor),
        photoStack.trailingAnchor.constraint(equalTo: photoScroll.contentLayoutGuide.trailingAnchor),
        photoStack.bottomAnchor.constraint(equalTo: photoScroll.contentLayoutGuide.bottomAnchor),
        photoStack.heightAnchor.constraint(equalTo: photoScroll.frameLayoutGuide.heightAnchor),
      ])
      photoScroll.isHidden = true

      contentStack.axis = .vertical
      contentStack.spacing = 10
      contentStack.translatesAutoresizingMaskIntoConstraints = false
      for view in [
        titleLabel, privacyLabel, stepsButton, stepsLabel, photosButton, photoStatusLabel, photoScroll,
      ] {
        contentStack.addArrangedSubview(view)
      }
      addSubview(contentStack)
      NSLayoutConstraint.activate([
        contentStack.topAnchor.constraint(equalTo: topAnchor, constant: 14),
        contentStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
        contentStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
        contentStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
      ])
      updateTitle()
    }

    required init?(coder: NSCoder) { nil }

    deinit {
      stepsTask?.cancel()
      photosTask?.cancel()
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      if window == nil {
        cancelPending()
      } else {
        resume()
      }
    }

    private func configure(_ button: UIButton, title: String, symbol: String) {
      var config = UIButton.Configuration.tinted()
      config.title = title
      config.image = UIImage(systemName: symbol)
      config.imagePadding = 6
      config.cornerStyle = .medium
      config.baseForegroundColor = Kind.journal.tint
      config.baseBackgroundColor = Kind.journal.tint.withAlphaComponent(0.12)
      config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
        var result = incoming
        result.font = .preferredFont(forTextStyle: .subheadline)
        return result
      }
      button.configuration = config
      button.contentHorizontalAlignment = .leading
      button.accessibilityLabel = title
    }

    private func updateTitle() {
      let formatted = day.formatted(date: .abbreviated, time: .omitted)
      titleLabel.text = String(localized: "On \(formatted)")
    }

    func setDay(_ next: Date) {
      let calendar = Calendar.current
      guard !calendar.isDate(next, inSameDayAs: day) else { return }
      day = next
      cancelPending()
      stepsLabel.text = nil
      stepsLabel.isHidden = true
      photoStatusLabel.text = nil
      photoStatusLabel.isHidden = true
      for view in photoStack.arrangedSubviews { view.removeFromSuperview() }
      photoCells.removeAll()
      photoScroll.isHidden = true
      updateTitle()
    }

    func cancelPending() {
      stepsTask?.cancel()
      stepsTask = nil
      photosTask?.cancel()
      photosTask = nil
      generation &+= 1
      for cell in photoCells { cell.cancel() }
    }

    func resume() {
      for cell in photoCells { cell.loadIfNeeded() }
    }

    private func loadSteps() {
      stepsTask?.cancel()
      let target = day
      let token = generation
      let health = self.health
      stepsTask = Task { @MainActor [weak self] in
        let text = await Self.fetchSteps(for: target, health: health)
        guard let self, !Task.isCancelled, self.generation == token,
          Calendar.current.isDate(self.day, inSameDayAs: target)
        else { return }
        self.stepsLabel.text = text
        self.stepsLabel.isHidden = false
        self.stepsTask = nil
      }
    }

    private func loadPhotos() {
      photosTask?.cancel()
      let target = day
      let token = generation
      photosTask = Task { @MainActor [weak self] in
        let outcome = await Self.fetchPhotos(for: target)
        guard let self, !Task.isCancelled, self.generation == token,
          Calendar.current.isDate(self.day, inSameDayAs: target)
        else { return }
        self.applyPhotos(outcome.assets, status: outcome.status)
        self.photosTask = nil
      }
    }

    private func applyPhotos(_ assets: [PHAsset], status: String) {
      for cell in photoCells { cell.cancel() }
      for view in photoStack.arrangedSubviews { view.removeFromSuperview() }
      photoCells.removeAll()
      photoStatusLabel.text = status
      photoStatusLabel.isHidden = status.isEmpty
      photoScroll.isHidden = assets.isEmpty
      for asset in assets {
        let cell = DayPhotoCell(asset: asset)
        cell.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
          cell.widthAnchor.constraint(equalToConstant: 90),
          cell.heightAnchor.constraint(equalToConstant: 90),
        ])
        photoStack.addArrangedSubview(cell)
        photoCells.append(cell)
      }
      setNeedsLayout()
    }

    private static func fetchSteps(for day: Date, health: HKHealthStore) async -> String {
      guard HKHealthStore.isHealthDataAvailable(),
        let interval = Calendar.current.dateInterval(of: .day, for: day)
      else {
        return String(localized: "Health unavailable.")
      }
      let type = HKQuantityType(.stepCount)
      do {
        try await health.requestAuthorization(toShare: [], read: [type])
        let predicate = HKQuery.predicateForSamples(
          withStart: interval.start, end: interval.end, options: .strictStartDate)
        let query = HKStatisticsQueryDescriptor(
          predicate: .quantitySample(type: type, predicate: predicate), options: .cumulativeSum)
        let result = try await query.result(for: health)
        if let count = result?.sumQuantity()?.doubleValue(for: .count()) {
          let formatted = count.formatted(.number.precision(.fractionLength(0)))
          return String(localized: "\(formatted) steps")
        }
        return String(localized: "No steps available for this day.")
      } catch {
        return error.localizedDescription
      }
    }

    private static func fetchPhotos(for day: Date) async -> (assets: [PHAsset], status: String) {
      let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
      guard status == .authorized || status == .limited,
        let interval = Calendar.current.dateInterval(of: .day, for: day)
      else {
        return ([], String(localized: "Allow access to selected photos in Settings."))
      }
      let options = PHFetchOptions()
      options.predicate = NSPredicate(
        format: "creationDate >= %@ AND creationDate < %@", interval.start as NSDate,
        interval.end as NSDate)
      options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
      options.fetchLimit = 24
      let items = PHAsset.fetchAssets(with: .image, options: options)
      let assets = items.objects(at: IndexSet(integersIn: 0..<items.count))
      return (
        assets,
        assets.isEmpty
          ? String(localized: "No accessible photos for this day.")
          : String(localized: "Up to 24 photos. Only local previews are shown.")
      )
    }
  }

  @MainActor
  private final class DayPhotoCell: UIView {
    private let asset: PHAsset
    private let imageView = UIImageView()
    private let placeholderView = UIImageView(image: UIImage(systemName: "photo"))
    private var requestID: PHImageRequestID?
    private var token = 0

    init(asset: PHAsset) {
      self.asset = asset
      super.init(frame: .zero)
      backgroundColor = HaruColors.surfaceBase
      layer.cornerRadius = 8
      layer.borderWidth = 1
      layer.borderColor = HaruColors.primaryTone(opacity: 0.08).cgColor
      clipsToBounds = true

      imageView.contentMode = .scaleAspectFill
      imageView.clipsToBounds = true
      imageView.isHidden = true
      imageView.isUserInteractionEnabled = false
      imageView.isAccessibilityElement = false
      imageView.translatesAutoresizingMaskIntoConstraints = false
      addSubview(imageView)

      placeholderView.contentMode = .center
      placeholderView.tintColor = HaruColors.textTertiary
      placeholderView.isUserInteractionEnabled = false
      placeholderView.isAccessibilityElement = false
      placeholderView.translatesAutoresizingMaskIntoConstraints = false
      addSubview(placeholderView)

      NSLayoutConstraint.activate([
        imageView.topAnchor.constraint(equalTo: topAnchor),
        imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
        imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
        imageView.bottomAnchor.constraint(equalTo: bottomAnchor),
        placeholderView.topAnchor.constraint(equalTo: topAnchor),
        placeholderView.leadingAnchor.constraint(equalTo: leadingAnchor),
        placeholderView.trailingAnchor.constraint(equalTo: trailingAnchor),
        placeholderView.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
      isAccessibilityElement = true
      accessibilityTraits = .image
      if let date = asset.creationDate {
        let formatted = date.formatted(date: .abbreviated, time: .omitted)
        accessibilityLabel = String(localized: "Photo taken on \(formatted)")
      } else {
        accessibilityLabel = String(localized: "Photo preview")
      }
    }

    required init?(coder: NSCoder) { nil }

    deinit {
      if let requestID, requestID != 0 {
        PHImageManager.default().cancelImageRequest(requestID)
      }
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      if window == nil {
        cancel()
      } else {
        loadIfNeeded()
      }
    }

    func cancel() {
      token &+= 1
      if let requestID, requestID != 0 {
        PHImageManager.default().cancelImageRequest(requestID)
      }
      requestID = nil
      imageView.image = nil
      imageView.isHidden = true
      placeholderView.isHidden = false
    }

    func loadIfNeeded() {
      guard imageView.image == nil, requestID == nil else { return }
      token &+= 1
      let expected = token
      let options = PHImageRequestOptions()
      options.isNetworkAccessAllowed = false
      requestID = PHImageManager.default().requestImage(
        for: asset,
        targetSize: CGSize(width: 200, height: 200),
        contentMode: .aspectFill,
        options: options
      ) { [weak self] picture, info in
        if (info?[PHImageCancelledKey] as? Bool) == true || info?[PHImageErrorKey] != nil { return }
        Task { @MainActor [weak self] in
          guard let self, expected == self.token, let picture else { return }
          self.imageView.image = picture
          self.imageView.isHidden = false
          self.placeholderView.isHidden = true
        }
      }
    }
  }
#endif

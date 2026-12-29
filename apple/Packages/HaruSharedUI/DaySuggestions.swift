#if os(iOS) && JOURNAL
  import SwiftUI
  import Photos
  import HealthKit

  // Day-scoped, read-only context. Never pass Health or Photos results to
  // the persistence bridge. The attachment picker remains a separate action.
  @MainActor private final class Suggestions: ObservableObject {
    @Published var steps: String?
    @Published var photos: [PHAsset] = []
    @Published var photoStatus: String?
    let health = HKHealthStore()
    func loadSteps(_ day: Date) async {
      guard HKHealthStore.isHealthDataAvailable(),
        let interval = Calendar.current.dateInterval(of: .day, for: day)
      else {
        steps = "Health unavailable."
        return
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
          steps = count.formatted(.number.precision(.fractionLength(0))) + " steps"
        } else {
          steps = "No steps available for this day."
        }
      } catch { steps = error.localizedDescription }
    }
    func loadPhotos(_ day: Date) async {
      let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
      guard status == .authorized || status == .limited,
        let interval = Calendar.current.dateInterval(of: .day, for: day)
      else {
        photoStatus = "Allow access to selected photos in Settings."
        return
      }
      let options = PHFetchOptions()
      options.predicate = NSPredicate(
        format: "creationDate >= %@ AND creationDate < %@", interval.start as NSDate,
        interval.end as NSDate)
      options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
      options.fetchLimit = 24
      let items = PHAsset.fetchAssets(with: .image, options: options)
      photos = items.objects(at: IndexSet(integersIn: 0..<items.count))
      photoStatus =
        photos.isEmpty
        ? "No accessible photos for this day." : "Up to 24 photos. Only local previews are shown."
    }
  }
  private struct PhotoSuggestion: View {
    let asset: PHAsset
    @SwiftUIState private var image: UIImage?
    @SwiftUIState private var request: PHImageRequestID?
    var body: some View {
      Group {
        if let image {
          Image(uiImage: image).resizable().scaledToFill()
        } else {
          Image(systemName: "photo")
        }
      }.frame(width: 90, height: 90).clipped()
        .onAppear {
          let options = PHImageRequestOptions()
          options.isNetworkAccessAllowed = false
          request = PHImageManager.default().requestImage(
            for: asset, targetSize: CGSize(width: 200, height: 200), contentMode: .aspectFill,
            options: options
          ) { picture, _ in
            DispatchQueue.main.async { if request != nil { image = picture } }
          }
        }.onDisappear {
          if let request { PHImageManager.default().cancelImageRequest(request) }
          request = nil
          image = nil
        }
    }
  }
  private typealias SwiftUIState<Value> = SwiftUI.State<Value>
  struct DaySuggestions: View {
    let day: Date
    @StateObject private var state = Suggestions()
    var body: some View {
      Section("On " + day.formatted(date: .abbreviated, time: .omitted)) {
        Text("Preview only. Health and Photos data stay out of your entries and exports.").font(
          .caption)
        HaruButton("Show steps from Health") { Task { await state.loadSteps(day) } }
        if let steps = state.steps { Text(steps) }
        HaruButton("Show photos taken this day") { Task { await state.loadPhotos(day) } }
        if let status = state.photoStatus { Text(status).font(.caption) }
        if !state.photos.isEmpty {
          ScrollView(.horizontal) {
            LazyHStack {
              ForEach(state.photos, id: \.localIdentifier) { PhotoSuggestion(asset: $0) }
            }
          }
        }
      }
    }
  }
#endif

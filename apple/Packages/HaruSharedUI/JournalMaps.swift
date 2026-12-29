#if JOURNAL
  import MapKit
  import SwiftUI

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

  private enum MapDateFilter: String, CaseIterable, Identifiable {
    case allTime = "All time"
    case thisMonth = "This month"
    case thisYear = "This year"
    case custom = "Custom"
    var id: String { rawValue }
  }

  struct JournalMaps: View {
    @ObservedObject var w: Diary
    let open: (Entry) -> Void

    @SwiftUI.State private var dateFilter: MapDateFilter = .allTime
    @SwiftUI.State private var customStart = Calendar.current.date(byAdding: .month, value: -3, to: Date()) ?? Date()
    @SwiftUI.State private var customEnd = Date()
    @SwiftUI.State private var cameraPosition: MapCameraPosition = .automatic
    @SwiftUI.State private var currentSpan = MKCoordinateSpan(latitudeDelta: 8, longitudeDelta: 8)
    @SwiftUI.State private var selectedCluster: MemoryCluster?

    private var memories: [MappedMemory] {
      let cal = Calendar.current
      let now = Date()
      let entries = w.scopedEntries.filter { entry in
        switch dateFilter {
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
            ))
        }
      }
      return result
    }

    /// Simple grid-based clustering driven by the visible map span.
    private func clusters(_ memories: [MappedMemory]) -> [MemoryCluster] {
      let latStep = max(currentSpan.latitudeDelta / 12.0, 0.002)
      let lonStep = max(currentSpan.longitudeDelta / 12.0, 0.002)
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

    var body: some View {
      let memories = self.memories
      VStack(spacing: 0) {
        // Date range filter bar
        VStack(alignment: .leading, spacing: 8) {
          HStack(spacing: 8) {
            HaruSegmentedTabs(
              items: MapDateFilter.allCases.map { .init($0, title: $0.rawValue) },
              selection: $dateFilter,
              tint: Kind.journal.tint,
              expand: true
            )
          }

          HStack(spacing: 8) {
            if dateFilter == .custom {
              HaruDateRangePicker(
                label: "Date range",
                range: min(customStart, customEnd)...max(customStart, customEnd),
                variant: .subtle,
                scale: .compact,
                popoverID: "journal-map-date-range"
              ) { picked in
                customStart = picked.lowerBound
                customEnd = picked.upperBound
              }
            }
            Spacer()
            Text(memories.count == 1 ? "1 pinned entry" : "\(memories.count) pinned entries")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)

        Divider()

        if memories.isEmpty {
          ContentUnavailableView(
            "No Mapped Entries",
            systemImage: "map",
            description: Text(
              "Add a location to any entry using the Location dropdown. Haru never tracks your location in the background."
            )
          )
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
          ZStack(alignment: .bottomTrailing) {
            Map(position: $cameraPosition) {
              ForEach(clusters(memories)) { cluster in
                Annotation(
                  cluster.isCluster ? "\(cluster.items.count) entries" : cluster.items[0].place.name,
                  coordinate: cluster.coordinate
                ) {
                  Button {
                    if cluster.isCluster && currentSpan.latitudeDelta > 0.05 {
                      // Zoom into cluster
                      let nextSpan = MKCoordinateSpan(
                        latitudeDelta: max(currentSpan.latitudeDelta * 0.35, 0.01),
                        longitudeDelta: max(currentSpan.longitudeDelta * 0.35, 0.01)
                      )
                      withAnimation(.snappy(duration: 0.25)) {
                        cameraPosition = .region(
                          MKCoordinateRegion(center: cluster.coordinate, span: nextSpan))
                      }
                    }
                    selectedCluster = cluster
                  } label: {
                    if cluster.isCluster {
                      Text("\(cluster.items.count)")
                        .font(.caption.bold().monospacedDigit())
                        .foregroundStyle(HaruColors.onPrimaryAction)
                        .frame(width: 30, height: 30)
                        .background(Kind.journal.stamp, in: Circle())
                        .overlay(Circle().stroke(HaruColors.onDarkSurface, lineWidth: 2))
                        .shadow(radius: 2)
                    } else {
                      Image(systemName: "mappin.circle.fill")
                        .font(.title2)
                        .foregroundStyle(Kind.journal.tint, HaruColors.onPrimaryAction)
                        .shadow(radius: 2)
                    }
                  }
                  .buttonStyle(.plain)
                  .haruTooltip(cluster.isCluster ? "Show entries" : "Open entry")
                }
              }
            }
            .onMapCameraChange(frequency: .onEnd) { context in
              currentSpan = context.region.span
            }

            // Selected pin / cluster preview card
            if let cluster = selectedCluster {
              previewCard(for: cluster)
                .padding(16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
          }
        }
      }
      .background(Paper())
      .onChange(of: w.journalID) {
        selectedCluster = nil
        cameraPosition = .automatic
      }
      .onChange(of: dateFilter) {
        selectedCluster = nil
      }
    }

    private func previewCard(for cluster: MemoryCluster) -> some View {
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          if cluster.isCluster {
            Text("\(cluster.items.count) entries nearby")
              .font(.subheadline.weight(.semibold))
          } else {
            Label(cluster.items[0].place.name, systemImage: "mappin.and.ellipse")
              .font(.subheadline.weight(.semibold))
              .foregroundStyle(Kind.journal.tint)
              .lineLimit(1)
          }
          Spacer()
          Button {
            selectedCluster = nil
          } label: {
            Image(systemName: "xmark.circle.fill")
              .foregroundStyle(.secondary)
          }
          .buttonStyle(.plain)
          .haruTooltip(String(localized: "Clear search"))
        }

        ScrollView {
          VStack(alignment: .leading, spacing: 8) {
            ForEach(cluster.items.prefix(8)) { item in
              VStack(alignment: .leading, spacing: 4) {
                HStack {
                  Text(item.entry.name)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                  Spacer()
                  Text(item.entry.date.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }

                let excerpt = item.entry.cleanPreview()
                if !excerpt.isEmpty {
                  Text(excerpt)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                }

                HStack(spacing: 8) {
                  HaruButton("Open Entry") {
                    open(item.entry)
                  }
                  .buttonStyle(.borderedProminent)
                  .controlSize(.small)

                  HStack(spacing: 4) {
                    Button {
                      MapProviderAdapter.open(item.place)
                    } label: {
                      Label("Open in \(MapProviderAdapter.preferredProvider.displayName)", systemImage: "arrow.up.right.square")
                        .font(.caption)
                    }
                    .haruTooltip(String(localized: "Open in \(MapProviderAdapter.preferredProvider.displayName)"))
                    .accessibilityLabel("Open in \(MapProviderAdapter.preferredProvider.displayName)")
                    HaruActionPopover {
                      ForEach(ExternalMapProvider.allCases) { provider in
                        HaruButton("Open in \(provider.displayName)", systemImage: provider.systemImage) {
                          MapProviderAdapter.open(item.place, provider: provider)
                        }
                      }
                    } label: {
                      Image(systemName: "chevron.down").font(.caption)
                    }
                    .haruTooltip(String(localized: "Choose map app"))
                    .accessibilityLabel("Choose map app")
                  }
                  .buttonStyle(.bordered)
                  .controlSize(.small)
                }
                .padding(.top, 2)
              }
              .padding(10)
              .frame(maxWidth: .infinity, alignment: .leading)
              .background(Paper(), in: .rect(cornerRadius: 10))
            }
          }
        }
        .frame(maxHeight: cluster.isCluster ? 260 : 140)
      }
      .padding(14)
      .frame(width: 340)
      .background(.regularMaterial, in: .rect(cornerRadius: 14))
      .overlay(
        RoundedRectangle(cornerRadius: 14).stroke(HaruColors.primaryTone(opacity: 0.1), lineWidth: 1)
      )
      .shadow(color: HaruColors.blackOverlay(opacity: 0.12), radius: 12, y: 4)
    }
  }
#endif

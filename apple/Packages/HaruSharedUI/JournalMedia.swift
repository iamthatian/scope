#if JOURNAL
  import SwiftUI
  import UniformTypeIdentifiers

  struct JournalMediaItem: Identifiable {
    let id: String
    let entry: Entry
    let key: String
    let name: String
    let kind: AttachmentKind
    let bytes: Int?
    let recordID: String?
  }

  private enum MediaTypeFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case photos = "Photos"
    case videos = "Videos"
    case audio = "Audio"
    case files = "Files"

    var id: String { rawValue }

    func matches(_ kind: AttachmentKind) -> Bool {
      switch self {
      case .all: true
      case .photos: kind == .image
      case .videos: kind == .video
      case .audio: kind == .audio
      case .files: kind == .pdf || kind == .file || kind == .sealed
      }
    }
  }

  struct JournalMedia: View {
    @ObservedObject var w: Diary
    let open: (Entry) -> Void

    @SwiftUI.State private var typeFilter: MediaTypeFilter = .all
    @SwiftUI.State private var query = ""
    @SwiftUI.State private var tileSize: Double = 156
    @SwiftUI.State private var showFilenames = false
    @SwiftUI.State private var recognized = [String: String]()
    @StateObject private var thumbnails = GalleryThumbnails()
    @StateObject private var presenter = AttachmentPresenter<Entry>()

    private var indexedItems: [JournalMediaItem] {
      if let cached = w.mediaCache { return cached }
      var list: [JournalMediaItem] = []
      for entry in w.scopedEntries where entry.hasAnyAttachments {
        var seenKeys = Set<String>()
        for att in entry.orderedAttachments {
          seenKeys.insert(att.key)
          list.append(
            JournalMediaItem(
              id: "\(entry.id.uuidString):\(att.id)",
              entry: entry,
              key: att.key,
              name: att.name,
              kind: att.kind,
              bytes: att.bytes,
              recordID: att.id))
        }
        for span in Writing.spans(entry.body) {
          guard let key = span.fileKey, !seenKeys.contains(key) else { continue }
          let name = span.fileName(in: entry.body) ?? "Attachment"
          let ext = (name as NSString).pathExtension.lowercased()
          let uti = UTType(filenameExtension: ext)
          let kind: AttachmentKind =
            ext == "harusealed"
            ? .sealed
            : uti?.conforms(to: .image) == true
              ? .image
              : uti?.conforms(to: .video) == true
                ? .video
                : uti?.conforms(to: .pdf) == true
                  ? .pdf
                  : uti?.conforms(to: .audio) == true ? .audio : .file
          list.append(
            JournalMediaItem(
              id: "\(entry.id.uuidString):legacy:\(span.start)",
              entry: entry,
              key: key,
              name: name,
              kind: kind,
              bytes: nil,
              recordID: nil))
        }
      }
      w.mediaCache = list
      return list
    }

    private var allItems: [JournalMediaItem] {
      let searching = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      return indexedItems.filter { item in
        guard typeFilter.matches(item.kind) else { return false }
        guard searching else { return true }
        let ocr = recognized[item.key] ?? ""
        return Writing.occurrence(query, in: item.entry.name + "\n" + item.name + "\n" + ocr) != nil
      }
    }

    var body: some View {
      let items = allItems
      let visualItems = items.filter { $0.kind == .image || $0.kind == .video }
      let otherItems = items.filter { $0.kind != .image && $0.kind != .video }
      VStack(spacing: 0) {
        // Filter & thumbnail controls bar (compact 2-row layout for explorer column)
        VStack(alignment: .leading, spacing: 8) {
          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
              ForEach(MediaTypeFilter.allCases) { filter in
                let active = typeFilter == filter
                Button {
                  typeFilter = filter
                } label: {
                  Text(filter.rawValue)
                    .font(.caption.weight(active ? .semibold : .regular))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .foregroundStyle(active ? HaruColors.onPrimaryAction : .primary)
                    .background(
                      active ? Kind.journal.stamp : HaruColors.primaryTone(opacity: 0.06),
                      in: Capsule()
                    )
                }
                .buttonStyle(.plain)
                .haruTooltip(filter.rawValue)
              }
            }
          }

          HStack(spacing: 8) {
            HStack(spacing: 6) {
              Image(systemName: "magnifyingglass")
                .font(.caption)
                .foregroundStyle(.secondary)
              TextField("Search media…", text: $query)
                .textFieldStyle(.plain)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(.quaternary.opacity(0.45), in: .rect(cornerRadius: 8))

            #if os(macOS)
              HStack(spacing: 4) {
                Image(systemName: "square.grid.3x3")
                  .font(.caption)
                  .foregroundStyle(.secondary)
                HaruSlider(
                  title: "Thumbnail size", value: tileSize, in: 100...220,
                  showsHeader: false, onPreview: { tileSize = $0 }
                ) { tileSize = $0 }
                .frame(width: 72)
              }
            #endif

            Toggle("Filenames", isOn: $showFilenames)
              .toggleStyle(.button)
              .controlSize(.small)
          }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)

        Divider()

        if items.isEmpty {
          ContentUnavailableView(
            query.isEmpty ? "No Media" : "No Matching Media",
            systemImage: "photo.on.rectangle.angled",
            description: Text(
              query.isEmpty
                ? "Photos, videos, recordings, and files from your entries appear here."
                : "Try a different search query or media filter."
            )
          )
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
          ScrollView {
            VStack(alignment: .leading, spacing: 20) {
              if !visualItems.isEmpty {
                LazyVGrid(
                  columns: [GridItem(.adaptive(minimum: tileSize, maximum: tileSize + 56), spacing: 12)],
                  spacing: 12
                ) {
                  ForEach(visualItems) { item in
                    mediaTile(item)
                  }
                }
              }

              if !otherItems.isEmpty {
                LazyVStack(alignment: .leading, spacing: 8) {
                  if !visualItems.isEmpty {
                    Text("Audio & Files")
                      .font(.headline)
                      .foregroundStyle(.secondary)
                  }
                  ForEach(otherItems) { item in
                    fileRow(item)
                  }
                }
              }
            }
            .padding(18)
          }
        }
      }
      .background(Paper())
      .attachmentPresenter(presenter, library: w, rowID: w.items.first?.id ?? UUID())
      .onAppear { loadRecognizedText() }
    }

    private func mediaTile(_ item: JournalMediaItem) -> some View {
      let caption = showFilenames ? item.name : item.entry.name
      return GalleryThumbnail(
        library: w,
        cache: thumbnails,
        rowID: item.entry.id,
        key: item.key,
        subtitle: caption
      ) {
        presenter.presentPreview(key: item.key, name: item.name, library: w, rowID: item.entry.id)
      }
      .haruContextMenu {
        HaruButton("Quick Look", systemImage: "eye") {
          presenter.presentPreview(key: item.key, name: item.name, library: w, rowID: item.entry.id)
        }
        HaruButton("Open Entry", systemImage: "arrow.up.right.square") {
          open(item.entry)
        }
        HaruButton("Save a Copy…", systemImage: "square.and.arrow.down") {
          presenter.saveCopy(key: item.key, name: item.name, library: w, rowID: item.entry.id)
        }
        if let recordID = item.recordID {
          Divider()
          HaruButton("Delete Attachment", systemImage: "trash", role: .destructive) {
            w.deleteAttachment(recordID, from: item.entry.id)
          }
        }
      }
    }

    private func fileRow(_ item: JournalMediaItem) -> some View {
      HStack(spacing: 12) {
        Image(systemName: icon(for: item.kind))
          .font(.title3)
          .foregroundStyle(item.kind == .sealed ? HaruColors.statusWaiting : Kind.journal.tint)
          .frame(width: 28)

        VStack(alignment: .leading, spacing: 2) {
          Text(showFilenames ? item.name : item.entry.name)
            .font(.subheadline.weight(.medium))
            .lineLimit(1)
          let meta = [
            item.entry.date.formatted(date: .abbreviated, time: .shortened),
            AttachmentFactory.byteSubtitle(item.bytes),
          ].filter { !$0.isEmpty }.joined(separator: " · ")
          Text(meta)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }

        Spacer(minLength: 0)

        Button {
          presenter.presentPreview(key: item.key, name: item.name, library: w, rowID: item.entry.id)
        } label: {
          Image(systemName: item.kind == .sealed ? "lock.open" : "eye")
        }
        .buttonStyle(.borderless)
        .haruTooltip(String(localized: "Quick Look"))

        Button {
          open(item.entry)
        } label: {
          Image(systemName: "arrow.up.right.square")
        }
        .buttonStyle(.borderless)
        .haruTooltip(String(localized: "Open Entry"))
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 9)
      .background(Paper(sidebar: true), in: .rect(cornerRadius: 10))
      .overlay(
        RoundedRectangle(cornerRadius: 10).stroke(HaruColors.primaryTone(opacity: 0.07), lineWidth: 1)
      )
      .haruContextMenu {
        HaruButton("Quick Look", systemImage: "eye") {
          presenter.presentPreview(key: item.key, name: item.name, library: w, rowID: item.entry.id)
        }
        HaruButton("Open Entry", systemImage: "arrow.up.right.square") {
          open(item.entry)
        }
        HaruButton("Save a Copy…", systemImage: "square.and.arrow.down") {
          presenter.saveCopy(key: item.key, name: item.name, library: w, rowID: item.entry.id)
        }
      }
    }

    private func icon(for kind: AttachmentKind) -> String {
      switch kind {
      case .image: "photo"
      case .pdf: "doc.richtext"
      case .audio: "waveform"
      case .video: "film"
      case .sealed: "lock.doc"
      case .file: "doc"
      }
    }

    private func loadRecognizedText() {
      for item in allItems where recognized[item.key] == nil {
        if let req = try? Storage.Request(w.kind, .recognized(name: item.key)),
          let text = try? Storage.perform(req, as: String.self).name
        {
          recognized[item.key] = text
        }
      }
    }
  }
#endif

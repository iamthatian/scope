import AppKit
import SwiftUI

@main struct JournalTrackingCheck {
  @MainActor static func main() async throws {
    precondition(
      ProcessInfo.processInfo.environment["HARU_TEST_DIR"]?.hasPrefix("/tmp/haru-tracking.") == true
    )
    _ = NSApplication.shared
    precondition(JournalLocationAccess(.notDetermined) == .ask)
    precondition(JournalLocationAccess(.denied) == .settings)
    precondition(JournalLocationAccess(.restricted) == .settings)
    precondition(JournalLocationAccess(.authorizedAlways) == .locate)
    print("PASS Journal location permission routing")
    let diary = Diary()
    let tracking = JournalTracking(w: diary)
    tracking.add("산책", "habit", Date())
    tracking.add("산책", "habit", Date())
    tracking.add("Birthday", "annual", Date())
    tracking.add("Flight", "countdown", Date())
    let fresh = Diary()
    precondition(fresh.items.filter { $0.tracking == "habit" }.count == 1)
    precondition(Set(fresh.items.compactMap(\.tracking)) == ["habit", "annual", "countdown"])
    let original = fresh.journalCounts.total
    var entry = Entry(date: Date())
    entry.collectionID = "first"
    fresh.items.append(entry)
    precondition(fresh.journalCounts.total == original + 1)
    precondition(fresh.journalCounts.byJournal["first"] == 1)
    let last = fresh.items.count - 1
    fresh.items[last].collectionID = "second"
    precondition(fresh.journalCounts.byJournal["first"] == nil)
    precondition(fresh.journalCounts.byJournal["second"] == 1)
    fresh.items[last].trashed = true
    precondition(fresh.journalCounts.total == original && fresh.journalCounts.byJournal["second"] == nil)
    let input = try JSONSerialization.data(withJSONObject: [
      "action": "tracking", "today": "2026-12-27",
      "rows": [
        ["name": "산책", "day": "2026-12-27", "tracking": "habit"],
        ["id": UUID().uuidString, "day": "2000-01-01", "tracking": "annual"],
      ],
    ])
    let output = haruCommand(input: String(decoding: input, as: UTF8.self))
    let report = try JSONDecoder().decode(JournalTracking.Report.self, from: Data(output.utf8))
    precondition(report.habits.first?.streak == 1 && report.dates.first?.days == 5)
    print("PASS Journal check-in deduplication, reload, annual rollover and countdown")

    let page = Entry(date: Date(), body: "Draft before editing")
    fresh.save(page)
    guard let stored = fresh.item(page.id), stored.revision > 0 else { fatalError("Missing test page") }
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 320, pixelsHigh: 160,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
      bytesPerRow: 0, bitsPerPixel: 0)!
    let bytes = bitmap.representation(using: .png, properties: [:])!
    let attachment = try fresh.addAttachment(bytes, named: "Fixture.png", to: page.id)
    async let thumbnail = EntryThumbnail.load(attachment.key, id: page.id, from: fresh, scale: 2)
    fresh.setMoods([MoodObservation(mood: "Calm", recordedAt: Date())], for: stored)
    fresh.setActivities(["Walk", "walk"], for: stored)
    let image = await thumbnail
    precondition(image?.width == 88 && image?.height == 44)
    let failed = await EntryThumbnail.load("missing", id: page.id, from: fresh, scale: 2)
    precondition(failed == nil)
    print("PASS thumbnail downsampling and missing media during metadata edits")

    // Reopen in the same main-actor turn, before the first completion can
    // enqueue the newer snapshot. Both edits must reach storage in order.
    fresh.updateBodyAndEmbeds("First edit", embeds: [], for: page.id)
    let composed = "하루 👩🏽‍💻 שלום"
    fresh.updateBodyAndEmbeds(composed, embeds: [], for: page.id)
    precondition(fresh.hasPendingDocumentWrites)
    let reader = Diary()
    precondition(reader.item(page.id)?.body == composed && !fresh.hasPendingDocumentWrites)
    precondition(reader.item(page.id)?.revision == fresh.item(page.id)?.revision)
    fresh.updateBodyAndEmbeds("Next edit", embeds: [], for: page.id)
    reader.reload()
    precondition(reader.item(page.id)?.body == "Next edit" && !fresh.hasPendingDocumentWrites)
    print("PASS immediate reopen and reload after coalesced document writes")

    fresh.injectNextDocumentWriteFailure = "SQLITE_BUSY: Journal draft fixture"
    fresh.updateBodyAndEmbeds("Recovered draft", embeds: [], for: page.id)
    fresh.flushDocumentWrites()
    precondition(fresh.hasDrafts)
    fresh.reload()
    precondition(fresh.item(page.id)?.body == "Recovered draft")
    fresh.retry()
    precondition(!fresh.hasDrafts, fresh.error ?? "Failed retry")
    fresh.setPlaces([PlaceEntry(name: "Park", latitude: 12.5, longitude: 23.5, recordedAt: Date())], for: stored)
    let reopened = Diary()
    guard let saved = reopened.item(page.id) else { fatalError("Missing recovered page") }
    precondition(saved.body == "Recovered draft" && saved.resolvedMoods.first?.mood == "Calm")
    precondition(saved.activities == ["Walk"] && saved.resolvedPlaces.first?.name == "Park")
    precondition(saved.attachments?[attachment.id]?.key == attachment.key)
    print("PASS failed write, reload, draft retry and metadata with attached media")
  }
}

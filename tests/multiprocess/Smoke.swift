import AVFoundation
import AppKit
import ImageIO
import PDFKit

@main struct Smoke {
  @MainActor static func main() throws {
    guard let root = ProcessInfo.processInfo.environment["HARU_TEST_DIR"],
      root.contains("/haru-smoke.")
    else { fatalError("Use check.sh") }
    let mode = CommandLine.arguments[1]
    let library = AppModel()
    precondition(library.ready)
    #if NOTES
      if mode == "suggestions" {
        _ = NSApplication.shared
        let note = Note(body: "🌱\n/제목")
        library.save(note)
        let editor = ListTextView(usingTextLayoutManager: true)
        editor.isRichText = false
        editor.allowsUndo = true
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 450, height: 320),
          styleMask: [.titled], backing: .buffered, defer: false)
        let container = NSView(frame: editor.frame)
        window.contentView = container
        editor.frame = container.bounds
        container.addSubview(editor)
        window.makeFirstResponder(editor)
        editor.string = note.body
        editor.setSelectedRange(NSRange(location: note.body.utf16.count, length: 0))
        let picker = EditorSuggestions()
        picker.configure(library, id: note.id)
        picker.selection = { (editor.string, editor.selectedRange()) }
        picker.position = { [weak picker] in picker?.present(editor) }
        picker.apply = { _ = editor.applyEdit($0) }
        picker.changed()
        precondition(container.subviews.count == 2 && window.firstResponder === editor)
        precondition(picker.handle(.cancel) && editor.string == note.body)
        precondition(container.subviews.count == 1 && !picker.handle(.accept))
        picker.changed()
        precondition(picker.handle(.down))
        let undo = editor.undoManager!
        undo.beginUndoGrouping()
        precondition(picker.handle(.accept))
        undo.endUndoGrouping()
        precondition(editor.string == "🌱\n## " && editor.selectedRange().location == 6)
        undo.undo()
        precondition(editor.string == note.body)
        editor.setSelectedRange(NSRange(location: note.body.utf16.count, length: 0))
        picker.changed()
        var remote = library.item(note.id)!
        remote.body = "Remote"
        library.save(remote)
        _ = picker.handle(.accept)
        precondition(editor.string == note.body && library.item(note.id)?.body == "Remote")
        return
      }
    #endif
    #if TASKS
      if mode == "intelligentInput" {
        #if DEBUG
        let status = InputPlan.calendarProbe()
        print(status)
        precondition(status.hasPrefix("PASS"), status)
        #endif
        let tag = InputOption(kind: "tag", id: "dev", name: "개발", domain: .tasks)
        let completion = InputPlan.read("📝 #ㄱㅂ", .tasks, "capture", [tag])
        precondition(completion?.matches.first?.id == "dev" && completion?.start == 3)
        library.create("Report !1 내일 오후 3시 for 45min remind me 10min before")
        let reopened = AppModel()
        guard let task = reopened.items.first(where: { $0.title == "Report" }),
          let planned = task.planned, let reminder = task.reminder else {
          fatalError(library.error ?? "Missing task details")
        }
        precondition(task.priority == 3 && task.duration == 45)
        precondition(Calendar.current.isDateInTomorrow(planned))
        precondition(planned.timeIntervalSince(reminder) == 600)
        library.create("Weekly cada lunes a las 15:30 recuérdame 10 minutos antes")
        guard let weekly = AppModel().items.first(where: { $0.title == "Weekly" }),
          let start = weekly.planned, let alert = weekly.reminder else {
          fatalError(library.error ?? "Missing recurring task")
        }
        precondition(weekly.recurrence?.unit == "week" && weekly.recurrence?.days == 1)
        precondition(Calendar.current.component(.weekday, from: start) == 2)
        precondition(start.timeIntervalSince(alert) == 600)
        library.ignoredInput = [5]
        library.create("Read tomorrow !low")
        precondition(AppModel().items.contains { $0.title == "Read tomorrow" && $0.priority == 1 })
        print("PASS native task capture, dismissal, Korean completion and persisted metadata")
        return
      }
    #endif
    if mode == "paragraph" {
      _ = NSApplication.shared
      let row = try library.captureText([TextCapture(body: "Title\n한글 🌱")])
      let anchor = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
      let edit = Writing.edit("linkBlock", text: row.body,
        selection: NSRange(location: row.body.utf16.count, length: 0), label: anchor)!
      precondition(edit.anchor == anchor)
      let moved = "Above\n" + edit.body
      library.binding(row, \.body).wrappedValue = moved
      let other = AppModel()
      let link = URL(string: row.referenceText + "#" + anchor)!
      let reopened = other.resolve(link)!
      precondition(reopened.id == row.id && reopened.body == moved)
      let selection = other.requestedBlock(row.id, in: reopened.body)!
      precondition((moved as NSString).substring(with: selection).hasSuffix("한글 🌱"))
      precondition(other.requestedBlock(row.id, in: reopened.body) == nil)
      other.binding(reopened, \.body).wrappedValue = moved + "\n" + moved
      precondition(AppModel().resolve(link) == nil)
      print("PASS", library.kind, "paragraph navigation after reopen, move and duplication")
      return
    }
    if mode == "migrateText" {
      let folder = URL(fileURLWithPath:root).appendingPathComponent("Input",isDirectory:true)
      try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
      let mediaBytes=Data([0,1,255,10])
      try mediaBytes.write(to:folder.appendingPathComponent("My Photo.jpg"))
      #if JOURNAL
      let url=folder.appendingPathComponent("DayOne.json")
      try #"{"entries":[{"creationDate":"2001-01-02T00:00:00Z","text":"Morning","starred":true},{"Date":"2001-01-03T00:00:00Z","Text":"Evening"}]}"#.write(to:url,atomically:true,encoding:.utf8)
      let entry=try library.captureText(TextCapture.migration(url,kind:.journal))
      precondition(entry.date.timeIntervalSinceReferenceDate==86400 && entry.favorite==true)
      try "instructions".write(to:folder.appendingPathComponent("README.txt"),atomically:true,encoding:.utf8)
      try #"[{"Date":"2001-01-04T00:00:00Z","Text":"Diarium","Attachments":[{"FileName":"My Photo.jpg"}]}]"#.write(to:url,atomically:true,encoding:.utf8)
      let imported = try library.captureText(TextCapture.migration(folder,kind:.journal))
      let bytes = try AppModel().file(Writing.spans(imported.body).compactMap(\.fileKey).first!,for:imported.id)
      precondition(bytes == mediaBytes)
      try "<p>Apple day</p><img src='My%20Photo.jpg'>".write(to:folder.appendingPathComponent("2026-12-25 Friday.html"),atomically:true,encoding:.utf8)
      let apple=try library.captureText(TextCapture.migration(folder,kind:.journal))
      precondition(apple.body.contains("Apple day") && Calendar.current.component(.day,from:apple.date)==25)
      let original=try AppModel().file(Writing.spans(apple.body).compactMap(\.fileKey).first!,for:apple.id)
      precondition(original==mediaBytes)
      let sealed=try PrivateText.seal("SECRET_FIXTURE",password:"test-only-strong")
      try library.appendCapturedFile(sealed,named:"Private.harusealed",to:entry.id)
      let reopened=AppModel()
      let body=reopened.item(entry.id)!.body
      let span=Writing.spans(body).first{$0.fileKey != nil}!
      precondition(span.fileName(in:body)=="Private.harusealed")
      let restored=try reopened.file(span.fileKey!,for:entry.id)
      let clear=try PrivateText.open(restored,password:"test-only-strong")
      let archive=try reopened.archiveData()
      precondition(clear=="SECRET_FIXTURE" && archive.range(of:Data(clear.utf8))==nil)
      precondition(reopened.items.count==4)
      #elseif NOTES
      let url=folder.appendingPathComponent("Notes.enex")
      try "<en-export><note><title>Archive</title><content><![CDATA[<en-note>하루</en-note>]]></content></note></en-export>".write(to:url,atomically:true,encoding:.utf8)
      let note=try library.captureText(TextCapture.migration(url,kind:.notes))
      precondition(note.body.contains("하루"))
      try "# Vault\n![[My Photo.jpg|100]]".write(to:folder.appendingPathComponent("A.md"),atomically:true,encoding:.utf8)
      try "<p>Apple</p>".write(to:folder.appendingPathComponent("B.html"),atomically:true,encoding:.utf8)
      _=try library.captureText(TextCapture.migration(folder,kind:.notes))
      let imported=AppModel()
      // The same ENEX was selected once on its own and again in the folder.
      precondition(imported.items.count == 4)
      precondition(imported.items.filter { $0.body == note.body }.count == 2)
      precondition(imported.items.filter { $0.body.hasPrefix("Apple") }.count == 1)
      precondition(imported.items.filter { $0.body.hasPrefix("# Vault") }.count == 1)
      let vault=imported.items.first{Writing.spans($0.body).contains{$0.fileKey != nil}}!
      let original=try imported.file(Writing.spans(vault.body).compactMap(\.fileKey).first!,for:vault.id)
      precondition(original==mediaBytes)
      #else
      let item=try library.captureText([TextCapture(body:"Shared task\nDetails")])
      precondition(item.title=="Shared task" && item.body=="Details")
      #endif
      print("PASS migration and capture",library.kind)
      return
    }
    if mode == "ux" {
      precondition(library.items.isEmpty)
      #if JOURNAL
      library.resumeDay()
      let page = library.item(library.selected)!
      precondition(library.items.isEmpty && library.focusBody == page.id)
      library.binding(page, \.favorite).wrappedValue = true
      precondition(AppModel().items.isEmpty)
      library.binding(page, \.body).wrappedValue = "첫 기록"
      precondition(AppModel().items.first?.favorite == true)
      precondition(AppModel().items.count == 1)
      let today = library.day
      let earlier = Calendar.current.date(byAdding: .day, value: -5, to: today)!
      library.jump(earlier)
      let empty = library.item(library.selected)!
      precondition(empty.revision == 0 && library.focusBody == empty.id)
      library.jump(today)
      precondition(AppModel().items.count == 1)
      library.jump(earlier)
      let old = library.item(library.selected)!
      library.binding(old, \.body).wrappedValue = "Old entry"
      library.jump(today)
      library.history = true
      library.browse()
      library.choose(old.id, in: library.visible)
      library.create()
      precondition(library.item(library.selected)!.date == earlier && AppModel().items.count == 2)
      library.binding(library.item(old.id)!, \.date).wrappedValue = today
      library.jump(today)
      library.create()
      let next = library.item(library.selected)!
      library.binding(next, \.body).wrappedValue = "Another entry"
      let reflection = URL(string: "haru-journal://reflect/project")!
      let savedCount = AppModel().items.count
      library.receive(reflection)
      let prompt = library.item(library.selected)!
      precondition(prompt.body.contains("What did I finish?") && prompt.revision == 0)
      library.receive(reflection)
      precondition(library.selected == prompt.id && AppModel().items.count == savedCount)
      library.selected = next.id
      #elseif NOTES
      precondition(Note(title: "Trip", body: "One walk.\n\n**Morning**").listPreview(matching: "") == "One walk.")
      precondition(Note(body: "Morning walk").listPreview(matching: "") == nil)
      precondition(Note(body: "\n산책\r\n\n공원").listPreview(matching: "") == "공원")
      precondition(Note(title: "Plan", body: "Plan\nLunch").listPreview(matching: "") == "Lunch")
      precondition(Note(title: "Plan", body: "Plan ahead").listPreview(matching: "") == "Plan ahead")
      let longLine = Note(body: String(repeating: "🌳", count: 80) + "trail")
      precondition(longLine.listPreview(matching: "") == "trail")
      let search = Note(body: "Heading\n" + String(repeating: "x", count: 220) + "공원")
      precondition(search.listPreview(matching: "공원")?.contains("공원") == true)
      for i in 0..<3 {
        library.create()
        precondition(library.focusBody == library.selected && AppModel().items.count == i)
        let draft = library.item(library.selected)!
        library.binding(draft, \.pinned).wrappedValue = i == 0
        precondition(AppModel().items.count == i)
        library.binding(draft, \.body).wrappedValue = "Note \(i)"
        precondition(library.item(draft.id)?.pinned == (i == 0))
      }
      library.splitID = library.items[0].id
      let kept = library.items[1].id
      library.selected = kept
      library.trash(library.items[0])
      precondition(library.splitID == nil && library.selected == kept)
      library.reverseChange()
      #else
      library.browse(.trash)
      precondition(!library.canCapture)
      library.create()
      precondition(library.scope == .inbox && library.canCapture)
      library.browse(.upcoming)
      library.upcomingDate = Calendar.current.date(byAdding: .day, value: 4, to: library.earliestUpcoming)!
      let planned = library.captureDate
      library.create("one\ntwo\nthree")
      precondition(library.proposing && library.proposed.count == 3)
      library.captureRows(library.proposed)
      precondition(library.visible.count == 3 && library.visible.allSatisfy { $0.planned == planned })
      precondition(library.sections.count == 1 && library.sections[0].day == Calendar.current.startOfDay(for: planned))
      let upcomingIDs = library.visible.map(\.id)
      for mode in [ReviewView.board, .timeline, .matrix, .dependencies] {
        library.show(mode)
        precondition(library.review == nil && library.visible.map(\.id) == upcomingIDs)
      }
      precondition(library.layout == .graph)
      library.show(.matrix)
      precondition(library.layout == .matrix)
      precondition(Set(library.plan.matrix.flatMap { $0 }).isSuperset(of: upcomingIDs))
      library.layout = .list

      library.browse()
      #endif
      let rows = library.visible
      precondition(rows.count == 3)
      library.selected = rows[0].id
      library.step(1, in: rows)
      library.travel(back: true, in: rows)
      precondition(library.selected == rows[0].id)
      library.travel(back: false, in: rows)
      precondition(library.selected == rows[1].id)
      library.selecting = true
      library.choose(rows[2].id)
      library.selectRange(to: rows[0].id, in: rows)
      precondition(library.selection.count == 3)
      library.endSelection()
      let tag = CollectionRecord(kind: .tag, name: "UX")
      precondition(library.saveGroup(tag))
      precondition(library.organize(rows, "tag", name: tag.id))
      library.reverseChange()
      precondition(library.redoing && library.items.allSatisfy { $0.tagIDs?.contains(tag.id) != true })
      library.reverseChange(redo: true)
      precondition(library.items.allSatisfy { $0.tagIDs?.contains(tag.id) == true })
      let tagged = library.items[0]
      library.tags(for: tagged).wrappedValue = nil
      precondition(library.item(tagged.id)?.tagIDs?.isEmpty != false)
      library.reverseChange()
      precondition(library.item(tagged.id)?.tagIDs == [tag.id])
      #if JOURNAL
      let photo = NSMutableData()
      let photoTarget = CGImageDestinationCreateWithData(photo, "public.jpeg" as CFString, 1, nil)!
      let bitmap = CGContext(data: nil, width: 10, height: 10, bitsPerComponent: 8,
        bytesPerRow: 40, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
      let time = "2024:04:21 18:45:00"
      let properties = [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: time]]
      CGImageDestinationAddImage(photoTarget, bitmap.makeImage()!, properties as CFDictionary)
      precondition(CGImageDestinationFinalize(photoTarget))
      let data = photo as Data
      precondition(ImagePreview.originalTime(data) == time)
      let uri = try library.stageFile(data, for: tagged.id)
      library.binding(tagged, \.body).wrappedValue = "[Photo.jpg](" + uri + ")"
      let restored = try AppModel().file(String(uri.dropFirst("haru-file:".count)), for: tagged.id)
      precondition(restored == data && ImagePreview.originalTime(restored) == time)
      print("PASS original photo bytes and EXIF capture time after reopen")
      #endif
      let target = EntityRef(domain: library.kind == .journal ? .notes : .journal, id: UUID())
      let source = library.items.first!
      precondition(EntityRef.parse(target.address + "?invalid") == nil)
      precondition(library.linkDropped([target.address], to: source))
      let linked = library.item(source.id)!
      precondition(linked.links.last?.target == target)
      precondition(library.organize([linked], "unlink", name: linked.links.last!.id.uuidString))
      library.reverseChange()
      precondition(library.item(source.id)?.links.last?.target == target)
      library.reverseChange()
      precondition(library.item(source.id)?.links == source.links)
      library.reverseChange(redo: true)
      library.reverseChange(redo: true)
      precondition(AppModel().item(source.id)?.links == source.links && library.error == nil)
      let edited = library.item(source.id)!
      #if JOURNAL
      library.binding(edited, \.favorite).wrappedValue = edited.favorite != true
      #else
      library.binding(edited, \.pinned).wrappedValue = !edited.pinned
      #endif
      precondition(library.actionName == "edit details")
      library.reverseChange()
      #if JOURNAL
      precondition(library.item(source.id)?.favorite == edited.favorite)
      #else
      precondition(library.item(source.id)?.pinned == edited.pinned)
      #endif
      #if TASKS
      library.duplicate(library.item(source.id)!)
      let copyID = library.selected!
      library.reverseChange()
      precondition(library.item(copyID)?.trashed == true)
      library.reverseChange(redo: true)
      precondition(library.item(copyID)?.trashed == false)
      library.step(1, in: rows)
      #endif
      library.selected = source.id
      library.readPosition[source.id] = { ((source.body.hashValue, NSRange(location: 0, length: 0), CGPoint(x: 0, y: 32)), true) }
      library.selecting = true
      library.selection = [source.id]
      library.listOffset = 143
      library.showingDetail = true
      library.browse(.trash)
      library.listOffset = 0
      library.showingDetail = false
      library.travel(back: true, in: library.visible)
      precondition(library.selected == source.id && library.focusBody == source.id)
      precondition(library.readingPositions[source.id]?.scroll.y == 32 && library.selecting && library.selection == [source.id])
      precondition(library.restoredOffset == 143 && !library.returningToList)
      library.travel(back: false, in: library.visible)
      precondition(library.scope == .trash && library.restoredOffset == 0 && library.returningToList)
      library.travel(back: true, in: library.visible)
      precondition(library.scope == .all && library.showingDetail)
      library.endSelection()
      library.searchActive = true
      library.query = "unmatched test query"
      library.searchActive = false
      library.travel(back: true, in: library.visible)
      precondition(library.query.isEmpty && library.searchActive)
      library.travel(back: false, in: library.visible)
      precondition(library.query == "unmatched test query" && !library.searchActive)
      print("PASS linked items, restored history, capture, selection, undo and redo", library.kind)
      return
    }
    if mode == "export" || mode == "import" {
      let url = URL(fileURLWithPath: CommandLine.arguments[2])
      if mode == "export" {
        let row = library.items.first!
        let template = CollectionRecord(
          kind: .template, name: "Review", body: "## 하루\n- [ ] **Save**")
        precondition(library.saveGroup(template))
        let search = CollectionRecord(
          kind: .search, filter: SearchFilter(text: "한글", filesOnly: true), name: "With files")
        precondition(library.saveGroup(search))
        let temporary = CollectionRecord(
          kind: .search, filter: SearchFilter(text: "gone"), name: "Temporary")
        precondition(library.saveGroup(temporary))
        var deleted = library.catalog.groups(.search).first { $0.id == temporary.id }!
        deleted.removed = true
        precondition(library.saveGroup(deleted))
        precondition(library.catalog.groups(.search).count == 1)
        let png = NSBitmapImageRep(
          bitmapDataPlanes: nil, pixelsWide: 12, pixelsHigh: 9, bitsPerSample: 8,
          samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
          bytesPerRow: 0, bitsPerPixel: 0)!.representation(using: .png, properties: [:])!
        let picture = try library.stageFile(png, for: row.id)
        let target = try library.stageFile(Data([0, 1, 255]), for: row.id)
        library.binding(row, \.body).wrappedValue +=
          "\n[파일.pdf](" + target + ")\n[하루.png](" + picture + ")"
        precondition(library.error == nil)
        #if !TASKS
          let decoder = JSONDecoder()
          decoder.dateDecodingStrategy = .secondsSince1970
          let subset = try decoder.decode(
            LibraryArchive<Row>.self, from: library.archiveData(only: [library.item(row.id)!]))
          precondition(
            subset.items.count == 1
              && subset.groups.allSatisfy { $0.kind != .template && $0.kind != .search })
          precondition(subset.groups.contains { $0.id == row.collectionID })
        #endif
        let printed = try PrintDocument([
          ("Haru", String(repeating: "Line 하루\n", count: 180) + "Final marker")
        ])
        let pdf = PDFDocument(data: printed.data)!
        precondition(pdf.pageCount > 1 && pdf.string!.contains("Final marker"))
        let portable = try library.markdown([library.item(row.id)!])
        let folder = portable.folder().fileWrappers!
        precondition(folder["media"]?.fileWrappers?.count == 2)
        precondition(portable.pages.count == 1 && portable.pages[0].text.contains("](media/"))
        try library.archiveData().write(to: url)
        let today = Date()
        for offset in -8...0 {
          _ = try DailyBackup.save(
            Row.self, now: Calendar.current.date(byAdding: .day, value: offset, to: today)!)
        }
        let backups = try DailyBackup.save(Row.self, now: today)
        precondition(backups.count == 7)
        let reader = JSONDecoder()
        reader.dateDecodingStrategy = .secondsSince1970
        let saved = try reader.decode(LibraryArchive<Row>.self, from: Data(contentsOf: backups[0]))
        precondition(
          saved.domain == library.kind && saved.media?.count == 2
            && saved.items.count == library.items.count)
        let captured = try library.captureText([
          TextCapture(title: "New", body: "<p>Hi &amp; 하루</p>", html: true)
        ])
        precondition(captured.body.contains("Hi & 하루"))
        let appended = try library.captureText([TextCapture(body: "more")], append: captured)
        precondition(appended.body.hasSuffix("\nmore"))
        // Synthetic 250 ms mono AAC silence. Never request microphone permission here.
        let audio = try Data(contentsOf: URL(fileURLWithPath: "tests/platform/Silence.m4a"))
        try library.appendRecording(audio, to: captured.id)
        let recorded = library.item(captured.id)!
        let versions = try library.versions(recorded)
        let beforeRecording = versions.first!
        let originalText = try library.preview(beforeRecording, of: recorded)
        precondition(originalText.body == appended.body)
        let attachment = recorded.orderedAttachments.last!
        precondition(attachment.name == "Voice.m4a" && attachment.kind == .audio)
        precondition(!recorded.body.contains("](haru-file:"))
        #if TASKS
          precondition(recorded.embeds == nil)
        #else
          precondition(recorded.embeds?.contains { $0.id == attachment.id } == true)
        #endif
        let loadedAudio = try library.file(attachment.key, for: recorded.id)
        precondition(loadedAudio == audio)
        let preview = try AVAudioPlayer(data: loadedAudio)
        precondition(abs(preview.duration - 0.25) < 0.05)
        #if JOURNAL
          precondition(
            library.organize(
              [recorded], "reflect",
              data: #"{"mood":"Quiet","activities":"Walking, walking","place":"Hill"}"#))
          let report = try JournalReport.load(
            boundaries: [
              appended.date.addingTimeInterval(-1), appended.date.addingTimeInterval(1),
            ], journal: nil, activity: "walking")
          precondition(
            report.ids == [appended.id] && report.days == 1 && report.moods["Quiet"] == 1)
        #elseif TASKS
          library.handleReminder("snooze", key: appended.id.uuidString, revision: recorded.revision)
          let after = library.item(appended.id)!
          precondition(after.snoozedUntil!.timeIntervalSinceNow > 580)
          library.handleReminder("complete", key: after.id.uuidString, revision: appended.revision)
          precondition(library.item(after.id)?.completed == nil)
          library.handleReminder("complete", key: after.id.uuidString, revision: after.revision)
          precondition(library.item(after.id)?.completed != nil)
        #endif
        let previous = library.item(recorded.id)!
        try library.restore(beforeRecording, of: previous)
        precondition(library.item(recorded.id)?.body == appended.body)
      } else {
        precondition(library.items.isEmpty)
        try library.importArchive(Data(contentsOf: url))
        let row = library.items.first!
        precondition(library.catalog.groups(.template).first?.body == "## 하루\n- [ ] **Save**")
        let file = Writing.spans(row.body).compactMap(\.target).first!
        let restored = try library.file(String(file.dropFirst("haru-file:".count)), for: row.id)
        precondition(restored == Data([0, 1, 255]))
        let picture = Writing.spans(row.body).last!
        precondition(picture.fileName(in: row.body) == "하루.png")
        let original = try library.file(picture.fileKey!, for: row.id)
        guard let thumbnail = ImagePreview.thumbnail(original) else { fatalError("Bad image") }
        precondition(thumbnail.width == 12 && thumbnail.height == 9)
        precondition(library.catalog.label(row.collectionID).hasSuffix("Renamed"))
        precondition(library.catalog.label(row.tagIDs?.first) == "한국어 / 하루")
        #if TASKS
          library.browse(.done)
        #else
          #if JOURNAL
            library.history = true
          #endif
        #endif
        library.filter = library.catalog.groups(.search).first!.filter!
        precondition(library.visible.first?.id == row.id)
        library.filter.starred = true
        precondition(library.visible.isEmpty)
        library.filter = SearchFilter(text: "한글")
        #if NOTES
          precondition(library.visible.first?.id == row.id)
          let metadata =
            #"{"aliases":["별명"],"properties":[{"id":"00000000-0000-0000-0000-000000000001","name":"Rating","kind":"number","value":"3"}]}"#
          precondition(library.organize([row], "metadata", data: metadata))
          library.query = "별명"
          precondition(library.visible.first?.id == row.id)
          precondition(library.visible.first?.properties?.first?.value == "3")
          // Metadata changed the revision. An old context menu must not overwrite it.
          library.trash(row)
          precondition(library.error != nil && library.visible.first?.id == row.id)
          library.trash(library.item(row.id)!)
          precondition(library.error == nil && library.visible.isEmpty)
          library.browse(.trash)
          precondition(library.visible.first?.id == row.id)
          precondition(library.visible.first?.properties?.first?.value == "3")
        #elseif TASKS
          library.browse(.done)
          library.query = "한글"
          precondition(library.visible.first?.id == row.id)
          precondition(library.items.count == 3)
          library.browse(.today)
          library.create("1. first\n- second")
          precondition(library.proposing && library.proposed == ["first", "second"])
          library.captureRows(library.proposed)
          precondition(library.visible.count == 2)
          let added = library.visible.first!
          library.toggle(added)
          precondition(library.visible.count == 1)
          library.undoToggle()
          precondition(library.visible.count == 2)
          let current = library.item(added.id)!
          let anchor = current.planned!
          let calendarPanel = AppleCalendar()
          calendarPanel.span = .week
          precondition(calendarPanel.days.count == 7 && !calendarPanel.connected)
          calendarPanel.span = .month
          precondition((28...31).contains(calendarPanel.days.count))
          let proposed = try TaskAccess.calendarBlock(current, start: anchor, minutes: 45)
          precondition(proposed.end.timeIntervalSince(proposed.start) == 2700)
          precondition(proposed.url.lastPathComponent == current.id.uuidString)
          precondition(proposed.title == current.name)
          let rule = RepeatRule(anchor: anchor, cursor: anchor)
          precondition(library.change([current], "repeat", .rule(rule)))
          library.toggle(library.item(added.id)!)
          precondition(library.item(added.id)?.history?.count == 1)
          precondition(library.item(added.id)?.recurrence?.index == 1)
          library.undoToggle()
          precondition(library.item(added.id)?.recurrence?.index == 0)
          precondition(library.visible.count == 2)
          library.move(library.visible.first!, 1)
          precondition(library.visible.last?.id == added.id)
          let prerequisite = library.visible.first!
          precondition(
            library.change(
              [library.item(added.id)!], "dependencies", .dependencies([prerequisite.id.uuidString])
            ))
          library.browse(.all)
          library.filter.rule = TaskRule(op: "all", children: [TaskRule(field: "blocked")])
          precondition(library.visible.map(\.id) == [added.id])
          library.toggle(prerequisite)
          precondition(library.visible.isEmpty)
          library.undoToggle()
          precondition(library.visible.count == 1)
          library.filter = SearchFilter()
          library.browse(.today)
          let reminder = Date().addingTimeInterval(3600)
          library.binding(added, \.reminder).wrappedValue = reminder
          precondition(library.plan.reminders[added.id.uuidString] == reminder)
          precondition(library.change([library.item(added.id)!], "cancel"))
          precondition(library.plan.reminders[added.id.uuidString] == nil)
          library.browse(.canceled)
          precondition(library.visible.map(\.id) == [added.id])
          precondition(library.change(library.visible, "restore"))
          library.browse(.today)
          precondition(library.change(library.visible, "schedule", .date(anchor)))
          precondition(library.visible.count == 2)
          library.navigate(1)
          precondition(library.selected == prerequisite.id)
          precondition(library.change([library.item(added.id)!], "focus"))
          precondition(library.change([library.item(added.id)!], "skip"))
          precondition(library.item(added.id)?.sessions?.count == 1)
          let report = try TaskAccess.report(day: Date(), visible: library.visible.map(\.id))
          precondition(report.board.values.flatMap { $0 }.contains(prerequisite.id))
          precondition(library.item(added.id)?.history?.last?.skipped == true)
          precondition(library.visible.count == 1)
          library.duplicate(library.visible.first!)
          precondition(library.items.count == 6)
          library.subtaskParent = added.id
          library.subtaskTitle = "Child"
          library.addSubtask()
          precondition(library.item(library.selected)?.parentID == added.id.uuidString)
        #else
          library.history = true
          precondition(library.visible.first?.id == row.id)
          library.binding(row, \.title).wrappedValue = "Evening Walk"
          library.setMoods(
            [MoodObservation(mood: "Calm"), MoodObservation(mood: "Grateful")],
            for: library.item(row.id)!)
          library.setActivities(["Walking", "Coffee"], for: library.item(row.id)!)
          library.setPlaces(
            [PlaceEntry(name: "Seoul Forest", latitude: 37.5444, longitude: 127.0374)],
            for: library.item(row.id)!)
          let updated = library.item(row.id)!
          precondition(updated.name == "Evening Walk")
          precondition(updated.resolvedMoods.count == 2)
          precondition(updated.primaryPlaceLabel == "Seoul Forest")
          precondition(library.visible.first?.id == row.id)
        #endif
        precondition(library.error == nil)
      }
      print("PASS", library.kind, mode)
      return
    }
    if mode == "organize" || mode == "organized" {
      if mode == "organize" {
        let tag = CollectionRecord(kind: .tag, name: "한국어")
        precondition(library.saveGroup(tag))
        let nested = CollectionRecord(kind: .tag, name: "하루", parentID: tag.id)
        precondition(library.saveGroup(nested))
        var group = CollectionRecord(kind: library.kind.primary, name: "Work")
        #if NOTES
          let folder = CollectionRecord(kind: .folder, name: "Home")
          precondition(library.saveGroup(folder))
          group.parentID = folder.id
        #endif
        precondition(library.saveGroup(group))
        let row = library.items.first!
        library.assign(row, to: group.id)
        library.binding(row, \.tagIDs).wrappedValue = [nested.id]
        group.revision = 1
        group.name = "Renamed"
        precondition(library.saveGroup(group))
        #if TASKS
          library.create("Parent")
          let parent = library.items.last!
          library.save(Todo(title: "Child", parentID: parent.id.uuidString))
          let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date())!
          library.binding(parent, \.date).wrappedValue = tomorrow
          library.binding(parent, \.planned).wrappedValue = Date()
          library.binding(parent, \.duration).wrappedValue = 25
          library.browse(.today)
          precondition(library.visible.first?.id == parent.id)
          library.binding(parent, \.start).wrappedValue = tomorrow
          precondition(library.visible.isEmpty)
        #endif
      }
      let row = library.items.first!
      precondition(library.catalog.label(row.collectionID).hasSuffix("Renamed"))
      precondition(library.catalog.label(row.tagIDs?.first) == "한국어 / 하루")
      #if TASKS
        library.browse(.upcoming)
        let parent = library.visible.first!
        precondition(
          parent.duration == 25 && parent.date == parent.start && parent.planned != parent.date)
        precondition(library.items.last?.parentID == parent.id.uuidString)
        library.browse(.done)
      #elseif JOURNAL
        library.journalID = row.collectionID
      #else
        library.browse(group: row.collectionID!)
      #endif
      library.tagFilter = row.tagIDs!.first
      precondition(library.visible.map(\.id) == [row.id])
      precondition(!library.hasDrafts && library.error == nil)
      print("PASS", library.kind, mode)
      return
    }
    if mode == "editor" || mode == "editorReopen" {
      let expected = "1. 한글\n  1. child\n2. 🌱\n- [x] **done**"
      let row = library.items.first!
      if mode == "editor" {
        _ = NSApplication.shared
        let editor = ListTextView(usingTextLayoutManager: true)
        editor.baseFont = .systemFont(ofSize: 16)
        editor.isRichText = false
        let coordinator = WritingView.Coordinator(library.binding(row, \.body))
        editor.delegate = coordinator
        func type(_ text: String) {
          editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        let enter = #selector(NSResponder.insertNewline(_:))
        type("1.")
        type(" ")
        type("한글")
        editor.doCommand(by: enter)
        editor.doCommand(by: #selector(NSResponder.insertTab(_:)))
        type("child")
        editor.doCommand(by: enter)
        editor.doCommand(by: enter)
        type("🌱")
        editor.doCommand(by: enter)
        editor.doCommand(by: enter)
        type("-")
        type(" ")
        type("[ ]")
        type(" ")
        type("**done**")
        precondition(editor.toggleCheck(at: (editor.string as NSString).range(of: "[").location))
        precondition(editor.string == expected, editor.string)
        precondition(library.item(row.id)?.body == expected)
        withExtendedLifetime(coordinator) {}
      } else {
        precondition(row.body == expected, row.body)
      }
      precondition(library.error == nil && !library.hasDrafts)
      print("PASS", library.kind, mode)
      return
    }
    #if NOTES
      if mode == "seed" {
        library.create()
        let note = library.item(library.selected)!
        library.binding(note, \.body).wrappedValue = "한글 메모"
        try TaskAccess.derive("Ship build", from: note.ref)
      } else {
        library.query = "한글"
        let note = library.visible[0]
        let task = try TaskAccess.previews(for: note.ref).rows![0]
        let graph = try Storage.Request(.notes, .graph(projection: nil, focus: note.id.uuidString, depth: nil, direction: nil, flow: nil, hideCompleted: nil, projectId: nil, ids: nil, relations: nil, domains: nil))
        let view = try Storage.perform(graph, as: GraphSnapshot.self).rows!.first!
        precondition(view.edges.first?.source == "Tasks/" + task.id.uuidString)
        precondition(view.edges.first?.target == "Notes/" + note.id.uuidString)
        precondition(view.nodes.count == 2 && view.nodes.allSatisfy { $0.title != "Ship build" })
        if mode == "complete" {
          precondition(task.completed == nil)
          try TaskAccess.toggle(task, from: note.ref, day: nil)
        } else {
          precondition(task.completed != nil)
        }
      }
    #elseif TASKS
      precondition(library.items.count == 1)
      library.browse(.done)
      let task = library.visible[0]
      precondition(
        task.title == "Ship build" && task.revision == 2
          && task.links.first?.target.domain == .notes)
    #else
      if mode == "write" {
        library.create()
        let entry = library.item(library.selected)!
        library.binding(entry, \.body).wrappedValue = "PRIVATE_JOURNAL_BODY"
        library.trash(library.item(entry.id)!)
        precondition(library.visible.isEmpty)
        library.history = true
        library.browse(.trash)
        library.trash(library.visible[0])
      } else {
        let entry = library.visible[0]
        precondition(entry.body == "PRIVATE_JOURNAL_BODY")
        let tasks = try TaskAccess.previews(for: entry.ref, day: entry.date).rows!
        precondition(tasks.count == 1 && tasks[0].completed != nil)
      }
    #endif
    precondition(library.error == nil && !library.hasDrafts)
    print("PASS", library.kind, mode)
  }
}

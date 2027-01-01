"""Restore comparison branches and simulate EventKit in disposable copies only."""
import pathlib, plistlib, subprocess, sys

root = pathlib.Path("apple")
out, bundle, platform = map(pathlib.Path, sys.argv[1:])
ui = root / "Packages/HaruSharedUI"

def replace(source, start, end, body):
    assert source.count(start) == 1, start
    a = source.index(start)
    return source[:a] + body + source[source.index(end, a):]

def hook(source, key, replacement):
    assert source.count(key) == 1, key
    return source.replace(key, replacement)

calendar = (root / "Packages/HaruPlatform/AppleCalendar.swift").read_text()
calendar = replace(calendar, "    func connectAuthorized()", "    var defaultDestination", """
    func connectAuthorized() throws {}
    func seed(_ start: Date, task: UUID) {
      events = [Appointment(id: "proof", title: "Studio visit", calendar: "Sample",
        identifier: "proof", start: start, end: start.addingTimeInterval(2700),
        allDay: false, task: task, calendarColor: nil)]
    }
""")
calendar = replace(calendar, "    func connect() async", "    func disconnect()", """
    func connect() async { error = "Real calendars are disabled in Drag Lab." }
""")
calendar = replace(calendar, "    func resize(_ item:", "    // Each job", """
    func resize(_ item: Appointment, task: Todo, minutes: Int) {
      update(item, item.start, Double(minutes) * 60)
    }
    private func update(_ item: Appointment, _ start: Date, _ duration: TimeInterval) {
      events = [Appointment(id: item.id, title: item.title, calendar: item.calendar,
        identifier: item.identifier, start: start, end: start.addingTimeInterval(duration),
        allDay: false, task: item.task, calendarColor: nil)]
    }
""")
calendar = replace(calendar, "    func moveEvent(identifier:", "    func adopt(", """
    func moveEvent(identifier: String, to newStart: Date) -> Bool {
      guard let item = events.first(where: { $0.identifier == identifier }) else { return false }
      update(item, newStart, item.end.timeIntervalSince(item.start))
      return true
    }
""")
(out / "AppleCalendar.swift").write_text(calendar)

panel = (ui / "CalendarPanel.swift").read_text()
# Retain the historical phone tray in disposable comparisons only.
panel = panel.replace("#if os(iOS)\n            // Collapsible Unscheduled", "#if true\n            // Collapsible Unscheduled")
panel = panel.replace("#if os(iOS)\n    private func unscheduledSection", "#if true\n    private func unscheduledSection")
if str(platform) == "check":
    panel = panel.replace("unscheduledExpanded = false", "unscheduledExpanded = true")
    panel = panel.replace("timelineMode = false", "timelineMode = LabMode.hourly")
    panel = panel.replace("if !initialized && !calendar.connected { calendar.span = .day }", "")
(out / "CalendarPanel.swift").write_text(panel)
if str(platform) != "check":
    subprocess.run(["patch", "-s", "-F", "0", str(out / "CalendarPanel.swift")],
               input=pathlib.Path(__file__).with_name("Calendar.patch").read_bytes(), check=True)
if str(platform) == "check":
    path = out / "CalendarPanel.swift"
    key = "                  .calendarLanding(isTargeted"
    panel = hook(path.read_text(), key, "                  .background(PlacementProbe(id: task.id.uuidString))\n" + key)
    key = "            .hourPosition(topY, blockHeight, key: 1"
    path.write_text(hook(panel, key, "            .background(PlacementProbe(id: event.identifier))\n" + key))
views = (ui / "SearchActions.swift").read_text()
views = views.replace("private var choices: some View", "var choices: some View")
(out / "SearchActions.swift").write_text(views)
mobile = str(platform) == "sim"
info = dict(CFBundleIdentifier="dev.haru.draglab", CFBundleExecutable="DragLab",
            CFBundleName="Haru Drag Lab", CFBundlePackageType="APPL",
            CFBundleShortVersionString="1.0", CFBundleVersion="1")
if not mobile:
    info.update(CFBundleIdentifier="dev.haru.draglab.calendar" if str(platform) == "mac" else "dev.haru.draglab.check")
if mobile:
    phone = (root / "Phone/Phone.swift").read_text()
    (out / "Phone.swift").write_text(phone.replace("@main struct HaruPhone", "struct HaruPhone"))
    info.update(MinimumOSVersion="17.0", UIDeviceFamily=[1,2], UILaunchScreen={},
                UIApplicationSceneManifest={"UIApplicationSupportsMultipleScenes": False, "UISceneConfigurations": {}})
(bundle / "Info.plist").write_bytes(plistlib.dumps(info))

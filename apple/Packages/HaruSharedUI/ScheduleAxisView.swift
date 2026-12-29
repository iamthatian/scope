#if TASKS
import SwiftUI

struct ScheduleAxisView: View {
  let axis: ScheduleAxis
  let left: CGFloat
  let zoom: ScheduleZoom
  let weekends: Bool
  var header = false

  // Translate an overscanned strip at native scroll precision. Only month
  // titles stick to the leading edge and need a fresh position every frame.
  var body: some View {
    GeometryReader { geometry in
      let step: CGFloat = 384
      let start = floor(left / step) * step - 40
      ZStack(alignment: .topLeading) {
        ScheduleAxisStrip(axis: axis, left: start, zoom: zoom, weekends: weekends, header: header)
          .equatable()
          .frame(width: geometry.size.width + step + 80, height: geometry.size.height)
          .offset(x: start - left)
        if header {
          ForEach(titles(width: geometry.size.width)) { title in
            ViewThatFits(in: .horizontal) {
              Text(title.text).font(.system(size: 11, weight: .semibold)).fixedSize()
              Color.clear
            }
            .frame(width: title.available, height: 20, alignment: .leading)
            .offset(x: title.x + 5)
          }
        }
      }
    }.clipped().allowsHitTesting(false)
  }

  private struct Title: Identifiable {
    let id: Date
    let text: String
    let x: CGFloat
    let available: CGFloat
  }

  private func titles(width: CGFloat) -> [Title] {
    var result: [Title] = []
    var day = axis.date(left)
    let annual = zoom == .year
    var x: CGFloat = 0
    while x < width, let interval = axis.calendar.dateInterval(of: annual ? .year : .month, for: day) {
      let right = axis.x(interval.end) - left
      guard right > x, interval.end > day else { break }
      let title = annual ? day.formatted(.dateTime.year()) : day.formatted(.dateTime.month(.abbreviated).year())
      result.append(Title(id: interval.start, text: title, x: x, available: max(0, right - x - 8)))
      x = right
      day = interval.end
    }
    return result
  }
}

private struct ScheduleAxisStrip: View, Equatable {
  let axis: ScheduleAxis
  let left: CGFloat
  let zoom: ScheduleZoom
  let weekends: Bool
  let header: Bool

  private struct Tick: Identifiable {
    let id: Int
    let text: String
    let x: CGFloat
    var today = false
  }

  private struct Drawing {
    var weekends = Path()
    var major = Path()
    var minor = Path()
    var today = Path()
    var ticks: [Tick] = []
  }

  // Keep the axis in the normal SwiftUI layer tree. A Canvas here starts
  // a separate Metal rendering pool even for an empty schedule.
  var body: some View {
    GeometryReader { geometry in
      let drawing = drawing(in: geometry.size)
      ZStack(alignment: .topLeading) {
        drawing.weekends.fill(HaruColors.secondaryTone(opacity: 0.035))
        drawing.minor.fill(HaruColors.primaryTone(opacity: 0.035))
        drawing.major.fill(HaruColors.primaryTone(opacity: 0.095))
        drawing.today.fill(Kind.tasks.tint.opacity(header ? 0.16 : 0.68))
        ForEach(drawing.ticks) { tick in
          Text(tick.text)
            .font(.system(size: 11, weight: tick.today ? .bold : .regular))
            .foregroundStyle(tick.today ? Kind.tasks.tint : Color.secondary)
            .fixedSize()
            .position(x: tick.x, y: 29)
        }
      }.frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
    }.clipped().allowsHitTesting(false)
  }

  private func drawing(in size: CGSize) -> Drawing {
    var result = Drawing()
    let cal = axis.calendar
    let first = Int(floor(left / axis.unit))
    let end = Int(ceil((left + size.width) / axis.unit))
    let today = axis.index(.now)
    var previousLabel = -CGFloat.infinity
    for i in first...max(first, end) {
      let day = axis.day(i)
      let x = CGFloat(i) * axis.unit - left
      let parts = cal.dateComponents([.day, .month, .weekday], from: day)
      let month = parts.day == 1
      let quarter = month && ((parts.month ?? 1) - 1).isMultiple(of: 3)
      let week = parts.weekday == cal.firstWeekday
      let major = zoom == .week ? true : zoom == .month ? week : zoom == .quarter ? month : quarter
      if header {
        let annual = zoom == .year
        let show = zoom == .week || (zoom == .month && (axis.unit >= 24 || week)) ||
          (zoom == .quarter && week) || (annual && month)
        let center = x + (annual ? 14 * axis.unit : axis.unit / 2)
        let isToday = annual ? month && cal.isDate(day, equalTo: .now, toGranularity: .month) : i == today
        if center > 10 && center < size.width - 10 && (isToday || show && center - previousLabel >= (annual ? 30 : 23) &&
          (annual || abs(CGFloat(i - today) * axis.unit) >= 23)) {
          let width: CGFloat = annual ? 30 : zoom == .week && axis.unit >= 60 ? 56 : 22
          let cx = center
          if isToday {
            result.today.addRoundedRect(in: CGRect(x: cx - width/2, y: 20, width: width, height: 19),
              cornerSize: CGSize(width: 6, height: 6))
          }
          let label = annual ? day.formatted(.dateTime.month(.abbreviated)) :
            zoom == .week && axis.unit >= 60 ? day.formatted(.dateTime.weekday(.abbreviated).day()) :
            day.formatted(.dateTime.day())
          result.ticks.append(Tick(id: 2 * i + 1, text: label, x: cx, today: isToday))
          previousLabel = cx
        }
      } else {
        if weekends && axis.unit >= 10 && cal.isDateInWeekend(day) {
          result.weekends.addRect(CGRect(x: x, y: 0, width: axis.unit, height: size.height))
        }
        let line = CGRect(x: x, y: 0, width: 1, height: size.height)
        if i == today { result.today.addRect(line) }
        else if major { result.major.addRect(line) }
        else if zoom == .month && axis.unit >= 20 { result.minor.addRect(line) }
      }
    }
    return result
  }
}
#endif

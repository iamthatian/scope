#if TASKS
#if os(macOS)
import AppKit
#else
import UIKit
#endif


@MainActor struct ScheduleAxisView: Equatable {
  let axis: ScheduleAxis
  let left: CGFloat
  let zoom: ScheduleZoom
  let weekends: Bool
  var header = false

  // Translate an overscanned strip at native scroll precision. Only month
  // titles stick to the leading edge and need a fresh position every frame.
  func drawing() -> NativeDrawing {
    NativeDrawing { context, size, _ in
      ScheduleAxisStrip(axis: axis, left: left, zoom: zoom, weekends: weekends, header: header).paint(context, size)
      if header {
        for title in titles(width: size.width) {
          let text = NSAttributedString(string: title.text, attributes: [
            .font: ChartFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: HaruColors.textPrimary
          ])
          if text.size().width <= title.available {
            text.draw(at: CGPoint(x: title.x + 5, y: 10 - text.size().height / 2))
          }
        }
      }
    }
  }

  private struct Title {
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
      result.append(Title(text: title, x: x, available: max(0, right - x - 8)))
      x = right
      day = interval.end
    }
    return result
  }
}

private struct ScheduleAxisStrip: Equatable {
  let axis: ScheduleAxis
  let left: CGFloat
  let zoom: ScheduleZoom
  let weekends: Bool
  let header: Bool

  private struct Tick {
    let text: String
    let x: CGFloat
    var today = false
  }

  private struct Drawing {
    var weekends = CGMutablePath()
    var major = CGMutablePath()
    var minor = CGMutablePath()
    var today = CGMutablePath()
    var ticks: [Tick] = []
  }

  func paint(_ context: CGContext, _ size: CGSize) {
      let drawing = drawing(in: size)
      func paint(_ path: CGPath, _ color: HaruColors.Native) {
        context.setFillColor(color.cgColor)
        context.addPath(path)
        context.fillPath()
      }
      paint(drawing.weekends, HaruColors.secondaryTone(opacity: 0.035))
      paint(drawing.minor, HaruColors.primaryTone(opacity: 0.035))
      paint(drawing.major, HaruColors.primaryTone(opacity: 0.095))
      paint(drawing.today, Kind.tasks.tint.withAlphaComponent(header ? 0.16 : 0.68))
      for tick in drawing.ticks {
        let text = NSAttributedString(string: tick.text, attributes: [
          .font: ChartFont.systemFont(ofSize: 11, weight: tick.today ? .bold : .regular),
          .foregroundColor: (tick.today ? Kind.tasks.tint : HaruColors.textSecondary)
        ])
        text.draw(at: CGPoint(x: tick.x - text.size().width / 2, y: 29 - text.size().height / 2))
      }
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
              cornerWidth: 6, cornerHeight: 6)
          }
          let label = annual ? day.formatted(.dateTime.month(.abbreviated)) :
            zoom == .week && axis.unit >= 60 ? day.formatted(.dateTime.weekday(.abbreviated).day()) :
            day.formatted(.dateTime.day())
          result.ticks.append(Tick(text: label, x: cx, today: isToday))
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

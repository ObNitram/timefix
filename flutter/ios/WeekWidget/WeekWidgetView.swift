import AppIntents
import SwiftUI
import WidgetKit

/// The week as an hourly grid, like the week view of the app.
struct WeekWidgetView: View {
  let entry: WeekEntry
  let palette: WeekPalette

  /// Follows the size of the text chosen in Settings.
  @ScaledMetric var textScale: CGFloat = 1

  var body: some View {
    if let page = entry.page {
      GeometryReader { proxy in
        grid(page, size: proxy.size)
      }
    } else {
      Text(entry.texts.noData)
        .font(.callout)
        .multilineTextAlignment(.center)
        .foregroundColor(palette.text)
        .minimumScaleFactor(0.5)
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  private func grid(_ page: WeekPage, size: CGSize) -> some View {
    let nowMinute = page.today == nil ? nil : entry.texts.calendar.minute(of: entry.date)
    let layout = WeekLayout(
      week: page.week, size: size, textScale: textScale, hourLabelWidth: entry.texts.hourLabelWidth,
      nowHour: nowMinute.map { $0 / 60 })
    return WeekGrid(entry: entry, page: page, layout: layout, palette: palette, nowMinute: nowMinute)
  }
}

/// Each thing has its place in the layout: nothing here depends on the size of
/// a text.
private struct WeekGrid: View {
  let entry: WeekEntry
  let page: WeekPage
  let layout: WeekLayout
  let palette: WeekPalette

  /// Nil in another week than the current one.
  let nowMinute: Int?

  private var texts: WeekTexts { entry.texts }
  private var scale: CGFloat { layout.scale }

  var body: some View {
    ZStack(alignment: .topLeading) {
      WeekHeader(entry: entry, page: page, palette: palette, scale: scale)
        .placed(in: layout.header)
      hours
      ForEach(0..<7, id: \.self) { day in
        DayColumn(date: page.days[day], isToday: day == page.today, texts: texts, layout: layout, palette: palette)
          .placed(in: layout.column(day))
      }
      allDay
      blocks
      ForEach(0..<7, id: \.self) { day in
        marks(day)
      }
      nowLine
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  private var hours: some View {
    let width = texts.hourLabelWidth * scale
    return ForEach(layout.hours, id: \.self) { hour in
      Text(texts.hourLabel(hour))
        .font(.system(size: 9 * scale))
        .foregroundColor(palette.muted)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .placed(
          in: CGRect(
            x: layout.header.minX, y: layout.y(minute: hour * 60)! - 6 * scale, width: width, height: 12 * scale),
          alignment: .trailing)
    }
    .accessibilityHidden(true)
  }

  @ViewBuilder
  private var allDay: some View {
    ForEach(layout.bars.indices, id: \.self) { index in
      let bar = layout.bars[index]
      box(bar, day: bar.first, frame: layout.lane(bar.lane, days: bar.first...bar.last))
    }
    ForEach(0..<7, id: \.self) { day in
      if layout.hiddenBars[day] > 0 {
        mark("+\(layout.hiddenBars[day])", count: layout.hiddenBars[day], day: day)
          .placed(in: layout.lane(layout.lanes - 1, days: day...day))
      }
    }
  }

  private var blocks: some View {
    ForEach(page.week.timed.indices, id: \.self) { index in
      let block = page.week.timed[index]
      if let frame = layout.frame(of: block) {
        box(block, day: block.day, frame: frame)
      }
    }
  }

  private func box(_ event: any WeekEvent, day: Int, frame: CGRect) -> some View {
    let look = palette.look(of: event, colors: page.colors, isOver: event.isOver(at: entry.date))
    return EventBox(event: event, date: page.days[day], size: frame.size, look: look, texts: texts, layout: layout)
      .placed(in: frame)
  }

  /// "↑2" and "↓1": events that are not in the visible hours.
  @ViewBuilder
  private func marks(_ day: Int) -> some View {
    let hidden = layout.hiddenBlocks(of: page.week, day: day)
    let column = layout.column(day)
    let size = CGSize(width: min(18 * scale, column.width), height: 12 * scale)
    let x = column.maxX - size.width - 1
    if hidden.before > 0 {
      mark("↑\(hidden.before)", count: hidden.before, day: day)
        .background(RoundedRectangle(cornerRadius: 3).fill(palette.surface))
        .placed(in: CGRect(origin: CGPoint(x: x, y: layout.grid.minY + 1), size: size))
    }
    if hidden.after > 0 {
      mark("↓\(hidden.after)", count: hidden.after, day: day)
        .background(RoundedRectangle(cornerRadius: 3).fill(palette.surface))
        .placed(in: CGRect(origin: CGPoint(x: x, y: layout.grid.maxY - size.height - 1), size: size))
    }
  }

  private func mark(_ text: String, count: Int, day: Int) -> some View {
    Link(destination: WeekLink.day(texts.calendar.day(of: page.days[day])).url) {
      Text(text)
        .font(.system(size: 9 * scale, weight: .semibold))
        .foregroundColor(palette.muted)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
    }
    .accessibilityLabel(texts.label(ofHidden: count, on: page.days[day]))
  }

  @ViewBuilder
  private var nowLine: some View {
    if let today = page.today, let minute = nowMinute, let y = layout.y(minute: minute) {
      let column = layout.column(today)
      ZStack(alignment: .topLeading) {
        Rectangle()
          .placed(in: CGRect(x: column.minX, y: y - 0.75, width: column.width, height: 1.5))
        Circle()
          .placed(in: CGRect(x: column.minX - 3, y: y - 3, width: 6, height: 6))
      }
      .foregroundColor(palette.now)
      .accentable()
      .allowsHitTesting(false)
      .accessibilityHidden(true)
    }
  }
}

/// Title of the week and buttons.
private struct WeekHeader: View {
  let entry: WeekEntry
  let page: WeekPage
  let palette: WeekPalette
  let scale: CGFloat

  private var texts: WeekTexts { entry.texts }

  var body: some View {
    HStack(spacing: 0) {
      Link(destination: WeekLink.week(page.week.start).url) {
        Text(texts.title(of: page.days, now: entry.date))
          .font(.system(size: 16 * scale, weight: .semibold))
          .foregroundColor(palette.text)
          .lineLimit(1)
          .minimumScaleFactor(0.6)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
          .contentShape(Rectangle())
      }
      // Before iOS 17 a widget can only open the app.
      if #available(iOS 17.0, *) {
        arrow("chevron.left", texts.previousWeek, to: page.previous)
        if page.today == nil {
          button(to: page.current, label: texts.currentWeek) { today }
        }
        arrow("chevron.right", texts.nextWeek, to: page.next)
      }
      Link(destination: WeekLink.newEvent.url) { icon("plus") }
        .accessibilityLabel(texts.newEvent)
    }
  }

  @available(iOS 17.0, *)
  @ViewBuilder
  private func arrow(_ symbol: String, _ label: String, to week: String?) -> some View {
    if let week {
      button(to: week, label: label) { icon(symbol) }
    } else {
      icon(symbol).opacity(0.3).accessibilityHidden(true)
    }
  }

  @available(iOS 17.0, *)
  private func button(to week: String, label: String, @ViewBuilder icon: () -> some View) -> some View {
    Button(intent: ShowWeekIntent(start: week), label: icon)
      .buttonStyle(.plain)
      .accessibilityLabel(label)
  }

  private func icon(_ symbol: String) -> some View {
    Image(systemName: symbol)
      .font(.system(size: 14 * scale, weight: .semibold))
      .foregroundColor(palette.text)
      .iconFrame(scale)
  }

  /// The number of today in a page, as in the app.
  private var today: some View {
    Text(texts.dayNumber(entry.date))
      .font(.system(size: 9 * scale, weight: .bold))
      .foregroundColor(palette.text)
      .frame(width: 17 * scale, height: 17 * scale)
      .overlay(RoundedRectangle(cornerRadius: 4 * scale).stroke(palette.text, lineWidth: 1.5))
      .iconFrame(scale)
  }
}

/// A day from its name to its last hour. A tap on a free part opens it.
private struct DayColumn: View {
  let date: Date
  let isToday: Bool
  let texts: WeekTexts
  let layout: WeekLayout
  let palette: WeekPalette

  private var scale: CGFloat { layout.scale }

  var body: some View {
    Link(destination: WeekLink.day(texts.calendar.day(of: date)).url) {
      VStack(spacing: 0) {
        header
          .frame(maxWidth: .infinity)
          .frame(height: layout.dayHeaderHeight)
          .accentable(isToday)
        Spacer(minLength: 0)
        HourCells(count: layout.hours.count)
          .fill(isToday ? palette.todayCell : palette.cell)
          .frame(height: layout.grid.height)
      }
      .contentShape(Rectangle())
    }
    .accessibilityLabel(texts.label(ofDay: date, isToday: isToday))
  }

  @ViewBuilder
  private var header: some View {
    if layout.isCompact {
      HStack(spacing: 2) {
        weekday
        number
      }
    } else {
      VStack(spacing: 1) {
        weekday
        number
      }
    }
  }

  private var weekday: some View {
    Text(texts.weekday(date, short: !layout.isWide(layout.dayWidth)))
      .font(.system(size: 10 * scale, weight: .medium))
      .foregroundColor(isToday ? palette.accentText : palette.muted)
      .lineLimit(1)
  }

  private var number: some View {
    let size = (layout.isCompact ? 17 : 21) * scale
    return Text(texts.dayNumber(date))
      .font(.system(size: (layout.isCompact ? 11 : 13) * scale, weight: isToday ? .bold : .regular))
      .foregroundColor(isToday ? palette.onAccent : palette.text)
      .lineLimit(1)
      .minimumScaleFactor(0.7)
      .frame(width: size, height: size)
      .background(Circle().fill(isToday ? palette.accent : .clear))
  }
}

/// A cell for each hour of a day. A single shape: iOS keeps a copy of each
/// view for every moment of the timeline.
private struct HourCells: Shape {
  let count: Int

  func path(in rect: CGRect) -> Path {
    var path = Path()
    let height = rect.height / CGFloat(count)
    for hour in 0..<count {
      let cell = CGRect(x: rect.minX, y: rect.minY + CGFloat(hour) * height, width: rect.width, height: height)
      path.addRoundedRect(in: cell.insetBy(dx: 0.5, dy: 0.5), cornerSize: CGSize(width: 3, height: 3))
    }
    return path
  }
}

/// An event with as many whole lines of its title as its box can hold.
private struct EventBox: View {
  let event: any WeekEvent
  let date: Date
  let size: CGSize
  let look: WeekPalette.Look
  let texts: WeekTexts
  let layout: WeekLayout

  var body: some View {
    let bar = event as? WeekSnapshot.Bar
    let shape = BoxShape(isOpenBefore: bar?.before == true, isOpenAfter: bar?.after == true)
    let day = texts.calendar.day(of: date)
    Link(destination: WeekLink.event(id: event.id, start: event.start, end: event.end, day: day).url) {
      ZStack(alignment: .top) {
        shape.fill(look.fill)
        if let outline = look.outline { shape.stroke(outline, lineWidth: 1) }
        if let fit = layout.text(inHeight: size.height) { text(fit) }
      }
      .contentShape(Rectangle())
    }
    .accessibilityLabel(texts.label(of: event, on: date))
  }

  private func text(_ fit: (size: CGFloat, lines: Int)) -> some View {
    let isSingle = fit.lines == 1
    let height = CGFloat(fit.lines) * fit.size * WeekLayout.lineHeight
    let margin: CGFloat = size.width < 30 ? 1.5 : 3
    return content(fit)
      .foregroundColor(look.text)
      .lineLimit(isSingle ? 1 : nil)
      .fixedSize(horizontal: isSingle, vertical: true)
      // What is below the last whole line, or after the end of a single one, is
      // cut: "…" would take the place of three letters.
      .frame(width: max(size.width - 2 * margin, 0), height: height, alignment: isSingle ? .leading : .topLeading)
      .clipped()
      .privacySensitive()
      // A small margin at the top when the box is higher than its text.
      .offset(y: min((size.height - height) / 2, 3))
  }

  /// The title, and the time under it on the wide columns of a tablet.
  private func content(_ fit: (size: CGFloat, lines: Int)) -> Text {
    let title = Text(event.title)
      .font(.system(size: fit.size, weight: .semibold))
      .strikethrough(event.declined == true)
    guard fit.lines > 1, layout.isWide(size.width), let block = event as? WeekSnapshot.Block else { return title }
    let time = Text(texts.times(of: block, width: size.width / layout.scale)).font(.system(size: fit.size - 1))
    return Text("\(title)\n\(time)")
  }
}

/// A box with rounded corners, except on the sides where the event goes on.
private struct BoxShape: Shape {
  let isOpenBefore: Bool
  let isOpenAfter: Bool

  func path(in rect: CGRect) -> Path {
    let radius = min(4, rect.width / 2, rect.height / 2)
    let left = isOpenBefore ? 0 : radius
    let right = isOpenAfter ? 0 : radius
    let topLeft = CGPoint(x: rect.minX, y: rect.minY)
    let topRight = CGPoint(x: rect.maxX, y: rect.minY)
    let bottomRight = CGPoint(x: rect.maxX, y: rect.maxY)
    let bottomLeft = CGPoint(x: rect.minX, y: rect.maxY)
    var path = Path()
    path.move(to: CGPoint(x: rect.midX, y: rect.minY))
    path.addArc(tangent1End: topRight, tangent2End: bottomRight, radius: right)
    path.addArc(tangent1End: bottomRight, tangent2End: bottomLeft, radius: right)
    path.addArc(tangent1End: bottomLeft, tangent2End: topLeft, radius: left)
    path.addArc(tangent1End: topLeft, tangent2End: topRight, radius: left)
    path.closeSubpath()
    return path
  }
}

extension View {
  /// Puts a view at `rect` in a stack aligned on its top left corner.
  fileprivate func placed(in rect: CGRect, alignment: Alignment = .center) -> some View {
    frame(width: rect.width, height: rect.height, alignment: alignment)
      .offset(x: rect.minX, y: rect.minY)
  }

  /// The same place for each button of the header.
  fileprivate func iconFrame(_ scale: CGFloat) -> some View {
    frame(width: 30 * scale)
      .frame(maxHeight: .infinity)
      .contentShape(Rectangle())
  }

  /// In the accent color of a tinted home screen.
  @ViewBuilder
  fileprivate func accentable(_ isAccent: Bool = true) -> some View {
    if #available(iOS 16.0, *) {
      widgetAccentable(isAccent)
    } else {
      self
    }
  }
}

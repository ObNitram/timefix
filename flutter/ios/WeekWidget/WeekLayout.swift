import Foundation

/// The hours a grid of this height can show: all of `from`..<`to` when they
/// fit, and more of them while there is room, else as many as possible from
/// the hour before `nowHour`, or from `nowHour` when there is only one.
func visibleHours(
  from: Int, to: Int, height: CGFloat, minHour: CGFloat, maxHour: CGFloat, nowHour: Int?
) -> Range<Int> {
  let room = min(max(Int(height / minHour), 1), 24)
  if to - from > room {
    let first = min(max((nowHour ?? 9) - (room > 1 ? 1 : 0), from), to - room)
    return first..<first + room
  }
  var first = from
  var last = to
  func hasRoom() -> Bool { height / CGFloat(last - first) > maxHour }
  while hasRoom() && (first > 0 || last < 24) {
    if last < 24 { last += 1 }
    if hasRoom() && first > 0 { first -= 1 }
  }
  return first..<last
}

/// The bars to draw when only `maxLanes` rows fit, and the number of hidden
/// ones for each day, written in the last row. Same rule as `LaneLayout.clip`
/// in lib/ui/layout/lane_layout.dart.
func clip(_ bars: [WeekSnapshot.Bar], maxLanes: Int) -> (visible: [WeekSnapshot.Bar], hidden: [Int]) {
  let isFull = (0..<7).map { day in
    bars.contains { $0.first <= day && day <= $0.last && $0.lane >= maxLanes }
  }
  var visible: [WeekSnapshot.Bar] = []
  var hidden = [Int](repeating: 0, count: 7)
  for bar in bars {
    let isLastRow = bar.lane == maxLanes - 1
    if bar.lane < maxLanes - 1 || isLastRow && !isFull[bar.first...bar.last].contains(true) {
      visible.append(bar)
    } else {
      for day in bar.first...bar.last { hidden[day] += 1 }
    }
  }
  return (visible, hidden)
}

/// Where everything goes in a widget of a given size.
struct WeekLayout {
  /// An hour shows at least one line of text, and half an hour a small one.
  static let minHour: CGFloat = 18
  static let maxHour: CGFloat = 48
  static let lineHeight: CGFloat = 1.2

  /// An event is at least that long in the snapshot, unless midnight cuts it.
  private static let minMinutes = 30

  /// Growth of the text, bounded: beyond, a grid of this size shows nothing.
  let scale: CGFloat

  /// Title and buttons.
  let header: CGRect

  /// Weekday and number on one line: the widget is not high.
  let isCompact: Bool
  let dayHeaderHeight: CGFloat
  let laneHeight: CGFloat
  let lanes: Int
  let bars: [WeekSnapshot.Bar]
  let hiddenBars: [Int]

  /// The hours, under the days and the all-day events.
  let grid: CGRect
  let hours: Range<Int>

  /// Events of each day before and after the visible hours. The marks "↑2" and
  /// "↓1" have a row above and a row under the grid: over it, they would hide
  /// the title of an event.
  let hiddenBefore, hiddenAfter: [Int]
  let markHeight: CGFloat

  private let blocks: [WeekSnapshot.Block]

  /// `textScale` is the size of the text chosen in Settings, `hourLabelWidth`
  /// the width of an hour at the normal size.
  init(week: WeekSnapshot.Week, size: CGSize, textScale: CGFloat, hourLabelWidth: CGFloat, nowHour: Int?) {
    isCompact = size.height < 200
    let scale = min(max(textScale, 1), isCompact ? 1.15 : 1.3)
    self.scale = scale
    let margin: CGFloat = 12
    let width = max(size.width - 2 * margin, 0)
    header = CGRect(x: margin, y: isCompact ? 8 : 10, width: width, height: (isCompact ? 22 : 26) * scale)
    dayHeaderHeight = (isCompact ? 18 : 35) * scale
    laneHeight = 15 * scale

    let maxLanes = isCompact ? 1 : (size.height < 360 ? 2 : 3)
    lanes = min((week.allDay.map(\.lane).max() ?? -1) + 1, maxLanes)
    (bars, hiddenBars) = clip(week.allDay, maxLanes: lanes)

    let top = header.maxY + dayHeaderHeight + CGFloat(lanes) * laneHeight
    let gutter = hourLabelWidth * scale + 4
    let markHeight = 11 * scale
    var grid: CGRect
    var hours: Range<Int>
    var before, after: [Int]
    var marks = (above: false, below: false)
    var needed = marks
    repeat {
      // The rows of the marks leave less room, which may hide more events.
      marks = needed
      // Half of the first hour is written above its line.
      let minY = top + (marks.above ? markHeight + 1 : 5)
      let maxY = size.height - (marks.below ? markHeight + 4 : 10)
      grid = CGRect(x: margin + gutter, y: minY, width: max(width - gutter, 0), height: max(maxY - minY, 0))
      hours = visibleHours(
        from: week.hours[0], to: week.hours[1], height: grid.height, minHour: Self.minHour, maxHour: Self.maxHour,
        nowHour: nowHour)
      before = [Int](repeating: 0, count: 7)
      after = before
      for block in week.timed {
        if block.to <= hours.lowerBound * 60 { before[block.day] += 1 }
        if block.from >= hours.upperBound * 60 { after[block.day] += 1 }
      }
      needed = (marks.above || before.contains { $0 > 0 }, marks.below || after.contains { $0 > 0 })
    } while needed != marks
    self.grid = grid
    self.hours = hours
    hiddenBefore = before
    hiddenAfter = after
    self.markHeight = markHeight
    blocks = week.timed
  }

  var hourHeight: CGFloat { grid.height / CGFloat(hours.count) }
  var dayWidth: CGFloat { grid.width / 7 }

  /// Room for three letters of the weekday and for the time of an event: only
  /// on a tablet.
  func isWide(_ width: CGFloat) -> Bool { width >= 60 * scale }

  /// A whole day, from its header to its last hour.
  func column(_ day: Int) -> CGRect {
    CGRect(
      x: grid.minX + CGFloat(day) * dayWidth, y: header.maxY, width: dayWidth, height: grid.maxY - header.maxY)
  }

  func lane(_ lane: Int, days: ClosedRange<Int>) -> CGRect {
    CGRect(
      x: grid.minX + CGFloat(days.lowerBound) * dayWidth,
      y: header.maxY + dayHeaderHeight + CGFloat(lane) * laneHeight,
      width: CGFloat(days.count) * dayWidth, height: laneHeight
    ).insetBy(dx: 0.5, dy: 0.5)
  }

  /// Nil outside the visible hours.
  func y(minute: Int) -> CGFloat? {
    let hour = CGFloat(minute) / 60
    guard CGFloat(hours.lowerBound) <= hour, hour <= CGFloat(hours.upperBound) else { return nil }
    return grid.minY + (hour - CGFloat(hours.lowerBound)) * hourHeight
  }

  /// The visible part of a block, nil when there is none.
  func frame(of block: WeekSnapshot.Block) -> CGRect? {
    var first = max(block.from, hours.lowerBound * 60)
    var last = min(block.to, hours.upperBound * 60)
    guard first < last else { return nil }
    if last - first < Self.minMinutes {
      // Cut by the first hour, by the last one or by midnight, it would be a
      // line without a title: it takes some of the free time next to it.
      let neighbours = blocks.filter {
        $0.day == block.day && $0.left + $0.width > block.left + 0.001 && $0.left < block.left + block.width - 0.001
      }
      if block.from < first {
        let free = neighbours.map(\.from).filter { $0 >= last }.min() ?? .max
        last = max(last, min(first + Self.minMinutes, free))
      } else {
        let free = neighbours.map(\.to).filter { $0 <= first }.max() ?? 0
        first = min(first, max(last - Self.minMinutes, free))
      }
    }
    guard let top = y(minute: first), let bottom = y(minute: last) else { return nil }
    let frame = CGRect(
      x: column(block.day).minX + CGFloat(block.left) * dayWidth, y: top, width: CGFloat(block.width) * dayWidth,
      height: bottom - top)
    // A gap between neighbours.
    return frame.insetBy(dx: min(0.5, frame.width / 2), dy: min(0.5, frame.height / 2))
  }

  func markAbove(_ day: Int) -> CGRect {
    CGRect(x: column(day).minX, y: grid.minY - 1 - markHeight, width: dayWidth, height: markHeight)
  }

  func markBelow(_ day: Int) -> CGRect {
    CGRect(x: column(day).minX, y: grid.maxY, width: dayWidth, height: markHeight)
  }

  /// Size of the text of an event and number of whole lines, nil when no
  /// readable text fits. The letters are not as high as their line: a single
  /// line may be a bit higher than the box.
  func text(inHeight height: CGFloat) -> (size: CGFloat, lines: Int)? {
    let size = 10 * scale
    let lines = Int((height - 2) / (size * Self.lineHeight))
    if lines > 0 { return (size, lines) }
    let smaller = min(size, height * 0.92)
    return smaller < 7 ? nil : (smaller, 1)
  }
}

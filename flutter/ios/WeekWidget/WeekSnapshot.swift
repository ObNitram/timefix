import Foundation

/// An event placed in a week, above the grid or in it.
protocol WeekEvent {
  var id: String { get }
  var title: String { get }

  /// Milliseconds since 1970.
  var start: Int { get }
  var end: Int { get }

  /// Index in the colors of the snapshot.
  var color: Int { get }
  var declined: Bool? { get }
}

extension WeekEvent {
  func isOver(at date: Date) -> Bool { end <= date.milliseconds }
}

/// The weeks around the current one, computed by the app: see
/// lib/ui/home_widget/week_snapshot.dart.
struct WeekSnapshot: Decodable {
  struct Week: Decodable {
    /// First day.
    let start: String

    /// Milliseconds since 1970 when it begins, in the time zone the hours of
    /// the events are given for.
    let at: Int

    /// First and last hours worth showing.
    let hours: [Int]
    let allDay: [Bar]
    let timed: [Block]
  }

  /// An event above the grid, on whole days.
  struct Bar: WeekEvent, Decodable {
    let id, title: String
    let start, end, color: Int
    let declined: Bool?

    /// Days (0 to 6) and row.
    let first, last, lane: Int

    /// Goes on in the previous or in the next week.
    let before, after: Bool?
  }

  /// An event, or the part of it that is on one day.
  struct Block: WeekEvent, Decodable {
    let id, title: String
    let start, end, color: Int
    let declined: Bool?

    let day: Int

    /// Minutes since midnight.
    let from, to: Int

    /// Fractions of the width of the day.
    let left, width: Double
  }

  struct Look: Decodable {
    let fill, text: String
  }

  struct EventColor: Decodable {
    let fill, text: String

    /// Once the event is over, in the light and in the dark mode.
    let pastLight, pastDark: Look
  }

  let version: Int
  let weeks: [Week]
  let colors: [EventColor]

  /// Nil for something this version of the widget cannot draw.
  static func decode(_ data: Data) -> WeekSnapshot? {
    let snapshot = try? JSONDecoder().decode(WeekSnapshot.self, from: data)
    return snapshot?.isUsable == true ? snapshot : nil
  }

  /// Every number used as an index is checked once, here.
  private var isUsable: Bool {
    func known(_ event: any WeekEvent) -> Bool { colors.indices.contains(event.color) }
    return version == 1
      && weeks.allSatisfy { week in
        week.hours.count == 2 && 0 <= week.hours[0] && week.hours[0] < week.hours[1] && week.hours[1] <= 24
          && week.allDay.allSatisfy { known($0) && 0 <= $0.first && $0.first <= $0.last && $0.last < 7 && $0.lane >= 0 }
          && week.timed.allSatisfy { known($0) && 0 <= $0.day && $0.day < 7 }
      }
  }

  /// A week without events, where a message would say less than the grid.
  static func empty(at now: Date, calendar: Calendar) -> WeekSnapshot {
    let first = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? now
    let week = Week(
      start: calendar.day(of: first), at: first.milliseconds, hours: [8, 19], allDay: [], timed: [])
    return WeekSnapshot(version: 1, weeks: [week], colors: [])
  }
}

/// What the widget shows at some moment.
struct WeekPage {
  let week: WeekSnapshot.Week
  let colors: [WeekSnapshot.EventColor]
  let days: [Date]

  /// Index of today, nil in another week.
  let today: Int?

  /// First days of the weeks the arrows lead to, nil at the ends of the
  /// snapshot.
  let previous, next: String?
  let current: String

  /// Nil when the snapshot does not cover `now`, or was made for a time zone
  /// where it is another time: nothing tells the app that the iPhone has moved,
  /// and the events would be at the wrong hours.
  init?(_ snapshot: WeekSnapshot, at now: Date, chosen: ChosenWeek? = nil, calendar: Calendar) {
    let today = calendar.day(of: now)
    let weeks = snapshot.weeks
    guard weeks.allSatisfy({ calendar.start(of: $0.start)?.milliseconds == $0.at }),
      let current = weeks.lastIndex(where: { $0.start <= today }),
      let index = calendar.week(from: weeks[current].start)?.firstIndex(where: { calendar.day(of: $0) == today })
    else { return nil }
    let choice = chosen?.day == today ? weeks.firstIndex { $0.start == chosen?.start } : nil
    let shown = choice ?? current
    guard let days = calendar.week(from: weeks[shown].start) else { return nil }
    week = weeks[shown]
    colors = snapshot.colors
    self.days = days
    self.today = shown == current ? index : nil
    previous = shown > 0 ? weeks[shown - 1].start : nil
    next = shown + 1 < weeks.count ? weeks[shown + 1].start : nil
    self.current = weeks[current].start
  }
}

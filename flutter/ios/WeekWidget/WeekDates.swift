import Foundation

/// Moments of the snapshot, in milliseconds since 1970.
extension Date {
  init(milliseconds: Int) { self.init(timeIntervalSince1970: Double(milliseconds) / 1000) }

  var milliseconds: Int { Int((timeIntervalSince1970 * 1000).rounded(.down)) }
}

/// Days and moments of the widget. A day is a text such as "2026-11-09", as in
/// the snapshot: in this form days sort as their dates do.
extension Calendar {
  /// Counts days as the app does, whatever the calendar chosen in Settings
  /// (Buddhist, Japanese…).
  static var app: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.locale = .autoupdatingCurrent
    calendar.timeZone = .autoupdatingCurrent
    return calendar
  }

  func day(of date: Date) -> String {
    let parts = dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
  }

  /// The first moment of `day`, nil when there is no such day.
  func start(of day: String) -> Date? {
    let parts = day.split(separator: "-").compactMap { Int($0) }
    guard parts.count == 3,
      let date = date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
      self.day(of: date) == day
    else { return nil }
    return date
  }

  /// The seven days from `first`.
  func week(from first: String) -> [Date]? {
    guard let start = start(of: first) else { return nil }
    return (0..<7).compactMap { date(byAdding: .day, value: $0, to: start) }
  }

  func minute(of date: Date) -> Int {
    component(.hour, from: date) * 60 + component(.minute, from: date)
  }

  /// When the widget has something new to show: every quarter of an hour (the
  /// line of the current time, events that are over) until `reload`, when the
  /// next moments are computed. iOS may do it much later: the two midnights
  /// after it keep at least the right day.
  ///
  /// Each moment is a complete drawing kept by iOS, and an extension has about
  /// 30 MB: not the whole day.
  func moments(from now: Date) -> (dates: [Date], reload: Date) {
    let quarter = 15 * 60.0
    let next = (now.timeIntervalSince1970 / quarter).rounded(.down) + 1
    let quarters = (0..<24).map { Date(timeIntervalSince1970: (next + Double($0)) * quarter) }
    let reload = quarters.last!
    let midnights = (1...2).compactMap { date(byAdding: .day, value: $0, to: startOfDay(for: reload)) }
    return ([now] + quarters + midnights, reload)
  }
}

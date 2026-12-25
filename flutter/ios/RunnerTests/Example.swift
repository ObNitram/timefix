import XCTest

/// The snapshot shared with the tests of Dart and of Android: "today" is
/// Wednesday, November 11, 2026, in Paris.
enum Example {
  static let calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Paris")!
    return calendar
  }()

  static let french = WeekTexts(locale: Locale(identifier: "fr_FR"), calendar: calendar)
  static let english = WeekTexts(locale: Locale(identifier: "en_US"), calendar: calendar)

  static func data() throws -> Data {
    let url = Bundle(for: WeekSnapshotTests.self).url(forResource: "week_widget", withExtension: "json")
    return try Data(contentsOf: XCTUnwrap(url))
  }

  static func snapshot() throws -> WeekSnapshot { try XCTUnwrap(WeekSnapshot.decode(data())) }

  /// "2026-11-11 10:20" in Paris.
  static func date(_ text: String) -> Date {
    let formatter = DateFormatter()
    formatter.calendar = calendar
    formatter.timeZone = calendar.timeZone
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd HH:mm"
    return formatter.date(from: text)!
  }

  static func page(at now: String, chosen: String? = nil) throws -> WeekPage {
    let now = date(now)
    let choice = chosen.map { ChosenWeek(start: $0, day: calendar.day(of: now)) }
    return try XCTUnwrap(WeekPage(snapshot(), at: now, chosen: choice, calendar: calendar))
  }
}

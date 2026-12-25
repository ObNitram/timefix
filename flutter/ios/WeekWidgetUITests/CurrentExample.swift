import XCTest

/// The example of the unit tests, moved by whole weeks so that its richest
/// week is the current one.
enum CurrentExample {
  static func text(at now: Date) throws -> String {
    let url = Bundle(for: WeekWidgetUITests.self).url(forResource: "week_widget", withExtension: "json")
    let json = try JSONSerialization.jsonObject(with: Data(contentsOf: XCTUnwrap(url)))
    var example = try XCTUnwrap(json as? [String: Any])
    let calendar = Calendar.app
    let richest = try XCTUnwrap(calendar.start(of: "2026-11-09"))
    let days = calendar.dateComponents([.day], from: richest, to: calendar.startOfDay(for: now)).day!
    let shift = Int((Double(days) / 7).rounded(.down)) * 7

    example["weeks"] = try XCTUnwrap(example["weeks"] as? [[String: Any]]).map { week in
      let start = try XCTUnwrap(calendar.start(of: XCTUnwrap(week["start"] as? String)))
      var moved = week
      let day = calendar.day(of: calendar.date(byAdding: .day, value: shift, to: start)!)
      moved["start"] = day
      moved["at"] = calendar.start(of: day)!.milliseconds
      for key in ["allDay", "timed"] {
        moved[key] = try XCTUnwrap(week[key] as? [[String: Any]]).map { event in
          var event = event
          for time in ["start", "end"] {
            event[time] = try XCTUnwrap(event[time] as? Int) + shift * 24 * 60 * 60 * 1000
          }
          return event
        }
      }
      return moved
    }
    return String(decoding: try JSONSerialization.data(withJSONObject: example), as: UTF8.self)
  }
}

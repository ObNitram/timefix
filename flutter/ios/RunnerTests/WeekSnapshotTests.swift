import XCTest

final class WeekSnapshotTests: XCTestCase {
  private let calendar = Example.calendar

  func testReadsTheExample() throws {
    let snapshot = try Example.snapshot()
    XCTAssertEqual(snapshot.weeks.count, 17)
    let week = try XCTUnwrap(snapshot.weeks.first { $0.start == "2026-11-09" })
    XCTAssertEqual(week.allDay.count, 4)
    XCTAssertEqual(week.timed.count, 15)
    XCTAssertEqual(week.allDay.last?.after, true)
    XCTAssertNil(week.allDay.last?.before)
    XCTAssertEqual(week.timed.filter { $0.declined == true }.map(\.title), ["Formation sécurité"])
    XCTAssertEqual(week.timed.first { $0.id == "call" }?.left, 0.5)
  }

  func testAnythingElseIsNoData() throws {
    let example = try Example.data()
    let text = String(decoding: example, as: UTF8.self)
    let broken = [
      Data(), Data("{}".utf8), Data("[1".utf8), example.prefix(example.count / 2),
      Data(text.replacingOccurrences(of: "\"version\": 1", with: "\"version\": 2").utf8),
      // Out of the list of colors, out of the week.
      Data(text.replacingOccurrences(of: "\"color\": 6", with: "\"color\": 60").utf8),
      Data(text.replacingOccurrences(of: "\"day\": 6", with: "\"day\": 7").utf8),
    ]
    for data in broken { XCTAssertNil(WeekSnapshot.decode(data)) }
  }

  func testTheWeekChangesAtMidnight() throws {
    let sunday = try Example.page(at: "2026-11-08 23:59")
    XCTAssertEqual(sunday.week.start, "2026-11-02")
    XCTAssertEqual(sunday.today, 6)
    let monday = try Example.page(at: "2026-11-09 00:00")
    XCTAssertEqual(monday.week.start, "2026-11-09")
    XCTAssertEqual(monday.today, 0)
  }

  func testAWeekWithATimeChangeHasSevenDays() throws {
    // Sunday, October 25 has 25 hours in Paris.
    let page = try Example.page(at: "2026-10-25 23:59")
    XCTAssertEqual(page.week.start, "2026-10-19")
    XCTAssertEqual(page.today, 6)
    XCTAssertEqual(page.days, page.days.map(calendar.startOfDay))
    XCTAssertEqual(page.days.map(calendar.day), (19...25).map { "2026-10-\($0)" })
    XCTAssertEqual(calendar.minute(of: Example.date("2026-10-25 14:30")), 14 * 60 + 30)
  }

  func testNoWeekOutsideTheSnapshot() throws {
    let snapshot = try Example.snapshot()
    for day in ["2026-10-11 23:59", "2027-02-08 00:00"] {
      XCTAssertNil(WeekPage(snapshot, at: Example.date(day), calendar: calendar))
    }
    for day in ["2026-10-12 00:00", "2027-02-07 23:59"] {
      XCTAssertNotNil(WeekPage(snapshot, at: Example.date(day), calendar: calendar))
    }
  }

  /// The hours of the snapshot are those of Paris.
  func testNoWeekInAnotherTimeZone() throws {
    let snapshot = try Example.snapshot()
    func page(in zone: String) throws -> WeekPage? {
      var calendar = calendar
      calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
      return WeekPage(snapshot, at: Example.date("2026-11-11 10:20"), calendar: calendar)
    }
    XCTAssertNil(try page(in: "America/New_York"))
    XCTAssertNil(try page(in: "Asia/Tokyo"))
    // The same time as in Paris now, but not all along the weeks.
    XCTAssertNil(try page(in: "Africa/Algiers"))
    XCTAssertNotNil(try page(in: "Europe/Brussels"))
  }

  func testArrowsStopAtTheEnds() throws {
    let current = try Example.page(at: "2026-11-11 10:20")
    XCTAssertEqual(current.previous, "2026-11-02")
    XCTAssertEqual(current.next, "2026-11-16")
    XCTAssertNil(try Example.page(at: "2026-11-11 10:20", chosen: "2026-10-12").previous)
    XCTAssertNil(try Example.page(at: "2026-11-11 10:20", chosen: "2027-02-01").next)
  }

  func testAChosenWeekIsForgottenTheNextDay() throws {
    let snapshot = try Example.snapshot()
    let chosen = ChosenWeek(start: "2026-11-23", day: "2026-11-11")
    func page(_ now: String) -> WeekPage? {
      WeekPage(snapshot, at: Example.date(now), chosen: chosen, calendar: calendar)
    }
    XCTAssertEqual(page("2026-11-11 23:59")?.week.start, "2026-11-23")
    XCTAssertNil(page("2026-11-11 23:59")?.today)
    XCTAssertEqual(page("2026-11-11 23:59")?.current, "2026-11-09")
    XCTAssertEqual(page("2026-11-12 00:00")?.week.start, "2026-11-09")
    XCTAssertEqual(try Example.page(at: "2026-11-11 10:20", chosen: "2020-01-06").week.start, "2026-11-09")
  }

  func testAChosenWeekIsSaved() throws {
    let name = "WeekSnapshotTests"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    defaults.removePersistentDomain(forName: name)
    XCTAssertNil(ChosenWeek.read(from: defaults))
    let chosen = ChosenWeek(start: "2026-11-23", day: "2026-11-11")
    chosen.save(to: defaults)
    XCTAssertEqual(ChosenWeek.read(from: defaults), chosen)
  }

  func testTheEmptyWeekHoldsToday() throws {
    let now = Example.date("2026-11-11 10:20")
    let snapshot = WeekSnapshot.empty(at: now, calendar: calendar)
    let page = try XCTUnwrap(WeekPage(snapshot, at: now, calendar: calendar))
    XCTAssertEqual(page.today.map { calendar.day(of: page.days[$0]) }, "2026-11-11")
  }

  func testMomentsAreQuartersOfAnHourAndMidnights() {
    let now = Example.date("2026-11-11 20:07")
    let (dates, reload) = calendar.moments(from: now)
    XCTAssertEqual(dates[0], now)
    XCTAssertEqual(dates[1], Example.date("2026-11-11 20:15"))
    XCTAssert(dates.contains(Example.date("2026-11-12 00:00")))
    XCTAssertEqual(reload, Example.date("2026-11-12 02:00"))
    XCTAssertEqual(Array(dates.suffix(2)), ["2026-11-13 00:00", "2026-11-14 00:00"].map(Example.date))
    XCTAssertEqual(dates, dates.sorted())
  }

  func testMomentsOnTheDayOfATimeChange() {
    let (dates, reload) = calendar.moments(from: Example.date("2026-10-24 22:00"))
    XCTAssertEqual(dates[1], Example.date("2026-10-24 22:15"))
    XCTAssert(dates.contains(Example.date("2026-10-25 00:00")))
    // Six hours later, one of which is there twice.
    XCTAssertEqual(reload, Example.date("2026-10-25 03:00"))
    XCTAssertEqual(dates.last, Example.date("2026-10-27 00:00"))
  }

  func testAnEventIsOverWhenItEnds() throws {
    let dentist = try XCTUnwrap(try Example.page(at: "2026-11-11 10:20").week.timed.first { $0.id == "dentist" })
    XCTAssertFalse(dentist.isOver(at: Example.date("2026-11-10 11:59")))
    XCTAssert(dentist.isOver(at: Example.date("2026-11-10 12:00")))
  }
}

import XCTest

final class WeekTextsTests: XCTestCase {
  func testTitles() throws {
    func titles(_ start: String, now: String) throws -> [String] {
      let days = try XCTUnwrap(Example.calendar.week(from: start))
      return [Example.french, Example.english].map { $0.title(of: days, now: Example.date(now)) }
    }
    let now = "2026-11-11 10:20"
    XCTAssertEqual(try titles("2026-11-09", now: now), ["Novembre", "November"])
    XCTAssertEqual(try titles("2026-11-30", now: now), ["Nov. – déc.", "Nov – Dec"])
    XCTAssertEqual(try titles("2027-01-04", now: now), ["Janvier 2027", "January 2027"])
    XCTAssertEqual(try titles("2026-12-28", now: now), ["Déc. 2026 – janv. 2027", "Dec 2026 – Jan 2027"])
    let nextYear = "2027-01-02 09:00"
    XCTAssertEqual(try titles("2026-12-28", now: nextYear), ["Déc. 2026 – janv. 2027", "Dec 2026 – Jan 2027"])
    XCTAssertEqual(try titles("2026-11-30", now: nextYear), ["Nov. – déc. 2026", "Nov – Dec 2026"])
  }

  func testDaysAndHours() {
    let wednesday = Example.date("2026-11-11 00:00")
    XCTAssertEqual(Example.french.weekday(wednesday, short: true), "M")
    XCTAssertEqual(Example.french.weekday(wednesday, short: false), "Mer")
    XCTAssertEqual(Example.english.weekday(wednesday, short: false), "Wed")
    XCTAssertEqual(Example.french.dayNumber(wednesday), "11")
    XCTAssertEqual(Example.french.hourLabel(14), "14")
    XCTAssertEqual(plain(Example.english.hourLabel(14)), "2 PM")
  }

  func testWhatVoiceOverReads() throws {
    let page = try Example.page(at: "2026-11-11 10:20")
    let training = try XCTUnwrap(page.week.timed.first { $0.id == "training" })
    XCTAssertEqual(
      Example.french.label(of: training, on: page.days[3]),
      "Formation sécurité, jeudi 12 novembre, 14:00 – 17:00, refusé")
    XCTAssertEqual(
      plain(Example.english.label(of: training, on: page.days[3])),
      "Formation sécurité, Thursday, November 12, 2:00 PM – 5:00 PM, declined")
    XCTAssertEqual(Example.french.label(of: page.week.allDay[0], on: page.days[2]), "Armistice, mercredi 11 novembre")
    // The part of Saturday does not say that the party is on Saturday evening.
    for party in page.week.timed.filter({ $0.id == "party" }) {
      XCTAssertEqual(
        Example.french.label(of: party, on: page.days[party.day]),
        "Fête chez Léa, vendredi 13 novembre, 20:00 – samedi 14 novembre, 01:00")
    }
    for start in ["2026-11-09", "2026-11-16"] {
      let page = try Example.page(at: "2026-11-11 10:20", chosen: start)
      let trip = try XCTUnwrap(page.week.allDay.first { $0.id == "trip" })
      XCTAssertEqual(
        Example.french.label(of: trip, on: page.days[trip.first]),
        "Voyage à Rome, samedi 14 novembre – mardi 17 novembre")
    }
    XCTAssertEqual(Example.french.label(ofDay: page.days[2], isToday: true), "Aujourd’hui, mercredi 11 novembre")
    XCTAssertEqual(
      Example.english.label(of: .more, count: 1, on: page.days[2]), "1 more event, Wednesday, November 11")
    XCTAssertEqual(
      Example.french.label(of: .earlier, count: 2, on: page.days[2]), "2 événements plus tôt, mercredi 11 novembre")
    XCTAssertEqual(
      Example.french.label(of: .later, count: 1, on: page.days[2]), "1 événement plus tard, mercredi 11 novembre")
  }

  func testATimeIsNeverCut() throws {
    let block = try XCTUnwrap(try Example.page(at: "2026-11-11 10:20").week.timed.first { $0.id == "dentist" })
    XCTAssertEqual(Example.french.times(of: block, width: 90), "11:00 – 12:00")
    XCTAssertEqual(plain(Example.english.times(of: block, width: 90)), "11:00 AM")
  }

  /// iOS writes a narrow space before AM and PM.
  private func plain(_ text: String) -> String { text.replacingOccurrences(of: "\u{202F}", with: " ") }
}

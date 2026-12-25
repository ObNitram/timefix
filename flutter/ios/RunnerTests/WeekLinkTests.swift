import XCTest

final class WeekLinkTests: XCTestCase {
  func testAUrlOpensWhatWasTapped() {
    let links: [WeekLink] = [
      .day("2026-11-11"), .week("2026-11-09"), .newEvent,
      .event(id: "a b/é?&=+#%@1", start: -1, end: 1_794_308_400_000, day: "2026-11-10"),
    ]
    for link in links { XCTAssertEqual(WeekLink(link.url), link) }
  }

  func testMessagesForDart() {
    func message(_ link: WeekLink) -> NSDictionary { link.message as NSDictionary }
    XCTAssertEqual(message(.day("2026-11-11")), ["kind": "day", "day": "2026-11-11"])
    XCTAssertEqual(message(.week("2026-11-09")), ["kind": "week", "day": "2026-11-09"])
    XCTAssertEqual(message(.newEvent), ["kind": "insert"])
    XCTAssertEqual(
      message(.event(id: "x", start: 1, end: 2, day: "2026-11-11")),
      ["kind": "event", "id": "x", "start": 1, "end": 2, "day": "2026-11-11"])
  }

  func testOtherUrlsAreIgnored() {
    for text in [
      "https://day?day=2026-11-11",
      "com.googleusercontent.apps.123:/oauth2redirect?code=1",
      "timefix-widget:day?day=2026-11-11",
      "timefix-widget://other?day=2026-11-11",
      "timefix-widget://day",
      "timefix-widget://day?day=2026-02-30",
      "timefix-widget://day?day=2026-11-11-1",
      "timefix-widget://week?day=tomorrow",
      "timefix-widget://event?id=x&start=1&end=2",
      "timefix-widget://event?id=&start=1&end=2&day=2026-11-11",
      "timefix-widget://event?id=x&start=1.5&end=2&day=2026-11-11",
      "timefix-widget://event?id=x&start=1&end=9223372036854775807&day=2026-11-11",
    ] {
      XCTAssertNil(WeekLink(URL(string: text)!), text)
    }
  }
}

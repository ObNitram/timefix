import XCTest

final class WeekLayoutTests: XCTestCase {
  /// The same values as on Android.
  func testVisibleHours() {
    let cases: [(from: Int, to: Int, height: CGFloat, now: Int?, expected: Range<Int>)] = [
      (8, 19, 330, nil, 8..<19),
      (8, 19, 330, 22, 8..<19),
      (6, 23, 180, 14, 13..<23),
      (6, 23, 180, 7, 6..<16),
      (6, 23, 180, 23, 13..<23),
      (6, 23, 180, nil, 8..<18),
      (0, 24, 432, 3, 0..<24),
      (8, 19, 900, nil, 4..<23),
      (8, 19, 2000, nil, 0..<24),
      (8, 19, 10, 12, 12..<13),
      (8, 19, 10, 23, 18..<19),
      (8, 19, 10, 3, 8..<9),
    ]
    for c in cases {
      let hours = visibleHours(from: c.from, to: c.to, height: c.height, minHour: 18, maxHour: 48, nowHour: c.now)
      XCTAssertEqual(hours, c.expected, "\(c)")
    }
  }

  func testBarsThatDoNotFitAreCounted() throws {
    let bars = try Example.page(at: "2026-11-11 10:20").week.allDay
    let two = clip(bars, maxLanes: 2)
    XCTAssertEqual(two.visible.count, 4)
    XCTAssertEqual(two.hidden, [0, 0, 0, 0, 0, 0, 0])
    // The last row of Friday is needed for the number.
    let one = clip(bars, maxLanes: 1)
    XCTAssertEqual(one.visible.map(\.id), ["holiday", "trip"])
    XCTAssertEqual(one.hidden, [0, 0, 0, 1, 2, 0, 0])
  }

  private func layout(_ week: WeekSnapshot.Week, _ size: CGSize, textScale: CGFloat = 1, nowHour: Int? = nil)
    -> WeekLayout
  {
    WeekLayout(week: week, size: size, textScale: textScale, hourLabelWidth: 11, nowHour: nowHour)
  }

  /// `CGRect.contains` is too strict for computed numbers.
  private func isInside(_ inner: CGRect, _ outer: CGRect) -> Bool {
    inner.minX >= outer.minX - 0.01 && inner.maxX <= outer.maxX + 0.01 && inner.minY >= outer.minY - 0.01
      && inner.maxY <= outer.maxY + 0.01
  }

  func testEverythingStaysInTheWidget() throws {
    for start in ["2026-11-09", "2026-11-16", "2026-10-12"] {
      let week = try Example.page(at: "2026-11-11 10:20", chosen: start).week
      for size in Example.sizes.values {
        for textScale in [0.8, 1, 3] as [CGFloat] {
          let layout = layout(week, size, textScale: textScale, nowHour: 10)
          XCTAssertGreaterThanOrEqual(layout.hourHeight, WeekLayout.minHour)
          XCTAssertGreaterThanOrEqual(layout.hours.count, 2, "\(size) \(textScale)")
          XCTAssert(isInside(layout.grid, CGRect(origin: .zero, size: size)))
          for block in week.timed {
            guard let frame = layout.frame(of: block) else { continue }
            XCTAssert(isInside(frame, layout.column(block.day)), "\(block.id) \(size)")
          }
          for day in 0..<7 {
            let above = layout.markAbove(day)
            let below = layout.markBelow(day)
            let lanes = layout.header.maxY + layout.dayHeaderHeight + CGFloat(layout.lanes) * layout.laneHeight
            if layout.hiddenBefore[day] > 0 { XCTAssertGreaterThanOrEqual(above.minY, lanes - 0.01, "\(size)") }
            XCTAssertLessThanOrEqual(above.maxY, layout.grid.minY)
            XCTAssertGreaterThanOrEqual(below.minY, layout.grid.maxY)
            if layout.hiddenAfter[day] > 0 { XCTAssertLessThanOrEqual(below.maxY, size.height, "\(size)") }
          }
          for bar in layout.bars {
            let frame = layout.lane(bar.lane, days: bar.first...bar.last)
            XCTAssertLessThanOrEqual(frame.maxY, layout.grid.minY)
          }
        }
      }
    }
  }

  func testEventsOutsideTheVisibleHoursAreCounted() throws {
    let week = try Example.page(at: "2026-11-11 10:20").week
    let layout = layout(week, CGSize(width: 338, height: 158), nowHour: 10)
    XCTAssertEqual(layout.hours, 9..<12)
    XCTAssertEqual(layout.hiddenBefore, [0, 0, 0, 0, 0, 1, 1])
    XCTAssertEqual(layout.hiddenAfter, [1, 0, 1, 1, 1, 0, 0])
    let hidden = week.timed.filter { layout.frame(of: $0) == nil }.map(\.id)
    XCTAssertEqual(hidden, ["review", "lunch", "training", "party", "party", "run"])
  }

  func testAnEventCutByTheHoursKeepsItsTitle() throws {
    func frames(_ times: [(from: Int, to: Int)], nowHour: Int = 10, hours: Range<Int> = 9..<14) throws -> [CGRect] {
      let blocks = times.enumerated().map { index, time in
        WeekSnapshot.Block(
          id: "\(index)", title: "", start: 0, end: 0, color: 0, declined: nil, day: 2, from: time.from, to: time.to,
          left: 0, width: 1)
      }
      let week = WeekSnapshot.Week(start: "2026-11-09", at: 0, hours: [8, 24], allDay: [], timed: blocks)
      let layout = layout(week, CGSize(width: 338, height: 158), nowHour: nowHour)
      XCTAssertEqual(layout.hours, hours)
      return try blocks.map { try XCTUnwrap(layout.frame(of: $0)) }
    }
    let half = try frames([(10 * 60, 10 * 60 + 30)])[0].height
    // Only five minutes are visible.
    let cut = try frames([(8 * 60, 9 * 60 + 5), (13 * 60 + 55, 15 * 60)])
    XCTAssertEqual(cut[0].height, half, accuracy: 0.01)
    XCTAssertEqual(cut[1].height, half, accuracy: 0.01)
    // Never over the next event.
    let near = try frames([(8 * 60, 9 * 60 + 5), (9 * 60 + 15, 10 * 60)])
    XCTAssertLessThan(near[0].maxY, near[1].minY)
    XCTAssertGreaterThan(near[0].height, 0)
    // One minute before midnight, alone then after another event.
    let night = 24 * 60
    let late = try frames([(night - 1, night)], nowHour: 22, hours: 19..<24)[0]
    XCTAssertEqual(late.height, half, accuracy: 0.01)
    let after = try frames([(22 * 60, night - 20), (night - 1, night)], nowHour: 22, hours: 19..<24)
    XCTAssertLessThan(after[0].maxY, after[1].minY)
    XCTAssertGreaterThan(after[1].height, 0)
  }

  /// The rows of the marks take some of the height only when there are some.
  func testNoRowWithoutMarks() throws {
    let empty = try Example.page(at: "2026-11-11 10:20", chosen: "2026-10-12").week
    let grid = layout(empty, CGSize(width: 338, height: 354)).grid
    XCTAssertEqual(grid.minY, 10 + 26 + 35 + 5)
    XCTAssertEqual(grid.maxY, 354 - 10)
  }

  func testNoRowWithoutAllDayEvents() throws {
    let empty = try Example.page(at: "2026-11-11 10:20", chosen: "2026-11-23").week
    XCTAssertEqual(layout(empty, CGSize(width: 338, height: 354)).lanes, 0)
  }

  func testOnlyWholeLines() throws {
    let week = try Example.page(at: "2026-11-11 10:20").week
    let layout = layout(week, CGSize(width: 338, height: 354))
    XCTAssert(try XCTUnwrap(layout.text(inHeight: 60)) == (10, 4))
    XCTAssert(try XCTUnwrap(layout.text(inHeight: 14)) == (10, 1))
    // Half an hour: smaller, rather than nothing.
    XCTAssertEqual(try XCTUnwrap(layout.text(inHeight: 8)).size, 7.36, accuracy: 0.01)
    XCTAssertNil(layout.text(inHeight: 5))
  }

  func testTheCurrentTimeIsInTheGrid() throws {
    let week = try Example.page(at: "2026-11-11 10:20").week
    let layout = layout(week, CGSize(width: 338, height: 158), nowHour: 10)
    XCTAssertEqual(layout.y(minute: 9 * 60), layout.grid.minY)
    XCTAssertEqual(try XCTUnwrap(layout.y(minute: 12 * 60)), layout.grid.maxY, accuracy: 0.01)
    XCTAssertNil(layout.y(minute: 8 * 60 + 59))
  }
}

extension Example {
  /// Sizes given by Apple, in points:
  /// https://developer.apple.com/design/human-interface-guidelines/widgets#Specifications
  static let sizes: [String: CGSize] = [
    "iphone-se-medium": CGSize(width: 321, height: 148),
    "iphone-se-large": CGSize(width: 321, height: 324),
    "iphone-medium": CGSize(width: 338, height: 158),
    "iphone-large": CGSize(width: 338, height: 354),
    "iphone-max-medium": CGSize(width: 364, height: 170),
    "iphone-max-large": CGSize(width: 364, height: 382),
    "ipad-mini-medium": CGSize(width: 305.5, height: 141),
    "ipad-large": CGSize(width: 342, height: 342),
    "ipad-extra-large": CGSize(width: 715.5, height: 342),
    "ipad-pro-extra-large": CGSize(width: 860, height: 412),
  ]
}

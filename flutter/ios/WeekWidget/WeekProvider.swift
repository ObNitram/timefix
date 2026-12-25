import WidgetKit

struct WeekEntry: TimelineEntry {
  let date: Date

  /// Nil when the app has written nothing for this day: a message is shown.
  let page: WeekPage?
  let texts: WeekTexts
}

struct WeekProvider: TimelineProvider {
  func placeholder(in context: Context) -> WeekEntry { empty(texts: WeekTexts()) }

  func getSnapshot(in context: Context, completion: @escaping (WeekEntry) -> Void) {
    let texts = WeekTexts()
    let entry = entries(of: WeekStore().read(), at: [Date()], texts: texts)[0]
    // The gallery shows what the widget looks like, before the first start of
    // the app too.
    completion(entry.page == nil && context.isPreview ? empty(texts: texts) : entry)
  }

  func getTimeline(in context: Context, completion: @escaping (Timeline<WeekEntry>) -> Void) {
    let texts = WeekTexts()
    let now = Date()
    let (dates, reload) = texts.calendar.moments(from: now)
    let entries = entries(of: WeekStore().read(), at: dates, texts: texts)
    if entries[0].page == nil {
      // The snapshot cannot be read either between a restart of the phone and
      // the first time it is unlocked: try again soon.
      completion(Timeline(entries: [entries[0]], policy: .after(dates[1])))
    } else {
      completion(Timeline(entries: entries, policy: .after(reload)))
    }
  }

  private func entries(of data: Data?, at dates: [Date], texts: WeekTexts) -> [WeekEntry] {
    let snapshot = data.flatMap(WeekSnapshot.decode)
    let chosen = ChosenWeek.read()
    return dates.map { date in
      WeekEntry(
        date: date,
        page: snapshot.flatMap { WeekPage($0, at: date, chosen: chosen, calendar: texts.calendar) },
        texts: texts)
    }
  }

  private func empty(texts: WeekTexts) -> WeekEntry {
    let now = Date()
    let snapshot = WeekSnapshot.empty(at: now, calendar: texts.calendar)
    return WeekEntry(date: now, page: WeekPage(snapshot, at: now, calendar: texts.calendar), texts: texts)
  }
}

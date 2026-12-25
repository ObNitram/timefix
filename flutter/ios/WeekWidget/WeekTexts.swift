import Foundation

/// Texts of the widget, in French or in English like those of the app, and
/// its dates. The labels are complete sentences: they are what VoiceOver reads.
struct WeekTexts {
  let calendar: Calendar
  private let locale: Locale
  private let isFrench: Bool
  private let uses24Hours: Bool

  // Slow to create, and used for each event of each moment.
  private let longDay, time, hour: DateFormatter

  init(locale: Locale = .current, calendar: Calendar = .app) {
    self.calendar = calendar
    self.locale = locale
    isFrench = locale.identifier.hasPrefix("fr")
    // "j" is the hour as in Settings: "14" or "2 PM".
    uses24Hours = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: locale)?.contains("a") != true
    longDay = Self.formatter("EEEEdMMMM", locale, calendar)
    time = Self.formatter("jmm", locale, calendar)
    hour = Self.formatter("j", locale, calendar)
  }

  private static func formatter(_ template: String, _ locale: Locale, _ calendar: Calendar) -> DateFormatter {
    let formatter = DateFormatter()
    formatter.calendar = calendar
    formatter.locale = locale
    formatter.timeZone = calendar.timeZone
    formatter.setLocalizedDateFormatFromTemplate(template)
    return formatter
  }

  // The gallery of widgets.
  var name: String { isFrench ? "Semaine" : "Week" }
  var description: String { isFrench ? "Votre semaine, heure par heure." : "Your week, hour by hour." }

  var noData: String {
    isFrench ? "Ouvrez TimeFix pour afficher votre semaine" : "Open TimeFix to show your week"
  }

  var previousWeek: String { isFrench ? "Semaine précédente" : "Previous week" }
  var nextWeek: String { isFrench ? "Semaine suivante" : "Next week" }
  var currentWeek: String { isFrench ? "Revenir à cette semaine" : "Back to this week" }
  var newEvent: String { isFrench ? "Nouvel événement" : "New event" }

  /// "Novembre", "Nov. – déc.", and the year when it is not entirely the
  /// current one: "Déc. 2026 – janv. 2027".
  func title(of days: [Date], now: Date) -> String {
    let first = days[0]
    let last = days[days.count - 1]
    let year = calendar.component(.year, from: now)
    let years = [first, last].map { calendar.component(.year, from: $0) }
    let withYear = years != [year, year]
    let title: String
    if calendar.isDate(first, equalTo: last, toGranularity: .month) {
      title = month(first, withYear ? "yMMMM" : "LLLL")
    } else {
      // "Janv. – févr. 2027": once is enough.
      let start = month(first, years[0] == years[1] ? "LLL" : "yMMM")
      title = "\(start) – \(month(last, withYear ? "yMMM" : "LLL"))"
    }
    return title.prefix(1).uppercased(with: locale) + title.dropFirst()
  }

  private func month(_ date: Date, _ template: String) -> String {
    Self.formatter(template, locale, calendar).string(from: date)
  }

  /// "L" or "Lun", as in the app.
  func weekday(_ date: Date, short: Bool) -> String {
    let index = calendar.component(.weekday, from: date) - 1
    let names: [String] =
      short ? longDay.veryShortStandaloneWeekdaySymbols : longDay.shortStandaloneWeekdaySymbols
    let name = names[index].replacingOccurrences(of: ".", with: "")
    return name.prefix(1).uppercased(with: locale) + name.dropFirst()
  }

  func dayNumber(_ date: Date) -> String { String(calendar.component(.day, from: date)) }

  /// "14" or "2 PM".
  func hourLabel(_ hour: Int) -> String {
    if uses24Hours { return String(hour) }
    let date = calendar.date(from: DateComponents(year: 2001, month: 1, day: 1, hour: hour))!
    return self.hour.string(from: date)
  }

  /// Width of the widest hour, in points at the normal size.
  var hourLabelWidth: CGFloat { uses24Hours ? 11 : 27 }

  /// "10:00 – 12:00", or only the start when `width` is too small for both: a
  /// time is never cut.
  func times(of event: any WeekEvent, width: CGFloat = .infinity) -> String {
    let start = time(event.start)
    return width < (uses24Hours ? 68 : 106) ? start : "\(start) – \(time(event.end))"
  }

  private func time(_ milliseconds: Int) -> String {
    time.string(from: Date(milliseconds: milliseconds))
  }

  func label(ofDay date: Date, isToday: Bool) -> String {
    let day = longDay.string(from: date)
    return isToday ? "\(isFrench ? "Aujourd’hui" : "Today"), \(day)" : day
  }

  /// "Dentist, Tuesday, November 10, 11:00 AM – 12:00 PM, declined".
  ///
  /// An event of several days says the first and the last one, as nothing else
  /// tells that it goes on after `date`, the first day it has in the week.
  func label(of event: any WeekEvent, on date: Date) -> String {
    var first = Date(milliseconds: event.start)
    // An event that ends at midnight is not on the next day.
    var last = Date(milliseconds: max(event.start, event.end - 1))
    let moment: String
    if let bar = event as? WeekSnapshot.Bar {
      // The days of the snapshot are right even after a change of time zone.
      if bar.before != true { first = date }
      if bar.after != true { last = calendar.date(byAdding: .day, value: bar.last - bar.first, to: date) ?? date }
      let days = [first, last].map(longDay.string)
      moment = days[0] == days[1] ? days[0] : days.joined(separator: " – ")
    } else if calendar.isDate(first, inSameDayAs: last) {
      moment = "\(longDay.string(from: first)), \(times(of: event))"
    } else {
      moment = "\(longDay.string(from: first)), \(time(event.start)) – \(longDay.string(from: last)), \(time(event.end))"
    }
    return [event.title, moment, event.declined == true ? (isFrench ? "refusé" : "declined") : nil]
      .compactMap { $0 }.joined(separator: ", ")
  }

  /// Signs before a number of events that are not drawn: "+3" all-day ones,
  /// "↑2" and "↓1" before and after the visible hours.
  enum Mark: String {
    case more = "+", earlier = "↑", later = "↓"
  }

  func label(of mark: Mark, count: Int, on date: Date) -> String {
    let s = count == 1 ? "" : "s"
    let events: String
    switch mark {
    case .more: events = isFrench ? "autre\(s) événement\(s)" : "more event\(s)"
    case .earlier: events = isFrench ? "événement\(s) plus tôt" : "earlier event\(s)"
    case .later: events = isFrench ? "événement\(s) plus tard" : "later event\(s)"
    }
    return "\(count) \(events), \(longDay.string(from: date))"
  }
}

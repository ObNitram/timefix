import Foundation

/// The week chosen with the arrows of the widget. It is forgotten at the end
/// of the day it was chosen on: the widget shows the current week in the
/// morning.
struct ChosenWeek: Equatable {
  /// First day of the week.
  let start: String

  /// The day it was chosen on.
  let day: String

  private static let key = "chosenWeek"

  static func read(from defaults: UserDefaults? = UserDefaults(suiteName: WeekStore.group)) -> ChosenWeek? {
    guard let saved = defaults?.dictionary(forKey: key) as? [String: String],
      let start = saved["start"], let day = saved["day"]
    else { return nil }
    return ChosenWeek(start: start, day: day)
  }

  func save(to defaults: UserDefaults? = UserDefaults(suiteName: WeekStore.group)) {
    defaults?.set(["start": start, "day": day], forKey: Self.key)
  }
}

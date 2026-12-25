import AppIntents

/// The arrows of the widget. iOS runs it in the extension, then asks for a new
/// timeline.
@available(iOS 17.0, *)
struct ShowWeekIntent: AppIntent {
  static let title: LocalizedStringResource = "Show a week"

  /// Only for the widget, not for Shortcuts.
  static let isDiscoverable: Bool = false

  @Parameter(title: "First day")
  var start: String

  init() {}

  init(start: String) {
    self.start = start
  }

  func perform() async throws -> some IntentResult {
    ChosenWeek(start: start, day: Calendar.app.day(of: Date())).save()
    return .result()
  }
}

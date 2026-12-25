import Foundation

/// The snapshot, in the folder the app shares with its widget.
struct WeekStore {
  static let group = "group.com.obnitram.timefix"

  /// The name iOS knows the widget by.
  static let widgetKind = "WeekWidget"

  /// Nil when the app was signed without the App Group: the widget then shows
  /// its message.
  private let file: URL?

  init(folder: URL? = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)) {
    file = folder?.appendingPathComponent("week.json")
  }

  func read() -> Data? { file.flatMap { try? Data(contentsOf: $0) } }

  /// Whether `text` is stored and was not already.
  func write(_ text: String) -> Bool {
    let data = Data(text.utf8)
    guard var file, data != read() else { return false }
    do {
      // The widget is drawn while the phone is locked too.
      try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try file.setResourceValues(values)
      return true
    } catch {
      NSLog("The week of the widget is not saved: %@", "\(error)")
      return false
    }
  }
}

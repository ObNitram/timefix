import Foundation

/// What a tap in the widget opens, sent to the app as a URL. iOS gives the URLs
/// of a widget to its own app: their scheme is not declared in Info.plist, so
/// that no other app can send them.
enum WeekLink: Equatable {
  case day(String)
  case week(String)
  case event(id: String, start: Int, end: Int, day: String)
  case newEvent

  private static let scheme = "timefix-widget"

  /// Beyond it, a date cannot be read by Dart.
  private static let times = -8_640_000_000_000_000...8_640_000_000_000_000

  init?(_ url: URL) {
    guard url.scheme == Self.scheme, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
      return nil
    }
    func text(_ name: String) -> String? { parts.queryItems?.first { $0.name == name }?.value }
    func time(_ name: String) -> Int? { text(name).flatMap(Int.init).flatMap { Self.times.contains($0) ? $0 : nil } }
    let day = text("day").flatMap { Calendar.app.start(of: $0) == nil ? nil : $0 }
    switch (parts.host, day) {
    case ("day", let day?):
      self = .day(day)
    case ("week", let day?):
      self = .week(day)
    case ("event", let day?):
      guard let id = text("id"), !id.isEmpty, let start = time("start"), let end = time("end") else { return nil }
      self = .event(id: id, start: start, end: end, day: day)
    case ("insert", _):
      self = .newEvent
    default:
      return nil
    }
  }

  var url: URL {
    var parts = URLComponents()
    parts.scheme = Self.scheme
    parts.host = message["kind"] as? String
    parts.queryItems = message.filter { $0.key != "kind" }.sorted { $0.key < $1.key }
      .map { URLQueryItem(name: $0.key, value: "\($0.value)") }
    return parts.url!
  }

  /// As lib/data/platform/launch_intents.dart reads it.
  var message: [String: Any] {
    switch self {
    case .day(let day): return ["kind": "day", "day": day]
    case .week(let day): return ["kind": "week", "day": day]
    case .event(let id, let start, let end, let day):
      return ["kind": "event", "id": id, "start": start, "end": end, "day": day]
    case .newEvent: return ["kind": "insert"]
    }
  }
}

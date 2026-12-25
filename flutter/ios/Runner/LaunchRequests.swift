import Flutter

/// Hands the taps in the widget to launch_intents.dart.
final class LaunchRequests {
  static let shared = LaunchRequests()

  private var channel: FlutterMethodChannel?

  /// Waits for Dart to be ready.
  private var pending: WeekLink?
  private var isReady = false

  /// iOS 26.0 often gives a tap in a widget twice, which would open two editors.
  private var last: (link: WeekLink, time: TimeInterval)?

  func attach(to messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "timefix/launch", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self, call.method == "ready" else { return result(FlutterMethodNotImplemented) }
      self.isReady = true
      let first = self.pending
      self.pending = nil
      result(first?.message)
    }
    self.channel = channel
    isReady = false
  }

  /// Other URLs, such as the one that ends a sign-in with Google, are not for
  /// this class.
  func open(_ urls: [URL]) {
    guard let link = urls.lazy.compactMap({ WeekLink($0) }).first else { return }
    let now = ProcessInfo.processInfo.systemUptime
    if let last, last.link == link, now - last.time < 2 { return }
    last = (link, now)
    if isReady {
      channel?.invokeMethod("open", arguments: link.message)
    } else {
      pending = link
    }
  }
}

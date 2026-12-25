import Flutter
import WidgetKit

/// Receives the weeks computed by Dart and has the widget drawn again.
enum WeekWidgetChannel {
  static func register(with registry: FlutterPluginRegistry) {
    guard let registrar = registry.registrar(forPlugin: "TimefixWidget") else { return }
    let channel = FlutterMethodChannel(name: "timefix/widget", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { call, result in
      // Not "pin": on iOS an app cannot add its widget to the home screen.
      guard call.method == "update", let text = call.arguments as? String else {
        return result(FlutterMethodNotImplemented)
      }
      // iOS limits how often a widget is drawn in a day.
      if WeekStore().write(text) {
        WidgetCenter.shared.reloadTimelines(ofKind: WeekStore.widgetKind)
      }
      result(nil)
    }
  }
}

import Flutter
import UIKit
import UserNotifications
import flutter_local_notifications
import workmanager_apple

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // Reminder notifications are shown even while the app is open, and taps
    // are forwarded to flutter_local_notifications.
    UNUserNotificationCenter.current().delegate = self as UNUserNotificationCenterDelegate

    // Background refresh (background_refresh.dart). iOS may launch the app
    // only for it, without any scene, and requires the handler to exist
    // before this method returns: the plugin would register it too late.
    WorkmanagerPlugin.setPluginRegistrantCallback { registry in
      GeneratedPluginRegistrant.register(with: registry)
      WeekWidgetChannel.register(with: registry)
    }
    WorkmanagerPlugin.registerPeriodicTask(
      withIdentifier: "com.obnitram.timefix.refresh",
      earliestBeginInSeconds: NSNumber(value: 30 * 60)
    )
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    // Plugins for the background isolate that handles "Snooze" actions.
    FlutterLocalNotificationsPlugin.setPluginRegistrantCallback { registry in
      GeneratedPluginRegistrant.register(with: registry)
      WeekWidgetChannel.register(with: registry)
    }
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    WeekWidgetChannel.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "TimefixLaunch") {
      LaunchRequests.shared.attach(to: registrar.messenger())
    }

    // "Grant" for AlarmKit: the "Alarms" switch is on the app's page of the
    // Settings app.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "TimefixReminders") {
      let channel = FlutterMethodChannel(name: "timefix/reminders", binaryMessenger: registrar.messenger())
      channel.setMethodCallHandler { call, result in
        switch call.method {
        case "openAppSettings":
          if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
          }
          result(nil)
        default:
          result(FlutterMethodNotImplemented)
        }
      }
    }
  }
}

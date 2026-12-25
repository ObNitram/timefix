import 'package:flutter/services.dart';

/// The home-screen widget, drawn by native code: `packages/timefix_widget` on
/// Android, `ios/WeekWidget` on iOS.
class WeekWidgetPlatform {
  const WeekWidgetPlatform();

  static const _channel = MethodChannel('timefix/widget');

  /// Gives the widget what it has to show: see `weekWidgetSnapshot`.
  Future<void> update(String snapshot) => _call<void>('update', snapshot);

  /// Whether the app can ask the launcher to add the widget. On iOS, only the
  /// user can add one, from the home screen.
  Future<bool> canPin() async => await _call<bool>('canPin') ?? false;

  /// Asks the launcher to add the widget; it lets the user confirm. False when
  /// it does not even ask.
  Future<bool> pin() async => await _call<bool>('pin') ?? false;

  Future<T?> _call<T>(String method, [Object? argument]) async {
    try {
      return await _channel.invokeMethod<T>(method, argument);
    } on MissingPluginException {
      // Tests, and what iOS cannot do.
      return null;
    }
  }
}

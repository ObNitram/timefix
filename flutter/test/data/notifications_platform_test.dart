import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timefix/data/reminders/notifications_reminder_platform.dart';
import 'package:timefix/data/reminders/reminder_platform.dart';
import 'package:timefix/domain/reminders.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;

/// What the app asks to the Android side of the plugins.
void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const notifications = MethodChannel('dexterous.com/flutter/local_notifications');
  const alarms = MethodChannel('timefix/alarms');

  /// Titles handed to the system.
  final scheduled = <String>[];

  setUp(() {
    tzdata.initializeTimeZones();
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    scheduled.clear();
    messenger.setMockMethodCallHandler(notifications, (call) async {
      // The system takes its time.
      await Future<void>.delayed(const Duration(milliseconds: 400));
      if (call.method == 'zonedSchedule') scheduled.add((call.arguments as Map)['title'] as String);
      return null;
    });
    messenger.setMockMethodCallHandler(alarms, (call) async {
      if (call.method == 'schedule') {
        for (final a in (call.arguments as Map)['alarms'] as List) {
          scheduled.add((a as Map)['title'] as String);
        }
      }
      return null;
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(notifications, null);
    messenger.setMockMethodCallHandler(alarms, null);
  });

  test('alerts whose time comes while they are being scheduled are not lost', () async {
    final now = DateTime.now();
    ReminderAlert alert(int id, ReminderType type, Duration fromNow) => ReminderAlert(
        id: id,
        type: type,
        fireAt: now.add(fromNow),
        title: '$id',
        body: '',
        eventId: '$id',
        start: now.add(const Duration(hours: 1)),
        end: now.add(const Duration(hours: 2)));
    await NotificationsReminderPlatform().scheduleAll([
      // Due since the alerts were computed.
      alert(1, ReminderType.push, const Duration(milliseconds: -200)),
      alert(2, ReminderType.alarm, const Duration(milliseconds: -100)),
      alert(3, ReminderType.push, const Duration(milliseconds: 300)),
      alert(4, ReminderType.push, const Duration(hours: 1)),
    ], const AlarmOptions(sound: 'system', vibrate: true, autoStop: Duration(minutes: 5), snooze: Duration(minutes: 10)));
    expect(scheduled..sort(), ['1', '2', '3', '4']);
  });
}

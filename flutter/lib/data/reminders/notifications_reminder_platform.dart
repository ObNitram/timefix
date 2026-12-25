import 'dart:convert';
import 'dart:io';
import 'dart:ui' show DartPluginRegistrant;

import 'package:alarm_kit/alarm_kit.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/timezone.dart' as tz;
import 'package:uuid/uuid.dart';

import '../../domain/reminder_planner.dart' show snoozedAlertId;
import '../../domain/reminders.dart';
import 'reminder_platform.dart';

const _ringPrefix = 'ring:';
const _plainPrefix = 'rem:';
const _actionStop = 'stop';
const _actionSnooze = 'snooze';
const _iosAlarmCategory = 'timefix_alarm';

/// Snoozes made by the iOS background isolate, one key each, until the app
/// reads them. SharedPreferencesAsync keeps no per-isolate cache.
const _backgroundSnoozePrefix = 'timefix.backgroundSnooze.';

/// AlarmKit snooze needs a widget extension (countdown presentation) that
/// must be created in Xcode. Set to true once it exists (see README).
const alarmKitSnoozeEnabled = false;

/// Reminders through the system notification service
/// (flutter_local_notifications), the ringing service of this app for alarms
/// on Android, and Apple AlarmKit for alarms on iOS 26+.
///
/// * push: standard notification;
/// * full screen: Android full-screen intent, iOS Time Sensitive notification;
/// * alarm: Android foreground service playing the alarm sound (see
///   `packages/timefix_reminders`: the sound of a notification stops as soon
///   as the shade is opened or another notification arrives); iOS 26+ AlarmKit
///   alarm, older iOS a Time Sensitive notification.
///
/// Times are sent in UTC: a local wall time is ambiguous during the hour
/// repeated when DST ends.
class NotificationsReminderPlatform implements ReminderPlatform {
  NotificationsReminderPlatform();

  final _fln = FlutterLocalNotificationsPlugin();

  /// The app's activity: ringing screen over the lock screen.
  static const _activity = MethodChannel('timefix/reminders');

  /// Alarms and device state; also available to background isolates.
  static const _alarms = MethodChannel('timefix/alarms');
  bool? _alarmKitUsable;

  bool get _isIos => Platform.isIOS;
  AndroidFlutterLocalNotificationsPlugin? get _android =>
      _fln.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
  IOSFlutterLocalNotificationsPlugin? get _ios =>
      _fln.resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>();

  @override
  int get maxPending => _isIos ? 60 : 120;

  @override
  Duration get planningHorizon => _isIos ? const Duration(days: 21) : const Duration(days: 35);

  @override
  Future<void> initialize({
    required ReminderTexts texts,
    required void Function(ReminderResponse response) onResponse,
  }) async {
    await _fln.initialize(
      settings: InitializationSettings(
        android: const AndroidInitializationSettings('ic_stat_reminder'),
        iOS: DarwinInitializationSettings(
          // Permissions are asked when the first reminder is created.
          requestAlertPermission: false,
          requestBadgePermission: false,
          requestSoundPermission: false,
          notificationCategories: [
            DarwinNotificationCategory(_iosAlarmCategory, actions: [
              DarwinNotificationAction.plain(_actionStop, texts.stop,
                  options: {DarwinNotificationActionOption.destructive}),
              DarwinNotificationAction.plain(_actionSnooze, texts.snooze),
            ]),
          ],
        ),
      ),
      onDidReceiveNotificationResponse: (r) {
        final response = _toResponse(r);
        if (response != null) onResponse(response);
      },
      onDidReceiveBackgroundNotificationResponse: reminderNotificationBackgroundHandler,
    );
    if (_isIos) await _installIosSounds();
  }

  @override
  Future<ReminderResponse?> takeLaunchResponse() async {
    final details = await _fln.getNotificationAppLaunchDetails();
    if (details == null || !details.didNotificationLaunchApp) return null;
    final r = details.notificationResponse;
    return r == null ? null : _toResponse(r);
  }

  static ReminderResponse? _toResponse(NotificationResponse r) {
    final decoded = decodeReminderPayload(r.payload);
    if (decoded == null) return null;
    final action = switch (r.actionId) {
      _actionStop => ReminderAction.stop,
      _actionSnooze => ReminderAction.snooze,
      _ => ReminderAction.open,
    };
    return ReminderResponse(decoded.alert, action);
  }

  // ---------------------------------------------------------------------------
  // Scheduling
  // ---------------------------------------------------------------------------

  @override
  Future<void> schedule(ReminderAlert alert, AlarmOptions options) => scheduleAll([alert], options);

  @override
  Future<void> scheduleAll(List<ReminderAlert> alerts, AlarmOptions options) async {
    if (!_isIos) {
      // Also without any alarm: the texts are used by the notification of
      // missed reminders after a restart of the phone.
      await _alarms.invokeMethod<void>('schedule', androidAlarmBatch(alerts, options));
    }
    for (var alert in alerts) {
      // Its time may have come while the others were being scheduled, and the
      // system refuses a time that has passed.
      final soonest = DateTime.now().add(const Duration(seconds: 2));
      if (alert.fireAt.isBefore(soonest)) alert = alert.copyWith(fireAt: soonest);
      if (alert.type == ReminderType.alarm) {
        if (!_isIos) continue;
        if (await _scheduleAlarmKit(alert, options)) {
          await _fln.cancel(id: alert.id); // no leftover notification fallback
          continue;
        }
        await _cancelAlarmKit(alert.id);
      }
      await _zonedSchedule(_fln, alert, options, tz.TZDateTime.from(alert.fireAt, tz.UTC));
    }
  }

  /// Shared with the background isolate (snooze from the notification).
  static Future<void> _zonedSchedule(FlutterLocalNotificationsPlugin fln, ReminderAlert alert,
      AlarmOptions options, tz.TZDateTime when) async {
    Future<void> run(AndroidScheduleMode mode) => fln.zonedSchedule(
          id: alert.id,
          scheduledDate: when,
          title: alert.title,
          body: alert.body,
          payload: encodeReminderPayload(alert, options),
          notificationDetails: _details(alert.type, options),
          androidScheduleMode: mode,
        );
    try {
      await run(AndroidScheduleMode.exactAllowWhileIdle);
    } on PlatformException catch (e) {
      // Exact alarms not allowed: deliver anyway, possibly a few minutes late.
      if (e.code != 'exact_alarms_not_permitted') rethrow;
      await run(AndroidScheduleMode.inexactAllowWhileIdle);
    }
  }

  static NotificationDetails _details(ReminderType type, AlarmOptions o) {
    switch (type) {
      case ReminderType.push:
        return NotificationDetails(
          android: AndroidNotificationDetails(
            'timefix_reminders_v1',
            o.channelPushName,
            channelDescription: o.channelPushDescription,
            icon: 'ic_stat_reminder',
            importance: Importance.high,
            priority: Priority.high,
            category: AndroidNotificationCategory.reminder,
          ),
          iOS: const DarwinNotificationDetails(
            presentAlert: true,
            presentBanner: true,
            presentList: true,
            presentSound: true,
            interruptionLevel: InterruptionLevel.active,
          ),
        );
      case ReminderType.fullScreen:
        return NotificationDetails(
          android: AndroidNotificationDetails(
            'timefix_ring_fullscreen_v1',
            o.channelFullScreenName,
            channelDescription: o.channelFullScreenDescription,
            icon: 'ic_stat_reminder',
            importance: Importance.max,
            priority: Priority.max,
            category: AndroidNotificationCategory.event,
            fullScreenIntent: true,
            visibility: o.showDetails ? NotificationVisibility.public : NotificationVisibility.private,
          ),
          iOS: const DarwinNotificationDetails(
            presentAlert: true,
            presentBanner: true,
            presentList: true,
            presentSound: true,
            interruptionLevel: InterruptionLevel.timeSensitive,
          ),
        );
      case ReminderType.alarm:
        // iOS only: Android alarms are not notifications of this plugin.
        return NotificationDetails(
          iOS: DarwinNotificationDetails(
            presentAlert: true,
            presentBanner: true,
            presentList: true,
            presentSound: true,
            // Notifications cannot use the iOS alarm tone: "system" gets the
            // classic bundled ringtone (28 s) instead of the short ding.
            sound: 'timefix_alarm_${o.sound == 'system' ? 'classic' : o.sound}.caf',
            interruptionLevel: InterruptionLevel.timeSensitive,
            categoryIdentifier: _iosAlarmCategory,
          ),
        );
    }
  }

  // ---------------------------------------------------------------------------
  // AlarmKit (iOS 26+)
  // ---------------------------------------------------------------------------

  static String _alarmKitId(int id) => const Uuid().v5(Namespace.url.value, 'timefix:alarm:$id');

  /// Cached for a run of scheduling; refreshed by [permissions], which the
  /// reminder service calls at the start of every run.
  Future<bool> _alarmKitReady() async {
    if (_alarmKitUsable != null) return _alarmKitUsable!;
    try {
      _alarmKitUsable = await AlarmKit.instance.isSupported() &&
          await AlarmKit.instance.authorizationState() == AlarmAuthorization.authorized;
    } catch (_) {
      _alarmKitUsable = false;
    }
    return _alarmKitUsable!;
  }

  /// Returns false when AlarmKit cannot be used (the caller falls back to a
  /// Time Sensitive notification).
  Future<bool> _scheduleAlarmKit(ReminderAlert alert, AlarmOptions o) async {
    if (!await _alarmKitReady()) return false;
    final id = _alarmKitId(alert.id);
    try {
      await _cancelAlarmKit(alert.id);
      await AlarmKit.instance.scheduleAlarm(
        id: id,
        schedule: AlarmSchedule.fixed(alert.fireAt),
        tint: const Color(0xFF1A73E8),
        sound: o.sound == 'system' ? null : 'timefix_alarm_${o.sound}.caf',
        postAlert: alarmKitSnoozeEnabled ? o.snooze : null,
        presentation: AlarmPresentation(
          alert: AlarmAlert(
            title: alert.title,
            stopButton: AlarmButton(text: o.stopLabel, systemImageName: 'stop.fill'),
            secondaryButton:
                alarmKitSnoozeEnabled ? AlarmButton(text: o.snoozeLabel, systemImageName: 'zzz') : null,
            secondaryBehavior: alarmKitSnoozeEnabled ? AlarmSecondaryBehavior.countdown : null,
          ),
          countdown: alarmKitSnoozeEnabled ? AlarmCountdown(title: alert.title) : null,
        ),
      );
      return true;
    } on AlarmKitException {
      return false; // limit reached, not authorized…: use a notification
    }
  }

  Future<void> _cancelAlarmKit(int id) async {
    try {
      // Also when authorization was revoked: alarms already handed to
      // AlarmKit must not ring for deleted events.
      await AlarmKit.instance.cancel(_alarmKitId(id));
    } catch (_) {
      // Unknown id or unsupported.
    }
  }

  // ---------------------------------------------------------------------------
  // Cancel / stop
  // ---------------------------------------------------------------------------

  Future<bool> _alarmKitSupported() async {
    try {
      return await AlarmKit.instance.isSupported();
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> cancel(Iterable<int> ids) async {
    final alarmKit = _isIos && await _alarmKitSupported();
    if (!_isIos) await _alarms.invokeMethod<void>('cancel', {'ids': ids.toList()});
    for (final id in ids) {
      await _fln.cancel(id: id);
      if (alarmKit) await _cancelAlarmKit(id);
    }
  }

  @override
  Future<void> stop(int id) async {
    if (!_isIos) await _alarms.invokeMethod<void>('stop', {'id': id});
    await _fln.cancel(id: id);
    await _stopAlarmKit(id);
  }

  @override
  Future<void> expire(ReminderAlert alert, AlarmOptions options) async {
    // On iOS the notification of the alarm stays in the notification centre.
    if (_isIos) return _stopAlarmKit(alert.id);
    await _alarms.invokeMethod<void>('expire', {'id': alert.id});
  }

  Future<void> _stopAlarmKit(int id) async {
    if (_isIos && await _alarmKitSupported()) {
      try {
        await AlarmKit.instance.stop(_alarmKitId(id));
      } catch (_) {}
    }
  }

  @override
  Future<bool?> isRinging(int id) async {
    try {
      if (_isIos && await _alarmKitReady()) {
        final alarm = (await AlarmKit.instance.alarms())
            .where((a) => a.id.toLowerCase() == _alarmKitId(id))
            .firstOrNull;
        if (alarm != null) return alarm.state == AlarmState.alerting;
      }
      if ((await ringingAlerts()).any((a) => a.id == id)) return true;
      final active = await _fln.getActiveNotifications();
      // A missed reminder keeps the id of its alarm, with a tag.
      return active.any((n) => n.id == id && n.tag == null);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<List<ReminderAlert>> ringingAlerts() async =>
      _isIos ? const [] : _alertsOf(await _invokeAlarms<List<Object?>>('ringing'));

  @override
  Future<bool> isDeviceLocked() async =>
      !_isIos && (await _invokeAlarms<bool>('isDeviceLocked') ?? false);

  static List<ReminderAlert> _alertsOf(List<Object?>? payloads) => [
        for (final p in payloads ?? const <Object?>[]) ?decodeReminderPayload(p as String?)?.alert,
      ];

  /// Null when the phone cannot answer.
  Future<T?> _invokeAlarms<T>(String method) async {
    try {
      return await _alarms.invokeMethod<T>(method);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<bool?> areScheduled(List<int> ids) async {
    try {
      if (!_isIos) {
        return await _alarms.invokeMethod<bool>('areScheduled', {'ids': ids});
      }
      final pending = {for (final r in await _fln.pendingNotificationRequests()) r.id};
      final alarms = <String>{};
      if (await _alarmKitReady()) {
        alarms.addAll((await AlarmKit.instance.alarms()).map((a) => a.id.toLowerCase()));
      }
      return ids.every((id) => pending.contains(id) || alarms.contains(_alarmKitId(id)));
    } catch (_) {
      return null;
    }
  }

  @override
  Future<List<ReminderAlert>> takeBackgroundSnoozes() async {
    if (!_isIos) return _alertsOf(await _invokeAlarms<List<Object?>>('takeSnoozes'));
    final result = <ReminderAlert>[];
    try {
      final store = SharedPreferencesAsync();
      final keys = (await store.getKeys()).where((k) => k.startsWith(_backgroundSnoozePrefix));
      for (final key in keys) {
        final raw = await store.getString(key);
        await store.remove(key);
        if (raw == null) continue;
        final alert = ReminderAlert.fromPayload(raw);
        if (alert != null) result.add(alert);
      }
    } catch (_) {
      // Unreadable: the snoozes still ring, they are just not tracked.
    }
    return result;
  }

  @override
  Future<void> enterRing() => _invoke('enterRing');

  @override
  Future<void> leaveRing({required bool background}) => _invoke('leaveRing', {'background': background});

  Future<void> _invoke(String method, [Object? args]) async {
    if (_isIos) return;
    try {
      await _activity.invokeMethod<void>(method, args);
    } on MissingPluginException {
      // Not running in the app's activity.
    }
  }

  // ---------------------------------------------------------------------------
  // Permissions
  // ---------------------------------------------------------------------------

  @override
  Future<Map<ReminderPermission, PermissionState>> permissions() async {
    PermissionState of(bool? granted) =>
        granted == true ? PermissionState.granted : PermissionState.denied;
    final result = {for (final p in ReminderPermission.values) p: PermissionState.unsupported};
    if (_isIos) {
      final perms = await _ios?.checkPermissions();
      result[ReminderPermission.notifications] = of(perms?.isEnabled);
      _alarmKitUsable = false;
      try {
        if (await AlarmKit.instance.isSupported()) {
          final state = await AlarmKit.instance.authorizationState();
          _alarmKitUsable = state == AlarmAuthorization.authorized;
          result[ReminderPermission.alarmKit] = of(_alarmKitUsable);
        }
      } catch (_) {}
      return result;
    }
    final android = _android;
    if (android == null) return result;
    result[ReminderPermission.notifications] = of(await android.areNotificationsEnabled());
    result[ReminderPermission.exactAlarms] = of(await android.canScheduleExactNotifications());
    result[ReminderPermission.fullScreen] = of(await _alarms.invokeMethod<bool>('canUseFullScreenIntent'));
    return result;
  }

  @override
  Future<void> request(ReminderPermission permission, {bool openSettingsIfDenied = false}) async {
    switch (permission) {
      case ReminderPermission.notifications:
        final granted = _isIos
            ? await _ios?.requestPermissions(alert: true, badge: true, sound: true)
            : await _android?.requestNotificationsPermission();
        // Already refused: the system shows no dialog any more.
        if (granted != true && openSettingsIfDenied) await _fln.openAppNotificationSettings();
      case ReminderPermission.exactAlarms:
        await _android?.requestExactAlarmsPermission();
      case ReminderPermission.fullScreen:
        await _android?.requestFullScreenIntentPermission();
      case ReminderPermission.alarmKit:
        try {
          final state = await AlarmKit.instance.authorizationState();
          if (state == AlarmAuthorization.notDetermined) {
            await AlarmKit.instance.requestAuthorization();
          } else if (state == AlarmAuthorization.denied && openSettingsIfDenied) {
            // The "Alarms" switch is on the app's own page of the Settings
            // app (not its Notifications page).
            await _activity.invokeMethod<void>('openAppSettings');
          }
        } catch (_) {}
        _alarmKitUsable = null;
    }
  }

  // ---------------------------------------------------------------------------
  // iOS sounds: notification sounds are looked up in Library/Sounds.
  // ---------------------------------------------------------------------------

  static Future<void> _installIosSounds() async {
    try {
      final dir = Directory('${(await getLibraryDirectory()).path}/Sounds');
      await dir.create(recursive: true);
      for (final name in const ['classic', 'digital', 'gentle']) {
        final data = await rootBundle.load('assets/sounds/timefix_alarm_$name.caf');
        final file = File('${dir.path}/timefix_alarm_$name.caf');
        if (await file.exists() && await file.length() == data.lengthInBytes) continue;
        await file.writeAsBytes(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes), flush: true);
      }
    } catch (_) {
      // The default sound is used instead.
    }
  }
}

// -----------------------------------------------------------------------------
// Payload: the alert, and for an iOS alarm the options its "Snooze" button
// needs to schedule it again from the background isolate, without the app.
// -----------------------------------------------------------------------------

@visibleForTesting
String encodeReminderPayload(ReminderAlert alert, AlarmOptions options, {bool? ios}) {
  final prefix = alert.type == ReminderType.push ? _plainPrefix : _ringPrefix;
  return '$prefix${jsonEncode({
        'a': jsonDecode(alert.toPayload()),
        if (alert.type == ReminderType.alarm && (ios ?? Platform.isIOS)) 'o': options.toJson(),
      })}';
}

@visibleForTesting
({ReminderAlert alert, AlarmOptions? options})? decodeReminderPayload(String? payload) {
  if (payload == null) return null;
  final prefix = [_ringPrefix, _plainPrefix].where(payload.startsWith).firstOrNull;
  if (prefix == null) return null;
  try {
    final m = jsonDecode(payload.substring(prefix.length)) as Map<String, dynamic>;
    final alert = ReminderAlert.fromPayload(jsonEncode(m['a']));
    if (alert == null) return null;
    final options = m['o'] as Map<String, dynamic>?;
    return (alert: alert, options: options == null ? null : AlarmOptions.fromJson(options));
  } catch (_) {
    return null;
  }
}

/// The alarms among [alerts] and everything the Android service needs to ring
/// them without the app: times, texts and behaviour.
@visibleForTesting
Map<String, Object?> androidAlarmBatch(Iterable<ReminderAlert> alerts, AlarmOptions o) => {
      'options': {
        'sound': o.sound,
        'vibrate': o.vibrate,
        'autoStopMs': o.autoStop.inMilliseconds,
        'snoozeMs': o.snooze.inMilliseconds,
        'showDetails': o.showDetails,
        'stop': o.stopLabel,
        'snooze': o.snoozeLabel,
        'missed': o.missedLabel,
        'missedMany': o.missedManyLabel,
        'hidden': o.hiddenLabel,
        'channelAlarm': o.channelAlarmName,
        'channelAlarmDescription': o.channelAlarmDescription,
        'channelMissed': o.channelMissedName,
        'channelMissedDescription': o.channelMissedDescription,
      },
      'alarms': [
        for (final a in alerts)
          if (a.type == ReminderType.alarm)
            {
              'id': a.id,
              'at': a.fireAt.millisecondsSinceEpoch,
              'title': a.title,
              'body': a.body,
              'payload': encodeReminderPayload(a, o, ios: false),
              'snoozeId': snoozedAlertId(a.id),
            },
      ],
    };

/// "Snooze" tapped on the notification of an iOS alarm while the app is not
/// running. Runs in a separate isolate: no database, no time zone database
/// (UTC is enough to compute "now + snooze").
@pragma('vm:entry-point')
Future<void> reminderNotificationBackgroundHandler(NotificationResponse response) async {
  if (response.actionId != _actionSnooze) return; // Stop: already cancelled natively
  // Plugins implemented in Dart (notifications, preferences) in this isolate.
  DartPluginRegistrant.ensureInitialized();
  final decoded = decodeReminderPayload(response.payload);
  final options = decoded?.options;
  if (decoded == null || options == null) return;
  final at = tz.TZDateTime.now(tz.UTC).add(options.snooze);
  final snoozed = decoded.alert.copyWith(id: snoozedAlertId(decoded.alert.id), fireAt: at);
  await NotificationsReminderPlatform._zonedSchedule(
      FlutterLocalNotificationsPlugin(), snoozed, options, at);
  // Tell the app (cancelled with its event, known when tapped).
  try {
    await SharedPreferencesAsync().setString('$_backgroundSnoozePrefix${snoozed.id}', snoozed.toPayload());
  } catch (_) {}
}

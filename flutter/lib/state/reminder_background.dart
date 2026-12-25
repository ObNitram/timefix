import 'dart:async';
import 'dart:io' show Platform;
import 'dart:ui' show DartPluginRegistrant;

import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:workmanager/workmanager.dart';

import '../core/time_zone.dart';
import '../data/db/sqlite_calendar_repository.dart';
import '../data/reminders/background_refresh.dart';
import '../data/reminders/notifications_reminder_platform.dart';
import '../data/reminders/refresh_handshake.dart';
import '../domain/models.dart';
import 'providers.dart';
import 'reminder_providers.dart';
import 'settings.dart';
import 'week_widget.dart';

/// Entry point of the background tasks, in an isolate started by the system.
@pragma('vm:entry-point')
void backgroundRefreshDispatcher() {
  Workmanager().executeTask((task, _) async {
    try {
      DartPluginRegistrant.ensureInitialized();
      await _run(sync: task != rescheduleTask);
    } catch (e) {
      // Retrying sooner than the next period would only drain the battery.
      debugPrint('Background refresh failed: $e');
    }
    return true;
  });
}

/// iOS grants about 30 seconds in total.
Duration get _syncTime => Platform.isIOS ? const Duration(seconds: 18) : const Duration(minutes: 5);

Future<void> _run({required bool sync}) async {
  // The app is running (in the background too): it owns the data and the
  // alarms, and does the work itself.
  if (await RefreshHandshake.ask(RefreshHandshake.app,
      message: [sync, appLocale().languageCode], timeout: _syncTime * 1.2)) {
    return;
  }
  final done = Completer<void>();
  final presence = RefreshHandshake.listen(RefreshHandshake.job, (_) => done.future);
  try {
    tzdata.initializeTimeZones();
    await refreshDeviceTimeZone();
    final repository = await SqliteCalendarRepository.open(shared: false);
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(await SharedPreferences.getInstance()),
      repositoryProvider.overrideWithValue(repository),
      reminderPlatformProvider.overrideWithValue(NotificationsReminderPlatform()),
    ]);
    try {
      await refreshInBackground(container, sync: sync, syncTime: _syncTime);
    } finally {
      container.dispose();
      await repository.close();
    }
  } finally {
    done.complete();
    presence.close();
  }
}

/// Syncs the accounts (at most [syncTime]), then updates the alerts and the
/// home-screen widget.
@visibleForTesting
Future<void> refreshInBackground(ProviderContainer container,
    {required bool sync, required Duration syncTime}) async {
  if (sync) {
    final repository = container.read(repositoryProvider);
    final before = {for (final s in await repository.getSources()) s.id: s};
    final report = await container
        .read(syncServiceProvider)
        .syncAll()
        .then<Map<String, String>>((r) => r.errors)
        .timeout(syncTime, onTimeout: () => const {});
    for (final MapEntry(key: id, value: failure) in report.entries) {
      // Android signs in to Google silently only while the app is on screen,
      // and an iPhone that was not unlocked since it started gives no password
      // (errSecInteractionNotAllowed): that is not an error of the account to
      // show in the settings.
      final source = await repository.getSource(id);
      if (source == null) continue;
      if (source.type != SourceType.google && !failure.contains('-25308')) continue;
      final error = before[id]?.lastError;
      await repository.upsertSource(source.copyWith(lastError: error, clearError: error == null));
    }
  }
  try {
    await container.read(reminderServiceProvider).reschedule();
  } finally {
    await container.read(weekWidgetProvider).update();
  }
}

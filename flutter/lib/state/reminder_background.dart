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
      return true;
    } catch (e) {
      debugPrint('Background refresh failed: $e');
      // Retrying a refresh sooner than the next period would only drain the
      // battery. After a change of time zone, the alarms are wrong until then.
      return task != rescheduleTask;
    }
  }, onTaskStopped: (_, _) => _stop());
}

/// iOS grants about 30 seconds in total.
Duration get _syncTime => Platform.isIOS ? const Duration(seconds: 18) : const Duration(minutes: 5);

/// What the task of this isolate holds, for [_stop].
RefreshHandshake? _turn;
Future<SqliteCalendarRepository>? _database;

/// The system stops the task (the network is lost, it takes too long), then
/// destroys its isolate: a transaction left open would lock the database for
/// the app until the end of the process.
Future<void> _stop() async {
  try {
    await _database?.then((repository) => repository.close()).timeout(const Duration(seconds: 5));
  } catch (e) {
    debugPrint('The database was not closed: $e');
  } finally {
    _turn?.abandon();
  }
}

Future<void> _run({required bool sync}) => takeTurn(sync: sync, timeout: _syncTime * 1.2, (serve) async {
      tzdata.initializeTimeZones();
      final repository = await (_database = SqliteCalendarRepository.open(shared: false));
      try {
        final container = ProviderContainer(overrides: [
          sharedPreferencesProvider.overrideWithValue(await SharedPreferences.getInstance()),
          repositoryProvider.overrideWithValue(repository),
          reminderPlatformProvider.overrideWithValue(NotificationsReminderPlatform()),
        ]);
        try {
          await serve(({required sync}) => refreshInBackground(container, sync: sync, syncTime: _syncTime));
        } finally {
          container.dispose();
        }
      } finally {
        await repository.close();
      }
    });

typedef Refresh = Future<void> Function({required bool sync});

/// Only one isolate works on the data and the alarms: the app when it is
/// running (in the background too), else the first task started. It also does
/// what the others ask, at once: a sync may take minutes.
///
/// [work] opens the data, gives what refreshes it to `serve`, and closes it.
/// It is not called when another isolate did the refresh.
@visibleForTesting
Future<void> takeTurn(
  Future<void> Function(Future<void> Function(Refresh refresh) serve) work, {
  required bool sync,
  required Duration timeout,
}) async {
  final ready = Completer<Refresh>();
  final done = Completer<void>();
  final requests = <Future<void>>[];
  Future<void> request(bool sync) {
    final request = ready.future.then((refresh) => refresh(sync: sync));
    requests.add(request..ignore());
    return request;
  }

  final message = [sync, appLocale().languageCode];
  RefreshHandshake? turn;
  while (turn == null) {
    if (await RefreshHandshake.ask(RefreshHandshake.app, message: message, timeout: timeout)) return;
    turn = _turn = RefreshHandshake.listenUnlessTaken(
        RefreshHandshake.job,
        (message) => switch (message) {
              // Another task.
              [final bool sync, _] => request(sync),
              // The app only waits.
              _ => done.future,
            });
    if (turn == null &&
        await RefreshHandshake.ask(RefreshHandshake.job, message: message, timeout: timeout, forgetIfGone: true)) {
      return;
    }
  }
  final mine = turn;
  request(sync);
  try {
    await work((refresh) async {
      ready.complete(refresh);
      Object? failure;
      // Others may come in the meantime.
      for (var i = 0; i < requests.length; i++) {
        await requests[i].catchError((Object e) {
          failure ??= e;
        });
      }
      mine.close();
      if (failure case final failure?) throw failure;
    });
  } catch (e) {
    if (!ready.isCompleted) ready.completeError(e);
    rethrow;
  } finally {
    mine.close();
    done.complete();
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
  // The app was opened during the sync: the alarms are now its own.
  if (sync &&
      await RefreshHandshake.ask(RefreshHandshake.app,
          message: [false, appLocale().languageCode], timeout: const Duration(minutes: 1))) {
    return;
  }
  // The phone may have changed time zone in the meantime.
  await refreshDeviceTimeZone();
  try {
    await container.read(reminderServiceProvider).reschedule();
  } finally {
    await container.read(weekWidgetProvider).update();
  }
}

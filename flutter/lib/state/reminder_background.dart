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
  _Task? task;
  Workmanager().executeTask((name, _) async {
    try {
      DartPluginRegistrant.ensureInitialized();
      await (task = _Task()).run(sync: name != rescheduleTask);
      return true;
    } catch (e) {
      debugPrint('Background refresh failed: $e');
      // Retrying a refresh sooner than the next period would only drain the
      // battery. After a change of time zone, the alarms are wrong until then.
      return name != rescheduleTask;
    }
  }, onTaskStopped: (_, _) async => task?.stop());
}

/// iOS grants about 30 seconds in total.
Duration get _syncTime => Platform.isIOS ? const Duration(seconds: 18) : const Duration(minutes: 5);

class _Task {
  final _time = Stopwatch()..start();
  bool _stopped = false;
  var _left = Completer<void>();
  Future<SqliteCalendarRepository>? _database;
  Future<void>? _working;

  Future<void> run({required bool sync}) => takeTurn((serve) => _working = _work(serve),
      sync: sync, timeout: _syncTime * 1.2, leave: _leave);

  Future<void> _work(Future<void> Function(Refresh refresh) serve) async {
    if (_stopped) throw StateError('Stopped by the system');
    // It may be the second time, when the app has left at once.
    final left = _left = Completer();
    tzdata.initializeTimeZones();
    final repository = await (_database = SqliteCalendarRepository.open());
    try {
      final container = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(await SharedPreferences.getInstance()),
        repositoryProvider.overrideWithValue(repository),
        reminderPlatformProvider.overrideWithValue(NotificationsReminderPlatform()),
      ]);
      try {
        await serve(({required sync}) =>
            refreshInBackground(container, sync: sync, syncTime: _syncTime - _time.elapsed, stopped: left.future));
      } finally {
        container.dispose();
      }
    } finally {
      await repository.close();
    }
  }

  /// Ends [_work] early. Closing the database cancels a transaction in
  /// progress, and what was not saved is synced again later.
  void _leave() {
    if (!_left.isCompleted) _left.complete();
    _database?.then((repository) => repository.close()).ignore();
  }

  /// The system stops the task (the network is lost, it takes too long), then
  /// destroys its isolate: a transaction left open would lock the database
  /// until the end of the process.
  Future<void> stop() async {
    _stopped = true;
    _leave();
    await _working?.timeout(const Duration(seconds: 5)).catchError((Object _) {});
  }
}

/// What the background tasks see of the app. main() takes the name before it
/// opens the database.
final appPresenceProvider =
    Provider<RefreshHandshake>((ref) => RefreshHandshake.reserve(RefreshHandshake.app));

/// The app starts: the background task at work closes the database, which the
/// app can then open. The app does the same work itself.
Future<void> stopBackgroundRefresh() async {
  try {
    await RefreshHandshake.ask(RefreshHandshake.job,
        timeout: const Duration(seconds: 15), forgetIfGone: true);
  } catch (e) {
    debugPrint('The background refresh does not stop: $e');
  }
}

typedef Refresh = Future<void> Function({required bool sync});

/// Only one isolate works on the data and the alarms: the app when it is
/// running (in the background too), else the first task started. It also does
/// what the others ask, at once: a sync may take minutes.
///
/// [work] opens the data, gives what refreshes it to `serve`, and closes it.
/// It is not called when another isolate did the refresh. [leave] ends it
/// early, when the app starts: the task then waits until the app has done the
/// work, as the system would not run it again if the app were closed before.
@visibleForTesting
Future<void> takeTurn(
  Future<void> Function(Future<void> Function(Refresh refresh) serve) work, {
  required bool sync,
  required Duration timeout,
  required void Function() leave,
}) async {
  final language = appLocale().languageCode;
  final message = [sync, language];
  // iOS counts the time of the whole task.
  final time = Stopwatch()..start();
  Future<bool> ask(String name, {bool forgetIfGone = false}) => RefreshHandshake.ask(name,
      message: message, timeout: timeout - time.elapsed, forgetIfGone: forgetIfGone);
  Future<bool> askApp() => ask(RefreshHandshake.app);

  while (!await askApp()) {
    final turn = RefreshHandshake.reserveUnlessTaken(RefreshHandshake.job);
    if (turn == null) {
      if (await ask(RefreshHandshake.job, forgetIfGone: true)) return;
      // It has left without doing it.
      continue;
    }
    final ready = Completer<Refresh>();
    final requests = <Future<void>>[];
    Future<void> request(bool sync) {
      final request = ready.future.then((refresh) => refresh(sync: sync));
      requests.add(request..ignore());
      return request;
    }

    var working = false, ending = false, appStarts = false;
    turn.serve((message) {
      switch (message) {
        // Another task. The language of this one does not change any more.
        case [final bool sync, final String asked] when asked == language && !ending:
          return request(sync);
        case null:
          appStarts = true;
          working ? leave() : turn.close();
      }
      // Answered by the end of the turn.
      return Completer<void>().future;
    });
    try {
      // The app may have looked for a task just before this one took the name.
      if (await askApp()) return;
      if (appStarts) continue;
      working = true;
      request(sync);
      await work((refresh) async {
        ready.complete(refresh);
        Object? failure;
        // Others may come in the meantime.
        for (var i = 0; i < requests.length; i++) {
          await requests[i].catchError((Object e) {
            failure ??= e;
          });
        }
        ending = true;
        if (failure case final failure?) throw failure;
      });
      return;
    } catch (_) {
      if (!appStarts) rethrow;
    } finally {
      turn.close();
    }
  }
}

/// Syncs the accounts (at most [syncTime]), then updates the alerts and the
/// home-screen widget. A sync does not wait for the network after [stopped].
@visibleForTesting
Future<void> refreshInBackground(ProviderContainer container,
    {required bool sync, required Duration syncTime, Future<void>? stopped}) async {
  // Before the sync: it is the zone of the events that give none.
  await refreshDeviceTimeZone();
  if (sync) {
    final repository = container.read(repositoryProvider);
    final before = {for (final s in await repository.getSources()) s.id: s};
    final report = await Future.any([
      container
          .read(syncServiceProvider)
          .syncAll()
          .then<Map<String, String>>((r) => r.errors)
          .timeout(syncTime, onTimeout: () => const {}),
      if (stopped != null) stopped.then((_) => throw StateError('The background refresh was stopped')),
    ]);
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
  // The phone may have changed time zone in the meantime.
  if (sync) await refreshDeviceTimeZone();
  try {
    await container.read(reminderServiceProvider).reschedule();
  } finally {
    await container.read(weekWidgetProvider).update();
  }
}

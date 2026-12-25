import 'package:flutter/foundation.dart' show debugPrint;
import 'package:workmanager/workmanager.dart';

/// Name of the periodic refresh. On iOS it is also the identifier listed in
/// `BGTaskSchedulerPermittedIdentifiers` (Info.plist, AppDelegate.swift).
const refreshTask = 'com.obnitram.timefix.refresh';

/// One-off task started by Android when the time zone or the language of the
/// phone changes (BootReceiver.kt): writes the alerts and the home-screen
/// widget again without the network.
const rescheduleTask = 'com.obnitram.timefix.reschedule';

/// Work done from time to time while the app is closed: changes made on
/// another device move or remove the alerts of this one, and appear in the
/// home-screen widget.
abstract class BackgroundRefresh {
  Future<void> setEnabled(bool enabled);
}

/// For platforms without background work, and tests.
class NoBackgroundRefresh implements BackgroundRefresh {
  /// Last value set.
  bool? enabled;

  @override
  Future<void> setEnabled(bool enabled) async => this.enabled = enabled;
}

/// Android WorkManager and iOS BGTaskScheduler. iOS decides alone when, and
/// whether, the task runs.
class WorkmanagerBackgroundRefresh implements BackgroundRefresh {
  WorkmanagerBackgroundRefresh(this._dispatcher);

  /// Top-level function running the tasks in an isolate of their own.
  final Function _dispatcher;

  static const _frequency = Duration(minutes: 30);

  @override
  Future<void> setEnabled(bool enabled) async {
    try {
      final workmanager = Workmanager();
      // Also when disabled: a change of time zone uses the dispatcher.
      await workmanager.initialize(_dispatcher);
      if (!enabled) {
        await workmanager.cancelByUniqueName(refreshTask);
        return;
      }
      await workmanager.registerPeriodicTask(
        refreshTask,
        refreshTask,
        frequency: _frequency,
        initialDelay: _frequency,
        constraints: Constraints(networkType: NetworkType.connected),
        existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
      );
    } catch (e) {
      // Reminders then depend on opening the app, as without this feature.
      debugPrint('Background refresh not available: $e');
    }
  }
}

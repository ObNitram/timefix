import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;

import 'app.dart';
import 'core/time_zone.dart';
import 'data/db/sqlite_calendar_repository.dart';
import 'data/reminders/background_refresh.dart';
import 'data/reminders/notifications_reminder_platform.dart';
import 'data/reminders/refresh_handshake.dart';
import 'state/reminder_background.dart';
import 'state/reminder_providers.dart';
import 'state/providers.dart';
import 'state/settings.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Before the data is read: only one isolate may use it.
  final presence = RefreshHandshake.reserve(RefreshHandshake.app);
  await stopBackgroundRefresh();

  tzdata.initializeTimeZones();
  await refreshDeviceTimeZone();

  final prefs = await SharedPreferences.getInstance();
  final repository = await SqliteCalendarRepository.open();

  runApp(ProviderScope(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      repositoryProvider.overrideWithValue(repository),
      appPresenceProvider.overrideWithValue(presence),
      reminderPlatformProvider.overrideWithValue(NotificationsReminderPlatform()),
      backgroundRefreshProvider
          .overrideWithValue(WorkmanagerBackgroundRefresh(backgroundRefreshDispatcher)),
    ],
    child: const TimefixApp(),
  ));
}

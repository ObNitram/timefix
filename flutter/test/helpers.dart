import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timefix/app.dart';
import 'package:timefix/core/colors.dart';
import 'package:timefix/core/date_utils.dart';
import 'package:timefix/data/calendar_repository.dart';
import 'package:timefix/data/credentials.dart';
import 'package:timefix/data/reminders/reminder_platform.dart';
import 'package:timefix/data/google/google_calendar_service.dart';
import 'package:timefix/domain/models.dart';
import 'package:timefix/state/clock.dart';
import 'package:timefix/state/providers.dart';
import 'package:timefix/state/reminder_providers.dart';
import 'package:timefix/state/settings.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;

import 'fakes/fake_caldav_server.dart';
import 'fakes/fake_google_gateway.dart';

export 'fakes/fake_google_gateway.dart';

/// Days that start at 1:00 in the time zone of this machine: in Chile, in
/// Lebanon or in the Azores, clocks go forward at midnight.
final lateDays = [
  for (var day = DateTime(2026); day.year < 2028; day = dayFrom(day, 1))
    if (day.hour != 0) day,
];

/// For the tests that need [lateDays].
final Object noLateDays =
    lateDays.isEmpty ? 'Clocks do not change at midnight in this time zone' : false;

/// Loads the real Roboto and Material Icons fonts: the letters of the default
/// test font are all squares of the same width.
Future<void> loadAppFonts() async {
  // Beside the test engine, in the cache of the SDK that runs the tests.
  final artifacts = File(Platform.resolvedExecutable).parent.parent.parent.path;
  Future<ByteData> load(String file) async =>
      ByteData.sublistView(await File('$artifacts/material_fonts/$file').readAsBytes());
  final roboto = FontLoader('Roboto')
    ..addFont(load('Roboto-Regular.ttf'))
    ..addFont(load('Roboto-Medium.ttf'))
    ..addFont(load('Roboto-Bold.ttf'));
  await roboto.load();
  await (FontLoader('MaterialIcons')..addFont(load('MaterialIcons-Regular.otf'))).load();
}

/// The app goes to the background, through all the states a phone reports.
void leaveApp(WidgetTester tester) {
  for (final state in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
    tester.binding.handleAppLifecycleStateChanged(state);
  }
}

/// The app comes back on screen.
void returnToApp(WidgetTester tester) {
  for (final state in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
    tester.binding.handleAppLifecycleStateChanged(state);
  }
}

/// Repository with a local source, two calendars and a few events around
/// today.
Future<InMemoryCalendarRepository> seededRepository({DateTime? today}) async {
  final repo = InMemoryCalendarRepository();
  final t = dateOnly(today ?? DateTime.now());
  await repo.upsertSource(
      const CalendarSource(id: 'local', type: SourceType.local, name: 'Local'));
  await repo.upsertCalendar(CalendarInfo(
      id: 'local:default', sourceId: 'local', name: 'Mon calendrier', color: calendarPalette[6].color));
  await repo.upsertCalendar(CalendarInfo(
      id: 'local:sport', sourceId: 'local', name: 'Sport', color: calendarPalette[4].color, sortOrder: 1));

  CalendarEvent ev(String id, String cal, String title, DateTime s, DateTime e,
          {bool allDay = false, String? rrule, String? location}) =>
      CalendarEvent(
          id: id,
          calendarId: cal,
          title: title,
          start: s,
          end: e,
          allDay: allDay,
          rrule: rrule,
          location: location);

  final events = [
    ev('1', 'local:default', 'Réunion d\'équipe', t.add(const Duration(hours: 9)),
        t.add(const Duration(hours: 10)), location: 'Salle A'),
    ev('2', 'local:default', 'Déjeuner avec Paul', t.add(const Duration(hours: 12, minutes: 30)),
        t.add(const Duration(hours: 13, minutes: 30))),
    ev('3', 'local:sport', 'Course à pied', addDays(t, 1).add(const Duration(hours: 7)),
        addDays(t, 1).add(const Duration(hours: 8)), rrule: 'FREQ=WEEKLY'),
    ev('4', 'local:default', 'Vacances', addDays(t, 3), addDays(t, 6), allDay: true),
    ev('5', 'local:default', 'Revue de code', addDays(t, 2).add(const Duration(hours: 14)),
        addDays(t, 2).add(const Duration(hours: 15, minutes: 30))),
    ev('6', 'local:sport', 'Yoga', addDays(t, 2).add(const Duration(hours: 14, minutes: 30)),
        addDays(t, 2).add(const Duration(hours: 15, minutes: 30))),
    ev('7', 'local:default', 'Anniversaire', addDays(t, -2), addDays(t, -1),
        allDay: true, rrule: 'FREQ=YEARLY'),
  ];
  for (final e in events) {
    await repo.upsertEvent(e);
  }
  return repo;
}

/// [now] freezes the clock of the app (see [clockProvider]).
Future<Widget> buildTestApp({
  required CalendarRepository repository,
  DateTime? now,
  CredentialStore? credentials,
  FakeCalDavServer? caldav,
  GoogleCalendarGateway? google,
  ReminderPlatform? reminders,
  Map<String, Object> prefs = const {},
  List<Override> overrides = const [],
  bool syncOnStart = false,
}) async {
  tzdata.initializeTimeZones();
  SharedPreferences.setMockInitialValues(prefs);
  final sp = await SharedPreferences.getInstance();
  return ProviderScope(
    overrides: [
      sharedPreferencesProvider.overrideWithValue(sp),
      repositoryProvider.overrideWithValue(repository),
      if (now != null) clockProvider.overrideWithValue(() => now),
      credentialStoreProvider.overrideWithValue(credentials ?? InMemoryCredentialStore()),
      if (caldav != null) calDavClientFactoryProvider.overrideWithValue(caldav.client),
      googleGatewayProvider.overrideWithValue(google ?? FakeGoogleGateway()),
      reminderPlatformProvider.overrideWithValue(reminders ?? FakeReminderPlatform()),
      ...overrides,
    ],
    child: TimefixApp(syncOnStart: syncOnStart),
  );
}

import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:googleapis/calendar/v3.dart' as gcal;
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:timefix/data/calendar_repository.dart';
import 'package:timefix/data/db/sqlite_calendar_repository.dart';
import 'package:timefix/data/reminders/refresh_handshake.dart';
import 'package:timefix/data/reminders/reminder_platform.dart';
import 'package:timefix/domain/models.dart';
import 'package:timefix/domain/reminders.dart';
import 'package:timefix/state/clock.dart';
import 'package:timefix/state/providers.dart';
import 'package:timefix/state/reminder_background.dart';
import 'package:timefix/state/reminder_providers.dart';
import 'package:timefix/state/settings.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;

import '../helpers.dart';

/// Android cannot sign in to Google while the app is closed.
class _SignedOutGoogle extends FakeGoogleGateway {
  @override
  Future<List<gcal.CalendarListEntry>> listCalendars({bool interactive = false}) async =>
      throw StateError('sign in needs a screen');
}

void main() {
  final now = DateTime(2026, 11, 10, 8);

  group('refresh while the app is closed', () {
    late CalendarRepository repository;
    late FakeReminderPlatform platform;
    late SharedPreferences prefs;
    late ProviderContainer container;

    setUp(() async {
      tzdata.initializeTimeZones();
      SharedPreferences.setMockInitialValues({});
      prefs = await SharedPreferences.getInstance();
      platform = FakeReminderPlatform();
      repository = await seededRepository(today: now);
      await repository.upsertEvent(CalendarEvent(
          id: 'd', calendarId: 'local:default', title: 'Dentiste', start: DateTime(2026, 11, 10, 14),
          end: DateTime(2026, 11, 10, 15), reminders: const [Reminder(30, ReminderType.push)]));
      await repository.upsertSource(const CalendarSource(id: 'google', type: SourceType.google, name: 'Google'));
      container = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        repositoryProvider.overrideWithValue(repository),
        clockProvider.overrideWithValue(() => now),
        googleGatewayProvider.overrideWithValue(_SignedOutGoogle()),
        reminderPlatformProvider.overrideWithValue(platform),
      ]);
      addTearDown(container.dispose);
    });

    test('schedules the reminders again, with or without the network', () async {
      for (final sync in [true, false]) {
        platform.scheduled.clear();
        await prefs.clear();
        await refreshInBackground(container, sync: sync, syncTime: const Duration(seconds: 5));
        expect(platform.scheduled.values.map((a) => a.title), ['Dentiste'], reason: 'sync: $sync');
      }
    });

    test('a Google account that cannot be reached from there shows no error', () async {
      await refreshInBackground(container, sync: true, syncTime: const Duration(seconds: 5));
      expect((await repository.getSource('google'))!.lastError, isNull);
      // An error already shown stays.
      final source = (await repository.getSource('google'))!;
      await repository.upsertSource(source.copyWith(lastError: 'Session expirée'));
      await refreshInBackground(container, sync: true, syncTime: const Duration(seconds: 5));
      expect((await repository.getSource('google'))!.lastError, 'Session expirée');
    });
  });

  group('the app and the background refresh take turns', () {
    test('nobody there', () async {
      expect(await RefreshHandshake.ask('test.none', timeout: const Duration(seconds: 1)), isFalse);
    });

    test('waits for the work of the other one', () async {
      final work = Completer<void>();
      final received = <Object?>[];
      final other = RefreshHandshake.listen('test.busy', (message) {
        received.add(message);
        return work.future;
      });
      addTearDown(other.close);
      var done = false;
      final asked = RefreshHandshake.ask('test.busy', message: true, timeout: const Duration(seconds: 30))
          .then((worked) => (done = true, worked).$2);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(received, [true]);
      expect(done, isFalse);
      work.complete();
      expect(await asked, isTrue);
    });

    test('does not wait for ever', () async {
      final other = RefreshHandshake.listen('test.stuck', (_) => Completer<void>().future);
      addTearDown(other.close);
      expect(await RefreshHandshake.ask('test.stuck', timeout: const Duration(milliseconds: 20)), isTrue);
    });

    test('closing one keeps the name of the one started after it', () async {
      final old = RefreshHandshake.listen('test.twice', (_) async {});
      final next = RefreshHandshake.listen('test.twice', (_) async {});
      old.close();
      expect(await RefreshHandshake.ask('test.twice', timeout: const Duration(seconds: 1)), isTrue);
      next.close();
      expect(await RefreshHandshake.ask('test.twice', timeout: const Duration(seconds: 1)), isFalse);
    });
  });

  test('the database of the app stays open when the background refresh closes its own', () async {
    sqfliteFfiInit();
    final dir = await Directory.systemTemp.createTemp('timefix_refresh');
    addTearDown(() => dir.delete(recursive: true));
    final path = p.join(dir.path, 'timefix.db');
    final app = await SqliteCalendarRepository.open(factory: databaseFactoryFfi, path: path);
    addTearDown(app.close);
    final job = await SqliteCalendarRepository.open(factory: databaseFactoryFfi, path: path, shared: false);
    await job.upsertSource(const CalendarSource(id: 'local', type: SourceType.local, name: 'Local'));
    await job.close();
    expect((await app.getSources()).single.name, 'Local');
  });
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:ui' show IsolateNameServer;

import 'package:flutter/foundation.dart' show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:googleapis/calendar/v3.dart' as gcal;
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:timefix/data/calendar_repository.dart';
import 'package:timefix/data/credentials.dart';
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

import '../fakes/fake_caldav_server.dart';
import '../helpers.dart';

/// An iPhone that was not unlocked since it started (errSecInteractionNotAllowed).
class _LockedPhone extends InMemoryCredentialStore {
  bool locked = false;

  @override
  Future<String?> read(String key) => locked
      ? throw PlatformException(
          code: 'Unexpected security result code',
          message: 'Code: -25308, Message: User interaction is not allowed.')
      : super.read(key);
}

/// Android cannot sign in to Google while the app is closed.
class _SignedOutGoogle extends FakeGoogleGateway {
  @override
  Future<List<gcal.CalendarListEntry>> listCalendars({bool interactive = false}) async =>
      throw StateError('sign in needs a screen');
}

/// Another connection is saving during the first two tries.
class _BusyFactory extends Fake implements DatabaseFactory {
  int tries = 0;

  @override
  Future<Database> openDatabase(String path, {OpenDatabaseOptions? options}) async =>
      throw ++tries < 3 ? _Busy() : UnimplementedError();
}

class _Busy extends DatabaseException {
  _Busy() : super('database is locked (code 5 SQLITE_BUSY): , while compiling: PRAGMA journal_mode');

  @override
  int? getResultCode() => 5;

  @override
  Object? get result => null;
}

void main() {
  final now = DateTime(2026, 11, 10, 8);

  group('refresh while the app is closed', () {
    late CalendarRepository repository;
    late FakeReminderPlatform platform;
    late SharedPreferences prefs;
    late ProviderContainer container;

    setUp(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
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

    test('writes the home-screen widget, in the week of the phone', () async {
      final updates = <String>[];
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('timefix/widget');
      messenger.setMockMethodCallHandler(channel, (call) async => updates.add(call.arguments as String));
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final dispatcher = TestWidgetsFlutterBinding.instance.platformDispatcher;
      addTearDown(dispatcher.clearLocalesTestValue);
      for (final (locales, monday) in [
        (const [Locale('fr', 'FR')], '2026-11-09'),
        (const [Locale('de', 'DE'), Locale('fr', 'FR')], '2026-11-09'),
        (const [Locale('en', 'US')], '2026-11-08'),
      ]) {
        dispatcher.localesTestValue = locales;
        await refreshInBackground(container, sync: false, syncTime: const Duration(seconds: 5));
        final weeks = (jsonDecode(updates.last) as Map)['weeks'] as List;
        final week = weeks.singleWhere((w) => (w as Map)['start'] == monday) as Map;
        expect([for (final e in week['timed'] as List) (e as Map)['title']], contains('Dentiste'));
      }
    });

    test('leaves the alarms to the app when it was opened during the sync', () async {
      final asked = <Object?>[];
      final app = RefreshHandshake.listen(RefreshHandshake.app, (message) async => asked.add(message));
      await refreshInBackground(container, sync: true, syncTime: const Duration(seconds: 5));
      expect(platform.scheduled, isEmpty);
      expect((asked.single! as List).first, isFalse);
      app.close();
      await refreshInBackground(container, sync: true, syncTime: const Duration(seconds: 5));
      expect(platform.scheduled, isNotEmpty);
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

  test('a phone that gives no password yet is not an error of the account', () async {
    tzdata.initializeTimeZones();
    SharedPreferences.setMockInitialValues({});
    final server = FakeCalDavServer()..addCalendar('home', 'Perso');
    final repository = InMemoryCalendarRepository();
    final credentials = _LockedPhone();
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(await SharedPreferences.getInstance()),
      repositoryProvider.overrideWithValue(repository),
      credentialStoreProvider.overrideWithValue(credentials),
      calDavClientFactoryProvider.overrideWithValue(server.client),
      googleGatewayProvider.overrideWithValue(FakeGoogleGateway()),
      reminderPlatformProvider.overrideWithValue(FakeReminderPlatform()),
    ]);
    addTearDown(container.dispose);
    await container
        .read(syncServiceProvider)
        .addCalDavAccount(serverUrl: server.host, username: server.user, password: server.password);
    Future<String?> errorAfterRefresh() async {
      await refreshInBackground(container, sync: true, syncTime: const Duration(seconds: 5));
      return (await repository.getSources()).single.lastError;
    }

    credentials.locked = true;
    expect(await errorAfterRefresh(), isNull);
    // A real error is still shown.
    credentials.locked = false;
    server.password = 'changed';
    expect(await errorAfterRefresh(), isNotNull);
  });

  test('on iOS, passwords can be read while the phone is locked', () async {
    final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
    const channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
    final levels = <String, Object?>{};
    messenger.setMockMethodCallHandler(channel, (call) async {
      levels[call.method] = ((call.arguments as Map)['options'] as Map)['accessibility'];
      return null;
    });
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockMethodCallHandler(channel, null);
    });
    const store = SecureCredentialStore();
    await store.write('key', 'password');
    await store.read('key');
    expect(levels, {'write': 'first_unlock', 'read': 'first_unlock'});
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
      await expectLater(RefreshHandshake.ask('test.stuck', timeout: const Duration(milliseconds: 20)),
          throwsA(isA<TimeoutException>()));
    });

    test('does not wait for one that the system stopped', () async {
      final other = RefreshHandshake.listen('test.stopped', (_) => Completer<void>().future);
      final asked = expectLater(
          RefreshHandshake.ask('test.stopped', timeout: const Duration(seconds: 20)), throwsStateError);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      other.abandon();
      await asked;
      expect(await RefreshHandshake.ask('test.stopped', timeout: const Duration(seconds: 1)), isFalse);
    });

    test('tells when the other one failed', () async {
      final other = RefreshHandshake.listen('test.failing', (_) async => throw StateError('disk full'));
      addTearDown(other.close);
      expect(RefreshHandshake.ask('test.failing', timeout: const Duration(seconds: 1)),
          throwsA(isStateError.having((e) => e.message, 'message', contains('disk full'))));
    });

    test('still hears an answer after a time when everything was blocked', () async {
      final other = RefreshHandshake.listen('test.blocked', (_) async {});
      addTearDown(other.close);
      final asked = RefreshHandshake.ask('test.blocked',
          timeout: const Duration(seconds: 1), answerWithin: const Duration(milliseconds: 100));
      sleep(const Duration(milliseconds: 300));
      expect(await asked, isTrue);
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

  group('two background tasks', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    const timeout = Duration(seconds: 20);

    /// A task whose sync lasts until [synced]; what it does goes to [log].
    Future<void> task(String name, List<String> log, {required bool sync, Future<void>? synced}) => takeTurn(
          sync: sync,
          timeout: timeout,
          (serve) async {
            log.add('$name opens');
            await serve(({required sync}) async {
              if (sync) await synced;
              log.add('$name ${sync ? 'syncs' : 'reschedules'}');
            });
            log.add('$name closes');
          },
        );

    test('started together: the first one also does the work of the other, at once', () async {
      final log = <String>[];
      final synced = Completer<void>();
      final first = task('refresh', log, sync: true, synced: synced.future);
      // The time zone changes. A sync may last for minutes.
      await task('time zone', log, sync: false);
      expect(log, ['refresh opens', 'refresh reschedules']);
      synced.complete();
      await first;
      expect(log, ['refresh opens', 'refresh reschedules', 'refresh syncs', 'refresh closes']);
      // The next one is alone.
      await task('time zone', log, sync: false);
      expect(log.skip(4), ['time zone opens', 'time zone reschedules', 'time zone closes']);
    });

    test('the app waits for the end of both', () async {
      final log = <String>[];
      final synced = Completer<void>();
      final first = task('refresh', log, sync: true, synced: synced.future);
      await task('time zone', log, sync: false);
      final app = RefreshHandshake.ask(RefreshHandshake.job, timeout: timeout).then((worked) => log.add('app: $worked'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(log, isNot(contains('app: true')));
      synced.complete();
      await Future.wait([first, app]);
      expect(log.skip(2), ['refresh syncs', 'refresh closes', 'app: true']);
    });

    test('leave the work to the app when it is running', () async {
      final asked = <Object?>[];
      final app = RefreshHandshake.listen(RefreshHandshake.app, (message) async => asked.add(message));
      addTearDown(app.close);
      final log = <String>[];
      await task('refresh', log, sync: true);
      expect(log, isEmpty);
      expect((asked.single! as List).first, isTrue);
    });

    test('both know when the work failed', () async {
      Future<void> failing(bool sync, {required bool open}) => takeTurn(
            sync: sync,
            timeout: timeout,
            (serve) async {
              await Future<void>.delayed(const Duration(milliseconds: 50));
              if (!open) throw StateError('no database');
              await serve(({required sync}) => throw StateError('no database'));
            },
          );
      for (final open in [true, false]) {
        final first = failing(true, open: open);
        final second = failing(false, open: open);
        await Future.wait([expectLater(first, throwsStateError), expectLater(second, throwsStateError)]);
      }
      // And the name is free again.
      final log = <String>[];
      await task('refresh', log, sync: true);
      expect(log, hasLength(3));
    });

    test('one that was killed does not stop the next one', () async {
      final killed = ReceivePort()..close();
      IsolateNameServer.registerPortWithName(killed.sendPort, RefreshHandshake.job);
      final log = <String>[];
      await task('refresh', log, sync: true);
      expect(log, ['refresh opens', 'refresh syncs', 'refresh closes']);
    });
  });

  test('the database opens once another connection has saved', () async {
    // Android gives up after 2.5 s.
    final busy = _BusyFactory();
    await expectLater(SqliteCalendarRepository.open(factory: busy, path: 'timefix.db'), throwsUnimplementedError);
    expect(busy.tries, 3);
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

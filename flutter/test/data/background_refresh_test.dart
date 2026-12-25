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
import 'package:timefix/data/reminders/background_refresh.dart';
import 'package:timefix/data/reminders/refresh_handshake.dart';
import 'package:timefix/data/reminders/reminder_platform.dart';
import 'package:timefix/data/sync/sync_service.dart';
import 'package:timefix/domain/models.dart';
import 'package:timefix/domain/reminders.dart';
import 'package:timefix/main.dart' as timefix;
import 'package:timefix/state/clock.dart';
import 'package:timefix/state/providers.dart';
import 'package:timefix/state/reminder_background.dart';
import 'package:timefix/state/reminder_providers.dart';
import 'package:timefix/state/settings.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import '../fakes/caldav_device.dart' show ics, vevent;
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

/// The phone changes time zone during the sync.
class _SyncWhileTravelling extends Fake implements SyncService {
  _SyncWhileTravelling(this._travel);

  final void Function() _travel;

  @override
  Future<SyncReport> syncAll({bool interactive = false}) async {
    _travel();
    return SyncReport(const {});
  }
}

/// A server that never answers.
class _EndlessSync extends Fake implements SyncService {
  @override
  Future<SyncReport> syncAll({bool interactive = false}) => Completer<SyncReport>().future;
}

/// The app, which takes its name and answers nothing.
void _silentApp(SendPort ready) {
  RefreshHandshake.reserve(RefreshHandshake.app);
  ready.send(null);
}

/// Starts [_silentApp]. As when Android destroys the app while its process
/// goes on, killing it closes nothing.
Future<Isolate> _startSilentApp() async {
  final ready = ReceivePort();
  final isolate = await Isolate.spawn(_silentApp, ready.sendPort);
  await ready.first;
  addTearDown(() => IsolateNameServer.removePortNameMapping(RefreshHandshake.app));
  return isolate;
}

RefreshHandshake serve(String name, Future<void> Function(Object? message) onAsk) =>
    RefreshHandshake.reserve(name)..serve(onAsk);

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

    test('does not wait for the network any more once the app starts', () async {
      final stopped = Completer<void>();
      final refresh = refreshInBackground(
          ProviderContainer(parent: container, overrides: [
            syncServiceProvider.overrideWithValue(_EndlessSync()),
          ]),
          sync: true,
          syncTime: const Duration(minutes: 5),
          stopped: stopped.future);
      final ended = expectLater(refresh, throwsStateError);
      stopped.complete();
      await ended;
      expect(platform.scheduled, isEmpty);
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

  test('an event without a time zone has that of the phone', () async {
    final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
    const zone = MethodChannel('flutter_timezone');
    messenger.setMockMethodCallHandler(zone, (_) async => 'America/New_York');
    SharedPreferences.setMockInitialValues({});
    final server = FakeCalDavServer()..addCalendar('home', 'Perso');
    final repository = InMemoryCalendarRepository();
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(await SharedPreferences.getInstance()),
      repositoryProvider.overrideWithValue(repository),
      credentialStoreProvider.overrideWithValue(InMemoryCredentialStore()),
      calDavClientFactoryProvider.overrideWithValue(server.client),
      googleGatewayProvider.overrideWithValue(FakeGoogleGateway()),
      reminderPlatformProvider.overrideWithValue(FakeReminderPlatform()),
    ]);
    addTearDown(() {
      container.dispose();
      messenger.setMockMethodCallHandler(zone, null);
      tzdata.initializeTimeZones();
    });
    await container
        .read(syncServiceProvider)
        .addCalDavAccount(serverUrl: server.host, username: server.user, password: server.password);
    server.putObject('home', 'a.ics', ics([vevent('a', 'Dentiste', 10)]).replaceAll(RegExp(r'(?<=T\d{6})Z'), ''));
    // As in the isolate of a task: the zone is not known yet.
    tzdata.initializeTimeZones();
    await refreshInBackground(container, sync: true, syncTime: const Duration(seconds: 5));
    final calendars = {for (final c in await repository.getCalendars()) c.id};
    final event = (await repository.searchEvents('Dentiste', calendars)).single;
    expect(event.timeZone, 'America/New_York');
  });

  test('the time zone may change during the sync', () async {
    final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
    const channel = MethodChannel('flutter_timezone');
    var zone = 'Europe/Paris';
    messenger.setMockMethodCallHandler(channel, (_) async => zone);
    tzdata.initializeTimeZones();
    SharedPreferences.setMockInitialValues({});
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(await SharedPreferences.getInstance()),
      repositoryProvider.overrideWithValue(InMemoryCalendarRepository()),
      reminderPlatformProvider.overrideWithValue(FakeReminderPlatform()),
      syncServiceProvider.overrideWithValue(_SyncWhileTravelling(() => zone = 'Asia/Tokyo')),
    ]);
    addTearDown(() {
      container.dispose();
      messenger.setMockMethodCallHandler(channel, null);
      tzdata.initializeTimeZones();
    });
    await refreshInBackground(container, sync: true, syncTime: const Duration(seconds: 5));
    expect(tz.local.name, 'Asia/Tokyo');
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
      final other = serve('test.busy', (message) {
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
      final other = serve('test.stuck', (_) => Completer<void>().future);
      addTearDown(other.close);
      await expectLater(RefreshHandshake.ask('test.stuck', timeout: const Duration(milliseconds: 20)),
          throwsA(isA<TimeoutException>()));
    });

    test('does not wait for one that has left', () async {
      final other = serve('test.stopped', (_) => Completer<void>().future);
      final asked = expectLater(
          RefreshHandshake.ask('test.stopped', timeout: const Duration(seconds: 20)), completion(isFalse));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      other.close();
      await asked;
      expect(await RefreshHandshake.ask('test.stopped', timeout: const Duration(seconds: 1)), isFalse);
    });

    test('does not wait for one that was destroyed', () async {
      final isolate = await _startSilentApp();
      final asked = RefreshHandshake.ask(RefreshHandshake.app, timeout: const Duration(seconds: 20));
      await Future<void>.delayed(const Duration(milliseconds: 200));
      isolate.kill(priority: Isolate.immediate);
      expect(await asked.timeout(const Duration(seconds: 10)), isFalse);
    });

    test('tells when the other one failed', () async {
      final other = serve('test.failing', (_) async => throw StateError('disk full'));
      addTearDown(other.close);
      expect(RefreshHandshake.ask('test.failing', timeout: const Duration(seconds: 1)),
          throwsA(isStateError.having((e) => e.message, 'message', contains('disk full'))));
    });

    test('still hears an answer after a time when everything was blocked', () async {
      final other = serve('test.blocked', (_) async {});
      addTearDown(other.close);
      final asked = RefreshHandshake.ask('test.blocked',
          timeout: const Duration(seconds: 1), answerWithin: const Duration(milliseconds: 100));
      sleep(const Duration(milliseconds: 300));
      expect(await asked, isTrue);
    });

    test('closing one keeps the name of the one started after it', () async {
      final old = serve('test.twice', (_) async {});
      final next = serve('test.twice', (_) async {});
      old.close();
      expect(await RefreshHandshake.ask('test.twice', timeout: const Duration(seconds: 1)), isTrue);
      next.close();
      expect(await RefreshHandshake.ask('test.twice', timeout: const Duration(seconds: 1)), isFalse);
    });
  });

  group('background tasks', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    const timeout = Duration(seconds: 20);
    late List<String> log;
    setUp(() => log = []);

    /// A task whose sync lasts until [synced].
    Future<void> task(String name, {required bool sync, Future<void>? synced, void Function()? leave}) => takeTurn(
          sync: sync,
          timeout: timeout,
          leave: leave ?? () => fail('nobody asked $name to leave'),
          (serve) async {
            log.add('$name opens');
            try {
              await serve(({required sync}) async {
                if (sync) await synced;
                log.add('$name ${sync ? 'syncs' : 'reschedules'}');
              });
            } finally {
              // Closing takes a while.
              await Future<void>.delayed(const Duration(milliseconds: 5));
              log.add('$name closes');
            }
          },
        );

    test('started together: the first one also does the work of the other, at once', () async {
      final synced = Completer<void>();
      final first = task('refresh', sync: true, synced: synced.future);
      // The time zone changes. A sync may last for minutes.
      await task('time zone', sync: false);
      expect(log, ['refresh opens', 'refresh reschedules']);
      synced.complete();
      await first;
      expect(log, ['refresh opens', 'refresh reschedules', 'refresh syncs', 'refresh closes']);
      // The next one is alone.
      await task('time zone', sync: false);
      expect(log.skip(4), ['time zone opens', 'time zone reschedules', 'time zone closes']);
    });

    test('one started while the other closes the data works after it', () async {
      final first = task('refresh', sync: true);
      while (!log.contains('refresh syncs')) {
        await Future<void>.delayed(Duration.zero);
      }
      await Future<void>.delayed(const Duration(milliseconds: 1));
      await Future.wait([first, task('time zone', sync: false)]);
      expect(log.sublist(log.indexOf('refresh closes')),
          ['refresh closes', 'time zone opens', 'time zone reschedules', 'time zone closes']);
    });

    test('one with another language works after the other', () async {
      final dispatcher = TestWidgetsFlutterBinding.instance.platformDispatcher;
      addTearDown(dispatcher.clearLocalesTestValue);
      final synced = Completer<void>();
      dispatcher.localesTestValue = const [Locale('en', 'US')];
      final first = task('refresh', sync: true, synced: synced.future);
      dispatcher.localesTestValue = const [Locale('fr', 'FR')];
      final second = task('language', sync: false);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(log, ['refresh opens']);
      synced.complete();
      await Future.wait([first, second]);
      expect(log.skip(1), ['refresh syncs', 'refresh closes', 'language opens', 'language reschedules', 'language closes']);
    });

    test('leave the data to the app when it starts', () async {
      final stopped = Completer<void>();
      final first = task('refresh', sync: true, synced: stopped.future, leave: () => stopped.completeError('closed'));
      while (log.isEmpty) {
        await Future<void>.delayed(Duration.zero);
      }
      final app = RefreshHandshake.reserve(RefreshHandshake.app);
      addTearDown(app.close);
      await stopBackgroundRefresh();
      expect(log, ['refresh opens', 'refresh closes']);
      // From now on, they ask the app, which answers once it is ready.
      final next = task('time zone', sync: false);
      var done = 0;
      unawaited(first.then((_) => done++));
      unawaited(next.then((_) => done++));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(done, 0);
      final asked = <Object?>[];
      app.serve((message) async => asked.add((message! as List).first));
      await Future.wait([first, next]);
      expect(asked, unorderedEquals([true, false]));
      expect(log, hasLength(2));
    });

    test('do the work after all when the app leaves before it has', () async {
      final stopped = Completer<void>();
      var synced = stopped.future;
      final first = takeTurn(
        sync: true,
        timeout: timeout,
        leave: () => stopped.completeError('closed'),
        (serve) async {
          log.add('opens');
          await serve(({required sync}) => synced);
          log.add('done');
        },
      );
      while (log.isEmpty) {
        await Future<void>.delayed(Duration.zero);
      }
      final app = RefreshHandshake.reserve(RefreshHandshake.app);
      await stopBackgroundRefresh();
      synced = Future.value();
      app.close();
      await first;
      expect(log, ['opens', 'opens', 'done']);
    });

    test('do not take more time than they have, even when they leave', () async {
      final stopped = Completer<void>();
      final time = Stopwatch()..start();
      final first = takeTurn(
        sync: true,
        timeout: const Duration(seconds: 2),
        leave: () => stopped.completeError('closed'),
        (serve) => serve(({required sync}) => stopped.future),
      );
      final ended = expectLater(first, throwsA(isA<TimeoutException>()));
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      final app = RefreshHandshake.reserve(RefreshHandshake.app);
      addTearDown(app.close);
      await stopBackgroundRefresh();
      await ended;
      expect(time.elapsed, lessThan(const Duration(seconds: 3)));
    });

    test('the first one stays open until the work of the others is done', () async {
      final own = Completer<void>(), other = Completer<void>();
      final first = takeTurn(sync: true, timeout: timeout, leave: () {}, (serve) async {
        await serve(({required sync}) async {
          await (sync ? own : other).future;
          log.add(sync ? 'syncs' : 'reschedules');
        });
        log.add('closes');
      });
      final second = task('time zone', sync: false);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      own.complete();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(log, ['syncs']);
      other.complete();
      await Future.wait([first, second]);
      expect(log, ['syncs', 'reschedules', 'closes']);
    });

    test('one that asks an app that was killed leaves the data to the next app', () async {
      final killed = ReceivePort()..close();
      IsolateNameServer.registerPortWithName(killed.sendPort, RefreshHandshake.app);
      final first = task('refresh', sync: true, leave: () {});
      while (IsolateNameServer.lookupPortByName(RefreshHandshake.job) == null) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      final app = RefreshHandshake.reserve(RefreshHandshake.app);
      addTearDown(app.close);
      await stopBackgroundRefresh().timeout(const Duration(seconds: 1));
      app.serve((_) async => log.add('app'));
      await first;
      expect(log, ['app']);
    });

    test('the app forgets a task that was killed', () async {
      final killed = ReceivePort()..close();
      IsolateNameServer.registerPortWithName(killed.sendPort, RefreshHandshake.job);
      addTearDown(() => IsolateNameServer.removePortNameMapping(RefreshHandshake.job));
      await stopBackgroundRefresh();
      expect(IsolateNameServer.lookupPortByName(RefreshHandshake.job), isNull);
    });

    test('the app takes its name, then stops the task, then opens the database', () async {
      SharedPreferences.setMockInitialValues({});
      final named = <bool>[];
      final job = serve(RefreshHandshake.job, (_) async {
        named.add(IsolateNameServer.lookupPortByName(RefreshHandshake.app) != null);
      });
      addTearDown(job.close);
      addTearDown(() => IsolateNameServer.removePortNameMapping(RefreshHandshake.app));
      // main() ends when it opens the database: this test has none.
      expect(databaseFactoryOrNull, isNull);
      await expectLater(timefix.main(), throwsStateError);
      expect(named, [true]);
    });

    test('the app does not wait when there is no task', () async {
      final watch = Stopwatch()..start();
      await stopBackgroundRefresh();
      expect(watch.elapsed, lessThan(const Duration(seconds: 1)));
    });

    test('the app and a task that start together do not wait for each other', () async {
      // The task looks for the app, then takes its name; the app the opposite.
      final first = task('refresh', sync: true);
      final app = RefreshHandshake.reserve(RefreshHandshake.app);
      addTearDown(app.close);
      await stopBackgroundRefresh().timeout(const Duration(seconds: 5));
      expect(log, isEmpty);
      app.serve((_) async => log.add('app'));
      await first.timeout(const Duration(seconds: 5));
      expect(log, everyElement('app'));
    });

    test('both know when the work failed', () async {
      Future<void> failing(bool sync, {required bool open}) => takeTurn(
            sync: sync,
            timeout: timeout,
            leave: () {},
            (serve) async {
              await Future<void>.delayed(const Duration(milliseconds: 5));
              if (!open) throw StateError('no database');
              await serve(({required sync}) => throw StateError('no database'));
            },
          );
      for (final open in [true, false]) {
        await Future.wait([
          for (final sync in [true, false]) expectLater(failing(sync, open: open), throwsStateError),
        ]);
      }
      // And the name is free again.
      await task('refresh', sync: true);
      expect(log, hasLength(3));
    });

    test('one that was killed does not stop the next one', () async {
      final killed = ReceivePort()..close();
      IsolateNameServer.registerPortWithName(killed.sendPort, RefreshHandshake.job);
      await task('refresh', sync: true);
      expect(log, ['refresh opens', 'refresh syncs', 'refresh closes']);
    });
  });

  group('run by the system', () {
    late TestDefaultBinaryMessenger messenger;
    Future<Object?> send(String method, List<Object?> arguments) async {
      const codec = StandardMessageCodec();
      final reply = Completer<ByteData?>();
      unawaited(messenger.handlePlatformMessage(
          'dev.flutter.pigeon.workmanager_platform_interface.WorkmanagerFlutterApi.$method',
          codec.encodeMessage(arguments),
          reply.complete));
      return (codec.decodeMessage(await reply.future)! as List).firstOrNull;
    }

    setUpAll(() {
      messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
      SharedPreferences.setMockInitialValues({});
      // Once per isolate.
      backgroundRefreshDispatcher();
    });

    test('only a change of time zone that failed is tried again', () async {
      final syncs = <Object?>[];
      final app = serve(RefreshHandshake.app, (message) async {
        syncs.add((message! as List).first);
        throw StateError('disk full');
      });
      addTearDown(app.close);
      expect(await send('executeTask', [rescheduleTask, null]), isFalse);
      expect(await send('executeTask', [refreshTask, null]), isTrue);
      // The alarms do not wait for the network after a change of time zone.
      expect(syncs, [false, true]);
    });

    test('a task that waits for the app stops at once', () async {
      final asked = Completer<void>();
      final app = serve(RefreshHandshake.app, (_) {
        asked.complete();
        return Completer<void>().future;
      });
      unawaited(send('executeTask', [rescheduleTask, null]));
      await asked.future;
      await send('onTaskStopped', [rescheduleTask, 0]).timeout(const Duration(seconds: 2));
      // Nor does it work after that.
      app.close();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(IsolateNameServer.lookupPortByName(RefreshHandshake.job), isNull);
    });

    for (final (name, replaced) in [('stopped by the system', false), ('that the app replaces', true)]) {
      test('a task $name leaves at once, even while it waits for the network', () async {
        sqfliteFfiInit();
        final dir = await Directory.systemTemp.createTemp('timefix_refresh');
        final factory = databaseFactoryOrNull;
        databaseFactory = databaseFactoryFfi;
        await databaseFactoryFfi.setDatabasesPath(dir.path);
        const passwords = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
        final syncing = Completer<void>();
        messenger.setMockMethodCallHandler(passwords, (_) {
          if (!syncing.isCompleted) syncing.complete();
          return Completer<Object?>().future;
        });
        addTearDown(() async {
          messenger.setMockMethodCallHandler(passwords, null);
          databaseFactoryOrNull = factory;
          await dir.delete(recursive: true);
        });
        final before = await SqliteCalendarRepository.open();
        await before.upsertSource(const CalendarSource(
            id: 'server', type: SourceType.caldav, name: 'Server', url: 'https://cal.test', accountEmail: 'alice'));
        await before.close();

        final task = send('executeTask', [refreshTask, null]);
        await syncing.future;
        final other = RefreshHandshake.ask(RefreshHandshake.job,
            message: [false, 'xx'], timeout: const Duration(seconds: 20));
        if (replaced) {
          final app = RefreshHandshake.reserve(RefreshHandshake.app);
          addTearDown(app.close);
          await stopBackgroundRefresh();
          app.serve((_) async {});
        } else {
          await send('onTaskStopped', [refreshTask, 0]);
        }
        expect(IsolateNameServer.lookupPortByName(RefreshHandshake.job), isNull);
        expect(await other, isFalse);
        expect(await task, isTrue);
        final after = await SqliteCalendarRepository.open();
        expect((await after.getSources()).single.lastError, isNull);
        await after.close();
      }, timeout: const Timeout(Duration(seconds: 4)));
    }
  });

  test('a task gives the database back in the middle of its work', () async {
    sqfliteFfiInit();
    final dir = await Directory.systemTemp.createTemp('timefix_refresh');
    addTearDown(() => dir.delete(recursive: true));
    final path = p.join(dir.path, 'timefix.db');
    final task = await SqliteCalendarRepository.open(factory: databaseFactoryFfi, path: path);
    await task.upsertSource(const CalendarSource(id: 'local', type: SourceType.local, name: 'Local'));
    // More than it can save before the app starts, and others that wait.
    final saving = [
      for (var i = 0; i < 3; i++)
        task.resourceTransaction((txn) async {
          for (;;) {
            await txn.read((calendarId: 'home', href: 'e.ics'));
          }
        }),
    ];
    final failed = Future.wait([for (final s in saving) expectLater(s, throwsA(isA<DatabaseException>()))]);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await task.close().timeout(const Duration(seconds: 10));
    final app = await SqliteCalendarRepository.open(factory: databaseFactoryFfi, path: path);
    addTearDown(app.close);
    await failed;
    await app.upsertSource(const CalendarSource(id: 'other', type: SourceType.local, name: 'Other'));
    expect([for (final s in await app.getSources()) s.name], ['Local', 'Other']);
  });
}

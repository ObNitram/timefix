import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:timefix/data/calendar_repository.dart';
import 'package:timefix/data/event_service.dart';
import 'package:timefix/domain/models.dart';

import '../fakes/caldav_device.dart';
import '../fakes/fake_caldav_server.dart';

/// The app and its background refresh use the same database at the same time.
void main() {
  withEachRepository(_together);
  withEachRepository(_downloads);
}

/// Stops the first request of [method] to [file] : before the server does it,
/// or [after].
class _Pause {
  _Pause(FakeCalDavServer server, String method, String file, {bool after = false}) {
    Future<void> hold(http.Request r) async {
      if (reached.isCompleted || r.method != method || !r.url.path.endsWith(file)) return;
      reached.complete();
      await _go.future;
    }

    if (after) {
      server.afterApply = (r, _) => hold(r);
    } else {
      server.intercept = (r) async {
        await hold(r);
        return null;
      };
    }
  }

  final reached = Completer<void>();
  final _go = Completer<void>();
  void resume() => _go.complete();
}

void _together(Future<CalendarRepository> Function() open) {
  late FakeCalDavServer server;
  late CalDavDevice app, background;

  setUp(() async {
    server = FakeCalDavServer()
      ..addCalendar('home', 'Perso')
      ..addCalendar('work', 'Travail')
      ..putObject('home', 'a.ics', ics([vevent('a', 'Réunion', 10)]));
    final repo = await open();
    app = CalDavDevice(repo, server);
    background = CalDavDevice(repo, server);
    await app.connect();
    background.credentials.values.addAll(app.credentials.values);
  });

  Future<SaveOutcome> rename(String title) async {
    final occ = await app.occurrence(10);
    return app.events.update(original: occ, edited: occ.event.copyWith(title: title));
  }

  Future<void> expectSettled(List<String> shown) async {
    server
      ..intercept = null
      ..afterApply = null;
    for (final d in [background, app]) {
      expect((await d.sync.syncAll()).errors, isEmpty);
      expect(await d.shown(), shown);
      expect((await d.sync.pendingChanges()).isEmpty, isTrue);
    }
  }

  test('both send the same change', () async {
    final pause = _Pause(server, 'PUT', 'a.ics', after: true);
    final saving = rename('Point');
    await pause.reached.future;
    expect((await background.sync.syncAll()).errors, isEmpty);
    pause.resume();
    expect(await saving, SaveOutcome.saved);
    await expectSettled(['10 08h Point [Perso]']);
  });

  test('both send the same move', () async {
    final pause = _Pause(server, 'DELETE', 'a.ics', after: true);
    final occ = await app.occurrence(10);
    final saving = app.events
        .update(original: occ, edited: occ.event.copyWith(calendarId: (await app.calendar('Travail')).id));
    await pause.reached.future;
    expect((await background.sync.syncAll()).errors, isEmpty);
    pause.resume();
    expect(await saving, SaveOutcome.saved);
    await expectSettled(['10 08h Réunion [Travail]']);
    expect(server.contents('home'), isEmpty);
    expect(server.contents('work'), hasLength(1));
  });

  test('the event is changed again while the other one sends the first change', () async {
    server.intercept = offline;
    await rename('Un');
    // The first and the third change are held, not the second.
    final held = [for (var i = 0; i < 3; i++) (reached: Completer<void>(), go: Completer<void>())];
    var puts = 0;
    server.intercept = (r) async {
      if (r.method != 'PUT' || puts >= held.length) return null;
      final put = held[puts++];
      put.reached.complete();
      await put.go.future;
      return null;
    };
    held[1].go.complete();
    final syncing = background.sync.syncAll();
    await held[0].reached.future;
    await rename('Deux');
    final last = rename('Trois');
    await held[2].reached.future;
    held[0].go.complete();
    expect((await syncing).errors, isEmpty);
    expect((await app.sync.pendingChanges()).conflicts, isEmpty);
    held[2].go.complete();
    expect(await last, SaveOutcome.saved);
    await expectSettled(['10 08h Trois [Perso]']);
    expect(server.contents('home').single, contains('SUMMARY:Trois'));
  });

  test('an event deleted while the other one is creating it does not come back', () async {
    server.intercept = offline;
    await app.events.create(CalendarEvent(
        id: app.events.newEventId(),
        calendarId: (await app.calendar('Perso')).id,
        title: 'Dentiste',
        start: utc(12),
        end: utc(12, 9)));
    final pause = _Pause(server, 'PUT', '.ics');
    final syncing = background.sync.syncAll();
    await pause.reached.future;
    expect((await app.sync.syncAll()).errors, isEmpty);
    await app.events.delete(await app.occurrence(12));
    pause.resume();
    await syncing;
    await expectSettled(['10 08h Réunion [Perso]']);
    expect(server.contents('home'), hasLength(1));
  });
}

/// What a download that is already old must not write.
void _downloads(Future<CalendarRepository> Function() open) {
  for (final syncCollection in [false, true]) {
    group(syncCollection ? 'with a sync token,' : 'without sync token,', () {
      late FakeCalDavServer server;
      late CalDavDevice device;

      setUp(() async {
        server = FakeCalDavServer(syncCollection: syncCollection)
          ..addCalendar('home', 'Perso')
          ..putObject('home', 'a.ics', ics([vevent('a', 'Réunion', 10)]));
        device = CalDavDevice(await open(), server);
        await device.connect();
      });

      Future<void> create(int day) async {
        await device.events.create(CalendarEvent(
            id: device.events.newEventId(),
            calendarId: (await device.calendar('Perso')).id,
            title: 'Dentiste',
            start: utc(day),
            end: utc(day, 9)));
      }

      test('an event created before the download and deleted during it', () async {
        await create(12);
        server.putObject('home', 'b.ics', ics([vevent('b', 'Piscine', 11)]));
        final pause = _Pause(server, 'REPORT', '/home/', after: true);
        final syncing = device.sync.syncAll();
        await pause.reached.future;
        await device.events.delete(await device.occurrence(12));
        pause.resume();
        expect((await syncing).errors, isEmpty);
        const expected = ['10 08h Réunion [Perso]', '11 08h Piscine [Perso]'];
        expect(await device.shown(), expected);
        await device.sync.syncAll();
        expect(await device.shown(), expected);
      });

      test('an event created and deleted during the download', () async {
        server.putObject('home', 'b.ics', ics([vevent('b', 'Piscine', 11)]));
        final pause = _Pause(server, 'REPORT', '/home/');
        final syncing = device.sync.syncAll();
        await pause.reached.future;
        // The server answers with the event, then it is deleted.
        await create(12);
        final answered = Completer<void>(), go = Completer<void>();
        server.afterApply = (r, _) async {
          if (r.method != 'REPORT' || answered.isCompleted) return;
          answered.complete();
          await go.future;
        };
        pause.resume();
        await answered.future;
        await device.events.delete(await device.occurrence(12));
        go.complete();
        expect((await syncing).errors, isEmpty);
        await device.sync.syncAll();
        expect(await device.shown(), ['10 08h Réunion [Perso]', '11 08h Piscine [Perso]']);
      });

      test('two downloads that end in the wrong order', () async {
        final pause = _Pause(server, 'REPORT', '/home/', after: true);
        server.putObject('home', 'b.ics', ics([vevent('b', 'Piscine', 11)]));
        final old = device.sync.syncAll();
        await pause.reached.future;
        final other = CalDavDevice(device.repo, server);
        other.credentials.values.addAll(device.credentials.values);
        server
          ..removeObject('home', 'b.ics')
          ..putObject('home', 'a.ics', ics([vevent('a', 'Point', 10)]));
        expect((await other.sync.syncAll()).errors, isEmpty);
        pause.resume();
        expect((await old).errors, isEmpty);
        await device.sync.syncAll();
        expect(await device.shown(), ['10 08h Point [Perso]']);
      });

      test('the server is restored from a backup', () async {
        server.putObject('home', 'b.ics', ics([vevent('b', 'Piscine', 11)]));
        await device.sync.syncAll();
        final home = server.calendars['${server.homePath}home/']!;
        final backup = (objects: {...home.objects}, changes: {...home.changes}, revision: home.revision);

        await create(12);
        final occ = await device.occurrence(10);
        await device.events.update(original: occ, edited: occ.event.copyWith(title: 'Point'));
        await device.events.delete(await device.occurrence(11));
        home.objects
          ..clear()
          ..addAll(backup.objects);
        home.changes
          ..clear()
          ..addAll(backup.changes);
        home.revision = backup.revision;

        expect((await device.sync.syncAll()).errors, isEmpty);
        expect(await device.shown(), ['10 08h Réunion [Perso]', '11 08h Piscine [Perso]']);

        // Everything is compared only once.
        server.log.clear();
        await device.sync.syncAll();
        expect(server.log, ['PROPFIND ${server.homePath}']);
      });
    });
  }
}

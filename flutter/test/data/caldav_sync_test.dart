import 'dart:async';
import 'dart:ui' show Color;

import 'package:flutter_test/flutter_test.dart';
import 'package:timefix/data/caldav/caldav_client.dart';
import 'package:timefix/data/calendar_repository.dart';
import 'package:timefix/domain/models.dart';

import '../fakes/caldav_device.dart';
import '../fakes/fake_caldav_server.dart';

/// Download of the calendars, accounts and calendar properties.
void main() => withEachRepository(_tests);

void _tests(Future<CalendarRepository> Function() open) {
  late FakeCalDavServer server;

  setUp(() => server = FakeCalDavServer()
    ..addCalendar('home', 'Perso')
    ..addCalendar('work', 'Travail'));

  Future<CalDavDevice> connected() async {
    final device = CalDavDevice(await open(), server);
    await device.connect();
    server
      ..log.clear()
      ..requests.clear();
    return device;
  }

  String file(int i) => 'e${i.toString().padLeft(3, '0')}.ics';

  void fill(int count) {
    for (var i = 0; i < count; i++) {
      server.putObject('home', file(i), ics([vevent('e$i', 'E$i', 2 + i % 28)]));
    }
  }

  List<String> reports() => [
        for (final r in server.requests)
          if (r.method == 'REPORT') r.body,
      ];

  group('only what changed is downloaded', () {
    for (final syncCollection in [false, true]) {
      test(syncCollection ? 'with sync-collection' : 'by comparing the ETags', () async {
        server = FakeCalDavServer(syncCollection: syncCollection)..addCalendar('home', 'Perso');
        fill(60);
        final device = await connected();
        expect(await device.november(), hasLength(60));

        await device.sync.syncAll();
        expect(reports(), isEmpty, reason: 'nothing changed');

        server.putObject('home', file(3), ics([vevent('e3', 'Changé', 5)]));
        server.putObject('home', 'new.ics', ics([vevent('new', 'Nouveau', 6)]));
        server.removeObject('home', file(4));
        expect((await device.sync.syncAll()).errors, isEmpty);
        final shown = await device.shown();
        expect(shown, hasLength(60));
        expect(shown, containsAll(['05 08h Changé [Perso]', '06 08h Nouveau [Perso]']));
        expect(shown, isNot(contains('06 08h E4 [Perso]')));

        final [list, download] = reports();
        expect(list, contains(syncCollection ? 'sync-collection' : 'calendar-query'));
        expect(list, isNot(contains('calendar-data')));
        expect('<d:href>'.allMatches(download), hasLength(2));
      });
    }

    test('nothing is downloaded again after a change made by the app', () async {
      fill(5);
      final device = await connected();
      final occ = await device.occurrence(3);
      await device.events.update(original: occ, edited: occ.event.copyWith(title: 'Changé'));
      server.requests.clear();
      await device.sync.syncAll();
      expect(reports().where((b) => b.contains('calendar-data')), isEmpty);
      expect(await device.shown(), hasLength(5));
    });

    test('a sync-collection answer in several parts', () async {
      server = FakeCalDavServer(syncCollection: true)..addCalendar('home', 'Perso');
      final device = await connected();
      server.syncPage = 2;
      fill(5);
      await device.sync.syncAll();
      expect(await device.november(), hasLength(5));
      expect(reports().where((b) => b.contains('sync-collection')), hasLength(3));
    });

    test('a sync token the server no longer knows', () async {
      server = FakeCalDavServer(syncCollection: true)..addCalendar('home', 'Perso');
      fill(3);
      final device = await connected();
      server.removeObject('home', file(0));
      final cal = server.calendars.values.single;
      cal.oldestRevision = cal.revision;
      expect((await device.sync.syncAll()).errors, isEmpty);
      expect(await device.november(), hasLength(2));
    });
  });

  group('a change made while a download is running', () {
    late CalDavDevice device;
    late Completer<void> downloading, resume;

    setUp(() async {
      server.putObject('home', 'a.ics', ics([vevent('a', 'Ancien', 3)]));
      device = await connected();
      server.putObject('work', 'b.ics', ics([vevent('b', 'Ailleurs', 4)]));
      server.putObject('home', 'c.ics', ics([vevent('c', 'Ailleurs', 5)]));
      downloading = Completer();
      resume = Completer();
      // The answer is prepared, then arrives late.
      server.afterApply = (r, _) async {
        if (r.method != 'REPORT' || downloading.isCompleted) return;
        downloading.complete();
        await resume.future;
      };
    });

    test('is neither lost nor reverted', () async {
      final sync = device.sync.syncAll();
      await downloading.future;
      final home = await device.calendar('Perso');
      await device.events.create(CalendarEvent(
          id: device.events.newEventId(), calendarId: home.id, title: 'Nouveau', start: utc(10), end: utc(10, 9)));
      final occ = await device.occurrence(3);
      await device.events.update(original: occ, edited: occ.event.copyWith(title: 'Renommé'));
      resume.complete();
      expect((await sync).errors, isEmpty);

      const expected = [
        '03 08h Renommé [Perso]',
        '04 08h Ailleurs [Travail]',
        '05 08h Ailleurs [Perso]',
        '10 08h Nouveau [Perso]',
      ];
      expect(await device.shown(), expected);
      final again = await device.occurrence(3);
      await device.events.update(original: again, edited: again.event.copyWith(title: 'Renommé 2'));
      await device.sync.syncAll();
      expect(await device.shown(), hasLength(4));
    });

    test('a deletion is not undone', () async {
      final sync = device.sync.syncCalDavCalendar(await device.calendar('Perso'));
      await downloading.future;
      await device.events.delete(await device.occurrence(3));
      resume.complete();
      await sync;
      expect(await device.shown(), ['05 08h Ailleurs [Perso]']);
    });

    test('when it is refused, the version skipped by the download comes next time', () async {
      server.putObject('home', 'a.ics', ics([vevent('a', 'Distant', 6)]));
      final sending = Completer<void>(), refuse = Completer<void>();
      server.intercept = (r) async {
        if (r.method != 'PUT') return null;
        sending.complete();
        await refuse.future;
        return FakeCalDavServer.refusal(403);
      };
      final sync = device.sync.syncAll();
      await downloading.future;
      final occ = await device.occurrence(3);
      final update = expectLater(
          device.events.update(original: occ, edited: occ.event.copyWith(title: 'Renommé')),
          throwsA(isA<CalDavException>()));
      await sending.future;
      resume.complete();
      await sync;
      refuse.complete();
      await update;
      expect(await device.shown(), contains('03 08h Ancien [Perso]'));
      await device.sync.syncAll();
      expect(await device.shown(), contains('06 08h Distant [Perso]'));
    });

    test('the visibility chosen by the user is kept', () async {
      final sync = device.sync.syncAll();
      await downloading.future;
      for (final c in await device.repo.getCalendars()) {
        await device.repo.upsertCalendar(c.copyWith(visible: false));
      }
      resume.complete();
      await sync;
      expect([for (final c in await device.repo.getCalendars()) c.visible], [false, false]);
    });

    test('an account removed meanwhile does not come back', () async {
      final sync = device.sync.syncAll();
      await downloading.future;
      await device.sync.removeSource(await device.account());
      resume.complete();
      expect((await sync).errors, isEmpty);
      expect(await device.repo.getSources(), isEmpty);
      expect(await device.repo.getCalendars(), isEmpty);
    });

    test('an account removed while its download fails does not come back', () async {
      server.afterApply = (r, _) async {
        if (r.method != 'REPORT') return;
        downloading.complete();
        await resume.future;
        connectionLost();
      };
      final sync = device.sync.syncAll();
      await downloading.future;
      await device.sync.removeSource(await device.account());
      resume.complete();
      expect((await sync).errors, isEmpty);
      expect(await device.repo.getSources(), isEmpty);
    });
  });

  test('one failing calendar does not hold back the others', () async {
    server.addCalendar('old', 'Ancien');
    final device = await connected();
    final before = (await device.account()).lastSyncedAt;
    server.calendars.remove('${server.homePath}old/');
    server.putObject('home', 'a.ics', ics([vevent('a', 'Un', 3)]));
    server.putObject('work', 'b.ics', ics([vevent('b', 'Deux', 4)]));
    server.intercept =
        (r) => r.method == 'REPORT' && r.url.path.contains('/home/') ? FakeCalDavServer.refusal(500) : null;
    expect((await device.sync.syncAll()).errors.values.single, contains('Perso'));
    expect(await device.shown(), ['04 08h Deux [Travail]']);
    expect((await device.repo.getCalendars()).map((c) => c.name), ['Perso', 'Travail']);
    final source = await device.account();
    expect(source.lastError, contains('Perso'));
    expect(source.lastSyncedAt, before);

    server.intercept = null;
    expect((await device.sync.syncAll()).errors, isEmpty);
    expect(await device.shown(), ['03 08h Un [Perso]', '04 08h Deux [Travail]']);
    expect((await device.account()).lastError, isNull);
  });

  test('an unreadable resource is reported once and does not hide the others', () async {
    final device = await connected();
    server.putObject('home', 'bad.ics', 'BEGIN:VEVENT garbage');
    server.putObject('home', 'a.ics', ics([vevent('a', 'Un', 3)]));
    server.putObject('home', 'todo.ics', ics(['BEGIN:VTODO\r\nUID:t\r\nSUMMARY:Tâche\r\nEND:VTODO']));
    expect((await device.sync.syncAll()).errors.values.single, contains('Perso'));
    expect(await device.shown(), ['03 08h Un [Perso]']);
    expect((await device.sync.syncAll()).errors, isEmpty);
  });

  test('one resource that makes the server fail does not hide the others', () async {
    fill(20);
    server.intercept = (r) =>
        r.method == 'REPORT' &&
                (r.body.contains(file(7)) || r.body.contains('calendar-query') && r.body.contains('calendar-data'))
            ? FakeCalDavServer.refusal(500)
            : null;
    final device = CalDavDevice(await open(), server);
    expect((await device.connect()).lastError, contains('Perso'));
    expect(await device.november(), hasLength(19));

    // Tried again even if nothing else changes.
    server.intercept = null;
    expect((await device.sync.syncAll()).errors, isEmpty);
    expect(await device.november(), hasLength(20));
  });

  group('adding an account', () {
    test('twice: the same account with its new password', () async {
      server.putObject('home', 'a.ics', ics([vevent('a', 'Un', 3)]));
      final device = await connected();
      server.password = 'new password';
      final again = await device.sync.addCalDavAccount(
          serverUrl: '${server.host}/dav/', username: ' bob ', password: 'new password');
      expect(again.id, (await device.account()).id);
      expect(await device.shown(), ['03 08h Un [Perso]']);
      expect((await device.sync.syncAll()).errors, isEmpty);
    });

    test('the connection is lost during the first download: nothing is kept', () async {
      server.putObject('home', 'a.ics', ics([vevent('a', 'Un', 3)]));
      final device = CalDavDevice(await open(), server);
      server.intercept = (r) => r.method == 'REPORT' ? connectionLost() : null;
      await expectLater(device.connect(), throwsA(predicate(isNetworkError)));
      expect(await device.repo.getSources(), isEmpty);
      expect(await device.repo.getCalendars(), isEmpty);
      expect(device.credentials.values, isEmpty);

      server.intercept = null;
      await device.connect();
      expect(await device.shown(), ['03 08h Un [Perso]']);
    });

    test('one broken calendar does not prevent it', () async {
      server.putObject('work', 'b.ics', ics([vevent('b', 'Deux', 4)]));
      final device = CalDavDevice(await open(), server);
      server.intercept =
          (r) => r.method == 'REPORT' && r.url.path.contains('/home/') ? FakeCalDavServer.refusal(500) : null;
      final source = await device.connect();
      expect(source.lastError, contains('Perso'));
      expect(await device.shown(), ['04 08h Deux [Travail]']);
    });
  });

  group('calendar properties', () {
    const red = Color(0xFFD50000), green = Color(0xFF33B679);

    test('name and color changed in the app reach the server and the other devices', () async {
      final device = await connected();
      final other = await connected();
      await device.sync.updateCalendar(await device.calendar('Perso'), name: 'Maison & co', color: red);
      final cal = server.calendars['${server.homePath}home/']!;
      expect((cal.name, cal.color), ('Maison & co', '#D50000'));
      await device.sync.syncAll();
      expect((await device.calendar('Maison & co')).color, red);
      await other.sync.syncAll();
      expect((await other.calendar('Maison & co')).color, red);
    });

    test('a color changed on the server is followed, unlike one chosen for this device', () async {
      server.calendars['${server.homePath}work/']!.readOnly = true;
      final device = await connected();
      // Refused on a shared calendar: for this device only.
      await device.sync.updateCalendar(await device.calendar('Travail'), color: red);
      await device.sync.syncAll();
      expect((await device.calendar('Travail')).color, red);

      for (final cal in server.calendars.values) {
        cal.color = '#33B679';
      }
      await device.sync.syncAll();
      expect((await device.calendar('Travail')).color, green);
      expect((await device.calendar('Perso')).color, green);
    });

    test('nothing changes here when the server cannot be reached', () async {
      final device = await connected();
      server.intercept = offline;
      final cal = await device.calendar('Perso');
      await expectLater(device.sync.updateCalendar(cal, name: 'Maison'), throwsA(predicate(isNetworkError)));
      await expectLater(device.sync.updateCalendar(cal, color: red), throwsA(predicate(isNetworkError)));
      await expectLater(device.sync.deleteCalendar(cal), throwsA(predicate(isNetworkError)));
      expect(await device.repo.getCalendar(cal.id), cal);
    });

    test('a calendar deleted in the app is deleted on the server', () async {
      server.putObject('home', 'a.ics', ics([vevent('a', 'Un', 3)]));
      final device = await connected();
      await device.sync.deleteCalendar(await device.calendar('Perso'));
      expect(server.calendars.keys, ['${server.homePath}work/']);
      expect((await device.repo.getCalendars()).map((c) => c.name), ['Travail']);
      expect(await device.november(), isEmpty);
    });

    test('a calendar of the device is changed without any request', () async {
      final device = await connected();
      final local = await device.addLocalCalendar();
      await device.sync.updateCalendar(local, name: 'Privé', color: red);
      expect((await device.calendar('Privé')).color, red);
      await device.sync.deleteCalendar(local);
      expect(server.log, isEmpty);
      expect((await device.repo.getCalendars()).map((c) => c.name), isNot(contains('Privé')));
    });
  });

  group('password of the account', () {
    setUp(() => server = FakeCalDavServer(accountApi: true)..addCalendar('home', 'Perso'));

    test('is changed on the server, then on the device', () async {
      final device = await connected();
      final source = await device.account();
      expect(await device.sync.supportsPasswordChange(source), isTrue);
      await device.sync.changeServerPassword(source, current: 'pw', next: 'long password');
      expect(server.password, 'long password');
      expect((await device.sync.syncAll()).errors, isEmpty);
    });

    test('wrong current password or refused new one: nothing changes', () async {
      final device = await connected();
      final source = await device.account();
      await expectLater(device.sync.changeServerPassword(source, current: 'no', next: 'long password'),
          throwsA(isA<WrongPasswordException>()));
      await expectLater(device.sync.changeServerPassword(source, current: 'pw', next: 'short'),
          throwsA(isA<PasswordRejectedException>().having((e) => e.reason, 'reason', 'At least 8 characters')));
      expect((await device.sync.syncAll()).errors, isEmpty);
    });

    test('the answer is lost: the new password is kept if the server has it', () async {
      final device = await connected();
      server.afterApply = (r, _) {
        if (r.method == 'PUT') connectionLost();
      };
      await device.sync
          .changeServerPassword(await device.account(), current: 'pw', next: 'long password');
      expect((await device.sync.syncAll()).errors, isEmpty);

      // The request itself is lost.
      server
        ..afterApply = null
        ..intercept = (r) => r.method == 'PUT' ? connectionLost() : null;
      await expectLater(
          device.sync.changeServerPassword(await device.account(), current: 'long password', next: 'another one'),
          throwsA(predicate(isNetworkError)));
      expect((await device.sync.syncAll()).errors, isEmpty);
    });

    test('is not offered by another kind of server', () async {
      server = FakeCalDavServer()..addCalendar('home', 'Perso');
      final device = await connected();
      expect(await device.sync.supportsPasswordChange(await device.account()), isFalse);
      server.intercept = offline;
      expect(await device.sync.supportsPasswordChange(await device.account()), isFalse);
    });
  });
}

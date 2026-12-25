import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:timefix/data/caldav/caldav_client.dart';
import 'package:timefix/data/caldav/caldav_sync.dart';
import 'package:timefix/data/calendar_repository.dart';
import 'package:timefix/data/event_service.dart';
import 'package:timefix/domain/models.dart';

import '../fakes/caldav_device.dart';
import '../fakes/fake_caldav_server.dart';

/// Changes made without connection, sent by a later synchronisation.
void main() => withEachRepository(_tests);

void _tests(Future<CalendarRepository> Function() open) {
  late FakeCalDavServer server;
  late CalDavDevice device;

  setUp(() async {
    server = FakeCalDavServer()
      ..addCalendar('home', 'Perso')
      ..addCalendar('work', 'Travail')
      ..putObject('home', 'a.ics', ics([vevent('a', 'Réunion', 10)]));
    device = CalDavDevice(await open(), server);
    await device.connect();
    server.log.clear();
  });

  Future<SaveOutcome> create(String title, int day) async => device.events.create(CalendarEvent(
        id: device.events.newEventId(),
        calendarId: (await device.calendar('Perso')).id,
        title: title,
        start: utc(day),
        end: utc(day, 9),
      ));

  Future<SaveOutcome> rename(int day, String title) async {
    final occ = await device.occurrence(day);
    return device.events.update(original: occ, edited: occ.event.copyWith(title: title));
  }

  List<String> writes() => [
        for (final l in server.log)
          if (l.startsWith('PUT') || l.startsWith('DELETE')) l,
      ];

  test('create, edit and delete offline, then reconnect', () async {
    server.putObject('home', 'b.ics', ics([vevent('b', 'Piscine', 11)]));
    await device.sync.syncAll();
    server.intercept = offline;
    expect(await create('Dentiste', 12), SaveOutcome.savedOffline);
    expect(await rename(10, 'Point'), SaveOutcome.savedOffline);
    expect(await device.events.delete(await device.occurrence(11)), SaveOutcome.savedOffline);
    const expected = ['10 08h Point [Perso]', '12 08h Dentiste [Perso]'];
    expect(await device.shown(), expected);

    final pending = await device.sync.pendingChanges();
    expect(pending.waiting, 3);
    expect(pending.conflicts, isEmpty);
    expect(pending.eventIds, {for (final o in await device.november()) o.event.id});

    // Still no connection: nothing is lost.
    expect((await device.sync.syncAll()).errors, hasLength(1));
    expect(await device.shown(), expected);

    server.intercept = null;
    expect((await device.sync.syncAll()).errors, isEmpty);
    expect((await device.sync.pendingChanges()).isEmpty, isTrue);
    expect(await device.shown(), expected);
    final other = CalDavDevice(await open(), server);
    await other.connect();
    expect(await other.shown(), expected);
  });

  test('several edits of the same event are sent once, on the version they were made on', () async {
    server.intercept = offline;
    await rename(10, 'Un');
    await rename(10, 'Deux');
    await rename(10, 'Trois');
    expect((await device.sync.pendingChanges()).waiting, 1);
    server.intercept = null;
    server.log.clear();
    await device.sync.syncAll();
    expect(writes(), ['PUT ${server.homePath}home/a.ics']);
    expect(server.contents('home').single, contains('SUMMARY:Trois'));
  });

  test('an event created and deleted offline is never sent', () async {
    server.intercept = offline;
    await create('Dentiste', 12);
    await device.events.delete(await device.occurrence(12));
    expect((await device.sync.pendingChanges()).isEmpty, isTrue);
    server.intercept = null;
    server.log.clear();
    await device.sync.syncAll();
    expect(writes(), isEmpty);
  });

  test('an event moved offline is created there before being deleted here', () async {
    final work = await device.calendar('Travail');
    server.intercept = offline;
    final occ = await device.occurrence(10);
    await device.events.update(original: occ, edited: occ.event.copyWith(calendarId: work.id));
    expect(await device.shown(), ['10 08h Réunion [Travail]']);

    // The creation fails: the original must stay on the server.
    server.intercept = (r) => r.method == 'PUT' ? FakeCalDavServer.refusal(503) : null;
    server.log.clear();
    expect((await device.sync.syncAll()).errors, hasLength(1));
    expect(server.contents('home'), hasLength(1));
    expect(writes(), hasLength(1));

    server.intercept = null;
    expect((await device.sync.syncAll()).errors, isEmpty);
    expect(server.contents('home'), isEmpty);
    expect(server.contents('work').single, contains('SUMMARY:Réunion'));
    expect(await device.shown(), ['10 08h Réunion [Travail]']);
  });

  test('a wrong password pauses the queue without losing it', () async {
    server.password = 'changed';
    expect(await rename(10, 'Point'), SaveOutcome.savedOffline);
    expect(await create('Dentiste', 12), SaveOutcome.savedOffline);
    expect((await device.account()).lastError, CalDavAuthException.text);

    // Not tried again by itself: the server would lock the account.
    server.log.clear();
    expect((await device.sync.syncAll()).errors, hasLength(1));
    expect(server.log, isEmpty);
    expect((await device.sync.syncAll(interactive: true)).errors, hasLength(1));
    expect(server.log, hasLength(1));
    expect((await device.sync.pendingChanges()).waiting, 2);

    await device.sync.updateCalDavPassword(await device.account(), 'changed');
    expect((await device.account()).lastError, isNull);
    expect((await device.sync.pendingChanges()).isEmpty, isTrue);
    expect(server.contents('home'), hasLength(2));
  });

  test('a server error keeps the change, and the other ones are sent', () async {
    server.putObject('home', 'b.ics', ics([vevent('b', 'Piscine', 11)]));
    await device.sync.syncAll();
    server.intercept = offline;
    await rename(10, 'Point');
    await rename(11, 'Natation');
    server.intercept =
        (r) => r.method == 'PUT' && r.url.path.endsWith('a.ics') ? FakeCalDavServer.refusal(500) : null;
    expect((await device.sync.syncAll()).errors.values.single, contains('Point'));
    expect(server.contents('home').join(), allOf(contains('SUMMARY:Réunion'), contains('SUMMARY:Natation')));
    expect((await device.sync.pendingChanges()).waiting, 1);
    expect(await device.shown(), ['10 08h Point [Perso]', '11 08h Natation [Perso]']);
    server.intercept = null;
    expect((await device.sync.syncAll()).errors, isEmpty);
    expect(server.contents('home').join(), contains('SUMMARY:Point'));
  });

  group('changed on both sides', () {
    setUp(() async {
      server.intercept = offline;
      await rename(10, 'Ma version');
      server.intercept = null;
      server.putObject('home', 'a.ics', ics([vevent('a', 'Leur version', 13)]));
      expect((await device.sync.syncAll()).errors, isEmpty);
    });

    test('nothing is overwritten nor lost until the user decides', () async {
      expect(server.contents('home').single, contains('Leur version'));
      expect(await device.shown(), ['10 08h Ma version [Perso]']);
      final pending = await device.sync.pendingChanges();
      expect(pending.waiting, 0);
      final conflict = pending.conflicts.single;
      expect(conflict.title, 'Ma version');
      expect(conflict.calendar.name, 'Perso');
      expect(conflict.start!.isAtSameMomentAs(utc(10)), isTrue);
      expect((conflict.mineDeleted, conflict.theirsDeleted), (false, false));
      await device.sync.syncAll();
      expect((await device.sync.pendingChanges()).conflicts, hasLength(1));
    });

    test('keep mine', () async {
      final conflict = (await device.sync.pendingChanges()).conflicts.single;
      await device.sync.resolveConflict(conflict, keepMine: true);
      expect(server.contents('home').single, contains('SUMMARY:Ma version'));
      expect(await device.shown(), ['10 08h Ma version [Perso]']);
      expect((await device.sync.pendingChanges()).isEmpty, isTrue);
    });

    test('take theirs', () async {
      final conflict = (await device.sync.pendingChanges()).conflicts.single;
      await device.sync.resolveConflict(conflict, keepMine: false);
      expect(server.contents('home').single, contains('SUMMARY:Leur version'));
      expect(await device.shown(), ['13 08h Leur version [Perso]']);
      expect((await device.sync.pendingChanges()).isEmpty, isTrue);
    });

    test('edited once more: still one conflict, with the last version', () async {
      expect(await rename(10, 'Ma version 2'), SaveOutcome.savedOffline);
      expect(server.contents('home').single, contains('Leur version'));
      final conflict = (await device.sync.pendingChanges()).conflicts.single;
      expect(conflict.title, 'Ma version 2');
      await device.sync.resolveConflict(conflict, keepMine: true);
      expect(server.contents('home').single, contains('SUMMARY:Ma version 2'));
    });

    test('decided offline: applied to the version known, sent later', () async {
      final conflict = (await device.sync.pendingChanges()).conflicts.single;
      server.intercept = offline;
      await device.sync.resolveConflict(conflict, keepMine: true);
      expect((await device.sync.pendingChanges()).waiting, 1);
      server.intercept = null;
      expect((await device.sync.syncAll()).errors, isEmpty);
      expect(server.contents('home').single, contains('SUMMARY:Ma version'));
    });
  });

  test('deleted here and changed there', () async {
    server.intercept = offline;
    await device.events.delete(await device.occurrence(10));
    server.intercept = null;
    server.putObject('home', 'a.ics', ics([vevent('a', 'Leur version', 13)]));
    await device.sync.syncAll();
    final conflict = (await device.sync.pendingChanges()).conflicts.single;
    expect((conflict.title, conflict.mineDeleted, conflict.theirsDeleted), ('Réunion', true, false));
    expect(server.contents('home'), hasLength(1));
    await device.sync.resolveConflict(conflict, keepMine: true);
    expect(server.contents('home'), isEmpty);
    expect((await device.sync.pendingChanges()).isEmpty, isTrue);
  });

  test('changed here and deleted there', () async {
    server.intercept = offline;
    await rename(10, 'Ma version');
    server.intercept = null;
    server.removeObject('home', 'a.ics');
    await device.sync.syncAll();
    final conflict = (await device.sync.pendingChanges()).conflicts.single;
    expect((conflict.mineDeleted, conflict.theirsDeleted), (false, true));
    expect(await device.shown(), ['10 08h Ma version [Perso]']);
    await device.sync.resolveConflict(conflict, keepMine: true);
    expect(server.contents('home').single, contains('SUMMARY:Ma version'));
  });

  test('taking the other version of a series cut in two gives up both halves', () async {
    final series = ics([vevent('s', 'Cours', 2, rrule: 'FREQ=WEEKLY')]);
    server.putObject('work', 's.ics', series);
    await device.sync.syncAll();
    server.intercept = offline;
    final occ = await device.occurrence(16);
    await device.events.update(
        original: occ,
        edited: occ.event.copyWith(title: 'Cours B', start: occ.start, end: occ.end),
        scope: RecurrenceScope.thisAndFollowing);
    server.intercept = null;
    server.putObject('work', 's.ics', series.replaceAll('Cours', 'Chant'));
    await device.sync.syncAll();
    final conflict = (await device.sync.pendingChanges()).conflicts.single;
    await device.sync.resolveConflict(conflict, keepMine: false);
    expect(server.contents('work').single, contains('Chant'));
    expect((await device.shown()).where((e) => e.contains('Travail')),
        [for (final d in ['02', '09', '16', '23', '30']) '$d 08h Chant [Travail]']);
    expect((await device.sync.pendingChanges()).isEmpty, isTrue);
  });

  test('a series cut in two offline, then edited online: the second half is sent first', () async {
    server.putObject('work', 's.ics', ics([vevent('s', 'Cours', 2, rrule: 'FREQ=WEEKLY')]));
    await device.sync.syncAll();
    server.intercept = offline;
    var occ = await device.occurrence(16);
    await device.events.update(
        original: occ,
        edited: occ.event.copyWith(title: 'Cours B', start: occ.start, end: occ.end),
        scope: RecurrenceScope.thisAndFollowing);
    server.intercept = null;
    server.log.clear();
    occ = await device.occurrence(2);
    expect(
        await device.events
            .update(original: occ, edited: occ.event.copyWith(title: 'Cours A'), scope: RecurrenceScope.all),
        SaveOutcome.saved);
    expect(writes(), hasLength(2));
    expect(writes().last, 'PUT ${server.homePath}work/s.ics');
    expect(server.contents('work').join(), allOf(contains('Cours A'), contains('Cours B')));
    expect((await device.sync.pendingChanges()).isEmpty, isTrue);
  });

  test('giving up the second half of a series cut in two restores the whole series', () async {
    server.putObject('work', 's.ics', ics([vevent('s', 'Cours', 2, rrule: 'FREQ=WEEKLY')]));
    await device.sync.syncAll();
    server.intercept = offline;
    final occ = await device.occurrence(16);
    await device.events.update(
        original: occ,
        edited: occ.event.copyWith(title: 'Cours B', start: occ.start, end: occ.end),
        scope: RecurrenceScope.thisAndFollowing);
    // The server refuses new resources: the old one must not be cut.
    server.intercept =
        (r) => r.method == 'PUT' && r.headers['If-None-Match'] == '*' ? FakeCalDavServer.refusal(403) : null;
    expect((await device.sync.syncAll()).errors, hasLength(1));
    expect(server.contents('work').single, isNot(contains('UNTIL')));
    final pending = await device.sync.pendingChanges();
    expect((pending.waiting, pending.conflicts.single.title), (1, 'Cours B'));

    await device.sync.resolveConflict(pending.conflicts.single, keepMine: false);
    expect((await device.shown()).where((e) => e.contains('Travail')),
        [for (final d in ['02', '09', '16', '23', '30']) '$d 08h Cours [Travail]']);
    expect((await device.sync.pendingChanges()).isEmpty, isTrue);
  });

  test('a change refused by the server later is shown as a conflict', () async {
    server.intercept = offline;
    await rename(10, 'Ma version');
    server.intercept = (r) => r.method == 'PUT' ? FakeCalDavServer.refusal(403) : null;
    expect((await device.sync.syncAll()).errors, hasLength(1));
    final conflict = (await device.sync.pendingChanges()).conflicts.single;
    expect(await device.shown(), ['10 08h Ma version [Perso]']);
    // The rest of the account works again.
    expect((await device.sync.syncAll()).errors, isEmpty);
    await device.sync.resolveConflict(conflict, keepMine: false);
    expect(await device.shown(), ['10 08h Réunion [Perso]']);
  });

  test('the calendar was deleted on the server: the change is not lost silently', () async {
    server.intercept = offline;
    await rename(10, 'Ma version');
    server.intercept = null;
    server.calendars.remove('${server.homePath}home/');
    expect((await device.sync.syncAll()).errors, hasLength(1));
    final conflict = (await device.sync.pendingChanges()).conflicts.single;
    expect(await device.shown(), ['10 08h Ma version [Perso]']);
    await device.sync.resolveConflict(conflict, keepMine: false);
    expect((await device.repo.getCalendars()).map((c) => c.name), ['Travail']);
  });

  test('an edit made while the previous one is being sent is sent after it', () async {
    final arrived = Completer<void>(), answer = Completer<void>();
    server.afterApply = (r, _) async {
      if (r.method != 'PUT' || arrived.isCompleted) return;
      arrived.complete();
      await answer.future;
    };
    final first = rename(10, 'Un');
    await arrived.future;
    final second = rename(10, 'Deux');
    await pumpEventQueue();
    answer.complete();
    expect(await first, SaveOutcome.saved);
    expect(await second, SaveOutcome.saved);
    expect(server.contents('home').single, contains('SUMMARY:Deux'));
    expect(await device.shown(), ['10 08h Deux [Perso]']);
    expect((await device.sync.pendingChanges()).isEmpty, isTrue);
  });

  group('created, the answer is lost, a synchronisation fails too, then', () {
    setUp(() async {
      server.afterApply = (r, _) => r.method == 'PUT' ? connectionLost() : null;
      expect(await create('Dentiste', 12), SaveOutcome.savedOffline);
      server
        ..afterApply = null
        ..intercept = offline;
      await device.sync.syncAll();
      server.intercept = null;
    });

    Future<void> expectBoth(List<String> shown) async {
      expect((await device.sync.syncAll()).errors, isEmpty);
      expect((await device.sync.pendingChanges()).isEmpty, isTrue);
      expect(await device.shown(), shown);
      final other = CalDavDevice(await open(), server);
      await other.connect();
      expect(await other.shown(), shown);
    }

    test('deleted: it does not come back', () async {
      await device.events.delete(await device.occurrence(12));
      await expectBoth(['10 08h Réunion [Perso]']);
    });

    test('changed: no conflict', () async {
      await rename(12, 'Médecin');
      await expectBoth(['10 08h Réunion [Perso]', '12 08h Médecin [Perso]']);
    });
  });

  test('an answer that cannot be read is not a refusal: no conflict', () async {
    server.intercept = offline;
    await rename(10, 'Point');
    server.intercept = (r) => r.method == 'PUT' ? throw const FormatException('Bad header') : null;
    expect((await device.sync.syncAll()).errors, hasLength(1));
    expect((await device.sync.pendingChanges()).conflicts, isEmpty);
    server.intercept = null;
    expect((await device.sync.syncAll()).errors, isEmpty);
    expect(server.contents('home').single, contains('SUMMARY:Point'));
  });

  test('changes of a removed account go away with it', () async {
    server.intercept = offline;
    await rename(10, 'Point');
    await device.sync.removeSource(await device.account());
    expect((await device.sync.pendingChanges()).isEmpty, isTrue);
  });

  test('a failed transaction changes nothing', () async {
    final before = await device.shown();
    final cal = await device.calendar('Perso');
    final href = Uri.parse(cal.remoteId!).resolve('new.ics').toString();
    await expectLater(
        device.sync.caldav.commit([
          ResourceEdit((calendarId: cal.id, href: href), ics([vevent('n', 'Nouveau', 20)]), from: null),
          ResourceEdit((calendarId: cal.id, href: '${href}x'), 'not a calendar', from: null),
        ]),
        throwsA(anything));
    expect(await device.shown(), before);
    expect((await device.sync.pendingChanges()).isEmpty, isTrue);
  });
}

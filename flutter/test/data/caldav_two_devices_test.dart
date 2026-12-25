import 'package:flutter_test/flutter_test.dart';
import 'package:timefix/data/caldav/caldav_client.dart';
import 'package:timefix/data/calendar_repository.dart';
import 'package:timefix/data/event_service.dart';

import '../fakes/caldav_device.dart';
import '../fakes/fake_caldav_server.dart';

/// The same event moved, cut or deleted on two devices: it must not end up
/// there twice, nor come back.
void main() => withEachRepository(_tests);

void _tests(Future<CalendarRepository> Function() open) {
  late FakeCalDavServer server;
  late CalDavDevice a, b;

  setUp(() async {
    server = FakeCalDavServer()
      ..addCalendar('home', 'Perso')
      ..addCalendar('work', 'Travail')
      ..putObject('home', 'a.ics', ics([vevent('a', 'Réunion', 10)]))
      ..putObject('home', 's.ics', ics([vevent('s', 'Yoga', 2, rrule: 'FREQ=WEEKLY;COUNT=4')]));
    a = CalDavDevice(await open(), server);
    b = CalDavDevice(await open(), server);
    await a.connect();
    await b.connect();
  });

  Future<SaveOutcome> move(CalDavDevice d) async {
    final occ = await d.occurrence(10);
    return d.events
        .update(original: occ, edited: occ.event.copyWith(calendarId: (await d.calendar('Travail')).id));
  }

  Future<SaveOutcome> cut(CalDavDevice d, String title) async {
    final occ = await d.occurrence(16);
    return d.events.update(
        original: occ,
        edited: occ.event.copyWith(title: title, start: occ.start, end: occ.end),
        scope: RecurrenceScope.thisAndFollowing);
  }

  const yoga = ['02 08h Yoga [Perso]', '09 08h Yoga [Perso]'];
  final edits = <String, ({Future<void> Function() first, Future<SaveOutcome> Function() second, List<String> result})>{
    'moved on both devices': (
      first: () => move(a),
      second: () => move(b),
      result: [...yoga, '10 08h Réunion [Travail]', '16 08h Yoga [Perso]', '23 08h Yoga [Perso]'],
    ),
    'deleted on one, moved on the other': (
      first: () async => a.events.delete(await a.occurrence(10)),
      second: () => move(b),
      result: [...yoga, '16 08h Yoga [Perso]', '23 08h Yoga [Perso]'],
    ),
    'series cut on the same date': (
      first: () => cut(a, 'A'),
      second: () => cut(b, 'B'),
      result: [...yoga, '10 08h Réunion [Perso]', '16 08h A [Perso]', '23 08h A [Perso]'],
    ),
  };

  edits.forEach((name, edit) {
    test('$name: the second one is refused', () async {
      await edit.first();
      await expectLater(edit.second(), throwsA(isA<CalDavConflictException>()));
      await b.sync.syncAll();
      await a.sync.syncAll();
      expect(await a.shown(), edit.result);
      expect(await b.shown(), edit.result);
    });

    test('$name, offline for the second one: the user decides', () async {
      server.intercept = offline;
      expect(await edit.second(), SaveOutcome.savedOffline);
      server.intercept = null;
      await edit.first();
      await b.sync.syncAll();
      final conflict = (await b.sync.pendingChanges()).conflicts.single;
      await b.sync.resolveConflict(conflict, keepMine: false);
      await a.sync.syncAll();
      expect(await b.shown(), edit.result);
      expect(await a.shown(), edit.result);
      expect((await b.sync.pendingChanges()).isEmpty, isTrue);
    });
  });

  test('moved elsewhere too, and mine kept: both copies stay', () async {
    server.intercept = offline;
    await move(b);
    server.intercept = null;
    await a.events.delete(await a.occurrence(10));
    await b.sync.syncAll();
    final conflict = (await b.sync.pendingChanges()).conflicts.single;
    expect((conflict.mineDeleted, conflict.theirsDeleted), (true, true));
    await b.sync.resolveConflict(conflict, keepMine: true);
    expect(await b.shown(), contains('10 08h Réunion [Travail]'));
    expect((await b.sync.pendingChanges()).isEmpty, isTrue);
  });

  test('the answer to our own move is lost: no conflict', () async {
    for (final (method, edit) in [('DELETE', () => move(a)), ('PUT', () => cut(a, 'Pilates'))]) {
      final home = '${server.homePath}home/${method == 'PUT' ? 's' : 'a'}.ics';
      server.afterApply = (r, _) {
        if (r.method == method && r.url.path == home) connectionLost();
      };
      expect(await edit(), SaveOutcome.savedOffline, reason: method);
      server.afterApply = null;
      // Tried once without network in between.
      server.intercept = offline;
      await a.sync.syncAll();
      server.intercept = null;
      expect((await a.sync.syncAll()).errors, isEmpty);
      expect((await a.sync.pendingChanges()).isEmpty, isTrue, reason: method);
    }
    await b.sync.syncAll();
    final result = [...yoga, '10 08h Réunion [Travail]', '16 08h Pilates [Perso]', '23 08h Pilates [Perso]'];
    expect(await a.shown(), result);
    expect(await b.shown(), result);
  });
}

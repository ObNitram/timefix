import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:timefix/data/calendar_repository.dart';
import 'package:timefix/data/event_service.dart';
import 'package:timefix/domain/models.dart';

import '../fakes/caldav_device.dart';
import '../fakes/fake_caldav_server.dart';

/// Several moves or cuts of the same event, with lost answers, conflicts and
/// accounts removed in between: nothing may be lost.
void main() => withEachRepository(_tests);

void _tests(Future<CalendarRepository> Function() open) {
  late FakeCalDavServer home, office;
  late CalDavDevice a, b;
  late CalendarSource officeAccount;

  /// Called when device a is done with what it reported as saved offline.
  late void Function() onLateAnswer;

  setUp(() async {
    onLateAnswer = () {};
    home = FakeCalDavServer()
      ..addCalendar('home', 'Perso')
      ..addCalendar('work', 'Travail');
    office = FakeCalDavServer(host: 'https://office.test', user: 'alice')..addCalendar('team', 'Équipe');
    a = CalDavDevice(await open(), home, onChanged: () => onLateAnswer());
    b = CalDavDevice(await open(), home);
  });

  Future<void> start(String event) async {
    home.putObject('home', 'e.ics', ics([event]));
    await a.connect();
    officeAccount = await a.connect(to: office);
    await b.connect();
  }

  Future<void> startSeries() => start(vevent('e', 'Yoga', 2, rrule: 'FREQ=WEEKLY;COUNT=4'));

  Future<SaveOutcome> move(int day, String calendar, {RecurrenceScope? scope}) async {
    final occ = await a.occurrence(day);
    return a.events.update(
        original: occ,
        edited: occ.event.copyWith(calendarId: (await a.calendar(calendar)).id, start: occ.start, end: occ.end),
        scope: scope);
  }

  Future<SaveOutcome> rename(CalDavDevice d, int day, String title, {RecurrenceScope? scope}) async {
    final occ = await d.occurrence(day);
    return d.events.update(
        original: occ, edited: occ.event.copyWith(title: title, start: occ.start, end: occ.end), scope: scope);
  }

  Future<void> takeTheirs(CalDavDevice d) async {
    for (final c in (await d.sync.pendingChanges()).conflicts) {
      await d.sync.resolveConflict(c, keepMine: false);
    }
  }

  /// Both devices and the server agree on [expected].
  Future<void> expectEverywhere(List<String> expected) async {
    await a.sync.syncAll();
    await b.sync.syncAll();
    expect((await a.sync.pendingChanges()).isEmpty, isTrue);
    expect([for (final e in await a.shown()) if (!e.contains('Équipe')) e], expected);
    expect(await b.shown(), expected);
  }

  /// The copy of an event moved to Travail may have reached the server.
  Future<void> moveWithoutAnswer({required bool arrived}) async {
    void lost(http.Request r) => r.method == 'PUT' ? connectionLost() : null;
    arrived ? home.afterApply = (r, _) => lost(r) : home.intercept = (r) => throw http.ClientException('Connection reset');
    expect(await move(10, 'Travail'), SaveOutcome.savedOffline);
    home
      ..afterApply = null
      ..intercept = offline;
    office.intercept = offline;
    expect(await move(10, 'Équipe'), SaveOutcome.savedOffline);
    home.intercept = null;
  }

  for (final arrived in [true, false]) {
    group('moved twice, the first copy ${arrived ? 'reached' : 'did not reach'} the server without an answer:', () {
      setUp(() async {
        await start(vevent('e', 'Dentiste', 10));
        await moveWithoutAnswer(arrived: arrived);
      });

      test('deleted from its first calendar only once it is in the last one', () async {
        await a.sync.syncAll();
        expect(home.contents('home'), hasLength(1));
        office.intercept = null;
        await a.sync.syncAll();
        await a.sync.syncAll();
        expect([...home.contents('home'), ...home.contents('work')], isEmpty);
        expect(office.contents('team'), hasLength(1));
        expect(await a.shown(), ['10 08h Dentiste [Équipe]']);
      });

      test('the last account is removed', () async {
        await a.sync.removeSource(officeAccount);
        await expectEverywhere(['10 08h Dentiste [Perso]']);
      });

      test('the last account refuses it', () async {
        office.intercept = (r) => r.method == 'PUT' ? FakeCalDavServer.refusal(403) : null;
        await a.sync.syncAll();
        await takeTheirs(a);
        await expectEverywhere(['10 08h Dentiste [Perso]']);
      });
    });
  }

  const wholeSeries = ['02 08h Yoga [Perso]', '09 08h Yoga [Perso]', '16 08h Yoga [Perso]', '23 08h Yoga [Perso]'];

  test('a series edited while its cut is being sent: giving up the edit keeps the other half', () async {
    await startSeries();
    a.sync.caldav.patience = const Duration(milliseconds: 20);
    final answered = Completer<void>();
    onLateAnswer = answered.complete;
    final sent = Completer<void>();
    final gate = Completer<void>();
    home.intercept = (r) async {
      if (r.method == 'PUT' && r.headers['If-Match'] != null) {
        if (!sent.isCompleted) sent.complete();
        await gate.future;
      }
      return null;
    };
    expect(await rename(a, 16, 'Pilates', scope: RecurrenceScope.thisAndFollowing), SaveOutcome.savedOffline);
    await sent.future;
    expect(await rename(a, 2, 'Yoga doux', scope: RecurrenceScope.all), SaveOutcome.savedOffline);
    home.afterApply = (_, _) => home.intercept = offline;
    gate.complete();
    await answered.future;
    home
      ..afterApply = null
      ..intercept = null;
    await b.sync.syncAll();
    await rename(b, 2, 'Yoga (salle 2)', scope: RecurrenceScope.all);
    a.sync.caldav.patience = const Duration(seconds: 3);
    await a.sync.syncAll();
    expect((await a.sync.pendingChanges()).conflicts, hasLength(1));
    await takeTheirs(a);
    await expectEverywhere([
      for (final day in ['02', '09']) '$day 08h Yoga (salle 2) [Perso]',
      for (final day in ['16', '23']) '$day 08h Pilates [Perso]',
    ]);
  });

  test('the answer to a cut is lost, and the series is edited elsewhere: both halves stay', () async {
    await startSeries();
    home.afterApply = (r, _) => r.method == 'PUT' && r.headers['If-Match'] != null ? connectionLost() : null;
    expect(await rename(a, 16, 'Pilates', scope: RecurrenceScope.thisAndFollowing), SaveOutcome.savedOffline);
    home.afterApply = null;
    await b.sync.syncAll();
    await rename(b, 2, 'Yoga (salle 2)', scope: RecurrenceScope.all);
    await a.sync.syncAll();
    expect((await a.sync.pendingChanges()).conflicts, hasLength(1));
    await takeTheirs(a);
    await expectEverywhere([
      for (final day in ['02', '09']) '$day 08h Yoga (salle 2) [Perso]',
      for (final day in ['16', '23']) '$day 08h Pilates [Perso]',
    ]);
  });

  for (final refused in [true, false]) {
    group(refused ? 'refused by the last account:' : 'last account removed:', () {
      Future<void> end() async {
        home.intercept = null;
        if (refused) {
          office.intercept = (r) => r.method == 'PUT' ? FakeCalDavServer.refusal(403) : null;
          await a.sync.syncAll();
          await takeTheirs(a);
        } else {
          await a.sync.removeSource(officeAccount);
        }
      }

      test('a series moved, then one of its occurrences', () async {
        await startSeries();
        home.intercept = office.intercept = offline;
        await move(2, 'Travail', scope: RecurrenceScope.all);
        await move(16, 'Équipe', scope: RecurrenceScope.thisEvent);
        await end();
        await expectEverywhere(wholeSeries);
      });

      test('two occurrences moved to different calendars', () async {
        await startSeries();
        home.intercept = office.intercept = offline;
        await move(9, 'Travail', scope: RecurrenceScope.thisEvent);
        await move(16, 'Équipe', scope: RecurrenceScope.thisEvent);
        await end();
        await expectEverywhere(wholeSeries);
      });
    });
  }

  for (final scope in [RecurrenceScope.all, RecurrenceScope.thisAndFollowing, RecurrenceScope.thisEvent]) {
    test('created without an answer, then moved (${scope.name}) to an account that is removed', () async {
      await start(vevent('e', 'Dentiste', 10));
      home.afterApply = (r, _) => r.method == 'PUT' ? connectionLost() : null;
      await a.events.create(CalendarEvent(
          id: a.events.newEventId(),
          calendarId: (await a.calendar('Perso')).id,
          title: 'Yoga',
          start: utc(2),
          end: utc(2, 9),
          rrule: 'FREQ=WEEKLY;COUNT=4'));
      home.afterApply = null;
      home.intercept = office.intercept = offline;
      await move(scope == RecurrenceScope.all ? 2 : 16, 'Équipe', scope: scope);
      await a.sync.removeSource(officeAccount);
      home.intercept = null;
      await expectEverywhere([...wholeSeries, '10 08h Dentiste [Perso]']..sort());
    });
  }

  test('moved, cut, then its first half deleted offline: the source waits for the second half', () async {
    await startSeries();
    home.intercept = office.intercept = offline;
    await move(2, 'Équipe', scope: RecurrenceScope.all);
    await rename(a, 16, 'Pilates', scope: RecurrenceScope.thisAndFollowing);
    await a.events.delete(await a.occurrence(2), scope: RecurrenceScope.all);
    home.intercept = null;
    await a.sync.syncAll();
    expect(home.contents('home'), hasLength(1));
    await a.sync.removeSource(officeAccount);
    await expectEverywhere(wholeSeries);
  });

  test('a moved event changed elsewhere before its first answer is not there twice', () async {
    await start(vevent('e', 'Dentiste', 10));
    home.afterApply = (r, _) => r.method == 'PUT' ? connectionLost() : null;
    await move(10, 'Travail');
    home.afterApply = null;
    await b.sync.syncAll();
    final copy = (await b.november()).firstWhere((o) => o.event.calendarId.contains('work'));
    await b.events.update(original: copy, edited: copy.event.copyWith(title: 'Dentiste (Dr Paul)'));
    await a.sync.syncAll();
    expect((await a.sync.pendingChanges()).conflicts, hasLength(1));
    await takeTheirs(a);
    await expectEverywhere(['10 08h Dentiste (Dr Paul) [Travail]']);
  });

  for (final deleted in [true, false]) {
    test('${deleted ? 'deleted' : 'moved'} elsewhere after the conflict was found, theirs taken offline', () async {
      await start(vevent('e', 'Dentiste', 10));
      home.intercept = offline;
      await rename(a, 10, 'A');
      home.intercept = null;
      await rename(b, 10, 'B');
      await a.sync.syncAll();
      final occ = await b.occurrence(10);
      deleted
          ? await b.events.delete(occ)
          : await b.events.update(original: occ, edited: occ.event.copyWith(start: utc(11), end: utc(11, 9)));
      await a.sync.syncAll();
      home.intercept = offline;
      await takeTheirs(a);
      home.intercept = null;
      await expectEverywhere([if (!deleted) '11 08h B [Perso]']);
    });
  }
}

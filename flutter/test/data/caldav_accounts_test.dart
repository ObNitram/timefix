import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:timefix/data/calendar_repository.dart';
import 'package:timefix/data/event_service.dart';
import 'package:timefix/domain/models.dart';

import '../fakes/caldav_device.dart';
import '../fakes/fake_caldav_server.dart';

/// Several accounts on a device, added and removed.
void main() {
  withEachRepository(_removals);
  _connections();
}

void _removals(Future<CalendarRepository> Function() open) {
  late FakeCalDavServer home, office;
  late CalDavDevice device;
  late CalendarSource officeAccount;

  setUp(() async {
    home = FakeCalDavServer()
      ..addCalendar('home', 'Perso')
      ..addCalendar('work', 'Travail')
      ..putObject('home', 'a.ics', ics([vevent('a', 'Réunion', 10)]));
    office = FakeCalDavServer(host: 'https://office.test', user: 'alice')..addCalendar('team', 'Équipe');
    device = CalDavDevice(await open(), home);
    await device.connect();
    officeAccount = await device.connect(to: office);
  });

  Future<SaveOutcome> move(int day, String calendar) async {
    final occ = await device.occurrence(day);
    return device.events
        .update(original: occ, edited: occ.event.copyWith(calendarId: (await device.calendar(calendar)).id));
  }

  test('an event moved offline to an account that is then removed comes back', () async {
    home.intercept = office.intercept = offline;
    expect(await move(10, 'Équipe'), SaveOutcome.savedOffline);
    await device.sync.removeSource(officeAccount);
    home.intercept = null;
    expect((await device.sync.syncAll()).errors, isEmpty);
    expect(home.contents('home').single, contains('SUMMARY:Réunion'));
    expect(await device.shown(), ['10 08h Réunion [Perso]']);
    expect((await device.sync.pendingChanges()).isEmpty, isTrue);
  });

  test('online, it is shown again at once', () async {
    office.intercept = offline;
    expect(await move(10, 'Équipe'), SaveOutcome.savedOffline);
    await device.sync.removeSource(officeAccount);
    expect(await device.shown(), ['10 08h Réunion [Perso]']);
    expect(home.contents('home'), hasLength(1));
  });

  test('the same for a calendar that is deleted, and for the end of a series', () async {
    home.putObject('home', 's.ics', ics([vevent('s', 'Yoga', 2, rrule: 'FREQ=WEEKLY;COUNT=4')]));
    await device.sync.syncAll();
    home.intercept = (r) => r.method == 'PUT' ? offline(r) : null;
    final occ = await device.occurrence(16);
    await device.events.update(
        original: occ,
        edited: occ.event.copyWith(
            calendarId: (await device.calendar('Travail')).id, start: occ.start, end: occ.end),
        scope: RecurrenceScope.thisAndFollowing);
    await move(10, 'Travail');
    await device.sync.deleteCalendar(await device.calendar('Travail'));
    home.intercept = null;
    expect((await device.sync.syncAll()).errors, isEmpty);
    expect(await device.shown(), [
      for (final day in ['02', '09']) '$day 08h Yoga [Perso]',
      '10 08h Réunion [Perso]',
      for (final day in ['16', '23']) '$day 08h Yoga [Perso]',
    ]);
    expect(home.contents('home'), hasLength(2));
  });

  test('moved twice offline: deleted from its first calendar only once it is in the last one', () async {
    home.intercept = office.intercept = offline;
    await move(10, 'Travail');
    await move(10, 'Équipe');
    home.intercept = null;
    expect((await device.sync.syncAll()).errors, hasLength(1));
    expect(home.contents('home'), hasLength(1), reason: 'the other server does not have it yet');

    office.intercept = null;
    expect((await device.sync.syncAll()).errors, isEmpty);
    expect((await device.sync.syncAll()).errors, isEmpty);
    expect([home.contents('home'), home.contents('work')], everyElement(isEmpty));
    expect(office.contents('team'), hasLength(1));
    expect(await device.shown(), ['10 08h Réunion [Équipe]']);
  });

  test('moved then deleted offline: it is deleted', () async {
    home.intercept = offline;
    await move(10, 'Travail');
    await device.events.delete(await device.occurrence(10));
    home.intercept = null;
    expect((await device.sync.syncAll()).errors, isEmpty);
    expect(home.contents('home'), isEmpty);
    expect(home.contents('work'), isEmpty);
  });

  test('the changes waiting are counted for each account', () async {
    home.intercept = offline;
    final occ = await device.occurrence(10);
    await device.events.update(original: occ, edited: occ.event.copyWith(title: 'Point'));
    final pending = await device.sync.pendingChanges();
    expect(pending.waiting, 1);
    expect(pending.waitingBySource, {occ.event.calendarId.split(':https').first: 1});
  });
}

/// Connecting takes time: the user can cancel, and try again meanwhile.
void _connections() {
  late FakeCalDavServer server;
  late CalDavDevice device;

  setUp(() {
    server = FakeCalDavServer()
      ..addCalendar('home', 'Perso')
      ..putObject('home', 'a.ics', ics([vevent('a', 'Réunion', 10)]));
    device = CalDavDevice(InMemoryCalendarRepository(), server);
  });

  /// Starts a connection whose first request of the kind [method] waits.
  /// `go` lets it continue, `cancel` is what the user does.
  Future<({void Function() go, void Function() cancel, Future<Object> result})> slowConnection(
      String method) async {
    final gate = Completer<void>(), waiting = Completer<void>();
    var cancelled = false;
    server.intercept = (r) async {
      if (r.method == method && !waiting.isCompleted) {
        waiting.complete();
        await gate.future;
      }
      return null;
    };
    final result = device
        .connect(isCancelled: () => cancelled)
        .then<Object>((s) => s, onError: (Object e) => e);
    await waiting.future;
    return (go: gate.complete, cancel: () => cancelled = true, result: result);
  }

  Future<List<String>> accounts() async => [for (final s in await device.repo.getSources()) s.name];

  test('a cancelled connection leaves nothing', () async {
    for (final method in ['PROPFIND', 'REPORT']) {
      final first = await slowConnection(method);
      first.cancel();
      first.go();
      expect(await first.result, isA<Exception>());
      expect(await accounts(), isEmpty, reason: method);
      expect(device.credentials.values, isEmpty, reason: method);
    }
  });

  for (final method in ['PROPFIND', 'REPORT']) {
    test('cancelled (at $method), then connected again: the account stays', () async {
      final first = await slowConnection(method);
      first.cancel();
      await device.connect(isCancelled: () => false);
      first.go();
      await first.result;
      expect(await accounts(), hasLength(1));
      expect(await device.shown(), ['10 08h Réunion [Perso]']);
      expect(device.credentials.values, hasLength(1));
    });
  }

  test('the first attempt ends before the second one', () async {
    final first = await slowConnection('REPORT');
    first.cancel();
    final second = await slowConnection('REPORT');
    first.go();
    await first.result;
    second.go();
    expect(await second.result, isA<CalendarSource>());
    expect(await accounts(), hasLength(1));
    expect(await device.shown(), ['10 08h Réunion [Perso]']);
  });

  test('both attempts cancelled: nothing stays', () async {
    final first = await slowConnection('REPORT');
    first.cancel();
    final second = await slowConnection('REPORT');
    second.cancel();
    first.go();
    await first.result;
    second.go();
    await second.result;
    expect(await accounts(), isEmpty);
  });

  test('cancelling the connection to an account already there does not remove it', () async {
    await device.connect();
    final again = await slowConnection('PROPFIND');
    again.cancel();
    again.go();
    await again.result;
    expect(await accounts(), hasLength(1));
    expect(await device.shown(), ['10 08h Réunion [Perso]']);
  });
}

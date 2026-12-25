import 'package:flutter_test/flutter_test.dart';
import 'package:googleapis/calendar/v3.dart' as gcal;
import 'package:http/http.dart' as http;
import 'package:timefix/data/caldav/caldav_client.dart';
import 'package:timefix/data/caldav/resource_store.dart';
import 'package:timefix/data/calendar_repository.dart';
import 'package:timefix/data/event_service.dart';
import 'package:timefix/domain/models.dart';

import '../fakes/caldav_device.dart';
import '../fakes/fake_caldav_server.dart';
import '../helpers.dart';

/// Edits of CalDAV events with a server that answers: conflicts, retries,
/// series and moves between calendars.
void main() {
  withEachRepository(_tests);

  test('a version downloaded while the new one is computed is not overwritten', () async {
    final server = FakeCalDavServer()..addCalendar('home', 'Perso');
    server.putObject('home', 'a.ics', ics([vevent('a', 'Réunion', 10)]));
    final repo = _InterruptedRepository();
    final device = CalDavDevice(repo, server);
    await device.connect();
    final occ = await device.occurrence(10);
    server.putObject('home', 'a.ics', ics([vevent('a', 'Ailleurs', 12)]));
    repo.between = device.sync.syncAll;
    await expectLater(device.events.update(original: occ, edited: occ.event.copyWith(title: 'Point')),
        throwsA(isA<CalDavConflictException>()));
    expect(server.contents('home').single, contains('Ailleurs'));
    expect(await device.shown(), ['12 08h Ailleurs [Perso]']);
  });
}

void _tests(Future<CalendarRepository> Function() open) {
  late FakeCalDavServer server;
  late CalDavDevice device;

  setUp(() async {
    server = FakeCalDavServer()
      ..addCalendar('home', 'Perso')
      ..addCalendar('work', 'Travail');
    device = CalDavDevice(await open(), server);
  });

  Future<CalendarEvent> newEvent(String title, int day, {String? rrule}) async => CalendarEvent(
        id: device.events.newEventId(),
        calendarId: (await device.calendar('Perso')).id,
        title: title,
        start: utc(day),
        end: utc(day, 9),
        rrule: rrule,
      );

  final conflict = throwsA(isA<CalDavConflictException>());

  test('create, update and delete keep both sides the same', () async {
    await device.connect();
    expect(await device.events.create(await newEvent('Dentiste', 10)), SaveOutcome.saved);
    expect(server.contents('home').single, contains('SUMMARY:Dentiste'));

    var occ = await device.occurrence(10);
    expect(await device.events.update(original: occ, edited: occ.event.copyWith(title: 'Docteur')),
        SaveOutcome.saved);
    expect(server.contents('home').single, contains('SUMMARY:Docteur'));

    occ = await device.occurrence(10);
    expect(await device.events.delete(occ), SaveOutcome.saved);
    expect(server.contents('home'), isEmpty);
    expect(await device.november(), isEmpty);
    expect((await device.sync.pendingChanges()).isEmpty, isTrue);
  });

  group('changed elsewhere since the event was opened', () {
    setUp(() => server.putObject('home', 'a.ics', ics([vevent('a', 'Réunion', 10)])));

    test('and already synchronised: the other version is not overwritten', () async {
      await device.connect();
      final opened = await device.occurrence(10);
      server.putObject('home', 'a.ics', ics([vevent('a', 'Réunion', 12, lines: ['LOCATION:Salle B'])]));
      await device.sync.syncAll();

      await expectLater(
          device.events.update(original: opened, edited: opened.event.copyWith(title: 'Point')), conflict);
      // The second attempt with the same version must not pass either.
      await expectLater(
          device.events.update(original: opened, edited: opened.event.copyWith(title: 'Point')), conflict);
      await expectLater(device.events.delete(opened), conflict);
      expect(server.contents('home').single, contains('LOCATION:Salle B'));
      expect(await device.shown(), ['12 08h Réunion [Perso]']);
    });

    test('and not synchronised yet: the server refuses, the device is refreshed', () async {
      await device.connect();
      final opened = await device.occurrence(10);
      server.putObject('home', 'a.ics', ics([vevent('a', 'Réunion', 12)]));

      await expectLater(
          device.events.update(original: opened, edited: opened.event.copyWith(title: 'Point')), conflict);
      expect(await device.shown(), ['12 08h Réunion [Perso]']);
      expect((await device.sync.pendingChanges()).isEmpty, isTrue);
      // With the version now shown, it works.
      final again = await device.occurrence(12);
      await device.events.update(original: again, edited: again.event.copyWith(title: 'Point'));
      expect(server.contents('home').single, contains('SUMMARY:Point'));
    });

    test('and deleted there: it is not created again', () async {
      await device.connect();
      final opened = await device.occurrence(10);
      server.removeObject('home', 'a.ics');

      await expectLater(
          device.events.update(original: opened, edited: opened.event.copyWith(title: 'Point')), conflict);
      expect(server.contents('home'), isEmpty);
      expect(await device.shown(), isEmpty);
      await expectLater(
          device.events.update(original: opened, edited: opened.event.copyWith(title: 'Point')), conflict);
      expect(server.contents('home'), isEmpty);
    });
  });

  test('an event opened before its last change was accepted can still be edited', () async {
    await device.connect();
    final id = (await newEvent('Dentiste', 10)).copyWith(id: 'local-event:one');
    // Opened from the local copy, while the request is on its way.
    EventOccurrence? opened;
    server.afterApply = (r, _) async {
      if (r.method == 'PUT') opened ??= await device.occurrence(10);
    };
    await device.events.create(id);
    expect(opened!.event.etag, startsWith('local:'));
    await device.events.update(original: opened!, edited: opened!.event.copyWith(title: 'Docteur'));
    expect(server.contents('home').single, contains('SUMMARY:Docteur'));
  });

  group('the answer to a creation is lost', () {
    setUp(() async {
      await device.connect();
      server.afterApply = (r, _) {
        if (r.method == 'PUT') connectionLost();
      };
    });

    test('the event is not created twice', () async {
      expect(await device.events.create(await newEvent('Dentiste', 10)), SaveOutcome.savedOffline);
      expect(server.contents('home'), hasLength(1));
      server.afterApply = null;
      expect((await device.sync.syncAll()).errors, isEmpty);
      expect(server.contents('home'), hasLength(1));
      expect(await device.shown(), ['10 08h Dentiste [Perso]']);
      expect((await device.sync.pendingChanges()).isEmpty, isTrue);
    });

    test('changed again before the next synchronisation: the last version wins', () async {
      await device.events.create(await newEvent('Dentiste', 10));
      final occ = await device.occurrence(10);
      server.intercept = offline;
      await device.events.update(original: occ, edited: occ.event.copyWith(title: 'Docteur'));
      server
        ..intercept = null
        ..afterApply = null;
      expect((await device.sync.syncAll()).errors, isEmpty);
      expect(server.contents('home').single, contains('SUMMARY:Docteur'));
      expect((await device.sync.pendingChanges()).isEmpty, isTrue);
    });

    test('deleted before the next synchronisation: it is deleted there too', () async {
      await device.events.create(await newEvent('Dentiste', 10));
      server.intercept = offline;
      await device.events.delete(await device.occurrence(10));
      server
        ..intercept = null
        ..afterApply = null;
      expect((await device.sync.syncAll()).errors, isEmpty);
      expect(server.contents('home'), isEmpty);
      expect(await device.shown(), isEmpty);
    });
  });

  test('saving a new event a second time does not create it twice', () async {
    await device.connect();
    final event = await newEvent('Dentiste', 10);
    await device.events.create(event);
    await device.events.create(event.copyWith(title: 'Docteur'));
    expect(server.contents('home').single, contains('SUMMARY:Docteur'));
    expect(await device.shown(), ['10 08h Docteur [Perso]']);
  });

  test('a change the server refuses is undone', () async {
    server.putObject('home', 'a.ics', ics([vevent('a', 'Réunion', 10)]));
    await device.connect();
    final occ = await device.occurrence(10);
    server.intercept = (r) => r.method == 'PUT' ? FakeCalDavServer.refusal(403) : null;
    await expectLater(
        device.events.update(original: occ, edited: occ.event.copyWith(title: 'Point')),
        throwsA(isA<CalDavException>().having((e) => e.statusCode, 'status', 403)));
    await expectLater(device.events.create(await newEvent('Nouveau', 11)), throwsA(isA<CalDavException>()));
    expect(await device.shown(), ['10 08h Réunion [Perso]']);
    expect((await device.sync.pendingChanges()).isEmpty, isTrue);
  });

  group('series', () {
    // Mondays, the 9th moved to the 10th and the 23rd to the 24th.
    final series = ics([
      vevent('s', 'Cours', 2, rrule: 'FREQ=WEEKLY', lines: ['CATEGORIES:École']),
      vevent('s', 'Test', 10, hour: 14, replaces: 9),
      vevent('s', 'Examen', 24, hour: 14, replaces: 23),
    ]);

    setUp(() async {
      server.putObject('home', 's.ics', series);
      await device.connect();
    });

    test('one occurrence: it becomes an override', () async {
      final occ = await device.occurrence(16);
      await device.events.update(
          original: occ,
          edited: occ.event.copyWith(title: 'Cours (salle B)', start: utc(17), end: utc(17, 9)),
          scope: RecurrenceScope.thisEvent);
      const expected = [
        '02 08h Cours [Perso]',
        '10 14h Test [Perso]',
        '17 08h Cours (salle B) [Perso]',
        '24 14h Examen [Perso]',
        '30 08h Cours [Perso]',
      ];
      expect(await device.shown(), expected);
      expect(server.contents('home').single, contains('RECURRENCE-ID:20261116T080000Z'));
      final other = CalDavDevice(await open(), server);
      await other.connect();
      expect(await other.shown(), expected);

      // Deleted: the series does not show the original one again.
      await device.events.delete(await device.occurrence(17), scope: RecurrenceScope.thisEvent);
      expect(await device.shown(), [for (final e in expected) if (!e.startsWith('17')) e]);
      expect(server.contents('home').single, contains('EXDATE:20261116T080000Z'));
    });

    test('this and following: modified occurrences go with their half', () async {
      final occ = await device.occurrence(16);
      await device.events.update(
          original: occ,
          edited: occ.event.copyWith(title: 'Cours B', start: occ.start, end: occ.end),
          scope: RecurrenceScope.thisAndFollowing);
      expect(server.contents('home'), hasLength(2));
      final [old, following] = server.contents('home');
      expect(old, allOf(contains('SUMMARY:Test'), isNot(contains('Examen')), contains('UNTIL=')));
      expect(following, allOf(contains('SUMMARY:Cours B'), contains('SUMMARY:Examen')));
      const expected = [
        '02 08h Cours [Perso]',
        '10 14h Test [Perso]',
        '16 08h Cours B [Perso]',
        '24 14h Examen [Perso]',
        '30 08h Cours B [Perso]',
      ];
      expect(await device.shown(), expected);
      final other = CalDavDevice(await open(), server);
      await other.connect();
      expect(await other.shown(), expected);
    });

    test('this and following: the connection is lost between the two requests', () async {
      var puts = 0;
      server.intercept = (r) => r.method == 'PUT' && ++puts == 2 ? connectionLost() : null;
      final occ = await device.occurrence(16);
      expect(
          await device.events.update(
              original: occ,
              edited: occ.event.copyWith(title: 'Cours B', start: occ.start, end: occ.end),
              scope: RecurrenceScope.thisAndFollowing),
          SaveOutcome.savedOffline);
      // For the others, the series is still whole.
      expect(server.contents('home').first, series);
      expect(await device.shown(), hasLength(5));

      server.intercept = null;
      expect((await device.sync.syncAll()).errors, isEmpty);
      expect(server.contents('home').first, contains('UNTIL='));
      expect(server.contents('home'), hasLength(2));
      expect(await device.shown(), hasLength(5));
    });

    test('this and following on a series changed elsewhere: nothing is left behind', () async {
      final occ = await device.occurrence(16);
      server.putObject('home', 's.ics', series.replaceAll('SUMMARY:Cours', 'SUMMARY:Chant'));
      await expectLater(
          device.events.update(
              original: occ,
              edited: occ.event.copyWith(title: 'Cours B', start: occ.start, end: occ.end),
              scope: RecurrenceScope.thisAndFollowing),
          conflict);
      expect(server.contents('home').single, contains('SUMMARY:Chant'));
      expect((await device.shown()).where((e) => e.contains('Cours')), isEmpty);
      expect(await device.shown(), hasLength(5));
      expect((await device.sync.pendingChanges()).isEmpty, isTrue);
    });

    test('deleting this and following also deletes the modified occurrences after it', () async {
      await device.events
          .delete(await device.occurrence(16), scope: RecurrenceScope.thisAndFollowing);
      expect(server.contents('home').single, isNot(contains('Examen')));
      expect(await device.shown(), ['02 08h Cours [Perso]', '10 14h Test [Perso]']);
    });

    test('no repetition any more: the modified occurrences go away', () async {
      final occ = await device.occurrence(2);
      await device.events.update(
          original: occ, edited: occ.event.copyWith(clearRrule: true), scope: RecurrenceScope.all);
      expect(await device.shown(), ['02 08h Cours [Perso]']);
      expect(server.contents('home').single, isNot(anyOf(contains('RECURRENCE-ID'), contains('EXDATE'))));
    });

    test('another rule: only the modified occurrences it still has are kept', () async {
      final occ = await device.occurrence(2);
      await device.events.update(
          original: occ,
          edited: occ.event.copyWith(rrule: 'FREQ=WEEKLY;INTERVAL=3'),
          scope: RecurrenceScope.all);
      expect(await device.shown(), ['02 08h Cours [Perso]', '24 14h Examen [Perso]']);
    });

    test('moved to another calendar of the server with its modified occurrences', () async {
      final work = await device.calendar('Travail');
      final occ = await device.occurrence(16);
      await device.events.update(
          original: occ,
          edited: occ.event.copyWith(calendarId: work.id, start: occ.start, end: occ.end),
          scope: RecurrenceScope.all);
      const expected = [
        '02 08h Cours [Travail]',
        '10 14h Test [Travail]',
        '16 08h Cours [Travail]',
        '24 14h Examen [Travail]',
        '30 08h Cours [Travail]',
      ];
      expect(server.contents('home'), isEmpty);
      expect(server.contents('work'), hasLength(1));
      expect(await device.shown(), expected);
      final other = CalDavDevice(await open(), server);
      await other.connect();
      expect(await other.shown(), expected);
    });

    test('this and following moved to another calendar', () async {
      final work = await device.calendar('Travail');
      final occ = await device.occurrence(16);
      await device.events.update(
          original: occ,
          edited: occ.event.copyWith(calendarId: work.id, start: occ.start, end: occ.end),
          scope: RecurrenceScope.thisAndFollowing);
      expect(server.contents('home').single, isNot(contains('Examen')));
      expect(server.contents('work').single, allOf(contains('Examen'), isNot(contains('SUMMARY:Test'))));
      expect(await device.shown(), [
        '02 08h Cours [Perso]',
        '10 14h Test [Perso]',
        '16 08h Cours [Travail]',
        '24 14h Examen [Travail]',
        '30 08h Cours [Travail]',
      ]);
    });

    test('a move refused because the series changed elsewhere leaves no copy', () async {
      final work = await device.calendar('Travail');
      final occ = await device.occurrence(16);
      server.putObject('home', 's.ics', series.replaceAll('SUMMARY:Cours', 'SUMMARY:Chant'));
      await expectLater(
          device.events.update(
              original: occ,
              edited: occ.event.copyWith(calendarId: work.id, start: occ.start, end: occ.end)),
          conflict);
      expect(server.contents('home').single, contains('SUMMARY:Chant'));
      expect(server.contents('work'), isEmpty);
      expect((await device.shown()).where((e) => e.contains('Travail')), isEmpty);
    });

    test('moved to the device, then back to the server', () async {
      final local = await device.addLocalCalendar();
      var occ = await device.occurrence(2);
      await device.events
          .update(original: occ, edited: occ.event.copyWith(calendarId: local.id), scope: RecurrenceScope.all);
      expect(server.contents('home'), isEmpty);
      List<String> expected(String calendar) => [
            '02 08h Cours [$calendar]',
            '10 14h Test [$calendar]',
            '16 08h Cours [$calendar]',
            '24 14h Examen [$calendar]',
            '30 08h Cours [$calendar]',
          ];
      expect(await device.shown(), expected('Local'));

      occ = await device.occurrence(2);
      final work = await device.calendar('Travail');
      await device.events
          .update(original: occ, edited: occ.event.copyWith(calendarId: work.id), scope: RecurrenceScope.all);
      expect(server.contents('work').single, allOf(contains('Test'), contains('Examen')));
      expect(await device.shown(), expected('Travail'));
    });

    test('a move to the device refused by the server leaves no copy', () async {
      final local = await device.addLocalCalendar();
      final occ = await device.occurrence(2);
      server.putObject('home', 's.ics', series.replaceAll('SUMMARY:Cours', 'SUMMARY:Chant'));
      await expectLater(
          device.events.update(
              original: occ, edited: occ.event.copyWith(calendarId: local.id), scope: RecurrenceScope.all),
          conflict);
      expect((await device.shown()).where((e) => e.contains('Local')), isEmpty);
      expect(server.contents('home'), hasLength(1));
    });
  });

  group('Google', () {
    late CalendarInfo google;

    setUp(() async {
      server.putObject(
          'home',
          's.ics',
          ics([
            vevent('s', 'Cours', 2, rrule: 'FREQ=WEEKLY;COUNT=3'),
            vevent('s', 'Test', 10, replaces: 9),
          ]));
      device = CalDavDevice(await open(), server, google: _Google());
      await device.connect();
      device.google.calendars.add(gcal.CalendarListEntry(id: 'g', summary: 'Google', accessRole: 'owner'));
      await device.sync.addGoogleAccount();
      google = await device.calendar('Google');
    });

    test('a series moved there takes its modified occurrences along', () async {
      final occ = await device.occurrence(2);
      await device.events
          .update(original: occ, edited: occ.event.copyWith(calendarId: google.id), scope: RecurrenceScope.all);
      expect(device.google.events['g']!.map((e) => e.summary), ['Cours', 'Test']);
      expect(device.google.events['g']!.map((e) => e.recurrence == null), [false, true]);
      expect(server.contents('home'), isEmpty);
    });

    test('nothing is copied there when the event changed on the server', () async {
      final occ = await device.occurrence(2);
      server.putObject('home', 's.ics', ics([vevent('s', 'Changé', 3)]));
      await expectLater(
          device.events.update(original: occ, edited: occ.event.copyWith(calendarId: google.id)), conflict);
      expect(device.google.events['g'] ?? const [], isEmpty);
      expect(await device.shown(), ['03 08h Changé [Perso]']);
    });

    test('a move from Google that fails leaves no copy', () async {
      await device.events.create(CalendarEvent(
          id: device.events.newEventId(), calendarId: google.id, title: 'Vol', start: utc(20), end: utc(21)));
      final occ = await device.occurrence(20);
      final work = await device.calendar('Travail');
      (device.google as _Google).refuseDeletion = true;
      await expectLater(
          device.events.update(original: occ, edited: occ.event.copyWith(calendarId: work.id)),
          throwsA(isA<gcal.DetailedApiRequestError>()));
      expect(server.contents('work'), isEmpty);
      expect((await device.shown()).where((e) => e.contains('Vol')), ['20 08h Vol [Google]']);
    });
  });

  for (final lost in [1, 2]) {
    test('a move from Google whose answer is lost ($lost) loses nothing', () async {
      final google = _Google()
        ..calendars.add(gcal.CalendarListEntry(id: 'g', summary: 'Google', accessRole: 'owner'));
      device = CalDavDevice(await open(), server, google: google);
      await device.connect();
      await device.sync.addGoogleAccount();
      await device.events.create(CalendarEvent(
          id: device.events.newEventId(),
          calendarId: (await device.calendar('Google')).id,
          title: 'Vol',
          start: utc(20),
          end: utc(20, 9)));
      final occ = await device.occurrence(20);
      google.lostDeletions = lost;
      final move = device.events.update(
          original: occ, edited: occ.event.copyWith(calendarId: (await device.calendar('Travail')).id));
      lost == 1 ? await move : await expectLater(move, throwsA(isA<http.ClientException>()));
      expect(google.events['g'], isEmpty);
      expect(server.contents('work').single, contains('SUMMARY:Vol'));
    });
  }

  test('a series without occurrence left is deleted', () async {
    server.putObject('home', 's.ics', ics([
      vevent('s', 'Cours', 10, rrule: 'FREQ=WEEKLY;COUNT=3'),
      vevent('s', 'Examen', 17, replaces: 17),
    ]));
    await device.connect();
    for (final day in [10, 24]) {
      await device.events.delete(await device.occurrence(day), scope: RecurrenceScope.thisEvent);
    }
    expect(await device.shown(), ['17 08h Examen [Perso]']);
    expect(server.contents('home'), hasLength(1));
    await device.events.delete(await device.occurrence(17));
    expect(await device.shown(), isEmpty);
    expect(server.contents('home'), isEmpty);
  });

  test('the answer of a user whose login is their address is known', () async {
    server = FakeCalDavServer(user: 'bob@example.com')..addCalendar('home', 'Perso');
    server.putObject('home', 'a.ics', ics([
      vevent('a', 'Réunion', 10, lines: [
        'ORGANIZER:mailto:alice@example.com',
        'ATTENDEE;PARTSTAT=DECLINED:mailto:Bob@example.com',
        'ATTENDEE;PARTSTAT=ACCEPTED:mailto:alice@example.com',
      ]),
    ]));
    device = CalDavDevice(await open(), server);
    await device.connect();
    final occ = await device.occurrence(10);
    expect(occ.event.isDeclined, isTrue);
    // Still known, and still on the server, after a change.
    await device.events.update(original: occ, edited: occ.event.copyWith(title: 'Point'));
    expect((await device.occurrence(10)).event.isDeclined, isTrue);
    expect(server.contents('home').single, contains('PARTSTAT=DECLINED:mailto:Bob@example.com'));
  });

  test('one modified occurrence moved to another calendar becomes an event of its own', () async {
    server.putObject(
        'home',
        's.ics',
        ics([
          vevent('s', 'Cours', 2, rrule: 'FREQ=WEEKLY;COUNT=3'),
          vevent('s', 'Test', 10, replaces: 9),
        ]));
    await device.connect();
    final work = await device.calendar('Travail');
    final occ = await device.occurrence(10);
    await device.events.update(original: occ, edited: occ.event.copyWith(calendarId: work.id));
    expect(server.contents('work').single, isNot(contains('RECURRENCE-ID')));
    expect(await device.shown(),
        ['02 08h Cours [Perso]', '10 08h Test [Travail]', '16 08h Cours [Perso]']);
  });
}

class _Google extends FakeGoogleGateway {
  bool refuseDeletion = false;

  /// Next deletions done by Google, but whose answer is lost.
  int lostDeletions = 0;

  @override
  Future<void> deleteEvent(String calendarId, String eventId) async {
    if (refuseDeletion) throw gcal.DetailedApiRequestError(403, 'Refused');
    try {
      await super.deleteEvent(calendarId, eventId);
    } finally {
      if (lostDeletions-- > 0) connectionLost();
    }
  }
}

/// Runs [between] after a transaction, once.
class _InterruptedRepository extends InMemoryCalendarRepository {
  Future<void> Function()? between;

  @override
  Future<T> resourceTransaction<T>(Future<T> Function(ResourceTransaction txn) action) async {
    final result = await super.resourceTransaction(action);
    final hook = between;
    between = null;
    await hook?.call();
    return result;
  }
}

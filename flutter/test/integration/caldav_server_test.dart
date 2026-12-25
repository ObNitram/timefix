// End-to-end tests of the app's CalDAV support against a running TimeFix
// server. Skipped unless TIMEFIX_CALDAV_URL is set, e.g.:
//   TIMEFIX_CALDAV_URL=http://127.0.0.1:5080 TIMEFIX_CALDAV_ADMIN=admin:password \
//     flutter test test/integration/caldav_server_test.dart
// With TIMEFIX_REQUIRE_SERVER=1 (CI) a missing server is a failure instead.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:timefix/core/date_utils.dart';
import 'package:timefix/data/caldav/caldav_client.dart';
import 'package:timefix/data/credentials.dart';
import 'package:timefix/data/db/sqlite_calendar_repository.dart';
import 'package:timefix/data/event_service.dart';
import 'package:timefix/data/ical/ical_service.dart';
import 'package:timefix/data/sync/sync_service.dart';
import 'package:timefix/domain/models.dart';
import 'package:timefix/domain/reminders.dart';
import 'package:timefix/state/providers.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import '../helpers.dart';

final _serverUrl = Platform.environment['TIMEFIX_CALDAV_URL'];
final _admin = Platform.environment['TIMEFIX_CALDAV_ADMIN'] ?? 'admin:admin-dev-password';

/// Instant of a wall-clock time in Paris, whatever the machine's time zone.
DateTime paris(int y, int m, int d, [int h = 0]) => DateTime.fromMillisecondsSinceEpoch(
    tz.TZDateTime(tz.getLocation('Europe/Paris'), y, m, d, h).millisecondsSinceEpoch);

/// The real network, unless [error] returns one.
class _Network extends http.BaseClient {
  _Network(this.error);

  final Object? Function() error;
  final _inner = http.Client();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async =>
      error() == null ? _inner.send(request) : throw error()!;

  @override
  void close() => _inner.close();
}

int parisDay(DateTime d) => tz.TZDateTime.from(d, tz.getLocation('Europe/Paris')).day;

void main() {
  final skip = _serverUrl == null ? 'TIMEFIX_CALDAV_URL not set' : null;
  if (skip != null && Platform.environment['TIMEFIX_REQUIRE_SERVER'] == '1') {
    test('a server is available', () => fail(skip));
    return;
  }

  late SqliteCalendarRepository repo;
  late SyncService sync;
  late EventService events;
  late String username;
  const password = 'integration-password';

  setUpAll(() {
    sqfliteFfiInit();
    tzdata.initializeTimeZones();
    tz.setLocalLocation(tz.getLocation('Europe/Paris'));
  });

  /// Thrown by every request while set.
  Object? networkError;

  setUp(() async {
    if (skip != null) return;
    networkError = null;
    // A fresh account per test, created through the admin API.
    username = 'it${DateTime.now().microsecondsSinceEpoch}';
    final r = await http.post(Uri.parse('$_serverUrl/api/admin/users'),
        headers: {
          'Authorization': 'Basic ${base64.encode(utf8.encode(_admin))}',
          'Content-Type': 'application/json',
        },
        body: jsonEncode({'username': username, 'password': password}));
    expect(r.statusCode, 201, reason: r.body);

    repo = await SqliteCalendarRepository.open(factory: databaseFactoryFfi, path: inMemoryDatabasePath);
    sync = SyncService(
      repository: repo,
      ical: IcalService(),
      google: FakeGoogleGateway(),
      credentials: InMemoryCredentialStore(),
      caldavClientFactory: (user, password) => CalDavClient(
          username: user, password: password, client: _Network(() => networkError)),
    );
    events = EventService(repository: repo, google: FakeGoogleGateway(), sync: sync);
  });

  tearDown(() async {
    if (skip == null) await repo.close();
  });

  CalDavClient server() => CalDavClient(username: username, password: password);

  Future<CalendarInfo> connect() async {
    await sync.addCalDavAccount(serverUrl: _serverUrl!, username: username, password: password);
    return (await repo.getCalendars()).single;
  }

  Future<List<EventOccurrence>> occurrences(DateRange range) async {
    final cals = {for (final c in await repo.getCalendars()) c.id: c};
    return expandEvents(await repo.eventsForRange(range, cals.keys.toSet()), cals, range);
  }

  Future<List<CalDavObject>> serverObjects(CalendarInfo cal) =>
      server().fetchEvents(Uri.parse(cal.remoteId!));

  late final november = DateRange(paris(2026, 11, 1), paris(2026, 12, 1));

  test('wrong password is reported and nothing is saved', () async {
    await expectLater(
      sync.addCalDavAccount(serverUrl: _serverUrl!, username: username, password: 'wrong-password'),
      throwsA(isA<CalDavAuthException>()),
    );
    expect(await repo.getSources(), isEmpty);
  }, skip: skip);

  test('connecting discovers the default calendar', () async {
    final cal = await connect();
    final source = (await repo.getSources()).single;
    expect(source.type, SourceType.caldav);
    expect(source.username, username);
    expect(source.url, endsWith('/dav/calendars/$username/'));
    expect(cal.name, 'Personnel');
    expect(cal.readOnly, isFalse);
    expect(cal.color, const Color(0xFF039BE5));
    expect(cal.syncToken, startsWith('ctag-'));
  }, skip: skip);

  test('create, update and delete a single event', () async {
    final cal = await connect();
    await events.create(CalendarEvent(
      id: events.newEventId(),
      calendarId: cal.id,
      title: 'Dentiste',
      location: 'Cabinet, 2e étage',
      start: paris(2026, 11, 10, 9),
      end: paris(2026, 11, 10, 10),
    ));
    var objects = await serverObjects(cal);
    expect(objects, hasLength(1));
    expect(objects.single.data, contains('SUMMARY:Dentiste'));
    expect(objects.single.data, contains('DTSTART;TZID=Europe/Paris:20261110T090000'));
    final local = (await occurrences(november)).single;
    expect(local.event.etag, objects.single.etag);

    await events.update(original: local, edited: local.event.copyWith(title: 'Dentiste (déplacé)'));
    objects = await serverObjects(cal);
    expect(objects.single.data, contains('SUMMARY:Dentiste (déplacé)'));
    expect(objects.single.data, contains(r'LOCATION:Cabinet\, 2e étage'));

    await events.delete((await occurrences(november)).single);
    expect(await serverObjects(cal), isEmpty);
    expect(await occurrences(november), isEmpty);
  }, skip: skip);

  test('recurring event: this occurrence, following, all', () async {
    final cal = await connect();
    await events.create(CalendarEvent(
      id: events.newEventId(),
      calendarId: cal.id,
      title: 'Sport',
      start: paris(2026, 11, 2, 18),
      end: paris(2026, 11, 2, 19),
      rrule: 'FREQ=WEEKLY',
    ));
    var occ = await occurrences(november);
    expect(occ.map((o) => parisDay(o.start)), [2, 9, 16, 23, 30]);

    // Move the 9 Nov occurrence only → RECURRENCE-ID override on the server.
    final second = occ[1];
    await events.update(
      original: second,
      edited: second.event.copyWith(
          title: 'Sport (décalé)', start: paris(2026, 11, 10, 18), end: paris(2026, 11, 10, 19)),
      scope: RecurrenceScope.thisEvent,
    );
    var data = (await serverObjects(cal)).single.data;
    expect(data, contains('RECURRENCE-ID;TZID=Europe/Paris:20261109T180000'));
    expect(data, isNot(contains('EXDATE')));

    // The server copy, downloaded again, gives the same occurrences.
    await sync.syncCalDavCalendar(cal);
    occ = await occurrences(november);
    expect(occ.map((o) => (parisDay(o.start), o.title)), [
      (2, 'Sport'),
      (10, 'Sport (décalé)'),
      (16, 'Sport'),
      (23, 'Sport'),
      (30, 'Sport'),
    ]);

    // Deleting the moved occurrence turns it into an EXDATE.
    await events.delete(occ[1]);
    data = (await serverObjects(cal)).single.data;
    expect(data, isNot(contains('RECURRENCE-ID')));
    expect(data, contains('EXDATE;TZID=Europe/Paris:20261109T180000'));

    // Delete from 23 Nov onwards → UNTIL.
    occ = await occurrences(november);
    await events.delete(occ.firstWhere((o) => parisDay(o.start) == 23), scope: RecurrenceScope.thisAndFollowing);
    data = (await serverObjects(cal)).single.data;
    expect(data, contains('UNTIL='));
    expect((await occurrences(november)).map((o) => parisDay(o.start)), [2, 16]);

    await events.delete((await occurrences(november)).first, scope: RecurrenceScope.all);
    expect(await serverObjects(cal), isEmpty);
  }, skip: skip);

  test('a series moved to another weekday takes its rule and modified occurrences along', () async {
    final cal = await connect();
    await events.create(CalendarEvent(
      id: events.newEventId(),
      calendarId: cal.id,
      title: 'Gym',
      start: paris(2026, 11, 2, 18), // Monday
      end: paris(2026, 11, 2, 19),
      rrule: 'FREQ=WEEKLY;BYDAY=MO',
    ));
    // 9 Nov renamed only (same time).
    var occ = await occurrences(november);
    await events.update(
        original: occ[1],
        edited: occ[1].event.copyWith(title: 'Gym (coach)', start: occ[1].start, end: occ[1].end),
        scope: RecurrenceScope.thisEvent);
    // Every occurrence moves to Tuesday 19:00, from the 16 Nov one.
    occ = await occurrences(november);
    final third = occ.firstWhere((o) => parisDay(o.start) == 16);
    await events.update(
        original: third,
        edited: third.event.copyWith(start: paris(2026, 11, 17, 19), end: paris(2026, 11, 17, 20)),
        scope: RecurrenceScope.all);

    final data = (await serverObjects(cal)).single.data;
    expect(data, contains('RRULE:FREQ=WEEKLY;BYDAY=TU'));
    expect(data, contains('DTSTART;TZID=Europe/Paris:20261103T190000'));
    expect(data, contains('RECURRENCE-ID;TZID=Europe/Paris:20261110T190000'));
    await sync.syncAll();
    occ = await occurrences(november);
    expect(occ.map((o) => (parisDay(o.start), o.title)), [
      (3, 'Gym'),
      (10, 'Gym (coach)'),
      (17, 'Gym'),
      (24, 'Gym'),
    ]);
  }, skip: skip);

  test('"this and following" keeps the remaining COUNT', () async {
    final cal = await connect();
    await events.create(CalendarEvent(
      id: events.newEventId(),
      calendarId: cal.id,
      title: 'Cours',
      start: paris(2026, 11, 2, 9),
      end: paris(2026, 11, 2, 10),
      rrule: 'FREQ=DAILY;COUNT=6',
    ));
    final fourth = (await occurrences(november))[3];
    await events.update(
        original: fourth,
        edited: fourth.event.copyWith(title: 'Cours (salle B)', start: fourth.start, end: fourth.end),
        scope: RecurrenceScope.thisAndFollowing);
    final objects = await serverObjects(cal);
    expect(objects, hasLength(2));
    expect(objects.map((o) => o.data).join(), contains('COUNT=3'));
    await sync.syncAll();
    final occ = await occurrences(november);
    expect(occ.map((o) => (parisDay(o.start), o.title)), [
      for (final d in [2, 3, 4]) (d, 'Cours'),
      for (final d in [5, 6, 7]) (d, 'Cours (salle B)'),
    ]);
  }, skip: skip);

  test('changes made elsewhere are synced, and stale edits are refused', () async {
    final cal = await connect();
    // Another client creates an event.
    final other = server();
    final href = Uri.parse(cal.remoteId!).resolve('other-client.ics');
    final etag = await other.put(
        href,
        'BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//Other//EN\r\nBEGIN:VEVENT\r\nUID:other-1\r\n'
        'DTSTAMP:20261101T000000Z\r\nDTSTART:20261112T080000Z\r\nDTEND:20261112T090000Z\r\n'
        'SUMMARY:Créé ailleurs\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n',
        create: true);
    final report = await sync.syncAll();
    expect(report.hasErrors, isFalse);
    final occ = (await occurrences(november)).single;
    expect(occ.title, 'Créé ailleurs');

    // It is changed again elsewhere; our copy is now stale.
    await other.put(href, (await serverObjects(cal)).single.data.replaceAll('Créé ailleurs', 'Version serveur'),
        ifMatch: etag);
    await expectLater(
      events.update(original: occ, edited: occ.event.copyWith(title: 'Version locale')),
      throwsA(isA<CalDavConflictException>()),
    );
    // The conflict refreshed the local data; nothing was overwritten.
    expect((await occurrences(november)).single.title, 'Version serveur');
    expect((await serverObjects(cal)).single.data, contains('SUMMARY:Version serveur'));
  }, skip: skip);

  test('reminders are stored as VALARMs and survive a resync', () async {
    final cal = await connect();
    await events.create(CalendarEvent(
      id: events.newEventId(),
      calendarId: cal.id,
      title: 'Vol pour Lyon',
      start: paris(2026, 11, 18, 7),
      end: paris(2026, 11, 18, 8),
      reminders: const [
        Reminder(24 * 60, ReminderType.push),
        Reminder(120, ReminderType.alarm),
        Reminder(30, ReminderType.fullScreen),
      ],
    ));
    final data = (await serverObjects(cal)).single.data;
    expect('BEGIN:VALARM'.allMatches(data), hasLength(3));
    expect(data, contains('ACTION:AUDIO'));
    expect(data, contains('X-TIMEFIX-REMINDER-TYPE:ALARM'));
    expect(data, contains('TRIGGER:-P1D'));

    // Another device downloads the calendar: same reminders.
    await repo.replaceEvents(cal.id, const []);
    await sync.syncCalDavCalendar(cal);
    final back = (await occurrences(november)).single.event;
    expect(back.reminders, const [
      Reminder(24 * 60, ReminderType.push),
      Reminder(120, ReminderType.alarm),
      Reminder(30, ReminderType.fullScreen),
    ]);

    // Editing keeps them, removing one updates the server.
    final occ = (await occurrences(november)).single;
    await events.update(
        original: occ,
        edited: occ.event.copyWith(reminders: const [Reminder(120, ReminderType.alarm)]));
    final updated = (await serverObjects(cal)).single.data;
    expect('BEGIN:VALARM'.allMatches(updated), hasLength(1));
    expect(updated, contains('TRIGGER:-PT2H'));
  }, skip: skip);

  test('series reminders reach moved occurrences; foreign alarms survive edits', () async {
    final cal = await connect();
    final href = Uri.parse(cal.remoteId!).resolve('foreign.ics');
    // Written by another client: weekly series, one moved occurrence with the
    // series' alarm, plus an e-mail alarm TimeFix cannot represent.
    await server().put(
        href,
        'BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//Other//EN\r\n'
        'BEGIN:VEVENT\r\nUID:f1\r\nDTSTAMP:20261101T000000Z\r\nDTSTART:20261102T080000Z\r\n'
        'DTEND:20261102T090000Z\r\nRRULE:FREQ=WEEKLY;COUNT=4\r\nSUMMARY:Cours\r\n'
        'BEGIN:VALARM\r\nACTION:DISPLAY\r\nTRIGGER:-PT10M\r\nDESCRIPTION:Cours\r\nEND:VALARM\r\n'
        'BEGIN:VALARM\r\nACTION:EMAIL\r\nTRIGGER:-P1D\r\nSUMMARY:Cours\r\nDESCRIPTION:Cours\r\n'
        'ATTENDEE:mailto:moi@example.com\r\nEND:VALARM\r\nEND:VEVENT\r\n'
        'BEGIN:VEVENT\r\nUID:f1\r\nDTSTAMP:20261101T000000Z\r\nRECURRENCE-ID:20261109T080000Z\r\n'
        'DTSTART:20261110T080000Z\r\nDTEND:20261110T090000Z\r\nSUMMARY:Cours (déplacé)\r\n'
        'BEGIN:VALARM\r\nACTION:DISPLAY\r\nTRIGGER:-PT10M\r\nDESCRIPTION:Cours\r\nEND:VALARM\r\n'
        'END:VEVENT\r\nEND:VCALENDAR\r\n',
        create: true);
    await sync.syncCalDavCalendar(cal);
    final occ = (await occurrences(november)).firstWhere((o) => o.title == 'Cours');
    await events.update(
      original: occ,
      edited: occ.event.copyWith(reminders: const [Reminder(30, ReminderType.alarm)]),
      scope: RecurrenceScope.all,
    );
    final data = (await serverObjects(cal)).firstWhere((o) => o.data.contains('UID:f1')).data;
    expect(data, contains('ACTION:EMAIL'));
    expect(data, contains('ATTENDEE:mailto:moi@example.com'));
    expect('X-TIMEFIX-REMINDER-TYPE:ALARM'.allMatches(data), hasLength(2), reason: 'series and moved occurrence');
    expect(data, isNot(contains('TRIGGER:-PT10M')));
    await sync.syncCalDavCalendar(cal);
    final moved = (await occurrences(november)).firstWhere((o) => o.title == 'Cours (déplacé)');
    expect(moved.event.reminders, const [Reminder(30, ReminderType.alarm)]);
  }, skip: skip);

  test('new calendar created from the app (MKCALENDAR)', () async {
    await connect();
    final source = (await repo.getSources()).single;
    await sync.createCalDavCalendar(source, 'Travail', const Color(0xFF33B679));
    final cals = await repo.getCalendars();
    expect(cals.map((c) => c.name), containsAll(['Personnel', 'Travail']));
    final work = cals.firstWhere((c) => c.name == 'Travail');
    expect(work.color, const Color(0xFF33B679));

    await events.create(CalendarEvent(
      id: events.newEventId(),
      calendarId: work.id,
      title: 'Projet',
      start: DateTime(2026, 11, 20),
      end: DateTime(2026, 11, 21),
      allDay: true,
    ));
    expect((await serverObjects(work)).single.data, contains('DTSTART;VALUE=DATE:20261120'));
  }, skip: skip);

  test('renamed, recolored and deleted from the app (PROPPATCH, DELETE)', () async {
    final cal = await connect();
    await sync.createCalDavCalendar((await repo.getSources()).single, 'Travail', const Color(0xFF33B679));
    await sync.updateCalendar(cal, name: 'Maison & jardin', color: const Color(0xFFD50000));
    final home = Uri.parse((await repo.getSources()).single.url!);
    var remote = (await server().listCalendars(home)).firstWhere((c) => c.url.toString() == cal.remoteId);
    expect((remote.displayName, remote.color), ('Maison & jardin', const Color(0xFFD50000)));

    // Changed by another client: the app follows.
    await server().recolorCalendar(remote.url, const Color(0xFF8E24AA));
    await server().renameCalendar(remote.url, 'Maison');
    expect((await sync.syncAll()).errors, isEmpty);
    final local = (await repo.getCalendar(cal.id))!;
    expect((local.name, local.color), ('Maison', const Color(0xFF8E24AA)));

    await sync.deleteCalendar(local);
    expect((await server().listCalendars(home)).map((c) => c.displayName), ['Travail']);
    expect((await repo.getCalendars()).map((c) => c.name), ['Travail']);
  }, skip: skip);

  test('password changed from the app', () async {
    await connect();
    final source = (await repo.getSources()).single;
    expect(await sync.supportsPasswordChange(source), isTrue);
    await expectLater(sync.changeServerPassword(source, current: 'wrong', next: 'another-password'),
        throwsA(isA<WrongPasswordException>()));
    await expectLater(sync.changeServerPassword(source, current: password, next: 'x'),
        throwsA(isA<PasswordRejectedException>().having((e) => e.reason, 'reason', isNotEmpty)));
    await sync.changeServerPassword(source, current: password, next: 'another-password');
    expect((await sync.syncAll()).errors, isEmpty);
    await expectLater(server().listCalendars(Uri.parse(source.url!)), throwsA(isA<CalDavAuthException>()));
  }, skip: skip);

  test('a series moved to another calendar keeps its modified occurrences', () async {
    final cal = await connect();
    await sync.createCalDavCalendar((await repo.getSources()).single, 'Travail', const Color(0xFF33B679));
    final work = (await repo.getCalendars()).firstWhere((c) => c.name == 'Travail');
    await events.create(CalendarEvent(
      id: events.newEventId(),
      calendarId: cal.id,
      title: 'Piano',
      start: paris(2026, 11, 2, 9),
      end: paris(2026, 11, 2, 10),
      rrule: 'FREQ=WEEKLY;COUNT=5',
    ));
    for (final (day, moved) in [(9, 10), (23, 24)]) {
      final occ = (await occurrences(november)).firstWhere((o) => parisDay(o.start) == day);
      await events.update(
          original: occ,
          edited: occ.event.copyWith(
              title: 'Concert', start: paris(2026, 11, moved, 20), end: paris(2026, 11, moved, 21)),
          scope: RecurrenceScope.thisEvent);
    }
    final third = (await occurrences(november)).firstWhere((o) => parisDay(o.start) == 16);
    await events.update(
        original: third,
        edited: third.event.copyWith(calendarId: work.id, start: third.start, end: third.end),
        scope: RecurrenceScope.thisAndFollowing);
    await repo.replaceEvents(cal.id, const []);
    await sync.syncCalDavCalendar(cal);
    await sync.syncCalDavCalendar(work);
    expect((await occurrences(november)).map((o) => (parisDay(o.start), o.title, o.event.calendarId)), [
      (2, 'Piano', cal.id),
      (10, 'Concert', cal.id),
      (16, 'Piano', work.id),
      (24, 'Concert', work.id),
      (30, 'Piano', work.id),
    ]);
  }, skip: skip);

  test('changes made offline are sent later; a conflict is left to the user', () async {
    final cal = await connect();
    CalendarEvent event(String title, int day) => CalendarEvent(
        id: events.newEventId(),
        calendarId: cal.id,
        title: title,
        start: paris(2026, 11, day, 9),
        end: paris(2026, 11, day, 10));
    await events.create(event('Dentiste', 10));
    final synced = (await serverObjects(cal)).single;

    networkError = const SocketException('Network is unreachable');
    expect(await events.create(event('Courses', 12)), SaveOutcome.savedOffline);
    final occ = (await occurrences(november)).first;
    expect(await events.update(original: occ, edited: occ.event.copyWith(title: 'Docteur')),
        SaveOutcome.savedOffline);
    expect((await sync.syncAll()).hasErrors, isTrue);
    expect((await sync.pendingChanges()).waiting, 2);

    // Changed elsewhere in the meantime.
    await server().put(synced.url, synced.data.replaceAll('Dentiste', 'Orthodontiste'), ifMatch: synced.etag);
    networkError = null;
    expect((await sync.syncAll()).errors, isEmpty);
    expect((await serverObjects(cal)).map((o) => o.data).join(),
        allOf(contains('SUMMARY:Courses'), contains('SUMMARY:Orthodontiste')));
    final conflict = (await sync.pendingChanges()).conflicts.single;
    expect(conflict.title, 'Docteur');
    await sync.resolveConflict(conflict, keepMine: true);
    expect((await serverObjects(cal)).map((o) => o.data).join(), contains('SUMMARY:Docteur'));
    expect((await sync.pendingChanges()).isEmpty, isTrue);
  }, skip: skip);
}

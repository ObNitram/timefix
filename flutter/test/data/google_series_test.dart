import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:googleapis/calendar/v3.dart' as gcal;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:timefix/core/colors.dart';
import 'package:timefix/core/date_utils.dart';
import 'package:timefix/data/db/sqlite_calendar_repository.dart';
import 'package:timefix/data/event_service.dart';
import 'package:timefix/data/google/google_mapper.dart';
import 'package:timefix/data/ical/ical_service.dart';
import 'package:timefix/data/sync/sync_service.dart';
import 'package:timefix/domain/models.dart';
import 'package:timefix/domain/occurrences.dart';
import 'package:timefix/domain/reminders.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import '../helpers.dart';

const _offline = SocketException('Connection refused', osError: OSError('Connection refused', 111));

class _FailingGoogle extends FakeGoogleGateway {
  bool failInsert = false, failPatch = false, failList = false;

  /// Next changes and deletions done by Google, but whose answer is lost.
  int lostAnswers = 0;

  Future<T> _answer<T>(T value) async => lostAnswers-- > 0 ? throw TimeoutException('No answer') : value;

  @override
  Future<gcal.Event> insertEvent(String calendarId, gcal.Event event) =>
      failInsert ? throw _offline : super.insertEvent(calendarId, event);

  @override
  Future<gcal.Event> patchEvent(String calendarId, String eventId, gcal.Event event) async =>
      failPatch ? throw _offline : _answer(await super.patchEvent(calendarId, eventId, event));

  @override
  Future<void> deleteEvent(String calendarId, String eventId) async =>
      _answer(await super.deleteEvent(calendarId, eventId).then((_) => null));

  @override
  Future<List<gcal.Event>> listEvents(String calendarId, DateTime timeMin, DateTime timeMax,
          {bool interactive = false}) =>
      failList ? throw _offline : super.listEvents(calendarId, timeMin, timeMax, interactive: interactive);
}

void main() {
  const primary = 'me@example.com';
  const zone = 'Europe/Paris';
  late SqliteCalendarRepository repo;
  late _FailingGoogle google;
  late SyncService sync;
  late EventService events;
  late CalendarInfo cal;

  /// First occurrence. The clocks change in Paris before the fourth one.
  final monday = DateTime(2026, 10, 5);

  DateTime paris(DateTime day, int hour) => DateTime.fromMillisecondsSinceEpoch(
      tz.TZDateTime(tz.getLocation(zone), day.year, day.month, day.day, hour).millisecondsSinceEpoch);
  DateTime dayInParis(DateTime d) => dateOnly(tz.TZDateTime.from(d, tz.getLocation(zone)));
  gcal.EventDateTime time(DateTime d) => gcal.EventDateTime(dateTime: d.toUtc(), timeZone: zone);

  setUpAll(() {
    sqfliteFfiInit();
    tzdata.initializeTimeZones();
    tz.setLocalLocation(tz.getLocation(zone));
  });
  tearDownAll(() => tz.setLocalLocation(tz.UTC));

  setUp(() async {
    repo = await SqliteCalendarRepository.open(
        factory: databaseFactoryFfi, path: inMemoryDatabasePath);
    google = _FailingGoogle();
    google.calendars.add(gcal.CalendarListEntry()
      ..id = primary
      ..summary = 'Perso'
      ..backgroundColor = '#039be5'
      ..accessRole = 'owner');
    google.events[primary] = [
      gcal.Event()
        ..id = 'S'
        ..summary = 'Team'
        ..description = '<b>Agenda</b>'
        ..start = time(paris(monday, 9))
        ..end = time(paris(monday, 10))
        ..attendees = [
          gcal.EventAttendee(email: primary, self: true, responseStatus: 'accepted'),
          gcal.EventAttendee(email: 'ann@example.com', displayName: 'Ann', responseStatus: 'declined'),
        ]
        ..recurrence = ['RRULE:FREQ=WEEKLY;COUNT=8;BYDAY=MO', 'EXRULE:FREQ=YEARLY'],
    ];
    sync = SyncService(
        repository: repo, ical: IcalService(), google: google, now: () => DateTime(2026, 10, 20));
    events = EventService(repository: repo, google: google, sync: sync);
    await sync.ensureLocalCalendar('Mon calendrier');
    await sync.addGoogleAccount();
    cal = (await repo.getCalendars()).firstWhere((c) => c.remoteId == primary);
  });

  tearDown(() => repo.close());

  Future<List<EventOccurrence>> occurrences() async {
    final cals = {for (final c in await repo.getCalendars()) c.id: c};
    final range = DateRange(addDays(monday, -4000), addDays(monday, 4000));
    return expandEvents(await repo.eventsForRange(range, cals.keys.toSet()), cals, range);
  }

  /// "0 9h Team": weeks since the first Monday (and days), hour in Paris,
  /// title.
  Future<List<String>> agenda() async => [
        for (final o in await occurrences())
          () {
            final d = tz.TZDateTime.from(o.start, tz.getLocation(zone));
            final days = daysBetween(monday, d);
            return '${days ~/ 7}${days % 7 == 0 ? '' : '+${days % 7}'} ${d.hour}h ${o.title}';
          }(),
      ];

  Future<EventOccurrence> week(int n) async => (await occurrences())
      .firstWhere((o) => daysBetween(monday, dayInParis(o.start)) == 7 * n);

  gcal.Event stored(String id) => google.events[primary]!.firstWhere((e) => e.id == id);

  /// The occurrence as the editor sends it back, moved to [hour] on the day
  /// [days] later.
  CalendarEvent moved(EventOccurrence o, {required int hour, int days = 0}) {
    final start = paris(addDays(dayInParis(o.start), days), hour);
    return o.event.copyWith(start: start, end: start.add(o.end.difference(o.start)));
  }

  group('a whole series', () {
    test('moves with one of its instances', () async {
      final o = await week(2);
      await events.update(
          original: o, edited: moved(o, hour: 11, days: 1), scope: RecurrenceScope.all);
      expect(await agenda(), [for (var n = 0; n < 8; n++) '$n+1 11h Team']);
      final series = stored('S');
      expect(series.recurrence, ['RRULE:FREQ=WEEKLY;COUNT=8;BYDAY=TU', 'EXRULE:FREQ=YEARLY']);
      expect(series.start!.timeZone, zone);
      // Only what changed is sent.
      expect(google.lastPatch!.toJson().keys, unorderedEquals(['start', 'end', 'recurrence']));
    });

    test('keeps what a modified instance has for itself', () async {
      var third = await week(3);
      await events.update(
          original: third, edited: moved(third, hour: 14).copyWith(title: 'Team, outside'));
      expect((await agenda())[3], '3 14h Team, outside');

      // One hour later and a place, for all, from that instance.
      third = await week(3);
      expect(third.event.recurrenceId, paris(addDays(monday, 21), 9));
      await events.update(
          original: third,
          edited: moved(third, hour: 15).copyWith(location: 'Room 1'),
          scope: RecurrenceScope.all);
      final series = stored('S');
      expect((series.summary, series.location), ('Team', 'Room 1'));
      expect(series.start!.dateTime!.toLocal(), paris(monday, 10));
    });

    test('gets another rule, or stops repeating', () async {
      expect((await week(1)).event.rrule, isNull);
      expect((await events.googleSeriesOf((await week(1)).event))!.rrule, 'FREQ=WEEKLY;COUNT=8;BYDAY=MO');

      await events.update(
          original: await week(0),
          edited: (await week(0)).event.copyWith(rrule: 'FREQ=WEEKLY;INTERVAL=2;BYDAY=MO;COUNT=3'),
          scope: RecurrenceScope.all);
      expect(await agenda(), ['0 9h Team', '2 9h Team', '4 9h Team']);

      await repo.setLocalReminders('${cal.id}|series|S', const [Reminder(10, ReminderType.alarm)]);
      final o = await week(2);
      await events.update(
          original: o,
          edited: o.event.copyWith(rrule: '', reminders: const [Reminder(10, ReminderType.alarm)]),
          scope: RecurrenceScope.all);
      expect(await agenda(), ['2 9h Team']);
      expect(stored('S').recurrence, isNull);
      expect(effectiveReminders((await week(2)).event, await repo.localReminders()),
          const [Reminder(10, ReminderType.alarm)]);
    });

    test('becomes all-day', () async {
      final o = await week(1);
      final day = dateOnly(o.start);
      await events.update(
          original: o,
          edited: o.event.copyWith(allDay: true, start: day, end: addDays(day, 1)),
          scope: RecurrenceScope.all);
      final all = await occurrences();
      expect(all, hasLength(8));
      expect(all.every((o) => o.allDay), isTrue);
      expect(all.first.start, monday);
    });

    test('is deleted with the instances out of the downloaded period', () async {
      final o = await week(7);
      await events.update(original: o, edited: moved(o, hour: 9, days: 1000));
      expect(await agenda(), hasLength(8));
      await events.delete(await week(1), scope: RecurrenceScope.all);
      expect(await occurrences(), isEmpty);
      expect(google.events[primary], isEmpty);
    });
  });

  group('the scopes that can save an instance moved', () {
    const all = RecurrenceScope.values;
    const notAll = [RecurrenceScope.thisEvent, RecurrenceScope.thisAndFollowing];

    test('depend on the rule, that only Google knows', () async {
      stored('S').recurrence = ['RRULE:FREQ=WEEKLY;BYDAY=MO,WE,FR'];
      await sync.syncGoogleCalendar(cal);
      final o = await week(2);
      expect(await events.scopesFor(o, moved(o, hour: 11)), all);
      expect(await events.scopesFor(o, moved(o, hour: 9, days: 1)), all);
      expect(await events.scopesFor(o, moved(o, hour: 9, days: 8)), [RecurrenceScope.thisEvent]);
      stored('S').recurrence = ['RRULE:FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR'];
      expect(await events.scopesFor(o, moved(o, hour: 9, days: 1)), notAll);
      final first = await week(0);
      expect(await events.scopesFor(first, moved(first, hour: 9, days: 1)), [RecurrenceScope.thisEvent]);
    });

    test('are all offered when Google does not answer', () async {
      final o = await week(2);
      google.events[primary]!.clear();
      expect(await events.scopesFor(o, moved(o, hour: 9, days: 1)), all);
    });
  });

  group('another time zone', () {
    /// 9:00 in Paris becomes 9:00 in New York.
    CalendarEvent abroad(EventOccurrence o) {
      final d = dayInParis(o.start);
      final start = DateTime.fromMillisecondsSinceEpoch(
          tz.TZDateTime(tz.getLocation('America/New_York'), d.year, d.month, d.day, 9).millisecondsSinceEpoch);
      return o.event.copyWith(
          start: start, end: start.add(const Duration(hours: 1)), timeZone: 'America/New_York');
    }

    /// Monday 26 October, 9:00 in New York is 14:00 in Paris: only Europe has
    /// changed its clocks.
    List<String> moved(int from) => [
          for (var n = 0; n < 8; n++) '$n ${n < from ? 9 : n == 3 ? 14 : 15}h Team',
        ];

    test('for a whole series', () async {
      final o = await week(2);
      await events.update(original: o, edited: abroad(o), scope: RecurrenceScope.all);
      expect(await agenda(), moved(0));
      expect(stored('S').start!.timeZone, 'America/New_York');
    });

    test('for this instance and the following ones', () async {
      final o = await week(2);
      await events.update(original: o, edited: abroad(o), scope: RecurrenceScope.thisAndFollowing);
      expect(await agenda(), moved(2));
      expect(google.events[primary]!.last.start!.timeZone, 'America/New_York');
      expect(stored('S').start!.timeZone, zone);
    });
  });

  group('this instance and the following ones', () {
    test('become a new series', () async {
      await repo.setLocalReminders('${cal.id}|series|S', const [Reminder(10, ReminderType.alarm)]);
      final o = await week(3);
      await events.update(
          original: o,
          edited: moved(o, hour: 16).copyWith(
              title: 'Review', reminders: const [Reminder(10, ReminderType.alarm)]),
          scope: RecurrenceScope.thisAndFollowing);
      expect(await agenda(), [
        for (var n = 0; n < 3; n++) '$n 9h Team',
        for (var n = 3; n < 8; n++) '$n 16h Review',
      ]);
      final series = google.events[primary]!.last;
      expect(series.recurrence!.first, 'RRULE:FREQ=WEEKLY;COUNT=5;BYDAY=MO');
      // The guests, the formatted description and the alarm are still there.
      expect(series.attendees!.map((a) => a.email), [primary, 'ann@example.com']);
      expect(series.description, '<b>Agenda</b>');
      final local = await repo.localReminders();
      expect(effectiveReminders((await week(5)).event, local), const [Reminder(10, ReminderType.alarm)]);
      expect(effectiveReminders((await week(1)).event, local), const [Reminder(10, ReminderType.alarm)]);
    });

    test('are left alone when one of the two series cannot be saved', () async {
      final o = await week(3);
      Future<void> fails() => expectLater(
          events.update(
              original: o, edited: moved(o, hour: 16), scope: RecurrenceScope.thisAndFollowing),
          throwsException);
      google.failInsert = true;
      await fails();
      google
        ..failInsert = false
        ..failPatch = true;
      await fails();
      await sync.syncGoogleCalendar(cal);
      expect(await agenda(), [for (var n = 0; n < 8; n++) '$n 9h Team']);
    });

    test('are not lost when the answer of Google is', () async {
      Future<void> cut(int n, int hour) async {
        final o = await week(n);
        await events.update(original: o, edited: moved(o, hour: hour), scope: RecurrenceScope.thisAndFollowing);
      }

      google.lostAnswers = 1;
      await cut(5, 16);
      expect(await agenda(), [for (var n = 0; n < 8; n++) '$n ${n < 5 ? 9 : 16}h Team']);

      // The second time neither: an error is shown, everything is there.
      google.lostAnswers = 2;
      await expectLater(cut(3, 14), throwsA(isA<TimeoutException>()));
      await sync.syncGoogleCalendar(cal);
      expect(await agenda(), [for (var n = 0; n < 8; n++) '$n ${n < 3 ? 9 : n < 5 ? 14 : 16}h Team']);
    });

    test('are saved even when the calendar cannot be downloaded again', () async {
      google.failList = true;
      final o = await week(5);
      await events.update(original: o, edited: moved(o, hour: 16), scope: RecurrenceScope.thisAndFollowing);
      google.failList = false;
      await sync.syncGoogleCalendar(cal);
      expect(await agenda(), [for (var n = 0; n < 8; n++) '$n ${n < 5 ? 9 : 16}h Team']);
    });

    test('start at the original date of an instance moved before', () async {
      var o = await week(3);
      await events.update(original: o, edited: moved(o, hour: 14, days: 2));
      expect(await agenda(), contains('3+2 14h Team'));

      o = (await occurrences()).firstWhere((o) => o.start == paris(addDays(monday, 23), 14));
      await events.update(
          original: o,
          edited: o.event.copyWith(title: 'Review'),
          scope: RecurrenceScope.thisAndFollowing);
      expect(await agenda(), [
        for (var n = 0; n < 3; n++) '$n 9h Team',
        for (var n = 3; n < 8; n++) '$n 9h Review',
      ]);
    });

    test('from the first one, that is the whole series', () async {
      final o = await week(0);
      await events.update(
          original: o, edited: moved(o, hour: 8), scope: RecurrenceScope.thisAndFollowing);
      expect(google.events[primary], hasLength(1));
      expect(await agenda(), [for (var n = 0; n < 8; n++) '$n 8h Team']);
    });

    test('are deleted', () async {
      await events.delete(await week(2), scope: RecurrenceScope.thisAndFollowing);
      expect(await agenda(), ['0 9h Team', '1 9h Team']);
      await events.delete(await week(0), scope: RecurrenceScope.thisAndFollowing);
      expect(google.events[primary], isEmpty);
    });
  });

  test('an instance is edited alone by default', () async {
    final o = await week(2);
    await events.update(original: o, edited: o.event.copyWith(title: 'Special'));
    expect((await agenda()).where((s) => s.endsWith('Special')), ['2 9h Special']);
    expect(stored('S').summary, 'Team');
  });

  group('fields emptied by an edit', () {
    late DateTime day;

    setUp(() async {
      day = addDays(monday, 2);
      google.events[primary] = [
        gcal.Event()
          ..id = 'one'
          ..summary = 'Dentist'
          ..colorId = '11'
          ..start = time(paris(day, 9))
          ..end = time(paris(day, 10)),
      ];
      await sync.syncGoogleCalendar(cal);
    });

    test('the default color', () async {
      final o = (await occurrences()).single;
      expect(o.color, calendarPalette.first.color);
      await events.update(original: o, edited: o.event.copyWith(clearColor: true));
      expect((await occurrences()).single.color, const Color(0xFF039BE5));
    });

    test('from timed to all-day and back', () async {
      var o = (await occurrences()).single;
      await events.update(
          original: o, edited: o.event.copyWith(allDay: true, start: day, end: addDays(day, 1)));
      o = (await occurrences()).single;
      expect((o.allDay, o.start), (true, day));

      final start = paris(day, 14);
      await events.update(
          original: o,
          edited: o.event.copyWith(
              allDay: false, start: start, end: start.add(const Duration(hours: 1)), timeZone: zone));
      o = (await occurrences()).single;
      expect((o.allDay, o.start), (false, start));
    });
  });

  group('out of the downloaded period', () {
    CalendarEvent passport(DateTime start) => CalendarEvent(
        id: 'new', calendarId: cal.id, title: 'Passport',
        start: start, end: start.add(const Duration(hours: 1)));

    test('an event created there stays, and follows the server', () async {
      final start = paris(addDays(monday, 900), 9);
      await events.create(passport(start));
      await events.create(passport(paris(addDays(monday, -300), 9)));
      await sync.syncGoogleCalendar(cal);
      expect((await occurrences()).where((o) => o.title == 'Passport'), hasLength(2));

      final id = (await occurrences()).last.event.remoteId!;
      await google.patchEvent(primary, id, gcal.Event()..summary = 'New passport');
      await sync.syncGoogleCalendar(cal);
      expect((await occurrences()).last.title, 'New passport');

      await google.deleteEvent(primary, id);
      await sync.syncGoogleCalendar(cal);
      expect((await occurrences()).last.title, 'Team');
    });

    test('an event moved there stays', () async {
      final o = await week(1);
      await events.update(original: o, edited: moved(o, hour: 9, days: 1400));
      expect(await agenda(), contains('201 9h Team'));
      expect(await agenda(), hasLength(8));
    });
  });

  test('a series of the device keeps its deleted dates on Google', () async {
    await events.create(CalendarEvent(
        id: 'gym', calendarId: 'local:default', title: 'Gym', timeZone: zone,
        start: paris(monday, 18), end: paris(monday, 19), rrule: 'FREQ=DAILY;COUNT=4',
        exdates: [paris(addDays(monday, 2), 18)], rdates: [paris(addDays(monday, 9), 18)]));
    final o = (await occurrences()).firstWhere((o) => o.title == 'Gym');
    await events.update(
        original: o, edited: o.event.copyWith(calendarId: cal.id), scope: RecurrenceScope.all);
    expect((await agenda()).where((s) => s.endsWith('Gym')),
        ['0 18h Gym', '0+1 18h Gym', '0+3 18h Gym', '1+2 18h Gym']);
    expect(google.events[primary]!.last.recurrence, hasLength(3));
  });

  test('the color of a calendar follows Google until one is chosen here', () async {
    Future<Color> syncWith(String hex) async {
      google.calendars.single.backgroundColor = hex;
      await sync.syncAll();
      return (await repo.getCalendar(cal.id))!.color;
    }

    expect(cal.color, const Color(0xFF039BE5));
    expect(await syncWith('#d50000'), const Color(0xFFD50000));
    await sync.updateCalendar((await repo.getCalendar(cal.id))!, color: Colors.green);
    expect(await syncWith('#d50000'), isSameColorAs(Colors.green));
    expect(await syncWith('#33b679'), const Color(0xFF33B679));
  });

  group('mapping', () {
    test('guests and the answer of the account', () async {
      final event = (await week(0)).event;
      expect(event.attendees, const [
        EventAttendee(email: primary, status: AttendeeStatus.accepted, isSelf: true),
        EventAttendee(email: 'ann@example.com', name: 'Ann', status: AttendeeStatus.declined),
      ]);
      expect((event.selfResponse, event.isDeclined), (AttendeeStatus.accepted, false));

      final declined = GoogleMapper.fromGoogle(
          stored('S')
            ..attendees = [
              gcal.EventAttendee(email: primary, self: true, responseStatus: 'declined'),
              gcal.EventAttendee(email: 'room@example.com', resource: true),
            ],
          'c')!;
      expect(declined.isDeclined, isTrue);
      expect(declined.attendees, hasLength(1));
    });

    test('dates of a series, in every form', () {
      gcal.Event series(List<String> lines, {bool allDay = false}) => gcal.Event()
        ..id = 's'
        ..start = allDay ? gcal.EventDateTime(date: DateTime(2026, 11, 2)) : time(paris(DateTime(2026, 11, 2), 9))
        ..end = allDay ? gcal.EventDateTime(date: DateTime(2026, 11, 3)) : time(paris(DateTime(2026, 11, 2), 10))
        ..recurrence = lines;
      final timed = GoogleMapper.fromGoogle(
          series([
            'EXDATE;TZID=America/New_York:20261103T030000,20261104T030000',
            'EXDATE:20261105T080000Z',
            'RDATE;VALUE=PERIOD:20261120T080000Z/PT1H',
          ]),
          'c')!;
      expect(timed.exdates, [for (final day in [3, 4, 5]) paris(DateTime(2026, 11, day), 9)]);
      expect(timed.rdates, [paris(DateTime(2026, 11, 20), 9)]);
      expect(timed.isRecurring, isTrue);
      expect(GoogleMapper.recurrenceOf(timed), [
        'EXDATE:20261103T080000Z,20261104T080000Z,20261105T080000Z',
        'RDATE:20261120T080000Z',
      ]);

      final allDay = GoogleMapper.fromGoogle(
          series(['RRULE:FREQ=DAILY', 'EXDATE;VALUE=DATE:20261104'], allDay: true), 'c')!;
      expect(allDay.exdates, [DateTime(2026, 11, 4)]);
      expect(GoogleMapper.recurrenceOf(allDay), ['RRULE:FREQ=DAILY', 'EXDATE;VALUE=DATE:20261104']);
    });
  });
}

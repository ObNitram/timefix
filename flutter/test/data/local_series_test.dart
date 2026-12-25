import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:timefix/core/date_utils.dart';
import 'package:timefix/data/db/sqlite_calendar_repository.dart';
import 'package:timefix/data/event_service.dart';
import 'package:timefix/data/ical/ical_service.dart';
import 'package:timefix/data/sync/sync_service.dart';
import 'package:timefix/domain/models.dart';
import 'package:timefix/state/providers.dart';
import 'package:timezone/timezone.dart' as tz;

import '../fakes/fake_caldav_server.dart';
import '../fakes/machine_time_zone.dart';
import '../helpers.dart';

void main() {
  late SqliteCalendarRepository repo;
  late EventService events;
  late SyncService sync;
  late FakeCalDavServer server;
  final november = DateRange(DateTime(2026, 11), DateTime(2026, 12));

  setUpAll(() {
    sqfliteFfiInit();
    useMachineTimeZone();
  });

  setUp(() async {
    repo = await SqliteCalendarRepository.open(
        factory: databaseFactoryFfi, path: inMemoryDatabasePath);
    server = FakeCalDavServer()..addCalendar('work', 'Travail');
    sync = SyncService(
        repository: repo,
        ical: IcalService(),
        google: FakeGoogleGateway(),
        caldavClientFactory: server.client);
    events = EventService(repository: repo, google: FakeGoogleGateway(), sync: sync);
    await sync.ensureLocalCalendar('Mon calendrier');
    await repo.upsertCalendar(CalendarInfo(
        id: 'local:sport', sourceId: 'local', name: 'Sport',
        color: (await repo.getCalendar('local:default'))!.color));
  });

  tearDown(() => repo.close());

  Future<List<EventOccurrence>> occurrences([DateRange? range]) async {
    final cals = {for (final c in await repo.getCalendars()) c.id: c};
    final r = range ?? november;
    return expandEvents(await repo.eventsForRange(r, cals.keys.toSet()), cals, r);
  }

  /// "2 Gym, 9 Swimming": day of the month and title.
  Future<String> agenda() async =>
      [for (final o in await occurrences()) '${o.start.day} ${o.title}'].join(', ');

  Future<EventOccurrence> on(int day) async =>
      (await occurrences()).firstWhere((o) => o.start.day == day);

  /// The occurrence as the editor sends it back, with changes.
  CalendarEvent edit(EventOccurrence o,
          {String? title, DateTime? start, String? calendarId, String? rrule}) =>
      o.event.copyWith(
        title: title,
        calendarId: calendarId,
        rrule: rrule,
        start: start ?? o.start,
        end: (start ?? o.start).add(o.end.difference(o.start)),
      );

  /// Mondays at 9:00, the 9th being renamed and the 16th deleted.
  Future<void> createGym() async {
    await events.create(CalendarEvent(
      id: 'gym',
      calendarId: 'local:default',
      title: 'Gym',
      start: DateTime(2026, 11, 2, 9),
      end: DateTime(2026, 11, 2, 10),
      rrule: 'FREQ=WEEKLY;BYDAY=MO',
    ));
    final second = await on(9);
    await events.update(
        original: second, edited: edit(second, title: 'Swimming'), scope: RecurrenceScope.thisEvent);
    await events.delete(await on(16), scope: RecurrenceScope.thisEvent);
  }

  test('a modified occurrence stays linked to its series', () async {
    await createGym();
    expect(await agenda(), '2 Gym, 9 Swimming, 23 Gym, 30 Gym');
    final link = (await repo.overridesOf('local:default', 'gym')).single;
    expect((link.recurrenceId, link.recurrenceIdIsDate), (DateTime(2026, 11, 9, 9), false));

    // Edited again, alone: still linked.
    final swimming = await on(9);
    await events.update(original: swimming, edited: edit(swimming, start: DateTime(2026, 11, 9, 14)));
    final moved = (await repo.overridesOf('local:default', 'gym')).single;
    expect((moved.id, moved.start, moved.recurrenceId),
        (link.id, DateTime(2026, 11, 9, 14), DateTime(2026, 11, 9, 9)));
  });

  test('"all" moves the modified occurrences with the series', () async {
    await createGym();
    final first = await on(2);
    await events.update(
        original: first, edited: edit(first, start: DateTime(2026, 11, 3, 10)), scope: RecurrenceScope.all);
    expect(await agenda(), '3 Gym, 10 Swimming, 24 Gym');
    expect((await on(10)).start, DateTime(2026, 11, 10, 10));
  });

  test('"this and following" splits the modified occurrences', () async {
    await createGym();
    var third = await on(23);
    await events.update(
        original: third, edited: edit(third, title: 'Dance'), scope: RecurrenceScope.thisAndFollowing);
    expect(await agenda(), '2 Gym, 9 Swimming, 23 Dance, 30 Dance');
    expect(await repo.overridesOf('local:default', 'gym'), hasLength(1));

    // From the start of the new series: it goes as a whole.
    third = await on(23);
    await events.update(
        original: third,
        edited: edit(third, start: DateTime(2026, 11, 24, 9)),
        scope: RecurrenceScope.thisAndFollowing);
    expect(await agenda(), '2 Gym, 9 Swimming, 24 Dance');

    // The first series is cut before its modified occurrence.
    await events.update(
        original: await on(24), edited: edit(await on(24), title: 'Dance 2'), scope: RecurrenceScope.all);
    await events.delete(await on(2), scope: RecurrenceScope.thisAndFollowing);
    expect(await agenda(), '24 Dance 2');
  });

  test('modified occurrences after the cut follow the new series', () async {
    await createGym();
    final fourth = await on(23);
    await events.update(
        original: fourth, edited: edit(fourth, title: 'Yoga'), scope: RecurrenceScope.thisEvent);
    final first = (await occurrences()).first;
    expect(first.event.id, 'gym');
    // The series now starts on the 9th: cut it on the 30th, then on the 23rd.
    final fifth = await on(30);
    await events.update(
        original: fifth,
        edited: edit(fifth, start: DateTime(2026, 11, 30, 11)),
        scope: RecurrenceScope.thisAndFollowing);
    final next = (await on(30)).event;
    expect(next.id, isNot('gym'));
    expect(await repo.overridesOf('local:default', next.id), isEmpty);
    expect(await repo.overridesOf('local:default', 'gym'), hasLength(2));
    expect(await agenda(), '2 Gym, 9 Swimming, 23 Yoga, 30 Gym');
  });

  test('deleting a series deletes its modified occurrences', () async {
    await createGym();
    await events.delete(await on(2), scope: RecurrenceScope.all);
    expect(await occurrences(), isEmpty);
  });

  test('deleting a modified occurrence deletes only that one', () async {
    await createGym();
    await events.delete(await on(9));
    expect(await agenda(), '2 Gym, 23 Gym, 30 Gym');
  });

  test('nothing is left in the database after the last occurrence', () async {
    await events.create(CalendarEvent(
      id: 'two',
      calendarId: 'local:default',
      title: 'Twice',
      start: DateTime(2026, 11, 2, 9),
      end: DateTime(2026, 11, 2, 10),
      rrule: 'FREQ=DAILY;COUNT=2',
    ));
    final second = await on(3);
    await events.update(
        original: second, edited: edit(second, title: 'Last'), scope: RecurrenceScope.thisEvent);
    await events.delete(await on(2), scope: RecurrenceScope.thisEvent);
    expect(await agenda(), '3 Last');
    await events.delete(await on(3));
    expect(await repo.getEvent('two'), isNull);
  });

  group('moving to another calendar of the device', () {
    Future<Set<String>> calendars() async =>
        {for (final o in await occurrences()) '${o.start.day} ${o.event.calendarId}'};

    test('all the series', () async {
      await createGym();
      final first = await on(2);
      await events.update(
          original: first, edited: edit(first, calendarId: 'local:sport'), scope: RecurrenceScope.all);
      expect(await agenda(), '2 Gym, 9 Swimming, 23 Gym, 30 Gym');
      expect(await calendars(), {for (final day in [2, 9, 23, 30]) '$day local:sport'});
      expect(await repo.overridesOf('local:sport', 'gym'), hasLength(1));
    });

    test('this and following', () async {
      await createGym();
      final swimming = await on(9), later = await on(23);
      await events.update(
          original: later,
          edited: edit(later, calendarId: 'local:sport'),
          scope: RecurrenceScope.thisAndFollowing);
      expect(await calendars(),
          {'2 local:default', '9 local:default', '23 local:sport', '30 local:sport'});
      expect((await on(9)).event.id, swimming.event.id);
    });

    test('one occurrence, which is then on its own', () async {
      await createGym();
      for (final day in [9, 23]) {
        final o = await on(day);
        await events.update(
            original: o, edited: edit(o, calendarId: 'local:sport'), scope: RecurrenceScope.thisEvent);
      }
      expect(await agenda(), '2 Gym, 9 Swimming, 23 Gym, 30 Gym');
      await events.delete(await on(2), scope: RecurrenceScope.all);
      expect(await agenda(), '9 Swimming, 23 Gym');
      expect((await on(23)).event.recurrenceId, isNull);
    });
  });

  group('moving to and from a server', () {
    late String work;

    setUp(() async {
      final source = await sync.addCalDavAccount(
          serverUrl: server.host, username: server.user, password: server.password);
      work = (await repo.getCalendars()).firstWhere((c) => c.sourceId == source.id).id;
    });

    test('a whole series takes its modified occurrences along', () async {
      await createGym();
      var first = await on(2);
      await events.update(
          original: first, edited: edit(first, calendarId: work), scope: RecurrenceScope.all);
      expect(await agenda(), '2 Gym, 9 Swimming, 23 Gym, 30 Gym');
      expect({for (final o in await occurrences()) o.event.calendarId}, {work});
      expect(server.contents('work').join(), allOf(contains('SUMMARY:Gym'), contains('SUMMARY:Swimming')));

      // One more occurrence is modified there, then all comes back.
      final last = await on(30);
      await events.update(
          original: last, edited: edit(last, title: 'Match'), scope: RecurrenceScope.thisEvent);
      first = await on(2);
      await events.update(
          original: first, edited: edit(first, calendarId: 'local:default'), scope: RecurrenceScope.all);
      expect(await agenda(), '2 Gym, 9 Swimming, 23 Gym, 30 Match');
      final series = (await on(2)).event;
      expect(series.calendarId, 'local:default');
      expect({for (final o in await repo.overridesOf('local:default', series.id)) o.title},
          {'Swimming', 'Match'});
      expect(server.contents('work'), isEmpty);
      await events.delete(await on(2), scope: RecurrenceScope.all);
      expect(await agenda(), '');
    });

    test('"this and following" takes the later modified occurrences along', () async {
      await createGym();
      final last = await on(30);
      await events.update(
          original: last, edited: edit(last, title: 'Match'), scope: RecurrenceScope.thisEvent);
      final later = await on(23);
      await events.update(
          original: later, edited: edit(later, calendarId: work), scope: RecurrenceScope.thisAndFollowing);
      expect(await agenda(), '2 Gym, 9 Swimming, 23 Gym, 30 Match');
      expect((await on(9)).event.calendarId, 'local:default');
      expect((await on(30)).event.calendarId, work);
    });
  });

  group('an event that starts to repeat', () {
    tearDown(useMachineTimeZone);

    DateTime paris(DateTime d) => DateTime.fromMillisecondsSinceEpoch(
        tz.TZDateTime(tz.getLocation('Europe/Paris'), d.year, d.month, d.day, d.hour, d.minute)
            .millisecondsSinceEpoch);

    test('keeps its local time when it was written in UTC', () async {
      tz.setLocalLocation(tz.getLocation('Europe/Paris'));
      // Another app wrote "Monday 7:00 UTC", 9:00 in Paris in summer time.
      final start = paris(DateTime(2026, 10, 12, 9));
      final single = CalendarEvent(
          id: 'utc', calendarId: 'local:default', title: 'Call', timeZone: 'UTC',
          start: start, end: start.add(const Duration(hours: 1)));
      await repo.upsertEvent(single);
      final range = DateRange(DateTime(2026, 10), DateTime(2026, 11, 5));
      final o = (await occurrences(range)).single;
      await events.update(original: o, edited: o.event.copyWith(rrule: 'FREQ=WEEKLY;BYDAY=MO'));
      expect([for (final o in await occurrences(range)) o.start],
          [for (final day in [12, 19, 26, 33]) paris(DateTime(2026, 10, day, 9))]);
    });

    test('starts on the first day of its rule', () async {
      await events.create(CalendarEvent(
        id: 'new',
        calendarId: 'local:default',
        title: 'Judo',
        start: DateTime(2026, 11, 2, 18), // Monday
        end: DateTime(2026, 11, 2, 19),
        rrule: 'FREQ=WEEKLY;BYDAY=WE,FR;COUNT=3',
      ));
      expect(await agenda(), '4 Judo, 6 Judo, 11 Judo');
    });
  });
}

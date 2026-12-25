import 'dart:ui' show Color;

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:timefix/data/calendar_repository.dart';
import 'package:timefix/data/db/sqlite_calendar_repository.dart';
import 'package:timefix/domain/models.dart';

void main() {
  setUpAll(sqfliteFfiInit);

  final now = DateTime(2026, 12, 24, 10);

  CalendarEvent event(String id, DateTime start,
          {String title = 'Standup', String? location, String? rrule, List<DateTime> rdates = const [], String? series, String calendar = 'c'}) =>
      CalendarEvent(
          id: id, calendarId: calendar, title: title, location: location, rrule: rrule, rdates: rdates,
          remoteId: id, recurringRemoteId: series,
          start: start, end: start.add(const Duration(minutes: 30)));

  for (final (name, open) in [
    ('memory', () async => InMemoryCalendarRepository() as CalendarRepository),
    ('sqlite', () => SqliteCalendarRepository.open(factory: databaseFactoryFfi, path: inMemoryDatabasePath)),
  ]) {
    group('search ($name)', () {
      late CalendarRepository repo;

      setUp(() async {
        repo = await open();
        await repo.upsertSource(
            const CalendarSource(id: 's', type: SourceType.local, name: 'Local'));
        for (final id in ['c', 'c2']) {
          await repo.upsertCalendar(
              CalendarInfo(id: id, sourceId: 's', name: id, color: const Color(0xFF039BE5)));
        }
      });
      tearDown(() async {
        if (repo case final SqliteCalendarRepository r) await r.close();
      });

      Future<List<String>> search(String query, {int limit = 200, Set<String> calendars = const {'c'}}) async =>
          [for (final e in await repo.searchEvents(query, calendars, limit: limit, now: now)) e.id];

      test('case and accents do not matter', () async {
        await repo.upsertEvent(event('1', now, title: 'École de musique'));
        await repo.upsertEvent(event('2', now, title: 'Dîner', location: 'Œuvre'));
        for (final query in ['école', 'ecole', 'ÉCOLE', ' musique ']) {
          expect(await search(query), ['1'], reason: query);
        }
        expect(await search('oeuvre'), ['2']);
        expect(await search('ecole', calendars: {'other'}), isEmpty);
        expect(await search('  '), isEmpty);
      });

      test('signs are searched for as they are', () async {
        await repo.upsertEvent(event('1', now, title: 'Remise 20%'));
        await repo.upsertEvent(event('2', now, title: r'a_b \ c'));
        expect(await search('%'), ['1']);
        expect(await search('_'), ['2']);
        expect(await search(r'\'), ['2']);
        expect(await search('a.b'), isEmpty);
      });

      test('the nearest events are kept, not the oldest ones', () async {
        for (var day = -300; day <= 300; day++) {
          await repo.upsertEvent(event('$day', DateTime(2026, 12, 24 + day, 12)));
        }
        expect(await search('standup', limit: 4), ['0', '-1', '1', '-2']);
        expect(await search('standup'), hasLength(200));
      });

      test('a series is found whatever its age', () async {
        await repo.upsertEvent(event('old', DateTime(1999, 3, 1), rrule: 'FREQ=WEEKLY'));
        await repo.upsertEvent(event('dates', DateTime(2001, 3, 1), rdates: [DateTime(2027, 3, 1)]));
        for (var day = 0; day < 10; day++) {
          await repo.upsertEvent(event('$day', DateTime(2026, 12, 25 + day, 12)));
        }
        expect(await search('standup', limit: 2), unorderedEquals(['old', 'dates', '0', '1']));
      });

      test('a Google series counts once, with its next instance', () async {
        for (var day = -300; day <= 300; day++) {
          await repo.upsertEvent(event('a$day', DateTime(2026, 12, 24 + day, 9), series: 'A'));
        }
        await repo.upsertEvent(event('b1', DateTime(2025, 1, 1), series: 'B'));
        await repo.upsertEvent(event('b2', DateTime(2025, 1, 2), series: 'B'));
        await repo.upsertEvent(event('other', DateTime(2025, 1, 3), series: 'B', calendar: 'c2'));
        expect(await search('standup', calendars: {'c', 'c2'}), ['a1', 'other', 'b2']);
      });
    });
  }
}

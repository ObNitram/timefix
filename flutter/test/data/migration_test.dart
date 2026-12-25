import 'dart:io';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:timefix/core/date_utils.dart';
import 'package:timefix/core/text.dart';
import 'package:timefix/data/calendar_repository.dart';
import 'package:timefix/data/db/sqlite_calendar_repository.dart';
import 'package:timefix/domain/models.dart';
import 'package:timefix/domain/occurrences.dart';

/// Schema of version 3 (the first released one), as created on a device.
Future<void> _createV3(Database db) async {
  await db.execute(
      'CREATE TABLE sources (id TEXT PRIMARY KEY, type TEXT NOT NULL, name TEXT NOT NULL, url TEXT, account_email TEXT, last_synced_at INTEGER, last_error TEXT, username TEXT)');
  await db.execute(
      'CREATE TABLE calendars (id TEXT PRIMARY KEY, source_id TEXT NOT NULL REFERENCES sources(id) ON DELETE CASCADE, remote_id TEXT, name TEXT NOT NULL, color INTEGER NOT NULL, visible INTEGER NOT NULL DEFAULT 1, read_only INTEGER NOT NULL DEFAULT 0, sort_order INTEGER NOT NULL DEFAULT 0, sync_token TEXT)');
  await db.execute(
      'CREATE TABLE events (id TEXT PRIMARY KEY, calendar_id TEXT NOT NULL REFERENCES calendars(id) ON DELETE CASCADE, remote_id TEXT, recurring_remote_id TEXT, title TEXT NOT NULL, description TEXT, location TEXT, start_ms INTEGER NOT NULL, end_ms INTEGER NOT NULL, all_day INTEGER NOT NULL DEFAULT 0, time_zone TEXT, rrule TEXT, exdates TEXT, color INTEGER, updated_at INTEGER, href TEXT, etag TEXT, recurrence_id INTEGER, reminders TEXT, extra_alarms TEXT)');
  await db.execute('CREATE INDEX idx_events_calendar ON events(calendar_id)');
  await db.execute('CREATE INDEX idx_events_start ON events(start_ms)');
  await db.execute('CREATE INDEX idx_events_end ON events(end_ms)');
  await db.execute('CREATE INDEX idx_events_href ON events(href)');
  await db.execute('CREATE TABLE local_reminders (event_id TEXT PRIMARY KEY, reminders TEXT NOT NULL)');
}

void main() {
  sqfliteFfiInit();
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('timefix_db'));
  tearDown(() => dir.deleteSync(recursive: true));

  test('a version 3 database is upgraded and keeps its data', () async {
    final path = p.join(dir.path, 'v3.db');
    final old = await databaseFactoryFfi.openDatabase(path,
        options: OpenDatabaseOptions(version: 3, onCreate: (db, _) => _createV3(db)));
    await old.insert('sources', {'id': 's', 'type': 'caldav', 'name': 'S'});
    await old.insert('calendars',
        {'id': 'c', 'source_id': 's', 'name': 'C', 'color': 0xFF112233, 'sync_token': 't1'});
    await old.insert('events', {
      'id': 'e',
      'calendar_id': 'c',
      'title': 'École',
      'start_ms': DateTime(2026, 11, 2, 9).millisecondsSinceEpoch,
      'end_ms': DateTime(2026, 11, 2, 10).millisecondsSinceEpoch,
    });
    await old.close();

    final repo = await SqliteCalendarRepository.open(factory: databaseFactoryFfi, path: path);
    addTearDown(repo.close);
    final cal = (await repo.getCalendars()).single;
    expect(cal.color, const Color(0xFF112233), reason: 'the color chosen on the device is kept');
    expect(cal.syncToken, isNull, reason: 'CalDAV data must be downloaded again');
    final event = (await repo.getEvent('e'))!;
    expect(event.title, 'École');
    expect(event.start, DateTime(2026, 11, 2, 9));
    expect(event.rdates, isEmpty);
    expect(event.attendees, isEmpty);
  });

  for (final upgraded in [true, false]) {
    test('the events of a resource are found with an index (${upgraded ? 'upgraded' : 'new'} database)', () async {
      final path = p.join(dir.path, 'index.db');
      if (upgraded) {
        final old = await databaseFactoryFfi.openDatabase(path,
            options: OpenDatabaseOptions(version: 3, onCreate: (db, _) => _createV3(db)));
        await old.close();
      }
      await (await SqliteCalendarRepository.open(factory: databaseFactoryFfi, path: path)).close();
      final db = await databaseFactoryFfi.openDatabase(path);
      addTearDown(db.close);
      final plan = await db.rawQuery(
          "EXPLAIN QUERY PLAN SELECT * FROM events WHERE calendar_id = 'c' AND href = 'h' ORDER BY id");
      expect(plan.map((r) => r['detail']).join(), contains('(calendar_id=? AND href=?)'));
    });
  }

  // Version 4 was never released, but some builds of it are installed: with the
  // column or without it.
  for (final complete in [true, false]) {
    test('a version 4 database ${complete ? 'that is complete' : 'without the latest column'} is upgraded', () async {
      final path = p.join(dir.path, 'v4.db');
      final first = await SqliteCalendarRepository.open(factory: databaseFactoryFfi, path: path);
      await first.upsertSource(const CalendarSource(id: 's', type: SourceType.caldav, name: 'S'));
      await first.upsertCalendar(
          const CalendarInfo(id: 'c', sourceId: 's', name: 'C', color: Color(0xFF010203), syncToken: 't1'));
      await first.close();
      final old = await databaseFactoryFfi.openDatabase(path);
      if (!complete) {
        await old.execute('ALTER TABLE calendars DROP COLUMN sent_since_sync');
        await old.execute('DROP INDEX idx_events_resource');
        await old.execute('CREATE INDEX idx_events_href ON events(href)');
      }
      await old.setVersion(4);
      await old.close();

      final repo = await SqliteCalendarRepository.open(factory: databaseFactoryFfi, path: path);
      addTearDown(repo.close);
      const markers = (ctag: 't2', syncToken: 'x', sent: {'a.ics'});
      final read = await repo.resourceTransaction((txn) async {
        await txn.setMarkers('c', markers);
        return txn.markers('c');
      });
      expect([read!.ctag, read.syncToken, read.sent], ['t2', 'x', {'a.ics'}]);
      final db = await databaseFactoryFfi.openDatabase(path, options: OpenDatabaseOptions(singleInstance: false));
      addTearDown(db.close);
      final indexes = (await db.rawQuery('PRAGMA index_list(events)')).map((r) => r['name']);
      expect(indexes, contains('idx_events_resource'));
      expect(indexes, isNot(contains('idx_events_href')));
    });
  }

  test('new event fields survive a round trip', () async {
    final repo = await SqliteCalendarRepository.open(
        factory: databaseFactoryFfi, path: p.join(dir.path, 'new.db'));
    addTearDown(repo.close);
    await repo.upsertSource(const CalendarSource(id: 's', type: SourceType.local, name: 'S'));
    await repo.upsertCalendar(const CalendarInfo(
        id: 'c', sourceId: 's', name: 'C', color: Color(0xFF010203), remoteColor: Color(0xFF040506)));
    expect((await repo.getCalendar('c'))!.remoteColor, const Color(0xFF040506));

    // An all-day occurrence of a timed series.
    final override = CalendarEvent(
      id: 'o',
      calendarId: 'c',
      title: 'O',
      remoteId: 'uid',
      start: DateTime(2026, 11, 3),
      end: DateTime(2026, 11, 4),
      allDay: true,
      recurrenceId: DateTime(2026, 11, 2, 9, 30),
      recurrenceIdIsDate: false,
      attendees: const [EventAttendee(email: 'a@b.c', name: 'A', status: AttendeeStatus.declined, isSelf: true)],
      selfResponse: AttendeeStatus.declined,
    );
    final series = CalendarEvent(
      id: 'm',
      calendarId: 'c',
      title: 'M',
      remoteId: 'uid',
      start: DateTime(2026, 10, 5, 9, 30),
      end: DateTime(2026, 10, 5, 10),
      rdates: [DateTime(2026, 11, 5, 9, 30)],
    );
    await repo.applyEventChanges(upsert: [series, override]);
    final read = (await repo.overridesOf('c', 'uid')).single;
    expect(read.recurrenceId, DateTime(2026, 11, 2, 9, 30));
    expect(read.recurrenceIdIsDate, isFalse);
    expect(read.attendees, override.attendees);
    expect(read.isDeclined, isTrue);
    final range = DateRange(DateTime(2026, 11, 5), DateTime(2026, 11, 6));
    final inRange = await repo.eventsForRange(range, {'c'});
    expect(inRange.map((e) => e.id), contains('m'), reason: 'RDATE makes a series');
    expect(inRange.firstWhere((e) => e.id == 'm').rdates, series.rdates);
  });

  for (final (name, open) in <(String, Future<CalendarRepository> Function(String))>[
    ('sqlite', (path) => SqliteCalendarRepository.open(factory: databaseFactoryFfi, path: path)),
    ('memory', (_) async => InMemoryCalendarRepository()),
  ]) {
    test('$name: a date added before the start of an event is found', () async {
      final repo = await open(p.join(dir.path, 'rdate.db'));
      if (repo is SqliteCalendarRepository) addTearDown(repo.close);
      await repo.upsertSource(const CalendarSource(id: 's', type: SourceType.local, name: 'S'));
      await repo.upsertCalendar(
          const CalendarInfo(id: 'c', sourceId: 's', name: 'C', color: Color(0xFF010203)));
      await repo.upsertEvent(CalendarEvent(
          id: 'e',
          calendarId: 'c',
          title: 'E',
          start: DateTime(2027, 2, 10, 9),
          end: DateTime(2027, 2, 10, 10),
          rdates: [DateTime(2027, 2, 1, 9)]));
      final range = DateRange(DateTime(2027, 2), DateTime(2027, 2, 2));
      final cals = {for (final c in await repo.getCalendars()) c.id: c};
      final shown = expandEvents(await repo.eventsForRange(range, {'c'}), cals, range);
      expect(shown.map((o) => o.start), [DateTime(2027, 2, 1, 9)]);
    });

    test('$name: a partial download keeps the events outside of its range', () async {
      final repo = await open(p.join(dir.path, 'partial.db'));
      if (repo is SqliteCalendarRepository) addTearDown(repo.close);
      await repo.upsertSource(const CalendarSource(id: 's', type: SourceType.google, name: 'S'));
      await repo.upsertCalendar(
          const CalendarInfo(id: 'c', sourceId: 's', name: 'C', color: Color(0xFF010203)));
      CalendarEvent at(String id, DateTime d) => CalendarEvent(
          id: id, calendarId: 'c', title: id, start: d, end: d.add(const Duration(hours: 1)));
      await repo.applyEventChanges(
          upsert: [at('old', DateTime(2020)), at('gone', DateTime(2026, 6)), at('far', DateTime(2035))]);
      await repo.replaceEvents('c', [at('new', DateTime(2026, 7))],
          within: DateRange(DateTime(2026), DateTime(2027)));
      final all = await repo.eventsForRange(DateRange(DateTime(2000), DateTime(2050)), {'c'});
      expect(all.map((e) => e.id).toSet(), {'old', 'new', 'far'});
    });
  }

  test('search text ignores case and accents', () {
    expect(foldForSearch('ÉCOLE d’Œuvre'), "ecole d'oeuvre");
    expect(foldForSearch('E\u0301cole'), 'ecole', reason: 'decomposed accents');
  });
}

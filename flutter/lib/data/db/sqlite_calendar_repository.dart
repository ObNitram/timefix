import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:ui' show Color;

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common/sqflite_dev.dart';

import '../../core/date_utils.dart';
import '../../core/text.dart';
import '../../domain/models.dart';
import '../../domain/reminders.dart';
import '../../domain/search_results.dart';
import '../caldav/resource_store.dart';
import '../calendar_repository.dart';

/// SQLite implementation of [CalendarRepository].
///
/// Storage conventions: timed instants are stored as UTC epoch milliseconds;
/// all-day dates as the epoch milliseconds of that date at 00:00 UTC, so they
/// do not move when the device time zone changes.
class SqliteCalendarRepository implements CalendarRepository {
  SqliteCalendarRepository(this._db);

  final Database _db;

  static const _version = 5;

  /// [shared]: false opens a connection of its own, which can be closed while
  /// another isolate of the app keeps using the database.
  static Future<SqliteCalendarRepository> open({
    DatabaseFactory? factory,
    String? path,
    bool shared = true,
  }) async {
    final f = factory ?? databaseFactory;
    if (factory == null && Platform.isAndroid) await _useThreads(f);
    final dbPath = path ?? p.join(await f.getDatabasesPath(), 'timefix.db');
    final options = OpenDatabaseOptions(
      version: _version,
      singleInstance: shared,
      onConfigure: (db) async {
        await db.execute('PRAGMA foreign_keys = ON');
        // Saving a large calendar can take longer than the 2.5 s of Android.
        await db.rawQuery('PRAGMA busy_timeout = 10000');
      },
      onCreate: (db, version) async {
        await _createSchema(db);
        await _migrateToV2(db);
        await _migrateToV3(db);
        await _migrateToV4(db);
        await _migrateToV5(db);
      },
      onUpgrade: (db, from, to) async {
        if (from < 2) await _migrateToV2(db);
        if (from < 3) await _migrateToV3(db);
        if (from < 4) await _migrateToV4(db);
        if (from < 5) await _migrateToV5(db);
      },
    );
    for (var tries = 1;; tries++) {
      try {
        return SqliteCalendarRepository(await f.openDatabase(dbPath, options: options));
      } on DatabaseException catch (e) {
        // Another connection is saving: busy_timeout is not set yet.
        if (tries == 6 || (e.getResultCode() ?? 0) & 0xff != _busy) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
    }
  }

  /// SQLITE_BUSY.
  static const _busy = 5;

  /// By default, sqflite uses a single thread for all the connections of the
  /// process on Android. While the app or a background task saves changes, a
  /// read of the other one then blocks the thread that would end the
  /// transaction it waits for: both stop for two minutes. Three: one for the
  /// app, one for a background task and one for a task that is ending.
  ///
  /// Always the same number: changing it drops the operations in progress.
  static Future<void> _useThreads(DatabaseFactory factory) =>
      // Marked as deprecated to be noticed only, it has no replacement.
      // ignore: deprecated_member_use
      factory.setOptions(SqfliteOptions()..androidThreadCount = 3);

  static Future<void> _createSchema(Database db) async {
    final batch = db.batch();
    batch.execute('''
      CREATE TABLE sources (
        id TEXT PRIMARY KEY,
        type TEXT NOT NULL,
        name TEXT NOT NULL,
        url TEXT,
        account_email TEXT,
        last_synced_at INTEGER,
        last_error TEXT
      )''');
    batch.execute('''
      CREATE TABLE calendars (
        id TEXT PRIMARY KEY,
        source_id TEXT NOT NULL REFERENCES sources(id) ON DELETE CASCADE,
        remote_id TEXT,
        name TEXT NOT NULL,
        color INTEGER NOT NULL,
        visible INTEGER NOT NULL DEFAULT 1,
        read_only INTEGER NOT NULL DEFAULT 0,
        sort_order INTEGER NOT NULL DEFAULT 0
      )''');
    batch.execute('''
      CREATE TABLE events (
        id TEXT PRIMARY KEY,
        calendar_id TEXT NOT NULL REFERENCES calendars(id) ON DELETE CASCADE,
        remote_id TEXT,
        recurring_remote_id TEXT,
        title TEXT NOT NULL,
        description TEXT,
        location TEXT,
        start_ms INTEGER NOT NULL,
        end_ms INTEGER NOT NULL,
        all_day INTEGER NOT NULL DEFAULT 0,
        time_zone TEXT,
        rrule TEXT,
        exdates TEXT,
        color INTEGER,
        updated_at INTEGER
      )''');
    batch.execute('CREATE INDEX idx_events_calendar ON events(calendar_id)');
    batch.execute('CREATE INDEX idx_events_start ON events(start_ms)');
    batch.execute('CREATE INDEX idx_events_end ON events(end_ms)');
    await batch.commit(noResult: true);
  }

  /// v2: CalDAV support.
  static Future<void> _migrateToV2(Database db) async {
    final batch = db.batch();
    batch.execute('ALTER TABLE sources ADD COLUMN username TEXT');
    batch.execute('ALTER TABLE calendars ADD COLUMN sync_token TEXT');
    batch.execute('ALTER TABLE events ADD COLUMN href TEXT');
    batch.execute('ALTER TABLE events ADD COLUMN etag TEXT');
    batch.execute('ALTER TABLE events ADD COLUMN recurrence_id INTEGER');
    batch.execute('CREATE INDEX idx_events_href ON events(href)');
    await batch.commit(noResult: true);
  }

  /// v3: reminders.
  static Future<void> _migrateToV3(Database db) async {
    final batch = db.batch();
    batch.execute('ALTER TABLE events ADD COLUMN reminders TEXT');
    batch.execute('ALTER TABLE events ADD COLUMN extra_alarms TEXT');
    // CalDAV events were stored without their VALARMs: download them again.
    batch.execute(
        "UPDATE calendars SET sync_token = NULL WHERE source_id IN (SELECT id FROM sources WHERE type = 'caldav')");
    // Reminders kept on this device only (read-only calendars, Google
    // full-screen / alarm reminders). Not tied to the events table because
    // synchronisation replaces event rows.
    batch.execute('''
      CREATE TABLE local_reminders (
        event_id TEXT PRIMARY KEY,
        reminders TEXT NOT NULL
      )''');
    await batch.commit(noResult: true);
  }

  /// v4: type of RECURRENCE-ID, RDATE, guests, color seen on the server,
  /// search without accents, text of the CalDAV resources and changes made
  /// offline.
  static Future<void> _migrateToV4(Database db) async {
    final batch = db.batch();
    batch.execute('ALTER TABLE calendars ADD COLUMN remote_color INTEGER');
    batch.execute('ALTER TABLE events ADD COLUMN recurrence_id_is_date INTEGER');
    batch.execute('ALTER TABLE events ADD COLUMN rdates TEXT');
    batch.execute('ALTER TABLE events ADD COLUMN attendees TEXT');
    batch.execute('ALTER TABLE events ADD COLUMN self_response TEXT');
    // Title, location and description in lower case without accents.
    batch.execute('ALTER TABLE events ADD COLUMN search_text TEXT');
    batch.execute('CREATE INDEX idx_events_remote ON events(calendar_id, remote_id)');
    batch.execute('ALTER TABLE calendars ADD COLUMN collection_token TEXT');
    // One event row per modified occurrence, but a single text for the series:
    // it has its own table.
    batch.execute('''
      CREATE TABLE caldav_resources (
        calendar_id TEXT NOT NULL REFERENCES calendars(id) ON DELETE CASCADE,
        href TEXT NOT NULL,
        version TEXT,
        sent_as TEXT,
        ics TEXT NOT NULL,
        PRIMARY KEY (calendar_id, href)
      )''');
    batch.execute('''
      CREATE TABLE pending_changes (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        calendar_id TEXT NOT NULL REFERENCES calendars(id) ON DELETE CASCADE,
        href TEXT NOT NULL,
        deleted INTEGER NOT NULL,
        is_new INTEGER NOT NULL,
        base_etag TEXT,
        sent TEXT,
        created_with TEXT,
        title TEXT NOT NULL,
        start TEXT,
        conflict INTEGER NOT NULL,
        theirs_deleted INTEGER NOT NULL,
        theirs TEXT,
        theirs_etag TEXT,
        UNIQUE (calendar_id, href)
      )''');
    // The new columns are filled from the CalDAV data: download it again.
    batch.execute(
        "UPDATE calendars SET sync_token = NULL WHERE source_id IN (SELECT id FROM sources WHERE type = 'caldav')");
    await batch.commit(noResult: true);

    final rows = await db.query('events', columns: ['id', 'title', 'location', 'description']);
    final update = db.batch();
    for (final r in rows) {
      update.update(
          'events',
          {
            'search_text': searchText(
                r['title'] as String?, r['location'] as String?, r['description'] as String?),
          },
          where: 'id = ?',
          whereArgs: [r['id']]);
    }
    await update.commit(noResult: true);
  }

  /// v5: what was sent since the last synchronisation. Some development builds
  /// already have it in version 4.
  static Future<void> _migrateToV5(Database db) async {
    final columns = await db.rawQuery('PRAGMA table_info(calendars)');
    if (columns.every((c) => c['name'] != 'sent_since_sync')) {
      await db.execute('ALTER TABLE calendars ADD COLUMN sent_since_sync TEXT');
    }
    // With an index on `href` alone, SQLite prefers idx_events_remote and reads
    // the whole calendar for each resource.
    await db.execute('DROP INDEX IF EXISTS idx_events_href');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_events_resource ON events(calendar_id, href)');
  }

  Future<void> close() => _db.close();

  // ---------------------------------------------------------------------------
  // Sources
  // ---------------------------------------------------------------------------

  @override
  Future<List<CalendarSource>> getSources() async {
    final rows = await _db.query('sources', orderBy: 'rowid');
    return rows.map(_sourceFromRow).toList();
  }

  @override
  Future<CalendarSource?> getSource(String id) async {
    final rows = await _db.query('sources', where: 'id = ?', whereArgs: [id]);
    return rows.isEmpty ? null : _sourceFromRow(rows.first);
  }

  /// Updates the row, or inserts it when missing. `INSERT OR REPLACE` must not
  /// be used for parent tables: it deletes the row first, which cascades to
  /// the children (calendars / events).
  Future<void> _upsert(String table, Map<String, Object?> values) =>
      _db.transaction((txn) async {
        final updated = await txn.update(table, values,
            where: 'id = ?', whereArgs: [values['id']]);
        if (updated == 0) await txn.insert(table, values);
      });

  @override
  Future<void> upsertSource(CalendarSource s) => _upsert(
        'sources',
        {
          'id': s.id,
          'type': s.type.name,
          'name': s.name,
          'url': s.url,
          'account_email': s.accountEmail,
          'username': s.username,
          'last_synced_at': s.lastSyncedAt?.millisecondsSinceEpoch,
          'last_error': s.lastError,
        },
      );

  @override
  Future<void> recordSync(String sourceId, {DateTime? at, String? error}) => _db.update(
      'sources',
      error == null
          ? {'last_synced_at': at?.millisecondsSinceEpoch, 'last_error': null}
          : {'last_error': error},
      where: 'id = ?',
      whereArgs: [sourceId]);

  @override
  Future<void> deleteSource(String id) =>
      _db.delete('sources', where: 'id = ?', whereArgs: [id]);

  CalendarSource _sourceFromRow(Map<String, Object?> r) => CalendarSource(
        id: r['id'] as String,
        type: SourceType.fromName(r['type'] as String),
        name: r['name'] as String,
        url: r['url'] as String?,
        accountEmail: r['account_email'] as String?,
        username: r['username'] as String?,
        lastSyncedAt: r['last_synced_at'] == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(r['last_synced_at'] as int),
        lastError: r['last_error'] as String?,
      );

  // ---------------------------------------------------------------------------
  // Calendars
  // ---------------------------------------------------------------------------

  @override
  Future<List<CalendarInfo>> getCalendars() async {
    final rows = await _db.query('calendars', orderBy: 'sort_order, name');
    return rows.map(_calendarFromRow).toList();
  }

  @override
  Future<CalendarInfo?> getCalendar(String id) async {
    final rows = await _db.query('calendars', where: 'id = ?', whereArgs: [id]);
    return rows.isEmpty ? null : _calendarFromRow(rows.first);
  }

  @override
  Future<void> upsertCalendar(CalendarInfo c) => _upsert('calendars', _calendarToRow(c));

  Map<String, Object?> _calendarToRow(CalendarInfo c) => {
        'id': c.id,
        'source_id': c.sourceId,
        'remote_id': c.remoteId,
        'name': c.name,
        'color': c.color.toARGB32(),
        'remote_color': c.remoteColor?.toARGB32(),
        'visible': c.visible ? 1 : 0,
        'read_only': c.readOnly ? 1 : 0,
        'sort_order': c.sortOrder,
        'sync_token': c.syncToken,
      };

  @override
  Future<CalendarInfo?> saveServerCalendar(CalendarInfo calendar) => _db.transaction((txn) async {
        final rows = await txn.query('calendars', where: 'id = ?', whereArgs: [calendar.id]);
        if (rows.isEmpty) {
          final sources =
              await txn.query('sources', columns: ['id'], where: 'id = ?', whereArgs: [calendar.sourceId]);
          if (sources.isEmpty) return null;
          await txn.insert('calendars', _calendarToRow(calendar));
          return calendar;
        }
        final merged = mergeServerCalendar(_calendarFromRow(rows.first), calendar);
        await txn.update('calendars', _calendarToRow(merged), where: 'id = ?', whereArgs: [merged.id]);
        return merged;
      });

  @override
  Future<void> deleteCalendar(String id) =>
      _db.delete('calendars', where: 'id = ?', whereArgs: [id]);

  CalendarInfo _calendarFromRow(Map<String, Object?> r) => CalendarInfo(
        id: r['id'] as String,
        sourceId: r['source_id'] as String,
        remoteId: r['remote_id'] as String?,
        name: r['name'] as String,
        color: Color(r['color'] as int),
        remoteColor: r['remote_color'] == null ? null : Color(r['remote_color'] as int),
        visible: (r['visible'] as int) == 1,
        readOnly: (r['read_only'] as int) == 1,
        sortOrder: r['sort_order'] as int,
        syncToken: r['sync_token'] as String?,
      );

  // ---------------------------------------------------------------------------
  // Events
  // ---------------------------------------------------------------------------

  @override
  Future<List<CalendarEvent>> eventsForRange(
      DateRange range, Set<String> calendarIds) async {
    if (calendarIds.isEmpty) return const [];
    // One day of slack on each side covers all-day events stored in UTC.
    final from = addDays(range.start, -1).millisecondsSinceEpoch;
    final to = addDays(range.end, 1).millisecondsSinceEpoch;
    final placeholders = List.filled(calendarIds.length, '?').join(',');
    // Added dates (RDATE) can be before the start as well as after it.
    final rows = await _db.rawQuery('''
      SELECT * FROM events
      WHERE calendar_id IN ($placeholders)
        AND (rdates IS NOT NULL OR (start_ms < ? AND (rrule IS NOT NULL OR end_ms >= ?)))
    ''', [...calendarIds, to, from]);
    return rows.map(_eventFromRow).toList();
  }

  @override
  Future<CalendarEvent?> getEvent(String id) async {
    final rows = await _db.query('events', where: 'id = ?', whereArgs: [id]);
    return rows.isEmpty ? null : _eventFromRow(rows.first);
  }

  @override
  Future<void> upsertEvent(CalendarEvent e) => _db.insert('events', _eventToRow(e),
      conflictAlgorithm: ConflictAlgorithm.replace);

  @override
  Future<void> deleteEvent(String id) =>
      _db.delete('events', where: 'id = ?', whereArgs: [id]);

  @override
  Future<void> applyEventChanges(
          {List<CalendarEvent> upsert = const [], Iterable<String> deleteIds = const []}) =>
      _db.transaction((txn) async {
        final batch = txn.batch();
        for (final id in deleteIds) {
          batch.delete('events', where: 'id = ?', whereArgs: [id]);
        }
        for (final e in upsert) {
          batch.insert('events', _eventToRow(e), conflictAlgorithm: ConflictAlgorithm.replace);
        }
        await batch.commit(noResult: true);
      });

  @override
  Future<List<CalendarEvent>> overridesOf(String calendarId, String seriesId) async {
    final rows = await _db.query('events',
        where: 'calendar_id = ? AND remote_id = ? AND recurrence_id IS NOT NULL',
        whereArgs: [calendarId, seriesId]);
    return rows.map(_eventFromRow).toList();
  }

  @override
  Future<void> replaceEvents(String calendarId, List<CalendarEvent> events, {DateRange? within}) =>
      _db.transaction((txn) async {
        if (within == null) {
          await txn.delete('events', where: 'calendar_id = ?', whereArgs: [calendarId]);
          await txn.delete('caldav_resources', where: 'calendar_id = ?', whereArgs: [calendarId]);
        } else {
          await txn.delete('events',
              where: 'calendar_id = ? AND start_ms < ? AND end_ms > ?',
              whereArgs: [
                calendarId,
                within.end.millisecondsSinceEpoch,
                within.start.millisecondsSinceEpoch,
              ]);
        }
        final batch = txn.batch();
        for (final e in events) {
          batch.insert('events', _eventToRow(e),
              conflictAlgorithm: ConflictAlgorithm.replace);
        }
        await batch.commit(noResult: true);
      });

  @override
  Future<Map<String, List<Reminder>>> localReminders([Set<String>? eventIds]) async {
    final rows = await _db.query('local_reminders');
    return {
      for (final r in rows)
        if (eventIds == null || eventIds.contains(r['event_id']))
          r['event_id'] as String: Reminder.decodeList(r['reminders'] as String),
    };
  }

  @override
  Future<void> setLocalReminders(String key, List<Reminder> reminders, {bool keepEmpty = false}) async {
    if (reminders.isEmpty && !keepEmpty) {
      await _db.delete('local_reminders', where: 'event_id = ?', whereArgs: [key]);
    } else {
      await _db.insert('local_reminders',
          {'event_id': key, 'reminders': Reminder.encodeList(reminders)},
          conflictAlgorithm: ConflictAlgorithm.replace);
    }
  }

  @override
  Future<List<CalendarEvent>> eventsByHref(String calendarId, String href) async {
    final rows = await _db.query('events',
        where: 'calendar_id = ? AND href = ?', whereArgs: [calendarId, href]);
    return rows.map(_eventFromRow).toList();
  }

  @override
  Future<T> resourceTransaction<T>(Future<T> Function(ResourceTransaction txn) action) =>
      _db.transaction((txn) => action(_SqliteResourceTransaction(this, txn)));

  @override
  Future<List<PendingChange>> pendingChanges() => _SqliteResourceTransaction.readPending(_db);

  @override
  Future<Set<String>> pendingEventIds() async => {
        for (final r in await _db.rawQuery('''
          SELECT e.id FROM pending_changes p
          JOIN events e ON e.href = p.href AND e.calendar_id = p.calendar_id'''))
          r['id'] as String,
      };

  @override
  Future<List<String>> seriesMemberIds(String calendarId, {String? recurringRemoteId, String? uid}) async {
    if (recurringRemoteId == null && uid == null) return const [];
    final rows = await _db.query('events',
        columns: ['id'],
        where: 'calendar_id = ? AND (recurring_remote_id = ? OR (remote_id = ? AND recurrence_id IS NOT NULL))',
        // SQLite arguments cannot be null, and no event has an empty id.
        whereArgs: [calendarId, recurringRemoteId ?? '', uid ?? '']);
    return [for (final r in rows) r['id'] as String];
  }

  @override
  Future<List<CalendarEvent>> searchEvents(String query, Set<String> calendarIds,
      {int limit = 200, DateTime? now}) async {
    final q = foldForSearch(query.trim());
    if (calendarIds.isEmpty || q.isEmpty) return const [];
    final time = now ?? DateTime.now();
    final like = '%${q.replaceAllMapped(RegExp(r'[\\%_]'), (m) => '\\${m[0]}')}%';
    final found = "calendar_id IN (${List.filled(calendarIds.length, '?').join(',')})"
        r" AND search_text LIKE ? ESCAPE '\'";
    const series = '(rrule IS NOT NULL OR rdates IS NOT NULL)';
    // One row for each Google series: SQLite takes the other columns from the
    // row that has the minimum or the maximum.
    const bySeries = "COALESCE(calendar_id || '|' || recurring_remote_id, id)";
    final ms = time.millisecondsSinceEpoch;
    final rows = [
      ...await _db.rawQuery('SELECT * FROM events WHERE $found AND $series', [...calendarIds, like]),
      ...await _db.rawQuery(
          'SELECT *, MIN(start_ms) FROM events WHERE $found AND NOT $series AND end_ms > ? '
          'GROUP BY $bySeries ORDER BY start_ms LIMIT ?',
          [...calendarIds, like, ms, limit]),
      ...await _db.rawQuery(
          'SELECT *, MAX(start_ms) FROM events WHERE $found AND NOT $series AND end_ms <= ? '
          'GROUP BY $bySeries ORDER BY start_ms DESC LIMIT ?',
          [...calendarIds, like, ms, limit]),
    ];
    return nearestResults(rows.map(_eventFromRow), time, limit);
  }

  static int _encodeDate(DateTime d, bool allDay) => allDay
      ? DateTime.utc(d.year, d.month, d.day).millisecondsSinceEpoch
      : d.toUtc().millisecondsSinceEpoch;

  static DateTime _decodeDate(int ms, bool allDay) {
    if (!allDay) return DateTime.fromMillisecondsSinceEpoch(ms);
    final u = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
    return DateTime(u.year, u.month, u.day);
  }

  Map<String, Object?> _eventToRow(CalendarEvent e) => {
        'id': e.id,
        'calendar_id': e.calendarId,
        'remote_id': e.remoteId,
        'recurring_remote_id': e.recurringRemoteId,
        'title': e.title,
        'description': e.description,
        'location': e.location,
        'start_ms': _encodeDate(e.start, e.allDay),
        'end_ms': _encodeDate(e.end, e.allDay),
        'all_day': e.allDay ? 1 : 0,
        'time_zone': e.timeZone,
        'rrule': (e.rrule?.isEmpty ?? true) ? null : e.rrule,
        'exdates': e.exdates.isEmpty
            ? null
            : jsonEncode([for (final d in e.exdates) _encodeDate(d, e.allDay)]),
        'rdates': e.rdates.isEmpty
            ? null
            : jsonEncode([for (final d in e.rdates) _encodeDate(d, e.allDay)]),
        'color': e.color?.toARGB32(),
        'href': e.href,
        'etag': e.etag,
        'recurrence_id':
            e.recurrenceId == null ? null : _encodeDate(e.recurrenceId!, e.recurrenceIdAllDay),
        'recurrence_id_is_date':
            e.recurrenceId == null || e.recurrenceIdIsDate == null ? null : (e.recurrenceIdIsDate! ? 1 : 0),
        'reminders': e.reminders.isEmpty ? null : Reminder.encodeList(e.reminders),
        'extra_alarms': e.extraAlarms.isEmpty ? null : jsonEncode(e.extraAlarms),
        'attendees': e.attendees.isEmpty
            ? null
            : jsonEncode([for (final a in e.attendees) a.toJson()]),
        'self_response': e.selfResponse?.name,
        'search_text': searchText(e.title, e.location, e.description),
        'updated_at': e.updatedAt?.millisecondsSinceEpoch,
      };

  CalendarEvent _eventFromRow(Map<String, Object?> r) {
    final allDay = (r['all_day'] as int) == 1;
    final recurrenceIdIsDate =
        r['recurrence_id_is_date'] == null ? null : (r['recurrence_id_is_date'] as int) == 1;
    List<DateTime> dates(String column) => [
          if (r[column] != null)
            for (final v in (jsonDecode(r[column] as String) as List).cast<int>()) _decodeDate(v, allDay)
        ];
    return CalendarEvent(
      id: r['id'] as String,
      calendarId: r['calendar_id'] as String,
      remoteId: r['remote_id'] as String?,
      recurringRemoteId: r['recurring_remote_id'] as String?,
      title: r['title'] as String,
      description: r['description'] as String?,
      location: r['location'] as String?,
      start: _decodeDate(r['start_ms'] as int, allDay),
      end: _decodeDate(r['end_ms'] as int, allDay),
      allDay: allDay,
      timeZone: r['time_zone'] as String?,
      rrule: r['rrule'] as String?,
      exdates: dates('exdates'),
      rdates: dates('rdates'),
      color: r['color'] == null ? null : Color(r['color'] as int),
      href: r['href'] as String?,
      etag: r['etag'] as String?,
      recurrenceId: r['recurrence_id'] == null
          ? null
          : _decodeDate(r['recurrence_id'] as int, recurrenceIdIsDate ?? allDay),
      recurrenceIdIsDate: recurrenceIdIsDate,
      reminders: Reminder.decodeList(r['reminders'] as String?),
      extraAlarms: r['extra_alarms'] == null
          ? const []
          : (jsonDecode(r['extra_alarms'] as String) as List).cast<String>(),
      attendees: [
        if (r['attendees'] != null)
          for (final a in jsonDecode(r['attendees'] as String) as List)
            EventAttendee.fromJson((a as Map).cast<String, Object?>()),
      ],
      selfResponse: AttendeeStatus.fromName(r['self_response'] as String?),
      updatedAt: r['updated_at'] == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(r['updated_at'] as int),
    );
  }
}

class _SqliteResourceTransaction implements ResourceTransaction {
  _SqliteResourceTransaction(this._repo, this._txn);

  final SqliteCalendarRepository _repo;
  final Transaction _txn;

  static const _byRef = 'calendar_id = ? AND href = ?';

  /// All but the texts, which can be large.
  static const pendingColumns = [
    'id', 'calendar_id', 'href', 'deleted', 'is_new', 'base_etag', 'created_with', 'title', 'start', //
    'conflict', 'theirs_deleted', 'theirs_etag',
  ];

  static PendingChange pendingFromRow(Map<String, Object?> r, {List<String> sent = const [], String? theirs}) =>
      PendingChange(
        id: r['id'] as int,
        ref: (calendarId: r['calendar_id'] as String, href: r['href'] as String),
        deleted: r['deleted'] == 1,
        isNew: r['is_new'] == 1,
        baseEtag: r['base_etag'] as String?,
        sent: sent,
        createdWith: [
          if (r['created_with'] case final String json)
            for (final item in jsonDecode(json) as List)
              (calendarId: (item as List)[0] as String, href: item[1] as String),
        ],
        title: r['title'] as String,
        start: r['start'] == null ? null : DateTime.parse(r['start'] as String).toLocal(),
        conflict: r['conflict'] == 1,
        theirsDeleted: r['theirs_deleted'] == 1,
        theirs: theirs,
        theirsEtag: r['theirs_etag'] as String?,
      );

  static Future<List<PendingChange>> readPending(DatabaseExecutor db) async => [
        for (final r in await db.query('pending_changes', columns: pendingColumns, orderBy: 'id'))
          pendingFromRow(r),
      ];

  /// Reads a text in pieces: Android cannot return a row larger than 2 MB
  /// (an event with an attached file).
  Future<String?> _readText(String table, String column, ResourceRef ref) async {
    const size = 200000;
    final text = StringBuffer();
    for (var from = 1;; from += size) {
      final rows = await _txn.rawQuery(
          'SELECT substr($column, ?, ?) AS part FROM $table WHERE $_byRef',
          [from, size, ref.calendarId, ref.href]);
      final part = rows.firstOrNull?['part'] as String?;
      if (part == null) return null;
      text.write(part);
      if (part.runes.length < size) return text.toString();
    }
  }

  @override
  Future<ResourceState> read(ResourceRef ref) async {
    final args = [ref.calendarId, ref.href];
    final resource = (await _txn.query('caldav_resources',
            columns: ['version', 'sent_as'], where: _byRef, whereArgs: args))
        .firstOrNull;
    final pending =
        (await _txn.query('pending_changes', columns: pendingColumns, where: _byRef, whereArgs: args))
            .firstOrNull;
    final sent = pending == null ? null : await _readText('pending_changes', 'sent', ref);
    return ResourceState(
      ref,
      resource: resource == null
          ? null
          : StoredResource(
              ics: (await _readText('caldav_resources', 'ics', ref))!,
              version: resource['version'] as String?,
              sentAs: resource['sent_as'] as String?,
            ),
      events: [
        for (final r in await _txn.query('events', where: _byRef, whereArgs: args)) _repo._eventFromRow(r),
      ],
      pending: pending == null
          ? null
          : pendingFromRow(
              pending,
              sent: sent == null ? const [] : (jsonDecode(sent) as List).cast<String>(),
              theirs: await _readText('pending_changes', 'theirs', ref),
            ),
    );
  }

  @override
  Future<void> write(Iterable<ResourceState> states) async {
    final batch = _txn.batch();
    for (final s in states) {
      final args = [s.ref.calendarId, s.ref.href];
      batch.delete('events', where: _byRef, whereArgs: args);
      for (final e in s.events) {
        batch.insert('events', _repo._eventToRow(e), conflictAlgorithm: ConflictAlgorithm.replace);
      }
      if (s.resource case final resource?) {
        batch.insert(
            'caldav_resources',
            {
              'calendar_id': s.ref.calendarId,
              'href': s.ref.href,
              'version': resource.version,
              'sent_as': resource.sentAs,
              'ics': resource.ics,
            },
            conflictAlgorithm: ConflictAlgorithm.replace);
      } else {
        batch.delete('caldav_resources', where: _byRef, whereArgs: args);
      }
      batch.delete('pending_changes', where: _byRef, whereArgs: args);
      if (s.pending case final pending?) batch.insert('pending_changes', _pendingToRow(pending));
    }
    await batch.commit(noResult: true);
  }

  static Map<String, Object?> _pendingToRow(PendingChange p) => {
        'id': p.id,
        'calendar_id': p.ref.calendarId,
        'href': p.ref.href,
        'deleted': p.deleted ? 1 : 0,
        'is_new': p.isNew ? 1 : 0,
        'base_etag': p.baseEtag,
        'sent': p.sent.isEmpty ? null : jsonEncode(p.sent),
        'created_with': p.createdWith.isEmpty
            ? null
            : jsonEncode([for (final r in p.createdWith) [r.calendarId, r.href]]),
        'title': p.title,
        'start': p.start?.toUtc().toIso8601String(),
        'conflict': p.conflict ? 1 : 0,
        'theirs_deleted': p.theirsDeleted ? 1 : 0,
        'theirs': p.theirs,
        'theirs_etag': p.theirsEtag,
      };

  @override
  Future<Map<String, String?>> versions(String calendarId) async => {
        for (final r in await _txn.rawQuery('''
          SELECT href, version FROM caldav_resources WHERE calendar_id = ?1
          UNION ALL
          SELECT DISTINCT href, etag FROM events WHERE calendar_id = ?1 AND href IS NOT NULL
            AND href NOT IN (SELECT href FROM caldav_resources WHERE calendar_id = ?1)''', [calendarId]))
          r['href'] as String: r['version'] as String?,
      };

  @override
  Future<Set<String>> pendingHrefs(String calendarId) async => {
        for (final r in await _txn.query('pending_changes',
            columns: ['href'], where: 'calendar_id = ?', whereArgs: [calendarId]))
          r['href'] as String,
      };

  @override
  Future<List<PendingChange>> pendingChanges() => readPending(_txn);

  @override
  Future<SyncMarkers?> markers(String calendarId) async {
    final row = (await _txn.query('calendars',
            columns: ['sync_token', 'collection_token', 'sent_since_sync'],
            where: 'id = ?',
            whereArgs: [calendarId]))
        .firstOrNull;
    return row == null
        ? null
        : (
            ctag: row['sync_token'] as String?,
            syncToken: row['collection_token'] as String?,
            sent: {...?(row['sent_since_sync'] as String?)?.split('\n')},
          );
  }

  @override
  Future<void> setMarkers(String calendarId, SyncMarkers markers) => _txn.update(
      'calendars',
      {
        'sync_token': markers.ctag,
        'collection_token': markers.syncToken,
        'sent_since_sync': markers.sent.isEmpty ? null : markers.sent.join('\n'),
      },
      where: 'id = ?', whereArgs: [calendarId]);
}

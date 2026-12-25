import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:timefix/core/date_utils.dart';
import 'package:timefix/data/caldav/caldav_client.dart';
import 'package:timefix/data/calendar_repository.dart';
import 'package:timefix/data/credentials.dart';
import 'package:timefix/data/db/sqlite_calendar_repository.dart';
import 'package:timefix/data/event_service.dart';
import 'package:timefix/data/ical/ical_service.dart';
import 'package:timefix/data/sync/sync_service.dart';
import 'package:timefix/domain/models.dart';
import 'package:timefix/domain/occurrences.dart';

import '../helpers.dart';
import 'fake_caldav_server.dart';

/// Runs [body] with each implementation of the repository.
void withEachRepository(void Function(Future<CalendarRepository> Function() open) body) {
  group('SQLite:', () {
    late Directory dir;
    final opened = <SqliteCalendarRepository>[];
    setUpAll(sqfliteFfiInit);
    setUp(() => dir = Directory.systemTemp.createTempSync('timefix_caldav'));
    tearDown(() async {
      for (final r in opened) {
        await r.close();
      }
      opened.clear();
      dir.deleteSync(recursive: true);
    });
    body(() async {
      final repo = await SqliteCalendarRepository.open(
          factory: databaseFactoryFfi, path: p.join(dir.path, '${opened.length}.db'));
      opened.add(repo);
      return repo;
    });
  });
  group('memory:', () => body(() async => InMemoryCalendarRepository()));
}

/// A device with the app, connected to [server] (and to others: see [connect]).
class CalDavDevice {
  CalDavDevice(this.repo, this.server, {FakeGoogleGateway? google, void Function()? onChanged})
      : google = google ?? FakeGoogleGateway() {
    sync = SyncService(
      repository: repo,
      ical: IcalService(),
      google: this.google,
      credentials: credentials,
      caldavClientFactory: (user, password) =>
          CalDavClient(username: user, password: password, client: MockClient(_handle)),
      onChanged: onChanged,
    );
    events = EventService(repository: repo, google: this.google, sync: sync);
  }

  final CalendarRepository repo;
  final FakeCalDavServer server;
  final FakeGoogleGateway google;
  final credentials = InMemoryCredentialStore();
  late final SyncService sync;
  late final EventService events;

  final _servers = <String, FakeCalDavServer>{};

  Future<http.Response> _handle(http.Request r) => (_servers[r.url.host] ?? server).handle(r);

  /// Adds the account of [to] ([server] by default).
  Future<CalendarSource> connect({FakeCalDavServer? to, bool Function()? isCancelled}) {
    to ??= server;
    _servers[Uri.parse(to.host).host] = to;
    return sync.addCalDavAccount(
        serverUrl: to.host, username: to.user, password: to.password, isCancelled: isCancelled);
  }

  /// The CalDAV account, as stored now.
  Future<CalendarSource> account() async =>
      (await repo.getSources()).singleWhere((s) => s.type == SourceType.caldav);

  Future<CalendarInfo> calendar(String name) async =>
      (await repo.getCalendars()).singleWhere((c) => c.name == name);

  /// Adds a calendar stored on the device only.
  Future<CalendarInfo> addLocalCalendar() async {
    await sync.ensureLocalCalendar('Local');
    return calendar('Local');
  }

  /// Occurrences of November 2026, sorted by start.
  Future<List<EventOccurrence>> november() async {
    final range = DateRange(DateTime.utc(2026, 11), DateTime.utc(2026, 12));
    final cals = {for (final c in await repo.getCalendars()) c.id: c};
    return expandEvents(await repo.eventsForRange(range, cals.keys.toSet()), cals, range);
  }

  /// The same as text: `10 09h Title [Calendar]`, in UTC.
  Future<List<String>> shown() async {
    final names = {for (final c in await repo.getCalendars()) c.id: c.name};
    return [
      for (final o in await november())
        '${_two(o.start.toUtc().day)} ${_two(o.start.toUtc().hour)}h ${o.title} [${names[o.event.calendarId]}]',
    ];
  }

  Future<EventOccurrence> occurrence(int day, [String? title]) async => (await november())
      .firstWhere((o) => o.start.toUtc().day == day && (title == null || o.title == title));

  static String _two(int v) => v.toString().padLeft(2, '0');
}

DateTime utc(int day, [int hour = 8]) => DateTime.utc(2026, 11, day, hour).toLocal();

/// A resource with one or several VEVENTs, as another client writes it.
String ics(List<String> events) => [
      'BEGIN:VCALENDAR',
      'VERSION:2.0',
      'PRODID:-//Other//EN',
      ...events,
      'END:VCALENDAR',
      '',
    ].join('\r\n');

/// One VEVENT in November 2026. [lines] are added as they are.
String vevent(String uid, String title, int day, {int hour = 8, String? rrule, int? replaces, List<String> lines = const []}) =>
    [
      'BEGIN:VEVENT',
      'UID:$uid',
      'DTSTAMP:20261001T000000Z',
      if (replaces != null) 'RECURRENCE-ID:${_stamp(replaces, 8)}',
      'DTSTART:${_stamp(day, hour)}',
      'DTEND:${_stamp(day, hour + 1)}',
      if (rrule != null) 'RRULE:$rrule',
      'SUMMARY:$title',
      ...lines,
      'END:VEVENT',
    ].join('\r\n');

String _stamp(int day, int hour) =>
    '202611${day.toString().padLeft(2, '0')}T${hour.toString().padLeft(2, '0')}0000Z';

/// Server unreachable: the request is never sent.
Never offline(http.Request r) =>
    throw const SocketException('Connection refused', osError: OSError('Connection refused', 111));

/// The connection is lost: the server may have done the request.
Never connectionLost() => throw http.ClientException('Connection reset by peer');

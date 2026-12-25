import 'dart:ui' show Color;

import 'package:flutter_test/flutter_test.dart';
import 'package:timefix/data/caldav/caldav_client.dart';
import 'package:timefix/data/caldav/resource_store.dart';
import 'package:timefix/data/calendar_repository.dart';
import 'package:timefix/data/event_service.dart';
import 'package:timefix/domain/models.dart';

import '../fakes/caldav_device.dart';
import '../fakes/fake_caldav_server.dart';

/// What the repository keeps about CalDAV resources and their server.
void main() => withEachRepository(_tests);

void _tests(Future<CalendarRepository> Function() open) {
  late CalendarRepository repo;
  const source = CalendarSource(id: 's', type: SourceType.caldav, name: 'S');
  const blue = Color(0xFF039BE5), red = Color(0xFFD50000), green = Color(0xFF33B679);
  const cal = CalendarInfo(
      id: 'c', sourceId: 's', remoteId: 'https://x/c/', name: 'C', color: blue, remoteColor: blue);
  const ref = (calendarId: 'c', href: 'https://x/c/a.ics');

  setUp(() async {
    repo = await open();
    await repo.upsertSource(source);
    await repo.upsertCalendar(cal);
  });

  CalendarEvent event(String id, {String? href, String? etag}) => CalendarEvent(
      id: id, calendarId: 'c', title: id, start: utc(3), end: utc(4), href: href, etag: etag);

  Future<ResourceState> read(ResourceRef ref) => repo.resourceTransaction((txn) => txn.read(ref));

  test('a resource, its events and its change are read back as written', () async {
    // Larger than what Android returns in one row, with characters that take
    // two units in Dart and one in SQLite.
    final large = 'é😀\r\n' * 300000;
    final change = PendingChange(
      ref: ref,
      deleted: false,
      isNew: true,
      baseEtag: '"1"',
      sent: ['one', large],
      createdWith: const [(calendarId: 'c', href: 'https://x/c/b.ics')],
      title: 'Title',
      start: utc(3),
      conflict: true,
      theirs: large,
      theirsEtag: '"2"',
    );
    await repo.resourceTransaction((txn) => txn.write([
          ResourceState(ref,
              resource: StoredResource(ics: large, version: 'v', sentAs: 'local'),
              events: [event('e1', href: ref.href), event('e2', href: ref.href)],
              pending: change),
        ]));

    final state = await read(ref);
    expect(state.resource!.ics == large, isTrue);
    expect((state.resource!.version, state.resource!.sentAs), ('v', 'local'));
    expect(state.events.map((e) => e.id).toSet(), {'e1', 'e2'});
    final pending = state.pending!;
    expect(pending.sent.length, 2);
    expect(pending.sent.last == large && pending.theirs == large, isTrue);
    expect((pending.deleted, pending.isNew, pending.conflict, pending.theirsDeleted), (false, true, true, false));
    expect((pending.baseEtag, pending.theirsEtag, pending.title), ('"1"', '"2"', 'Title'));
    expect(pending.start!.isAtSameMomentAs(utc(3)), isTrue);
    expect(pending.createdWith, change.createdWith);
    expect(await repo.pendingEventIds(), {'e1', 'e2'});
  });

  test('changes stay in the order they were made when they are updated', () async {
    PendingChange change(String href) =>
        PendingChange(ref: (calendarId: 'c', href: href), deleted: true, title: href);
    for (final href in ['1', '2', '3']) {
      await repo.resourceTransaction(
          (txn) => txn.write([ResourceState((calendarId: 'c', href: href), pending: change(href))]));
    }
    await repo.resourceTransaction((txn) async {
      final first = await txn.read((calendarId: 'c', href: '1'));
      await txn.write([ResourceState(first.ref, pending: first.pending!.basedOn('"9"', isNew: false))]);
    });
    expect((await repo.pendingChanges()).map((c) => c.title), ['1', '2', '3']);
    await repo.deleteCalendar('c');
    expect(await repo.pendingChanges(), isEmpty);
  });

  test('an error undoes the whole transaction', () async {
    await expectLater(
        repo.resourceTransaction((txn) async {
          await txn.write([
            ResourceState(ref, resource: const StoredResource(ics: 'x'), events: [event('e', href: ref.href)])
          ]);
          throw StateError('stop');
        }),
        throwsStateError);
    expect((await read(ref)).resource, isNull);
    expect(await repo.getEvent('e'), isNull);
  });

  test('a calendar listed by its server only changes what the server decides', () async {
    await repo.upsertCalendar(cal.copyWith(visible: false, sortOrder: 7, syncToken: 't', color: red));
    CalendarInfo listed(Color? color) => CalendarInfo(
        id: 'c', sourceId: 's', remoteId: cal.remoteId, name: 'Renamed', color: green, remoteColor: color, readOnly: true);

    var stored = (await repo.saveServerCalendar(listed(blue)))!;
    expect((stored.name, stored.readOnly), ('Renamed', true));
    expect((stored.visible, stored.sortOrder, stored.syncToken), (false, 7, 't'));
    expect(stored.color, red, reason: 'chosen on this device');
    stored = (await repo.saveServerCalendar(listed(green)))!;
    expect(stored.color, green, reason: 'changed on the server');
    expect(await repo.getCalendar('c'), stored);
  });

  test('the color of a calendar stored by an older version is kept', () async {
    await repo.upsertCalendar(const CalendarInfo(id: 'old', sourceId: 's', name: 'Old', color: red));
    const listed = CalendarInfo(id: 'old', sourceId: 's', name: 'Old', color: blue, remoteColor: blue);
    expect((await repo.saveServerCalendar(listed))!.color, red);
    expect((await repo.getCalendar('old'))!.remoteColor, blue);
  });

  test('a removed account is never stored again', () async {
    await repo.deleteSource('s');
    await repo.recordSync('s', at: utc(3));
    await repo.recordSync('s', error: 'late');
    expect(await repo.saveServerCalendar(cal), isNull);
    expect(await repo.getSources(), isEmpty);
    expect(await repo.getCalendars(), isEmpty);
  });

  test('the result of a synchronisation replaces only the previous one', () async {
    await repo.recordSync('s', at: utc(3));
    await repo.recordSync('s', error: 'down');
    var stored = (await repo.getSource('s'))!;
    expect(stored.lastError, 'down');
    expect(stored.lastSyncedAt!.isAtSameMomentAs(utc(3)), isTrue);
    await repo.recordSync('s', at: utc(4));
    stored = (await repo.getSource('s'))!;
    expect(stored.lastError, isNull);
    expect(stored.lastSyncedAt!.isAtSameMomentAs(utc(4)), isTrue);
  });

  group('events stored without their text (older version of the app)', () {
    late FakeCalDavServer server;
    late CalDavDevice device;

    setUp(() async {
      server = FakeCalDavServer()..addCalendar('home', 'Perso');
      server.putObject('home', 'a.ics', ics([vevent('a', 'Un', 3)]));
      server.putObject('home', 'b.ics', ics([vevent('b', 'Deux', 4)]));
      device = CalDavDevice(await open(), server);
      await device.connect();
      final home = await device.calendar('Perso');
      await device.repo.replaceEvents(home.id, [for (final o in await device.november()) o.event]);
    });

    test('can be edited: the text is downloaded first', () async {
      final occ = await device.occurrence(3);
      expect(await device.events.update(original: occ, edited: occ.event.copyWith(title: 'Changé')),
          SaveOutcome.saved);
      expect(server.contents('home').first, contains('SUMMARY:Changé'));

      final other = await device.occurrence(4);
      server.putObject('home', 'b.ics', ics([vevent('b', 'Ailleurs', 5)]));
      await expectLater(device.events.update(original: other, edited: other.event.copyWith(title: 'Changé')),
          throwsA(isA<CalDavConflictException>()));
      expect(await device.shown(), ['03 08h Changé [Perso]', '05 08h Ailleurs [Perso]']);
    });

    test('go away when they were deleted on the server', () async {
      server.removeObject('home', 'a.ics');
      expect((await device.sync.syncAll()).errors, isEmpty);
      expect(await device.shown(), ['04 08h Deux [Perso]']);
    });
  });
}

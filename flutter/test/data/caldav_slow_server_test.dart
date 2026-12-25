import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:timefix/data/caldav/caldav_client.dart';
import 'package:timefix/data/calendar_repository.dart';
import 'package:timefix/data/event_service.dart';
import 'package:timefix/domain/models.dart';

import '../fakes/caldav_device.dart';
import '../fakes/fake_caldav_server.dart';

/// A server that is slow to answer, or never does: a change is saved on the
/// device, the user does not wait for more than a few seconds.
void main() {
  late FakeCalDavServer server;
  late CalDavDevice device;
  late int late;

  /// Lets the requests held by [hold] continue.
  late Completer<void> gate;

  setUp(() async {
    server = FakeCalDavServer()
      ..addCalendar('home', 'Perso')
      ..addCalendar('work', 'Travail')
      ..putObject('home', 'a.ics', ics([vevent('a', 'Réunion', 10)]));
    late = 0;
    device = CalDavDevice(InMemoryCalendarRepository(), server, onChanged: () => late++);
    await device.connect();
    device.sync.caldav.patience = const Duration(milliseconds: 20);
    gate = Completer();
    server.log.clear();
  });

  void hold([bool Function(http.Request r)? which]) => server.intercept = (r) async {
        if (which?.call(r) ?? true) await gate.future;
        return null;
      };

  /// The server answers: everything that was waiting goes on.
  Future<void> release() async {
    gate.complete();
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }

  Future<SaveOutcome> rename(String title) async {
    final occ = await device.occurrence(10);
    return device.events.update(original: occ, edited: occ.event.copyWith(title: title));
  }

  List<String> writes() => [for (final l in server.log) if (!l.startsWith('PROPFIND') && !l.startsWith('REPORT')) l];

  test('the change is reported as saved, then sent when the server answers', () async {
    hold();
    expect(await rename('Point'), SaveOutcome.savedOffline);
    expect(await device.shown(), ['10 08h Point [Perso]']);
    expect((await device.sync.pendingChanges()).waiting, 1);
    expect(late, 0);
    await release();
    expect(server.contents('home').single, contains('SUMMARY:Point'));
    expect((await device.sync.pendingChanges()).isEmpty, isTrue);
    expect(late, 1);
  });

  test('changes made meanwhile do not wait, and are sent afterwards', () async {
    hold();
    await rename('Un');
    device.sync.caldav.patience = const Duration(minutes: 1);
    for (final title in ['Deux', 'Trois']) {
      expect(await rename(title), SaveOutcome.savedOffline);
    }
    await release();
    expect(server.contents('home').single, contains('SUMMARY:Trois'));
    expect((await device.sync.pendingChanges()).isEmpty, isTrue);
    expect(writes(), hasLength(2));
    expect(await rename('Quatre'), SaveOutcome.saved);
  });

  test('created then deleted before the answer: nothing stays on the server', () async {
    hold();
    await device.events.create(CalendarEvent(
        id: device.events.newEventId(),
        calendarId: (await device.calendar('Perso')).id,
        title: 'Dentiste',
        start: utc(12),
        end: utc(12, 9)));
    await device.events.delete(await device.occurrence(12));
    await release();
    expect(server.contents('home'), hasLength(1));
    expect(await device.shown(), ['10 08h Réunion [Perso]']);
    expect((await device.sync.pendingChanges()).isEmpty, isTrue);
  });

  test('changed elsewhere: a late refusal becomes a conflict, the change is not undone', () async {
    hold();
    await rename('Ici');
    server.putObject('home', 'a.ics', ics([vevent('a', 'Ailleurs', 10)]));
    await release();
    expect(await device.shown(), ['10 08h Ici [Perso]']);
    expect((await device.sync.pendingChanges()).conflicts, hasLength(1));
    expect(late, 1);
  });

  test('refused late: the change stays, and the next synchronisation asks the user', () async {
    server.intercept = (r) async {
      if (r.method != 'PUT') return null;
      await gate.future;
      return FakeCalDavServer.refusal(403);
    };
    expect(await rename('Ici'), SaveOutcome.savedOffline);
    await release();
    expect(await device.shown(), ['10 08h Ici [Perso]']);
    await device.sync.syncAll();
    expect((await device.sync.pendingChanges()).conflicts, hasLength(1));
  });

  test('a refusal that takes long to undo is still told to the user', () async {
    // Moving: the copy is created, the deletion refused, then undone slowly.
    server.putObject('home', 'a.ics', ics([vevent('a', 'Ailleurs', 10)]));
    hold((r) => r.method == 'DELETE' && r.url.path.contains('/work/'));
    final occ = await device.occurrence(10);
    final moving = device.events
        .update(original: occ, edited: occ.event.copyWith(calendarId: (await device.calendar('Travail')).id));
    final refused = expectLater(moving, throwsA(isA<CalDavConflictException>()));
    await Future<void>.delayed(const Duration(milliseconds: 60));
    await release();
    await refused;
    expect(server.contents('work'), isEmpty);
    expect(await device.shown(), ['10 08h Ailleurs [Perso]']);
  });

  test('a server that never answers: the change waits for the next synchronisation', () async {
    server.intercept = (_) async {
      await gate.future;
      throw TimeoutException('no answer');
    };
    expect(await rename('Point'), SaveOutcome.savedOffline);
    await release();
    server.intercept = null;
    expect((await device.sync.syncAll()).errors, isEmpty);
    expect(server.contents('home').single, contains('SUMMARY:Point'));
  });
}

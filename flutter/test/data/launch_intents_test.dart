import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timefix/data/platform/launch_intents.dart';
import 'package:timefix/domain/proposed_event.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

void main() {
  setUp(() {
    tzdata.initializeTimeZones();
    addTearDown(tzdata.initializeTimeZones);
  });

  ProposedEvent insert(Map<String, Object?> extras) =>
      (parseLaunchRequest({'kind': 'insert', ...extras})! as NewEventRequest).draft!;

  int ms(DateTime d) => d.millisecondsSinceEpoch;

  NewEventRequest ics(List<String> lines) => parseLaunchRequest({
        'kind': 'ics',
        'text': ['BEGIN:VCALENDAR', 'VERSION:2.0', ...lines, 'END:VCALENDAR'].join('\r\n'),
      })! as NewEventRequest;

  test('the shortcut of the launcher opens an empty event', () {
    final e = insert({});
    expect((e.title, e.location, e.description, e.start, e.end, e.allDay, e.rrule),
        ('', '', '', null, null, false, null));
  });

  test('fields given by another app', () {
    final e = insert({
      'title': ' Dîner ',
      'eventLocation': 'Chez Paul',
      'description': 'Table pour 4',
      'beginTime': ms(DateTime(2026, 11, 20, 19, 30)),
      'endTime': ms(DateTime(2026, 11, 20, 22)),
      'allDay': false,
      'rrule': 'FREQ=WEEKLY;BYDAY=FR',
    });
    expect((e.title, e.location, e.description), ('Dîner', 'Chez Paul', 'Table pour 4'));
    expect((e.start, e.end), (DateTime(2026, 11, 20, 19, 30), DateTime(2026, 11, 20, 22)));
    expect(e.rrule, 'FREQ=WEEKLY;BYDAY=FR');
  });

  test('all-day events: midnight UTC as documented, or local midnight as often sent', () {
    var e = insert({
      'allDay': true,
      'beginTime': ms(DateTime.utc(2026, 11, 20)),
      'endTime': ms(DateTime.utc(2026, 11, 22)),
    });
    expect((e.allDay, e.start, e.end), (true, DateTime(2026, 11, 20), DateTime(2026, 11, 22)));
    e = insert({'allDay': true, 'beginTime': ms(DateTime(2026, 11, 20, 0, 0, 1))});
    expect((e.start, e.end), (DateTime(2026, 11, 20), DateTime(2026, 11, 21)));
    e = insert({
      'allDay': true,
      'beginTime': ms(DateTime(2026, 11, 20, 10, 0, 1)),
      'endTime': ms(DateTime(2026, 11, 21, 12, 0, 1)),
    });
    expect((e.start, e.end), (DateTime(2026, 11, 20), DateTime(2026, 11, 22)));
  });

  test('values that make no sense are left out', () {
    final begin = ms(DateTime(2026, 11, 20, 19));
    var e = insert({'beginTime': begin, 'endTime': begin - 1000});
    expect((e.start, e.end), (DateTime(2026, 11, 20, 19), null));
    for (final bad in <Object?>['demain', -9223372036854775808, 9223372036854775807, ms(DateTime(1900)), ms(DateTime(9999))]) {
      e = insert({'beginTime': bad, 'endTime': begin});
      expect((e.start, e.end), (null, null), reason: '$bad');
    }
    for (final rule in ['tous les lundis', 'FREQ=NEVER', '', 'FREQ=DAILY;${'X' * 600}', 12]) {
      expect(insert({'rrule': rule}).rrule, isNull, reason: '$rule');
    }
    expect(insert({'rrule': 'RRULE:FREQ=DAILY;UNTIL=20261231T000000Z'}).rrule, 'FREQ=DAILY;UNTIL=20261231T000000Z');
    e = insert({'title': 'x' * 5000, 'description': 'y' * 100000, 'eventLocation': 42});
    expect((e.title.length, e.description.length, e.location), (1000, 20000, ''));
    expect(parseLaunchRequest({'kind': 'other'}), isNull);
  });

  test('an .ics file opens its first event', () {
    final request = ics([
      'BEGIN:VEVENT', 'UID:1', 'SUMMARY:Vol AF 1234', 'LOCATION:Orly', 'DESCRIPTION:Porte 12\\nBagages',
      'DTSTART:20261120T083000Z', 'DTEND:20261120T100000Z', 'END:VEVENT',
    ]);
    final e = request.draft!;
    expect((e.title, e.location, e.description), ('Vol AF 1234', 'Orly', 'Porte 12\nBagages'));
    expect((e.start!.toUtc(), e.end!.toUtc()), (DateTime.utc(2026, 11, 20, 8, 30), DateTime.utc(2026, 11, 20, 10)));
    expect(e.start!.isUtc, isFalse, reason: 'the editor works in local time');
    expect(request.severalEvents, isFalse);
  });

  test('all-day, recurring and several events in a file', () {
    final request = ics([
      'BEGIN:VEVENT', 'UID:1', 'SUMMARY:Marché', 'DTSTART;VALUE=DATE:20261120', 'DTEND;VALUE=DATE:20261121',
      'RRULE:FREQ=WEEKLY', 'END:VEVENT',
      'BEGIN:VEVENT', 'UID:2', 'SUMMARY:Autre', 'DTSTART:20261121T100000Z', 'END:VEVENT',
    ]);
    final e = request.draft!;
    expect((e.title, e.allDay, e.start, e.end, e.rrule),
        ('Marché', true, DateTime(2026, 11, 20), DateTime(2026, 11, 21), 'FREQ=WEEKLY'));
    expect(request.severalEvents, isTrue);
  });

  test('an event keeps the time zone it was written in', () {
    for (final (start, zone) in [
      ('DTSTART;TZID=America/New_York:20261120T080000', 'America/New_York'),
      ('DTSTART:20261120T130000Z', 'UTC'),
    ]) {
      final e = ics(['BEGIN:VEVENT', 'UID:1', start, 'RRULE:FREQ=WEEKLY;BYDAY=FR', 'END:VEVENT']).draft!;
      expect((e.start!.toUtc(), e.timeZone), (DateTime.utc(2026, 11, 20, 13), zone));
    }
  });

  test('files without a readable event', () {
    for (final text in ['<html></html>', '', null]) {
      final request = parseLaunchRequest({'kind': 'ics', 'text': text})! as NewEventRequest;
      expect((request.draft, request.severalEvents), (null, false), reason: '$text');
    }
    expect(ics(const []).draft, isNull);
  });

  test('days, weeks and events of the home-screen widget', () {
    final day = parseLaunchRequest({'kind': 'day', 'day': '2026-11-20'})! as OpenDayRequest;
    expect((day.day, day.week), (DateTime(2026, 11, 20), false));
    final week = parseLaunchRequest({'kind': 'week', 'day': '2026-11-16'})! as OpenDayRequest;
    expect((week.day, week.week), (DateTime(2026, 11, 16), true));
    final start = DateTime(2026, 11, 20, 19, 30), end = DateTime(2026, 11, 20, 22);
    final event = parseLaunchRequest(
        {'kind': 'event', 'id': 'a|b', 'start': ms(start), 'end': ms(end), 'day': '2026-11-20'})! as OpenEventRequest;
    expect((event.eventId, event.start, event.end, event.day), ('a|b', start, end, DateTime(2026, 11, 20)));
  });

  test('a day that makes no sense opens nothing, an unreadable event opens its day', () {
    for (final day in <Object?>[null, '', 'demain', '20261120', '2026-11-20T10:00', '1492-10-12', 20261120]) {
      expect(parseLaunchRequest({'kind': 'day', 'day': day}), isNull, reason: '$day');
      expect(parseLaunchRequest({'kind': 'week', 'day': day}), isNull, reason: '$day');
      expect(parseLaunchRequest({'kind': 'event', 'id': 'a', 'day': day}), isNull, reason: '$day');
    }
    for (final fields in <Map<String, Object?>>[
      {'id': 'a'},
      {'id': 12, 'start': 0, 'end': 0},
      {'id': 'a', 'start': 9223372036854775807, 'end': 9223372036854775807},
      {'id': 'a', 'start': ms(DateTime(2026, 11, 20, 12)), 'end': ms(DateTime(2026, 11, 20, 11))},
    ]) {
      final request = parseLaunchRequest({'kind': 'event', 'day': '2026-11-20', ...fields})!;
      expect((request as OpenDayRequest).day, DateTime(2026, 11, 20), reason: '$fields');
    }
  });

  test('requests are received at launch and while the app runs', () async {
    final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
    const channel = MethodChannel('timefix/launch');
    messenger.setMockMethodCallHandler(channel, (call) async => {'kind': 'insert', 'title': 'Au lancement'});
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final titles = <String?>[];
    final intents = LaunchIntents();
    addTearDown(intents.dispose);
    await intents.listen((r) => titles.add((r as NewEventRequest).draft?.title));
    await messenger.handlePlatformMessage(channel.name,
        channel.codec.encodeMethodCall(const MethodCall('open', {'kind': 'insert', 'title': 'Ensuite'})), (_) {});
    expect(titles, ['Au lancement', 'Ensuite']);
  });

  test('without native side (iOS), nothing happens', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final intents = LaunchIntents();
    addTearDown(intents.dispose);
    await intents.listen((_) => fail('no request'));
    expect(tz.local.name, isNotEmpty);
  });
}

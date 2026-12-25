import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timefix/data/ical/ical_service.dart';
import 'package:timefix/data/ical/ics_document.dart';
import 'package:timefix/data/ical/ics_parser.dart';
import 'package:timefix/data/ical/ics_writer.dart';
import 'package:timefix/domain/models.dart';
import 'package:timefix/domain/reminders.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

void main() {
  setUpAll(() => tzdata.initializeTimeZones());

  DateTime paris(int y, int m, int d, int h, [int min = 0]) => DateTime.fromMillisecondsSinceEpoch(
      tz.TZDateTime(tz.getLocation('Europe/Paris'), y, m, d, h, min).millisecondsSinceEpoch);

  test('series with override and exdate round trips through the parser', () {
    final master = CalendarEvent(
      id: 'c|uid-1',
      calendarId: 'c',
      remoteId: 'uid-1',
      title: 'Réunion; équipe, hebdo',
      description: 'Ligne 1\nLigne 2',
      location: 'Salle "A"',
      start: paris(2026, 10, 19, 9),
      end: paris(2026, 10, 19, 10),
      timeZone: 'Europe/Paris',
      rrule: 'FREQ=WEEKLY;BYDAY=MO',
      // 26 Oct is a real exclusion, 2 Nov is replaced by the override.
      exdates: [paris(2026, 10, 26, 9), paris(2026, 11, 2, 9)],
      color: const Color(0xFFD50000),
    );
    final override = CalendarEvent(
      id: 'c|uid-1|x',
      calendarId: 'c',
      remoteId: 'uid-1',
      title: 'Réunion déplacée',
      start: paris(2026, 11, 2, 14),
      end: paris(2026, 11, 2, 15),
      timeZone: 'Europe/Paris',
      recurrenceId: paris(2026, 11, 2, 9),
    );

    final ics = IcsWriter.resource([override, master]);
    expect(ics, contains('DTSTART;TZID=Europe/Paris:20261019T090000'));
    expect(ics, contains('RECURRENCE-ID;TZID=Europe/Paris:20261102T090000'));
    expect(ics, contains('EXDATE;TZID=Europe/Paris:20261026T090000'));
    expect(ics, isNot(contains('EXDATE;TZID=Europe/Paris:20261102T090000')));
    expect(ics, contains(r'SUMMARY:Réunion\; équipe\, hebdo'));
    expect(ics, contains(r'DESCRIPTION:Ligne 1\nLigne 2'));
    expect(ics.indexOf('RECURRENCE-ID'), greaterThan(ics.indexOf('RRULE')),
        reason: 'master first');
    for (final line in ics.split('\r\n')) {
      expect(utf8.encode(line).length, lessThanOrEqualTo(75));
    }

    final parsed = IcsParser().parse(ics);
    expect(parsed.events, hasLength(2));
    final events = IcalService.toEvents(parsed, 'c');
    final m = events.firstWhere((e) => e.recurrenceId == null);
    expect(m.title, 'Réunion; équipe, hebdo');
    expect(m.description, 'Ligne 1\nLigne 2');
    expect(m.location, 'Salle "A"');
    expect(m.start, paris(2026, 10, 19, 9));
    expect(m.timeZone, 'Europe/Paris');
    expect(m.rrule, 'FREQ=WEEKLY;BYDAY=MO');
    expect(m.color, const Color(0xFFD50000));
    expect(m.exdates.toSet(), {paris(2026, 10, 26, 9), paris(2026, 11, 2, 9)});
    final o = events.firstWhere((e) => e.recurrenceId != null);
    expect(o.recurrenceId, paris(2026, 11, 2, 9));
    expect(o.start, paris(2026, 11, 2, 14));
  });

  test('all-day and UTC events', () {
    final allDay = CalendarEvent(
      id: 'a',
      calendarId: 'c',
      remoteId: 'a',
      title: 'Congés',
      start: DateTime(2026, 12, 24),
      end: DateTime(2026, 12, 27),
      allDay: true,
    );
    final ics = IcsWriter.resource([allDay]);
    expect(ics, contains('DTSTART;VALUE=DATE:20261224'));
    expect(ics, contains('DTEND;VALUE=DATE:20261227'));
    final back = IcsParser().parse(ics).events.single;
    expect((back.allDay, back.start, back.end), (true, DateTime(2026, 12, 24), DateTime(2026, 12, 27)));

    final utc = allDay.copyWith(
        allDay: false, start: DateTime.utc(2026, 11, 6, 8).toLocal(), end: DateTime.utc(2026, 11, 6, 9).toLocal());
    expect(IcsWriter.resource([utc]), contains('DTSTART:20261106T080000Z'));
  });

  test('long lines are folded without breaking UTF-8 characters', () {
    final line = 'DESCRIPTION:${'é' * 100}';
    final folded = IcsWriter.fold(line);
    expect(IcsParser.unfold(folded).single, line);
    for (final part in folded.split('\r\n')) {
      expect(utf8.encode(part).length, lessThanOrEqualTo(75));
    }
  });

  late final weekly = CalendarEvent(
    id: 'c|s',
    calendarId: 'c',
    remoteId: 's',
    title: 'Point',
    start: paris(2026, 11, 2, 9),
    end: paris(2026, 11, 2, 10),
    timeZone: 'Europe/Paris',
    rrule: 'FREQ=WEEKLY',
  );
  final now = DateTime.utc(2026, 12, 1);

  group('RECURRENCE-ID has the type of the start of the series', () {
    test('all-day occurrence of a timed series', () {
      final o = weekly.copyWith(
        id: 'o',
        title: 'Séminaire',
        allDay: true,
        start: DateTime(2026, 11, 9),
        end: DateTime(2026, 11, 10),
        recurrenceId: paris(2026, 11, 9, 9),
        recurrenceIdIsDate: false,
        clearRrule: true,
      );
      final ics = IcsWriter.resource([weekly.copyWith(exdates: [paris(2026, 11, 9, 9)]), o], now: now);
      expect(ics, contains('RECURRENCE-ID;TZID=Europe/Paris:20261109T090000'));
      expect(ics, contains('DTSTART;VALUE=DATE:20261109'));
      expect(ics, isNot(contains('EXDATE')));

      // An occurrence whose original time was lost: only its day is known.
      final lost = o.copyWith(recurrenceId: DateTime(2026, 11, 9), recurrenceIdIsDate: true);
      expect(IcsWriter.resource([weekly.copyWith(exdates: [paris(2026, 11, 9, 9)]), lost], now: now),
          allOf(contains('RECURRENCE-ID;TZID=Europe/Paris:20261109T090000'), isNot(contains('EXDATE'))));
    });

    test('timed occurrence of an all-day series', () {
      final s = weekly.copyWith(
        allDay: true,
        start: DateTime(2026, 11, 2),
        end: DateTime(2026, 11, 3),
        exdates: [DateTime(2026, 11, 9)],
      );
      final o = weekly.copyWith(
        id: 'o',
        start: paris(2026, 11, 9, 18),
        end: paris(2026, 11, 9, 19),
        recurrenceId: DateTime(2026, 11, 9),
        recurrenceIdIsDate: true,
        clearRrule: true,
      );
      final ics = IcsWriter.resource([s, o], now: now);
      expect(ics, contains('RECURRENCE-ID;VALUE=DATE:20261109'));
      expect(ics, isNot(contains('EXDATE')));
      // Same without the series, which is not always in the resource.
      expect(IcsWriter.resource([o], now: now), contains('RECURRENCE-ID;VALUE=DATE:20261109'));
    });
  });

  test('UNTIL has the type that the start needs', () {
    String rule(CalendarEvent e) =>
        unfoldLines(IcsWriter.resource([e], now: now)).lastWhere((l) => l.startsWith('RRULE'));
    final daily = weekly.copyWith(rrule: 'FREQ=DAILY;UNTIL=20261130;INTERVAL=2');
    expect(rule(daily), 'RRULE:FREQ=DAILY;UNTIL=20261130T225959Z;INTERVAL=2');
    final allDay = daily.copyWith(allDay: true, start: DateTime(2026, 11, 2), end: DateTime(2026, 11, 3));
    expect(rule(allDay), 'RRULE:FREQ=DAILY;UNTIL=20261130;INTERVAL=2');
    expect(rule(allDay.copyWith(rrule: 'FREQ=DAILY;UNTIL=20261130T120000Z')), 'RRULE:FREQ=DAILY;UNTIL=20261130');
  });

  test('added dates', () {
    final ics = IcsWriter.resource([
      weekly.copyWith(clearRrule: true, rdates: [paris(2026, 11, 4, 9), paris(2026, 11, 12, 14)]),
    ], now: now);
    expect(ics, contains('RDATE;TZID=Europe/Paris:20261104T090000\r\nRDATE;TZID=Europe/Paris:20261112T140000'));
    final back = IcalService.toEvents(IcsParser().parse(ics), 'c').single;
    expect(back.rdates, [paris(2026, 11, 4, 9), paris(2026, 11, 12, 14)]);
    expect(back.isRecurring, isTrue);
  });

  test('every zone used is defined', () {
    final ics = IcsWriter.resource([
      weekly.copyWith(exdates: [paris(2026, 11, 9, 9)]),
      weekly.copyWith(
          id: 'o', timeZone: 'America/New_York', recurrenceId: paris(2026, 11, 9, 9), clearRrule: true),
    ], now: now);
    final used = RegExp('TZID=([^:;]+)').allMatches(ics).map((m) => m.group(1)).toSet();
    final defined = [
      for (final m in RegExp(r'BEGIN:VTIMEZONE\r\nTZID:(.+)\r\n').allMatches(ics)) m.group(1),
    ];
    expect(used, {'Europe/Paris', 'America/New_York'});
    expect(defined, unorderedEquals(used));
    expect(ics.lastIndexOf('END:VTIMEZONE'), lessThan(ics.indexOf('BEGIN:VEVENT')));
    expect(IcsWriter.resource([weekly.copyWith(timeZone: 'UTC')], now: now), isNot(contains('VTIMEZONE')));
  });

  test('pasted control characters do not reach the server', () {
    final ics = IcsWriter.resource([
      weekly.copyWith(
        title: 'a\u0007b',
        description: 'ligne 1\u000Bligne 2\rligne 3\u0000',
        location: 'x\uD83D',
        reminders: const [Reminder(10, ReminderType.push)],
      ),
    ], now: now);
    expect(ics, contains(r'DESCRIPTION:ligne 1\nligne 2\nligne 3'));
    expect(ics, contains('SUMMARY:ab\r\n'));
    expect(ics, contains('LOCATION:x\r\n'));
    expect(ics.replaceAll('\r\n', ''), isNot(matches(RegExp('[\\x00-\\x08\\x0A-\\x1F]'))));
  });

  test('a UID with separators stays the same, however often it is written', () {
    const uid = r'evt;12,bob\x@example.com';
    var e = weekly.copyWith(remoteId: uid);
    for (var i = 0; i < 2; i++) {
      final ics = IcsWriter.resource([e], now: now);
      expect(ics, contains('UID:$uid\r\n'));
      e = IcalService.toEvents(IcsParser().parse(ics), 'c').single;
      expect(e.remoteId, uid);
    }
  });
}

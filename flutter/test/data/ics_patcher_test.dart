import 'package:flutter/material.dart' show Color;
import 'package:flutter_test/flutter_test.dart';
import 'package:timefix/data/ical/ical_service.dart';
import 'package:timefix/data/ical/ics_document.dart';
import 'package:timefix/data/ical/ics_parser.dart';
import 'package:timefix/data/ical/ics_patcher.dart';
import 'package:timefix/domain/models.dart';
import 'package:timefix/domain/reminders.dart';
import 'package:timefix/domain/series_edit.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import 'ics_fixtures.dart';

DateTime at(String zone, int y, int m, int d, [int h = 0, int min = 0]) =>
    DateTime.fromMillisecondsSinceEpoch(
        tz.TZDateTime(tz.getLocation(zone), y, m, d, h, min).millisecondsSinceEpoch);

DateTime paris(int m, int d, [int h = 0, int min = 0]) => at('Europe/Paris', 2026, m, d, h, min);

final now = DateTime.utc(2026, 12, 1, 12);
const stamps = ['DTSTAMP:20261201T120000Z', 'LAST-MODIFIED:20261201T120000Z'];

List<CalendarEvent> read(String ics) => IcalService.toEvents(
    IcsParser(defaultLocation: tz.getLocation('Europe/Paris')).parse(ics), 'c',
    includeReminders: true);

CalendarEvent series(List<CalendarEvent> events) => events.singleWhere((e) => e.recurrenceId == null);
List<CalendarEvent> overrides(List<CalendarEvent> events) =>
    events.where((e) => e.recurrenceId != null).toList();

String patch(String raw, List<CalendarEvent> after) =>
    patchIcs(raw, before: read(raw), after: after, now: now);

/// The unfolded lines [to] has more or less than [from], whatever the order.
({List<String> removed, List<String> added}) diff(String from, String to) {
  final removed = unfoldLines(from), added = unfoldLines(to);
  for (final line in [...removed]) {
    if (added.remove(line)) removed.remove(line);
  }
  return (removed: removed, added: added);
}

String vevent(String body, {String before = ''}) =>
    'BEGIN:VCALENDAR\r\nVERSION:2.0\r\n${before}BEGIN:VEVENT\r\nUID:u\r\n'
    '${body.trim().replaceAll('\n', '\r\n')}\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n';

void main() {
  setUpAll(() => tzdata.initializeTimeZones());

  group('nothing changed', () {
    for (final MapEntry(key: client, value: ics) in icsFixtures.entries) {
      test(client, () {
        expect(unfoldLines(patch(ics, read(ics))), unfoldLines(ics));
        // Texts taken from an XML answer have LF line breaks.
        final fromXml = ics.replaceAll('\r\n', '\n');
        final out = patchIcs(fromXml, before: read(fromXml), after: read(fromXml), now: now);
        expect(unfoldLines(out), unfoldLines(ics));
        expect(out.replaceAll('\r\n', ''), isNot(contains('\n')), reason: 'CRLF only');
      });
    }

    test('a new revision date alone changes nothing', () {
      final after = [for (final e in read(thunderbirdIcs)) e.copyWith(updatedAt: now, etag: '"2"')];
      expect(unfoldLines(patch(thunderbirdIcs, after)), unfoldLines(thunderbirdIcs));
    });
  });

  group('only what changed is written', () {
    test('title of a series', () {
      final events = read(thunderbirdIcs);
      final out = patch(thunderbirdIcs, [
        series(events).copyWith(title: 'Comité, équipe'),
        ...overrides(events),
      ]);
      final d = diff(thunderbirdIcs, out);
      expect(d.removed, unorderedEquals([
        'LAST-MODIFIED:20261002T080000Z',
        'DTSTAMP:20261002T080000Z',
        'SUMMARY;LANGUAGE=fr:Comité',
      ]));
      expect(d.added, unorderedEquals([...stamps, r'SUMMARY;LANGUAGE=fr:Comité\, équipe']));
    });

    test('reminders: the alarms of other clients keep their marks', () {
      final events = read(thunderbirdIcs);
      expect(series(events).reminders, const [Reminder(10, ReminderType.push)]);
      expect(series(events).extraAlarms.single, contains('ACTION:EMAIL'));
      final added = patch(thunderbirdIcs, [
        series(events).copyWith(
            reminders: const [Reminder(10, ReminderType.push), Reminder(30, ReminderType.alarm)]),
        ...overrides(events),
      ]);
      expect(diff(thunderbirdIcs, added).removed, hasLength(2), reason: 'only the dates');
      expect(diff(thunderbirdIcs, added).added, containsAll([
        'BEGIN:VALARM', 'ACTION:AUDIO', 'TRIGGER:-PT30M', 'X-TIMEFIX-REMINDER-TYPE:ALARM', 'END:VALARM',
      ]));

      final removed = patch(thunderbirdIcs, [
        series(events).copyWith(reminders: const []),
        ...overrides(events),
      ]);
      expect(removed, isNot(contains('alarm-1')));
      expect(removed, contains('ACTION:EMAIL'));
      expect(diff(thunderbirdIcs, removed).added, unorderedEquals(stamps));
    });

    test('description and location drop what describes the old ones', () {
      final events = read(thunderbirdIcs);
      final out = patch(thunderbirdIcs, [
        series(events).copyWith(description: 'Autre\nchose', location: ''),
        ...overrides(events),
      ]);
      expect(out, contains('\r\nDESCRIPTION:Autre\\nchose\r\n'));
      expect(out, isNot(anyOf(contains('X-ALT-DESC'), contains('ALTREP'), contains('GEO:'))));
      expect(series(read(out)).location, isNull);

      final apple = read(appleIcs).single;
      final moved = patch(appleIcs, [apple.copyWith(location: 'Chez Jeanne')]);
      expect(moved, contains('LOCATION:Chez Jeanne'));
      expect(moved, isNot(contains('X-APPLE-STRUCTURED-LOCATION')));
      expect(moved, contains('X-APPLE-TRAVEL-ADVISORY-BEHAVIOR'));
    });

    test('colour', () {
      final events = read(nextcloudIcs);
      final colored = patch(nextcloudIcs, [
        series(events).copyWith(color: const Color(0xFF039BE5)),
        ...overrides(events),
      ]);
      expect(colored, contains('X-TIMEFIX-COLOR:#039BE5'));
      expect(colored, isNot(contains('\r\nCOLOR:')));
      final again = read(colored);
      final cleared = patch(colored, [series(again).copyWith(clearColor: true), ...overrides(again)]);
      expect(cleared, isNot(contains('COLOR:')));
    });

    test('the UID is never rewritten', () {
      final events = read(thunderbirdIcs);
      var ics = thunderbirdIcs;
      for (final title in ['A', 'B']) {
        ics = patch(ics, [series(read(ics)).copyWith(title: title), ...overrides(read(ics))]);
      }
      expect('UID:a1b2;c3,d4@thunderbird\r\n'.allMatches(ics), hasLength(3));
      expect(series(read(ics)).id, series(events).id);
    });
  });

  group('times', () {
    test('a zone named by another client keeps its name and its definition', () {
      final e = read(outlookIcs).single;
      expect(e.start, at('Asia/Seoul', 2026, 11, 10, 17));
      final out = patch(outlookIcs, [
        e.copyWith(start: at('Asia/Seoul', 2026, 11, 10, 18), end: at('Asia/Seoul', 2026, 11, 10, 19)),
      ]);
      final d = diff(outlookIcs, out);
      expect(d.added, unorderedEquals([
        ...stamps,
        'SEQUENCE:1',
        'DTSTART;TZID=Korea Standard Time:20261110T180000',
        'DTEND;TZID=Korea Standard Time:20261110T190000',
      ]));
      expect('BEGIN:VTIMEZONE'.allMatches(out), hasLength(1));
    });

    test('a time in UTC stays in UTC, alarms keep their delay', () {
      final e = read(davx5Ics).single;
      expect(e.reminders, const [
        Reminder(90, ReminderType.push),
        Reminder(-(8 * 60), ReminderType.push),
      ]);
      final later = e.copyWith(
          start: DateTime.utc(2026, 11, 18, 11, 30).toLocal(),
          end: DateTime.utc(2026, 11, 18, 18, 45).toLocal());
      final out = patch(davx5Ics, [later]);
      expect(out, contains('DTSTART:20261118T113000Z'));
      expect(out, contains('BEGIN:X-VENDOR\r\nX-DATA:1'));
      expect(read(out).single.reminders, e.reminders);
      // The alarm at a fixed time, and the one related to the end of an event
      // that is now shorter, become relative to the start.
      expect(out, contains('TRIGGER:-PT90M'));
      expect(out, contains('TRIGGER:PT8H'));
    });

    test('a DURATION that is still right is kept', () {
      final events = read(nextcloudIcs);
      final s = series(events);
      expect((s.start, s.end), (DateTime(2026, 11, 2), DateTime(2026, 11, 4)));
      final moved = editWholeSeries(
          master: s,
          overrides: overrides(events),
          occurrenceStart: s.start,
          edited: s.copyWith(start: DateTime(2026, 11, 3), end: DateTime(2026, 11, 5)));
      final out = patch(nextcloudIcs, [moved.master, ...moved.overrides]);
      expect(out, contains('DTSTART;VALUE=DATE:20261103\r\nDURATION:P2D'));
      expect(out, isNot(contains('DTEND;VALUE=DATE')));
      expect(out, contains('EXDATE;VALUE=DATE:20261201'));
      expect(out, contains('RECURRENCE-ID;VALUE=DATE:20261117'));

      final longer = patch(nextcloudIcs, [s.copyWith(end: DateTime(2026, 11, 5)), ...overrides(events)]);
      expect(longer, contains('DTEND;VALUE=DATE:20261105'));
      expect(longer, isNot(contains('DURATION')));
    });

    test('the end is written even when the old one is before the new start', () {
      final raw = vevent('DTSTART;VALUE=DATE:20261102\nDTEND;VALUE=DATE:20261103\nSUMMARY:x');
      final e = read(raw).single;
      final out = patch(raw, [e.copyWith(start: DateTime(2026, 11, 9), end: DateTime(2026, 11, 10))]);
      expect(out, contains('DTSTART;VALUE=DATE:20261109\r\nDTEND;VALUE=DATE:20261110'));
    });

    test('an end in another zone keeps it', () {
      final raw = vevent('''
DTSTART;TZID=Europe/Paris:20261110T100000
DTEND;TZID=America/New_York:20261110T120000
SUMMARY:Vol''');
      final e = read(raw).single;
      final out = patch(raw, [
        e.copyWith(start: paris(11, 10, 11), end: at('America/New_York', 2026, 11, 10, 13)),
      ]);
      expect(out, contains('DTSTART;TZID=Europe/Paris:20261110T110000'));
      expect(out, contains('DTEND;TZID=America/New_York:20261110T130000'));
      expect('BEGIN:VTIMEZONE'.allMatches(out), hasLength(2), reason: 'both were missing');
    });

    test('a time without zone stays without zone, wherever the device goes', () {
      final raw = vevent('DTSTART:20261110T070000\nDTEND:20261110T073000\nSUMMARY:Réveil');
      final e = read(raw).single;
      expect((e.start, e.timeZone), (paris(11, 10, 7), 'Europe/Paris'));
      final out = patch(raw, [e.copyWith(start: paris(11, 10, 6), end: paris(11, 10, 6, 30))]);
      expect(out, contains('DTSTART:20261110T060000\r\nDTEND:20261110T063000\r\n'));
    });

    test('a zone nothing explains is only replaced when the time changes', () {
      final raw = vevent('DTSTART;TZID=Mars/Olympus:20261110T070000\nDURATION:PT1H\nSUMMARY:x');
      final e = read(raw).single;
      expect(patch(raw, [e.copyWith(title: 'y')]), contains('DTSTART;TZID=Mars/Olympus:20261110T070000'));
      final moved = patch(raw, [e.copyWith(start: paris(11, 10, 8), end: paris(11, 10, 9))]);
      expect(moved, contains('DTSTART;TZID=Europe/Paris:20261110T080000\r\nDURATION:PT1H'));
      expect(moved, contains('TZID:Europe/Paris'));
    });

    test('another zone chosen for a series', () {
      final events = read(thunderbirdIcs);
      final out = patch(thunderbirdIcs, [
        series(events).copyWith(timeZone: 'Europe/London'),
        ...overrides(events),
      ]);
      expect(out, contains('DTSTART;TZID=Europe/London:20261102T080000'));
      expect(out, contains('DTEND;TZID=Europe/London:20261102T090000'));
      expect(out, contains('RECURRENCE-ID;TZID=Europe/London:20261109T080000'));
      expect(out, contains('RECURRENCE-ID;TZID=Europe/London:20261130T080000'));
      expect(out, contains('EXDATE;TZID=Europe/London:20261116T080000'));
      expect(out, contains('RDATE;TZID=Europe/London:20261127T140000'));
      expect(out, contains('DTSTART;TZID=Europe/Paris:20261109T140000'), reason: 'modified occurrence');
      expect(unfoldLines(out).where((l) => l.startsWith('TZID:')), ['TZID:Europe/Paris', 'TZID:Europe/London']);
    });
  });

  group('occurrences of a series', () {
    test('delete one: an excluded date, nothing else', () {
      final events = read(thunderbirdIcs);
      final s = series(events);
      final out = patch(thunderbirdIcs, [
        s.copyWith(exdates: [...s.exdates, paris(11, 23, 9)]),
        ...overrides(events),
      ]);
      final d = diff(thunderbirdIcs, out);
      expect(d.removed,
          unorderedEquals(['LAST-MODIFIED:20261002T080000Z', 'DTSTAMP:20261002T080000Z', 'SEQUENCE:4']));
      expect(d.added,
          unorderedEquals([...stamps, 'SEQUENCE:5', 'EXDATE;TZID=Europe/Paris:20261123T090000']));
    });

    test('delete a modified one: its component becomes an excluded date', () {
      final events = read(thunderbirdIcs);
      final out = patch(thunderbirdIcs, [series(events)]);
      expect(out, isNot(contains('déplacé')));
      expect(out, contains('EXDATE;TZID=Europe/Paris:20261109T090000'));
      expect(out, contains('STATUS:CANCELLED'));
      expect(out, isNot(contains('EXDATE;TZID=Europe/Paris:20261130T090000')));
    });

    test('restore a deleted one: only its date leaves the list', () {
      final events = read(googleIcs);
      final s = series(events);
      final out = patch(googleIcs, [
        s.copyWith(exdates: [for (final d in s.exdates) if (d != paris(10, 20, 18, 30)) d]),
        ...overrides(events),
      ]);
      expect(out, contains('\r\nEXDATE;TZID=Europe/Paris:20261022T183000\r\n'));
    });

    test('change one: a copy of the series, with its guests', () {
      final events = read(thunderbirdIcs);
      final s = series(events);
      final original = paris(12, 7, 9);
      final o = s.copyWith(
        id: 'new',
        title: 'Comité spécial',
        start: paris(12, 7, 10),
        end: paris(12, 7, 12),
        recurrenceId: original,
        recurrenceIdIsDate: false,
        clearRrule: true,
        exdates: const [],
        rdates: const [],
      );
      final out = patch(thunderbirdIcs, [
        s.copyWith(exdates: [...s.exdates, original]),
        ...overrides(events),
        o,
      ]);
      expect(diff(thunderbirdIcs, out).removed, isEmpty, reason: 'the series does not change');
      final block = out.substring(out.lastIndexOf('BEGIN:VEVENT'));
      final lines = unfoldLines(block);
      expect(lines, containsAll([
        'UID:a1b2;c3,d4@thunderbird',
        'RECURRENCE-ID;TZID=Europe/Paris:20261207T090000',
        'DTSTART;TZID=Europe/Paris:20261207T100000',
        'DTEND;TZID=Europe/Paris:20261207T120000',
        'SUMMARY;LANGUAGE=fr:Comité spécial',
        'SEQUENCE:5',
        'STATUS:TENTATIVE',
        'ATTENDEE;RSVP=TRUE;CN=Bob;PARTSTAT=NEEDS-ACTION;ROLE=REQ-PARTICIPANT:mailto:bob@example.com',
        'UID:alarm-1',
      ]));
      expect(block, isNot(anyOf(contains('RRULE'), contains('RDATE'), contains('EXDATE'))));
      expect(overrides(read(out)), hasLength(2));
    });

    test('change one again', () {
      final events = read(googleIcs);
      final o = overrides(events).single;
      final out = patch(googleIcs, [
        series(events),
        o.copyWith(start: paris(10, 27, 20), end: paris(10, 27, 21)),
      ]);
      expect(diff(googleIcs, out).added, unorderedEquals([
        ...stamps,
        'DTSTART;TZID=Europe/Paris:20261027T200000',
        'DTEND;TZID=Europe/Paris:20261027T210000',
        'SEQUENCE:2',
      ]));
      expect(out, contains('RECURRENCE-ID;TZID=Europe/Paris:20261027T183000'));
    });

    test('an all-day occurrence of a timed series keeps a timed RECURRENCE-ID', () {
      final raw = vevent('''
DTSTART;TZID=Europe/Paris:20261102T090000
DTEND;TZID=Europe/Paris:20261102T100000
RRULE:FREQ=WEEKLY
SUMMARY:Point''');
      final s = read(raw).single;
      final o = s.copyWith(
        id: 'o',
        title: 'Séminaire',
        allDay: true,
        start: DateTime(2026, 11, 9),
        end: DateTime(2026, 11, 10),
        recurrenceId: paris(11, 9, 9),
        clearRrule: true,
      );
      final out = patch(raw, [s.copyWith(exdates: [paris(11, 9, 9)]), o]);
      expect(out, contains('RECURRENCE-ID;TZID=Europe/Paris:20261109T090000'));
      expect(out, contains('DTSTART;VALUE=DATE:20261109\r\nDTEND;VALUE=DATE:20261110'));
      expect(out, isNot(contains('EXDATE')));
      final back = overrides(read(out)).single;
      expect((back.recurrenceId, back.recurrenceIdIsDate, back.allDay), (paris(11, 9, 9), false, true));

      // And back to a time.
      final timed = patch(out, [
        series(read(out)),
        back.copyWith(allDay: false, start: paris(11, 9, 14), end: paris(11, 9, 15)),
      ]);
      expect(timed, contains('RECURRENCE-ID;TZID=Europe/Paris:20261109T090000'));
      expect(timed, contains('DTSTART;TZID=Europe/Paris:20261109T140000'));
    });

    test('a timed occurrence of an all-day series keeps a RECURRENCE-ID date', () {
      final events = read(nextcloudIcs);
      final s = series(events), o = overrides(events).single;
      expect((o.recurrenceId, o.recurrenceIdIsDate), (DateTime(2026, 11, 16), true));
      final out = patch(nextcloudIcs, [
        s,
        o.copyWith(start: paris(11, 16, 19), end: paris(11, 16, 20)),
        s.copyWith(
          id: 'n',
          allDay: false,
          start: paris(12, 14, 8),
          end: paris(12, 14, 9),
          timeZone: 'Europe/Paris',
          recurrenceId: DateTime(2026, 12, 14),
          recurrenceIdIsDate: true,
          clearRrule: true,
        ),
      ]);
      expect(out, contains('RECURRENCE-ID;VALUE=DATE:20261116'));
      expect(out, contains('RECURRENCE-ID;VALUE=DATE:20261214'));
      expect(out, contains('DTSTART;TZID=Europe/Paris:20261214T080000'));
      expect(out, contains('BEGIN:VTIMEZONE'));
    });

    test('repairs an occurrence with a RECURRENCE-ID of the wrong type when it is edited', () {
      final raw = vevent('''
DTSTART;TZID=Europe/Paris:20261102T090000
DTEND;TZID=Europe/Paris:20261102T100000
RRULE:FREQ=WEEKLY
EXDATE;TZID=Europe/Paris:20261109T090000
SUMMARY:Point
END:VEVENT
BEGIN:VEVENT
UID:u
RECURRENCE-ID;VALUE=DATE:20261109
DTSTART;VALUE=DATE:20261109
SUMMARY:Séminaire''');
      final events = read(raw);
      final o = overrides(events).single;
      expect((o.recurrenceId, o.recurrenceIdIsDate), (paris(11, 9, 9), false));
      expect(unfoldLines(patch(raw, events)), unfoldLines(raw));
      final out = patch(raw, [series(events), o.copyWith(title: 'Séminaire (salle 2)')]);
      expect(out, contains('RECURRENCE-ID;TZID=Europe/Paris:20261109T090000'));
      expect(out, isNot(contains('EXDATE')));
    });
  });

  group('whole series', () {
    test('moved: modified, cancelled, excluded and added dates follow', () {
      final events = read(thunderbirdIcs);
      final s = series(events);
      final moved = editWholeSeries(
        master: s.copyWith(rdates: s.rdates),
        overrides: overrides(events),
        occurrenceStart: s.start,
        edited: s.copyWith(start: paris(11, 3, 10), end: paris(11, 3, 11, 30)),
      );
      final after = [
        moved.master.copyWith(rdates: [paris(11, 28, 16)]),
        ...moved.overrides,
      ];
      final out = patch(thunderbirdIcs, after);
      expect(out, contains('DTSTART;TZID=Europe/Paris:20261103T100000'));
      expect(out, contains('DTEND;TZID=Europe/Paris:20261103T113000'));
      expect(out, contains('RECURRENCE-ID;TZID=Europe/Paris:20261110T100000'));
      expect(out, contains('EXDATE;TZID=Europe/Paris:20261117T100000'));
      expect(out, contains('RDATE;TZID=Europe/Paris:20261128T160000'));
      final cancelled = unfoldLines(out.substring(out.lastIndexOf('BEGIN:VEVENT')));
      expect(cancelled, containsAll([
        'STATUS:CANCELLED',
        'RECURRENCE-ID;TZID=Europe/Paris:20261201T100000',
        'DTSTART;TZID=Europe/Paris:20261201T100000',
        'DTEND;TZID=Europe/Paris:20261201T113000',
      ]));
      expect('EXDATE'.allMatches(out), hasLength(1));
      expect('BEGIN:VEVENT'.allMatches(out), hasLength(3));
      final back = read(out);
      expect(series(back).exdates.toSet(), series(after).exdates.toSet());
      // The guests and the rest did not move.
      for (final line in ['ORGANIZER;', 'ATTACH;', 'X-MOZ-GENERATION:3', 'X-MOZ-CUSTOM:kept', 'TZNAME:Europe/Paris(DST)']) {
        expect(out, contains('\r\n$line'));
      }
    });

    test('moved by exactly one period: no occurrence is taken for another', () {
      final raw = vevent('''
DTSTART:20261102T090000Z
DTEND:20261102T100000Z
RRULE:FREQ=WEEKLY
SUMMARY:s
END:VEVENT
BEGIN:VEVENT
UID:u
RECURRENCE-ID:20261109T090000Z
DTSTART:20261109T110000Z
DTEND:20261109T120000Z
SUMMARY:first
X-MARK:1
END:VEVENT
BEGIN:VEVENT
UID:u
RECURRENCE-ID:20261116T090000Z
DTSTART:20261116T110000Z
DTEND:20261116T120000Z
SUMMARY:second
X-MARK:2''');
      final events = read(raw);
      DateTime later(DateTime d) => d.add(const Duration(days: 7));
      final out = patch(raw, [
        series(events).copyWith(
            start: later(series(events).start),
            end: later(series(events).end),
            exdates: series(events).exdates.map(later).toList()),
        for (final o in overrides(events)) o.copyWith(recurrenceId: later(o.recurrenceId!)),
      ]);
      final blocks = out.split('BEGIN:VEVENT');
      expect(blocks[2], allOf(contains('RECURRENCE-ID:20261116T090000Z'), contains('first'), contains('X-MARK:1')));
      expect(blocks[3], allOf(contains('RECURRENCE-ID:20261123T090000Z'), contains('second'), contains('X-MARK:2')));
    });

    test('periods keep their length', () {
      final raw = vevent('''
DTSTART:20261102T090000Z
DTEND:20261102T100000Z
RDATE;VALUE=PERIOD:20261104T090000Z/PT3H,20261105T090000Z/20261105T110000Z
RDATE:20261112T090000Z
SUMMARY:Garde''');
      final s = read(raw).single;
      expect(s.isRecurring, isTrue);
      expect(s.rdates.map((d) => d.toUtc()),
          [for (final day in [4, 5, 12]) DateTime.utc(2026, 11, day, 9)]);
      DateTime later(DateTime d) => d.add(const Duration(hours: 1));
      final out = patch(raw, [
        s.copyWith(start: later(s.start), end: later(s.end), rdates: s.rdates.map(later).toList()),
      ]);
      expect(out, contains('RDATE;VALUE=PERIOD:20261104T100000Z/PT3H'));
      expect(out, contains('RDATE;VALUE=PERIOD:20261105T100000Z/20261105T120000Z'));
      expect(out, contains('RDATE:20261112T100000Z'));
      final without = patch(raw, [s.copyWith(rdates: s.rdates.sublist(1))]);
      expect(without, contains('RDATE;VALUE=PERIOD:20261105T090000Z/20261105T110000Z\r\n'));
    });

    test('becomes all-day', () {
      final events = read(thunderbirdIcs);
      final s = series(events);
      DateTime day(DateTime d) {
        final p = tz.TZDateTime.from(d, tz.getLocation('Europe/Paris'));
        return DateTime(p.year, p.month, p.day);
      }

      final out = patch(thunderbirdIcs, [
        s.copyWith(
          allDay: true,
          start: DateTime(2026, 11, 2),
          end: DateTime(2026, 11, 3),
          exdates: s.exdates.map(day).toList(),
          rdates: s.rdates.map(day).toList(),
        ),
        for (final o in overrides(events))
          o.copyWith(recurrenceId: day(o.recurrenceId!), recurrenceIdIsDate: true),
      ]);
      expect(out, contains('DTSTART;VALUE=DATE:20261102'));
      expect(out, contains('RRULE:FREQ=WEEKLY;UNTIL=20261221\r\n'));
      expect(out, contains('EXDATE;VALUE=DATE:20261116'));
      expect(out, contains('RDATE;VALUE=DATE:20261127'));
      expect(out, contains('RECURRENCE-ID;VALUE=DATE:20261109'));
      expect(out, contains('RECURRENCE-ID;VALUE=DATE:20261130'));
      expect(out, contains('DTSTART;TZID=Europe/Paris:20261109T140000'));
    });

    test('no longer repeats', () {
      final events = read(thunderbirdIcs);
      final out = patch(thunderbirdIcs, [
        series(events).copyWith(clearRrule: true, exdates: const [], rdates: const []),
      ]);
      final block = out.substring(out.indexOf('BEGIN:VEVENT'));
      expect(block, isNot(anyOf(contains('RRULE'), contains('RDATE'), contains('EXDATE'))));
      expect('BEGIN:VEVENT'.allMatches(out), hasLength(1));
      expect(out, contains('ORGANIZER;'));
    });

    test('cut in two: each part keeps what the app does not know', () {
      final events = read(thunderbirdIcs);
      final s = series(events);
      final cut = paris(11, 23, 9);
      final split = splitSeries(
        master: s,
        overrides: overrides(events),
        occurrenceStart: cut,
        edited: s.copyWith(start: cut, end: paris(11, 23, 10), title: 'Comité (suite)'),
      );
      final old = patch(thunderbirdIcs, [split.ended.master, ...split.ended.overrides]);
      expect(old, contains('RRULE:FREQ=WEEKLY;UNTIL=20261122T225959Z'), reason: 'the day before, in Paris');
      expect(old, isNot(contains('STATUS:CANCELLED')), reason: 'after the end');
      expect(old, isNot(contains('EXDATE;TZID=Europe/Paris:20261130T090000')));
      expect(old, contains('RECURRENCE-ID;TZID=Europe/Paris:20261109T090000'));
      expect(old, contains('ORGANIZER;'));

      final following = split.following.master.copyWith(id: 'c|new-uid', remoteId: 'new-uid');
      final next = deriveIcs(thunderbirdIcs, events: [following], sources: [s], now: now);
      final lines = unfoldLines(next);
      expect(lines, containsAll([
        'UID:new-uid',
        'SUMMARY;LANGUAGE=fr:Comité (suite)',
        'DTSTART;TZID=Europe/Paris:20261123T090000',
        'EXDATE;TZID=Europe/Paris:20261130T090000',
        'ATTENDEE;RSVP=TRUE;CN=Bob;PARTSTAT=NEEDS-ACTION;ROLE=REQ-PARTICIPANT:mailto:bob@example.com',
        'TZID:Europe/Paris',
        'X-MOZ-CUSTOM:kept',
        'ACTION:EMAIL',
      ]));
      expect(next, isNot(contains('a1b2;c3')));
      expect(next, isNot(contains('SEQUENCE')));
      expect('BEGIN:VEVENT'.allMatches(next), hasLength(1));
      expect(series(read(next)).exdates, contains(paris(11, 30, 9)));
    });
  });

  group('new resource from another one', () {
    test('a series and its modified occurrences', () {
      final events = read(thunderbirdIcs);
      final copies = [
        for (final e in events) e.copyWith(id: 'd|${e.id}', calendarId: 'd', remoteId: 'copy'),
      ];
      final out = deriveIcs(thunderbirdIcs, events: copies, sources: events, now: now);
      expect('UID:copy\r\n'.allMatches(out), hasLength(2));
      expect(out, contains('RECURRENCE-ID;TZID=Europe/Paris:20261109T090000'));
      expect(out, contains('X-MOZ-GENERATION:1'));
      expect(out, contains('EXDATE;TZID=Europe/Paris:20261130T090000'), reason: 'was cancelled');
      expect(out, isNot(contains('EXDATE;TZID=Europe/Paris:20261109T090000')));
      final back = read(out);
      expect(series(back).exdates.toSet(), series(events).exdates.toSet());
      expect(series(back).rdates, series(events).rdates);
    });

    test('one occurrence becomes a single event', () {
      final s = series(read(thunderbirdIcs));
      final alone = s.copyWith(
        remoteId: 'one',
        start: paris(12, 7, 9),
        end: paris(12, 7, 10),
        clearRrule: true,
        exdates: const [],
        rdates: const [],
      );
      final out = deriveIcs(thunderbirdIcs, events: [alone], sources: [s], now: now);
      expect(out.substring(out.indexOf('BEGIN:VEVENT')),
          isNot(anyOf(contains('RRULE'), contains('RDATE'), contains('EXDATE'), contains('RECURRENCE-ID'))));
      expect(out, contains('DTSTART;TZID=Europe/Paris:20261207T090000'));
      expect(out, contains('ORGANIZER;'));

      final o = overrides(read(thunderbirdIcs)).single;
      final from = deriveIcs(thunderbirdIcs,
          events: [o.copyWith(clearRemote: true, remoteId: 'two')], sources: [o], now: now);
      expect(from, isNot(contains('RECURRENCE-ID')));
      expect(from, contains('Comité (déplacé)'));
      expect(from, contains('X-MOZ-GENERATION:1'));
    });

    test('a file sent as an invitation loses its METHOD', () {
      final e = read(outlookIcs).single;
      final out =
          deriveIcs(outlookIcs, events: [e.copyWith(remoteId: 'x')], sources: [e], now: now);
      expect(out, isNot(contains('METHOD')));
      expect(out, contains('BEGIN:VTIMEZONE\r\nTZID:Korea Standard Time'));
      expect(out, contains('X-MICROSOFT-CDO-IMPORTANCE:1'));
    });
  });

  group('when the file does not match', () {
    final event = CalendarEvent(
      id: 'c|u',
      calendarId: 'c',
      remoteId: 'u',
      title: 'Nouveau',
      start: DateTime.utc(2026, 11, 2, 9).toLocal(),
      end: DateTime.utc(2026, 11, 2, 10).toLocal(),
      timeZone: 'UTC',
    );

    test('text that is not iCalendar: the events are written from scratch', () {
      for (final raw in ['', '<html/>', 'BEGIN:VEVENT\nEND:VEVENT']) {
        final out = patchIcs(raw, before: [event], after: [event], now: now);
        expect(read(out).single.title, 'Nouveau');
        expect(read(deriveIcs(raw, events: [event], sources: [event], now: now)), hasLength(1));
      }
    });

    test('unknown event: it is added, the rest stays', () {
      final out = patchIcs(davx5Ics, before: [event], after: [event], now: now);
      expect(diff(davx5Ics, out).removed, isEmpty);
      expect(out, contains('SUMMARY:Nouveau'));
      final copy = deriveIcs(davx5Ics, events: [event], sources: [event], now: now);
      expect(read(copy).single.title, 'Nouveau');
    });

    test('an occurrence cancelled in the file can be written again', () {
      final events = read(thunderbirdIcs);
      final s = series(events);
      final o = s.copyWith(
          id: 'again',
          start: paris(11, 30, 9),
          end: paris(11, 30, 10),
          recurrenceId: paris(11, 30, 9),
          recurrenceIdIsDate: false,
          clearRrule: true);
      final out = patch(thunderbirdIcs, [s, ...overrides(events), o]);
      expect(out, isNot(contains('CANCELLED')));
      expect('RECURRENCE-ID;TZID=Europe/Paris:20261130T090000'.allMatches(out), hasLength(1));
    });

    test('versions and dates written twice', () {
      final raw = vevent('''
DTSTART;VALUE=DATE:20261102
RRULE:FREQ=DAILY
EXDATE;VALUE=DATE:20261105
EXDATE;VALUE=DATE:20261105
END:VEVENT
BEGIN:VEVENT
UID:u
RECURRENCE-ID;VALUE=DATE:20261107
DTSTART;VALUE=DATE:20261108
SUMMARY:ancien
END:VEVENT
BEGIN:VEVENT
UID:u
RECURRENCE-ID;VALUE=DATE:20261107
DTSTART;VALUE=DATE:20261109
SUMMARY:nouveau''');
      final all = read(raw);
      expect(unfoldLines(patch(raw, all)), unfoldLines(raw));
      final last = overrides(all).last;
      final out = patchIcs(raw,
          before: [series(all), last],
          after: [series(all), last.copyWith(title: 'corrigé')],
          now: now);
      expect(out, isNot(contains('ancien')));
      expect(overrides(read(out)).single.title, 'corrigé');
    });

    test('no event at all is an error', () {
      expect(() => patchIcs(davx5Ics, before: read(davx5Ics), after: const []), throwsArgumentError);
      expect(() => deriveIcs(davx5Ics, events: const [], sources: const []), throwsArgumentError);
    });
  });
}

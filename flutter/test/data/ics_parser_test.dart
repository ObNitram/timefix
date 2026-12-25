import 'package:flutter_test/flutter_test.dart';
import 'package:timefix/core/date_utils.dart';
import 'package:timefix/data/ical/ical_service.dart';
import 'package:timefix/data/ical/ics_parser.dart';
import 'package:timefix/domain/models.dart';
import 'package:timefix/domain/recurrence.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import 'ics_fixtures.dart';

const sample = 'BEGIN:VCALENDAR\r\n'
    'VERSION:2.0\r\n'
    'PRODID:-//Test//EN\r\n'
    'X-WR-CALNAME:Équipe\r\n'
    'X-WR-TIMEZONE:Europe/Paris\r\n'
    'BEGIN:VTIMEZONE\r\n'
    'TZID:Europe/Paris\r\n'
    'BEGIN:STANDARD\r\n'
    'DTSTART:19701025T030000\r\n'
    'END:STANDARD\r\n'
    'END:VTIMEZONE\r\n'
    'BEGIN:VEVENT\r\n'
    'UID:weekly@test\r\n'
    'DTSTART;TZID=Europe/Paris:20261102T090000\r\n'
    'DTEND;TZID=Europe/Paris:20261102T100000\r\n'
    'RRULE:FREQ=WEEKLY;BYDAY=MO;UNTIL=20261130T225959Z\r\n'
    'EXDATE;TZID=Europe/Paris:20261116T090000\r\n'
    'SUMMARY:Réunion\\, hebdo\r\n'
    'DESCRIPTION:Ligne 1\\nLigne 2 avec un texte très long qui est replié sur \r\n'
    ' plusieurs lignes\r\n'
    'LOCATION:Salle "A"\r\n'
    'END:VEVENT\r\n'
    'BEGIN:VEVENT\r\n'
    'UID:weekly@test\r\n'
    'RECURRENCE-ID;TZID=Europe/Paris:20261109T090000\r\n'
    'DTSTART;TZID=Europe/Paris:20261109T140000\r\n'
    'DTEND;TZID=Europe/Paris:20261109T150000\r\n'
    'SUMMARY:Réunion déplacée\r\n'
    'END:VEVENT\r\n'
    'BEGIN:VEVENT\r\n'
    'UID:holiday@test\r\n'
    'DTSTART;VALUE=DATE:20261111\r\n'
    'SUMMARY:Armistice\r\n'
    'END:VEVENT\r\n'
    'BEGIN:VEVENT\r\n'
    'UID:utc@test\r\n'
    'DTSTART:20261106T120000Z\r\n'
    'DURATION:PT1H30M\r\n'
    'SUMMARY:UTC\r\n'
    'END:VEVENT\r\n'
    'BEGIN:VEVENT\r\n'
    'UID:cancelled@test\r\n'
    'DTSTART:20261106T120000Z\r\n'
    'STATUS:CANCELLED\r\n'
    'SUMMARY:Annulé\r\n'
    'END:VEVENT\r\n'
    'BEGIN:VEVENT\r\n'
    'UID:windows@test\r\n'
    'DTSTART;TZID="Romance Standard Time":20261106T080000\r\n'
    'DTEND;TZID="Romance Standard Time":20261106T083000\r\n'
    'SUMMARY:Outlook\r\n'
    'END:VEVENT\r\n'
    'END:VCALENDAR\r\n';

void main() {
  setUpAll(() => tzdata.initializeTimeZones());

  test('parses calendar properties and events', () {
    final cal = IcsParser().parse(sample);
    expect(cal.name, 'Équipe');
    expect(cal.timeZone, 'Europe/Paris');
    expect(cal.events, hasLength(6));

    final weekly = cal.events.first;
    expect(weekly.summary, 'Réunion, hebdo');
    expect(weekly.description, 'Ligne 1\nLigne 2 avec un texte très long qui est replié sur plusieurs lignes');
    expect(weekly.location, 'Salle "A"');
    expect(weekly.start.toUtc(), DateTime.utc(2026, 11, 2, 8));
    expect(weekly.timeZone, 'Europe/Paris');
    expect(weekly.exdates.single.toUtc(), DateTime.utc(2026, 11, 16, 8));

    final holiday = cal.events.firstWhere((e) => e.uid == 'holiday@test');
    expect(holiday.allDay, isTrue);
    expect(holiday.start, DateTime(2026, 11, 11));
    expect(holiday.end, DateTime(2026, 11, 12));

    final utc = cal.events.firstWhere((e) => e.uid == 'utc@test');
    expect(utc.end.difference(utc.start), const Duration(minutes: 90));

    final windows = cal.events.firstWhere((e) => e.uid == 'windows@test');
    expect(windows.start.toUtc(), DateTime.utc(2026, 11, 6, 7));
  });

  test('converts to events with overrides and cancellations', () {
    final cal = IcsParser().parse(sample);
    final events = IcalService.toEvents(cal, 'cal');
    expect(events.where((e) => e.title == 'Annulé'), isEmpty);
    final master = events.firstWhere((e) => e.title == 'Réunion, hebdo');
    expect(master.isRecurring, isTrue);
    expect(master.exdates, hasLength(2)); // EXDATE + RECURRENCE-ID override

    const expander = RecurrenceExpander();
    final occ = expander.occurrences(
        master, DateRange(DateTime(2026, 11, 1), DateTime(2026, 12, 31)));
    // 2, 9 (moved), 16 (excluded), 23, 30 → 2, 23, 30
    expect(occ.map((o) => o.$1.toUtc().day), [2, 23, 30]);

    final moved = events.firstWhere((e) => e.title == 'Réunion déplacée');
    expect(moved.isRecurring, isFalse);
    expect(tz.TZDateTime.from(moved.start, tz.getLocation('Europe/Paris')).hour, 14);
  });

  test('rejects non calendar content', () {
    expect(() => IcsParser().parse('<html></html>'),
        throwsA(isA<IcsParseException>()));
  });

  test('normalizes subscription URLs', () {
    expect(IcalService.normalizeUrl('webcal://example.com/a.ics').toString(),
        'https://example.com/a.ics');
    expect(IcalService.normalizeUrl('example.com/a.ics').scheme, 'https');
    expect(() => IcalService.normalizeUrl('ftp://x'), throwsA(isA<IcalFetchException>()));
  });

  test('parses durations', () {
    expect(IcsParser.parseDuration('P1W'), const Duration(days: 7));
    expect(IcsParser.parseDuration('-PT15M'), const Duration(minutes: -15));
    expect(IcsParser.parseDuration('P1DT2H'), const Duration(days: 1, hours: 2));
  });

  test('a series in UTC (Z) repeats at the same UTC time, whatever the zones', () {
    tzdata.initializeTimeZones();
    const ics = 'BEGIN:VCALENDAR\r\nX-WR-TIMEZONE:Europe/Paris\r\n'
        'BEGIN:VEVENT\r\nUID:utc@test\r\nDTSTART:20260105T090000Z\r\nDTEND:20260105T100000Z\r\n'
        'RRULE:FREQ=WEEKLY\r\nSUMMARY:UTC\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n';
    final event = IcalService.toEvents(IcsParser().parse(ics), 'c').single;
    expect(event.timeZone, 'UTC');
    final summer = const RecurrenceExpander()
        .occurrences(event, DateRange(DateTime.utc(2026, 7, 1), DateTime.utc(2026, 7, 8)))
        .single;
    expect(summer.$1.toUtc(), DateTime.utc(2026, 7, 6, 9));
  });

  List<CalendarEvent> events(String body, {Set<String> selfAddresses = const {}}) => IcalService.toEvents(
      IcsParser(defaultLocation: tz.getLocation('Europe/Paris'))
          .parse('BEGIN:VCALENDAR\nVERSION:2.0\n${body.trim()}\nEND:VCALENDAR\n'),
      'c',
      selfAddresses: selfAddresses);

  group('added dates (RDATE)', () {
    test('lists, zones and periods', () {
      final e = events('''
BEGIN:VEVENT
UID:garde
DTSTART;TZID=Europe/Paris:20261102T090000
DTEND;TZID=Europe/Paris:20261102T100000
RDATE;TZID=Europe/Paris:20261104T090000,20261112T140000
RDATE;TZID=Asia/Tokyo:20261113T090000
RDATE:20261114T080000Z
RDATE;VALUE=PERIOD:20261115T080000Z/PT3H,20261116T080000Z/20261116T100000Z
RDATE;VALUE=DATE:20261117
RDATE:nonsense
END:VEVENT''').single;
      expect(e.isRecurring, isTrue);
      expect(e.rrule, isNull);
      expect(e.rdates.map((d) => d.toUtc()), [
        DateTime.utc(2026, 11, 4, 8),
        DateTime.utc(2026, 11, 12, 13),
        DateTime.utc(2026, 11, 13),
        for (final day in [14, 15, 16, 17]) DateTime.utc(2026, 11, day, 8),
      ]);
    });

    test('days', () {
      final e = events('''
BEGIN:VEVENT
UID:marche
DTSTART;VALUE=DATE:20261102
RDATE;VALUE=DATE:20261104,20261112
RDATE:20261120T100000
END:VEVENT''').single;
      expect(e.rdates, [DateTime(2026, 11, 4), DateTime(2026, 11, 12), DateTime(2026, 11, 20)]);
    });
  });

  group('modified occurrences', () {
    test('RECURRENCE-ID keeps the type of the start of the series', () {
      final list = events('''
BEGIN:VEVENT
UID:s
RECURRENCE-ID;TZID=Europe/Paris:20261109T090000
DTSTART;VALUE=DATE:20261109
SUMMARY:Séminaire
END:VEVENT
BEGIN:VEVENT
UID:s
DTSTART;TZID=Europe/Paris:20261102T090000
RRULE:FREQ=WEEKLY
SUMMARY:Point
END:VEVENT''');
      final o = list.singleWhere((e) => e.recurrenceId != null);
      expect((o.allDay, o.recurrenceIdIsDate, o.recurrenceIdAllDay), (true, false, false));
      expect(o.recurrenceId!.toUtc(), DateTime.utc(2026, 11, 9, 8));
      expect(list.singleWhere((e) => e.recurrenceId == null).exdates, [o.recurrenceId]);
    });

    test('without its series', () {
      final o = events('''
BEGIN:VEVENT
UID:s
RECURRENCE-ID;VALUE=DATE:20261109
DTSTART;TZID=Europe/Paris:20261109T090000
END:VEVENT''').single;
      expect((o.recurrenceId, o.recurrenceIdIsDate, o.allDay), (DateTime(2026, 11, 9), true, false));
    });

    test('cancelled without a start', () {
      final e = events('''
BEGIN:VEVENT
UID:s
DTSTART:20261102T090000Z
RRULE:FREQ=WEEKLY
END:VEVENT
BEGIN:VEVENT
UID:s
RECURRENCE-ID:20261109T090000Z
STATUS:Cancelled
END:VEVENT''').single;
      expect(e.exdates.single.toUtc(), DateTime.utc(2026, 11, 9, 9));
    });
  });

  test('ends of another type than the start', () {
    DateTime end(String lines) => events('BEGIN:VEVENT\nUID:u\n$lines\nEND:VEVENT').single.end;
    expect(end('DTSTART;VALUE=DATE:20261102\nDTEND:20261103T120000'), DateTime(2026, 11, 4));
    expect(end('DTSTART;VALUE=DATE:20261102\nDTEND:20261103T000000'), DateTime(2026, 11, 3));
    expect(end('DTSTART;VALUE=DATE:20261102\nDTEND;VALUE=DATE:20261102'), DateTime(2026, 11, 3));
    expect(end('DTSTART:20261102T090000Z\nDTEND;VALUE=DATE:20261103').toUtc(), DateTime.utc(2026, 11, 3));
    expect(end('DTSTART:20261102T090000Z\nDTEND:20261102T080000Z').toUtc(), DateTime.utc(2026, 11, 2, 9));
    expect(end('DTSTART:20261102T090000Z').toUtc(), DateTime.utc(2026, 11, 2, 9));
  });

  group('guests', () {
    test('organizer first, answers, rooms left out', () {
      final e = events(appleIcs.replaceAll('\r\n', '\n').split('END:VTIMEZONE\n')[1].split('END:VCALENDAR')[0],
              selfAddresses: {'BOB@example.com'})
          .single;
      expect(e.attendees, hasLength(2));
      final [alice, bob] = e.attendees;
      expect((alice.email, alice.name, alice.status, alice.isOrganizer, alice.isSelf),
          ('alice@example.com', 'Alice', AttendeeStatus.accepted, true, false));
      expect((bob.email, bob.name, bob.status, bob.isOrganizer, bob.isSelf),
          ('Bob@Example.com', 'Bob "Bobby" Martin', AttendeeStatus.declined, false, true));
      expect(e.selfResponse, AttendeeStatus.declined);
    });

    test('an organizer who is not in the list, and every answer', () {
      final e = events('''
BEGIN:VEVENT
UID:u
DTSTART:20261102T090000Z
ORGANIZER:MAILTO:chef@example.com
ATTENDEE;PARTSTAT=TENTATIVE:mailto:a@example.com
ATTENDEE:mailto:b@example.com
ATTENDEE;PARTSTAT=DELEGATED;DELEGATED-TO="mailto:d@example.com":mailto:c@example.com
ATTENDEE;PARTSTAT=accepted;CN=:mailto:d@example.com
ATTENDEE:urn:uuid:1234
END:VEVENT''').single;
      expect([for (final a in e.attendees) (a.email, a.status, a.isOrganizer)], [
        ('chef@example.com', AttendeeStatus.accepted, true),
        ('a@example.com', AttendeeStatus.tentative, false),
        ('b@example.com', AttendeeStatus.needsAction, false),
        ('c@example.com', AttendeeStatus.declined, false),
        ('d@example.com', AttendeeStatus.accepted, false),
      ]);
      expect(e.attendees.map((a) => a.name), everyElement(isNull));
      expect(e.selfResponse, isNull);
    });
  });

  test('a large calendar is read quickly', () {
    final body = StringBuffer();
    for (var i = 0; i < 5000; i++) {
      final day = DateTime.utc(2020, 1, 1 + i % 2500);
      final date = '${day.year}${'${day.month}'.padLeft(2, '0')}${'${day.day}'.padLeft(2, '0')}';
      body.write('BEGIN:VEVENT\nUID:$i@example.com\nDTSTART;TZID=Bureau:${date}T090000\n'
          'DTEND;TZID=Bureau:${date}T100000\nSUMMARY:Réunion $i\nDESCRIPTION:${'texte ' * 20}\n'
          'ATTENDEE;CN=Bob;PARTSTAT=ACCEPTED:mailto:bob@example.com\nEND:VEVENT\n');
    }
    body.write('BEGIN:VTIMEZONE\nTZID:Bureau\nBEGIN:STANDARD\nDTSTART:16010101T000000\n'
        'TZOFFSETFROM:+0900\nTZOFFSETTO:+0900\nEND:STANDARD\nEND:VTIMEZONE');
    final list = events(body.toString());
    expect(list, hasLength(5000));
    expect(list.last.start.toUtc().hour, 0);
  }, timeout: const Timeout(Duration(seconds: 30)));
}

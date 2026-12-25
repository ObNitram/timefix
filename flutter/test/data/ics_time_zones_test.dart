import 'package:flutter_test/flutter_test.dart';
import 'package:timefix/data/ical/ics_document.dart';
import 'package:timefix/data/ical/ics_parser.dart';
import 'package:timefix/data/ical/ics_time_zone_writer.dart';
import 'package:timefix/data/ical/ics_time_zones.dart';
import 'package:timefix/data/ical/windows_zones.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

String observance(String kind, String start, String from, String to, [String rule = '']) =>
    'BEGIN:$kind\r\nDTSTART:$start\r\nTZOFFSETFROM:$from\r\nTZOFFSETTO:$to\r\n'
    '${rule.isEmpty ? '' : 'RRULE:$rule\r\n'}END:$kind\r\n';

String definition(String tzid, String observances, {String extra = ''}) =>
    'BEGIN:VTIMEZONE\r\nTZID:$tzid\r\n$extra${observances}END:VTIMEZONE\r\n';

/// European rules, the way Outlook writes them.
final european = observance('STANDARD', '16010101T030000', '+0200', '+0100', 'FREQ=YEARLY;BYDAY=-1SU;BYMONTH=10') +
    observance('DAYLIGHT', '16010101T020000', '+0100', '+0200', 'FREQ=YEARLY;BYDAY=-1SU;BYMONTH=3');

IcsEvent read(String start, {String zones = '', String calendar = '', String device = 'Europe/Paris'}) =>
    IcsParser(defaultLocation: tz.getLocation(device))
        .parse('BEGIN:VCALENDAR\r\n${calendar}BEGIN:VEVENT\r\nUID:u\r\n$start\r\nDURATION:PT1H\r\nEND:VEVENT\r\n'
            '${zones}END:VCALENDAR\r\n')
        .events
        .single;

void main() {
  setUpAll(() => tzdata.initializeTimeZones());

  group('Windows names', () {
    test('all stand for a zone that exists', () {
      expect(windowsZones.length, greaterThan(140));
      for (final MapEntry(key: windows, value: iana) in windowsZones.entries) {
        expect(windows, windows.toLowerCase());
        expect(tz.timeZoneDatabase.locations, contains(iana), reason: windows);
      }
    });

    for (final (name, iana, utcHour) in [
      ('Korea Standard Time', 'Asia/Seoul', 8),
      ('Israel Standard Time', 'Asia/Jerusalem', 15),
      ('Turkey Standard Time', 'Europe/Istanbul', 14),
      ('SE Asia Standard Time', 'Asia/Bangkok', 10),
      ('Egypt Standard Time', 'Africa/Cairo', 15),
      ('E. Australia Standard Time', 'Australia/Brisbane', 7),
      ('romance standard time', 'Europe/Paris', 16),
      ('Pacific', 'America/Los_Angeles', 25),
    ]) {
      test(name, () {
        final e = read('DTSTART;TZID=$name:20261110T170000');
        expect(e.timeZone, iana);
        expect(e.start.toUtc(), DateTime.utc(2026, 11, 10, utcHour));
      });
    }
  });

  group('names of other programs', () {
    for (final (tzid, iana) in [
      ('/mozilla.org/20050126_1/Europe/Paris', 'Europe/Paris'),
      ('/freeassociation.sourceforge.net/America/Argentina/Buenos_Aires', 'America/Argentina/Buenos_Aires'),
      ('/Europe/Stockholm', 'Europe/Stockholm'),
      ('tzone://Microsoft/Utc', 'UTC'),
      ('UTC', 'UTC'),
      ('GMT+0530', 'UTC'),
      ('GMT-0300', 'Etc/GMT+3'),
    ]) {
      test(tzid, () => expect(read('DTSTART;TZID=$tzid:20261110T170000').timeZone, iana));
    }

    test('the label Windows shows, quoted or not', () {
      for (final tzid in [
        '"(UTC+01:00) Brussels, Copenhagen, Madrid, Paris"',
        '(UTC+01:00) Brussels, Copenhagen, Madrid, Paris',
      ]) {
        final winter = read('DTSTART;TZID=$tzid:20261110T170000', device: 'Asia/Tokyo');
        expect(winter.start.toUtc(), DateTime.utc(2026, 11, 10, 16));
        final summer = read('DTSTART;TZID=$tzid:20260710T170000', device: 'Asia/Tokyo');
        expect(summer.start.toUtc(), DateTime.utc(2026, 7, 10, 15));
      }
    });
  });

  group('the definition in the file', () {
    test('may come after the event, and tells the zone of an unknown name', () {
      final korea = read('DTSTART;TZID=Bureau de Séoul:20261110T170000',
          zones: definition('Bureau de Séoul', observance('STANDARD', '16010101T000000', '+0900', '+0900')));
      expect(korea.start.toUtc(), DateTime.utc(2026, 11, 10, 8));
      final location = tz.getLocation(korea.timeZone!);
      expect(tz.TZDateTime(location, 2026, 7, 1).timeZoneOffset, const Duration(hours: 9));
    });

    test('the zones of the calendar and of the device come first', () {
      final zones = definition('Customized Time Zone', european);
      const start = 'DTSTART;TZID=Customized Time Zone:20260710T170000';
      expect(read(start, zones: zones).timeZone, 'Europe/Paris');
      expect(read(start, zones: zones, device: 'Europe/Berlin').timeZone, 'Europe/Berlin');
      expect(
          read(start, zones: zones, calendar: 'X-WR-TIMEZONE:Europe/Madrid\r\n').timeZone, 'Europe/Madrid');
      final abroad = read(start, zones: zones, device: 'America/New_York');
      expect(abroad.start.toUtc(), DateTime.utc(2026, 7, 10, 15));
      expect(
          tz.TZDateTime(tz.getLocation(abroad.timeZone!), 2026, 12, 1).timeZoneOffset, const Duration(hours: 1));
    });

    test('X-LIC-LOCATION names it', () {
      final e = read('DTSTART;TZID=Heure:20260710T170000',
          zones: definition('Heure', european, extra: 'X-LIC-LOCATION:Europe/Rome\r\n'));
      expect(e.timeZone, 'Europe/Rome');
    });

    test('a name with a comma is escaped in the definition only', () {
      final e = read('DTSTART;TZID="Séoul, Corée":20261110T170000',
          zones: definition(r'Séoul\, Corée', observance('STANDARD', '16010101T000000', '+0900', '+0900')));
      expect(e.start.toUtc(), DateTime.utc(2026, 11, 10, 8));
    });

    test('an offset that no zone has still gives the right instant', () {
      final e = read('DTSTART;TZID=Bateau:20261110T170000',
          zones: definition('Bateau', observance('STANDARD', '16010101T000000', '+0117', '+0117')));
      expect(e.start.toUtc(), DateTime.utc(2026, 11, 10, 15, 43));
      expect(e.timeZone, 'UTC');
    });

    test('rules that no country has: right today, whatever the rest of the year', () {
      final zones = definition(
          'Demi',
          observance('STANDARD', '20000901T000000', '+0200', '+0100', 'FREQ=YEARLY;BYMONTH=9;BYMONTHDAY=1') +
              observance('DAYLIGHT', '20000601T000000', '+0100', '+0200', 'FREQ=YEARLY;BYMONTH=6;BYMONTHDAY=1'));
      expect(read('DTSTART;TZID=Demi:20260710T170000', zones: zones).start.toUtc(), DateTime.utc(2026, 7, 10, 15));
      expect(read('DTSTART;TZID=Demi:20261010T170000', zones: zones).start.toUtc(), DateTime.utc(2026, 10, 10, 16));
    });
  });

  test('all the dates of a series are read in the same zone', () {
    final cal = IcsParser(defaultLocation: tz.getLocation('Asia/Tokyo')).parse('BEGIN:VCALENDAR\r\n'
        'BEGIN:VEVENT\r\nUID:u\r\nRECURRENCE-ID;TZID=X:20261207T090000\r\n'
        'DTSTART;TZID=X:20261207T100000\r\nEND:VEVENT\r\n'
        'BEGIN:VEVENT\r\nUID:u\r\nDTSTART;TZID=X:20260706T090000\r\nRRULE:FREQ=WEEKLY\r\n'
        'EXDATE:20260713T090000\r\nEXDATE;VALUE=DATE:20260720\r\nEND:VEVENT\r\n'
        '${definition('X', european)}END:VCALENDAR\r\n');
    expect(cal.events.first.recurrenceId!.toUtc(), DateTime.utc(2026, 12, 7, 8));
    expect(cal.events.last.exdates.map((d) => d.toUtc()),
        [DateTime.utc(2026, 7, 13, 7), DateTime.utc(2026, 7, 20, 7)]);
  });

  group('written definitions', () {
    test('match the clocks of every kind of zone', () {
      for (final name in [
        'Europe/Paris', 'America/New_York', 'Asia/Tokyo', 'Asia/Kolkata', 'Australia/Lord_Howe', //
        'Africa/Casablanca', 'Africa/Cairo', 'Asia/Jerusalem', 'America/Santiago', 'Pacific/Auckland',
        'America/Nuuk', 'Europe/Istanbul', 'Asia/Gaza', 'America/St_Johns', 'Etc/GMT-3',
      ]) {
        final location = tz.getLocation(name);
        for (final from in [DateTime.utc(1995, 6), DateTime.utc(2026, 3)]) {
          final rules = IcsZoneRules.read(timeZoneComponent(name, location,
              from: from, to: from.add(const Duration(days: 3650))))!;
          for (var h = 0; h < 3650 * 24; h += 17) {
            final at = from.add(Duration(hours: h)).millisecondsSinceEpoch;
            final offset = location.timeZone(at).offset;
            const margin = 3 * 3600 * 1000;
            // An hour that exists twice has two offsets.
            if (location.timeZone(at - margin).offset != offset || location.timeZone(at + margin).offset != offset) {
              continue;
            }
            final wall = DateTime.fromMillisecondsSinceEpoch(at, isUtc: true).add(offset);
            expect(rules.offsetAt(wall), offset, reason: '$name $wall');
          }
        }
      }
    });

    test('use a rule when the zone follows one', () {
      final paris = timeZoneComponent('Europe/Paris', tz.getLocation('Europe/Paris'),
          from: DateTime.utc(2026), to: DateTime.utc(2036));
      expect(paris.lines, containsAllInOrder(['BEGIN:DAYLIGHT', 'RRULE:FREQ=YEARLY;BYMONTH=3;BYDAY=-1SU']));
      expect(paris.lines, containsAllInOrder(['BEGIN:STANDARD', 'RRULE:FREQ=YEARLY;BYMONTH=10;BYDAY=-1SU']));
      expect(paris.lines, isNot(contains(startsWith('RDATE'))));
      final tokyo = timeZoneComponent('Asia/Tokyo', tz.getLocation('Asia/Tokyo'),
          from: DateTime.utc(2026), to: DateTime.utc(2036));
      expect(tokyo.lines.where((l) => l.startsWith('BEGIN:')), ['BEGIN:VTIMEZONE', 'BEGIN:STANDARD']);
    });
  });

  test('the definition of another client is never added twice', () {
    final doc = IcsDocument.parse('BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nUID:u\r\n'
        'DTSTART;TZID="Séoul, Corée":20261110T170000\r\nDTEND;TZID=Europe/Paris:20261110T110000\r\n'
        'END:VEVENT\r\n${definition(r'Séoul\, Corée', observance('STANDARD', '16010101T000000', '+0900', '+0900'))}'
        'END:VCALENDAR\r\n');
    addMissingTimeZones(doc.calendars.single, now: DateTime.utc(2026, 12));
    expect(doc.calendars.single.components('VTIMEZONE').map((c) => c.property('TZID')!.value),
        unorderedEquals(['Europe/Paris', r'Séoul\, Corée']));
  });
}

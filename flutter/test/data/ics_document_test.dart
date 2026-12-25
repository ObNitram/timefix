import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:timefix/data/ical/ics_document.dart';

import 'ics_fixtures.dart';

void main() {
  group('tree', () {
    for (final MapEntry(key: client, value: ics) in icsFixtures.entries) {
      test('writes $client back line for line', () {
        final out = IcsDocument.parse(ics).toString();
        expect(unfoldLines(out), unfoldLines(ics));
        expect(IcsDocument.parse(out).toString(), out);
        for (final line in out.split('\r\n')) {
          expect(utf8.encode(line).length, lessThanOrEqualTo(75));
        }
      });
    }

    test('accepts what feeds get wrong', () {
      final doc = IcsDocument.parse('\uFEFFbegin:vcalendar\rVERSION:2.0\n\n'
          'BEGIN:VEVENT \nSUMMARY:a\nBEGIN:VALARM\nACTION:DISPLAY\nEND:VEVENT\nEND:NOTHING\n'
          'X-AFTER:1\nend:VCALENDAR');
      final calendar = doc.calendars.single;
      expect(calendar.property('X-AFTER')?.value, '1', reason: 'END:VEVENT closes the alarm too');
      final event = calendar.components('VEVENT').single;
      expect(event.components('VALARM').single.property('ACTION')?.value, 'DISPLAY');
      expect(doc.toString(), endsWith('END:VALARM\r\nEND:VEVENT\r\nX-AFTER:1\r\nEND:vcalendar\r\n'));
    });

    test('new lines go next to those they belong with, alarms stay last', () {
      final e = IcsDocument.parse('BEGIN:VEVENT\nUID:u\nRRULE:FREQ=DAILY\nSUMMARY:a\n'
              'BEGIN:VALARM\nEND:VALARM\nEND:VEVENT')
          .nodes
          .single as IcsComponent;
      e
        ..addLine('EXDATE:1', after: ['EXDATE', 'RRULE'])
        ..addLine('EXDATE:2', after: ['EXDATE', 'RRULE'])
        ..setLine('LOCATION', 'LOCATION:x')
        ..setLine('SUMMARY', 'SUMMARY:b');
      expect(e.lines, [
        'BEGIN:VEVENT', 'UID:u', 'RRULE:FREQ=DAILY', 'EXDATE:1', 'EXDATE:2', 'SUMMARY:b', 'LOCATION:x', //
        'BEGIN:VALARM', 'END:VALARM', 'END:VEVENT',
      ]);
      final copy = e.clone()..setLine('UID', null);
      copy.components('VALARM').single.setLine('ACTION', 'ACTION:AUDIO');
      expect(e.lines, contains('UID:u'));
      expect(e.lines, isNot(contains('ACTION:AUDIO')));
    });
  });

  group('property', () {
    test('quoted parameters may contain separators', () {
      final p = IcsProperty.parse(
          'ATTENDEE;CN="Durand; Alice: chef";X-A=b;TZID="(UTC+01:00) Paris":mailto:a@example.com')!;
      expect(p.name, 'ATTENDEE');
      expect(p.param('CN'), 'Durand; Alice: chef');
      expect(p.param('TZID'), '(UTC+01:00) Paris');
      expect(p.value, 'mailto:a@example.com');
      expect(p.paramsExcept({'TZID'}), ['CN="Durand; Alice: chef"', 'X-A=b']);
      expect(p.withValue('x'), endsWith('(UTC+01:00) Paris":x'));
    });

    test('odd lines', () {
      expect(IcsProperty.parse('no colon'), isNull);
      expect(IcsProperty.parse('SUMMARY;X="never closed:text')?.value, 'text');
      expect(IcsProperty.parse('summary;language=fr:')!.param('LANGUAGE'), 'fr');
      expect(IcsProperty.parse('X-A;FLAG:v')?.params, isEmpty);
    });
  });

  group('text', () {
    test('every kind of line break becomes one that iCalendar knows', () {
      // Word pastes vertical tabs.
      expect(escapeText('a\u000Bb'), r'a\nb');
      expect(escapeText('a\rb\r\nc\nd\u000Ce\u0085f\u2028g\u2029h'), r'a\nb\nc\nd\ne\nf\ng\nh');
    });

    test('what XML does not allow is removed, the rest is kept', () {
      expect(escapeText('a\u0000\u0007\u001B\u007F\uFFFE\uFFFFb\tc'), 'ab\tc');
      expect(escapeText('a\uD83Db\uDE00c \u{1F600}'), 'abc \u{1F600}');
      final doc = IcsDocument.parse('BEGIN:VCALENDAR\r\nX-OLD:a\u000Bb\u0001\r\nEND:VCALENDAR');
      expect(doc.toString(), contains('X-OLD:ab\r\n'));
    });

    test('escaping is undone when reading', () {
      expect(escapeText(r'a\n;b,c"d'), r'a\\n\;b\,c"d');
      expect(unescapeText(r'a\\n\;b\,c\Nd\'), 'a\\n;b,c\nd\\');
      final random = Random(1);
      const alphabet = ['\\', 'n', 'N', ';', ',', '\n', '"', ':', 'é', '€', '\u{1F600}', ' ', '\t', 'a'];
      for (var i = 0; i < 500; i++) {
        final text = [for (var j = random.nextInt(200); j > 0; j--) alphabet[random.nextInt(alphabet.length)]].join();
        final line = 'DESCRIPTION:${escapeText(text)}';
        final folded = foldLine(line);
        for (final part in folded.split('\r\n')) {
          expect(utf8.encode(part).length, lessThanOrEqualTo(75));
          expect(part, isNot(contains('\uFFFD')));
        }
        expect(unfoldLines(folded).single, line);
        expect(unescapeText(IcsProperty.parse(line)!.value), text);
      }
    });

    test('a huge folded line is read in linear time', () {
      final line = 'ATTACH;ENCODING=BASE64:${'QUJD' * 500000}';
      final folded = foldLine(line);
      expect(unfoldLines(folded).single.length, line.length);
    }, timeout: const Timeout(Duration(seconds: 30)));
  });
}

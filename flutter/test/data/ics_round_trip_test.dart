import 'dart:math';

import 'package:flutter/material.dart' show Color;
import 'package:flutter_test/flutter_test.dart';
import 'package:timefix/core/date_utils.dart';
import 'package:timefix/data/ical/ical_service.dart';
import 'package:timefix/data/ical/ics_document.dart';
import 'package:timefix/data/ical/ics_parser.dart';
import 'package:timefix/data/ical/ics_patcher.dart';
import 'package:timefix/data/ical/ics_writer.dart';
import 'package:timefix/domain/models.dart';
import 'package:timefix/domain/reminders.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

/// Whatever the events and the changes, reading what was written gives them
/// back, and nothing another client wrote is lost.
const _rounds = 400;

final _now = DateTime.utc(2026, 12, 1);

const _zones = ['Europe/Paris', 'America/New_York', 'Asia/Kolkata', 'Australia/Lord_Howe', 'UTC'];
const _texts = ['Réunion', r'a;b,c\d', 'ligne 1\nligne 2', '"cité" : x', '\u{1F600}\u{1F468}', 'é ', 'n\\n'];
const _rules = [
  'FREQ=DAILY',
  'FREQ=WEEKLY;BYDAY=MO,TH',
  'FREQ=MONTHLY;BYMONTHDAY=15;COUNT=12',
  'FREQ=WEEKLY;INTERVAL=2',
];

/// Lines the app does not know, which must survive every change.
const _foreign = [
  'ORGANIZER;CN="Durand; Alice":mailto:alice@example.com',
  'ATTENDEE;PARTSTAT=TENTATIVE;CN=Bob:mailto:bob@example.com',
  'STATUS:TENTATIVE',
  r'CATEGORIES:Travail,Cli\,ent',
  'X-VENDOR;P="a:b;c":  keep  me  ',
  'ATTACH:https://example.com/a?b=c;d',
];

class _Generator {
  _Generator(int seed) : random = Random(seed);

  final Random random;

  T pick<T>(List<T> of) => of[random.nextInt(of.length)];
  bool get maybe => random.nextBool();
  String get text => [for (var i = random.nextInt(8); i >= 0; i--) pick(_texts)].join(' ').trim();

  /// Days in the middle of the day, away from the hours that do not exist.
  CalendarEvent times(CalendarEvent e, DateTime day) {
    if (e.allDay) {
      final start = DateTime(day.year, day.month, day.day);
      return e.copyWith(start: start, end: addDays(start, 1 + random.nextInt(4)));
    }
    final start = at(e, day, 8 + random.nextInt(10), random.nextInt(12) * 5);
    return e.copyWith(start: start, end: start.add(Duration(minutes: random.nextInt(40) * 5)));
  }

  /// [day] at [hour] in the zone of [e].
  DateTime at(CalendarEvent e, DateTime day, int hour, int minute) => DateTime.fromMillisecondsSinceEpoch(
      tz.TZDateTime(tz.getLocation(e.timeZone!), day.year, day.month, day.day, hour, minute)
          .millisecondsSinceEpoch);

  /// The date [days] after the start of [e], at the same time of the day.
  DateTime later(CalendarEvent e, int days) {
    if (e.allDay) return addDays(e.start, days);
    final s = tz.TZDateTime.from(e.start, tz.getLocation(e.timeZone!));
    return at(e, DateTime.utc(s.year, s.month, s.day + days), s.hour, s.minute);
  }

  List<Reminder> get reminders => Reminder.normalize([
        for (var i = random.nextInt(4); i > 0; i--)
          Reminder(pick([0, 5, 10, 90, 1440, -480, 2880]), pick(ReminderType.values)),
      ]);

  CalendarEvent content(CalendarEvent e) => e.copyWith(
        title: text,
        description: maybe ? text : '',
        location: maybe ? text : '',
        reminders: reminders,
        color: Color(0xFF000000 | random.nextInt(0x1000000)),
        clearColor: maybe,
      );

  /// A single event, or a series with modified occurrences.
  List<CalendarEvent> resource(String uid) {
    final series = maybe;
    final day = DateTime.utc(2026, 1 + random.nextInt(12), 1 + random.nextInt(28));
    var e = times(
        content(CalendarEvent(
          id: 'c|$uid',
          calendarId: 'c',
          remoteId: uid,
          title: '',
          start: day,
          end: day,
          allDay: random.nextInt(3) == 0,
          timeZone: pick(_zones),
        )),
        day);
    if (!series) return [e];
    final others = [for (var d = 1; d < 40; d++) d]..shuffle(random);
    final excluded = [for (var i = random.nextInt(4); i > 0; i--) later(e, others.removeLast())];
    final added = [for (var i = random.nextInt(3); i > 0; i--) later(e, others.removeLast())];
    e = e.copyWith(rrule: pick(_rules), rdates: added);
    final overrides = [for (var i = random.nextInt(4); i > 0; i--) override(e, later(e, others.removeLast()))];
    return [
      e.copyWith(exdates: [...excluded, for (final o in overrides) o.recurrenceId!]),
      ...overrides,
    ];
  }

  CalendarEvent override(CalendarEvent series, DateTime original) {
    final allDay = random.nextInt(4) == 0 ? !series.allDay : series.allDay;
    return times(
        content(series.copyWith(
          id: 'new|${original.millisecondsSinceEpoch}',
          allDay: allDay,
          // Days do not have a zone in a file.
          timeZone: series.timeZone ?? pick(_zones),
          clearRrule: true,
          rdates: const [],
          exdates: const [],
          recurrenceId: original,
          recurrenceIdIsDate: series.allDay,
        )),
        original);
  }

  /// One change, as the app makes them.
  List<CalendarEvent> change(List<CalendarEvent> events) {
    final series = events.first, overrides = events.skip(1).toList();
    final replaced = {for (final o in overrides) o.recurrenceId};
    switch (random.nextInt(series.isRecurring ? 8 : 3)) {
      case 0:
        return [series.copyWith(title: text), ...overrides];
      case 1:
        return [content(series), ...overrides];
      case 2 when !series.isRecurring:
        return [times(series, series.start)];
      case 3 when overrides.isNotEmpty:
        final o = overrides.removeAt(random.nextInt(overrides.length));
        return [series, ...overrides, maybe ? times(o, o.recurrenceId!) : content(o)];
      case 4 when overrides.isNotEmpty:
        // Its excluded date stays: the occurrence is deleted.
        overrides.removeAt(random.nextInt(overrides.length));
        return [series, ...overrides];
      case 5:
        final date = later(series, 41 + random.nextInt(40));
        if (series.exdates.contains(date)) return events;
        final deleted = series.copyWith(exdates: [...series.exdates, date]);
        return [deleted, ...overrides, if (maybe) override(series, date)];
      case 6:
        final kept = [for (final d in series.exdates) if (replaced.contains(d) || maybe) d];
        return [series.copyWith(exdates: kept, rrule: maybe ? pick(_rules) : null), ...overrides];
      default:
        final days = random.nextInt(5) - 2;
        final hours = series.allDay ? 0 : random.nextInt(3) - 1;
        DateTime moved(DateTime d) {
          final day = later(series.copyWith(start: d), days);
          return hours == 0 ? day : day.add(Duration(hours: hours));
        }
        return [
          series.copyWith(
            start: moved(series.start),
            end: series.allDay
                ? addDays(moved(series.start), daysBetween(series.start, series.end))
                : moved(series.start).add(series.duration),
            exdates: series.exdates.map(moved).toList(),
            rdates: series.rdates.map(moved).toList(),
          ),
          for (final o in overrides) o.copyWith(recurrenceId: moved(o.recurrenceId!)),
        ];
    }
  }
}

List<CalendarEvent> _read(String ics) {
  final events = IcalService.toEvents(IcsParser().parse(ics), 'c', includeReminders: true);
  return events..sort((a, b) => (a.recurrenceId == null ? 0 : 1) - (b.recurrenceId == null ? 0 : 1));
}

/// What the app shows of events, whatever their order.
Set<String> _facts(List<CalendarEvent> events) => {
      for (final e in events)
        [
          e.remoteId,
          e.recurrenceId?.toUtc(),
          if (e.recurrenceId != null) e.recurrenceIdAllDay,
          e.title,
          // A text of spaces only is none.
          (e.description ?? '').trim(),
          (e.location ?? '').trim(),
          e.start.toUtc(),
          e.end.toUtc(),
          e.allDay,
          if (!e.allDay) e.timeZone,
          e.color,
          Reminder.normalize(e.reminders).map((r) => '${r.minutesBefore}${r.type}'),
          if (e.recurrenceId == null) ...[
            e.rrule,
            ({for (final d in e.exdates) d.millisecondsSinceEpoch}.toList()..sort()),
            ({for (final d in e.rdates) d.millisecondsSinceEpoch}.toList()..sort()),
          ],
        ].join('|'),
    };

/// Other clients are less lenient than the parser: the dates of [event] must
/// be right as they are written.
void _expectValidDates(IcsComponent event, {required bool seriesIsAllDay}) {
  final start = event.property('DTSTART')!, end = event.property('DTEND')!;
  final isDate = start.param('VALUE') == 'DATE';
  expect(end.params, start.params);
  expect(end.value.compareTo(start.value), greaterThanOrEqualTo(isDate ? 1 : 0),
      reason: '${start.raw} ${end.raw}');
  if (event.property('RECURRENCE-ID') case final original?) {
    expect(original.param('VALUE') == 'DATE', seriesIsAllDay);
  }
}

String _withForeignLines(String ics) {
  final doc = IcsDocument.parse(ics);
  for (final e in doc.calendars.single.components('VEVENT')) {
    _foreign.forEach(e.addLine);
  }
  return doc.toString();
}

void main() {
  setUpAll(() => tzdata.initializeTimeZones());

  test('what is written is read back', () {
    final g = _Generator(1);
    for (var i = 0; i < _rounds; i++) {
      final events = g.resource('uid-$i');
      final ics = IcsWriter.resource(events, now: _now);
      expect(_facts(_read(ics)), _facts(events), reason: ics);
      final read = _read(ics);
      expect(unfoldLines(patchIcs(ics, before: read, after: read, now: _now)), unfoldLines(ics));
    }
  });

  test('successive changes are all written and lose nothing', () {
    final g = _Generator(2);
    for (var i = 0; i < _rounds; i++) {
      final events = g.resource('uid-$i');
      var ics = _withForeignLines(IcsWriter.resource(events, now: _now));
      for (var step = 0; step < 5; step++) {
        final before = _read(ics);
        final after = g.change(before);
        final out = patchIcs(ics, before: before, after: after, now: _now);
        expect(_facts(_read(out)), _facts(after), reason: 'round $i, step $step\n$ics\n----\n$out');
        for (final e in IcsDocument.parse(out).calendars.single.components('VEVENT')) {
          expect(e.lines, containsAll(_foreign));
          _expectValidDates(e, seriesIsAllDay: after.first.allDay);
        }
        for (final zone in RegExp('TZID=([^:;]+)').allMatches(out)) {
          expect(out, contains('BEGIN:VTIMEZONE\r\nTZID:${zone.group(1)}\r\n'));
        }
        ics = out;
      }
    }
  });

  test('a copy under a new UID has everything', () {
    final g = _Generator(3);
    for (var i = 0; i < _rounds; i++) {
      final ics = _withForeignLines(IcsWriter.resource(g.resource('uid-$i'), now: _now));
      final sources = _read(ics);
      final copies = [for (final e in g.change(sources).take(sources.length)) e.copyWith(remoteId: 'copy')];
      final pairs = [
        for (final (j, e) in copies.indexed)
          (e, sources.firstWhere((s) => s.id == e.id, orElse: () => sources[j])),
      ];
      final out = deriveIcs(ics, events: copies, sources: [for (final p in pairs) p.$2], now: _now);
      expect(_facts(_read(out)), _facts(copies), reason: '$ics\n----\n$out');
      for (final e in IcsDocument.parse(out).calendars.single.components('VEVENT')) {
        _expectValidDates(e, seriesIsAllDay: copies.first.allDay);
      }
      expect(_foreign.every((l) => unfoldLines(out).where((x) => x == l).length == copies.length), isTrue);
    }
  });
}

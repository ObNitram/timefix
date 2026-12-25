import 'package:flutter_test/flutter_test.dart';
import 'package:timefix/core/date_utils.dart';
import 'package:timefix/domain/models.dart';
import 'package:timefix/domain/recurrence.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

void main() {
  setUpAll(() {
    tzdata.initializeTimeZones();
  });

  const expander = RecurrenceExpander();

  CalendarEvent event({
    required DateTime start,
    required DateTime end,
    bool allDay = false,
    String? rrule,
    List<DateTime> exdates = const [],
    String? timeZone,
  }) =>
      CalendarEvent(
        id: 'e',
        calendarId: 'c',
        title: 'Test',
        start: start,
        end: end,
        allDay: allDay,
        rrule: rrule,
        exdates: exdates,
        timeZone: timeZone,
      );

  test('non recurring event overlapping the range', () {
    final e = event(start: DateTime(2026, 11, 6, 10), end: DateTime(2026, 11, 6, 11));
    expect(expander.occurrences(e, dayRange(DateTime(2026, 11, 6))), hasLength(1));
    expect(expander.occurrences(e, dayRange(DateTime(2026, 11, 7))), isEmpty);
  });

  test('weekly rule with BYDAY and exdate', () {
    final e = event(
      start: DateTime(2026, 11, 2, 9),
      end: DateTime(2026, 11, 2, 10),
      rrule: 'FREQ=WEEKLY;BYDAY=MO,WE',
      exdates: [DateTime(2026, 11, 4, 9)],
    );
    final occ = expander.occurrences(
        e, DateRange(DateTime(2026, 11, 1), DateTime(2026, 11, 15)));
    expect(occ.map((o) => o.$1).toList(), [
      DateTime(2026, 11, 2, 9),
      DateTime(2026, 11, 9, 9),
      DateTime(2026, 11, 11, 9),
    ]);
    expect(occ.first.$2, DateTime(2026, 11, 2, 10));
  });

  test('COUNT and UNTIL limit the series', () {
    final counted = event(
        start: DateTime(2026, 1, 1, 8),
        end: DateTime(2026, 1, 1, 9),
        rrule: 'FREQ=DAILY;COUNT=3');
    expect(
        expander.occurrences(counted, DateRange(DateTime(2026), DateTime(2027))),
        hasLength(3));

    final until = event(
        start: DateTime(2026, 1, 1),
        end: DateTime(2026, 1, 2),
        allDay: true,
        rrule: 'FREQ=DAILY;UNTIL=20260105');
    expect(expander.occurrences(until, DateRange(DateTime(2026), DateTime(2027))),
        hasLength(5));
  });

  test('monthly all-day events far after the start', () {
    final e = event(
        start: DateTime(2020, 3, 15),
        end: DateTime(2020, 3, 16),
        allDay: true,
        rrule: 'FREQ=MONTHLY;BYMONTHDAY=15');
    final occ = expander.occurrences(
        e, DateRange(DateTime(2026, 11, 1), DateTime(2026, 12, 1)));
    expect(occ, [(DateTime(2026, 11, 15), DateTime(2026, 11, 16))]);
  });

  test('wall-clock time is kept across DST in the event time zone', () {
    final paris = tz.getLocation('Europe/Paris');
    // 9:00 Paris time on Monday 19 Oct 2026 (UTC+2) → 26 Oct (UTC+1)
    final start = tz.TZDateTime(paris, 2026, 10, 19, 9).toLocal();
    final e = event(
      start: start,
      end: start.add(const Duration(hours: 1)),
      rrule: 'FREQ=WEEKLY',
      timeZone: 'Europe/Paris',
    );
    final occ = expander.occurrences(
        e, DateRange(DateTime(2026, 10, 18), DateTime(2026, 11, 1)));
    expect(occ, hasLength(2));
    final hoursParis =
        occ.map((o) => tz.TZDateTime.from(o.$1, paris).hour).toList();
    expect(hoursParis, [9, 9]);
    expect(occ[1].$1.toUtc().hour, 8); // UTC+1 after the change
  });

  test('long event starting before the range is returned', () {
    final e = event(
        start: DateTime(2026, 11, 1, 20),
        end: DateTime(2026, 11, 3, 8),
        rrule: 'FREQ=WEEKLY');
    final occ = expander.occurrences(e, dayRange(DateTime(2026, 11, 2)));
    expect(occ, hasLength(1));
  });

  test('presets round trip', () {
    final d = DateTime(2026, 11, 6); // Friday
    for (final p in RecurrencePreset.values) {
      if (p == RecurrencePreset.none || p == RecurrencePreset.custom) continue;
      expect(presetForRrule(rruleForPreset(p, d)), p, reason: p.name);
    }
    expect(presetForRrule('FREQ=WEEKLY;INTERVAL=2'), RecurrencePreset.custom);
    expect(presetForRrule(null), RecurrencePreset.none);
  });

  test('rruleEndingBefore stops the series before an occurrence', () {
    final e = event(
        start: DateTime(2026, 11, 1, 9),
        end: DateTime(2026, 11, 1, 10),
        rrule: 'FREQ=DAILY;COUNT=30');
    final cut = rruleEndingBefore(e.rrule!, DateTime(2026, 11, 5, 9), false);
    expect(cut, isNot(contains('COUNT')));
    final occ = expander.occurrences(e.copyWith(rrule: cut),
        DateRange(DateTime(2026, 10, 1), DateTime(2026, 12, 31)));
    expect(occ.map((o) => o.$1.day), [1, 2, 3, 4]);

    final allDay = event(
        start: DateTime(2026, 11, 1),
        end: DateTime(2026, 11, 2),
        allDay: true,
        rrule: 'FREQ=DAILY');
    final cut2 = rruleEndingBefore(allDay.rrule!, DateTime(2026, 11, 3), true);
    expect(
        expander
            .occurrences(allDay.copyWith(rrule: cut2),
                DateRange(DateTime(2026, 10, 1), DateTime(2026, 12, 31)))
            .length,
        2);
  });

  test('invalid rule falls back to a single occurrence', () {
    final e = event(
        start: DateTime(2026, 11, 6, 10),
        end: DateTime(2026, 11, 6, 11),
        rrule: 'FREQ=NONSENSE');
    expect(expander.occurrences(e, dayRange(DateTime(2026, 11, 6))), hasLength(1));
  });

  /// Starts of the occurrences of a rule from [start], by default for 60 days.
  List<DateTime> starts(String rule, DateTime start, {DateTime? from, DateTime? to, String? timeZone, bool allDay = false}) {
    final e = event(start: start, end: start, rrule: rule, timeZone: timeZone, allDay: allDay);
    return [
      for (final o in expander.occurrences(e, DateRange(from ?? start, to ?? addDays(start, 60)))) o.$1,
    ];
  }

  test('weeks that start on Sunday', () {
    final monday = DateTime(2026, 11, 2, 9);
    expect(starts('FREQ=WEEKLY;WKST=SU;BYDAY=MO', monday, to: DateTime(2026, 12, 1)),
        [for (final day in [2, 9, 16, 23, 30]) DateTime(2026, 11, day, 9)]);
    // RFC 5545 example: the first day of the week changes the result.
    final tuesday = DateTime(1997, 8, 5, 9);
    expect(starts('FREQ=WEEKLY;INTERVAL=2;COUNT=4;BYDAY=TU,SU;WKST=MO', tuesday).map((d) => d.day), [5, 10, 19, 24]);
    expect(starts('FREQ=WEEKLY;INTERVAL=2;COUNT=4;BYDAY=TU,SU;WKST=SU', tuesday).map((d) => d.day), [5, 17, 19, 31]);
  });

  test('no rule blocks the app', () {
    final start = DateTime(2000, 1, 1, 9);
    final year = DateRange(DateTime(2026), DateTime(2027));
    final watch = Stopwatch()..start();
    for (final (rule, count) in [
      // Dates that do not exist.
      ('FREQ=MONTHLY;BYMONTH=2;BYMONTHDAY=30', 0),
      ('FREQ=YEARLY;BYMONTH=2;BYMONTHDAY=30;COUNT=5', 0),
      ('FREQ=DAILY;BYMONTH=4;BYMONTHDAY=31', 0),
      ('FREQ=HOURLY;BYMONTH=2;BYMONTHDAY=30', 0),
      ('FREQ=SECONDLY;BYMONTH=2;BYMONTHDAY=30', 0),
      ('FREQ=HOURLY;INTERVAL=24;BYHOUR=10', 0),
      ('FREQ=MINUTELY;INTERVAL=1440;BYHOUR=10', 0),
      // Far more occurrences than a calendar can show.
      ('FREQ=SECONDLY', 2500),
      ('FREQ=MINUTELY;INTERVAL=5', 2500),
      ('FREQ=DAILY;BYHOUR=9;BYMINUTE=0,30;BYSECOND=0,1,2,3,4,5,6,7,8,9', 2500),
      ('FREQ=SECONDLY;INTERVAL=99999999999999999', 0),
      ('FREQ=YEARLY;INTERVAL=999999999', 0),
      ('FREQ=SECONDLY;COUNT=99999', 0),
      ('FREQ=SECONDLY;COUNT=999999999', 2500),
      ('FREQ=DAILY;COUNT=999999999', 365),
    ]) {
      expect(expander.occurrences(event(start: start, end: start, rrule: rule), year), hasLength(count), reason: rule);
    }
    expect(watch.elapsed, lessThan(const Duration(seconds: 10)));
  });

  test('old series cost as little as new ones', () {
    final week = DateRange(DateTime(2026, 11, 2), DateTime(2026, 11, 9));
    final series = [
      for (var i = 0; i < 500; i++)
        event(
            start: DateTime(1970 + i % 40, 1, 5, 9),
            end: DateTime(1970 + i % 40, 1, 5, 10),
            timeZone: 'Europe/Paris',
            rrule: ['FREQ=DAILY', 'FREQ=WEEKLY;BYDAY=MO', 'FREQ=DAILY;COUNT=100', 'FREQ=YEARLY'][i % 4]),
    ];
    final watch = Stopwatch()..start();
    for (final e in series) {
      expander.occurrences(e, week);
    }
    // More than a minute when every series is read from its start.
    expect(watch.elapsed, lessThan(const Duration(seconds: 3)));
  });

  test('a time skipped by the clocks can be deleted', () {
    // 2:30 does not exist on 29 March 2026 in Paris: shown at 3:30.
    DateTime paris(int day, int hour) => DateTime.fromMillisecondsSinceEpoch(
        tz.TZDateTime(tz.getLocation('Europe/Paris'), 2026, 3, day, hour, 30).millisecondsSinceEpoch);
    final e = event(start: paris(27, 2), end: paris(27, 2), timeZone: 'Europe/Paris', rrule: 'FREQ=DAILY;COUNT=4');
    final range = DateRange(DateTime(2026, 3, 20), DateTime(2026, 4, 10));
    final all = [for (final o in expander.occurrences(e, range)) o.$1];
    expect(all, [paris(27, 2), paris(28, 2), paris(29, 3), paris(30, 2)]);
    final left = expander.occurrences(e.copyWith(exdates: [paris(29, 3)]), range);
    expect([for (final o in left) o.$1], [paris(27, 2), paris(28, 2), paris(30, 2)]);
  });

  test('dates added to a series, with or without a rule', () {
    final start = DateTime(2026, 11, 2, 9);
    final added = [DateTime(2026, 11, 20, 14), DateTime(2026, 11, 5, 14)];
    final range = DateRange(DateTime(2026, 11, 1), DateTime(2026, 12, 1));
    List<DateTime> of(CalendarEvent e) => [for (final o in expander.occurrences(e, range)) o.$1];
    final single = event(start: start, end: start).copyWith(rdates: added);
    expect(of(single), [start, added[1], added[0]]);
    expect(of(single.copyWith(exdates: [added[1]])), [start, added[0]]);
    // A date the rule also gives is shown once.
    final weekly = event(start: start, end: start, rrule: 'FREQ=WEEKLY;COUNT=2')
        .copyWith(rdates: [DateTime(2026, 11, 9, 9), added[0]]);
    expect(of(weekly), [start, DateTime(2026, 11, 9, 9), added[0]]);
  });

  test('presets are only those that repeat on the day of the event', () {
    final friday = DateTime(2026, 11, 6);
    for (final p in RecurrencePreset.values) {
      if (p == RecurrencePreset.custom) continue;
      expect(presetForRrule(rruleForPreset(p, friday), friday), p, reason: p.name);
    }
    expect(presetForRrule('FREQ=WEEKLY;BYDAY=TU', friday), RecurrencePreset.custom);
    expect(presetForRrule('FREQ=MONTHLY;BYMONTHDAY=7', friday), RecurrencePreset.custom);
    expect(presetForRrule('FREQ=WEEKLY;WKST=SU;BYDAY=FR', friday), RecurrencePreset.weekly);
    for (final rule in [
      'FREQ=WEEKLY;COUNT=3', 'FREQ=MONTHLY;BYDAY=2TU', 'FREQ=MONTHLY;BYMONTHDAY=-1', //
      'FREQ=DAILY;UNTIL=20270101', 'FREQ=YEARLY;BYDAY=20MO',
    ]) {
      expect(presetForRrule(rule), RecurrencePreset.custom, reason: rule);
    }
  });

  test('the last day of a series is read in its time zone', () {
    DateTime? last(String rule, {bool allDay = false, String? timeZone}) =>
        EventClock(allDay: allDay, timeZone: timeZone).untilWall(parseRrule(rule).until);
    // Midnight in Tokyo is the day before in UTC.
    expect(last('FREQ=DAILY;UNTIL=20261130T145959Z', timeZone: 'Asia/Tokyo'), DateTime.utc(2026, 11, 30, 23, 59, 59));
    expect(last('FREQ=DAILY;UNTIL=20261130T150000Z', timeZone: 'Asia/Tokyo'), DateTime.utc(2026, 12, 1));
    expect(dateOnly(last('FREQ=DAILY;UNTIL=20261130', allDay: true)!), DateTime(2026, 11, 30));
    expect(last('FREQ=DAILY;COUNT=3'), isNull);
  });

  test('a series cut before an occurrence ends with the day before', () {
    final tokyo = tz.getLocation('Asia/Tokyo');
    final monday = tz.TZDateTime(tokyo, 2027, 6, 14, 9);
    expect(rruleEndingBefore('FREQ=WEEKLY;BYDAY=MO;COUNT=9', monday, false, timeZone: 'Asia/Tokyo'),
        'FREQ=WEEKLY;BYDAY=MO;UNTIL=20270613T145959Z');
    // Several times a day: the ones before on the same day stay.
    for (final rule in ['FREQ=HOURLY', 'FREQ=DAILY;BYHOUR=8,9']) {
      expect(rruleEndingBefore(rule, monday, false, timeZone: 'Asia/Tokyo'), '$rule;UNTIL=20270613T235959Z');
    }
    expect(rruleEndingBefore('FREQ=DAILY', DateTime(2027, 6, 14), true), 'FREQ=DAILY;UNTIL=20270613');
  });
}

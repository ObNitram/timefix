import 'package:flutter_test/flutter_test.dart';
import 'package:timefix/core/date_utils.dart';
import 'package:timefix/domain/models.dart';
import 'package:timefix/domain/recurrence.dart';
import 'package:timefix/domain/recurrence_form.dart';
import 'package:timefix/domain/wall_clock.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

void main() {
  setUpAll(tzdata.initializeTimeZones);

  // Tuesday, the third of its month.
  final start = DateTime.utc(2026, 7, 21, 14, 30);

  RecurrenceForm read(String rule, {DateTime? at, bool allDay = true, tz.Location? zone}) =>
      RecurrenceForm.fromRule(rule, at ?? start, allDay: allDay, zone: zone)!;

  test('what the screen can show is read and written back', () {
    for (final (rule, unit) in [
      ('FREQ=DAILY;INTERVAL=3', RecurrenceUnit.day),
      ('FREQ=WEEKLY;INTERVAL=2;BYDAY=TU,TH', RecurrenceUnit.week),
      ('FREQ=WEEKLY;INTERVAL=2;BYDAY=TU,SU;WKST=SU', RecurrenceUnit.week),
      ('FREQ=WEEKLY;BYDAY=TU;UNTIL=20261231', RecurrenceUnit.week),
      ('FREQ=MONTHLY;BYMONTHDAY=21;COUNT=6', RecurrenceUnit.month),
      ('FREQ=MONTHLY;INTERVAL=2;BYDAY=3TU', RecurrenceUnit.month),
      ('FREQ=YEARLY;INTERVAL=4', RecurrenceUnit.year),
    ]) {
      final form = read(rule);
      expect(form.unit, unit, reason: rule);
      expect(form.toRule(start, allDay: true), rule);
    }
  });

  test('a rule that says no more than the start of the event is read too', () {
    expect(read('FREQ=WEEKLY').weekdays, {DateTime.tuesday});
    expect(read('FREQ=MONTHLY').monthly, MonthlyDay.dayOfMonth);
    expect(read('FREQ=YEARLY;BYMONTH=7;BYMONTHDAY=21').unit, RecurrenceUnit.year);
    expect(read('FREQ=MONTHLY;BYDAY=-1TU', at: DateTime.utc(2026, 7, 28)).monthly, MonthlyDay.lastWeekday);
  });

  test('a rule the screen cannot show entirely is not read', () {
    for (final rule in [
      'FREQ=HOURLY',
      'FREQ=DAILY;BYDAY=MO,TU',
      'FREQ=WEEKLY;BYDAY=TU;BYMONTH=6',
      'FREQ=MONTHLY;BYMONTHDAY=1,15',
      'FREQ=MONTHLY;BYMONTHDAY=-1',
      'FREQ=MONTHLY;BYDAY=1MO',
      'FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1',
      'FREQ=YEARLY;BYMONTH=11;BYDAY=4TH',
      'FREQ=YEARLY;BYMONTHDAY=21',
      'FREQ=DAILY;COUNT=3;UNTIL=20261231',
      'FREQ=DAILY;UNTIL=nonsense',
    ]) {
      expect(RecurrenceForm.fromRule(rule, start, allDay: true), isNull, reason: rule);
    }
  });

  test('monthly choices depend on the position of the day', () {
    expect(monthlyChoices(start), [MonthlyDay.dayOfMonth, MonthlyDay.nthWeekday]);
    expect(monthlyChoices(DateTime.utc(2026, 7, 28)),
        [MonthlyDay.dayOfMonth, MonthlyDay.nthWeekday, MonthlyDay.lastWeekday]);
    // The fifth one of the month.
    expect(monthlyChoices(DateTime.utc(2026, 7, 31)), [MonthlyDay.dayOfMonth, MonthlyDay.lastWeekday]);
  });

  test('the end date includes the whole day in the zone of the event', () {
    final day = DateTime.utc(2026, 12, 31);
    final auckland = tz.getLocation('Pacific/Auckland'), newYork = tz.getLocation('America/New_York');
    expect(untilValue(day, allDay: true), '20261231');
    expect(untilValue(day, allDay: false, zone: auckland), '20261231T105959Z');
    expect(untilValue(day, allDay: false, zone: newYork), '20270101T045959Z');

    for (final zone in [auckland, newYork, null]) {
      // First and last minutes of the day.
      for (final start in [DateTime.utc(2026, 12, 28), DateTime.utc(2026, 12, 28, 23, 59)]) {
        final rule = 'FREQ=DAILY;UNTIL=${untilValue(day, allDay: false, zone: zone)}';
        expect(lastDayOfRule(parseRrule(rule), start, allDay: false, zone: zone), day);
      }
    }
  });

  test('the last occurrence is on the end date', () {
    for (final name in ['Pacific/Auckland', 'America/New_York', 'Europe/Paris']) {
      final zone = tz.getLocation(name);
      final at = fromWallClock(DateTime.utc(2026, 7, 21, 9), zone);
      final event = CalendarEvent(
        id: 'e',
        calendarId: 'c',
        title: '',
        start: at,
        end: at.add(const Duration(hours: 1)),
        timeZone: name,
        rrule: 'FREQ=DAILY;UNTIL=${untilValue(DateTime.utc(2026, 7, 24), allDay: false, zone: zone)}',
      );
      final days = const RecurrenceExpander()
          .occurrences(event, DateRange(DateTime(2026, 7), DateTime(2026, 9)))
          .map((o) => toWallClock(o.$1, zone).day);
      expect(days, [21, 22, 23, 24], reason: name);
    }
  });

  test('a series cut before an occurrence ends the day before', () {
    final paris = tz.getLocation('Europe/Paris');
    final cut = fromWallClock(DateTime.utc(2026, 7, 28, 14, 30), paris);
    final rule = rruleEndingBefore('FREQ=WEEKLY', cut, false);
    expect(lastDayOfRule(parseRrule(rule), start, allDay: false, zone: paris), DateTime.utc(2026, 7, 27));
  });

  test('the end date follows a change of type or of zone', () {
    final newYork = tz.getLocation('America/New_York'), paris = tz.getLocation('Europe/Paris');
    const allDay = 'FREQ=DAILY;UNTIL=20260731';
    final timed =
        ruleWithSameLastDay(allDay, oldStart: start, oldAllDay: true, allDay: false, zone: newYork);
    expect(timed, 'FREQ=DAILY;UNTIL=20260801T035959Z');
    expect(
        ruleWithSameLastDay(timed,
            oldStart: start, oldAllDay: false, oldZone: newYork, allDay: false, zone: paris),
        'FREQ=DAILY;UNTIL=20260731T215959Z');
    expect(
        ruleWithSameLastDay(timed, oldStart: start, oldAllDay: false, oldZone: newYork, allDay: true), allDay);
    expect(ruleWithSameLastDay('FREQ=DAILY;COUNT=3', oldStart: start, oldAllDay: true, allDay: false),
        'FREQ=DAILY;COUNT=3');
  });

  test('a weekly series starts on one of its days', () {
    expect(firstDayOfRule('FREQ=WEEKLY;BYDAY=TU,TH', start), start);
    expect(firstDayOfRule('FREQ=WEEKLY;BYDAY=MO,TH', start), DateTime.utc(2026, 7, 23, 14, 30));
    expect(firstDayOfRule('FREQ=MONTHLY;BYDAY=1MO', start), start);
  });

  test('presets only match rules that follow the start of the event', () {
    for (final preset in RecurrencePreset.values) {
      if (preset == RecurrencePreset.custom) continue;
      expect(presetForRrule(rruleForPreset(preset, start), start), preset);
    }
    expect(presetForRrule('FREQ=YEARLY;BYMONTH=7;BYMONTHDAY=21', start), RecurrencePreset.yearly);
    for (final rule in [
      'FREQ=WEEKLY;BYDAY=MO',
      'FREQ=MONTHLY;BYMONTHDAY=1,15',
      'FREQ=MONTHLY;BYMONTHDAY=-1',
      'FREQ=YEARLY;BYMONTH=11;BYDAY=4TH',
      'FREQ=YEARLY;BYMONTHDAY=21',
      'FREQ=DAILY;BYMONTH=1',
    ]) {
      expect(presetForRrule(rule, start), RecurrencePreset.custom, reason: rule);
    }
  });
}

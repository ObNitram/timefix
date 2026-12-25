/// The recurrences the "Custom" screen can build, and the end date of a rule
/// as the user sees it.
library;

import 'package:flutter/foundation.dart' show setEquals;
import 'package:timezone/timezone.dart' as tz;

import '../core/date_utils.dart';
import 'recurrence.dart';
import 'wall_clock.dart';

enum RecurrenceUnit {
  day('DAILY'),
  week('WEEKLY'),
  month('MONTHLY'),
  year('YEARLY');

  const RecurrenceUnit(this.freq);

  /// Value of the FREQ part.
  final String freq;
}

/// How a monthly recurrence picks its day, always relative to the date of the
/// event: "the 21st", "the third Tuesday" or "the last Tuesday".
enum MonthlyDay { dayOfMonth, nthWeekday, lastWeekday }

enum RecurrenceEnd { never, onDate, afterCount }

const _weekdayCodes = ['MO', 'TU', 'WE', 'TH', 'FR', 'SA', 'SU'];

/// Position of [d]'s weekday in its month: 1 for the first.
int weekdayOrdinal(DateTime d) => (d.day - 1) ~/ 7 + 1;

bool isLastWeekdayOfMonth(DateTime d) => d.day + 7 > daysInMonth(d.year, d.month);

/// Choices of [MonthlyDay] that make sense for an event on [d]. Like Google
/// Calendar, the fifth one is only offered as "the last": most months do not
/// have five.
List<MonthlyDay> monthlyChoices(DateTime d) => [
      MonthlyDay.dayOfMonth,
      if (weekdayOrdinal(d) <= 4) MonthlyDay.nthWeekday,
      if (isLastWeekdayOfMonth(d)) MonthlyDay.lastWeekday,
    ];

/// State of the "Custom" recurrence screen. Dates are wall-clock dates in the
/// time zone of the event.
class RecurrenceForm {
  const RecurrenceForm({
    required this.unit,
    this.interval = 1,
    required this.weekdays,
    this.monthly = MonthlyDay.dayOfMonth,
    this.end = RecurrenceEnd.never,
    required this.until,
    required this.count,
    this.weekStart = DateTime.monday,
  });

  /// Proposal for an event on [start]: every week, on its day.
  factory RecurrenceForm.initial(DateTime start, {int weekStart = DateTime.monday}) => RecurrenceForm(
        unit: RecurrenceUnit.week,
        weekdays: {start.weekday},
        until: defaultUntil(RecurrenceUnit.week, start),
        count: defaultCount(RecurrenceUnit.week),
        weekStart: weekStart,
      );

  final RecurrenceUnit unit;

  /// Every [interval] units.
  final int interval;

  /// Days of a weekly recurrence ([DateTime.monday]..[DateTime.sunday]).
  final Set<int> weekdays;
  final MonthlyDay monthly;
  final RecurrenceEnd end;

  /// Last possible day, when [end] is [RecurrenceEnd.onDate].
  final DateTime until;

  /// Number of occurrences, when [end] is [RecurrenceEnd.afterCount].
  final int count;

  /// First day of the week: with "every 2 weeks" and several days, it decides
  /// which days belong to the same week.
  final int weekStart;

  /// Number of occurrences proposed for a unit, about the same time span as
  /// Google Calendar's.
  static int defaultCount(RecurrenceUnit unit) => switch (unit) {
        RecurrenceUnit.day => 30,
        RecurrenceUnit.week => 13,
        RecurrenceUnit.month => 12,
        RecurrenceUnit.year => 5,
      };

  static DateTime defaultUntil(RecurrenceUnit unit, DateTime start) => switch (unit) {
        RecurrenceUnit.day => DateTime.utc(start.year, start.month + 1, start.day),
        RecurrenceUnit.week => DateTime.utc(start.year, start.month + 3, start.day),
        RecurrenceUnit.month => DateTime.utc(start.year + 1, start.month, start.day),
        RecurrenceUnit.year => DateTime.utc(start.year + 5, start.month, start.day),
      };

  RecurrenceForm copyWith({
    RecurrenceUnit? unit,
    int? interval,
    Set<int>? weekdays,
    MonthlyDay? monthly,
    RecurrenceEnd? end,
    DateTime? until,
    int? count,
  }) =>
      RecurrenceForm(
        unit: unit ?? this.unit,
        interval: interval ?? this.interval,
        weekdays: weekdays ?? this.weekdays,
        monthly: monthly ?? this.monthly,
        end: end ?? this.end,
        until: until ?? this.until,
        count: count ?? this.count,
        weekStart: weekStart,
      );

  /// Reads [rule], for an event on [start]. Null when the screen cannot show
  /// all of it (several days of the month, a day other than the event's…).
  static RecurrenceForm? fromRule(String rule, DateTime start,
      {required bool allDay, tz.Location? zone}) {
    final p = parseRrule(rule);
    final parts = Map.of(p.parts)..removeWhere((_, v) => v.isEmpty);
    final unit = RecurrenceUnit.values.where((u) => u.freq == p.freq?.toUpperCase()).firstOrNull;
    if (unit == null || p.interval < 1 || (parts['UNTIL'] != null && parts['COUNT'] != null)) return null;
    if (parts['UNTIL'] != null && p.until == null) return null;
    final weekStart = parts['WKST'] == null ? DateTime.monday : _weekdayCodes.indexOf(parts['WKST']!.toUpperCase()) + 1;
    if (weekStart == 0) return null;

    var weekdays = {start.weekday};
    var monthly = MonthlyDay.dayOfMonth;
    final byDay = parts['BYDAY']?.toUpperCase();
    final byMonthDay = parts['BYMONTHDAY'];
    final allowed = {'FREQ', 'INTERVAL', 'UNTIL', 'COUNT', 'WKST'};
    switch (unit) {
      case RecurrenceUnit.day:
        break;
      case RecurrenceUnit.week:
        allowed.add('BYDAY');
        if (byDay != null) {
          final days = {for (final code in byDay.split(',')) _weekdayCodes.indexOf(code.trim()) + 1};
          // Not found (0): an ordinal, meaningless in a weekly rule.
          if (days.contains(0)) return null;
          weekdays = days;
        }
      case RecurrenceUnit.month:
        if (byDay != null) {
          allowed.add('BYDAY');
          final code = weekdayCode(start);
          if (byDay == '${weekdayOrdinal(start)}$code' && weekdayOrdinal(start) <= 4) {
            monthly = MonthlyDay.nthWeekday;
          } else if (byDay == '-1$code' && isLastWeekdayOfMonth(start)) {
            monthly = MonthlyDay.lastWeekday;
          } else {
            return null;
          }
        } else if (byMonthDay != null) {
          allowed.add('BYMONTHDAY');
          if (byMonthDay != '${start.day}') return null;
        }
      case RecurrenceUnit.year:
        allowed.addAll(const {'BYMONTH', 'BYMONTHDAY'});
        final byMonth = parts['BYMONTH'];
        if (byMonth != null && byMonth != '${start.month}') return null;
        // Without BYMONTH, BYMONTHDAY means this day of every month.
        if (byMonthDay != null && (byMonthDay != '${start.day}' || byMonth == null)) return null;
    }
    if (parts.keys.any((k) => !allowed.contains(k))) return null;

    final last = lastDayOfRule(p, start, allDay: allDay, zone: zone);
    return RecurrenceForm(
      unit: unit,
      interval: p.interval,
      weekdays: weekdays,
      monthly: monthly,
      end: last != null
          ? RecurrenceEnd.onDate
          : p.count != null
              ? RecurrenceEnd.afterCount
              : RecurrenceEnd.never,
      until: last ?? defaultUntil(unit, start),
      count: p.count ?? defaultCount(unit),
      weekStart: weekStart,
    );
  }

  /// The rule, for an event on [start].
  String toRule(DateTime start, {required bool allDay, tz.Location? zone}) {
    final days = weekdays.toList()..sort();
    return [
      'FREQ=${unit.freq}',
      if (interval > 1) 'INTERVAL=$interval',
      if (unit == RecurrenceUnit.week) ...[
        'BYDAY=${[for (final d in days) _weekdayCodes[d - 1]].join(',')}',
        if (interval > 1 && days.length > 1 && weekStart != DateTime.monday)
          'WKST=${_weekdayCodes[weekStart - 1]}',
      ],
      if (unit == RecurrenceUnit.month)
        switch (monthly) {
          MonthlyDay.dayOfMonth => 'BYMONTHDAY=${start.day}',
          MonthlyDay.nthWeekday => 'BYDAY=${weekdayOrdinal(start)}${weekdayCode(start)}',
          MonthlyDay.lastWeekday => 'BYDAY=-1${weekdayCode(start)}',
        },
      if (end == RecurrenceEnd.onDate) 'UNTIL=${untilValue(until, allDay: allDay, zone: zone)}',
      if (end == RecurrenceEnd.afterCount) 'COUNT=$count',
    ].join(';');
  }

  @override
  bool operator ==(Object other) =>
      other is RecurrenceForm &&
      other.unit == unit &&
      other.interval == interval &&
      setEquals(other.weekdays, weekdays) &&
      other.monthly == monthly &&
      other.end == end &&
      other.until == until &&
      other.count == count &&
      other.weekStart == weekStart;

  @override
  int get hashCode =>
      Object.hash(unit, interval, Object.hashAllUnordered(weekdays), monthly, end, until, count, weekStart);
}

/// Value of an UNTIL part that ends a series on [day], this day included. It
/// must have the type of the event's start: a date for an all-day event, an
/// instant (in UTC) otherwise.
String untilValue(DateTime day, {required bool allDay, tz.Location? zone}) {
  String two(int v) => v.toString().padLeft(2, '0');
  String date(DateTime d) => '${d.year.toString().padLeft(4, '0')}${two(d.month)}${two(d.day)}';
  if (allDay) return date(day);
  final u = fromWallClock(DateTime.utc(day.year, day.month, day.day, 23, 59, 59), zone).toUtc();
  return '${date(u)}T${two(u.hour)}${two(u.minute)}${two(u.second)}Z';
}

/// Last day the series can have an occurrence on, in the time zone of the
/// event, or null when the rule has no UNTIL. [start] is the wall-clock start
/// of the event: an UNTIL earlier in the day than it excludes that day (a
/// series cut just before an occurrence).
DateTime? lastDayOfRule(ParsedRrule p, DateTime start, {required bool allDay, tz.Location? zone}) {
  final until = p.until;
  if (until == null) return null;
  final day = wallDay(until.value);
  if (until.isDateOnly || allDay) return day;
  final wall = until.isUtc ? toWallClock(until.value, zone) : until.value;
  final lastDay = wallDay(wall);
  final sinceMidnight = Duration(hours: start.hour, minutes: start.minute, seconds: start.second);
  return wall.difference(lastDay) < sinceMidnight ? lastDay.subtract(const Duration(days: 1)) : lastDay;
}

/// [rule] ending on the same day once its event has become all-day or timed,
/// or has changed time zone.
String ruleWithSameLastDay(
  String rule, {
  required DateTime oldStart,
  required bool oldAllDay,
  tz.Location? oldZone,
  required bool allDay,
  tz.Location? zone,
}) {
  final p = parseRrule(rule);
  final last = lastDayOfRule(p, oldStart, allDay: oldAllDay, zone: oldZone);
  if (last == null) return rule;
  final parts = Map.of(p.parts)..['UNTIL'] = untilValue(last, allDay: allDay, zone: zone);
  return parts.entries.map((e) => '${e.key}=${e.value}').join(';');
}

/// First day from [start] on that a weekly [rule] applies to. A series always
/// includes its start (RFC 5545): "every Tuesday" created on a Thursday must
/// start on the next Tuesday, not have an extra first occurrence.
DateTime firstDayOfRule(String rule, DateTime start) {
  final p = parseRrule(rule);
  final days = p.byDay.map((d) => d.toUpperCase()).toSet();
  if (p.freq != 'WEEKLY' || !days.any(_weekdayCodes.contains)) return start;
  var d = start;
  while (!days.contains(weekdayCode(d))) {
    d = d.add(const Duration(days: 1));
  }
  return d;
}

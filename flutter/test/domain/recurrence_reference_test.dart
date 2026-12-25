import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:timefix/core/date_utils.dart';
import 'package:timefix/domain/models.dart';
import 'package:timefix/domain/recurrence.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

const _codes = ['MO', 'TU', 'WE', 'TH', 'FR', 'SA', 'SU'];

/// Straightforward reading of RFC 5545: every day (or hour, minute) since the
/// start of the series is checked against the rule, one after the other.
/// Dates are wall-clock times written in UTC.
class _Reference {
  _Reference(this.rule, this.start)
      : parts = {for (final p in rule.split(';')) p.split('=').first: p.split('=').last};

  final String rule;
  final DateTime start;
  final Map<String, String> parts;

  List<int> _numbers(String key) =>
      parts[key]?.split(',').map(int.parse).toList() ?? const [];
  int get _interval => int.parse(parts['INTERVAL'] ?? '1');
  String get _freq => parts['FREQ']!;

  DateTime _weekStart(DateTime d) {
    var day = DateTime.utc(d.year, d.month, d.day);
    while (_codes[day.weekday - 1] != (parts['WKST'] ?? 'MO')) {
      day = day.subtract(const Duration(days: 1));
    }
    return day;
  }

  /// All the instances before [end].
  List<DateTime> until(DateTime end) {
    final daily = const {'YEARLY', 'MONTHLY', 'WEEKLY', 'DAILY'}.contains(_freq);
    final step = switch (_freq) {
      'HOURLY' => const Duration(hours: 1),
      'MINUTELY' => const Duration(minutes: 1),
      _ => const Duration(days: 1),
    };
    var d = switch (_freq) {
      'YEARLY' => DateTime.utc(start.year),
      'MONTHLY' => DateTime.utc(start.year, start.month),
      'WEEKLY' => _weekStart(start),
      'DAILY' => DateTime.utc(start.year, start.month, start.day),
      'HOURLY' => DateTime.utc(start.year, start.month, start.day, start.hour),
      _ => DateTime.utc(start.year, start.month, start.day, start.hour, start.minute),
    };
    // One more year: the last period is complete.
    final stop = daily ? end.add(const Duration(days: 380)) : end;
    final periods = <int, List<DateTime>>{};
    for (var i = 0; d.isBefore(stop); i++, d = d.add(step)) {
      final period = switch (_freq) {
        'YEARLY' => d.year - start.year,
        'MONTHLY' => (d.year - start.year) * 12 + d.month - start.month,
        'WEEKLY' => i ~/ 7,
        _ => i,
      };
      if (period % _interval != 0 || !_dayMatches(d)) continue;
      periods.putIfAbsent(period, () => []).addAll(_times(d));
    }

    final positions = _numbers('BYSETPOS');
    final all = <DateTime>[
      for (final set in periods.values)
        for (final (i, value) in set.indexed)
          if (positions.isEmpty || positions.contains(i + 1) || positions.contains(i - set.length))
            if (!value.isBefore(start)) value,
    ];
    final count = parts['COUNT'];
    return (count == null ? all : all.take(int.parse(count)))
        .where((d) => d.isBefore(end))
        .toList();
  }

  List<DateTime> _times(DateTime d) {
    final hours = _numbers('BYHOUR'), minutes = _numbers('BYMINUTE');
    if (_freq == 'HOURLY') {
      return hours.isNotEmpty && !hours.contains(d.hour)
          ? const []
          : [for (final m in minutes.isEmpty ? [start.minute] : minutes) d.add(Duration(minutes: m))];
    }
    if (_freq == 'MINUTELY') {
      final kept = (hours.isEmpty || hours.contains(d.hour)) &&
          (minutes.isEmpty || minutes.contains(d.minute));
      return [if (kept) d];
    }
    return [
      for (final h in hours.isEmpty ? [start.hour] : hours)
        for (final m in minutes.isEmpty ? [start.minute] : minutes)
          DateTime.utc(d.year, d.month, d.day, h, m),
    ];
  }

  bool _dayMatches(DateTime moment) {
    final d = DateTime.utc(moment.year, moment.month, moment.day);
    final months = _numbers('BYMONTH'), monthDays = _numbers('BYMONTHDAY');
    final yearDays = _numbers('BYYEARDAY'), weeks = _numbers('BYWEEKNO');
    final byDay = parts['BYDAY']?.split(',') ?? const [];

    if (months.isNotEmpty && !months.contains(d.month)) return false;
    if (monthDays.isNotEmpty &&
        !monthDays.any((n) => d == (n > 0
            ? DateTime.utc(d.year, d.month, n)
            : DateTime.utc(d.year, d.month + 1, n + 1)))) {
      return false;
    }
    if (yearDays.isNotEmpty &&
        !yearDays.any((n) =>
            d == (n > 0 ? DateTime.utc(d.year, 1, n) : DateTime.utc(d.year + 1, 1, n + 1)))) {
      return false;
    }
    if (weeks.isNotEmpty && !weeks.any((n) => _isInWeek(d, n))) return false;
    if (byDay.isNotEmpty) return byDay.any((code) => _isDay(d, code));

    // Nothing says which day: it is the one of the start.
    if (monthDays.isNotEmpty || yearDays.isNotEmpty) return true;
    return switch (_freq) {
      'YEARLY' when weeks.isNotEmpty => d.weekday == start.weekday,
      'YEARLY' => d.day == start.day && (months.isNotEmpty || d.month == start.month),
      'MONTHLY' => d.day == start.day,
      'WEEKLY' => d.weekday == start.weekday,
      _ => true,
    };
  }

  /// The 4th of January is always in week 1.
  bool _isInWeek(DateTime d, int n) {
    for (final year in [d.year - 1, d.year, d.year + 1]) {
      final first = _weekStart(DateTime.utc(year, 1, 4));
      final next = _weekStart(DateTime.utc(year + 1, 1, 4));
      final week = (n > 0 ? first : next).add(Duration(days: 7 * (n > 0 ? n - 1 : n)));
      if (!week.isBefore(first) && week.isBefore(next) && _weekStart(d) == week) return true;
    }
    return false;
  }

  bool _isDay(DateTime d, String code) {
    final weekday = _codes.indexOf(code.substring(code.length - 2)) + 1;
    if (d.weekday != weekday) return false;
    if (code.length == 2) return true;
    final n = int.parse(code.substring(0, code.length - 2));
    final inMonth = _freq == 'MONTHLY' || parts.containsKey('BYMONTH');
    final same = [
      for (var i = DateTime.utc(d.year, inMonth ? d.month : 1);
          inMonth ? i.month == d.month : i.year == d.year;
          i = i.add(const Duration(days: 1)))
        if (i.weekday == weekday) i,
    ];
    return same.indexOf(d) == (n > 0 ? n - 1 : same.length + n);
  }
}

/// Rules of every kind found in calendars, with random values.
String _randomRule(Random r) {
  T pick<T>(List<T> values) => values[r.nextInt(values.length)];
  String some(List<Object> values, int max) =>
      ([...values]..shuffle(r)).take(1 + r.nextInt(max)).join(',');
  final days = some(_codes, 4);
  final monthDays = some([1, 2, 13, 15, 28, 29, 30, 31, -1, -2, -30], 3);
  final ordinals = some(['1MO', '2TU', '3WE', '4TH', '5FR', '-1SA', '-1FR', '-2SU'], 2);
  final months = some([for (var m = 1; m <= 12; m++) m], 3);
  final position = pick(['1', '-1', '2', '1,-1', '3']);
  final kind = pick([
    'DAILY', 'DAILY;BYDAY=$days', 'DAILY;BYMONTH=$months', 'DAILY;BYMONTHDAY=$monthDays', //
    'DAILY;BYHOUR=9,17;BYMINUTE=0,30',
    'WEEKLY', 'WEEKLY;BYDAY=$days', 'WEEKLY;BYDAY=$days', 'WEEKLY;BYMONTH=$months;BYDAY=$days',
    'WEEKLY;BYDAY=$days;BYSETPOS=$position',
    'MONTHLY', 'MONTHLY;BYMONTHDAY=$monthDays', 'MONTHLY;BYDAY=$ordinals', 'MONTHLY;BYDAY=$days',
    'MONTHLY;BYDAY=$days;BYSETPOS=$position', 'MONTHLY;BYDAY=FR;BYMONTHDAY=13',
    'MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1', 'MONTHLY;BYMONTH=$months;BYDAY=$ordinals',
    'YEARLY', 'YEARLY;BYMONTH=$months', 'YEARLY;BYMONTH=$months;BYMONTHDAY=$monthDays',
    'YEARLY;BYMONTHDAY=$monthDays', 'YEARLY;BYMONTH=$months;BYDAY=$ordinals',
    'YEARLY;BYDAY=${pick(['20MO', '-1FR', '1SU', '53TH'])}', 'YEARLY;BYDAY=$days',
    'YEARLY;BYYEARDAY=${some([1, 100, 200, 366, -1, -366], 3)}',
    'YEARLY;BYWEEKNO=${some([1, 20, 52, 53, -1, -53], 2)}',
    'YEARLY;BYWEEKNO=${some([1, 20, 52, 53, -1, -53], 2)};BYDAY=$days',
    'YEARLY;BYMONTH=$months;BYDAY=$days;BYSETPOS=$position',
    'HOURLY', 'HOURLY;BYDAY=$days;BYHOUR=8,12', 'HOURLY;BYMONTHDAY=$monthDays;BYMINUTE=15,45',
    'MINUTELY;BYDAY=$days;BYHOUR=2,3;BYMINUTE=0,20',
  ]);
  return [
    'FREQ=$kind',
    if (r.nextInt(3) == 0) 'INTERVAL=${pick([2, 3, 5])}',
    if (r.nextInt(3) == 0) 'WKST=${pick(_codes)}',
  ].join(';');
}

void main() {
  setUpAll(tzdata.initializeTimeZones);

  test('the occurrences are those of a day by day reading of the rule', () {
    final r = Random(5545);
    // Both hemispheres; clocks change at midnight in Santiago.
    const zones = [
      'Europe/Paris', 'America/New_York', 'America/Santiago', 'Australia/Sydney', //
      'Pacific/Auckland', 'Asia/Tokyo',
    ];
    const expander = RecurrenceExpander(maxOccurrences: 1 << 30);
    for (var i = 0; i < 1500; i++) {
      final zone = zones[r.nextInt(zones.length)];
      final location = tz.getLocation(zone);
      final allDay = r.nextInt(5) == 0;
      var rule = _randomRule(r);
      final subDaily = rule.contains('HOURLY') || rule.contains('MINUTELY');
      if (allDay && (subDaily || rule.contains('BYHOUR'))) continue;
      final start = allDay
          ? DateTime.utc(2019 + r.nextInt(8), 1 + r.nextInt(12), 1 + r.nextInt(31))
          : DateTime.utc(2019 + r.nextInt(8), 1 + r.nextInt(12), 1 + r.nextInt(31), r.nextInt(24),
              r.nextInt(4) * 15);
      final days = subDaily ? 60 : 1500;
      final windowStart = start.add(Duration(days: r.nextInt(3) == 0 ? 0 : r.nextInt(days)));
      final windowEnd = windowStart.add(Duration(days: 1 + r.nextInt(subDaily ? 40 : 500)));

      DateTime instant(DateTime wall) => allDay
          ? DateTime(wall.year, wall.month, wall.day)
          : _utc(location, wall).toLocal();

      // The end of the rule, as a number of times or as a date.
      final reference = _Reference(rule, start);
      DateTime? until;
      switch (r.nextInt(4)) {
        case 0:
          rule = '$rule;COUNT=${1 + r.nextInt(60)}';
        case 1:
          until = start.add(Duration(days: r.nextInt(days)));
          rule = '$rule;UNTIL=${_iCalendar(allDay ? until : _utc(location, until), allDay)}';
      }
      var walls = _Reference(rule.split(';UNTIL').first, reference.start).until(windowEnd);
      if (until != null) walls = walls.where((d) => !d.isAfter(until!)).toList();

      // Some occurrences removed, one added.
      final removed = [for (final d in walls) if (r.nextInt(10) == 0) d];
      final added = [if (r.nextInt(4) == 0) windowStart.add(Duration(days: r.nextInt(30)))];
      final expected = {start, ...walls, ...added}.difference(removed.toSet()).map(instant).where(
          (d) => !d.isBefore(instant(windowStart)) && d.isBefore(instant(windowEnd))).toSet().toList()
        ..sort();

      final event = CalendarEvent(
        id: 'e',
        calendarId: 'c',
        title: 't',
        start: instant(start),
        end: allDay ? addDays(instant(start), 1) : instant(start),
        allDay: allDay,
        timeZone: allDay ? null : zone,
        rrule: rule,
        exdates: removed.map(instant).toList(),
        rdates: added.map(instant).toList(),
      );
      final actual = expander
          .occurrences(event, DateRange(instant(windowStart), instant(windowEnd)))
          .map((o) => o.$1)
          .toList();
      expect(actual, expected, reason: '#$i $rule from $start ($zone), $windowStart to $windowEnd');
    }
  });
}

DateTime _utc(tz.Location location, DateTime wall) => DateTime.fromMillisecondsSinceEpoch(
    tz.TZDateTime(location, wall.year, wall.month, wall.day, wall.hour, wall.minute)
        .millisecondsSinceEpoch,
    isUtc: true);

String _iCalendar(DateTime d, bool dateOnly) {
  final s = d.toIso8601String().replaceAll(RegExp('[-:]|[.].*'), '');
  return dateOnly ? s.substring(0, 8) : '${s}Z';
}

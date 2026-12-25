/// Expansion of RFC 5545 recurrence rules.
library;

enum Frequency { yearly, monthly, weekly, daily, hourly, minutely, secondly }

/// iCalendar weekdays, Monday first like [DateTime.weekday].
const weekdayCodes = ['MO', 'TU', 'WE', 'TH', 'FR', 'SA', 'SU'];

/// [DateTime.weekday] of an iCalendar weekday, null for anything else.
int? weekdayFromCode(String? code) {
  final i = code == null ? -1 : weekdayCodes.indexOf(code.trim().toUpperCase());
  return i < 0 ? null : i + 1;
}

/// Last year a rule is expanded to (iCalendar dates have four digits).
const _maxYear = 9999;

/// Days (or hours, minutes, seconds for shorter periods) looked at by one
/// expansion: more than 250 years of days. A rule that never matches ("the
/// 30th of February") gives up instead of blocking the app.
const _maxSteps = 100000;

/// Periods that cover more than [_maxYear] years: a larger INTERVAL never
/// repeats.
const _maxInterval = {
  Frequency.yearly: 10000,
  Frequency.monthly: 10000 * 12,
  Frequency.weekly: 10000 * 53,
  Frequency.daily: 10000 * 366,
  Frequency.hourly: 10000 * 366 * 24,
  Frequency.minutely: 10000 * 366 * 24 * 60,
  Frequency.secondly: 10000 * 366 * 24 * 3600,
};

/// A recurrence rule ready to be expanded.
///
/// Dates are wall-clock times written as UTC [DateTime]s (see `WallClock`).
/// The end given by UNTIL depends on the time zone of the event: it is left to
/// the caller.
class RecurrencePattern {
  RecurrencePattern._({
    required this.frequency,
    required this.interval,
    required this.count,
    required this.weekStart,
    required this.months,
    required this.weeks,
    required this.yearDays,
    required this.monthDays,
    required this.weekDays,
    required this.hours,
    required this.minutes,
    required this.seconds,
    required this.positions,
  });

  final Frequency frequency;
  final int interval;
  final int? count;

  /// WKST, [DateTime.monday] by default.
  final int weekStart;
  final List<int> months;
  final List<int> weeks;
  final List<int> yearDays;
  final List<int> monthDays;

  /// Weekdays, with their position in the month or year ("2TU") when the rule
  /// gives one.
  final List<({int? position, int weekday})> weekDays;
  final List<int> hours;
  final List<int> minutes;
  final List<int> seconds;
  final List<int> positions;

  /// Last instance of a rule with a COUNT, by start of the series.
  final Map<DateTime, DateTime?> _countEnds = {};

  /// Reads the [parts] of a rule (upper case names). Returns null for a rule
  /// that is not valid or not supported.
  static RecurrencePattern? parse(Map<String, String> parts) {
    final name = parts['FREQ']?.trim().toLowerCase();
    final frequency = Frequency.values.where((f) => f.name == name).firstOrNull;
    if (frequency == null) return null;
    // Rules of other calendar systems (RFC 7529).
    if ((parts['RSCALE'] ?? 'GREGORIAN').trim().toUpperCase() != 'GREGORIAN') return null;

    final interval = int.tryParse(parts['INTERVAL']?.trim() ?? '1');
    final count = int.tryParse(parts['COUNT']?.trim() ?? '1');
    final weekStart = weekdayFromCode(parts['WKST'] ?? 'MO');
    if (interval == null || interval < 1 || count == null || count < 1 || weekStart == null) {
      return null;
    }

    var valid = true;
    List<int> numbers(String key, int min, int max, {bool signed = false}) {
      final values = <int>{};
      for (final item in (parts[key] ?? '').split(',')) {
        if (item.trim().isEmpty) continue;
        final n = int.tryParse(item.trim());
        if (n == null || (signed ? n == 0 || n.abs() > max : n < min || n > max)) {
          valid = false;
        } else {
          values.add(n);
        }
      }
      return values.toList()..sort();
    }

    // "The 3rd Tuesday" only makes sense in a month or a year.
    final positioned = frequency == Frequency.monthly ||
        (frequency == Frequency.yearly && (parts['BYWEEKNO'] ?? '').isEmpty);
    final weekDays = <({int? position, int weekday})>{};
    for (final item in (parts['BYDAY'] ?? '').split(',')) {
      if (item.trim().isEmpty) continue;
      final m = RegExp(r'^([+-]?\d{1,2})?([A-Z]{2})$').firstMatch(item.trim().toUpperCase());
      final weekday = weekdayFromCode(m?.group(2));
      if (weekday == null) return null;
      final position = int.tryParse(m!.group(1) ?? '');
      if (position == 0) return null;
      weekDays.add((position: positioned ? position : null, weekday: weekday));
    }

    final pattern = RecurrencePattern._(
      frequency: frequency,
      interval: interval > _maxInterval[frequency]! ? _maxInterval[frequency]! : interval,
      count: parts['COUNT'] == null ? null : count,
      weekStart: weekStart,
      months: numbers('BYMONTH', 1, 12),
      weeks: numbers('BYWEEKNO', 1, 53, signed: true),
      yearDays: numbers('BYYEARDAY', 1, 366, signed: true),
      monthDays: numbers('BYMONTHDAY', 1, 31, signed: true),
      weekDays: weekDays.toList(),
      hours: numbers('BYHOUR', 0, 23),
      minutes: numbers('BYMINUTE', 0, 59),
      // 60 is a leap second, which wall clocks do not show.
      seconds: numbers('BYSECOND', 0, 60).where((s) => s < 60).toList(),
      positions: numbers('BYSETPOS', 1, 366, signed: true),
    );
    return valid ? pattern : null;
  }

  /// Instances of a series starting at [start], in order. Only those from
  /// [from] to [to] (included) are computed: earlier ones cost nothing.
  /// [start] itself is an instance only when it matches the rule.
  Iterable<DateTime> instances(DateTime start, {DateTime? from, DateTime? to}) {
    var last = to;
    if (count != null) {
      if (_countEnds.length > 100) _countEnds.clear();
      final end = _countEnds.putIfAbsent(start, () => _countEnd(start));
      if (end != null && (last == null || end.isBefore(last))) last = end;
    }
    return _walk(start, from, last);
  }

  /// The instance number [count]. Null when it is out of reach: the series is
  /// then as good as endless.
  DateTime? _countEnd(DateTime start) {
    final e = _Expansion(this, start);
    final onePerPeriod = frequency.index >= Frequency.weekly.index &&
        [months, weeks, yearDays, monthDays, weekDays, hours, minutes, seconds, positions]
            .every((part) => part.isEmpty);
    if (onePerPeriod) {
      final periods = (count! - 1) * interval;
      if (periods > _maxInterval[frequency]!) return null;
      return start.add(e.periodStart(count! - 1).difference(e.periodStart(0)));
    }
    var n = 0;
    for (final d in _walk(start, null, null)) {
      if (++n == count) return d;
    }
    return null;
  }

  Iterable<DateTime> _walk(DateTime start, DateTime? from, DateTime? to) sync* {
    final e = _Expansion(this, start);
    final first = from == null || from.isBefore(start) ? start : from;
    var k = e.periodAt(first);
    for (var steps = 0; steps < _maxSteps; steps += e.stepsPerPeriod) {
      final period = e.periodStart(k);
      if (period.year > _maxYear || (to != null && period.isAfter(to))) return;
      final skipTo = e.nextMatchingPeriod(k, period);
      if (skipTo != k) {
        k = skipTo;
        continue;
      }
      for (final d in e.instancesIn(period)) {
        if (d.isBefore(first)) continue;
        if (to != null && d.isAfter(to)) return;
        yield d;
      }
      k++;
    }
  }
}

/// A rule applied to a series: what the rule leaves out (the weekday, the time
/// of day…) is taken from the start of the series.
class _Expansion {
  _Expansion(this.rule, this.start)
      : months = rule.months,
        monthDays = rule.monthDays,
        weekDays = rule.weekDays,
        hours = rule.hours,
        minutes = rule.minutes,
        seconds = rule.seconds {
    final f = rule.frequency;
    if (rule.weekDays.isEmpty && rule.monthDays.isEmpty && rule.yearDays.isEmpty) {
      if (f == Frequency.weekly || (f == Frequency.yearly && rule.weeks.isNotEmpty)) {
        weekDays = [(position: null, weekday: start.weekday)];
      } else if (f == Frequency.monthly || f == Frequency.yearly) {
        monthDays = [start.day];
        if (f == Frequency.yearly && months.isEmpty) months = [start.month];
      }
    }
    if (hours.isEmpty && f.index < Frequency.hourly.index) hours = [start.hour];
    if (minutes.isEmpty && f.index < Frequency.minutely.index) minutes = [start.minute];
    if (seconds.isEmpty && f.index < Frequency.secondly.index) seconds = [start.second];
  }

  final RecurrencePattern rule;
  final DateTime start;
  List<int> months;
  List<int> monthDays;
  List<({int? position, int weekday})> weekDays;
  List<int> hours;
  List<int> minutes;
  List<int> seconds;

  late final DateTime _firstWeek = _weekOf(start);

  DateTime _weekOf(DateTime d) =>
      DateTime.utc(d.year, d.month, d.day - (d.weekday - rule.weekStart) % 7);

  late final int stepsPerPeriod = switch (rule.frequency) {
    Frequency.yearly => months.isEmpty ? 365 : months.length * 30,
    Frequency.monthly => 30,
    Frequency.weekly => 7,
    _ => 1,
  };

  /// Start of the period number [k] (a year, a month… every INTERVAL).
  DateTime periodStart(int k) {
    final n = k * rule.interval;
    final s = start;
    return switch (rule.frequency) {
      Frequency.yearly => DateTime.utc(s.year + n),
      Frequency.monthly => DateTime.utc(s.year, s.month + n),
      Frequency.weekly => DateTime.utc(_firstWeek.year, _firstWeek.month, _firstWeek.day + 7 * n),
      Frequency.daily => DateTime.utc(s.year, s.month, s.day + n),
      Frequency.hourly => DateTime.utc(s.year, s.month, s.day, s.hour + n),
      Frequency.minutely => DateTime.utc(s.year, s.month, s.day, s.hour, s.minute + n),
      Frequency.secondly => DateTime.utc(s.year, s.month, s.day, s.hour, s.minute, s.second + n),
    };
  }

  /// Number of the last period starting at or before [d].
  int periodAt(DateTime d) {
    if (!d.isAfter(start)) return 0;
    int since(DateTime origin, Duration unit) =>
        d.difference(origin).inMicroseconds ~/ unit.inMicroseconds;
    final n = switch (rule.frequency) {
      Frequency.yearly => d.year - start.year,
      Frequency.monthly => (d.year - start.year) * 12 + d.month - start.month,
      Frequency.weekly => since(_firstWeek, const Duration(days: 7)),
      Frequency.daily => since(periodStart(0), const Duration(days: 1)),
      Frequency.hourly => since(periodStart(0), const Duration(hours: 1)),
      Frequency.minutely => since(periodStart(0), const Duration(minutes: 1)),
      Frequency.secondly => since(periodStart(0), const Duration(seconds: 1)),
    };
    return n ~/ rule.interval;
  }

  /// [k] when its [period] may have instances, else the next period worth
  /// visiting: a rule by the second does not go through the hours it excludes
  /// one second at a time.
  int nextMatchingPeriod(int k, DateTime period) {
    if (rule.frequency.index < Frequency.hourly.index) return k;
    final p = period;
    DateTime? next;
    if (!_dayMatches(DateTime.utc(p.year, p.month, p.day))) {
      next = DateTime.utc(p.year, p.month, p.day + 1);
    } else if (hours.isNotEmpty && !hours.contains(p.hour)) {
      next = DateTime.utc(p.year, p.month, p.day, p.hour + 1);
    } else if (rule.frequency.index >= Frequency.minutely.index &&
        minutes.isNotEmpty &&
        !minutes.contains(p.minute)) {
      next = DateTime.utc(p.year, p.month, p.day, p.hour, p.minute + 1);
    }
    // The first period starting at or after [next].
    return next == null ? k : periodAt(next.subtract(const Duration(seconds: 1))) + 1;
  }

  Iterable<DateTime> instancesIn(DateTime period) {
    final all = _allIn(period);
    if (rule.positions.isEmpty) return all;
    final list = all.toList();
    final picked = {
      for (final p in rule.positions)
        if (p.abs() <= list.length) p > 0 ? p - 1 : list.length + p,
    }.toList()
      ..sort();
    return [for (final i in picked) list[i]];
  }

  Iterable<DateTime> _allIn(DateTime p) sync* {
    switch (rule.frequency) {
      case Frequency.hourly:
        yield* _times(p, [p.hour], minutes, seconds);
      case Frequency.minutely:
        yield* _times(p, [p.hour], [p.minute], seconds);
      case Frequency.secondly:
        if (seconds.isEmpty || seconds.contains(p.second)) yield p;
      case Frequency.daily:
        if (_dayMatches(p)) yield* _times(p, hours, minutes, seconds);
      case Frequency.weekly:
        yield* _days(p, 7);
      case Frequency.monthly:
        if (months.isEmpty || months.contains(p.month)) {
          yield* _days(p, _daysInMonth(p.year, p.month));
        }
      case Frequency.yearly:
        for (var m = 1; m <= 12; m++) {
          if (months.isNotEmpty && !months.contains(m)) continue;
          yield* _days(DateTime.utc(p.year, m), _daysInMonth(p.year, m));
        }
    }
  }

  Iterable<DateTime> _days(DateTime first, int length) sync* {
    for (var i = 0; i < length; i++) {
      final day = DateTime.utc(first.year, first.month, first.day + i);
      if (_dayMatches(day)) yield* _times(day, hours, minutes, seconds);
    }
  }

  static Iterable<DateTime> _times(
      DateTime day, List<int> hours, List<int> minutes, List<int> seconds) sync* {
    for (final h in hours) {
      for (final m in minutes) {
        for (final s in seconds) {
          yield DateTime.utc(day.year, day.month, day.day, h, m, s);
        }
      }
    }
  }

  static int _daysInMonth(int year, int month) => DateTime.utc(year, month + 1, 0).day;

  static int _dayOfYear(DateTime d) => d.difference(DateTime.utc(d.year)).inDays + 1;

  /// Whether [values] has [n], counted from the start or, for negative values,
  /// from the end of a period of [length].
  static bool _has(List<int> values, int n, int length) =>
      values.contains(n) || values.contains(n - length - 1);

  bool _dayMatches(DateTime day) {
    if (months.isNotEmpty && !months.contains(day.month)) return false;
    if (monthDays.isNotEmpty && !_has(monthDays, day.day, _daysInMonth(day.year, day.month))) {
      return false;
    }
    if (rule.yearDays.isNotEmpty && !_has(rule.yearDays, _dayOfYear(day), _daysInYear(day.year))) {
      return false;
    }
    if (rule.weeks.isNotEmpty) {
      final (year, week) = _weekNumber(day);
      if (!_has(rule.weeks, week, _weekNumber(DateTime.utc(year, 12, 28)).$2)) return false;
    }
    return weekDays.isEmpty ||
        weekDays.any((w) =>
            w.weekday == day.weekday && (w.position == null || _isAtPosition(day, w.position!)));
  }

  static int _daysInYear(int year) => _dayOfYear(DateTime.utc(year, 12, 31));

  /// Year and number of the week of [day]: week 1 has at least four days in
  /// the year.
  (int, int) _weekNumber(DateTime day) {
    final fourth = _weekOf(day).add(const Duration(days: 3));
    return (fourth.year, (_dayOfYear(fourth) - 1) ~/ 7 + 1);
  }

  bool _isAtPosition(DateTime day, int position) {
    final inMonth = rule.frequency == Frequency.monthly || months.isNotEmpty;
    final n = inMonth ? day.day : _dayOfYear(day);
    final length = inMonth ? _daysInMonth(day.year, day.month) : _daysInYear(day.year);
    return position > 0 ? (n - 1) ~/ 7 + 1 == position : -((length - n) ~/ 7 + 1) == position;
  }
}

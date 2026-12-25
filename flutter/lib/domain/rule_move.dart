import '../core/date_utils.dart';
import 'recurrence.dart';
import 'recurrence_pattern.dart';

/// [rule] with its date-bound parts (BYDAY, BYMONTHDAY, BYMONTH) following an
/// occurrence moved from [from] to [to]: "every Monday" moved to a Tuesday
/// becomes "every Tuesday", "the 2nd Tuesday" moved to the 3rd Wednesday
/// becomes "the 3rd Wednesday", "the 15th" moved to the 16th becomes "the
/// 16th". Values that do not match the old date are kept, and a part is left
/// as it is when the new value is already in it.
String rruleMovedBy(String rule, DateTime from, DateTime to) => RuleMove(rule, from, to).rule;

/// How a series follows one of its occurrences moved from one wall-clock time
/// to another (see `EventClock`).
class OccurrenceMove {
  OccurrenceMove._(this.rule, this._days, this._times);

  /// [allDay] is the type of the series after the move. Without a [rule], all
  /// the dates of the series move together.
  factory OccurrenceMove(String? rule, DateTime from, DateTime to, {required bool allDay}) {
    final days = rule == null ? RuleMove._('', RuleMove._shift(from, to)) : RuleMove(rule, from, to);
    final times = TimeMove(days.rule, from, to, allDay: allDay);
    return OccurrenceMove._(rule == null ? null : times.rule, days, times);
  }

  /// The rule once the occurrence was moved.
  final String? rule;
  final RuleMove _days;
  final TimeMove _times;

  /// False when the rule cannot express the move: the occurrences then keep
  /// their day, or their time.
  bool get follows => _days.followsDay && _times.follows;

  /// New wall-clock time of the occurrence that was at [wall]. Null when the
  /// new rule has none.
  DateTime? call(DateTime wall) {
    final date = _days.date(wall);
    return date?.add(Duration(seconds: _times.secondOfDay(wall)));
  }
}

/// How the days of a rule follow one of its occurrences moved to another day.
///
/// In a rule with several days ("Mondays and Wednesdays"), only the day that
/// was moved changes.
class RuleMove {
  const RuleMove._(this.rule, this._date) : followsDay = true;

  /// The rule keeps its days: the move cannot be written as a change of the
  /// rule (a weekday moved to another weekday of "Monday to Friday", "the last
  /// working day"…).
  const RuleMove._keep(this.rule)
      : _date = _same,
        followsDay = false;

  factory RuleMove(String rule, DateTime from, DateTime to) {
    if (daysBetween(from, to) == 0) return RuleMove._(rule, _same);
    final parsed = parseRrule(rule);
    final parts = Map.of(parsed.parts);
    final byDay = _items(parts['BYDAY']);
    final others = parts.keys.toSet().difference(const {
      'FREQ', 'INTERVAL', 'COUNT', 'UNTIL', 'WKST', 'BYHOUR', 'BYMINUTE', 'BYSECOND', //
    });
    final single = others.length == 1 ? others.single : null;
    final everyPeriod = parsed.interval == 1;
    return switch (parts['FREQ']?.toUpperCase()) {
          'WEEKLY' when others.isEmpty || single == 'BYDAY' => _weekdays(rule, parts, byDay, from, to),
          // "Every Friday" written as "every day that is a Friday", or as
          // "every Friday of every month".
          'DAILY' when single == 'BYDAY' && everyPeriod => _weekdays(rule, parts, byDay, from, to),
          'MONTHLY' when single == 'BYDAY' && everyPeriod && byDay.every((d) => d.length == 2) =>
            _weekdays(rule, parts, byDay, from, to),
          'MONTHLY' || 'YEARLY' => _monthly(rule, parts, byDay, others, from, to),
          'DAILY' || 'HOURLY' || 'MINUTELY' || 'SECONDLY' when others.isEmpty =>
            RuleMove._(rule, _shift(from, to)),
          _ => null,
        } ??
        RuleMove._keep(rule);
  }

  /// The rule once the occurrence was moved.
  final String rule;

  /// False when the rule keeps its days although the occurrence changed day.
  final bool followsDay;
  final DateTime? Function(DateTime date) _date;

  /// New date (UTC midnight) of the occurrence that was on [date]. Null when
  /// the new rule has none: there is no 31st in some months.
  DateTime? date(DateTime date) => _date(DateTime.utc(date.year, date.month, date.day));

  static DateTime _same(DateTime d) => d;

  static DateTime Function(DateTime) _shift(DateTime from, DateTime to) {
    final days = daysBetween(from, to);
    return (d) => DateTime.utc(d.year, d.month, d.day + days);
  }

  static List<String> _items(String? value) => [
        for (final item in (value ?? '').split(','))
          if (item.trim().isNotEmpty) item.trim().toUpperCase(),
      ];

  static int _length(DateTime month) => DateTime.utc(month.year, month.month + 1, 0).day;

  static bool _isSameWeek(DateTime a, DateTime b, int weekStart) =>
      daysBetween(a, b) + (a.weekday - weekStart) % 7 == (b.weekday - weekStart) % 7;

  /// Weeks with one or several weekdays. Null when the move does not fit.
  static RuleMove? _weekdays(
      String rule, Map<String, String> parts, List<String> byDay, DateTime from, DateTime to) {
    final shift = _shift(from, to);
    final old = weekdayCode(from), now = weekdayCode(to);
    if (byDay.isEmpty) return RuleMove._(rule, shift);
    if (!byDay.contains(old)) return null;
    if (byDay.length > 1) {
      // The other days stay: further than that, the moved day would skip some
      // of them, or land in a week the rule jumps over.
      final sameWeek = _isSameWeek(from, to, weekdayFromCode(parts['WKST'] ?? 'MO') ?? 1);
      final near = daysBetween(from, to).abs() < 7 && (parts['INTERVAL'] ?? '1') == '1';
      if (byDay.contains(now) || !(sameWeek || near)) return null;
    }
    parts['BYDAY'] = [for (final d in byDay) d == old ? now : d].join(',');
    return RuleMove._(joinRrule(parts),
        byDay.length == 1 ? shift : (d) => d.weekday == from.weekday ? shift(d) : d);
  }

  /// Days of the month: "the 15th", "the last day", "the 2nd Tuesday". Null
  /// when the move does not fit.
  static RuleMove? _monthly(String rule, Map<String, String> parts, List<String> byDay,
      Set<String> others, DateTime from, DateTime to) {
    final yearly = parts['FREQ']!.toUpperCase() == 'YEARLY';
    final setPosition = parts['BYSETPOS'];
    final byMonth = _items(parts['BYMONTH']), byMonthDay = _items(parts['BYMONTHDAY']);
    // "BYDAY=TU;BYSETPOS=2" is another way to write "2TU".
    final usesPosition = setPosition != null &&
        int.tryParse(setPosition) != null &&
        byDay.length == 1 &&
        byDay.single.length == 2 &&
        (!yearly || byMonth.length == 1);
    final known = {'BYMONTH', byDay.isEmpty ? 'BYMONTHDAY' : 'BYDAY', if (usesPosition) 'BYSETPOS'};
    if (!known.containsAll(others)) return null;
    // Without a month, a yearly rule by day covers every month, or counts the
    // weekdays of the whole year.
    if (yearly && byMonth.isEmpty && others.isNotEmpty) return null;

    final months = (to.year - from.year) * 12 + to.month - from.month;
    final oneMonth = byMonth.length <= 1;
    // A rule that lists months ("in March and September") keeps them.
    if (months != 0 && byMonth.isNotEmpty && (!yearly || !oneMonth)) return null;

    final days = byDay.isEmpty
        ? [
            if (byMonthDay.isEmpty) _MonthDay(from.day),
            for (final d in byMonthDay) ?_MonthDay.tryParse(d),
          ]
        : [for (final d in byDay) ?_MonthDay.tryParse(usesPosition ? '$setPosition$d' : d)];
    // "Every Friday" among days with a position.
    if (days.length < byDay.length || days.length < byMonthDay.length) return null;
    final moved = days.where((d) => d.resolve(from)?.day == from.day).firstOrNull;
    if (moved == null) return null;
    final now = moved.replacement(to, fromEnd: moved.number < 0 && months == 0);
    if (days.length > 1 && (days.contains(now) || months != 0)) return null;

    if (byMonthDay.isNotEmpty || byDay.isNotEmpty) {
      final list = [for (final d in days) d == moved ? now : d];
      if (usesPosition) {
        parts['BYSETPOS'] = '${now.number}';
        parts['BYDAY'] = weekdayCode(to);
      } else {
        parts[byDay.isEmpty ? 'BYMONTHDAY' : 'BYDAY'] = list.join(',');
      }
    }
    if (yearly && oneMonth && byMonth.isNotEmpty) parts['BYMONTH'] = '${to.month}';

    final shift = _shift(from, to);
    return RuleMove._(joinRrule(parts), (d) {
      if (moved.resolve(d) == d) return now.resolve(DateTime.utc(d.year, d.month + months));
      // A date the rule does not give (EXDATE, RDATE) follows a rule with a
      // single day.
      return days.length == 1 ? shift(d) : d;
    });
  }
}

/// How the times of a rule (BYHOUR, BYMINUTE, BYSECOND, for rules that give
/// them) follow one of its occurrences moved to another time of day.
class TimeMove {
  const TimeMove._(this.rule, this.secondOfDay, {this.follows = true});

  factory TimeMove(String rule, DateTime from, DateTime to, {required bool allDay}) {
    final parts = Map.of(parseRrule(rule).parts);
    if (allDay) {
      ['BYHOUR', 'BYMINUTE', 'BYSECOND'].forEach(parts.remove);
      return TimeMove._(joinRrule(parts), (_) => 0);
    }
    final change = _seconds(to) - _seconds(from);
    if (change == 0) return TimeMove._(rule, _seconds);
    final lists = {
      for (final key in ['BYHOUR', 'BYMINUTE', 'BYSECOND'])
        if (RuleMove._items(parts[key]) case final list when list.isNotEmpty) key: list,
    };
    final fields = {
      'BYHOUR': (DateTime d) => d.hour,
      'BYMINUTE': (DateTime d) => d.minute,
      'BYSECOND': (DateTime d) => d.second,
    };
    final several = lists.keys.where((key) => lists[key]!.length > 1).toList();
    if (several.isEmpty) {
      for (final key in lists.keys) {
        parts[key] = '${fields[key]!(to)}';
      }
      return TimeMove._(joinRrule(parts), (d) => _seconds(d) + change);
    }
    // "At 8, 12 and 20": only the time that was moved changes.
    final key = several.first;
    final field = fields[key]!;
    final values = [for (final v in lists[key]!) int.tryParse(v)];
    final onlyField = fields.keys.every((k) => k == key || fields[k]!(from) == fields[k]!(to));
    if (several.length > 1 || !onlyField || !values.contains(field(from)) || values.contains(field(to))) {
      return TimeMove._(rule, _seconds, follows: false);
    }
    parts[key] = [for (final v in values) v == field(from) ? field(to) : v].join(',');
    return TimeMove._(
        joinRrule(parts), (d) => _seconds(d) + (field(d) == field(from) ? change : 0));
  }

  final String rule;

  /// New time, in seconds from midnight, of the occurrence at a wall-clock
  /// time.
  final int Function(DateTime wall) secondOfDay;

  /// False when the rule keeps its times although the occurrence moved.
  final bool follows;

  static int _seconds(DateTime d) => d.hour * 3600 + d.minute * 60 + d.second;
}

/// A day of the month as written in a rule: "15", "-1", "2TU", "-1FR".
class _MonthDay {
  const _MonthDay(this.number, [this.weekday]);

  static _MonthDay? tryParse(String item) {
    final m = RegExp(r'^([+-]?\d+)([A-Z]{2})?$').firstMatch(item);
    if (m == null) return null;
    final number = int.parse(m.group(1)!);
    final weekday = m.group(2) == null ? null : weekdayFromCode(m.group(2)!);
    if (number == 0 || (m.group(2) != null && weekday == null)) return null;
    return _MonthDay(number, weekday);
  }

  /// Day of the month, or position of [weekday] in the month. Negative values
  /// count from the end.
  final int number;
  final int? weekday;

  /// The same kind of day for [date].
  _MonthDay replacement(DateTime date, {required bool fromEnd}) {
    final left = RuleMove._length(date) - date.day;
    if (weekday == null) return _MonthDay(fromEnd ? -left - 1 : date.day);
    final position = fromEnd ? -(left ~/ 7 + 1) : (date.day - 1) ~/ 7 + 1;
    // Most months have no 5th Friday: it is the last one (or the first one,
    // counted from the end).
    return _MonthDay(position.abs() == 5 && position != number ? -position.sign : position, date.weekday);
  }

  /// This day in the month of [month], null when the month has none.
  DateTime? resolve(DateTime month) {
    final length = RuleMove._length(month);
    final int day;
    if (weekday == null) {
      day = number > 0 ? number : length + number + 1;
    } else if (number > 0) {
      final first = DateTime.utc(month.year, month.month);
      day = 1 + (weekday! - first.weekday) % 7 + (number - 1) * 7;
    } else {
      final last = DateTime.utc(month.year, month.month, length);
      day = length - (last.weekday - weekday!) % 7 + (number + 1) * 7;
    }
    return day < 1 || day > length ? null : DateTime.utc(month.year, month.month, day);
  }

  @override
  String toString() => weekday == null ? '$number' : '$number${weekdayCodes[weekday! - 1]}';

  @override
  bool operator ==(Object other) =>
      other is _MonthDay && other.number == number && other.weekday == weekday;

  @override
  int get hashCode => Object.hash(number, weekday);
}

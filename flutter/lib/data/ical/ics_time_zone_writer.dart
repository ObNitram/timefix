/// Writes the `VTIMEZONE` that RFC 5545 requires for each `TZID` of a file:
/// clients without a time zone database of their own rely on it.
library;

import 'dart:math' as math;

import 'package:timezone/timezone.dart' as tz;

import '../../domain/recurrence.dart';
import 'ics_dates.dart';
import 'ics_document.dart';
import 'ics_time_zones.dart';

/// Adds to [calendar] the definition of every zone it uses without defining
/// it. Names that nothing explains are left as they are.
void addMissingTimeZones(IcsComponent calendar, {required DateTime now}) {
  final used = <String, (int, int)>{}; // first and last year
  var repeats = false;
  void scan(IcsComponent c) {
    for (final p in c.properties) {
      repeats |= p.name == 'RRULE';
      final tzid = p.param('TZID');
      final year = p.value.length < 4 ? null : int.tryParse(p.value.substring(0, 4));
      if (tzid == null || year == null) continue;
      final (from, to) = used[tzid] ?? (year, year);
      used[tzid] = (math.min(from, year), math.max(to, year));
    }
    c.nodes.whereType<IcsComponent>().forEach(scan);
  }

  calendar.nodes.whereType<IcsComponent>().where((c) => c.name.toUpperCase() != 'VTIMEZONE').forEach(scan);
  for (final c in calendar.components('VTIMEZONE')) {
    final id = c.property('TZID')?.value.trim();
    used
      ..remove(id)
      ..remove(unescapeText(id ?? ''));
  }
  if (used.isEmpty) return;

  var at = calendar.nodes
      .indexWhere((n) => n is IcsComponent && n.name.toUpperCase() != 'VTIMEZONE');
  if (at < 0) at = calendar.nodes.length;
  for (final MapEntry(key: tzid, value: (from, to)) in used.entries) {
    final location = IcsTimeZones.byName(tzid);
    if (location == null) continue;
    // The years around let the event move without a new definition.
    final last = repeats ? math.max(to, now.year) : to;
    calendar.nodes.insert(
        at++,
        timeZoneComponent(tzid, location,
            from: DateTime.utc(from - 1), to: DateTime.utc(last + 10)));
  }
}

/// Definition of [location] under the name [tzid], right for the dates
/// between [from] and [to] at least.
IcsComponent timeZoneComponent(String tzid, tz.Location location,
    {required DateTime from, required DateTime to}) {
  final changes = _changesOf(location);
  final current = changes.lastIndexWhere((c) => !c.at.isAfter(from));
  final relevant = [
    for (var i = current < 0 ? 0 : current; i < changes.length; i++) changes[i],
  ];
  final blocks = <IcsComponent>[];
  if (relevant.isEmpty || (current == changes.length - 1 && from.year >= 1970)) {
    // The clocks no longer change.
    final zone = location.timeZone(from.millisecondsSinceEpoch);
    final start = DateTime.utc(1970);
    blocks.add(_block(_Change(start.subtract(zone.offset), zone.offset, zone)));
  } else {
    if (current < 0) {
      // Before the first change known.
      final zone = location.timeZone(from.millisecondsSinceEpoch);
      blocks.add(_block(_Change(from, zone.offset, zone)));
    }
    final kinds = <(Duration, tz.TimeZone), List<_Change>>{};
    for (final c in changes) {
      kinds.putIfAbsent((c.from, c.to), () => []).add(c);
    }
    for (final kind in kinds.values) {
      final yearly = _YearlyRule.of(kind);
      final others = [
        for (final c in kind.take(yearly?.first ?? kind.length))
          if (relevant.contains(c) && !c.at.isAfter(to)) c,
      ];
      if (others.isNotEmpty) blocks.add(_block(others.first, dates: others));
      if (yearly != null && kind[yearly.first].at.isBefore(to)) {
        blocks.add(_block(kind[yearly.first], rule: yearly.rule));
      }
    }
    blocks.sort((a, b) => a.property('DTSTART')!.value.compareTo(b.property('DTSTART')!.value));
  }
  return IcsComponent('VTIMEZONE', [IcsLine('TZID:${escapeText(tzid)}'), ...blocks]);
}

/// A change of the clocks of a zone.
class _Change {
  _Change(this.at, this.from, this.to);

  final DateTime at;
  final Duration from;
  final tz.TimeZone to;

  /// What the clocks show when they change.
  DateTime get wall => at.toUtc().add(from);
}

List<_Change> _changesOf(tz.Location location) {
  final changes = <_Change>[];
  for (var i = 0; i < location.transitionAt.length; i++) {
    // The first entry stands for "since ever".
    if (location.transitionAt[i] <= tz.minTime) continue;
    final at = DateTime.fromMillisecondsSinceEpoch(location.transitionAt[i], isUtc: true);
    if (at.year > _lastYear) break;
    final before = location.timeZone(location.transitionAt[i] - 1);
    final after = location.zones[location.transitionZone[i]];
    if (before != after) changes.add(_Change(at, before.offset, after));
  }
  return changes;
}

/// Last year of the time zone database.
const _lastYear = 2037;

/// Block of a change that happens at [c], then as [rule] tells or at [dates].
IcsComponent _block(_Change c, {String? rule, List<_Change> dates = const []}) {
  return IcsComponent.ofLines(c.to.isDst ? 'DAYLIGHT' : 'STANDARD', [
    'DTSTART:${IcsDateForm.wallTime(c.wall)}',
    'TZOFFSETFROM:${_offset(c.from)}',
    'TZOFFSETTO:${_offset(c.to.offset)}',
    if (rule != null) 'RRULE:$rule',
    // One per line, with the first one too: some readers only take the first
    // date of a list, and skip DTSTART when there is an RDATE.
    if (dates.length > 1)
      for (final d in dates) 'RDATE:${IcsDateForm.wallTime(d.wall)}',
    'TZNAME:${c.to.abbreviation}',
  ]);
}

String _offset(Duration d) {
  String two(int v) => v.toString().padLeft(2, '0');
  final s = d.inSeconds.abs();
  return '${d.isNegative ? '-' : '+'}${two(s ~/ 3600)}${two(s ~/ 60 % 60)}${s % 60 == 0 ? '' : two(s % 60)}';
}

/// "The last Sunday of March at 02:00, every year from [first] on".
class _YearlyRule {
  _YearlyRule(this.first, this.rule);

  /// Index of the first change the rule covers.
  final int first;
  final String rule;

  /// The rule the last [changes] follow, if they follow one until the end of
  /// the database.
  static _YearlyRule? of(List<_Change> changes) {
    final last = changes.last.wall;
    if (last.year < _lastYear) return null;
    var first = changes.length - 1;
    var minDay = last.day, maxDay = last.day;
    var alwaysLast = _isLastWeek(last);
    for (; first > 0; first--) {
      final d = changes[first - 1].wall;
      final next = changes[first].wall;
      if (d.year != next.year - 1 || d.month != last.month || d.weekday != last.weekday) break;
      if (d.hour != last.hour || d.minute != last.minute || d.second != last.second) break;
      final low = d.day < minDay ? d.day : minDay, high = d.day > maxDay ? d.day : maxDay;
      if (high - low > 6 && !(alwaysLast && _isLastWeek(d))) break;
      (minDay, maxDay) = (low, high);
      alwaysLast = alwaysLast && _isLastWeek(d);
    }
    // A few years could follow a rule by chance.
    if (changes.length - first < 10) return null;
    final day = weekdayCode(last);
    final week = (minDay - 1) ~/ 7 + 1;
    final String when;
    if (alwaysLast) {
      when = 'BYDAY=-1$day';
    } else if (maxDay <= week * 7) {
      when = 'BYDAY=$week$day';
    } else {
      // Such as "the Friday before the last Sunday".
      when = 'BYMONTHDAY=${[for (var d = minDay; d < minDay + 7 && d <= 31; d++) d].join(',')};BYDAY=$day';
    }
    return _YearlyRule(first, 'FREQ=YEARLY;BYMONTH=${last.month};$when');
  }

  static bool _isLastWeek(DateTime d) => d.day + 7 > DateTime.utc(d.year, d.month + 1, 0).day;
}

import 'package:flutter/foundation.dart' show debugPrint;

import '../core/date_utils.dart';
import '../core/time_zone.dart';
import 'models.dart';
import 'recurrence_pattern.dart';

/// Converts the dates of an event to the wall-clock times its recurrence is
/// computed on, and back: a weekly 9:00 meeting stays at 9:00 across DST
/// changes, in the event's own time zone.
class EventClock {
  EventClock({required this.allDay, String? timeZone}) : _clock = WallClock(timeZone);

  EventClock.of(CalendarEvent event) : this(allDay: event.allDay, timeZone: event.timeZone);

  final bool allDay;
  final WallClock _clock;

  /// Wall-clock time of [d], written as a UTC [DateTime]. All-day events have
  /// dates, which belong to no time zone.
  DateTime wall(DateTime d) => allDay ? DateTime.utc(d.year, d.month, d.day) : _clock.wall(d);

  /// Start of an occurrence (a local [DateTime]) from its wall-clock time.
  DateTime start(DateTime wall) =>
      allDay ? DateTime(wall.year, wall.month, wall.day) : _clock.instant(wall);

  /// Last wall-clock time a rule may repeat at. Null without an UNTIL.
  DateTime? untilWall(ICalendarDate? until) {
    if (until == null) return null;
    final v = until.value;
    if (until.isDateOnly || allDay) return DateTime.utc(v.year, v.month, v.day, 23, 59, 59);
    return until.isUtc ? _clock.wall(v) : v;
  }
}

/// Expands events into concrete occurrences.
class RecurrenceExpander {
  const RecurrenceExpander({this.maxOccurrences = 2500});

  /// Most occurrences returned for one event, for rules by the minute or by
  /// the second.
  final int maxOccurrences;

  /// Returns the `(start, end)` of every occurrence of [event] that overlaps
  /// [range]. The start of the series is always its first occurrence, even
  /// when it does not match the rule.
  List<(DateTime, DateTime)> occurrences(CalendarEvent event, DateRange range) {
    if (!event.isRecurring) {
      return range.overlaps(event.start, event.end)
          ? [(event.start, event.end)]
          : const [];
    }
    final clock = EventClock.of(event);
    final length = event.allDay
        ? Duration(days: daysBetween(event.start, event.end))
        : event.end.difference(event.start);

    DateTime plain(DateTime d) => DateTime.fromMillisecondsSinceEpoch(d.millisecondsSinceEpoch);
    // Dates given as such are kept exactly: when clocks are set back, the same
    // time exists twice.
    final given = {
      for (final d in [event.start, ...event.rdates]) clock.wall(d): plain(d),
    };
    final seen = event.exdates.map(clock.wall).toSet();
    final starts = event.exdates.map(plain).toSet();
    final result = <(DateTime, DateTime)>[];
    void add(DateTime wall) {
      if (!seen.add(wall)) return;
      final start = given[wall] ?? clock.start(wall);
      // When clocks are set forward, a time that does not exist becomes the
      // next hour: the occurrence is excluded, or repeated, under that time.
      if (!starts.add(start)) return;
      final end = event.allDay ? addDays(start, length.inDays) : start.add(length);
      if (range.overlaps(start, end)) result.add((start, end));
    }

    given.keys.forEach(add);
    // Wall-clock window, with a margin for the changes of UTC offset.
    const margin = Duration(hours: 3);
    final from = clock.wall(range.start.subtract(length)).subtract(margin);
    final to = clock.wall(range.end).add(margin);
    for (final wall in ruleInstances(event, from: from, to: to)) {
      if (result.length >= maxOccurrences) break;
      add(wall);
    }
    result.sort((a, b) => a.$1.compareTo(b.$1));
    return result;
  }

  /// Wall-clock times (see [EventClock]) given by the rule of [event], in
  /// order, whether excluded or not. Those outside of [from] and [to] are not
  /// computed. Empty for a rule the app cannot expand: only the first
  /// occurrence of the event is known then.
  static Iterable<DateTime> ruleInstances(CalendarEvent event, {DateTime? from, DateTime? to}) {
    final rule = event.rrule;
    if (rule == null || rule.isEmpty) return const [];
    final parsed = parseRrule(rule);
    final clock = EventClock.of(event);
    // All-day events have no time of day for a rule by the hour to change.
    if (event.allDay && (parsed.pattern?.frequency.index ?? 0) >= Frequency.hourly.index) {
      return const [];
    }
    var last = to;
    final until = clock.untilWall(parsed.until);
    if (until != null && (last == null || until.isBefore(last))) last = until;
    return parsed.pattern?.instances(clock.wall(event.start), from: from, to: last) ?? const [];
  }

  /// Wall-clock time of the occurrence of [event], excluded or not, that
  /// starts at [start]. Null when the series has no such occurrence.
  static DateTime? slotOf(CalendarEvent event, DateTime start) {
    final clock = EventClock.of(event);
    final wall = clock.wall(start);
    bool matches(DateTime d) => d == wall || clock.start(d).isAtSameMomentAs(start);
    if (matches(clock.wall(event.start)) || event.rdates.map(clock.wall).any(matches)) return wall;
    // A time skipped by the clocks is shown later, up to a few hours.
    return ruleInstances(event, from: wall, to: wall).firstOrNull ??
        ruleInstances(event, from: wall.subtract(const Duration(hours: 3)), to: wall)
            .where(matches)
            .firstOrNull;
  }

  /// Whether [event] still has an occurrence that is not excluded. True for a
  /// rule the app cannot expand.
  static bool hasOccurrences(CalendarEvent event) {
    final rule = event.rrule ?? '';
    if (rule.isNotEmpty && parseRrule(rule).pattern == null) return true;
    final clock = EventClock.of(event);
    final excluded = event.exdates.map(clock.wall).toSet();
    return [event.start, ...event.rdates]
        .map(clock.wall)
        .followedBy(ruleInstances(event))
        .any((d) => !excluded.contains(d) && !excluded.contains(clock.wall(clock.start(d))));
  }
}

/// A date or a time as written in a recurrence rule or in a list of dates.
class ICalendarDate {
  const ICalendarDate(this.value, {required this.isDateOnly, required this.isUtc});

  /// Date/time fields as written (encoded as a UTC DateTime).
  final DateTime value;
  final bool isDateOnly;
  final bool isUtc;
}

class ParsedRrule {
  ParsedRrule(this.parts, this.until);

  final Map<String, String> parts;
  final ICalendarDate? until;

  /// Null for a rule the app cannot expand.
  late final RecurrencePattern? pattern = () {
    final p = RecurrencePattern.parse(parts);
    if (p == null) debugPrint('Unsupported recurrence rule: ${joinRrule(parts)}');
    return p;
  }();

  String? get freq => parts['FREQ'];
  int get interval => int.tryParse(parts['INTERVAL'] ?? '') ?? 1;
  int? get count => int.tryParse(parts['COUNT'] ?? '');
  List<String> get byDay =>
      parts['BYDAY']?.split(',').where((s) => s.isNotEmpty).toList() ?? const [];
}

/// Rules already read. The same few rules are expanded for every screen.
final _parsedRules = <String, ParsedRrule>{};

ParsedRrule parseRrule(String rule) {
  final known = _parsedRules[rule];
  if (known != null) return known;
  if (_parsedRules.length > 1000) _parsedRules.clear();
  return _parsedRules[rule] = _parseRrule(rule);
}

ParsedRrule _parseRrule(String rule) {
  var r = rule.trim();
  if (r.toUpperCase().startsWith('RRULE:')) r = r.substring(6);
  final parts = <String, String>{};
  for (final part in r.split(';')) {
    final eq = part.indexOf('=');
    if (eq < 0) continue;
    parts[part.substring(0, eq).trim().toUpperCase()] = part.substring(eq + 1);
  }
  final until = parts['UNTIL'];
  return ParsedRrule(Map.unmodifiable(parts), until == null ? null : parseICalendarDate(until));
}

/// The rule made of [parts], the reverse of [parseRrule].
String joinRrule(Map<String, String> parts) =>
    parts.entries.map((e) => '${e.key}=${e.value}').join(';');

/// Reads `20261104`, `20261104T090000` or `20261104T080000Z`. Null for anything
/// else.
ICalendarDate? parseICalendarDate(String v) {
  final m = RegExp(r'^(\d{4})(\d{2})(\d{2})(?:T(\d{2})(\d{2})(\d{2})(Z)?)?$')
      .firstMatch(v.trim());
  if (m == null) return null;
  final y = int.parse(m.group(1)!), mo = int.parse(m.group(2)!),
      d = int.parse(m.group(3)!);
  if (m.group(4) == null) {
    return ICalendarDate(DateTime.utc(y, mo, d), isDateOnly: true, isUtc: false);
  }
  return ICalendarDate(
    DateTime.utc(y, mo, d, int.parse(m.group(4)!), int.parse(m.group(5)!),
        int.parse(m.group(6)!)),
    isDateOnly: false,
    isUtc: m.group(7) != null,
  );
}

/// Simple recurrence presets offered by the event editor (same as Google
/// Calendar's quick choices).
enum RecurrencePreset { none, daily, weekly, monthly, yearly, weekdays, custom }

String weekdayCode(DateTime d) => weekdayCodes[d.weekday - 1];

/// Builds the rule string for a preset, relative to the event start.
String? rruleForPreset(RecurrencePreset preset, DateTime start) {
  switch (preset) {
    case RecurrencePreset.none:
    case RecurrencePreset.custom:
      return null;
    case RecurrencePreset.daily:
      return 'FREQ=DAILY';
    case RecurrencePreset.weekly:
      return 'FREQ=WEEKLY;BYDAY=${weekdayCode(start)}';
    case RecurrencePreset.monthly:
      return 'FREQ=MONTHLY;BYMONTHDAY=${start.day}';
    case RecurrencePreset.yearly:
      return 'FREQ=YEARLY';
    case RecurrencePreset.weekdays:
      return 'FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR';
  }
}

/// Detects which preset (if any) a rule corresponds to. With the [start] of
/// the series (its date in the time zone of the event, see [EventClock.wall]),
/// a rule that repeats on another day is not a preset.
RecurrencePreset presetForRrule(String? rule, [DateTime? start]) {
  if (rule == null || rule.isEmpty) return RecurrencePreset.none;
  final p = parseRrule(rule);
  final days = p.byDay.toSet();
  final preset = switch (p.freq) {
    'DAILY' => RecurrencePreset.daily,
    'WEEKLY' when days.length == 5 && days.containsAll(weekdayCodes.take(5)) =>
      RecurrencePreset.weekdays,
    'WEEKLY' => RecurrencePreset.weekly,
    'MONTHLY' => RecurrencePreset.monthly,
    // A day without its month: that day of every month.
    'YEARLY' when p.parts.containsKey('BYMONTHDAY') && !p.parts.containsKey('BYMONTH') =>
      RecurrencePreset.custom,
    'YEARLY' => RecurrencePreset.yearly,
    _ => RecurrencePreset.custom,
  };
  // The parts the preset would write for this start, or that change nothing.
  final expected = {
    'FREQ': p.freq,
    'INTERVAL': '1',
    'WKST': p.parts['WKST'],
    if (preset == RecurrencePreset.weekdays || (preset == RecurrencePreset.weekly && days.length == 1))
      'BYDAY': preset == RecurrencePreset.weekdays || start == null
          ? p.parts['BYDAY']
          : weekdayCode(start),
    if (preset == RecurrencePreset.monthly || preset == RecurrencePreset.yearly)
      'BYMONTHDAY': start == null && (int.tryParse(p.parts['BYMONTHDAY'] ?? '') ?? 0) > 0
          ? p.parts['BYMONTHDAY']
          : '${start?.day}',
    if (preset == RecurrencePreset.yearly) 'BYMONTH': '${start?.month}',
  };
  return p.parts.entries.every((e) => expected[e.key] == e.value) ? preset : RecurrencePreset.custom;
}

String _two(int v) => v.toString().padLeft(2, '0');

/// Writes the wall-clock time [wall] of an event for its UNTIL or its excluded
/// dates: a date for an all-day event, a UTC time otherwise.
String formatICalendarDate(DateTime wall, EventClock clock) {
  String date(DateTime d) => '${d.year.toString().padLeft(4, '0')}${_two(d.month)}${_two(d.day)}';
  if (clock.allDay) return date(wall);
  final utc = clock.start(wall).toUtc();
  return '${date(utc)}T${_two(utc.hour)}${_two(utc.minute)}${_two(utc.second)}Z';
}

/// Last day (local midnight) a series may repeat on according to the UNTIL of
/// its [rule], to show it: UNTIL itself is written in UTC, where the day may
/// be another one. Null without an UNTIL.
DateTime? rruleLastDay(String rule, {bool allDay = false, String? timeZone}) {
  final until = EventClock(allDay: allDay, timeZone: timeZone).untilWall(parseRrule(rule).until);
  return until == null ? null : DateTime(until.year, until.month, until.day);
}

/// Returns [rule] with an UNTIL set so that the series stops before
/// [occurrenceStart] ("this and following" edits / deletions). The series
/// ends with the day before, in the time zone of the event: that is the last
/// day calendar apps then show.
String rruleEndingBefore(String rule, DateTime occurrenceStart, bool allDay, {String? timeZone}) {
  final parsed = parseRrule(rule);
  final parts = Map.of(parsed.parts)
    ..remove('COUNT')
    ..remove('UNTIL');
  final clock = EventClock(allDay: allDay, timeZone: timeZone);
  final wall = clock.wall(occurrenceStart);
  final p = parsed.pattern;
  final onceADay = p == null ||
      (p.frequency.index <= Frequency.daily.index &&
          [p.hours, p.minutes, p.seconds].every((times) => times.length <= 1));
  final until = onceADay || allDay
      ? DateTime.utc(wall.year, wall.month, wall.day - 1, 23, 59, 59)
      : wall.subtract(const Duration(seconds: 1));
  parts['UNTIL'] = formatICalendarDate(until, clock);
  return joinRrule(parts);
}

/// What the time zones named in an iCalendar file (`TZID`) are.
///
/// Events only store the name of an IANA zone: whatever the file calls it, a
/// zone must be brought back to one of them, or its events would be shown at
/// the wrong time.
library;

import 'package:timezone/timezone.dart' as tz;

import '../../domain/recurrence.dart';
import 'ics_document.dart';
import 'windows_zones.dart';

/// The zone a time of the file is written in.
class IcsZone {
  const IcsZone(this.location, {this._name, this.exact = true});

  /// Zone to compute instants with.
  final tz.Location location;
  final String? _name;

  /// Whether [location] follows the clock changes of the zone of the file. If
  /// not (a zone that no country uses), a time computed in [location] must
  /// not be written back under the name the file uses.
  final bool exact;

  /// IANA name to store with the event.
  String get name => _name ?? location.name;
}

/// Finds the zones of one `VCALENDAR`: by their name (IANA, Windows), then by
/// comparing the clock changes its `VTIMEZONE`s describe with those of the
/// known zones.
class IcsTimeZones {
  /// [device] is the zone of times without any zone, when the calendar does
  /// not name one (`X-WR-TIMEZONE`).
  IcsTimeZones.of(IcsComponent calendar, {this.device})
      : _calendarId = _clean(calendar.property('X-WR-TIMEZONE')?.value) {
    for (final c in calendar.components('VTIMEZONE')) {
      final id = _clean(c.property('TZID')?.value);
      // A text property escapes commas, a parameter does not.
      if (id != null) _definitions[_clean(unescapeText(id))!] = c;
    }
  }

  final tz.Location? device;
  final String? _calendarId;
  final Map<String, IcsComponent> _definitions = {};
  final Map<String, IcsZone?> _named = {};
  final Map<(String, int), IcsZone?> _matched = {};

  /// IANA name of the zone of the whole calendar.
  String? get calendarZone => byName(_calendarId)?.name;

  /// Zone of the times written without any zone.
  IcsZone? floating(DateTime near) =>
      resolve(_calendarId, near) ?? (device == null ? null : IcsZone(device!));

  /// The zone [tzid] stands for around the date [near] (rules change over the
  /// years), or null when nothing tells what it is.
  IcsZone? resolve(String? tzid, DateTime near) {
    final id = _clean(tzid);
    if (id == null) return null;
    final named = _named.putIfAbsent(id, () {
      final location = byName(id);
      return location == null ? null : IcsZone(location);
    });
    return named ??
        _matched.putIfAbsent((id, near.year), () => _byDefinition(id, near) ?? _byLabel(id, near));
  }

  static String? _clean(String? tzid) {
    final id = tzid?.replaceAll('"', '').trim() ?? '';
    return id.isEmpty ? null : id;
  }

  /// Zone called [name]: an IANA name, also at the end of a path such as
  /// `/mozilla.org/20050126_1/Europe/Paris`, or a Windows one.
  static tz.Location? byName(String? name) {
    if (name == null) return null;
    final path = name.split('/').where((s) => s.isNotEmpty).toList();
    final windows = name.toLowerCase();
    final candidates = [
      name,
      windowsZones[windows],
      windowsZones['$windows standard time'],
      for (var i = 0; i < path.length - 1; i++) path.sublist(i).join('/'),
      // tzone://Microsoft/Utc
      if (path.length > 1) windowsZones[path.last.toLowerCase()],
    ];
    for (final c in candidates) {
      final location = tz.timeZoneDatabase.locations[c];
      if (location != null) return location;
    }
    return null;
  }

  Iterable<tz.Location> get _preferred => [byName(_calendarId), device].nonNulls;

  static Iterable<tz.Location> get _common =>
      windowsZones.values.map((n) => tz.timeZoneDatabase.locations[n]).nonNulls;

  IcsZone? _byDefinition(String id, DateTime near) {
    final definition = _definitions[id];
    if (definition == null) return null;
    for (final hint in ['X-LIC-LOCATION', 'TZURL']) {
      final location = byName(definition.property(hint)?.value.trim());
      if (location != null) return IcsZone(location);
    }
    final rules = IcsZoneRules.read(definition);
    if (rules == null) return null;

    // The time zone database ends in 2037.
    final year = near.year.clamp(1970, 2036);
    final days = [for (var d = 0; d < 365; d++) DateTime.utc(year, 1, 1 + d, 12)];
    final offsets = [for (final d in days) rules.offsetAt(d)];
    bool agrees(tz.Location l, int i) => _offset(l, days[i], offsets[i]) == offsets[i];

    final candidates = {
      ..._preferred,
      if (offsets.toSet().length == 1) ?_fixed(offsets.first),
      ..._common,
      ...tz.timeZoneDatabase.locations.values,
    };
    for (final l in candidates) {
      if (Iterable.generate(days.length).every((i) => agrees(l, i))) return IcsZone(l);
    }

    // No zone has these rules: take the closest of those that are right for
    // this date.
    final wall = DateTime.utc(year, near.month, near.day, near.hour, near.minute);
    final offset = rules.offsetAt(wall);
    tz.Location? best;
    var bestScore = 0;
    for (final l in candidates) {
      if (_offset(l, wall, offset) != offset) continue;
      final score = Iterable.generate(days.length).where((i) => agrees(l, i)).length;
      if (score > bestScore) (best, bestScore) = (l, score);
    }
    return best == null ? _offsetOnly(offset) : IcsZone(best, exact: false);
  }

  /// Offset of [l] when its clocks show [wall], supposing it is [supposed].
  static Duration _offset(tz.Location l, DateTime wall, Duration supposed) =>
      l.timeZone(wall.subtract(supposed).millisecondsSinceEpoch).offset;

  static final _label =
      RegExp(r'^\(?(?:UTC|GMT)\s*(?:([+-])(\d{1,2})(?::?(\d{2}))?)?\)?\s*(.*)$', caseSensitive: false);

  /// A name that tells an offset: `GMT+0100`, or the label Windows shows,
  /// `(UTC+01:00) Brussels, Copenhagen, Madrid, Paris`. A label gives the
  /// winter offset of its cities.
  IcsZone? _byLabel(String id, DateTime near) {
    final m = _label.firstMatch(id);
    if (m == null) return null;
    final size = Duration(hours: int.parse(m.group(2) ?? '0'), minutes: int.parse(m.group(3) ?? '0'));
    final offset = m.group(1) == '-' ? -size : size;
    final cities = m.group(4)!.toLowerCase();
    if (cities.isNotEmpty) {
      bool matches(tz.Location l) {
        final january = l.timeZone(DateTime.utc(near.year).millisecondsSinceEpoch).offset;
        final july = l.timeZone(DateTime.utc(near.year, 7).millisecondsSinceEpoch).offset;
        return (january < july ? january : july) == offset;
      }

      final match = _common
              .where((l) => matches(l) && cities.contains(l.name.split('/').last.replaceAll('_', ' ').toLowerCase()))
              .firstOrNull ??
          _preferred.where(matches).firstOrNull;
      if (match != null) return IcsZone(match, exact: false);
    }
    final fixed = _fixed(offset);
    return fixed == null ? _offsetOnly(offset) : IcsZone(fixed, exact: cities.isEmpty);
  }

  /// IANA zone always at [offset], which exists for whole hours only. The
  /// sign of these names is inverted.
  static tz.Location? _fixed(Duration offset) {
    final hours = offset.inHours;
    if (offset != Duration(hours: hours)) return null;
    final name = hours == 0 ? 'UTC' : 'Etc/GMT${hours > 0 ? '-' : '+'}${hours.abs()}';
    return tz.timeZoneDatabase.locations[name];
  }

  /// Without any zone to store, the event is at least at the right instant.
  static IcsZone _offsetOnly(Duration offset) => IcsZone(
        tz.Location('$offset', [tz.minTime], [0], [tz.TimeZone(offset, isDst: false, abbreviation: '')]),
        name: 'UTC',
        exact: false,
      );
}

/// The clock changes described by a `VTIMEZONE`.
class IcsZoneRules {
  IcsZoneRules._(this._observances);

  static IcsZoneRules? read(IcsComponent definition) {
    final observances = [
      for (final name in ['STANDARD', 'DAYLIGHT'])
        for (final c in definition.components(name)) ?_Observance.read(c),
    ];
    return observances.isEmpty ? null : IcsZoneRules._(observances);
  }

  final List<_Observance> _observances;

  /// Offset from UTC when the clocks show [wall] (a UTC `DateTime`).
  Duration offsetAt(DateTime wall) {
    _Observance? current;
    DateTime? since;
    for (final o in _observances) {
      final onset = o.lastOnset(wall);
      if (onset != null && (since == null || onset.isAfter(since))) (current, since) = (o, onset);
    }
    if (current != null) return current.to;
    final first = _observances.reduce((a, b) => b.start.isBefore(a.start) ? b : a);
    return first.from ?? first.to;
  }
}

/// A `STANDARD` or `DAYLIGHT` block: when the clocks change, and to what.
class _Observance {
  _Observance._(this.start, this.from, this.to, this.dates, this.rule);

  static _Observance? read(IcsComponent c) {
    final start = _wall(c.property('DTSTART')?.value);
    final to = _offsetValue(c.property('TZOFFSETTO')?.value);
    if (start == null || to == null) return null;
    final rule = c.property('RRULE')?.value;
    return _Observance._(
      start,
      _offsetValue(c.property('TZOFFSETFROM')?.value),
      to,
      [
        for (final p in c.allOf('RDATE'))
          for (final v in p.value.split(',')) ?_wall(v),
      ],
      rule == null ? null : parseRrule(rule),
    );
  }

  final DateTime start;
  final Duration? from;
  final Duration to;
  final List<DateTime> dates;
  final ParsedRrule? rule;

  /// Last time this change happened, up to [wall].
  DateTime? lastOnset(DateTime wall) {
    DateTime? last;
    void consider(DateTime d) {
      if (!d.isAfter(wall) && (last == null || d.isAfter(last!))) last = d;
    }

    consider(start);
    dates.forEach(consider);
    if (rule case final rule?) {
      final until = rule.until;
      final end = until == null
          ? wall
          : (until.isUtc ? until.value.add(from ?? Duration.zero) : until.value);
      final year = end.isBefore(wall) ? end.year : wall.year;
      for (final y in [year, year - 1]) {
        final d = _onsetIn(y, rule);
        if (d != null && !d.isBefore(start) && !d.isAfter(end)) consider(d);
      }
    }
    return last;
  }

  static final _byDay = RegExp(r'^([+-]?\d+)?([A-Z]{2})$');

  /// Date of the change in [year]. `VTIMEZONE` rules are yearly.
  DateTime? _onsetIn(int year, ParsedRrule rule) {
    if (rule.freq != 'YEARLY') return null;
    final month = int.tryParse(rule.parts['BYMONTH'] ?? '') ?? start.month;
    final monthDays = rule.parts['BYMONTHDAY']?.split(',').map(int.tryParse).nonNulls;
    final byDay = _byDay.firstMatch(rule.byDay.firstOrNull?.toUpperCase() ?? '');
    final length = DateTime.utc(year, month + 1, 0).day;
    final days = [
      for (var day = 1; day <= length; day++)
        if (byDay == null
            ? (monthDays?.contains(day) ?? day == start.day)
            : weekdayCode(DateTime.utc(year, month, day)) == byDay.group(2) &&
                (monthDays?.contains(day) ?? true))
          day,
    ];
    final position = int.tryParse(byDay?.group(1) ?? '') ?? 1;
    final index = position > 0 ? position - 1 : days.length + position;
    if (index < 0 || index >= days.length) return null;
    return DateTime.utc(year, month, days[index], start.hour, start.minute, start.second);
  }
}

DateTime? _wall(String? value) {
  final m = RegExp(r'^(\d{4})(\d{2})(\d{2})T(\d{2})(\d{2})(\d{2})').firstMatch(value?.trim() ?? '');
  if (m == null) return null;
  final [y, mo, d, h, mi, s] = [for (var i = 1; i <= 6; i++) int.parse(m.group(i)!)];
  return DateTime.utc(y, mo, d, h, mi, s);
}

Duration? _offsetValue(String? value) {
  final m = RegExp(r'^([+-]?)(\d{2}):?(\d{2}):?(\d{2})?$').firstMatch(value?.trim() ?? '');
  if (m == null) return null;
  final size = Duration(
    hours: int.parse(m.group(2)!),
    minutes: int.parse(m.group(3)!),
    seconds: int.parse(m.group(4) ?? '0'),
  );
  return m.group(1) == '-' ? -size : size;
}

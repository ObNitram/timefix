/// Dates of an iCalendar file: a day, or a time in UTC, in a zone or without
/// any zone.
library;

import 'package:timezone/timezone.dart' as tz;

import 'ics_document.dart';
import 'ics_time_zones.dart';

/// How a date is written, to write another one the same way.
class IcsDateForm {
  const IcsDateForm._(this._kind, {this.tzid, this.zone, this._known = true});

  static const date = IcsDateForm._(_Kind.date);
  static const utc = IcsDateForm._(_Kind.utc);

  /// A local time under the zone name [tzid] of the file.
  const IcsDateForm.zoned(String tzid, IcsZone zone) : this._(_Kind.zoned, tzid: tzid, zone: zone);

  /// A local time without any zone, read in [zone] (null: the device's).
  /// [known] is false when the file names a zone that nothing explains.
  const IcsDateForm.floating(IcsZone? zone, {bool known = true})
      : this._(_Kind.floating, zone: zone, known: known);

  /// Form of the dates of a new event: local time when its zone is known
  /// (recurrences keep the same wall-clock time across DST), UTC otherwise.
  factory IcsDateForm.of({required bool allDay, String? timeZone}) {
    if (allDay) return date;
    final location = timeZone == 'UTC' ? null : tz.timeZoneDatabase.locations[timeZone];
    return location == null ? utc : IcsDateForm.zoned(location.name, IcsZone(location));
  }

  final _Kind _kind;
  final bool _known;
  final String? tzid;
  final IcsZone? zone;

  bool get isDate => _kind == _Kind.date;

  /// Zone to store with an event whose start has this form.
  String? get timeZone => _kind == _Kind.utc ? 'UTC' : zone?.name;

  /// Whether another time can be written in this form.
  bool get isExact => _known && (zone?.exact ?? true);

  /// The instant (a local `DateTime`) when clocks show [wall], a UTC
  /// `DateTime`. Days are local midnights.
  DateTime instant(DateTime wall) {
    final (y, mo, d) = (wall.year, wall.month, wall.day);
    if (isDate) return DateTime(y, mo, d);
    if (_kind == _Kind.utc) return wall.toLocal();
    final location = zone?.location;
    if (location == null) return DateTime(y, mo, d, wall.hour, wall.minute, wall.second);
    final instant = tz.TZDateTime(location, y, mo, d, wall.hour, wall.minute, wall.second);
    return DateTime.fromMillisecondsSinceEpoch(instant.millisecondsSinceEpoch);
  }

  /// What the clocks show at [instant], in this form.
  IcsDate dateOf(DateTime instant) {
    final location = zone?.location;
    final d = isDate
        ? instant
        : _kind == _Kind.utc
            ? instant.toUtc()
            : location == null
                ? instant.toLocal()
                : tz.TZDateTime.from(instant, location);
    return IcsDate(DateTime.utc(d.year, d.month, d.day, d.hour, d.minute, d.second), this);
  }

  /// The value to write for [instant].
  String value(DateTime instant) {
    final wall = dateOf(instant).wall;
    return isDate ? _day(wall) : '${wallTime(wall)}${_kind == _Kind.utc ? 'Z' : ''}';
  }

  /// The property line [name] for [instant]. The parameters of [like], the
  /// line it replaces, that do not describe the form are kept.
  String line(String name, DateTime instant, {IcsProperty? like}) =>
      '${[name, ...params, ...?like?.paramsExcept(const {'VALUE', 'TZID'})].join(';')}'
      ':${value(instant)}';

  /// Parameters needed by this form.
  List<String> get params => [
        if (isDate) 'VALUE=DATE',
        if (tzid case final id?) 'TZID=${id.contains(RegExp('[;:,]')) ? '"$id"' : id}',
      ];

  @override
  bool operator ==(Object other) =>
      other is IcsDateForm &&
      other._kind == _kind &&
      other.tzid == tzid &&
      other.zone?.name == zone?.name;

  @override
  int get hashCode => Object.hash(_kind, tzid, zone?.name);

  static String utcTime(DateTime d) => '${wallTime(d.toUtc())}Z';

  /// The fields of [d] as they are, whatever its zone.
  static String wallTime(DateTime d) =>
      '${_day(d)}T${_two(d.hour)}${_two(d.minute)}${_two(d.second)}';

  static String _two(int v) => v.toString().padLeft(2, '0');

  static String _day(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}${_two(d.month)}${_two(d.day)}';
}

enum _Kind { date, utc, zoned, floating }

/// A date read in a file.
class IcsDate {
  IcsDate(this.wall, this.form) : value = form.instant(wall);

  /// What the file says, as a UTC `DateTime`.
  final DateTime wall;
  final IcsDateForm form;

  /// Local `DateTime` of the instant; days are local midnights.
  final DateTime value;

  bool get isDate => form.isDate;

  /// This date with the type of [series], the start of the series it belongs
  /// to. Some clients exclude, add or replace an occurrence of a timed series
  /// by its day only, or the other way round.
  IcsDate inSeries(IcsDate series) {
    if (isDate == series.isDate) return this;
    final time = series.wall;
    return IcsDate(
        DateTime.utc(wall.year, wall.month, wall.day, time.hour, time.minute, time.second),
        series.form);
  }
}

/// Reads the dates of one `VCALENDAR`.
class IcsDateReader {
  IcsDateReader(this.zones);

  final IcsTimeZones zones;

  static final _pattern =
      RegExp(r'^(\d{4})(\d{2})(\d{2})(?:T(\d{2})(\d{2})(\d{2})?(Z)?)?$');

  /// First (or only) date of [property], null when it has none. A time
  /// without zone is in the zone of [series], the start of the event it
  /// belongs to, when there is one.
  IcsDate? read(IcsProperty? property, {IcsDate? series}) =>
      property == null ? null : _read(property, property.value, series);

  /// The dates of a list (`EXDATE`, `RDATE`), as they apply to the series
  /// that starts at [series]. A value that cannot be read has a null date.
  Iterable<({String raw, IcsDate? date})> readList(IcsProperty property, IcsDate series) =>
      property.value.split(',').map((v) {
        // A period (VALUE=PERIOD) counts for its start.
        final date = _read(property, v.split('/').first, series);
        return (raw: v, date: date?.inSeries(series));
      });

  IcsDate? _read(IcsProperty property, String value, IcsDate? series) {
    var tzid = property.param('TZID');
    var text = value.trim();
    final colon = text.lastIndexOf(':');
    if (colon >= 0) {
      // A zone name with a colon that the file does not quote.
      tzid = '$tzid:${text.substring(0, colon)}';
      text = text.substring(colon + 1);
    }
    final m = _pattern.firstMatch(text);
    if (m == null) return null;
    int part(int i) => int.parse(m.group(i) ?? '0');
    if (m.group(4) == null || property.param('VALUE')?.toUpperCase() == 'DATE') {
      return IcsDate(DateTime.utc(part(1), part(2), part(3)), IcsDateForm.date);
    }
    final wall = DateTime.utc(part(1), part(2), part(3), part(4), part(5), part(6));
    if (m.group(7) != null) return IcsDate(wall, IcsDateForm.utc);
    // The rules of a zone are looked up for the series, not for each date, so
    // that all of them are computed in the same zone.
    final near = series?.wall ?? wall;
    final zone = zones.resolve(tzid, near);
    if (zone != null) return IcsDate(wall, IcsDateForm.zoned(tzid!, zone));
    if (tzid == null && series != null && !series.isDate) return IcsDate(wall, series.form);
    return IcsDate(wall, IcsDateForm.floating(zones.floating(near), known: tzid == null));
  }

  /// End of the event [event] that starts at [start]: `DTEND`, `DURATION`, or
  /// the default of RFC 5545. The end of an event that lasts whole days is
  /// the day after the last one.
  DateTime end(IcsComponent event, IcsDate start) {
    DateTime plusDays(int days) =>
        DateTime(start.value.year, start.value.month, start.value.day + days);
    final date = read(event.property('DTEND') ?? event.property('DUE'), series: start);
    final DateTime end;
    if (date != null) {
      final d = date.wall;
      end = date.isDate == start.isDate
          ? date.value
          : start.form.instant(DateTime.utc(d.year, d.month,
              d.day + (start.isDate && d.hour * 60 + d.minute > 0 ? 1 : 0)));
    } else {
      final duration = parseIcsDuration(event.property('DURATION')?.value ?? '');
      end = start.isDate
          ? plusDays(duration?.inDays ?? 1)
          : start.value.add(duration ?? Duration.zero);
    }
    if (start.isDate && !end.isAfter(start.value)) return plusDays(1);
    return end.isBefore(start.value) ? start.value : end;
  }
}

/// Parses an ISO 8601 / RFC 5545 duration such as `P1DT2H30M` or `-PT15M`.
Duration? parseIcsDuration(String v) {
  final m = RegExp(r'^([+-])?P(?:(\d+)W)?(?:(\d+)D)?(?:T(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?)?$')
      .firstMatch(v.trim());
  if (m == null) return null;
  int g(int i) => int.tryParse(m.group(i) ?? '') ?? 0;
  final d = Duration(
    days: g(2) * 7 + g(3),
    hours: g(4),
    minutes: g(5),
    seconds: g(6),
  );
  return m.group(1) == '-' ? -d : d;
}

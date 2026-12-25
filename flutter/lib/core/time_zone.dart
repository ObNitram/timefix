import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:timezone/timezone.dart' as tz;

/// Device time zone, falling back to UTC if the database is not initialized.
tz.Location get deviceLocation {
  try {
    return tz.local;
  } catch (_) {
    return tz.UTC;
  }
}

/// IANA name of the device time zone, if known.
String? get deviceTimeZoneName {
  try {
    final name = tz.local.name;
    return name == 'UTC' || name == 'Etc/UTC' ? null : name;
  } catch (_) {
    return null;
  }
}

/// Reads the time zone of the device again: it changes while the app stays in
/// memory when its owner travels. Returns whether it changed. When it cannot
/// be read, or is unknown, the current one is kept.
///
/// [read] gives the IANA name (replaced in tests).
Future<bool> refreshDeviceTimeZone({Future<String> Function() read = _readDeviceTimeZone}) async {
  try {
    final location = tz.getLocation(await read());
    if (location.name == tz.local.name) return false;
    tz.setLocalLocation(location);
    return true;
  } catch (_) {
    return false;
  }
}

Future<String> _readDeviceTimeZone() async => (await FlutterTimezone.getLocalTimezone()).identifier;

/// Converts instants to the date and time shown by the clocks of a time zone,
/// and back.
///
/// Wall-clock times are written as UTC [DateTime]s of which only the fields
/// matter: date arithmetic on them is not disturbed by DST changes.
class WallClock {
  const WallClock._(this._location);

  /// Without a [timeZone], or with an unknown one, the clock is the device's.
  factory WallClock(String? timeZone) {
    if (timeZone == null) return const WallClock._(null);
    if (timeZone == 'UTC') return WallClock._(tz.UTC);
    try {
      return WallClock._(tz.getLocation(timeZone));
    } catch (_) {
      return const WallClock._(null);
    }
  }

  /// Null for the device's own zone: [DateTime] follows it.
  final tz.Location? _location;

  DateTime wall(DateTime instant) {
    final location = _location;
    final d = location == null ? _local(instant) : tz.TZDateTime.from(instant, location);
    return DateTime.utc(d.year, d.month, d.day, d.hour, d.minute, d.second);
  }

  /// The instant (a local [DateTime]) when the clock shows [wall].
  DateTime instant(DateTime wall) {
    final location = _location;
    if (location == null) {
      return DateTime(wall.year, wall.month, wall.day, wall.hour, wall.minute, wall.second);
    }
    final d = tz.TZDateTime(
        location, wall.year, wall.month, wall.day, wall.hour, wall.minute, wall.second);
    // When clocks are set back, a time exists twice: the first one, as for the
    // zone of the device and in iCalendar.
    final before = tz.TZDateTime.from(d.subtract(const Duration(hours: 3)), location).timeZoneOffset;
    final first = wall.subtract(before);
    return _local(this.wall(first) == wall ? first : d);
  }

  /// A plain [DateTime]: [tz.TZDateTime.toLocal] would give another type,
  /// which is never equal to one.
  static DateTime _local(DateTime d) => DateTime.fromMillisecondsSinceEpoch(d.millisecondsSinceEpoch);
}

/// Wall-clock times: what a clock shows in a time zone.
///
/// They are held in the fields of a UTC [DateTime]. A local [DateTime] cannot
/// hold every one of them (02:30 does not exist in Paris on the night of the
/// change to summer time, but it does in New York), and adding days to it
/// may gain or lose an hour.
library;

import 'package:timezone/timezone.dart' as tz;

import '../core/time_zone.dart';

/// Time zone called [name], or null for the device's own: no name, the
/// device's name, or a name missing from the time zone database.
tz.Location? zoneNamed(String? name) {
  if (name == null || name == deviceTimeZoneName) return null;
  if (isUtcZone(name)) return tz.UTC;
  try {
    return tz.getLocation(name);
  } catch (_) {
    return null;
  }
}

/// True for the names of UTC, the zone of the events other apps store
/// without a real time zone.
bool isUtcZone(String? name) =>
    const {'UTC', 'Etc/UTC', 'GMT', 'Etc/GMT', 'Z'}.contains(name);

/// Wall-clock time of [instant] in [zone] (null: the device's).
DateTime toWallClock(DateTime instant, tz.Location? zone) {
  final t = zone == null ? instant.toLocal() : tz.TZDateTime.from(instant, zone);
  return DateTime.utc(t.year, t.month, t.day, t.hour, t.minute, t.second);
}

/// Instant when a clock of [zone] (null: the device's) shows [wall], as a
/// local [DateTime].
DateTime fromWallClock(DateTime wall, tz.Location? zone) {
  if (zone == null) {
    return DateTime(wall.year, wall.month, wall.day, wall.hour, wall.minute, wall.second);
  }
  return DateTime.fromMillisecondsSinceEpoch(tz.TZDateTime(
          zone, wall.year, wall.month, wall.day, wall.hour, wall.minute, wall.second)
      .millisecondsSinceEpoch);
}

/// Midnight of the day of [d], as a wall-clock time.
DateTime wallDay(DateTime d) => DateTime.utc(d.year, d.month, d.day);

/// The same date as [wall] in a local [DateTime], for the parts of the app
/// (date pickers, date formats) that use those.
DateTime localDay(DateTime wall) => DateTime(wall.year, wall.month, wall.day);

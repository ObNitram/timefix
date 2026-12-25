import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

/// Gives the app the time zone of the machine, as `main` does on a device:
/// the one `DateTime` uses. Dart does not know its name, so this takes a zone
/// that has the same offsets all year.
void useMachineTimeZone() {
  tzdata.initializeTimeZones();
  final days = [for (var d = 1; d <= 365; d++) DateTime(2026, 1, d, 12)];
  tz.setLocalLocation(tz.timeZoneDatabase.locations.values.firstWhere(
      (zone) => days.every((d) => tz.TZDateTime.from(d, zone).timeZoneOffset == d.timeZoneOffset)));
}

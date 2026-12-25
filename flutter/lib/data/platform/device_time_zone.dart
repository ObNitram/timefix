import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:timezone/timezone.dart' as tz;

import '../../core/time_zone.dart';

/// Reads the time zone of the phone into [tz.local]. Returns whether it
/// changed: a running app is not told when the user travels.
Future<bool> syncDeviceTimeZone() async {
  try {
    final info = await FlutterTimezone.getLocalTimezone();
    final location = tz.getLocation(info.identifier);
    if (location.name == deviceLocation.name) return false;
    tz.setLocalLocation(location);
    return true;
  } catch (_) {
    // Unknown zone: tz.local stays as it was (UTC at first), recurrences
    // without a zone of their own fall back to it.
    return false;
  }
}

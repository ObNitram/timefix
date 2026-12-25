import 'package:flutter_test/flutter_test.dart';
import 'package:timefix/core/time_zone.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

void main() {
  setUp(() {
    tzdata.initializeTimeZones();
    tz.setLocalLocation(tz.getLocation('America/New_York'));
  });
  tearDown(() => tz.setLocalLocation(tz.UTC));

  test('the time zone of the device is read again after a trip', () async {
    expect(await refreshDeviceTimeZone(read: () async => 'America/New_York'), isFalse);
    expect(await refreshDeviceTimeZone(read: () async => 'Europe/Paris'), isTrue);
    expect(deviceTimeZoneName, 'Europe/Paris');
    expect(await refreshDeviceTimeZone(read: () async => 'Europe/Paris'), isFalse);
  });

  test('the last known time zone is kept when it cannot be read', () async {
    expect(await refreshDeviceTimeZone(read: () async => 'Mars/Olympus'), isFalse);
    expect(await refreshDeviceTimeZone(read: () => throw Exception('no plugin')), isFalse);
    expect(deviceTimeZoneName, 'America/New_York');
  });

  test('a clock shows the time of its zone, whatever the one of the device', () {
    final instant = DateTime.utc(2026, 7, 1, 23, 30);
    expect(WallClock('Asia/Tokyo').wall(instant), DateTime.utc(2026, 7, 2, 8, 30));
    expect(WallClock('UTC').wall(instant), DateTime.utc(2026, 7, 1, 23, 30));
    for (final zone in [null, 'UTC', 'Asia/Tokyo', 'Unknown/Zone']) {
      final clock = WallClock(zone);
      expect(clock.instant(clock.wall(instant)), instant.toLocal(), reason: '$zone');
    }
  });

  test('a time that exists twice, when clocks are set back, is the first one', () {
    for (final (zone, wall, instant) in [
      ('Europe/Paris', DateTime.utc(2026, 10, 25, 2, 30), DateTime.utc(2026, 10, 25, 0, 30)),
      ('America/New_York', DateTime.utc(2026, 11, 1, 1, 30), DateTime.utc(2026, 11, 1, 5, 30)),
      ('Pacific/Auckland', DateTime.utc(2026, 4, 5, 2, 30), DateTime.utc(2026, 4, 4, 13, 30)),
      // Half an hour only.
      ('Australia/Lord_Howe', DateTime.utc(2026, 4, 5, 1, 45), DateTime.utc(2026, 4, 4, 14, 45)),
      // Around the change, and the day it does not exist.
      ('Europe/Paris', DateTime.utc(2026, 10, 25, 3), DateTime.utc(2026, 10, 25, 2)),
      ('Europe/Paris', DateTime.utc(2026, 10, 25, 1, 59), DateTime.utc(2026, 10, 24, 23, 59)),
    ]) {
      expect(WallClock(zone).instant(wall).toUtc(), instant, reason: '$zone $wall');
    }
  });
}

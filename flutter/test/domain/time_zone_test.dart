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
}

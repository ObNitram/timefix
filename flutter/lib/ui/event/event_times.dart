import 'package:timezone/timezone.dart' as tz;

import '../../core/date_utils.dart';
import '../../domain/models.dart';
import '../../domain/wall_clock.dart';

/// Start and end of the event being edited.
///
/// [start] and [end] are wall-clock times in [zone] (see `wall_clock.dart`),
/// converted to instants only when the event is saved: what the user sees is
/// what is saved, whatever the zone and the daylight saving time changes.
class EventTimes {
  const EventTimes({
    required this.allDay,
    required this.start,
    required this.end,
    this.zoneName,
    this._timed,
    this._stored,
  });

  /// Times of an existing [occurrence].
  factory EventTimes.of(EventOccurrence occurrence) {
    final event = occurrence.event;
    if (event.allDay) {
      final first = wallDay(occurrence.start), last = wallDay(addDays(occurrence.end, -1));
      return EventTimes(
        allDay: true,
        start: first,
        end: last.isBefore(first) ? first : last,
        zoneName: isUtcZone(event.timeZone) ? null : event.timeZone,
      );
    }
    // Apps that ignore time zones store their events in UTC: show those in
    // the device's zone. A series must keep it, its days are computed in UTC.
    final zoneName = isUtcZone(event.timeZone) && !event.isRecurring ? null : event.timeZone;
    final zone = zoneNamed(zoneName);
    final start = toWallClock(occurrence.start, zone), end = toWallClock(occurrence.end, zone);
    return EventTimes(
      allDay: false,
      start: start,
      end: end,
      zoneName: zoneName,
      stored: (start: start, end: end, zoneName: zoneName, occurrence: occurrence),
    );
  }

  /// A new event starting at [start], in the zone [zoneName] (null: the
  /// device's). Without an [end] (the last day of an all-day event), it lasts
  /// one day or [durationMinutes].
  factory EventTimes.starting(DateTime start,
      {DateTime? end, required bool allDay, String? zoneName, required int durationMinutes}) {
    final zone = allDay ? null : zoneNamed(zoneName);
    final wall = toWallClock(start, zone);
    if (allDay) return EventTimes(allDay: true, start: wallDay(wall), end: wallDay(end ?? wall));
    return EventTimes(
      allDay: false,
      start: wall,
      end: end == null ? wall.add(Duration(minutes: durationMinutes)) : toWallClock(end, zone),
      zoneName: zone == null ? null : zoneName,
    );
  }

  final bool allDay;
  final DateTime start;

  /// For all-day events, the last day (included).
  final DateTime end;

  /// IANA name of the zone the times are in, null for the device's.
  final String? zoneName;

  /// Times of day before "all day" was switched on, given back when it is
  /// switched off. The end day is counted from the last all-day day: an event
  /// ending at midnight ends the day after.
  final ({Duration start, Duration end})? _timed;

  /// What was read from an existing event. A time left alone is saved as it
  /// was: in the hour repeated by a change to winter time, the wall clock
  /// alone does not tell which of the two instants it was.
  final ({DateTime start, DateTime end, String? zoneName, EventOccurrence occurrence})? _stored;

  tz.Location? get zone => zoneNamed(zoneName);

  bool get endsBeforeStart => end.isBefore(start);

  EventTimes _with({DateTime? start, DateTime? end}) => EventTimes(
        allDay: allDay,
        start: start ?? this.start,
        end: end ?? this.end,
        zoneName: zoneName,
        timed: _timed,
        stored: _stored,
      );

  /// Moves the start; the end follows, except when it is already wrong (the
  /// user is then correcting one after the other).
  EventTimes _withStart(DateTime value) =>
      _with(start: value, end: endsBeforeStart ? end : end.add(value.difference(start)));

  static DateTime _at(DateTime date, DateTime time) =>
      DateTime.utc(date.year, date.month, date.day, time.hour, time.minute, time.second);

  EventTimes withStartDate(DateTime date) => _withStart(_at(date, start));

  EventTimes withStartTime(int hour, int minute) =>
      _withStart(DateTime.utc(start.year, start.month, start.day, hour, minute));

  /// The end is kept as chosen, even before the start: see [endsBeforeStart].
  EventTimes withEndDate(DateTime date) => _with(end: _at(date, end));

  EventTimes withEndTime(int hour, int minute) =>
      _with(end: DateTime.utc(end.year, end.month, end.day, hour, minute));

  /// The same times on the clocks of another zone (null: the device's): the
  /// event happens at another moment.
  EventTimes withZone(String? name) =>
      EventTimes(allDay: allDay, start: start, end: end, zoneName: name, timed: _timed, stored: _stored);

  /// Switches "all day". [now] and [defaultMinutes] give the times of an
  /// event that never had any.
  EventTimes withAllDay(bool value, {required DateTime now, required int defaultMinutes}) {
    if (value == allDay) return this;
    final firstDay = wallDay(start);
    if (value) {
      var lastDay = wallDay(end);
      // Ending at midnight, the event does not touch its last day.
      if (end.isAfter(start) && end == lastDay) lastDay = lastDay.subtract(const Duration(days: 1));
      if (lastDay.isBefore(firstDay)) lastDay = firstDay;
      return EventTimes(
        allDay: true,
        start: firstDay,
        end: lastDay,
        zoneName: zoneName,
        timed: endsBeforeStart ? null : (start: start.difference(firstDay), end: end.difference(lastDay)),
        stored: _stored,
      );
    }
    final DateTime timedStart, timedEnd;
    if (_timed case final timed?) {
      timedStart = firstDay.add(timed.start);
      timedEnd = wallDay(end).add(timed.end);
    } else {
      final today = toWallClock(now, zone);
      timedStart = firstDay.add(Duration(hours: wallDay(today) == firstDay ? today.hour + 1 : 9));
      timedEnd = timedStart.add(Duration(minutes: defaultMinutes)).add(end.difference(firstDay));
    }
    return EventTimes(
        allDay: false, start: timedStart, end: timedEnd, zoneName: zoneName, stored: _stored);
  }

  /// Start and end as stored in a [CalendarEvent].
  ({DateTime start, DateTime end}) toEvent() {
    if (allDay) return (start: localDay(start), end: addDays(localDay(end), 1));
    final stored = _stored;
    DateTime instant(DateTime wall, DateTime? storedWall, DateTime? storedInstant) =>
        stored != null && zoneName == stored.zoneName && wall == storedWall
            ? storedInstant!
            : fromWallClock(wall, zone);
    final from = instant(start, stored?.start, stored?.occurrence.start);
    final to = instant(end, stored?.end, stored?.occurrence.end);
    // Around a change to summer time, wall-clock times that do not exist can
    // end up in the wrong order.
    return (start: from, end: to.isBefore(from) ? from.add(end.difference(start)) : to);
  }

  @override
  bool operator ==(Object other) =>
      other is EventTimes &&
      other.allDay == allDay &&
      other.start == start &&
      other.end == end &&
      other.zoneName == zoneName;

  @override
  int get hashCode => Object.hash(allDay, start, end, zoneName);
}

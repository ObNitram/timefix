import 'models.dart';

/// Orders the events found by a search and keeps the most useful ones: every
/// series, because it may still go on however old it is, then the [limit]
/// events nearest to [now]. Of the instances of a Google series, only the next
/// one is kept (the last one when the series is over).
List<CalendarEvent> nearestResults(Iterable<CalendarEvent> found, DateTime now, int limit) {
  final series = <CalendarEvent>[], singles = <String, CalendarEvent>{};
  for (final e in found) {
    if (e.isRecurring) {
      series.add(e);
      continue;
    }
    final key = e.recurringRemoteId == null ? e.id : '${e.calendarId}|${e.recurringRemoteId}';
    final other = singles[key];
    if (other == null || _isBetter(e, other, now)) singles[key] = e;
  }
  Duration distance(CalendarEvent e) => e.start.difference(now).abs();
  final nearest = singles.values.toList()..sort((a, b) => distance(a).compareTo(distance(b)));
  return [...series, ...nearest.take(limit)];
}

bool _isBetter(CalendarEvent a, CalendarEvent b, DateTime now) {
  final comes = a.end.isAfter(now);
  if (comes != b.end.isAfter(now)) return comes;
  return comes ? a.start.isBefore(b.start) : a.start.isAfter(b.start);
}

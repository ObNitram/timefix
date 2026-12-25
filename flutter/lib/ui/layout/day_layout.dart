import 'dart:math' as math;

import '../../core/date_utils.dart';
import '../../domain/models.dart';

/// Position of a timed event inside a day column of the week grid.
class PositionedOccurrence {
  PositionedOccurrence({
    required this.occurrence,
    required this.startMinutes,
    required this.endMinutes,
    required this.column,
    required this.columnSpan,
    required this.columnCount,
  });

  final EventOccurrence occurrence;

  /// Minutes since midnight of the displayed day (clipped to 0..1440).
  final int startMinutes;
  final int endMinutes;
  final int column;
  final int columnSpan;
  final int columnCount;

  double get left => column / columnCount;
  double get width => columnSpan / columnCount;
}

/// Part of a time span that falls on [day], in minutes since midnight (0 to
/// 1440). Null when it is outside of the day.
///
/// These are wall-clock minutes, like the hour labels: on DST change days the
/// elapsed time since midnight is an hour off.
({int start, int end})? minutesOnDay(DateTime day, DateTime start, DateTime end) {
  final dayStart = dateOnly(day);
  final dayEnd = dayFrom(dayStart, 1);
  if (!DateRange(dayStart, dayEnd).overlaps(start, end)) return null;
  final s = start.isBefore(dayStart) ? 0 : start.hour * 60 + start.minute;
  final e = end.isBefore(dayEnd) ? end.hour * 60 + end.minute : 24 * 60;
  return (start: s, end: math.max(s, e));
}

/// Lays out the timed events of [day] side by side when they overlap, like
/// Google Calendar: events of a cluster of overlaps share the width, and an
/// event extends to the right while the next columns are free.
List<PositionedOccurrence> layoutDay(
  DateTime day,
  List<EventOccurrence> occurrences, {
  int minDurationMinutes = 20,
}) {
  final items = <_Item>[];
  for (final o in occurrences) {
    final minutes = minutesOnDay(day, o.start, o.end);
    if (minutes == null) continue;
    final (start: sm, end: em) = minutes;
    // Visual end, so that very short events still get a readable height.
    final visualEnd = (em - sm < minDurationMinutes)
        ? (sm + minDurationMinutes).clamp(0, 1440)
        : em;
    items.add(_Item(o, sm, em, visualEnd));
  }
  items.sort((a, b) {
    final c = a.start.compareTo(b.start);
    if (c != 0) return c;
    return b.visualEnd.compareTo(a.visualEnd);
  });

  final result = <PositionedOccurrence>[];
  var cluster = <_Item>[];
  var clusterEnd = -1;

  void flush() {
    if (cluster.isEmpty) return;
    // Greedy column assignment.
    final columnsEnd = <int>[];
    for (final it in cluster) {
      var placed = false;
      for (var c = 0; c < columnsEnd.length; c++) {
        if (columnsEnd[c] <= it.start) {
          it.column = c;
          columnsEnd[c] = it.visualEnd;
          placed = true;
          break;
        }
      }
      if (!placed) {
        it.column = columnsEnd.length;
        columnsEnd.add(it.visualEnd);
      }
    }
    final count = columnsEnd.length;
    for (final it in cluster) {
      // Expand to the right while no event of the next column overlaps.
      var span = 1;
      for (var c = it.column + 1; c < count; c++) {
        final blocked = cluster.any((o) =>
            o.column == c && o.start < it.visualEnd && o.visualEnd > it.start);
        if (blocked) break;
        span++;
      }
      result.add(PositionedOccurrence(
        occurrence: it.occurrence,
        startMinutes: it.start,
        endMinutes: it.visualEnd,
        column: it.column,
        columnSpan: span,
        columnCount: count,
      ));
    }
    cluster = [];
    clusterEnd = -1;
  }

  for (final it in items) {
    if (cluster.isNotEmpty && it.start >= clusterEnd) flush();
    cluster.add(it);
    if (it.visualEnd > clusterEnd) clusterEnd = it.visualEnd;
  }
  flush();
  return result;
}

class _Item {
  _Item(this.occurrence, this.start, this.end, this.visualEnd);
  final EventOccurrence occurrence;
  final int start;
  final int end;
  final int visualEnd;
  int column = 0;
}

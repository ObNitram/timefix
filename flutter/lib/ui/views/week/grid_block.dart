import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/date_utils.dart';
import '../../../domain/models.dart';
import '../../../state/providers.dart';

/// Times placed with a finger are rounded to this step.
const snapMinutes = 15;

enum GridBlockPhase {
  /// Placed: its handles change its start and its end.
  adjusting,

  /// Following the finger.
  dragging,

  /// Dropped: the change is being saved.
  saving,
}

/// The block the user is placing on the hourly grid: a new event, or an
/// existing one being moved or resized. Drawn above the events, at a time that
/// is not saved yet.
class GridBlock {
  const GridBlock({
    this.occurrence,
    required this.start,
    required this.end,
    this.phase = GridBlockPhase.adjusting,
  });

  /// Null for a new event.
  final EventOccurrence? occurrence;
  final DateTime start;
  final DateTime end;
  final GridBlockPhase phase;

  bool get isNew => occurrence == null;

  GridBlock copyWith({DateTime? start, DateTime? end, GridBlockPhase? phase}) => GridBlock(
        occurrence: occurrence,
        start: start ?? this.start,
        end: end ?? this.end,
        phase: phase ?? this.phase,
      );
}

/// The two ends of a [GridBlock] the user can drag.
enum GridHandle {
  start,
  end;

  /// [block] once this end was dragged by [minutes] on the grid.
  ({DateTime start, DateTime end}) resize(GridBlock block, int minutes) {
    if (minutes.abs() * 2 < snapMinutes) return (start: block.start, end: block.end);
    final edge = this == start ? block.start : block.end;
    // An event that ends at midnight ends at the bottom of its last day.
    final (day, minute) = this == end && _isMidnight(edge)
        ? (dayFrom(edge, -1), 24 * 60)
        : (dateOnly(edge), edge.hour * 60 + edge.minute);
    return resizeSpan(block.start, block.end, day: day, minute: minute + minutes, atStart: this == start);
  }
}

/// Shared by the pages of the grid (a block can be dragged to another page)
/// and the home screen ("back" removes the block).
class GridBlockController extends Notifier<GridBlock?> {
  @override
  GridBlock? build() {
    // Another view starts without a block.
    ref.watch(activeViewProvider);
    return null;
  }

  void show(GridBlock block) => state = block;

  void clear() => state = null;
}

final gridBlockProvider = NotifierProvider<GridBlockController, GridBlock?>(GridBlockController.new);

/// The time span [start]..[end] moved by a finger, by [days] columns and
/// [minutes] on the grid. The new start is on a quarter of an hour of the day
/// the finger is on, unless the finger hardly moved.
///
/// Computed on the wall clock, never by adding durations: an event of 9:00
/// stays at 9:00 when it is moved across a change to summer time.
({DateTime start, DateTime end}) moveSpan(
  DateTime start,
  DateTime end, {
  required int days,
  required int minutes,
}) {
  if (days == 0 && minutes.abs() * 2 < snapMinutes) return (start: start, end: end);
  final from = start.hour * 60 + start.minute;
  final to = minutes.abs() * 2 < snapMinutes ? from : _snap(from + minutes, max: 24 * 60 - snapMinutes);
  final newStart = DateTime(start.year, start.month, start.day + days, 0, to);
  // A midnight that is 1:00 on the clock, except to go past the skipped hour.
  final last = end.isAfter(start) && _isMidnight(end) && (days != 0 || to <= from)
      ? 0
      : end.hour * 60 + end.minute;
  final newEnd = DateTime(end.year, end.month, end.day + days, 0, last + to - from);
  // The hour skipped by summer time can swallow a short event.
  return newEnd.isAfter(newStart) || !end.isAfter(start)
      ? (start: newStart, end: newEnd)
      : (start: newStart, end: newStart.add(end.difference(start)));
}

/// The time span [start]..[end] once its first or last edge was dragged to
/// [minute] (since midnight) of [day]. An event keeps at least one step.
({DateTime start, DateTime end}) resizeSpan(
  DateTime start,
  DateTime end, {
  required DateTime day,
  required int minute,
  required bool atStart,
}) {
  final edge = DateTime(day.year, day.month, day.day, 0, _snap(minute, max: 24 * 60));
  const shortest = Duration(minutes: snapMinutes);
  if (atStart) {
    final latest = end.subtract(shortest);
    return (start: edge.isAfter(latest) ? latest : edge, end: end);
  }
  final earliest = start.add(shortest);
  return (start: start, end: edge.isBefore(earliest) ? earliest : edge);
}

/// Whether an event that ends at [end] lasts until the end of the day before.
/// It may be 1:00 on the clock: see [dayFrom].
bool _isMidnight(DateTime end) => end == dateOnly(end);

int _snap(int minute, {required int max}) =>
    ((minute / snapMinutes).round() * snapMinutes).clamp(0, max);

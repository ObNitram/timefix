import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/colors.dart';
import '../../core/date_utils.dart';
import '../../domain/models.dart';
import '../layout/day_layout.dart';
import '../layout/lane_layout.dart';
import '../theme.dart';

/// Weeks before the current one that the home-screen widget can show.
const _weeksBefore = 4;

/// Weeks after it. The widget lives on them when the app is not opened for a
/// long time: iOS may never run the background refresh.
const _weeksAfter = 12;

/// Hours shown even in a week without events.
const _firstHour = 8, _lastHour = 19;

/// Shorter events are drawn as if they lasted that long: an hour is about half
/// as high in the widget as in the app.
const _minMinutes = 30;

const _maxTitleLength = 120;

/// Events the widget needs around [today].
DateRange weekWidgetRange(DateTime today, int firstWeekday) {
  final current = startOfWeek(today, firstWeekday);
  return DateRange(dayFrom(current, -7 * _weeksBefore), dayFrom(current, 7 * (_weeksAfter + 1)));
}

/// Everything the home-screen widget shows, to be encoded in JSON.
///
/// The widget is drawn by Kotlin and Swift code while the app is closed. What
/// depends on the events is computed here (recurrences, overlaps, colors);
/// what depends on the moment or on the size of the widget (current week, past
/// events, visible hours) is left to that code.
///
/// The format is read by `WeekSnapshot.kt` and `WeekSnapshot.swift`, and
/// `test/fixtures/week_widget.json` is an example their tests share.
///
/// [occurrences] are the visible ones of [weekWidgetRange].
Map<String, Object?> weekWidgetSnapshot({
  required DateTime today,
  required int firstWeekday,
  required List<EventOccurrence> occurrences,
  required String noTitle,
}) {
  final range = weekWidgetRange(today, firstWeekday);
  final colors = <Color, int>{};
  Map<String, Object?> event(EventOccurrence o) {
    final title = o.title.trim().isEmpty ? noTitle : o.title.trim();
    return {
      'id': o.event.id,
      'title': title.characters.take(_maxTitleLength).toString(),
      'start': o.start.millisecondsSinceEpoch,
      'end': o.end.millisecondsSinceEpoch,
      'color': colors.putIfAbsent(o.color.withValues(alpha: 1), () => colors.length),
      if (o.event.isDeclined) 'declined': true,
    };
  }

  final weeks = [
    for (var week = 0; week < _weeksBefore + 1 + _weeksAfter; week++)
      _week(dayFrom(range.start, 7 * week), occurrences, event),
  ];
  return {
    'version': 1,
    'weeks': weeks,
    'colors': [for (final color in colors.keys) _look(color)],
  };
}

Map<String, Object?> _week(DateTime start, List<EventOccurrence> occurrences,
    Map<String, Object?> Function(EventOccurrence) event) {
  final week = DateRange(start, dayFrom(start, 7));
  final shown = [for (final o in occurrences) if (week.overlaps(o.start, o.end)) o];
  final bars = [for (final o in shown) if (o.inAllDayArea) o];
  final blocks = [for (final o in shown) if (!o.inAllDayArea) o];
  final timed = [
    for (var day = 0; day < 7; day++)
      for (final p in layoutDay(dayFrom(start, day), blocks, minDurationMinutes: _minMinutes)) (day, p),
  ];
  var from = _firstHour, to = _lastHour;
  for (final (_, p) in timed) {
    from = math.min(from, p.startMinutes ~/ 60);
    to = math.max(to, (p.endMinutes / 60).ceil());
  }
  return {
    'start': _date(start),
    // The hours below are those of a time zone: in another one, this instant
    // is not the beginning of the week.
    'at': start.millisecondsSinceEpoch,
    // Hours worth showing, all of them when there is room.
    'hours': [from, to],
    'allDay': [
      for (final item in layoutLanes(start, 7, bars).items)
        {
          ...event(item.occurrence),
          'first': item.firstDay,
          'last': item.lastDay,
          'lane': item.lane,
          if (item.continuesBefore) 'before': true,
          if (item.continuesAfter) 'after': true,
        },
    ],
    'timed': [
      for (final (day, p) in timed)
        {
          ...event(p.occurrence),
          'day': day,
          // Minutes since midnight, then fractions of the width of the day.
          'from': p.startMinutes,
          'to': p.endMinutes,
          'left': _fraction(p.left),
          'width': _fraction(p.width),
        },
    ],
  };
}

/// Background and text of an event, and the same once it is over.
Map<String, Object?> _look(Color color) {
  Map<String, String> over(Color surface) {
    final fill = pastColor(color, surface);
    return {'fill': _hex(fill), 'text': _hex(onColor(fill))};
  }

  return {
    'fill': _hex(color),
    'text': _hex(onColor(color)),
    'pastLight': over(_lightSurface),
    'pastDark': over(_darkSurface),
  };
}

final _lightSurface = buildTheme(Brightness.light).colorScheme.surface;
final _darkSurface = buildTheme(Brightness.dark).colorScheme.surface;

String _hex(Color c) => '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';

String _date(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

num _fraction(double v) => (v * 10000).round() / 10000;

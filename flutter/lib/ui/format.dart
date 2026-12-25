import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:timezone/timezone.dart' as tz;

import '../core/colors.dart';
import '../core/date_utils.dart';
import '../domain/models.dart';
import '../domain/recurrence.dart';
import '../domain/recurrence_form.dart';
import '../domain/wall_clock.dart';
import '../l10n/generated/app_localizations.dart';
import '../state/clock.dart';

extension L10nContext on BuildContext {
  AppLocalizations get l10n => AppLocalizations.of(this);
  String get localeName => Localizations.localeOf(this).toLanguageTag();
}

/// Whether [d] is in the current year: its year is then left out.
bool _isThisYear(BuildContext context, DateTime d) =>
    d.year == ProviderScope.containerOf(context, listen: false).read(clockProvider)().year;

String capitalize(String s) =>
    s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

/// "14:30" or "2:30 PM" depending on locale and device settings.
String formatTime(BuildContext context, DateTime d) =>
    MaterialLocalizations.of(context).formatTimeOfDay(
      TimeOfDay.fromDateTime(d),
      alwaysUse24HourFormat: uses24Hours(context),
    );

/// Whether hours go up to 23: the system's setting, or the habit of the
/// language.
bool uses24Hours(BuildContext context) =>
    MediaQuery.alwaysUse24HourFormatOf(context) ||
    !DateFormat.jm(context.localeName).pattern!.contains('a');

/// Label displayed next to the hour lines of the week grid ("14:00", "2 PM").
String formatHourLabel(BuildContext context, int hour) {
  final d = DateTime(2000, 1, 1, hour);
  return uses24Hours(context) ? DateFormat.Hm(context.localeName).format(d) : DateFormat.j(context.localeName).format(d);
}

/// Title of the app bar: "Novembre" or "Novembre 2027" outside the current year.
String formatMonthTitle(BuildContext context, DateTime d) {
  final pattern = _isThisYear(context, d) ? DateFormat.MMMM : DateFormat.yMMMM;
  return capitalize(pattern(context.localeName).format(d));
}

/// "vendredi 6 novembre" (+ year when not the current year).
String formatLongDate(BuildContext context, DateTime d) {
  final f = _isThisYear(context, d)
      ? DateFormat.MMMMEEEEd(context.localeName)
      : DateFormat.yMMMMEEEEd(context.localeName);
  return capitalize(f.format(d));
}

/// "ven. 6 nov." (+ year when not the current year).
String formatShortDate(BuildContext context, DateTime d) {
  final f = _isThisYear(context, d)
      ? DateFormat.MMMEd(context.localeName)
      : DateFormat.yMMMEd(context.localeName);
  return capitalize(f.format(d));
}

/// "2 – 8 nov." / "29 déc. – 4 janv."
String formatWeekRange(BuildContext context, DateTime start, DateTime endInclusive) {
  final loc = context.localeName;
  if (start.month == endInclusive.month) {
    return '${DateFormat.d(loc).format(start)} – ${DateFormat.MMMd(loc).format(endInclusive)}';
  }
  return '${DateFormat.MMMd(loc).format(start)} – ${DateFormat.MMMd(loc).format(endInclusive)}';
}

/// Time label of an occurrence as seen on [day] (schedule view, sheets).
String formatOccurrenceTime(BuildContext context, EventOccurrence o, {DateTime? day}) {
  final l10n = context.l10n;
  if (o.allDay) return l10n.allDay;
  final sameDay = isSameDay(o.start, o.end) ||
      o.end == addDays(dateOnly(o.start), 1);
  if (sameDay) {
    if (o.start == o.end) return formatTime(context, o.start);
    return '${formatTime(context, o.start)} – ${formatTime(context, o.end)}';
  }
  final loc = context.localeName;
  return '${DateFormat.MMMd(loc).format(o.start)}, ${formatTime(context, o.start)} – '
      '${DateFormat.MMMd(loc).format(o.end)}, ${formatTime(context, o.end)}';
}

/// Full date/time description used in the event details page.
String formatOccurrenceDetails(BuildContext context, EventOccurrence o) {
  if (o.allDay) {
    final lastDay = addDays(o.end, -1);
    if (!lastDay.isAfter(o.start)) return formatLongDate(context, o.start);
    return '${formatLongDate(context, o.start)} – ${formatLongDate(context, lastDay)}';
  }
  if (isSameDay(o.start, o.end)) {
    return '${formatLongDate(context, o.start)}\n'
        '${formatTime(context, o.start)} – ${formatTime(context, o.end)}';
  }
  return '${formatLongDate(context, o.start)}, ${formatTime(context, o.start)} –\n'
      '${formatLongDate(context, o.end)}, ${formatTime(context, o.end)}';
}

/// Last part of a time zone name: "New York" for `America/New_York`.
String zoneCity(String name) => name.split('/').last.replaceAll('_', ' ');

/// "UTC+02:00", offset of [zone] at the wall-clock time [wall].
String formatZoneOffset(DateTime wall, tz.Location? zone) {
  final minutes = wall.difference(fromWallClock(wall, zone).toUtc()).inMinutes;
  if (minutes == 0) return 'UTC';
  String two(int v) => v.toString().padLeft(2, '0');
  return 'UTC${minutes < 0 ? '−' : '+'}${two(minutes.abs() ~/ 60)}:${two(minutes.abs() % 60)}';
}

/// "18:00 – 20:00 (New York)": times of an occurrence in the zone of its
/// event, or null when the device's clock shows the same.
String? formatOccurrenceInZone(BuildContext context, EventOccurrence o) {
  final name = o.event.timeZone;
  final zone = o.allDay || isUtcZone(name) ? null : zoneNamed(name);
  if (zone == null) return null;
  final start = toWallClock(o.start, zone), end = toWallClock(o.end, zone);
  if (start == toWallClock(o.start, null) && end == toWallClock(o.end, null)) return null;
  String at(DateTime wall, {required bool withDate}) =>
      '${withDate ? '${formatShortDate(context, wall)}, ' : ''}${formatTime(context, wall)}';
  final otherDay = !isSameDay(start, o.start);
  final from = at(start, withDate: otherDay);
  final to = at(end, withDate: !isSameDay(start, end));
  return '${start == end ? from : '$from – $to'} (${zoneCity(name!)})';
}

/// Label of a recurrence proposed for an event on [start].
String recurrencePresetLabel(BuildContext context, RecurrencePreset preset, DateTime start) =>
    switch (preset) {
      RecurrencePreset.none => context.l10n.repeatNone,
      RecurrencePreset.custom => context.l10n.repeatCustom,
      _ => describeRule(context.l10n, rruleForPreset(preset, start)!, start),
    };

/// The recurrence of [event] in words.
String describeRecurrence(BuildContext context, CalendarEvent event) {
  final rule = event.rrule;
  if (rule == null) return context.l10n.repeatCustom;
  final zone = zoneNamed(event.timeZone);
  return describeRule(
    context.l10n,
    rule,
    event.allDay ? event.start : toWallClock(event.start, zone),
    allDay: event.allDay,
    zone: zone,
  );
}

const _dayCodes = {'MO': 1, 'TU': 2, 'WE': 3, 'TH': 4, 'FR': 5, 'SA': 6, 'SU': 7};
const _workdays = {1, 2, 3, 4, 5};

/// Any RRULE in words, for an event on [start] (a wall-clock time in the
/// event's [zone]). What cannot be put in words is not hidden: the
/// description then says that the recurrence is a custom one.
String describeRule(AppLocalizations l10n, String rule, DateTime start,
    {bool allDay = false, tz.Location? zone}) {
  final p = parseRrule(rule);
  final frequency = switch (p.freq?.toUpperCase()) {
    'DAILY' => l10n.repeatEveryNDays(p.interval),
    'WEEKLY' => l10n.repeatEveryNWeeks(p.interval),
    'MONTHLY' => l10n.repeatEveryNMonths(p.interval),
    'YEARLY' => l10n.repeatEveryNYears(p.interval),
    _ => null,
  };
  if (frequency == null || p.interval < 1) return l10n.repeatCustom;
  final base = _describeDays(l10n, p, frequency, start) ??
      l10n.repeatCustomBased(frequency[0].toLowerCase() + frequency.substring(1));

  if (p.parts['UNTIL'] != null) {
    final last = lastDayOfRule(p, start, allDay: allDay, zone: zone);
    if (last == null) return l10n.repeatCustom;
    return l10n.repeatUntil(base, DateFormat.yMMMd(l10n.localeName).format(last));
  }
  if (p.count case final count?) return l10n.repeatCount(base, count);
  return base;
}

/// [frequency] ("every month") with the days of the rule, or null when they
/// are too unusual to be described.
String? _describeDays(AppLocalizations l10n, ParsedRrule p, String frequency, DateTime start) {
  final locale = l10n.localeName;
  final parts = Map.of(p.parts)
    ..removeWhere((k, v) => v.isEmpty || const {'FREQ', 'INTERVAL', 'UNTIL', 'COUNT', 'WKST'}.contains(k));
  if (parts.keys.any((k) => !const {'BYDAY', 'BYMONTHDAY', 'BYMONTH', 'BYSETPOS'}.contains(k))) return null;

  // Days of the week with their position in the month, 0 for all of them.
  final byDay = <(int, int)>[];
  for (final code in p.byDay) {
    final m = RegExp(r'^([+-]?\d+)?([A-Z]{2})$').firstMatch(code.trim().toUpperCase());
    final weekday = _dayCodes[m?.group(2)];
    if (weekday == null) return null;
    byDay.add((int.parse(m!.group(1) ?? '0'), weekday));
  }
  final weekdays = {for (final (_, weekday) in byDay) weekday};
  final everyWeek = byDay.every((d) => d.$1 == 0);
  final monthDays = <int>[];
  for (final v in parts['BYMONTHDAY']?.split(',') ?? const <String>[]) {
    final day = int.tryParse(v.trim());
    if (day == null || day == 0 || day < -1 || day > 31) return null;
    monthDays.add(day);
  }
  final setPos = parts['BYSETPOS'];

  // 2023-01-01 is a Sunday.
  String weekdayText(int weekday) => DateFormat.EEEE(locale).format(DateTime(2023, 1, 1 + weekday));
  String monthText(int month) => DateFormat.MMMM(locale).format(DateTime(2023, month));
  String? ordinal(int n) => n == 0 || n > 5 || n < -2 ? null : l10n.repeatOrdinal(n < 0 ? 'm${-n}' : '$n');

  switch (p.freq!.toUpperCase()) {
    case 'DAILY' when byDay.isEmpty:
      return parts.isEmpty ? frequency : null;
    // "Every day, on Monday to Friday" is how some apps write weekdays.
    case 'DAILY' when p.interval != 1:
      return null;
    case 'DAILY':
    case 'WEEKLY':
      if (parts.keys.any((k) => k != 'BYDAY') || !everyWeek) return null;
      final days = byDay.isEmpty ? {start.weekday} : weekdays;
      if (p.interval == 1 && days.length == 7) return l10n.repeatDaily;
      if (p.interval == 1 && setEquals(days, _workdays)) return l10n.repeatWeekdays;
      return l10n.repeatOnDays(l10n.repeatEveryNWeeks(p.interval), _join(l10n, [
        for (final d in days.toList()..sort()) l10n.repeatDayItem(weekdayText(d)),
      ]));
    case 'MONTHLY' when parts.containsKey('BYMONTH'):
      return null;
    case 'MONTHLY':
      if (byDay.isNotEmpty) {
        if (monthDays.isNotEmpty) return null;
        if (setPos != null) {
          // "The last working day", or another way to write "the 2nd Monday".
          final position = ordinal(int.tryParse(setPos) ?? 0);
          if (position == null || !everyWeek) return null;
          if (setEquals(weekdays, _workdays)) return l10n.repeatOnDays(frequency, l10n.repeatWorkdayItem(position));
          if (weekdays.length != 1) return null;
          return l10n.repeatOnDays(frequency, l10n.repeatOrdinalDayItem(position, weekdayText(weekdays.single)));
        }
        final items = <String>[];
        for (final (n, weekday) in byDay) {
          final position = ordinal(n);
          if (position == null) return null;
          items.add(l10n.repeatOrdinalDayItem(position, weekdayText(weekday)));
        }
        return l10n.repeatOnDays(frequency, _join(l10n, items));
      }
      if (setPos != null) return null;
      return l10n.repeatOnDays(frequency, _join(l10n, [
        for (final d in monthDays.isEmpty ? [start.day] : monthDays)
          d == -1 ? l10n.repeatLastDayItem : l10n.repeatMonthDayItem(d),
      ]));
    default: // YEARLY
      final months = [for (final m in parts['BYMONTH']?.split(',') ?? const <String>[]) int.tryParse(m.trim()) ?? 0];
      if (months.any((m) => m < 1 || m > 12) || setPos != null) return null;
      if (byDay.isEmpty) {
        // Without BYMONTH, BYMONTHDAY means those days of every month.
        if (months.isEmpty && monthDays.isNotEmpty) return null;
        if (monthDays.contains(-1)) return null;
        return l10n.repeatOnDays(frequency, _join(l10n, [
          for (final m in months.isEmpty ? [start.month] : months)
            for (final d in monthDays.isEmpty ? [start.day] : monthDays)
              l10n.repeatDateItem(d, monthText(m)),
        ]));
      }
      if (months.length != 1 || monthDays.isNotEmpty || byDay.length != 1) return null;
      final position = ordinal(byDay.single.$1);
      if (position == null) return null;
      final month = l10n.repeatOfMonth('${months.single}', monthText(months.single));
      return l10n.repeatOnDays(
          frequency, l10n.repeatOrdinalDayOfMonthItem(position, weekdayText(byDay.single.$2), month));
  }
}

/// "a", "a and b", "a, b and c".
String _join(AppLocalizations l10n, List<String> items) => items.length == 1
    ? items.single
    : l10n.listAnd(items.sublist(0, items.length - 1).join(', '), items.last);

/// Name of a color, "custom" when it is not in the palette.
String colorLabel(BuildContext context, Color color) {
  final l = context.l10n;
  return switch (paletteColorOf(color)?.key) {
    'tomato' => l.colorTomato,
    'flamingo' => l.colorFlamingo,
    'tangerine' => l.colorTangerine,
    'banana' => l.colorBanana,
    'sage' => l.colorSage,
    'basil' => l.colorBasil,
    'peacock' => l.colorPeacock,
    'blueberry' => l.colorBlueberry,
    'lavender' => l.colorLavender,
    'grape' => l.colorGrape,
    'graphite' => l.colorGraphite,
    'radicchio' => l.colorRadicchio,
    'cherryBlossom' => l.colorCherryBlossom,
    'pumpkin' => l.colorPumpkin,
    'mango' => l.colorMango,
    'citron' => l.colorCitron,
    'avocado' => l.colorAvocado,
    'pistachio' => l.colorPistachio,
    'eucalyptus' => l.colorEucalyptus,
    'cobalt' => l.colorCobalt,
    'wisteria' => l.colorWisteria,
    'amethyst' => l.colorAmethyst,
    'cocoa' => l.colorCocoa,
    'birch' => l.colorBirch,
    _ => l.colorCustom,
  };
}

String eventTitle(BuildContext context, CalendarEvent e) =>
    e.title.trim().isEmpty ? context.l10n.noTitle : e.title;

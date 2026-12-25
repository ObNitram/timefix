import '../../domain/models.dart';
import '../../domain/recurrence.dart';
import 'ics_alarms.dart';
import 'ics_dates.dart';
import 'ics_document.dart';
import 'ics_time_zone_writer.dart';

/// Serializes events into an iCalendar resource (RFC 5545). For events that
/// already have one, see `patchIcs`, which keeps what the app does not know.
class IcsWriter {
  static const prodId = '-//TimeFix//App//EN';

  /// Builds one calendar object resource from a series and its overrides
  /// (all with the same UID). The master comes first; EXDATEs that only exist
  /// because an override replaces the occurrence are not written.
  static String resource(List<CalendarEvent> events, {DateTime? now}) {
    if (events.isEmpty) throw ArgumentError('No event');
    now ??= DateTime.now();
    final master = events.where((e) => e.recurrenceId == null).firstOrNull;
    final overrides = events.where((e) => e.recurrenceId != null);
    final calendar = IcsComponent.ofLines('VCALENDAR', [
      'VERSION:2.0',
      'PRODID:$prodId',
      'CALSCALE:GREGORIAN',
    ]);
    calendar.nodes.addAll([
      if (master != null)
        component(master, now: now, replaced: [for (final o in overrides) originalStart(o, master)]),
      for (final o in overrides) component(o, now: now, series: master),
    ]);
    addMissingTimeZones(calendar, now: now);
    return IcsDocument([calendar]).toString();
  }

  /// The VEVENT of [e]. [series] is the series an override belongs to, and
  /// [replaced] the occurrences of [e] that have an override of their own.
  static IcsComponent component(
    CalendarEvent e, {
    required DateTime now,
    CalendarEvent? series,
    Iterable<DateTime> replaced = const [],
  }) {
    final form = IcsDateForm.of(allDay: e.allDay, timeZone: e.timeZone ?? series?.timeZone);
    final replacedKeys = {for (final d in replaced) dateKey(d, allDay: e.allDay)};
    final event = IcsComponent.ofLines('VEVENT', [
      uidLine(e),
      'DTSTAMP:${IcsDateForm.utcTime(now)}',
      if (e.recurrenceId != null)
        IcsDateForm.of(
          allDay: series?.allDay ?? e.recurrenceIdAllDay,
          timeZone: series?.timeZone ?? e.timeZone,
        ).line('RECURRENCE-ID', originalStart(e, series)),
      form.line('DTSTART', e.start),
      form.line('DTEND', e.end),
      if (e.title.isNotEmpty) 'SUMMARY:${escapeText(e.title)}',
      if (e.location case final v? when v.isNotEmpty) 'LOCATION:${escapeText(v)}',
      if (e.description case final v? when v.isNotEmpty) 'DESCRIPTION:${escapeText(v)}',
      if (e.recurrenceId == null && e.isRecurring) ...[
        if (e.rrule case final rule? when rule.isNotEmpty) 'RRULE:${ruleFor(rule, form)}',
        for (final d in e.rdates) form.line('RDATE', d),
        for (final d in e.exdates)
          if (!replacedKeys.contains(dateKey(d, allDay: e.allDay))) form.line('EXDATE', d),
      ],
      ?colorLine(e),
      if (e.updatedAt != null) 'LAST-MODIFIED:${IcsDateForm.utcTime(e.updatedAt!)}',
    ]);
    event.nodes.addAll([
      for (final r in e.reminders) alarmFor(r, e.title),
      for (final raw in e.extraAlarms) ...IcsDocument.parse(raw).nodes,
    ]);
    return event;
  }

  /// The UID as it is in the file it comes from: servers and other clients
  /// compare it without interpreting it.
  static String uidLine(CalendarEvent e) => 'UID:${e.remoteId ?? e.id}';

  static String? colorLine(CalendarEvent e) {
    final color = e.color;
    if (color == null) return null;
    final rgb = color.toARGB32() & 0xFFFFFF;
    return 'X-TIMEFIX-COLOR:#${rgb.toRadixString(16).padLeft(6, '0').toUpperCase()}';
  }

  /// Start of the occurrence of [series] that [override] replaces. It has the
  /// type of the start of the series (RFC 5545), whatever the occurrence
  /// became.
  static DateTime originalStart(CalendarEvent override, CalendarEvent? series) {
    final d = override.recurrenceId!;
    if (series == null || series.allDay || !override.recurrenceIdAllDay) return d;
    // Only a day is known; without the flag it may still be a full time.
    if (d != DateTime(d.year, d.month, d.day)) return d;
    final form = IcsDateForm.of(allDay: false, timeZone: series.timeZone);
    return IcsDateForm.date.dateOf(d).inSeries(form.dateOf(series.start)).value;
  }

  /// Identifies an occurrence of a series.
  static int dateKey(DateTime d, {required bool allDay}) =>
      (allDay ? DateTime.utc(d.year, d.month, d.day) : d).millisecondsSinceEpoch;

  /// [rule] with an UNTIL of the type that a series with these dates must
  /// have: a day, or a time in UTC (the end of the day in the zone of the
  /// series, when the rule only gives a day).
  static String ruleFor(String rule, IcsDateForm form) {
    final until = parseRrule(rule).until;
    if (until == null || (form.isDate ? until.isDateOnly : until.isUtc)) return rule;
    final v = until.value;
    final String value;
    if (form.isDate) {
      value = form.value(v);
    } else {
      final wall = until.isDateOnly ? DateTime.utc(v.year, v.month, v.day, 23, 59, 59) : v;
      value = IcsDateForm.utcTime(form.instant(wall));
    }
    return rule.replaceFirst(RegExp('UNTIL=[^;]*', caseSensitive: false), 'UNTIL=$value');
  }

  /// See [foldLine].
  static String fold(String line) => foldLine(line);
}

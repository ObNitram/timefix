import 'package:flutter/foundation.dart' show listEquals;

import '../../core/date_utils.dart';
import '../../domain/models.dart';
import '../../domain/recurrence.dart';
import '../../domain/reminders.dart';
import 'ics_alarms.dart';
import 'ics_dates.dart';
import 'ics_document.dart';
import 'ics_writer.dart';

/// A line that holds several dates.
typedef _DateList = ({IcsProperty line, List<({String raw, IcsDate? date})> values});

/// Rewrites a VEVENT the way its event changed. Only the lines of what
/// changed are touched: the other ones stay as another client wrote them.
class IcsEventEditor {
  /// [before] is the event [component] stands for, [dates] reads the file it
  /// comes from.
  IcsEventEditor(this.component, this.dates, this.before)
      : _start = dates.read(component.property('DTSTART')) {
    if (_start case final start?) {
      for (final name in const ['EXDATE', 'RDATE']) {
        _lists[name] = [
          for (final p in component.allOf(name)) (line: p, values: dates.readList(p, start).toList()),
        ];
      }
    }
    for (final a in component.components('VALARM')) {
      _alarms[a] = _reminderOf(a, before);
    }
  }

  static const recurrenceProperties = ['RRULE', 'EXRULE', 'RDATE', 'EXDATE'];

  final IcsComponent component;
  final IcsDateReader dates;
  final CalendarEvent before;

  // As they were in the file: the start changes while editing, and the rest
  // is read relatively to it.
  final IcsDate? _start;
  final Map<String, List<_DateList>> _lists = {};
  final Map<IcsComponent, Reminder?> _alarms = {};

  bool _changed = false;
  bool _rescheduled = false;

  bool get isChanged => _changed;

  /// How the start is written now.
  IcsDateForm get form => dates.read(component.property('DTSTART'))?.form ?? IcsDateForm.utc;

  bool get formChanged => _start?.form != form;

  /// The start, as it was before the changes.
  IcsDate? get oldStart => _start;

  /// Applies the difference between the event before and [after], but its
  /// excluded and added dates ([setDates]) and the occurrence it replaces
  /// ([setRecurrenceId]).
  void apply(CalendarEvent after) {
    if (after.title != before.title) {
      _setText('SUMMARY', after.title);
      // Alarms repeat the title.
      for (final a in _alarms.keys) {
        final text = a.property('DESCRIPTION')?.value;
        if (text != null && before.title.isNotEmpty && unescapeText(text) == before.title) {
          a.setLine('DESCRIPTION', 'DESCRIPTION:${escapeText(after.title)}');
        }
      }
    }
    if ((after.location ?? '') != (before.location ?? '')) {
      _setText('LOCATION', after.location ?? '');
      // Position of the old place.
      component.removeAll(const ['GEO', 'X-APPLE-STRUCTURED-LOCATION']);
    }
    if ((after.description ?? '') != (before.description ?? '')) {
      _setText('DESCRIPTION', after.description ?? '');
      // The old text in rich format.
      component.removeAll(const ['X-ALT-DESC', 'STYLED-DESCRIPTION']);
    }
    if (after.color != before.color) {
      component
        ..removeAll(const ['COLOR'])
        ..setLine('X-TIMEFIX-COLOR', IcsWriter.colorLine(after));
      _changed = true;
    }
    if (!after.start.isAtSameMomentAs(before.start) ||
        !after.end.isAtSameMomentAs(before.end) ||
        after.allDay != before.allDay ||
        (!after.allDay && after.timeZone != before.timeZone)) {
      setTimes(after);
      _changed = _rescheduled = true;
    }
    final rule = isSeries(after) ? after.rrule ?? '' : '';
    if (rule != (before.rrule ?? '') || (rule.isNotEmpty && after.allDay != before.allDay)) {
      component.setLine('RRULE', rule.isEmpty ? null : 'RRULE:${IcsWriter.ruleFor(rule, form)}');
      _changed = _rescheduled = true;
    }
    if (isSeries(before) && !isSeries(after)) component.removeAll(recurrenceProperties);
    _setAlarms(after);
  }

  void _setText(String name, String text) {
    // An alternate representation (ALTREP) is that of the old text.
    final params = component.property(name)?.paramsExcept(const {'ALTREP'}) ?? const [];
    component.setLine(name, text.isEmpty ? null : '${[name, ...params].join(';')}:${escapeText(text)}');
    _changed = true;
  }

  /// Writes the start and the end of [after] the way they were written (same
  /// zone name, DURATION instead of DTEND…) as long as it is still right.
  void setTimes(CalendarEvent after) {
    final startLine = component.property('DTSTART'), endLine = component.property('DTEND');
    final oldEnd = dates.read(endLine, series: _start);
    final form = _formFor(after);
    if (form != _start?.form || !after.start.isAtSameMomentAs(_start!.value)) {
      component.setLine('DTSTART', form.line('DTSTART', after.start, like: startLine));
    }
    // A flight ends in another zone.
    final endForm = oldEnd == null ||
            form.isDate ||
            oldEnd.isDate ||
            oldEnd.form == _start?.form ||
            !oldEnd.form.isExact
        ? form
        : oldEnd.form;
    final isRight = oldEnd == null
        ? dates.end(component, form.dateOf(after.start)).isAtSameMomentAs(after.end)
        : oldEnd.form == endForm && oldEnd.value.isAtSameMomentAs(after.end);
    if (!isRight) {
      component
        ..removeAll(const ['DURATION'])
        ..setLine('DTEND', endForm.line('DTEND', after.end, like: endLine), after: 'DTSTART');
    }
  }

  IcsDateForm _formFor(CalendarEvent after) {
    final old = _start?.form;
    final sameZone = after.timeZone == null || after.timeZone == old?.timeZone;
    return old != null && old.isDate == after.allDay && (old.isDate || (old.isExact && sameZone))
        ? old
        : IcsDateForm.of(allDay: after.allDay, timeZone: after.timeZone);
  }

  /// Makes the component replace the occurrence of its series at [original].
  /// [series] is the form of the start of the series: RECURRENCE-ID must be
  /// written the same way.
  void setRecurrenceId(DateTime original, IcsDateForm series) {
    final old = component.property('RECURRENCE-ID');
    component.setLine('RECURRENCE-ID', series.line('RECURRENCE-ID', original, like: old), after: 'UID');
    _changed = true;
    _rescheduled |= old != null;
  }

  /// Makes the list [name] (EXDATE or RDATE) go from [from] to [to].
  /// Dates that did not change stay on their line, except those of [drop].
  /// New dates for which [omit] is true are not written.
  void setDates(
    String name, {
    required CalendarEvent after,
    required List<DateTime> from,
    required List<DateTime> to,
    bool Function(DateTime date) omit = _never,
    List<DateTime> drop = const [],
  }) {
    int oldKey(DateTime d) => IcsWriter.dateKey(d, allDay: before.allDay);
    int newKey(DateTime d) => IcsWriter.dateKey(d, allDay: after.allDay);
    final form = this.form;
    final wanted = {for (final d in to) newKey(d)};
    final dropped = {for (final d in drop) newKey(d)};
    // What each date became. In a series that moved, the dates follow it one
    // by one.
    final moves = <int, DateTime?>{};
    if (seriesMoved(before, after) && from.length == to.length) {
      for (var i = 0; i < from.length; i++) {
        moves[oldKey(from[i])] = to[i];
      }
    } else {
      for (final d in from) {
        if (!wanted.contains(oldKey(d))) moves[oldKey(d)] = null;
      }
    }

    final written = <int>{};
    final added = <String>[];
    void add(DateTime d, [String? period]) {
      if (omit(d) || !written.add(newKey(d))) return;
      added.add(period == null || form.isDate
          ? form.line(name, d)
          : '${[name, 'VALUE=PERIOD', ...form.params].join(';')}:${form.value(d)}/$period');
    }

    for (final (:line, :values) in _lists[name] ?? const <_DateList>[]) {
      final kept = <String>[];
      for (final (:raw, :date) in values) {
        if (date == null) {
          kept.add(raw);
          continue;
        }
        final key = oldKey(date.value);
        final follows = moves.containsKey(key);
        final now = follows ? moves[key] : date.value;
        if (now == null) continue;
        if (follows || formChanged) {
          add(now, _periodAfter(raw, line, date, now, form));
        } else if (!dropped.contains(key)) {
          written.add(key);
          kept.add(raw);
        }
      }
      if (kept.length == values.length) continue;
      component.replaceLine(line, kept.isEmpty ? null : line.withValue(kept.join(',')));
      _changed = _rescheduled = true;
    }
    to.forEach(add);
    for (final line in added) {
      component.addLine(line, after: [name, 'RRULE', 'DTEND', 'DTSTART']);
      _changed = _rescheduled = true;
    }
  }

  static bool _never(DateTime _) => false;

  /// The end of the period [raw] (`start/end` or `start/duration`) once its
  /// start [from] became [to], or null when [raw] is a single date.
  String? _periodAfter(String raw, IcsProperty line, IcsDate from, DateTime to, IcsDateForm form) {
    final slash = raw.indexOf('/');
    if (slash < 0) return null;
    final rest = raw.substring(slash + 1);
    final end = dates.readList(IcsProperty(line.name, line.params, rest, rest), from).first.date;
    return end == null ? rest : form.value(to.add(end.value.difference(from.value)));
  }

  /// Alarms that are not reminders of the app, or that did not change, stay
  /// as they are, with the marks other clients put in them.
  void _setAlarms(CalendarEvent after) {
    final was = before.reminders.toSet(), now = after.reminders.toSet();
    final left = <Reminder>{};
    for (final MapEntry(key: alarm, value: reminder) in _alarms.entries) {
      if (reminder == null) continue;
      if (was.contains(reminder) && !now.contains(reminder)) {
        component.nodes.remove(alarm);
        _changed = true;
        continue;
      }
      left.add(reminder);
      if (_reminderOf(alarm, after) != reminder) {
        // It depended on the time or the duration of the event.
        alarm.setLine('TRIGGER', triggerLine(reminder.minutesBefore));
      }
    }
    for (final r in Reminder.normalize(now.difference(was).difference(left))) {
      component.nodes.add(alarmFor(r, after.title));
      _changed = true;
    }
    if (listEquals(before.extraAlarms, after.extraAlarms)) return;
    for (final raw in after.extraAlarms) {
      if (!before.extraAlarms.contains(raw)) component.nodes.addAll(IcsDocument.parse(raw).nodes);
    }
    for (final alarm in _alarms.keys) {
      final raw = alarm.lines.join('\r\n');
      if (before.extraAlarms.contains(raw) && !after.extraAlarms.contains(raw)) {
        component.nodes.remove(alarm);
      }
    }
    _changed = true;
  }

  Reminder? _reminderOf(IcsComponent alarm, CalendarEvent e) => reminderOf(
        alarm,
        start: e.start,
        length: e.allDay ? Duration(days: daysBetween(e.start, e.end)) : e.duration,
        recurring: isSeries(e),
        dates: dates,
      );

  /// Dates the revision.
  void stamp(DateTime now) {
    final time = IcsDateForm.utcTime(now);
    if (component.property('UID') == null) component.setLine('UID', IcsWriter.uidLine(before));
    component
      ..setLine('DTSTAMP', 'DTSTAMP:$time', after: 'UID')
      ..setLine('LAST-MODIFIED', 'LAST-MODIFIED:$time', after: 'DTSTAMP');
    if (_rescheduled) {
      // Guests' clients ignore a new time under an old number.
      final sequence = int.tryParse(component.property('SEQUENCE')?.value.trim() ?? '') ?? 0;
      component.setLine('SEQUENCE', 'SEQUENCE:${sequence + 1}', after: 'LAST-MODIFIED');
    }
  }
}

/// Whether [e] has several occurrences. A modified occurrence may still have
/// the dates of its series.
bool isSeries(CalendarEvent e) => e.recurrenceId == null && e.isRecurring;

/// Whether the occurrences of a series are at other times than before.
bool seriesMoved(CalendarEvent before, CalendarEvent after) =>
    !after.start.isAtSameMomentAs(before.start) || after.allDay != before.allDay;

/// Whether [rule] ends before [date].
bool ruleEndsBefore(String? rule, DateTime date, IcsDateForm form) {
  final until = rule == null ? null : parseRrule(rule).until;
  if (until == null) return false;
  final v = until.value;
  if (form.isDate) return form.dateOf(date).wall.isAfter(DateTime.utc(v.year, v.month, v.day));
  final end = until.isUtc
      ? v
      : form.instant(until.isDateOnly ? DateTime.utc(v.year, v.month, v.day, 23, 59, 59) : v);
  return date.isAfter(end);
}

import 'package:timezone/timezone.dart' as tz;

import '../../core/date_utils.dart';
import '../../core/time_zone.dart';
import '../../domain/models.dart';
import 'ics_alarms.dart';
import 'ics_dates.dart';
import 'ics_document.dart';
import 'ics_event_editor.dart';
import 'ics_parser.dart';
import 'ics_time_zone_writer.dart';
import 'ics_writer.dart';

/// Content of an iCalendar resource once its events changed from [before] to
/// [after] (a series and its modified occurrences, matched by id, then by
/// `recurrenceId`). [before] is what the parser reads in [raw]. Everything
/// the app does not know (guests, status, attachments, extensions, time zone
/// definitions…) is kept as it is in [raw]; only the properties that changed
/// are written again.
String patchIcs(
  String raw, {
  required List<CalendarEvent> before,
  required List<CalendarEvent> after,
  DateTime? now,
}) {
  if (after.isEmpty) throw ArgumentError('No event');
  now ??= DateTime.now();
  final file = _Resource.open(raw, before);
  if (file == null) return IcsWriter.resource(after, now: now);
  return (_Patch(file, now)..run(before, after)).toString();
}

/// New resource holding [events] (which share a new UID), made from a part of
/// the resource [raw]: a series cut in two, or moved to another calendar.
/// [sources] gives, for each event of [events], the event of [raw] it comes
/// from, whose unknown properties it keeps. Time zone definitions are copied.
/// Occurrences that [raw] marks as cancelled become excluded dates.
String deriveIcs(
  String raw, {
  required List<CalendarEvent> events,
  required List<CalendarEvent> sources,
  DateTime? now,
}) {
  if (events.length != sources.length) throw ArgumentError('One source per event');
  if (events.isEmpty) throw ArgumentError('No event');
  now ??= DateTime.now();
  final file = _Resource.open(raw, sources);
  if (file == null) return IcsWriter.resource(events, now: now);

  final result = IcsComponent(file.calendar.name, [
    for (final n in file.calendar.nodes)
      if (n is IcsLine && n.property?.name != 'METHOD' ||
          n is IcsComponent && n.name.toUpperCase() == 'VTIMEZONE')
        n,
  ]);
  final series = events.where((e) => e.recurrenceId == null).firstOrNull;
  var seriesForm = series == null
      ? null
      : IcsDateForm.of(allDay: series.allDay, timeZone: series.timeZone);
  final replaced = [
    for (final e in events)
      if (e.recurrenceId != null) IcsWriter.originalStart(e, series),
  ];
  // The series first: its overrides follow the form of its dates.
  final pairs = [for (var i = 0; i < events.length; i++) (events[i], sources[i])];
  for (final (e, source) in [
    ...pairs.where((p) => p.$1.recurrenceId == null),
    ...pairs.where((p) => p.$1.recurrenceId != null),
  ]) {
    final origin = file.find(source);
    if (origin == null) {
      result.nodes.add(IcsWriter.component(e, now: now, series: series, replaced: replaced));
      continue;
    }
    final component = origin.component.clone()
      ..setLine('UID', IcsWriter.uidLine(e))
      ..setLine('RECURRENCE-ID', null);
    result.nodes.add(component);
    final editor = isSeries(e)
        ? IcsEventEditor(component, origin.dates, source)
        : _single(component, origin.dates, source);
    editor.apply(e);
    if (e.recurrenceId != null) {
      editor.setRecurrenceId(
          IcsWriter.originalStart(e, series),
          seriesForm ?? IcsDateForm.of(allDay: e.recurrenceIdAllDay, timeZone: e.timeZone));
    } else {
      seriesForm = editor.form;
    }
    if (isSeries(e)) {
      editor
        ..setDates('RDATE', after: e, from: source.rdates, to: e.rdates)
        ..setDates('EXDATE',
            after: e,
            from: source.exdates,
            to: e.exdates,
            omit: (d) => replaced.any(d.isAtSameMomentAs));
    }
    editor.stamp(now);
    // A new UID has no history.
    component.setLine('SEQUENCE', null);
  }
  addMissingTimeZones(result, now: now);
  return IcsDocument([result]).toString();
}

/// Editor of [component], a copy of the VEVENT of [source], to make a single
/// event out of it.
IcsEventEditor _single(IcsComponent component, IcsDateReader dates, CalendarEvent source) {
  if (isSeries(source)) {
    component.removeAll(IcsEventEditor.recurrenceProperties);
    // An alarm at a fixed time was for the series, not for each occurrence.
    component.nodes.removeWhere((n) {
      if (n is! IcsComponent || n.name.toUpperCase() != 'VALARM') return false;
      final trigger = n.property('TRIGGER');
      return trigger != null && isAbsoluteTrigger(trigger);
    });
  }
  return IcsEventEditor(
      component, dates, source.copyWith(clearRrule: true, exdates: const [], rdates: const []));
}

/// The occurrence of [series] at [start], as the rule makes it.
CalendarEvent _occurrence(CalendarEvent series, DateTime start) => series.copyWith(
    start: start,
    end: series.allDay
        ? dayFrom(start, daysBetween(series.start, series.end))
        : start.add(series.duration));

/// A resource and the events the parser reads in it.
class _Resource {
  _Resource._(this.document, this.calendar, this.events);

  /// Null when [raw] is not an iCalendar file. [known] are events read in it
  /// before.
  static _Resource? open(String raw, List<CalendarEvent> known) {
    final document = IcsDocument.parse(raw);
    // The device may have changed zone since the times without zone were read.
    final first = known.where((e) => e.recurrenceId == null).firstOrNull ?? known.firstOrNull;
    final zone = first == null ? deviceTimeZoneName : first.timeZone;
    try {
      final events =
          IcsParser(defaultLocation: tz.timeZoneDatabase.locations[zone]).read(document).events;
      final calendar = document.calendars.firstWhere(
          (c) => events.any((e) => c.nodes.contains(e.component)),
          orElse: () => document.calendars.first);
      return _Resource._(document, calendar, events);
    } on IcsParseException {
      return null;
    }
  }

  final IcsDocument document;

  /// The VCALENDAR of the events.
  final IcsComponent calendar;
  final List<IcsEvent> events;

  /// All that the file has for the occurrence at [recurrenceId] (null: the
  /// series, or the single event) of the event [uid].
  Iterable<IcsEvent> at(String uid, DateTime? recurrenceId) => events.where((e) =>
      e.uid == uid &&
      (recurrenceId == null
          ? e.recurrenceId == null
          : e.recurrenceId?.isAtSameMomentAs(recurrenceId) ?? false));

  /// Where [e] was read.
  IcsEvent? find(CalendarEvent e) =>
      at(_uid(e), e.recurrenceId).where((x) => !x.cancelled).lastOrNull;

  void add(IcsComponent event) {
    final last = calendar.nodes.lastIndexWhere((n) => n is IcsComponent && n.name.toUpperCase() == 'VEVENT');
    calendar.nodes.insert(last < 0 ? calendar.nodes.length : last + 1, event);
  }

  void remove(Iterable<IcsEvent> gone) {
    for (final e in gone) {
      calendar.nodes.remove(e.component);
    }
  }
}

String _uid(CalendarEvent e) => e.remoteId ?? e.id;

/// Changes a resource the way its events changed.
class _Patch {
  _Patch(this.file, this.now);

  final _Resource file;
  final DateTime now;

  /// The VEVENTs to change. The value holds their older versions, which some
  /// clients leave in the file.
  final Map<IcsEventEditor, List<IcsEvent>> _editors = {};
  bool _written = false;

  void run(List<CalendarEvent> before, List<CalendarEvent> after) {
    final oldSeries = before.where((e) => e.recurrenceId == null).firstOrNull;
    final series = after.where((e) => e.recurrenceId == null).firstOrNull;
    final overrides = after.where((e) => e.recurrenceId != null).toList();
    final sources = _match(before, overrides);

    for (final b in before) {
      final kept = b.recurrenceId == null ? series != null : sources.containsValue(b);
      if (!kept) file.remove(file.at(_uid(b), b.recurrenceId));
    }

    final seriesEditor = oldSeries == null || series == null ? null : _edit(oldSeries);
    // The occurrences with a VEVENT of their own, and those written now.
    final own = [for (final o in overrides) IcsWriter.originalStart(o, series)];
    final edited = <DateTime>[];
    if (seriesEditor != null) {
      seriesEditor.apply(series!);
    } else if (series != null) {
      file.remove(file.at(_uid(series), null));
      _add(IcsWriter.component(series, now: now, replaced: own));
    }
    for (final (i, o) in overrides.indexed) {
      if (_setOverride(o, own[i], sources[o], series, seriesEditor)) edited.add(own[i]);
    }
    if (seriesEditor != null) {
      own.addAll(_followCancelled(oldSeries!, series!, seriesEditor));
    }
    if (seriesEditor != null && isSeries(series!)) {
      seriesEditor
        ..setDates('RDATE', after: series, from: oldSeries!.rdates, to: series.rdates)
        ..setDates('EXDATE',
            after: series,
            from: oldSeries.exdates,
            to: series.exdates,
            // An occurrence with a VEVENT of its own is not excluded, and the
            // end of the series needs no help.
            omit: (d) =>
                own.any(d.isAtSameMomentAs) ||
                (ruleEndsBefore(series.rrule, d, seriesEditor.form) &&
                    !series.rdates.any(d.isAtSameMomentAs)),
            drop: edited);
    }

    for (final MapEntry(key: editor, value: older) in _editors.entries) {
      if (!editor.isChanged) continue;
      file.remove(older);
      editor.stamp(now);
      _written = true;
    }
    if (_written) addMissingTimeZones(file.calendar, now: now);
  }

  IcsEventEditor? _edit(CalendarEvent before) {
    final origin = file.find(before);
    if (origin == null) return null;
    final editor = IcsEventEditor(origin.component, origin.dates, before);
    _editors[editor] = [
      for (final e in file.at(_uid(before), before.recurrenceId))
        if (e != origin) e,
    ];
    return editor;
  }

  void _add(IcsComponent event) {
    file.add(event);
    _written = true;
  }

  /// The event each of [overrides] was before. The id comes first: when a
  /// series moves, an occurrence may take the place another one had.
  static Map<CalendarEvent, CalendarEvent> _match(
      List<CalendarEvent> before, List<CalendarEvent> overrides) {
    final left = before.where((e) => e.recurrenceId != null).toList();
    final result = Map<CalendarEvent, CalendarEvent>.identity();
    bool sameTime(CalendarEvent a, CalendarEvent b) => a.recurrenceId!.isAtSameMomentAs(b.recurrenceId!);
    for (final same in <bool Function(CalendarEvent, CalendarEvent)>[
      (a, b) => a.id == b.id && sameTime(a, b),
      (a, b) => a.id == b.id,
      sameTime,
    ]) {
      for (final o in overrides) {
        if (result.containsKey(o)) continue;
        final i = left.indexWhere((b) => same(o, b));
        if (i >= 0) result[o] = left.removeAt(i);
      }
    }
    return result;
  }

  /// Writes the modified occurrence [o], which replaces the one at
  /// [original] and was [before] (null: a new one). Returns false when there
  /// was nothing to change.
  bool _setOverride(CalendarEvent o, DateTime original, CalendarEvent? before, CalendarEvent? series,
      IcsEventEditor? seriesEditor) {
    final editor = before == null ? null : _edit(before);
    if (editor != null) {
      editor.apply(o);
      final written = editor.dates
          .read(editor.component.property('RECURRENCE-ID'), series: seriesEditor?.oldStart)!;
      final form = seriesEditor?.form ??
          (series == null
              ? written.form
              : IcsDateForm.of(allDay: series.allDay, timeZone: series.timeZone));
      if (!original.isAtSameMomentAs(before!.recurrenceId!) ||
          (seriesEditor?.formChanged ?? false) ||
          (editor.isChanged && written.isDate != form.isDate)) {
        editor.setRecurrenceId(original, form);
      }
      return editor.isChanged;
    }

    // It may have been cancelled before.
    file.remove([
      for (final e in file.at(_uid(o), original))
        if (!_editors.keys.any((x) => x.component == e.component)) e,
    ]);
    if (seriesEditor == null) {
      _add(IcsWriter.component(o, now: now, series: series));
      return true;
    }
    final component = seriesEditor.component.clone();
    _add(component);
    final copy = _single(component, seriesEditor.dates, _occurrence(series!, original))
      ..setTimes(o)
      ..apply(o)
      ..setRecurrenceId(original, seriesEditor.form);
    _editors[copy] = const [];
    return true;
  }

  /// The occurrences another client cancelled (`STATUS:CANCELLED`) are only
  /// excluded dates for the app: their VEVENT follows the date. Returns the
  /// dates that still have one.
  List<DateTime> _followCancelled(CalendarEvent before, CalendarEvent after, IcsEventEditor series) {
    final kept = <DateTime>[];
    final followed = seriesMoved(before, after) && before.exdates.length == after.exdates.length;
    for (final e in file.events) {
      final original = e.recurrenceId;
      if (original == null || !e.cancelled || e.uid != _uid(before)) continue;
      if (!file.calendar.nodes.contains(e.component)) continue;
      final i = before.exdates.indexWhere(original.isAtSameMomentAs);
      if (i < 0) continue;
      final date =
          followed ? after.exdates[i] : after.exdates.where(original.isAtSameMomentAs).firstOrNull;
      if (date == null || !isSeries(after) || ruleEndsBefore(after.rrule, date, series.form)) {
        file.remove([e]);
        continue;
      }
      kept.add(date);
      if (date.isAtSameMomentAs(original) && !series.formChanged) continue;
      final editor = IcsEventEditor(e.component, e.dates, _occurrence(before, original))
        ..setTimes(_occurrence(after, date))
        ..setRecurrenceId(date, series.form);
      _editors[editor] = const [];
    }
    return kept;
  }

  @override
  String toString() => file.document.toString();
}

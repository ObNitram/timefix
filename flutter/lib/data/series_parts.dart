import '../domain/models.dart';
import '../domain/series_edit.dart';
import 'recurrence_scope.dart';

/// An event as it becomes, and the one it was.
typedef EditedEvent = ({CalendarEvent event, CalendarEvent source});

List<CalendarEvent> _overridesIn(List<CalendarEvent> series, CalendarEvent master) => [
      for (final e in series)
        // In a calendar of the device, the id of the series stands for its UID.
        if (e.recurrenceId != null && e.remoteId == (master.remoteId ?? master.id)) e,
    ];

/// The events that [scope] covers once the occurrence of [target] at
/// [occurrenceStart] was edited into [edited]: a single event, or a series
/// (first) and its modified occurrences. [series] holds [target] and the
/// events it comes with.
List<EditedEvent> editedPart({
  required CalendarEvent target,
  required List<CalendarEvent> series,
  required DateTime occurrenceStart,
  required CalendarEvent edited,
  required RecurrenceScope scope,
}) {
  // What the editor does not know. Added dates go away with the rule.
  edited = edited.copyWith(
    recurrenceId: target.recurrenceId,
    recurrenceIdIsDate: target.recurrenceIdIsDate,
    rdates: target.rrule != null && edited.rrule == null ? const [] : target.rdates,
    attendees: target.attendees,
    selfResponse: target.selfResponse,
  );
  if (!target.isRecurring) return [(event: edited, source: target)];
  if (scope == RecurrenceScope.thisEvent) {
    final alone = edited.copyWith(clearRrule: true, exdates: const [], rdates: const []);
    return [(event: alone, source: target)];
  }
  final overrides = _overridesIn(series, target);
  final parts = scope == RecurrenceScope.thisAndFollowing && occurrenceStart != target.start
      ? splitSeries(
              master: target, overrides: overrides, occurrenceStart: occurrenceStart, edited: edited)
          .following
      : editWholeSeries(
          master: target, overrides: overrides, occurrenceStart: occurrenceStart, edited: edited);
  return [
    (event: parts.master, source: target),
    for (final o in parts.overrides) (event: o, source: overrides.firstWhere((s) => s.id == o.id)),
  ];
}

/// What is left of [series] without the events that [scope] covers.
List<CalendarEvent> remainingPart({
  required CalendarEvent target,
  required List<CalendarEvent> series,
  required DateTime occurrenceStart,
  required RecurrenceScope scope,
}) {
  final others = [for (final e in series) if (e.id != target.id) e];
  CalendarEvent excluding(CalendarEvent e, DateTime date) => e.exdates.any((d) => d.isAtSameMomentAs(date))
      ? e
      : e.copyWith(exdates: [...e.exdates, date], updatedAt: DateTime.now());

  if (target.recurrenceId case final date?) {
    // The series must not show the original occurrence again.
    return [
      for (final e in others)
        e.recurrenceId == null && e.isRecurring && e.remoteId == target.remoteId ? excluding(e, date) : e,
    ];
  }
  if (target.isRecurring && scope == RecurrenceScope.thisEvent) {
    return [excluding(target, occurrenceStart), ...others];
  }
  final overrides = _overridesIn(series, target);
  final unrelated = [for (final e in others) if (!overrides.contains(e)) e];
  if (!target.isRecurring || scope == RecurrenceScope.all || occurrenceStart == target.start) {
    return unrelated;
  }
  final ended =
      endSeriesBefore(master: target, overrides: overrides, occurrenceStart: occurrenceStart);
  return [ended.master.copyWith(updatedAt: DateTime.now()), ...ended.overrides, ...unrelated];
}

/// [events] without the series that have nothing left to show, once all their
/// occurrences were deleted.
List<CalendarEvent> withoutEmptySeries(List<CalendarEvent> events) => [
      for (final e in events)
        if (!e.isRecurring || hasOccurrences((master: e, overrides: _overridesIn(events, e)))) e,
    ];

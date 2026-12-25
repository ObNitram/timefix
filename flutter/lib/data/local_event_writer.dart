import 'package:uuid/uuid.dart';

import '../domain/models.dart';
import '../domain/series_edit.dart';
import 'calendar_repository.dart';
import 'recurrence_scope.dart';

const _uuid = Uuid();

/// Id of a new event that is not stored yet.
String newLocalEventId() => 'local-event:${_uuid.v4()}';

/// Applies event changes to a calendar stored on this device only.
///
/// A modified occurrence is an event of its own, linked to its series by
/// `remoteId` (the id of the series) and `recurrenceId`; the series excludes
/// the occurrence it replaces.
class LocalEventWriter {
  LocalEventWriter(this.repository);

  final CalendarRepository repository;

  /// Stores a new event, with its modified occurrences when it is a series
  /// that comes from another calendar.
  Future<void> create(CalendarEvent event, {List<CalendarEvent> overrides = const []}) =>
      repository.applyEventChanges(upsert: [
        event,
        for (final o in overrides)
          _single(o.copyWith(id: newLocalEventId(), calendarId: event.calendarId), event.id,
              o.recurrenceId!, o.recurrenceIdAllDay),
      ]);

  /// Saves [edited], in the calendar it names: the occurrences concerned by
  /// [scope] may move to another calendar of the device.
  Future<void> update(EventOccurrence original, CalendarEvent edited, RecurrenceScope scope) async {
    final stored = original.event;
    final now = DateTime.now();
    final moved = edited.calendarId != stored.calendarId;
    edited = edited.copyWith(id: stored.id, updatedAt: now);
    if (!stored.isRecurring) {
      await repository.upsertEvent(stored.recurrenceId == null
          ? edited
          // In another calendar, a modified occurrence is on its own.
          : _single(edited, moved ? null : stored.remoteId, stored.recurrenceId!, stored.recurrenceIdAllDay));
      return;
    }

    if (scope == RecurrenceScope.thisEvent) {
      await _apply(
        stored,
        (
          master: stored.copyWith(exdates: [...stored.exdates, original.start]),
          overrides: await _overridesOf(stored),
        ),
        added: [
          _single(edited.copyWith(id: newLocalEventId()), moved ? null : stored.id, original.start,
              stored.allDay),
        ],
      );
    } else if (scope == RecurrenceScope.thisAndFollowing && original.start != stored.start) {
      final split = splitSeries(
          master: stored,
          overrides: await _overridesOf(stored),
          occurrenceStart: original.start,
          edited: edited);
      final series = split.following.master.copyWith(id: newLocalEventId());
      await _apply(stored, split.ended,
          added: [series, for (final o in split.following.overrides) _linked(o, series)]);
    } else {
      final series = editWholeSeries(
          master: stored,
          overrides: await _overridesOf(stored),
          occurrenceStart: original.start,
          edited: edited);
      await _apply(stored, (
        master: series.master,
        overrides: [for (final o in series.overrides) _linked(o, series.master)],
      ));
    }
  }

  Future<void> delete(EventOccurrence occurrence, RecurrenceScope scope) async {
    final stored = occurrence.event;
    if (stored.recurrenceId != null) {
      await _deleteOverride(stored);
      return;
    }
    final overrides = stored.isRecurring ? await _overridesOf(stored) : const <CalendarEvent>[];
    final all = scope == RecurrenceScope.all ||
        (scope == RecurrenceScope.thisAndFollowing && occurrence.start == stored.start);
    if (!stored.isRecurring || all) {
      await repository.applyEventChanges(deleteIds: [stored.id, for (final o in overrides) o.id]);
    } else if (scope == RecurrenceScope.thisEvent) {
      await _apply(stored, (
        master: stored.copyWith(exdates: [...stored.exdates, occurrence.start]),
        overrides: overrides,
      ));
    } else {
      await _apply(stored,
          endSeriesBefore(master: stored, overrides: overrides, occurrenceStart: occurrence.start));
    }
  }

  /// The series already excludes the date of a modified occurrence. It goes
  /// with its last occurrence.
  Future<void> _deleteOverride(CalendarEvent override) async {
    final master = await repository.getEvent(override.remoteId ?? '');
    final others = master == null
        ? const <CalendarEvent>[]
        : (await _overridesOf(master)).where((o) => o.id != override.id).toList();
    await repository.applyEventChanges(deleteIds: [
      override.id,
      if (master != null && !hasOccurrences((master: master, overrides: others))) master.id,
    ]);
  }

  Future<List<CalendarEvent>> _overridesOf(CalendarEvent series) =>
      repository.overridesOf(series.calendarId, series.id);

  /// An event that replaces the occurrence at [slot] of the series
  /// [seriesId], or an independent one without a series.
  static CalendarEvent _single(CalendarEvent e, String? seriesId, DateTime slot, bool slotIsDate) {
    final single = e.copyWith(
        clearRrule: true, exdates: const [], rdates: const [], clearRemote: true);
    return seriesId == null
        ? single
        : single.copyWith(remoteId: seriesId, recurrenceId: slot, recurrenceIdIsDate: slotIsDate);
  }

  static CalendarEvent _linked(CalendarEvent override, CalendarEvent series) => override.copyWith(
      calendarId: series.calendarId, remoteId: series.id, updatedAt: DateTime.now());

  /// Replaces the series [stored] by [parts], all at once: nothing is left of
  /// the series when its last occurrence goes.
  Future<void> _apply(CalendarEvent stored, SeriesParts parts,
      {List<CalendarEvent> added = const []}) async {
    final kept = [
      if (hasOccurrences(parts)) ...[
        parts.master.copyWith(id: stored.id, updatedAt: DateTime.now()),
        ...parts.overrides,
      ],
      ...added,
    ];
    final keptIds = {for (final e in kept) e.id};
    await repository.applyEventChanges(upsert: kept, deleteIds: [
      for (final e in [stored, ...await _overridesOf(stored)])
        if (!keptIds.contains(e.id)) e.id,
    ]);
  }
}

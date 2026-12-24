import 'package:uuid/uuid.dart';

import '../domain/models.dart';
import '../domain/recurrence.dart';
import '../domain/series_edit.dart';
import 'calendar_repository.dart';
import 'recurrence_scope.dart';

const _uuid = Uuid();

/// Id of a new event that is not stored yet.
String newLocalEventId() => 'local-event:${_uuid.v4()}';

/// Applies event changes to a calendar stored on this device only.
class LocalEventWriter {
  LocalEventWriter(this.repository);

  final CalendarRepository repository;

  Future<void> create(CalendarEvent event) => repository.upsertEvent(event);

  Future<void> update(EventOccurrence original, CalendarEvent edited, RecurrenceScope scope) async {
    final master = original.event;
    final now = DateTime.now();
    if (!master.isRecurring) {
      await repository.upsertEvent(edited.copyWith(id: master.id, updatedAt: now));
      return;
    }
    final isFirst = original.start == master.start;
    switch (scope) {
      case RecurrenceScope.thisEvent:
        await repository.upsertEvent(master.copyWith(
            exdates: [...master.exdates, original.start], updatedAt: now));
        await repository.upsertEvent(edited.copyWith(
            id: newLocalEventId(), clearRrule: true, exdates: const [], updatedAt: now));
      case RecurrenceScope.thisAndFollowing when !isFirst:
        await repository.upsertEvent(master.copyWith(
            rrule: rruleEndingBefore(master.rrule!, original.start, master.allDay),
            updatedAt: now));
        await repository.upsertEvent(followingSeries(master, original.start, edited)
            .copyWith(id: newLocalEventId(), updatedAt: now));
      case RecurrenceScope.thisAndFollowing:
      case RecurrenceScope.all:
        // The series moves the way the occurrence was moved.
        await repository.upsertEvent(
            wholeSeries(master, original.start, edited).copyWith(id: master.id, updatedAt: now));
    }
  }

  Future<void> delete(EventOccurrence occurrence, RecurrenceScope scope) async {
    final master = occurrence.event;
    if (!master.isRecurring || scope == RecurrenceScope.all) {
      await repository.deleteEvent(master.id);
    } else if (scope == RecurrenceScope.thisEvent) {
      await repository.upsertEvent(master.copyWith(
          exdates: [...master.exdates, occurrence.start], updatedAt: DateTime.now()));
    } else if (occurrence.start == master.start) {
      await repository.deleteEvent(master.id);
    } else {
      await repository.upsertEvent(master.copyWith(
          rrule: rruleEndingBefore(master.rrule!, occurrence.start, master.allDay),
          updatedAt: DateTime.now()));
    }
  }
}

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/date_utils.dart';
import '../../data/calendar_repository.dart';
import '../../domain/models.dart';
import '../../domain/recurrence.dart';
import '../../state/providers.dart';

/// Current version of an occurrence shown on a screen, followed by the
/// changes made to its event (synchronisation, another screen).
final currentOccurrenceProvider =
    FutureProvider.family<ReloadedOccurrence, EventOccurrence>((ref, occurrence) {
  ref.watch(dataRevisionProvider);
  return reloadOccurrence(ref.watch(repositoryProvider), occurrence);
}, isAutoDispose: true);

/// The stored version of an event (null once deleted) and the occurrence of it
/// that stands for the old one (null when there is none any more).
typedef ReloadedOccurrence = (CalendarEvent? event, EventOccurrence? occurrence);

Future<ReloadedOccurrence> reloadOccurrence(CalendarRepository repository, EventOccurrence old) async {
  var event = await repository.getEvent(old.event.id);
  if (event == null) return (null, null);
  var times = _timesIn(event, old);
  if (times == null) {
    // The occurrence may have been modified alone: it is then another event.
    final overrides = await repository.overridesOf(event.calendarId, event.remoteId ?? event.id);
    event = overrides.where((o) => o.recurrenceId!.isAtSameMomentAs(old.start)).firstOrNull ?? event;
    if (event.recurrenceId != null) times = (event.start, event.end);
  }
  if (times == null) return (event, null);
  final calendar = await repository.getCalendar(event.calendarId);
  return (
    event,
    EventOccurrence(
      event: event,
      start: times.$1,
      end: times.$2,
      color: event.color ?? calendar?.color ?? old.color,
    ),
  );
}

/// Times of the occurrence of [event] at the same start as [old], else on the
/// same day (the time of the series may have changed).
(DateTime, DateTime)? _timesIn(CalendarEvent event, EventOccurrence old) {
  if (!event.isRecurring || !old.event.isRecurring) return (event.start, event.end);
  final sameDay = const RecurrenceExpander()
      .occurrences(event, dayRange(old.start))
      .where((o) => isSameDay(o.$1, old.start))
      .toList();
  return sameDay.where((o) => o.$1.isAtSameMomentAs(old.start)).firstOrNull ?? sameDay.firstOrNull;
}

import '../core/async_lock.dart';
import '../core/date_utils.dart';
import '../core/text.dart';
import '../domain/models.dart';
import '../domain/reminders.dart';
import '../domain/search_results.dart';
import 'caldav/resource_store.dart';

/// Persistence of sources, calendars and events.
abstract class CalendarRepository {
  Future<List<CalendarSource>> getSources();
  Future<CalendarSource?> getSource(String id);
  Future<void> upsertSource(CalendarSource source);

  /// Records the end of a synchronisation: at [at] or, when it failed, with
  /// [error]. Does nothing when the source was removed in the meantime.
  Future<void> recordSync(String sourceId, {DateTime? at, String? error});

  /// Deletes the source with all its calendars and events.
  Future<void> deleteSource(String id);

  Future<List<CalendarInfo>> getCalendars();
  Future<CalendarInfo?> getCalendar(String id);
  Future<void> upsertCalendar(CalendarInfo calendar);
  Future<void> deleteCalendar(String id);

  /// Stores a calendar as listed by its server. For a known calendar, only
  /// what the server decides is updated: its visibility and position are the
  /// user's, and so is its color until the one of the server changes (see
  /// [CalendarInfo.remoteColor]). Returns null, without storing anything,
  /// when the source was removed in the meantime.
  Future<CalendarInfo?> saveServerCalendar(CalendarInfo calendar);

  /// Events that may have an occurrence within [range]: non-recurring events
  /// overlapping it, and recurring masters starting before its end.
  /// Results may include a few events slightly outside the range; callers must
  /// filter through the recurrence expander.
  Future<List<CalendarEvent>> eventsForRange(
      DateRange range, Set<String> calendarIds);

  Future<CalendarEvent?> getEvent(String id);
  Future<void> upsertEvent(CalendarEvent event);
  Future<void> deleteEvent(String id);

  /// Saves and deletes several events in one transaction (an edit of a
  /// series touches the series and its modified occurrences).
  Future<void> applyEventChanges(
      {List<CalendarEvent> upsert = const [], Iterable<String> deleteIds = const []});

  /// Replaces the events of [calendarId] (used by synchronisation). With
  /// [within], only the stored events overlapping that range are replaced:
  /// those outside of a partial download are kept. The CalDAV resources they
  /// came from are forgotten.
  Future<void> replaceEvents(String calendarId, List<CalendarEvent> events, {DateRange? within});

  /// Modified occurrences (`recurrenceId` set) of the series [seriesId], the
  /// `remoteId` they share: an iCalendar UID or, in a local calendar, the id
  /// of the series.
  Future<List<CalendarEvent>> overridesOf(String calendarId, String seriesId);

  /// Events stored in the CalDAV resource [href] (a series and its overrides).
  Future<List<CalendarEvent>> eventsByHref(String calendarId, String href);

  /// Runs [action], which changes the CalDAV resources stored on this device
  /// (text, events and change to send, always together): all is saved, or
  /// nothing when it throws.
  Future<T> resourceTransaction<T>(Future<T> Function(ResourceTransaction txn) action);

  /// CalDAV changes not known to be on their server, oldest first, without
  /// their texts ([PendingChange.sent], [PendingChange.theirs]).
  Future<List<PendingChange>> pendingChanges();

  /// Ids of the events of those changes.
  Future<Set<String>> pendingEventIds();

  /// Reminders kept on this device only, by event id (all of them when
  /// [eventIds] is null).
  Future<Map<String, List<Reminder>>> localReminders([Set<String>? eventIds]);

  /// Replaces the device-only reminders stored under [key]. An empty list
  /// removes the entry, unless [keepEmpty] (an explicit "no reminder" that
  /// overrides the series, for one occurrence).
  Future<void> setLocalReminders(String key, List<Reminder> reminders, {bool keepEmpty = false});

  /// Ids of the stored members of a series in [calendarId]: Google instances
  /// sharing [recurringRemoteId], or modified occurrences of the iCalendar
  /// [uid].
  Future<List<String>> seriesMemberIds(String calendarId, {String? recurringRemoteId, String? uid});

  /// Events whose title, location or description contains [query], without
  /// regard to case and accents: every series, then the [limit] events nearest
  /// to [now] (see [nearestResults]).
  Future<List<CalendarEvent>> searchEvents(String query, Set<String> calendarIds,
      {int limit = 200, DateTime? now});
}

/// Simple in-memory implementation, used for tests and previews.
class InMemoryCalendarRepository implements CalendarRepository {
  final Map<String, CalendarSource> _sources = {};
  final Map<String, CalendarInfo> _calendars = {};
  final Map<String, CalendarEvent> _events = {};
  final Map<String, List<Reminder>> _localReminders = {};
  final Map<ResourceRef, StoredResource> _resources = {};
  final Map<ResourceRef, PendingChange> _pending = {};
  final Map<String, SyncMarkers> _markers = {};
  int _pendingIds = 0;
  final _transactions = AsyncLock();

  @override
  Future<Map<String, List<Reminder>>> localReminders([Set<String>? eventIds]) async => {
        for (final e in _localReminders.entries)
          if (eventIds == null || eventIds.contains(e.key)) e.key: e.value,
      };

  @override
  Future<void> setLocalReminders(String key, List<Reminder> reminders, {bool keepEmpty = false}) async {
    if (reminders.isEmpty && !keepEmpty) {
      _localReminders.remove(key);
    } else {
      _localReminders[key] = List.unmodifiable(reminders);
    }
  }

  @override
  Future<List<CalendarSource>> getSources() async => _sources.values.toList();

  @override
  Future<CalendarSource?> getSource(String id) async => _sources[id];

  @override
  Future<void> upsertSource(CalendarSource source) async =>
      _sources[source.id] = source;

  @override
  Future<void> recordSync(String sourceId, {DateTime? at, String? error}) async {
    final s = _sources[sourceId];
    if (s == null) return;
    _sources[sourceId] =
        error == null ? s.copyWith(lastSyncedAt: at, clearError: true) : s.copyWith(lastError: error);
  }

  @override
  Future<void> deleteSource(String id) async {
    _sources.remove(id);
    final cals =
        _calendars.values.where((c) => c.sourceId == id).map((c) => c.id).toList();
    for (final c in cals) {
      await deleteCalendar(c);
    }
  }

  @override
  Future<List<CalendarInfo>> getCalendars() async {
    final list = _calendars.values.toList()
      ..sort((a, b) => a.sortOrder != b.sortOrder
          ? a.sortOrder.compareTo(b.sortOrder)
          : a.name.compareTo(b.name));
    return list;
  }

  @override
  Future<CalendarInfo?> getCalendar(String id) async => _calendars[id];

  @override
  Future<void> upsertCalendar(CalendarInfo calendar) async =>
      _calendars[calendar.id] = calendar;

  @override
  Future<void> deleteCalendar(String id) async {
    _calendars.remove(id);
    _events.removeWhere((_, e) => e.calendarId == id);
    _resources.removeWhere((ref, _) => ref.calendarId == id);
    _pending.removeWhere((ref, _) => ref.calendarId == id);
    _markers.remove(id);
  }

  @override
  Future<CalendarInfo?> saveServerCalendar(CalendarInfo calendar) async {
    if (!_sources.containsKey(calendar.sourceId)) return null;
    final old = _calendars[calendar.id];
    return _calendars[calendar.id] = old == null ? calendar : mergeServerCalendar(old, calendar);
  }

  @override
  Future<List<CalendarEvent>> eventsForRange(
      DateRange range, Set<String> calendarIds) async {
    final slackStart = addDays(range.start, -1);
    final slackEnd = addDays(range.end, 1);
    return _events.values.where((e) {
      if (!calendarIds.contains(e.calendarId)) return false;
      if (e.rdates.isNotEmpty) return true;
      if (e.isRecurring) return e.start.isBefore(slackEnd);
      return e.start.isBefore(slackEnd) && !e.end.isBefore(slackStart);
    }).toList();
  }

  @override
  Future<CalendarEvent?> getEvent(String id) async => _events[id];

  @override
  Future<void> upsertEvent(CalendarEvent event) async => _events[event.id] = event;

  @override
  Future<void> deleteEvent(String id) async => _events.remove(id);

  @override
  Future<void> applyEventChanges(
      {List<CalendarEvent> upsert = const [], Iterable<String> deleteIds = const []}) async {
    for (final id in deleteIds) {
      _events.remove(id);
    }
    for (final e in upsert) {
      _events[e.id] = e;
    }
  }

  @override
  Future<List<CalendarEvent>> overridesOf(String calendarId, String seriesId) async => [
        for (final e in _events.values)
          if (e.calendarId == calendarId && e.remoteId == seriesId && e.recurrenceId != null) e,
      ];

  @override
  Future<void> replaceEvents(String calendarId, List<CalendarEvent> events, {DateRange? within}) async {
    _events.removeWhere((_, e) =>
        e.calendarId == calendarId &&
        (within == null || (e.start.isBefore(within.end) && e.end.isAfter(within.start))));
    for (final e in events) {
      _events[e.id] = e;
    }
    if (within == null) _resources.removeWhere((ref, _) => ref.calendarId == calendarId);
  }

  @override
  Future<List<CalendarEvent>> eventsByHref(String calendarId, String href) async =>
      _events.values.where((e) => e.calendarId == calendarId && e.href == href).toList();

  @override
  Future<T> resourceTransaction<T>(Future<T> Function(ResourceTransaction txn) action) =>
      _transactions.run(() async {
        final events = Map.of(_events), resources = Map.of(_resources), pending = Map.of(_pending);
        try {
          return await action(_InMemoryResourceTransaction(this));
        } catch (_) {
          _events
            ..clear()
            ..addAll(events);
          _resources
            ..clear()
            ..addAll(resources);
          _pending
            ..clear()
            ..addAll(pending);
          rethrow;
        }
      });

  @override
  Future<List<PendingChange>> pendingChanges() async =>
      _pending.values.toList()..sort((a, b) => a.id!.compareTo(b.id!));

  @override
  Future<Set<String>> pendingEventIds() async => {
        for (final e in _events.values)
          if (e.href != null && _pending.containsKey((calendarId: e.calendarId, href: e.href!))) e.id,
      };

  @override
  Future<List<String>> seriesMemberIds(String calendarId, {String? recurringRemoteId, String? uid}) async => [
        for (final e in _events.values)
          if (e.calendarId == calendarId &&
              ((recurringRemoteId != null && e.recurringRemoteId == recurringRemoteId) ||
                  (uid != null && e.remoteId == uid && e.recurrenceId != null)))
            e.id,
      ];

  @override
  Future<List<CalendarEvent>> searchEvents(String query, Set<String> calendarIds,
      {int limit = 200, DateTime? now}) async {
    final q = foldForSearch(query.trim());
    if (q.isEmpty) return const [];
    return nearestResults(
        _events.values.where((e) =>
            calendarIds.contains(e.calendarId) &&
            searchText(e.title, e.location, e.description).contains(q)),
        now ?? DateTime.now(),
        limit);
  }
}

/// [old] updated from [server], the same calendar as its server lists it. See
/// [CalendarRepository.saveServerCalendar].
CalendarInfo mergeServerCalendar(CalendarInfo old, CalendarInfo server) {
  final color = server.remoteColor;
  // Before the first complete download nobody knows which color the server
  // had: the one shown is kept.
  final changed =
      color != null && (old.remoteColor == null ? old.syncToken != null : old.remoteColor != color);
  return old.copyWith(
    name: server.name,
    readOnly: server.readOnly,
    remoteColor: color,
    color: changed ? color : null,
  );
}

class _InMemoryResourceTransaction implements ResourceTransaction {
  _InMemoryResourceTransaction(this._repo);

  final InMemoryCalendarRepository _repo;

  @override
  Future<ResourceState> read(ResourceRef ref) async => ResourceState(
        ref,
        resource: _repo._resources[ref],
        events: await _repo.eventsByHref(ref.calendarId, ref.href),
        pending: _repo._pending[ref],
      );

  @override
  Future<void> write(Iterable<ResourceState> states) async {
    for (final s in states) {
      _repo._events.removeWhere((_, e) => e.calendarId == s.ref.calendarId && e.href == s.ref.href);
      for (final e in s.events) {
        _repo._events[e.id] = e;
      }
      if (s.resource case final resource?) {
        _repo._resources[s.ref] = resource;
      } else {
        _repo._resources.remove(s.ref);
      }
      if (s.pending case final pending?) {
        _repo._pending[s.ref] = pending.id == null ? pending.withId(++_repo._pendingIds) : pending;
      } else {
        _repo._pending.remove(s.ref);
      }
    }
  }

  @override
  Future<Map<String, String?>> versions(String calendarId) async => {
        for (final e in _repo._events.values)
          if (e.calendarId == calendarId && e.href != null) e.href!: e.etag,
        for (final r in _repo._resources.entries)
          if (r.key.calendarId == calendarId) r.key.href: r.value.version,
      };

  @override
  Future<Set<String>> pendingHrefs(String calendarId) async => {
        for (final ref in _repo._pending.keys)
          if (ref.calendarId == calendarId) ref.href,
      };

  @override
  Future<List<PendingChange>> pendingChanges() => _repo.pendingChanges();

  @override
  Future<SyncMarkers?> markers(String calendarId) async {
    final cal = _repo._calendars[calendarId];
    if (cal == null) return null;
    final m = _repo._markers[calendarId];
    return (ctag: cal.syncToken, syncToken: m?.syncToken, sent: m?.sent ?? const {});
  }

  @override
  Future<void> setMarkers(String calendarId, SyncMarkers markers) async {
    final cal = _repo._calendars[calendarId];
    if (cal == null) return;
    _repo._calendars[calendarId] = cal.copyWith(syncToken: markers.ctag);
    _repo._markers[calendarId] = markers;
  }
}

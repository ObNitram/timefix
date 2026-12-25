import 'package:uuid/uuid.dart';

import '../../domain/models.dart';
import '../ical/ics_patcher.dart';
import '../ical/ics_writer.dart';
import '../recurrence_scope.dart';
import '../series_parts.dart';
import 'caldav_client.dart';
import 'caldav_sync.dart';
import 'pending_changes.dart';
import 'resource_store.dart';

const _uuid = Uuid();

/// Applies event changes to CalDAV calendars.
///
/// A CalDAV resource (.ics) holds one event, or a recurring event together
/// with its modified occurrences (same UID, RECURRENCE-ID). Every change is
/// computed as the new content of the resources it touches, from the version
/// the user opened; [CalDavSync.commit] saves and sends them.
class CalDavEventWriter {
  CalDavEventWriter(this._sync);

  final CalDavSync _sync;

  /// Creates one resource with [events]: a single event, or a series (first)
  /// and its modified occurrences.
  Future<SaveOutcome> create(List<CalendarEvent> events, CalendarInfo cal) =>
      _sync.commit([_newResource(events, cal)]);

  Future<SaveOutcome> update(
      EventOccurrence original, CalendarEvent edited, RecurrenceScope scope, CalendarInfo cal) async {
    final resource = await _open(original.event);
    final target = resource.target;
    final part = _editedPart(resource, original, edited, scope);

    // This and following: a series that starts at the occurrence, and the old
    // one that stops there.
    if (target.isRecurring &&
        scope == RecurrenceScope.thisAndFollowing &&
        original.start != target.start) {
      return _sync.commit([
        _derivedResource(resource, part, cal),
        resource.becoming(withoutEmptySeries(_remainingPart(resource, original, scope))),
      ]);
    }

    final now = DateTime.now();
    final events = [
      for (final p in part)
        p.event.copyWith(
          id: p.source.id,
          calendarId: cal.id,
          remoteId: p.source.remoteId,
          href: p.source.href,
          etag: p.source.etag,
          clearRrule: target.recurrenceId != null,
          updatedAt: now,
        ),
    ];
    if (target.isRecurring && scope == RecurrenceScope.thisEvent) {
      // The occurrence becomes an override (RECURRENCE-ID) of the series.
      final override = events.single.copyWith(
        id: _overrideId(cal, target.remoteId!, original.start),
        recurrenceId: original.start,
        recurrenceIdIsDate: target.allDay,
      );
      return _sync.commit([
        resource.becoming([..._remainingPart(resource, original, scope), override]),
      ]);
    }
    return _sync.commit([
      resource.becoming([
        ...events,
        // Next to an occurrence edited alone, the rest of its series.
        for (final e in resource.events)
          if (e.id != target.id && !(target.isRecurring && e.remoteId == target.remoteId)) e,
      ]),
    ]);
  }

  Future<SaveOutcome> delete(EventOccurrence occurrence, RecurrenceScope scope) async {
    final resource = await _open(occurrence.event);
    return _sync.commit([resource.becoming(withoutEmptySeries(_remainingPart(resource, occurrence, scope)))]);
  }

  /// Moves to [cal], another CalDAV calendar, the events that [scope] covers.
  Future<SaveOutcome> move(
      EventOccurrence original, CalendarEvent edited, RecurrenceScope scope, CalendarInfo cal) async {
    final resource = await _open(original.event);
    return _sync.commit([
      _derivedResource(resource, _editedPart(resource, original, edited, scope), cal),
      resource.becoming(withoutEmptySeries(_remainingPart(resource, original, scope))),
    ]);
  }

  /// The edited events that [scope] covers, to copy them to a calendar of
  /// another kind. With [verify], checks first that they did not change on the
  /// server: for a copy that cannot be undone if the deletion here is refused.
  Future<List<EditedEvent>> partToCopy(
      EventOccurrence original, CalendarEvent edited, RecurrenceScope scope,
      {required bool verify}) async {
    if (verify) await _sync.verifyUnchanged(original.event);
    return _editedPart(await _open(original.event), original, edited, scope);
  }

  /// Deletes what [create] has just made from [event].
  Future<void> cancelCreation(CalendarEvent event, CalendarInfo cal) =>
      _sync.discard(_newRef(cal, _uidOf(event)).ref);

  /// The resource of [event] as the user opened it.
  Future<_OpenResource> _open(CalendarEvent event) async {
    final state = await _sync.open(event);
    final raw = state.resource!.ics;
    final events = _sync.readEvents(state.ref, raw, state.resource!.version);
    final target = events.where((e) => e.id == event.id).firstOrNull;
    if (target == null) throw CalDavConflictException();
    return _OpenResource(state.ref, raw, events, target);
  }

  static List<EditedEvent> _editedPart(_OpenResource resource, EventOccurrence original,
          CalendarEvent edited, RecurrenceScope scope) =>
      editedPart(
        target: resource.target,
        series: resource.events,
        occurrenceStart: original.start,
        edited: edited,
        scope: scope,
      );

  static List<CalendarEvent> _remainingPart(
          _OpenResource resource, EventOccurrence occurrence, RecurrenceScope scope) =>
      remainingPart(
        target: resource.target,
        series: resource.events,
        occurrenceStart: occurrence.start,
        scope: scope,
      );

  /// The editor gives its id to a new event once: saving it a second time
  /// after an error cannot create it twice.
  static String _uidOf(CalendarEvent event) {
    const prefix = 'local-event:';
    return event.id.startsWith(prefix) ? event.id.substring(prefix.length) : _uuid.v4();
  }

  static ResourceEdit _newResource(List<CalendarEvent> events, CalendarInfo cal) {
    final ref = _newRef(cal, _uidOf(events.first));
    return ResourceEdit(ref.ref, IcsWriter.resource(_identified(events, cal, ref.uid)), from: null);
  }

  /// A new resource made from a part of [resource], with all its details.
  static ResourceEdit _derivedResource(_OpenResource resource, List<EditedEvent> part, CalendarInfo cal) {
    final ref = _newRef(cal, _uuid.v4());
    return ResourceEdit(
      ref.ref,
      deriveIcs(
        resource.raw,
        events: _identified([for (final p in part) p.event], cal, ref.uid),
        sources: [for (final p in part) p.source],
      ),
      from: null,
    );
  }

  static ({ResourceRef ref, String uid}) _newRef(CalendarInfo cal, String uid) => (
        ref: (calendarId: cal.id, href: Uri.parse(cal.remoteId!).resolve('$uid.ics').toString()),
        uid: uid,
      );

  /// [events] as the content of a new resource. The first one is on its own,
  /// or the series the others belong to.
  static List<CalendarEvent> _identified(List<CalendarEvent> events, CalendarInfo cal, String uid) {
    final now = DateTime.now();
    return [
      for (final (i, e) in events.indexed)
        e.copyWith(
          id: i == 0 ? '${cal.id}|$uid' : _overrideId(cal, uid, e.recurrenceId!),
          calendarId: cal.id,
          remoteId: uid,
          clearRecurrenceId: i == 0,
          updatedAt: now,
        ),
    ];
  }

  static String _overrideId(CalendarInfo cal, String uid, DateTime recurrenceId) =>
      '${cal.id}|$uid|${recurrenceId.millisecondsSinceEpoch}';
}

/// A resource as the user opened it. [events] is what the parser reads in
/// [raw], and [target] the event being changed.
class _OpenResource {
  _OpenResource(this.ref, this.raw, this.events, this.target);

  final ResourceRef ref;
  final String raw;
  final List<CalendarEvent> events;
  final CalendarEvent target;

  ResourceEdit becoming(List<CalendarEvent> after) =>
      ResourceEdit(ref, after.isEmpty ? null : patchIcs(raw, before: events, after: after), from: raw);
}

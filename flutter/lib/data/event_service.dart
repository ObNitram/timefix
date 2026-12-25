import '../core/date_utils.dart';
import '../core/time_zone.dart';
import '../domain/models.dart';
import '../domain/reminders.dart';
import '../domain/series_edit.dart';
import 'caldav/caldav_event_writer.dart';
import 'caldav/pending_changes.dart';
import 'calendar_repository.dart';
import 'google/google_calendar_service.dart';
import 'google/google_event_writer.dart';
import 'local_event_writer.dart';
import 'recurrence_scope.dart';
import 'series_parts.dart';
import 'sync/sync_service.dart';

export 'caldav/pending_changes.dart' show SaveOutcome;
export 'recurrence_scope.dart';

/// Creates, updates and deletes events. Each kind of calendar (device, Google
/// account, CalDAV server) has its own writer; this class picks the right one
/// and moves events between calendars.
class EventService {
  EventService({
    required this.repository,
    required this.google,
    required this.sync,
  })  : _local = LocalEventWriter(repository),
        _google = GoogleEventWriter(repository: repository, google: google, sync: sync),
        _caldav = CalDavEventWriter(sync.caldav);

  final CalendarRepository repository;
  final GoogleCalendarGateway google;
  final SyncService sync;
  final LocalEventWriter _local;
  final GoogleEventWriter _google;
  final CalDavEventWriter _caldav;

  String newEventId() => newLocalEventId();

  Future<(CalendarInfo, CalendarSource)> _calendarAndSource(String calendarId) async {
    final cal = await repository.getCalendar(calendarId);
    if (cal == null) throw StateError('Unknown calendar $calendarId');
    final source = await repository.getSource(cal.sourceId);
    if (source == null) throw StateError('Unknown source ${cal.sourceId}');
    return (cal, source);
  }

  /// See [GoogleEventWriter.splitReminders].
  static ({List<Reminder> synced, List<Reminder> local}) splitGoogleReminders(
          List<Reminder> reminders) =>
      GoogleEventWriter.splitReminders(reminders);

  /// See [GoogleEventWriter.setDeviceReminders].
  Future<void> setDeviceReminders(CalendarEvent event, List<Reminder> reminders,
          {bool wholeSeries = false}) =>
      _google.setDeviceReminders(event, reminders, wholeSeries: wholeSeries);

  /// The series of a Google instance, with its rule: the instances stored on
  /// the device do not have it. Null when [event] is not such an instance.
  Future<CalendarEvent?> googleSeriesOf(CalendarEvent event) async {
    if (event.recurringRemoteId == null) return null;
    final (cal, source) = await _calendarAndSource(event.calendarId);
    return _google.seriesOf(event, cal, source);
  }

  /// The scopes that can save [edited], the new version of the occurrence
  /// [original] of a series whose rule was not changed: the rule cannot always
  /// follow an occurrence moved to another day.
  Future<List<RecurrenceScope>> scopesFor(EventOccurrence original, CalendarEvent edited) async {
    var (series, start) = (original.event, original.start);
    if (series.recurringRemoteId != null) {
      // Only Google knows the rule.
      if (daysBetween(original.start, edited.start) == 0) return RecurrenceScope.values;
      try {
        final found = await googleSeriesOf(series).timeout(const Duration(seconds: 5));
        if (found == null) return RecurrenceScope.values;
        (start, edited) = GoogleEventWriter.seriesEdit(found, original, edited);
        series = found;
      } catch (_) {
        return RecurrenceScope.values; // Saving will tell what is wrong.
      }
    }
    final whole = seriesCanFollow(series, start, edited);
    return [
      RecurrenceScope.thisEvent,
      // From the first occurrence, it is the whole series.
      if (start.isAfter(series.start) ? splitKeepsNext(series, start, edited) : whole)
        RecurrenceScope.thisAndFollowing,
      if (whole) RecurrenceScope.all,
    ];
  }

  /// Creates a new event.
  Future<SaveOutcome> create(CalendarEvent event) async {
    final (cal, source) = await _calendarAndSource(event.calendarId);
    if (cal.readOnly) throw ReadOnlyCalendarException();
    final zoned = event.copyWith(timeZone: event.timeZone ?? deviceTimeZoneName);
    return _createAll([startingOnRule(zoned)], cal, source);
  }

  /// Creates [events]: a single event, or a series (first) and its modified
  /// occurrences.
  Future<SaveOutcome> _createAll(
      List<CalendarEvent> events, CalendarInfo cal, CalendarSource source) async {
    final now = DateTime.now();
    final prepared = [
      for (final e in events)
        e.copyWith(
          calendarId: cal.id,
          timeZone: e.timeZone ?? deviceTimeZoneName,
          reminders: Reminder.normalize(e.reminders),
          updatedAt: now,
        ),
    ];
    final [main, ...overrides] = prepared;
    switch (source.type) {
      case SourceType.local:
        await _local.create(main, overrides: overrides);
      case SourceType.google:
        // Google numbers its occurrences itself: the modified ones are copied
        // as events of their own, the series already leaves out their date.
        await _google.create(main, cal, source);
        for (final o in overrides) {
          await _google.create(o.copyWith(clearRemote: true), cal, source);
        }
      case SourceType.caldav:
        return _caldav.create(prepared, cal);
      case SourceType.ical:
        throw ReadOnlyCalendarException();
    }
    return SaveOutcome.saved;
  }

  /// Saves [edited], the new version of the occurrence [original] of
  /// [original.event], for the occurrences in [scope]. Without a [scope], the
  /// whole event is edited, but only the given instance of a Google series.
  ///
  /// For a Google instance, the rule of [edited] is null when it was not
  /// changed (instances do not carry it) and empty when the series no longer
  /// repeats.
  Future<SaveOutcome> update({
    required EventOccurrence original,
    required CalendarEvent edited,
    RecurrenceScope? scope,
  }) async {
    final master = original.event;
    final (oldCal, oldSource) = await _calendarAndSource(master.calendarId);
    if (oldCal.readOnly) throw ReadOnlyCalendarException();
    scope ??= master.recurringRemoteId != null ? RecurrenceScope.thisEvent : RecurrenceScope.all;
    edited = _withRepetition(
        edited.copyWith(reminders: Reminder.normalize(edited.reminders)), master);

    if (edited.calendarId != master.calendarId) {
      return _move(original, edited, scope, oldCal, oldSource);
    }

    switch (oldSource.type) {
      case SourceType.local:
        await _local.update(original, edited, scope);
        await _clearDeviceReminders(master);
      case SourceType.google:
        await _google.update(original, edited, scope, oldCal, oldSource);
      case SourceType.caldav:
        final outcome = await _caldav.update(original, edited, scope, oldCal);
        await _clearDeviceReminders(master);
        return outcome;
      case SourceType.ical:
        throw ReadOnlyCalendarException();
    }
    return SaveOutcome.saved;
  }

  /// [edited] with a rule and a start that go together.
  CalendarEvent _withRepetition(CalendarEvent edited, CalendarEvent stored) {
    final starts = edited.isRecurring && !stored.isPartOfSeries;
    // A single event written in UTC takes place at a local time: repeated in
    // UTC, it would change time with the clocks.
    if (starts && !edited.allDay && (edited.timeZone ?? 'UTC') == 'UTC') {
      edited = edited.copyWith(timeZone: deviceTimeZoneName);
    }
    edited = withRuleInEventZone(edited, previousRule: stored.rrule);
    return starts ? startingOnRule(edited) : edited;
  }

  /// Moves the events that [scope] covers to the calendar of [edited].
  Future<SaveOutcome> _move(EventOccurrence original, CalendarEvent edited, RecurrenceScope scope,
      CalendarInfo oldCal, CalendarSource oldSource) async {
    final master = original.event;
    final (newCal, newSource) = await _calendarAndSource(edited.calendarId);
    if (newCal.readOnly) throw ReadOnlyCalendarException();
    if (oldSource.type == newSource.type) {
      if (oldSource.type == SourceType.local) {
        await _local.update(original, edited, scope);
        return SaveOutcome.saved;
      }
      if (oldSource.type == SourceType.caldav) {
        return _caldav.move(original, edited, scope, newCal);
      }
    }

    // Create there, then delete here.
    final part = oldSource.type == SourceType.caldav
        ? await _caldav.partToCopy(original, edited, scope, verify: newSource.type == SourceType.google)
        : editedPart(
            target: master,
            series: await repository.overridesOf(master.calendarId, master.id),
            occurrenceStart: original.start,
            edited: edited,
            scope: scope,
          );
    final [main, ...overrides] = [for (final p in part) p.event];
    final copy = main.copyWith(id: newEventId(), clearRemote: true);
    final created = await _createAll([copy, ...overrides], newCal, newSource);
    try {
      // A Google instance is moved alone: never delete its whole series.
      final deleted = await delete(original,
          scope: master.recurringRemoteId != null ? RecurrenceScope.thisEvent : scope);
      return created == SaveOutcome.saved ? deleted : created;
    } catch (e) {
      // Google may have deleted the original without the answer reaching us.
      if (oldSource.type != SourceType.google || wasRefusedByGoogle(e)) {
        await _removeCopy(copy, newCal, newSource);
      }
      rethrow;
    }
  }

  /// Removes what [_createAll] made from [main], when the original could not
  /// be deleted. A copy on Google stays: a visible duplicate is better than a
  /// second error.
  Future<void> _removeCopy(CalendarEvent main, CalendarInfo cal, CalendarSource source) async {
    switch (source.type) {
      case SourceType.local:
        for (final o in await repository.overridesOf(cal.id, main.id)) {
          await repository.deleteEvent(o.id);
        }
        await repository.deleteEvent(main.id);
      case SourceType.caldav:
        await _caldav.cancelCreation(main, cal);
      case SourceType.google || SourceType.ical:
        break;
    }
  }

  /// Local and CalDAV events keep all their reminders with them: a list left
  /// on the device is not used any more.
  Future<void> _clearDeviceReminders(CalendarEvent stored) =>
      repository.setLocalReminders(localReminderKey(stored), const []);

  Future<SaveOutcome> delete(EventOccurrence occurrence,
      {RecurrenceScope scope = RecurrenceScope.all}) async {
    final (cal, source) = await _calendarAndSource(occurrence.event.calendarId);
    if (cal.readOnly) throw ReadOnlyCalendarException();
    switch (source.type) {
      case SourceType.local:
        await _local.delete(occurrence, scope);
      case SourceType.google:
        await _google.delete(occurrence, scope, cal, source);
      case SourceType.caldav:
        return _caldav.delete(occurrence, scope);
      case SourceType.ical:
        throw ReadOnlyCalendarException();
    }
    return SaveOutcome.saved;
  }
}

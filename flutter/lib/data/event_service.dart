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
        _caldav = CalDavEventWriter(repository: repository, sync: sync);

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

  /// Creates a new event.
  Future<SaveOutcome> create(CalendarEvent event) async {
    return _create(startingOnRule(event.copyWith(timeZone: event.timeZone ?? deviceTimeZoneName)));
  }

  /// [overrides] are the modified occurrences of [event], for a series that
  /// comes from another calendar.
  Future<SaveOutcome> _create(CalendarEvent event, {List<CalendarEvent> overrides = const []}) async {
    final (cal, source) = await _calendarAndSource(event.calendarId);
    if (cal.readOnly) throw ReadOnlyCalendarException();
    final e = event.copyWith(
      timeZone: event.timeZone ?? deviceTimeZoneName,
      reminders: Reminder.normalize(event.reminders),
      updatedAt: DateTime.now(),
    );
    switch (source.type) {
      case SourceType.local:
        await _local.create(e, overrides: overrides);
      case SourceType.google:
        await _google.create(e, cal, source);
      case SourceType.caldav:
        await _caldav.create(e, cal, source);
      case SourceType.ical:
        throw ReadOnlyCalendarException();
    }
    // Servers get them as independent events: the series excludes their dates.
    if (source.type != SourceType.local) {
      for (final o in overrides) {
        await _create(o.copyWith(id: newEventId(), calendarId: cal.id, clearRemote: true));
      }
    }
    return SaveOutcome.saved;
  }

  /// Saves [edited], the new version of the occurrence [original] of
  /// [original.event], for the occurrences in [scope]. Without a [scope], the
  /// whole event is edited, but only the given instance of a Google series.
  ///
  /// For a Google instance, the rule of [edited] is null when it was not
  /// changed (instances do not carry it) and empty when the series no longer
  /// repeats. [deviceScope] says whether a change of the reminders kept on
  /// this device applies to this occurrence or to the series, when it is not
  /// the same as [scope].
  Future<SaveOutcome> update({
    required EventOccurrence original,
    required CalendarEvent edited,
    RecurrenceScope? scope,
    RecurrenceScope? deviceScope,
  }) async {
    final master = original.event;
    final (oldCal, oldSource) = await _calendarAndSource(master.calendarId);
    if (oldCal.readOnly) throw ReadOnlyCalendarException();
    scope ??= master.recurringRemoteId != null ? RecurrenceScope.thisEvent : RecurrenceScope.all;
    edited = _withRepetition(
        edited.copyWith(reminders: Reminder.normalize(edited.reminders)), master);

    // Moving to another calendar: create there, delete here.
    if (edited.calendarId != master.calendarId) {
      final (newCal, newSource) = await _calendarAndSource(edited.calendarId);
      if (newCal.readOnly) throw ReadOnlyCalendarException();
      if (oldSource.type == SourceType.local && newSource.type == SourceType.local) {
        await _local.update(original, edited, scope);
        return SaveOutcome.saved;
      }
      // A Google instance is moved alone: never delete its whole series.
      if (master.recurringRemoteId != null) scope = RecurrenceScope.thisEvent;
      // Only the occurrences the scope covers are created there.
      final moved = await _movedParts(original, edited, scope, oldSource);
      await _create(moved.master.copyWith(id: newEventId(), clearRemote: true),
          overrides: moved.overrides);
      await delete(original, scope: scope);
      return SaveOutcome.saved;
    }

    switch (oldSource.type) {
      case SourceType.local:
        await _local.update(original, edited, scope);
        await _clearDeviceReminders(master);
      case SourceType.google:
        await _google.update(original, edited, scope, oldCal, oldSource, deviceScope: deviceScope);
      case SourceType.caldav:
        await _caldav.update(original, edited, scope, oldCal, oldSource);
        await _clearDeviceReminders(master);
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

  /// The occurrences of [original]'s event in [scope], once edited.
  Future<SeriesParts> _movedParts(EventOccurrence original, CalendarEvent edited,
      RecurrenceScope scope, CalendarSource source) async {
    final master = original.event;
    if (!master.isRecurring || scope == RecurrenceScope.thisEvent) {
      return (
        master: master.isRecurring
            ? edited.copyWith(clearRrule: true, exdates: const [], rdates: const [])
            : edited,
        overrides: const <CalendarEvent>[],
      );
    }
    final seriesId = source.type == SourceType.local ? master.id : master.remoteId;
    final overrides = seriesId == null
        ? const <CalendarEvent>[]
        : await repository.overridesOf(master.calendarId, seriesId);
    return scope == RecurrenceScope.thisAndFollowing && original.start != master.start
        ? splitSeries(
                master: master, overrides: overrides, occurrenceStart: original.start, edited: edited)
            .following
        : editWholeSeries(
            master: master, overrides: overrides, occurrenceStart: original.start, edited: edited);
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
        await _caldav.delete(occurrence, scope, cal, source);
      case SourceType.ical:
        throw ReadOnlyCalendarException();
    }
    return SaveOutcome.saved;
  }
}

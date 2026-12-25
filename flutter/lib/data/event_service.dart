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

  /// Creates a new event.
  Future<SaveOutcome> create(CalendarEvent event) async {
    final (cal, source) = await _calendarAndSource(event.calendarId);
    if (cal.readOnly) throw ReadOnlyCalendarException();
    final e = event.copyWith(
      timeZone: event.timeZone ?? deviceTimeZoneName,
      reminders: Reminder.normalize(event.reminders),
      updatedAt: DateTime.now(),
    );
    switch (source.type) {
      case SourceType.local:
        await _local.create(e);
      case SourceType.google:
        await _google.create(e, cal, source);
      case SourceType.caldav:
        await _caldav.create(e, cal, source);
      case SourceType.ical:
        throw ReadOnlyCalendarException();
    }
    return SaveOutcome.saved;
  }

  /// Saves [edited], the new version of the occurrence [original] of
  /// [original.event].
  ///
  /// For a Google instance (edited alone on Google), [deviceScope] says
  /// whether a change of the reminders kept on this device applies to this
  /// occurrence ([RecurrenceScope.thisEvent], the default) or to the series.
  Future<SaveOutcome> update({
    required EventOccurrence original,
    required CalendarEvent edited,
    RecurrenceScope scope = RecurrenceScope.all,
    RecurrenceScope? deviceScope,
  }) async {
    final master = original.event;
    final (oldCal, oldSource) = await _calendarAndSource(master.calendarId);
    if (oldCal.readOnly) throw ReadOnlyCalendarException();
    edited = edited.copyWith(reminders: Reminder.normalize(edited.reminders));

    // Moving to another calendar: create there, delete here.
    if (edited.calendarId != master.calendarId) {
      final (newCal, newSource) = await _calendarAndSource(edited.calendarId);
      if (newCal.readOnly) throw ReadOnlyCalendarException();
      if (oldSource.type == SourceType.local && newSource.type == SourceType.local) {
        await _local.update(original, edited, scope);
        return SaveOutcome.saved;
      }
      // Only the occurrences the scope covers are created there.
      final isFirst = original.start == master.start;
      final moved = !master.isRecurring
          ? edited
          : switch (scope) {
              RecurrenceScope.thisEvent => edited.copyWith(clearRrule: true, exdates: const []),
              RecurrenceScope.thisAndFollowing when !isFirst =>
                followingSeries(master, original.start, edited),
              _ => wholeSeries(master, original.start, edited),
            };
      await create(moved.copyWith(id: newEventId(), clearRemote: true));
      // A Google instance is moved alone: never delete its whole series.
      await delete(original,
          scope: master.recurringRemoteId != null ? RecurrenceScope.thisEvent : scope);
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

import 'package:flutter/foundation.dart' show listEquals;

import '../../domain/models.dart';
import '../../domain/reminders.dart';
import '../calendar_repository.dart';
import '../recurrence_scope.dart';
import '../sync/sync_service.dart';
import 'google_calendar_service.dart';
import 'google_mapper.dart';

/// Applies event changes to a Google calendar, through its API.
class GoogleEventWriter {
  GoogleEventWriter({required this.repository, required this.google, required this.sync});

  final CalendarRepository repository;
  final GoogleCalendarGateway google;
  final SyncService sync;

  /// Google keeps "popup" reminders; full-screen and alarm reminders (and
  /// delays Google cannot express) stay on the device.
  static ({List<Reminder> synced, List<Reminder> local}) splitReminders(List<Reminder> reminders) {
    final synced = GoogleMapper.googlePart(reminders);
    return (synced: synced, local: Reminder.normalize(reminders.where((r) => !synced.contains(r))));
  }

  /// Stores [reminders] as the reminders kept on this device for [event].
  /// For a member of a series (Google instance, modified occurrence),
  /// [wholeSeries] applies them to every occurrence (occurrences with their
  /// own list follow again); otherwise to this occurrence only, where an
  /// empty list then means "none" rather than "same as the series".
  Future<void> setDeviceReminders(CalendarEvent event, List<Reminder> reminders,
      {bool wholeSeries = false}) async {
    final keys = deviceReminderKeys(event);
    final list = Reminder.normalize(reminders);
    if (keys.length == 1) {
      await repository.setLocalReminders(keys.single, list);
    } else if (!wholeSeries) {
      await repository.setLocalReminders(event.id, list, keepEmpty: true);
    } else {
      await repository.setLocalReminders(keys[1], list);
      final members = await repository.seriesMemberIds(event.calendarId,
          recurringRemoteId: event.recurringRemoteId,
          uid: event.recurrenceId != null ? event.remoteId : null);
      for (final id in {event.id, ...members}) {
        await repository.setLocalReminders(id, const []);
      }
    }
  }

  Future<void> create(CalendarEvent e, CalendarInfo cal, CalendarSource source) async {
    await sync.verifyGoogleAccount(source);
    final created = await google.insertEvent(
        cal.remoteId!, GoogleMapper.toGoogle(e, calendarDefaults: sync.googleDefaults(cal.id)));
    final key = e.isRecurring
        ? localReminderKey(e.copyWith(calendarId: cal.id, recurringRemoteId: created.id))
        : GoogleMapper.eventId(cal.id, created.id!);
    await repository.setLocalReminders(key, splitReminders(e.reminders).local);
    if (e.isRecurring) {
      await sync.syncGoogleCalendar(cal, interactive: true);
    } else {
      final mapped = GoogleMapper.fromGoogle(created, cal.id);
      if (mapped != null) await repository.upsertEvent(mapped);
    }
  }

  /// [deviceScope]: see `EventService.update`.
  Future<void> update(EventOccurrence original, CalendarEvent edited, RecurrenceScope scope,
      CalendarInfo cal, CalendarSource source, {RecurrenceScope? deviceScope}) async {
    final master = original.event;
    // Google instances are stored individually: edit this one only.
    // Reminders are sent only when their Google part changed, so that
    // e-mail reminders and `useDefault` are left alone otherwise.
    await sync.verifyGoogleAccount(source);
    await google.patchEvent(
        cal.remoteId!,
        master.remoteId!,
        GoogleMapper.toGoogle(
          edited,
          includeRecurrence: !master.isPartOfSeries,
          includeReminders: !GoogleMapper.sameGoogleReminders(edited.reminders, master.reminders),
          calendarDefaults: sync.googleDefaults(cal.id),
        ));
    final local = splitReminders(edited.reminders).local;
    if (master.recurringRemoteId != null) {
      // Written only when changed: an occurrence's own entry would hide
      // later changes made for the whole series.
      final stored = await repository.localReminders(deviceReminderKeys(master).toSet());
      final current = Reminder.normalize(deviceReminders(master, stored));
      if (deviceScope != null || !listEquals(current, local)) {
        await setDeviceReminders(master, local, wholeSeries: deviceScope == RecurrenceScope.all);
      }
    } else if (edited.isRecurring && !master.isPartOfSeries) {
      // A single event becomes a series: instances use the series key.
      await repository.setLocalReminders(master.id, const []);
      await repository.setLocalReminders('${cal.id}|series|${master.remoteId}', local);
    } else {
      await repository.setLocalReminders(localReminderKey(master), local);
    }
    await sync.syncGoogleCalendar(cal, interactive: true);
  }

  Future<void> delete(EventOccurrence occurrence, RecurrenceScope scope, CalendarInfo cal,
      CalendarSource source) async {
    final master = occurrence.event;
    final id = scope == RecurrenceScope.all && master.recurringRemoteId != null
        ? master.recurringRemoteId!
        : master.remoteId!;
    await sync.verifyGoogleAccount(source);
    await google.deleteEvent(cal.remoteId!, id);
    if (id == master.remoteId) {
      await repository.deleteEvent(master.id);
      await repository.setLocalReminders(master.id, const []);
    } else {
      await repository.setLocalReminders(localReminderKey(master), const []);
      await sync.syncGoogleCalendar(cal, interactive: true);
    }
  }
}

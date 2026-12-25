import 'package:flutter/foundation.dart' show debugPrint, listEquals;
import 'package:googleapis/calendar/v3.dart' as gcal;

import '../../core/date_utils.dart';
import '../../domain/models.dart';
import '../../domain/recurrence.dart';
import '../../domain/reminders.dart';
import '../../domain/series_edit.dart';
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
      await _refresh(cal);
    } else {
      final mapped = _mapped(created, cal);
      if (mapped != null) await repository.upsertEvent(mapped);
    }
  }

  /// The series of the Google instance [event], with its rule. Instances are
  /// stored without it. Null when Google no longer has the series.
  Future<CalendarEvent?> seriesOf(CalendarEvent event, CalendarInfo cal, CalendarSource source) async {
    final id = event.recurringRemoteId;
    if (id == null) return null;
    await sync.verifyGoogleAccount(source);
    return _mapped(await google.getEvent(cal.remoteId!, id), cal);
  }

  CalendarEvent? _mapped(gcal.Event event, CalendarInfo cal) => GoogleMapper.fromGoogle(event, cal.id,
      calendarDefaults: sync.googleDefaults(cal.id) ?? const []);

  Future<void> update(EventOccurrence original, CalendarEvent edited, RecurrenceScope scope,
      CalendarInfo cal, CalendarSource source) async {
    final stored = original.event;
    await sync.verifyGoogleAccount(source);
    String? newKey;
    if (stored.recurringRemoteId == null || scope == RecurrenceScope.thisEvent) {
      await _updateOne(stored, edited, cal);
    } else {
      newKey = await _updateSeries(original, edited, scope, cal);
    }

    final local = splitReminders(edited.reminders).local;
    if (stored.recurringRemoteId != null) {
      final reminders = await repository.localReminders(deviceReminderKeys(stored).toSet());
      final current = Reminder.normalize(deviceReminders(stored, reminders));
      final changed = !listEquals(current, local);
      if (newKey != null) {
        await repository.setLocalReminders(
            newKey, changed ? local : reminders[localReminderKey(stored)] ?? const []);
      } else if (changed) {
        // Written only when changed: an occurrence's own entry would hide
        // later changes made for the whole series.
        await setDeviceReminders(stored, local, wholeSeries: scope != RecurrenceScope.thisEvent);
      }
    } else if (edited.isRecurring && !stored.isPartOfSeries) {
      // A single event becomes a series: instances use the series key.
      await repository.setLocalReminders(stored.id, const []);
      await repository.setLocalReminders('${cal.id}|series|${stored.remoteId}', local);
    } else {
      await repository.setLocalReminders(localReminderKey(stored), local);
    }
    await _refresh(cal);
  }

  /// Edits a single event, or one instance of a series alone.
  Future<void> _updateOne(CalendarEvent stored, CalendarEvent edited, CalendarInfo cal) async {
    final patch = GoogleMapper.patch(
        stored,
        // The rule belongs to the series.
        stored.recurringRemoteId == null ? edited : edited.copyWith(clearRrule: true),
        calendarDefaults: sync.googleDefaults(cal.id));
    if (patch.isEmpty) return;
    final saved = _mapped(await google.patchEvent(cal.remoteId!, stored.remoteId!, patch), cal);
    if (saved == null || saved.isRecurring) {
      // Its instances are downloaded instead.
      await repository.deleteEvent(stored.id);
    } else {
      // Kept even when it is out of the downloaded period.
      await repository.upsertEvent(saved);
    }
  }

  /// Applies the change made to one instance to its whole series, or to the
  /// instances from this one on, which then form a new series. Returns the key
  /// of the device reminders when it is not the one of the series any more.
  Future<String?> _updateSeries(EventOccurrence original, CalendarEvent edited, RecurrenceScope scope,
      CalendarInfo cal) async {
    final stored = original.event;
    final calendarId = cal.remoteId!, seriesId = stored.recurringRemoteId!;
    final master = await google.getEvent(calendarId, seriesId, interactive: true);
    final series = _mapped(master, cal);
    if (series == null) throw StateError('Unknown series $seriesId');
    final (slot, wanted) = seriesEdit(series, original, edited);
    final defaults = sync.googleDefaults(cal.id);
    final recurrence = master.recurrence ?? const <String>[];

    if (scope == RecurrenceScope.all || !slot.isAfter(series.start)) {
      // Only known here: the instances do not have the rule of their series.
      if (!seriesCanFollow(series, slot, wanted)) throw SeriesCannotFollowException();
      final changed = wholeSeries(series, slot, wanted);
      final patch = GoogleMapper.patch(series, changed,
          calendarDefaults: defaults, recurrence: recurrence);
      if (!patch.isEmpty) await google.patchEvent(calendarId, seriesId, patch);
      return changed.isRecurring ? null : changed.id;
    }

    final split =
        splitSeries(master: series, overrides: const [], occurrenceStart: slot, edited: wanted);
    final following = split.following.master;
    // The new series comes first: when the connection is lost in between,
    // nothing is missing. It is a copy: guests, attachments and the like are
    // kept.
    final created = await google.insertEvent(
        calendarId,
        GoogleMapper.copyWithChanges(
            master,
            GoogleMapper.patch(series, following,
                calendarDefaults: defaults, recurrence: recurrence)));
    final ended = GoogleMapper.patch(series, split.ended.master, recurrence: recurrence);
    try {
      await google.patchEvent(calendarId, seriesId, ended);
    } catch (e) {
      if (wasRefusedByGoogle(e)) {
        try {
          await google.deleteEvent(calendarId, created.id!);
        } catch (_) {
          // A visible duplicate; the first error says more.
        }
        rethrow;
      }
      // Maybe done: the same change again does no harm. If it fails too, both
      // series stay: twice is better than never.
      await google.patchEvent(calendarId, seriesId, ended);
    }
    return following.isRecurring
        ? '${cal.id}|series|${created.id}'
        : GoogleMapper.eventId(cal.id, created.id!);
  }

  /// The occurrence of [series] behind the instance [original], and [series]
  /// seen from there with the changes the user made to the instance. An
  /// instance modified before keeps for itself what makes it different.
  static (DateTime, CalendarEvent) seriesEdit(
      CalendarEvent series, EventOccurrence original, CalendarEvent edited) {
    final stored = original.event;
    final slot = stored.recurrenceId ?? original.start;
    final typeChanged = edited.allDay != stored.allDay;
    final allDay = typeChanged ? edited.allDay : series.allDay;
    final zoneChanged = edited.timeZone != null && edited.timeZone != stored.timeZone;
    final timeZone = zoneChanged ? edited.timeZone : series.timeZone ?? edited.timeZone;
    final before = EventClock(allDay: allDay, timeZone: series.timeZone);
    final after = EventClock(allDay: allDay, timeZone: timeZone);
    final start = typeChanged
        ? addDays(edited.start, daysBetween(original.start, slot))
        : after.start(before
            .wall(slot)
            .add(after.wall(edited.start).difference(before.wall(original.start))));
    // Length of the edited occurrence when it was changed, of the series
    // otherwise.
    final sameLength = edited.end.difference(edited.start) == original.end.difference(original.start);
    final source = typeChanged || !sameLength ? edited : series;
    final end = allDay
        ? addDays(start, daysBetween(source.start, source.end))
        : start.add(source.end.difference(source.start));
    final rule = edited.rrule;
    final colorChanged = edited.color != stored.color;
    final wanted = series.copyWith(
      title: edited.title != stored.title ? edited.title : null,
      description: (edited.description ?? '') != (stored.description ?? '') ? edited.description ?? '' : null,
      location: (edited.location ?? '') != (stored.location ?? '') ? edited.location ?? '' : null,
      color: colorChanged ? edited.color : null,
      clearColor: colorChanged && edited.color == null,
      reminders: GoogleMapper.sameGoogleReminders(edited.reminders, stored.reminders)
          ? null
          : GoogleMapper.googlePart(edited.reminders),
      allDay: allDay,
      start: start,
      end: end,
      timeZone: timeZone,
      rrule: rule == null || rule.isEmpty ? null : rule,
      clearRrule: rule != null && rule.isEmpty,
    );
    return (slot, wanted);
  }

  /// Deletes an event. Without an answer it may be done: asking again tells.
  Future<void> _deleteOnGoogle(String calendarId, String id) async {
    try {
      await google.deleteEvent(calendarId, id);
    } catch (e) {
      if (wasRefusedByGoogle(e)) rethrow;
      try {
        await google.deleteEvent(calendarId, id);
      } catch (again) {
        final gone = again is gcal.DetailedApiRequestError && (again.status == 404 || again.status == 410);
        // The first error: this one says nothing about the first request.
        if (!gone) Error.throwWithStackTrace(e, StackTrace.current);
      }
    }
  }

  /// Shows a change that Google accepted. When the download fails, the change
  /// is done all the same: the next synchronisation shows it.
  Future<void> _refresh(CalendarInfo cal) async {
    try {
      await sync.syncGoogleCalendar(cal, interactive: true);
    } catch (e) {
      debugPrint('Google calendar not refreshed: $e');
    }
  }

  Future<void> delete(EventOccurrence occurrence, RecurrenceScope scope, CalendarInfo cal,
      CalendarSource source) async {
    final stored = occurrence.event;
    final calendarId = cal.remoteId!, seriesId = stored.recurringRemoteId;
    await sync.verifyGoogleAccount(source);
    if (seriesId == null || scope == RecurrenceScope.thisEvent) {
      await _deleteOnGoogle(calendarId, stored.remoteId!);
      await repository.deleteEvent(stored.id);
      await repository.setLocalReminders(stored.id, const []);
      return;
    }

    if (scope == RecurrenceScope.thisAndFollowing) {
      final series = await google.getEvent(calendarId, seriesId, interactive: true);
      final mapped = _mapped(series, cal);
      final slot = stored.recurrenceId ?? occurrence.start;
      if (mapped != null && slot.isAfter(mapped.start)) {
        final ended =
            endSeriesBefore(master: mapped, overrides: const [], occurrenceStart: slot).master;
        await google.patchEvent(calendarId, seriesId,
            GoogleMapper.patch(mapped, ended, recurrence: series.recurrence ?? const []));
        await _refresh(cal);
        return;
      }
    }
    await _deleteOnGoogle(calendarId, seriesId);
    // Those out of the downloaded period too.
    final instances = await repository.seriesMemberIds(cal.id, recurringRemoteId: seriesId);
    await repository.applyEventChanges(deleteIds: instances);
    for (final key in [localReminderKey(stored), ...instances]) {
      await repository.setLocalReminders(key, const []);
    }
    await _refresh(cal);
  }
}
